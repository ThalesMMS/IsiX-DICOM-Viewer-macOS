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
import Testing
import IsiXROI
@testable import IsiXSegmentation

// A label measured over a whole volume must give what the values under it,
// listed voxel by voxel, give.
@Suite struct MaskLabelStatisticsTests {
    static let columns = 5, rows = 4, slices = 3

    /// The image values: voxel (c, r, s) holds s * 100 + r * 10 + c - 50.
    static let images: [[Float]] = (0..<slices).map { s in
        (0..<(rows * columns)).map { Float(s * 100 + ($0 / columns) * 10 + $0 % columns - 50) }
    }

    /// The label of voxel (c, r, s): 3 on a diagonal band, 300 on the last
    /// row of each slice, 0 elsewhere.
    static func label(_ c: Int, _ r: Int, _ s: Int) -> Int {
        if r == rows - 1 { return 300 }
        return (c + r + s) % 3 == 0 ? 3 : 0
    }

    static func volume(wide: Bool) throws -> MaskLabelVolume {
        var labels: [Int] = []
        for s in 0..<slices { for r in 0..<rows { for c in 0..<columns { labels.append(label(c, r, s)) } } }
        let storage: MaskLabelVolume.Storage = wide
            ? .uint16(labels.map(UInt16.init).withUnsafeBytes { Data($0) })
            : .uint8(Data(labels.map { UInt8($0 % 256) }))
        return try MaskLabelVolume(columns: columns, rows: rows, slices: slices, storage: storage)
    }

    static func measure(_ label: Int, wide: Bool, volumes: [Double] = [1, 2, 4],
                        isCancelled: () -> Bool = { false }) throws -> VoxelStatistics {
        let pointers = images.map { image in
            let copy = UnsafeMutablePointer<Float>.allocate(capacity: image.count)
            copy.initialize(from: image, count: image.count)
            return copy
        }
        defer { pointers.forEach { $0.deallocate() } }
        return try MaskLabelStatistics.measure(label: label, in: try volume(wide: wide), voxelVolumesMm3: volumes,
                                               values: { UnsafePointer(pointers[$0]) }, isCancelled: isCancelled)
    }

    @Test(arguments: [false, true]) func labelEqualsItsVoxels(wide: Bool) throws {
        let statistics = try Self.measure(3, wide: wide)
        var inside: [Float] = []
        var volume = 0.0
        for s in 0..<Self.slices {
            for r in 0..<Self.rows {
                for c in 0..<Self.columns where Self.label(c, r, s) == 3 {
                    inside.append(Self.images[s][r * Self.columns + c])
                    volume += [1.0, 2, 4][s]
                }
            }
        }
        var reference = VoxelStatistics()
        inside.withUnsafeBufferPointer { reference.add($0) }
        #expect(statistics.count == inside.count && statistics.sum == reference.sum)
        #expect(statistics.minimum == reference.minimum && statistics.maximum == reference.maximum)
        #expect(abs(statistics.standardDeviation - reference.standardDeviation) <= 1e-9 * reference.standardDeviation)
        #expect(statistics.volumeMm3 == volume)
    }

    @Test func sixteenBitLabelsAndLabelsBeyondTheStorage() throws {
        let wide = try Self.measure(300, wide: true)
        #expect(wide.count == Self.columns * Self.slices)
        #expect(wide.minimum == -20 && wide.maximum == 184)
        // 300 is beyond eight bits: no voxel, even where the eight-bit volume holds 300 % 256.
        #expect(try Self.measure(300, wide: false).count == 0)
        #expect(try Self.measure(9, wide: false).count == 0)
        #expect(try Self.measure(0, wide: false).count == 0)
    }

    @Test func cancellationStops() {
        #expect(throws: CancellationError.self) { try Self.measure(3, wide: false, isCancelled: { true }) }
    }
}
