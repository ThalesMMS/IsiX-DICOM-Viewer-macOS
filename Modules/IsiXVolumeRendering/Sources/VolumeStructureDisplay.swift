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
import simd

/// A VR-only correction to a label's appearance. The palette and its alpha
/// remain the authority for shared colour, visibility and opacity.
public struct VolumeStructureStyle: Equatable, Sendable {
    public let brightness: Double
    public let contrast: Double
    public let hue: Double

    public init(brightness: Double = 0, contrast: Double = 1, hue: Double = 0) {
        self.brightness = brightness.isFinite ? min(1, max(-1, brightness)) : 0
        self.contrast = contrast.isFinite ? min(2, max(0, contrast)) : 1
        self.hue = hue.isFinite ? min(180, max(-180, hue)) : 0
    }

    public func apply(to palette: inout Data, label: Int) {
        guard (1...65535).contains(label), label * 4 + 3 < palette.count, self != Self() else { return }
        let i = palette.startIndex + label * 4
        let rgb = SIMD3(Double(palette[i]), Double(palette[i + 1]), Double(palette[i + 2])) / 255
        let axis = SIMD3<Double>(repeating: 1 / sqrt(3))
        let rotated = simd_quatd(angle: hue * .pi / 180, axis: axis).act(rgb)
        let corrected = (rotated - 0.5) * contrast + 0.5 + brightness
        for channel in 0..<3 {
            palette[i + channel] = UInt8(clamping: Int((corrected[channel] * 255).rounded()))
        }
    }
}

/// Voxel-centre membership shared by the VR renderer and physical measurement.
/// Overlay colours and transfer functions do not decide which voxels count.
public struct VolumeStructureSelection {
    public enum Order: Sendable { case forward, reversed }

    /// Test all eight corners in patient space. An opposite acquisition order
    /// is safe only if both the origin and the signed step account for it.
    public static func order(size: SIMD3<Int>, image: simd_float4x4, mask: simd_float4x4) -> Order? {
        guard size.min() > 0, size.max() <= 2048, abs(image.determinant) > 1e-12,
              abs(mask.determinant) > 1e-12 else { return nil }
        let last = SIMD3<Float>(size &- SIMD3(repeating: 1))
        for reversed in [false, true] {
            let fits = (0..<8).allSatisfy { corner in
                let x: Float = corner & 1 == 0 ? 0 : last.x
                let y: Float = corner & 2 == 0 ? 0 : last.y
                let z: Float = corner & 4 == 0 ? 0 : last.z
                let p = image * SIMD4(x, y, z, 1)
                let q = mask * SIMD4(x, y, reversed ? last.z - z : z, 1)
                return simd_distance(p, q) <= 0.02
            }
            if fits { return reversed ? .reversed : .forward }
        }
        return nil
    }

    private let size: SIMD3<Int>
    public private(set) var bytes: Data?

    public init(size: SIMD3<Int>) { self.size = size }

    /// Restrict to the selected labels, or subtract hidden labels. Multiple
    /// restrictions intersect. No buffer is allocated for an unfiltered view.
    @discardableResult
    public mutating func intersect(labels: Data, bytesPerLabel: Int, order: Order,
                                   hidden: Set<Int>, isolated: Set<Int>?) -> Bool {
        guard size.min() > 0, size.max() <= 2048, (1...2).contains(bytesPerLabel),
              labels.count == size.x * size.y * size.z * bytesPerLabel else { return false }
        if hidden.isEmpty && isolated == nil { return true }
        let plane = size.x * size.y
        let count = plane * size.z
        let slots = bytesPerLabel == 1 ? 256 : 65536
        var lookup = [UInt8](repeating: isolated == nil ? 1 : 0, count: slots)
        if let isolated {
            for value in isolated where value > 0 && value < slots { lookup[value] = 1 }
        }
        for value in hidden where value > 0 && value < slots { lookup[value] = 0 }
        if bytes == nil { bytes = Data(repeating: 1, count: count) }
        let depth = size.z
        bytes?.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            let result = raw.bindMemory(to: UInt8.self)
            labels.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                for z in 0..<depth {
                    let offset = (order == .forward ? z : depth - 1 - z) * plane
                    let first = z * plane
                    if bytesPerLabel == 1 {
                        for i in 0..<plane {
                            result[first + i] &= lookup[Int(source[offset + i])]
                        }
                    } else {
                        for i in 0..<plane {
                            let value = source.loadUnaligned(fromByteOffset: (offset + i) * 2, as: UInt16.self)
                            result[first + i] &= lookup[Int(value)]
                        }
                    }
                }
            }
        }
        return true
    }

    public func includingBody(_ body: Data?) -> Data? {
        guard var result = bytes else { return body }
        guard let body, result.count == body.count else { return result }
        result.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            body.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                for i in source.indices { raw[i] &= source[i] }
            }
        }
        return result
    }
}
