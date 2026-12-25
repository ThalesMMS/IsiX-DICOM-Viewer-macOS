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
@testable import IsiXROI

// Statistics over a volume gathered image by image must be those of one pass
// over every value, the pass ROIPixelStatistics makes for one image.
@Suite struct VoxelStatisticsTests {

    /// Values with a large offset, where a single running sum of squares loses digits.
    static let chunks: [[Float]] = [
        (0..<500).map { Float(1000 + ($0 * 37) % 101) },
        [1003.5],
        [],
        (0..<257).map { Float(-200 + ($0 * 13) % 29) },
        (0..<64).map { Float($0) * 0.25 },
    ]

    static func onePass(_ values: [Float]) -> ROIPixelStatistics {
        values.withUnsafeBufferPointer {
            ROIPixelStatistics(samples: ROIPixelSamples(values: $0.baseAddress, count: $0.count), deviation: true, higherMoments: false)
        }
    }

    static func gathered(_ chunks: [[Float]], voxelVolume: Double = 0) -> VoxelStatistics {
        var statistics = VoxelStatistics()
        for chunk in chunks { chunk.withUnsafeBufferPointer { statistics.add($0, voxelVolumeMm3: voxelVolume) } }
        return statistics
    }

    @Test func chunksGiveWhatOnePassGives() {
        let all = Self.chunks.flatMap { $0 }
        let statistics = Self.gathered(Self.chunks, voxelVolume: 0.5)
        let reference = Self.onePass(all)
        #expect(statistics.count == all.count)
        #expect(statistics.sum == all.reduce(0.0) { $0 + Double($1) })
        #expect(abs(statistics.mean - Double(reference.mean)) <= 1e-4 * abs(statistics.mean))
        #expect(abs(statistics.standardDeviation - Double(reference.deviation)) <= 1e-5 * statistics.standardDeviation)
        #expect(statistics.minimum == Double(reference.minimum) && statistics.maximum == Double(reference.maximum))
        #expect(statistics.volumeMm3 == Double(all.count) * 0.5)
        #expect(statistics.volumeCm3 == statistics.volumeMm3 / 1000)

        // The exact deviation, in Double, from its definition.
        let mean = all.reduce(0.0) { $0 + Double($1) } / Double(all.count)
        let exact = (all.reduce(0.0) { $0 + (Double($1) - mean) * (Double($1) - mean) } / Double(all.count - 1)).squareRoot()
        #expect(abs(statistics.standardDeviation - exact) <= 1e-9 * exact)
    }

    @Test func orderAndMergeDoNotMatter() {
        let forward = Self.gathered(Self.chunks)
        let backward = Self.gathered(Self.chunks.reversed())
        var merged = Self.gathered(Array(Self.chunks.prefix(2)))
        merged.merge(Self.gathered(Array(Self.chunks.dropFirst(2))))
        for other in [backward, merged] {
            #expect(other.count == forward.count && other.minimum == forward.minimum && other.maximum == forward.maximum)
            #expect(abs(other.sum - forward.sum) <= 1e-9 * abs(forward.sum))
            #expect(abs(other.standardDeviation - forward.standardDeviation) <= 1e-9 * forward.standardDeviation)
        }
    }

    @Test func emptyOneAndNotFinite() {
        let empty = VoxelStatistics()
        #expect(empty.count == 0 && empty.mean == 0 && empty.standardDeviation == 0 && empty.minimum == 0 && empty.maximum == 0)
        let one = Self.gathered([[-7]], voxelVolume: 2)
        #expect(one.mean == -7 && one.standardDeviation == 0 && one.minimum == -7 && one.maximum == -7 && one.volumeMm3 == 2)
        let invalid = Self.gathered([[1, .nan, 3]])
        #expect(invalid.standardDeviation.isNaN && invalid.mean.isNaN)
        #expect(invalid.minimum == 1 && invalid.maximum == 3)
    }

    @Test func unionCountsAPixelOnce() {
        var union = ROIPixelUnion(width: 4, height: 3)
        // Two ROIs of one image that share the pixel (1, 1), and one sample off the image.
        let first: [Float] = [10, 11, 12], firstAt: [Float] = [0, 0, 1, 0, 1, 1]
        let second: [Float] = [99, 21, 5], secondAt: [Float] = [1, 1, 3, 2, 4, 0]
        union.add(values: first, locations: firstAt, count: 3)
        union.add(values: second, locations: secondAt, count: 3)
        #expect(union.count == 4)
        var statistics = VoxelStatistics()
        union.drain(into: &statistics, voxelVolumeMm3: 1.5)
        #expect(statistics.count == 4 && statistics.sum == 10 + 11 + 12 + 21 && statistics.volumeMm3 == 6)
        // Emptied: the same pixel counts again on the next image.
        #expect(union.count == 0)
        union.add(values: [7], locations: [1, 1], count: 1)
        union.drain(into: &statistics, voxelVolumeMm3: 1.5)
        #expect(statistics.count == 5 && statistics.maximum == 21 && statistics.minimum == 7)
    }

    @Test func pixelWithoutAValueFillsTheRegionAndIsNotMeasured() {
        var union = ROIPixelUnion(width: 4, height: 1)
        let values: [Float] = [2, .nan, 4], at: [Float] = [0, 0, 1, 0, 2, 0]
        union.add(values: values, locations: at, count: 3)
        // The same pixel in a second ROI is still one.
        union.add(values: [.nan], locations: [1, 0], count: 1)
        var statistics = VoxelStatistics()
        union.drain(into: &statistics, voxelVolumeMm3: 1.5, nanIsMissing: true)
        #expect(statistics.count == 2 && statistics.mean == 3 && statistics.volumeMm3 == 4.5)
        // Of the pixels themselves, a NaN is a value as any other.
        union.add(values: values, locations: at, count: 3)
        var pixels = VoxelStatistics()
        union.drain(into: &pixels, voxelVolumeMm3: 1.5)
        #expect(pixels.count == 3 && pixels.mean.isNaN && pixels.volumeMm3 == 4.5)
    }
}
