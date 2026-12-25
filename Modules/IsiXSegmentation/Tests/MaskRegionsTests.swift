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
import IsiXSegmentation

@Suite struct MaskRegionsTests {
    private func layer(_ names: [String], _ bytes: [UInt8], phase: Int = 0) throws -> MaskLayer {
        let key = MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "2", frameOfReferenceUID: "3", phase: phase)
        let placement = MaskPlacement(orientation: [1,0,0,0,1,0], origins: [[0,0,5],[0,0,3],[0,0,0]],
                                      columnSpacing: 0.5, rowSpacing: 2)
        let labels = names.enumerated().map { index, name in
            MaskLabel(value: index + 1, name: name, red: 1, green: 0, blue: 0)
        }
        let volume = try MaskLabelVolume(columns: 3, rows: 1, slices: 3, storage: .uint8(Data(bytes)))
        return try MaskLayer(name: "organs", key: key, volume: volume, labels: labels, placement: placement)
    }

    @Test func liverSegmentsUnionAndCoverage() throws {
        let names = (1...8).map { "liver_segment_\($0)" }
        var liver = try layer(names, [1,2,3,4,5,6,7,8,0])
        let organ = try layer(["Liver"], [1,1,1,1,1,1,1,0,1])
        let second = try layer(["Liver segment 1"], [1,0,0,0,1,0,0,0,0])
        let review = try MaskRegions(.liver, layers: [liver, second, organ])
        #expect(review.sources.count == 10)
        #expect(review.union.voxels == 8)
        #expect(abs(review.union.volumeML - 0.0195) < 1e-10)
        #expect(review.measures[1]?.voxels == 2)
        #expect(review.measures[8]?.volumeML == 0.003)
        #expect(review.overlap.voxels == 1)
        #expect(review.unassigned?.volumeML == 0.003)
        #expect(review.outside?.volumeML == 0.003)
        try liver.update(opacity: 0.2, isVisible: false)
        let hidden = try MaskRegions(.liver, layers: [liver, second, organ])
        #expect(hidden.union.volumeML == review.union.volumeML)
        let empty = try MaskRegions(.liver, layers: [layer(names, [1,2,3,4,5,6,7,7,0])])
        #expect(empty.measures[8]?.voxels == 0)
        #expect(empty.unassigned == nil)
        #expect(!MaskRegions.Study.liver.supports(try layer(["region"], Array(repeating: 1, count: 9))))
        let incompatible = try layer(["Liver"], Array(repeating: 1, count: 9), phase: 1)
        #expect(throws: MaskRegions.Failure.incompatible) { try MaskRegions(.liver, layers: [liver, incompatible]) }
    }

    @Test func lungUnionStrictBoundaryAndSides() throws {
        let labels = ["lung_upper_lobe_left", "Left lower lobe of lung", "Right upper lung lobe",
                      "Middle lobe of right lung", "lung_lower_lobe_right"]
        let source = try layer(labels, [1,1,2,3,4,4,5,5,0])
        let hu = [[Float(-951), -950, -949], [-951, -950, -949], [-951, -950, -949]].map { plane in
            plane.withUnsafeBytes { Data($0) }
        }
        let review = try MaskRegions(.lung, layers: [source], calibratedHU: hu)
        #expect(review.union.voxels == 8)
        #expect(review.union.lowAttenuationPercent == 37.5)
        #expect(review.measures[1]?.lowAttenuationPercent == 50)
        #expect(review.measures[2]?.lowAttenuationPercent == 0)
        #expect(review.measures[6]?.voxels == 3)
        #expect(review.measures[7]?.voxels == 5)
        #expect(review.measures[7]?.lowAttenuationPercent == 40)
        #expect(review.measures[6]?.volumeML == 0.006)
        #expect(abs((review.measures[7]?.volumeML ?? 0) - 0.0135) < 1e-10)
        let uncalibrated = try MaskRegions(.lung, layers: [source])
        #expect(uncalibrated.union.lowAttenuationPercent == nil)
        let global = try layer(["Whole lung"], [1,1,1,1,1,1,1,1,1])
        let only = try MaskRegions(.lung, layers: [global], calibratedHU: hu)
        #expect(only.measures[1] == nil && only.measures[7] == nil)
        #expect(only.union.lowAttenuationPercent == 100.0 / 3)
        let left = try layer(["Left lung", "Right lung"], [1,1,1,0,0,0,0,0,0])
        let sides = try MaskRegions(.lung, layers: [left], calibratedHU: hu)
        #expect(sides.measures[7]?.lowAttenuationPercent == nil)
        let merged = try MaskRegions(.lung, layers: [source, left], calibratedHU: hu)
        #expect(merged.measures[6]?.voxels == 3 && merged.union.voxels == 8)
        var invalid = hu
        invalid[0] = [Float.nan, -950, -949].withUnsafeBytes { Data($0) }
        let broken = try MaskRegions(.lung, layers: [source], calibratedHU: invalid)
        #expect(broken.union.lowAttenuationPercent == nil)
        #expect(broken.measures[7]?.lowAttenuationPercent == 40)
    }

    @Test func thoracicReportPreservesWarningsAndUnfilteredMetrics() throws {
        let data = Data(#"{"status":"ok","analysis":"parenchyma","messages":["Thin slices required"],"metrics":[{"region":"Whole lung","value":37.5,"unit":"%","key":"LAA950"},{"region":"Whole lung","value":0,"unit":"%","key":"LAA950F"}]}"#.utf8)
        let imported = try LungDensityReport(data)
        #expect(imported.messages == ["Thin slices required"])
        #expect(imported.percentages.map(\.value) == [37.5])
    }
}
