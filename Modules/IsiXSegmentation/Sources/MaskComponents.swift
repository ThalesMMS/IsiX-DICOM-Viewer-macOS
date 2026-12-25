//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// Offsets in a label volume, one face-connected component. Sharing only a
/// corner or an edge is insufficient. The seed is its lowest linear offset.
public struct MaskComponent: Sendable, Equatable {
    public let indices: [Int]
    public let representativeIndex: Int

    /// Choose the first largest section in the original mask. Point to a
    /// voxel inside it even if the centre lies in a hole or between lobes.
    init(indices: [Int], columns: Int, plane: Int) {
        self.indices = indices
        var sections = [Int: SIMD3<Double>]()
        for index in indices {
            sections[index / plane, default: .zero] += SIMD3(Double(index % columns), Double(index % plane / columns), 1)
        }
        let section = sections.max {
            $0.value.z == $1.value.z ? $0.key > $1.key : $0.value.z < $1.value.z
        }!
        let center = section.value / section.value.z
        var best = indices[0], distance = Double.infinity
        for index in indices where index / plane == section.key {
            let dx = Double(index % columns) - center.x
            let dy = Double(index % plane / columns) - center.y
            let squared = dx * dx + dy * dy
            if squared < distance || (squared == distance && index < best) {
                distance = squared
                best = index
            }
        }
        representativeIndex = best
    }

    private init(indices: [Int], representativeIndex: Int) {
        self.indices = indices
        self.representativeIndex = representativeIndex
    }

    /// The same voxels in a volume whose slices are counted from the other end.
    func turned(plane: Int, slices: Int) -> MaskComponent {
        func turned(_ index: Int) -> Int { (slices - 1 - index / plane) * plane + index % plane }
        return MaskComponent(indices: indices.map(turned).sorted(), representativeIndex: turned(representativeIndex))
    }
}

public enum MaskComponents {
    public enum Failure: Error { case invalidLabel, tooLarge }

    /// One bit per voxel and one queue per component. Refuse an oversized
    /// input as a whole instead of publishing a truncated list as complete.
    public static func connected(in volume: MaskLabelVolume, label: Int, maximumVoxels: Int = 4_000_000,
                                 maximumComponents: Int = 10_000) throws -> [MaskComponent] {
        guard (1...volume.storage.maximumLabel).contains(label) else { throw Failure.invalidLabel }
        let w = volume.columns, plane = w * volume.rows, count = plane * volume.slices
        guard count <= 1_073_741_824 else { throw Failure.tooLarge }
        var bits = [UInt64](repeating: 0, count: (count + 63) / 64)
        var total = 0
        let wide = volume.bytesPerLabel == 2
        try volume.storage.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for z in 0..<volume.slices {
                try Task.checkCancellation()
                for i in (z * plane)..<((z + 1) * plane) {
                    let value = wide ? Int(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)) : Int(raw[i])
                    guard value == label else { continue }
                    total += 1
                    guard total <= maximumVoxels else { throw Failure.tooLarge }
                    bits[i >> 6] |= 1 << (i & 63)
                }
            }
        }
        var result = [MaskComponent]()
        for word in bits.indices {
            if word & 4095 == 0 { try Task.checkCancellation() }
            while bits[word] != 0 {
                guard result.count < maximumComponents else { throw Failure.tooLarge }
                var queue = [Int]()
                func enqueue(_ i: Int) {
                    let mask = UInt64(1) << (i & 63)
                    if bits[i >> 6] & mask != 0 {
                        bits[i >> 6] &= ~mask
                        queue.append(i)
                    }
                }
                enqueue(word * 64 + bits[word].trailingZeroBitCount)
                var cursor = 0
                while cursor < queue.count {
                    if cursor & 4095 == 0 { try Task.checkCancellation() }
                    let i = queue[cursor]
                    if i % w > 0 { enqueue(i - 1) }
                    if i % w + 1 < w { enqueue(i + 1) }
                    if i % plane >= w { enqueue(i - w) }
                    if i % plane < plane - w { enqueue(i + w) }
                    if i >= plane { enqueue(i - plane) }
                    if i < count - plane { enqueue(i + plane) }
                    cursor += 1
                }
                result.append(MaskComponent(indices: queue, columns: w, plane: plane))
            }
        }
        return result
    }
}
