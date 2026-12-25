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
import IsiXImaging
import Testing
@testable import IsiXDICOMFile

/// The frames the import counts in a NIfTI or Analyze file with a fourth
/// dimension, and where it places them for the 4D player.
struct VolumeFileFramesTests {
    private func analyze(_ dimensions: [Int16], datatype: Int16 = 4, bigEndian: Bool = false) -> Data {
        var data = Data(count: 348)
        func put(_ value: Int16, _ offset: Int) {
            let bits = bigEndian ? UInt16(bitPattern: value).bigEndian : UInt16(bitPattern: value).littleEndian
            withUnsafeBytes(of: bits) { data.replaceSubrange(offset..<offset + 2, with: $0) }
        }
        for (axis, size) in dimensions.enumerated() { put(size, 40 + 2 * axis) }
        put(datatype, 70)
        return data
    }

    @Test func everyVolumeOfAnAnalyzeFileCounts() throws {
        for bigEndian in [false, true] {
            let header = try #require(AnalyzeImportHeader(analyze([4, 4, 5, 6, 3, 0, 0, 0], bigEndian: bigEndian)))
            #expect(header.frames == 18 && header.stack.slices == 6 && header.stack.volumes == 3)
            // An .img with the first volume only is short of this.
            #expect(header.imageBytes == 4 * 5 * 6 * 3 * 2)
        }
        // A file of one volume, whatever is left in a dimension it says is out of use.
        for dimensions: [Int16] in [[4, 4, 5, 6, 1, 0, 0, 0], [3, 4, 5, 6, 9, 9, 9, 9], [0, 4, 5, 6, 9, 0, 0, 0]] {
            let header = try #require(AnalyzeImportHeader(analyze(dimensions)))
            #expect(header.frames == 6 && header.imageBytes == 4 * 5 * 6 * 2)
        }
        let largest = try #require(AnalyzeImportHeader(analyze([4] + [Int16](repeating: .max, count: 7), datatype: 64)))
        #expect(largest.imageBytes > 0)
    }

    @Test func aHeaderThatAsksForMoreBytesThanCanBeCountedDescribesNothing() {
        #expect(NIfTIImportRules.voxelBytes(dimensions: [4, 64, 64, 36, 200, 1, 1, 1], bytesPerVoxel: 2) == 58_982_400)
        #expect(NIfTIImportRules.voxelBytes(dimensions: [7] + [Int16](repeating: .max, count: 7), bytesPerVoxel: 2) == 0)
    }

    @Test func theFramesOfAnObliqueNIfTILieWhereTheViewerPlacesThemInEachVolume() {
        // Turned 30 degrees about x, slices 3 mm apart, first voxel at (10, 20, 30) RAS.
        let c = Float(cos(Double.pi / 6)), s = Float(sin(Double.pi / 6))
        let qform: [Float] = [1, 0, 0, 10, 0, c, -3 * s, 20, 0, s, 3 * c, 30]
        let place = { (slice: Int) in
            NIfTIImage.geometry(pixdim: SIMD3(1, 1, 3), units: 2, frame: slice, qform: qform, sform: nil)
        }
        let stack = VolumeStack(dimensions: [4, 8, 8, 4, 3, 1, 1, 1])
        let locations = NIfTIImportRules.sliceLocations(of: stack, place)
        #expect(locations.count == 12)
        for (frame, location) in locations.enumerated() {
            let expected = 30 + 3 * Double(c) * Double(frame % 4)
            #expect(abs(Double(location) - expected) < 1e-4)
        }
        #expect(SeriesSplitting.movieGroups(sliceLocations: locations) == [[0, 1, 2, 3], [4, 5, 6, 7], [8, 9, 10, 11]])
        // Without a transform there is only the spacing.
        let plain = NIfTIImportRules.sliceLocations(of: stack) {
            NIfTIImage.geometry(pixdim: SIMD3(1, 1, 3), units: 2, frame: $0, qform: nil, sform: nil)
        }
        #expect(plain == [0, 3, 6, 9, 0, 3, 6, 9, 0, 3, 6, 9])
    }
}
