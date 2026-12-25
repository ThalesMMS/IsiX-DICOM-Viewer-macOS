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
import IsiXSegmentation

@Suite struct SpineLevelsTests {
    private let key = MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "2", frameOfReferenceUID: "3", phase: 0)

    private func layer(repeatLevel: Bool = false) throws -> MaskLayer {
        let levels = [
            MaskLabel(value: 11, name: "vertebrae_L1", red: 1, green: 0, blue: 0),
            MaskLabel(value: 27, name: "body", red: 0, green: 1, blue: 0,
                      type: .init(value: "14293000", scheme: "SCT", meaning: "L2 vertebra")),
            MaskLabel(value: 7, name: "L4 vertebra", red: 0, green: 0, blue: 1)
        ]
        var bytes = Data(count: 5 * 5 * 6)
        bytes[12] = 11
        bytes[62] = 27
        bytes[137] = repeatLevel ? 27 : 7
        let volume = try MaskLabelVolume(columns: 5, rows: 5, slices: 6, storage: .uint8(bytes))
        let placement = MaskPlacement(orientation: [1,0,0,0,1,0], origins: [14,11,9,6,3,0].map { SIMD3(0,0,$0) },
                                      columnSpacing: 2, rowSpacing: 1)
        return try MaskLayer(name: "Spine", key: key, volume: volume, labels: levels, placement: placement)
    }

    @Test func relatedPlanesAndMissingLevel() throws {
        let source = try layer()
        let model = try SpineLevels(layer: source)
        #expect(source.physicalVoxelVolumes == [6,5,5,6,6,6])
        #expect(model.landmarks.map(\.center) == [SIMD3(4,2,14), SIMD3(4,2,9), SIMD3(4,2,0)])
        let sagittal = try #require(MaskSamplingPlane(origin: [4,0,15], orientation: [0,1,0,0,0,-1],
                                                    columnSpacing: 1, rowSpacing: 1, width: 6, height: 16))
        let other = MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "4", frameOfReferenceUID: "3", phase: 0)
        let markers = model.markers(on: sagittal, target: other)
        #expect(markers.map(\.text) == ["L1", "L1–L2", "L2", "L4"])
        #expect(markers.first?.point == SIMD2(2, 1))
        for invalid in [other.at(phase: 1), .init(studyInstanceUID: "1", seriesInstanceUID: "5", frameOfReferenceUID: "", phase: 0),
                        .init(studyInstanceUID: "1", seriesInstanceUID: "4", frameOfReferenceUID: "7", phase: 0),
                        .init(studyInstanceUID: "9", seriesInstanceUID: "4", frameOfReferenceUID: "3", phase: 0)] {
            #expect(model.markers(on: sagittal, target: invalid).isEmpty)
        }
        let gap = try #require(MaskSamplingPlane(origin: [0,0,11], orientation: [1,0,0,0,1,0],
                                               columnSpacing: 2, rowSpacing: 1, width: 5, height: 5))
        #expect(model.markers(on: gap, target: key).map(\.text) == ["L1–L2"])
        let oblique = try #require(MaskSamplingPlane(origin: [4,2,9], orientation: [1,0,1,0,1,0],
                                                   columnSpacing: 1, rowSpacing: 1, width: 1, height: 1))
        #expect(model.markers(on: oblique, target: key).map(\.text) == ["L2"])
    }

    @Test(arguments: [false, true])
    func reviewedComponentsConstrainDiscHeight(wide: Bool) throws {
        let w = 120, h = 160, depth = 3
        let l4 = wide ? 284 : 28, l5 = wide ? 283 : 27
        var voxels = [UInt16](repeating: 0, count: w * h * depth)
        for z in 0..<depth {
            for (rows, label) in [(20..<50, l4), (61..<87, l4), (97..<123, l5)] {
                for y in rows {
                    for x in 30..<64 { voxels[(z * h + y) * w + x] = UInt16(label) }
                }
            }
        }
        let bytes = wide ? voxels.withUnsafeBytes { Data($0) } : Data(voxels.map { UInt8($0) })
        let volume = try MaskLabelVolume(columns: w, rows: h, slices: depth, storage: wide ? .uint16(bytes) : .uint8(bytes))
        let placement = MaskPlacement(orientation: [0,1,0,0,0,-1], origins: (0..<depth).map { SIMD3(-Double($0),0,0) },
                                      columnSpacing: 1, rowSpacing: 1)
        let labels = [MaskLabel(value: l4, name: "vertebrae L4", red: 1, green: 0, blue: 0),
                      MaskLabel(value: l5, name: "vertebrae L5", red: 0, green: 1, blue: 0)]
        let source = try MaskLayer(name: "Spine", key: key, volume: volume, labels: labels, placement: placement)
        var review = try SpineLevels(layer: source)
        func selection() -> SpineLevels.LandmarkSelection { .init(layer: source, review: review) }
        func height(_ selected: SpineLevels.LandmarkSelection) throws -> Double {
            let target = try #require(MSKSpineLandmarks.targets(for: "sp.disc", levels: Set(selected.names.values)).first)
            let mask = try #require(try selected.mask(for: source))
            let proposal = try MSKSpineLandmarks.suggest(target, in: mask)
            let points = proposal.points.map { MSKLandmark(point: SIMD3(0, $0.x, -$0.y), normal: SIMD3(-1,0,0), calibrated: true) }
            return try #require(MSKMeasurement.named("sp.disc")?.compute(points)?.value)
        }

        #expect(selection().names[l4] == nil)
        review.revise(0, as: nil, hidden: false)
        let lower = selection()
        #expect(abs(try height(lower) - 10) < 0.001)
        review.revise(0, as: "L3", hidden: true)
        #expect(abs(try height(selection()) - 10) < 0.001)
        review.revise(0, as: "L3", hidden: false)
        #expect(selection().names[l4] == nil)
        review.revise(0, as: "L4", hidden: false)
        review.revise(1, as: nil, hidden: false)
        let upper = selection()
        #expect(upper.names == lower.names && upper != lower)
        #expect(abs(try height(upper) - 47) < 0.001)
        #expect(source.volume.storage.data == bytes)
        #expect(SpineLevels.LandmarkSelection(layer: source, review: nil).names == [l4: "L4", l5: "L5"])
    }

    /// A stray voxel named L3 lies between the L3 vertebra and L4.
    @Test func hidingAFragmentGivesTheLevelAndItsDiscBack() throws {
        var bytes = Data(count: 5 * 5 * 6)
        for (slice, column, label) in [(0, 2, 2), (1, 2, 3), (3, 4, 3), (5, 2, 4)] { bytes[slice * 25 + 10 + column] = UInt8(label) }
        let source = try MaskLayer(name: "Spine", key: key,
                                   volume: MaskLabelVolume(columns: 5, rows: 5, slices: 6, storage: .uint8(bytes)),
                                   labels: (2...4).map { MaskLabel(value: $0, name: "vertebrae_L\($0)", red: 1, green: 0, blue: 0) },
                                   placement: MaskPlacement(orientation: [1,0,0,0,1,0], origins: (0..<6).map { SIMD3(0, 0, 15 - 3 * Double($0)) },
                                                            columnSpacing: 1, rowSpacing: 1))
        let sagittal = try #require(MaskSamplingPlane(origin: [2,0,15], orientation: [0,1,0,0,0,-1],
                                                    columnSpacing: 1, rowSpacing: 1, width: 5, height: 16))
        var model = try SpineLevels(layer: source)
        func names() -> [String?] { model.landmarks.indices.map(model.displayed) }
        func discs() -> [String?] { model.landmarks.indices.map(model.interval) }
        #expect(model.landmarks.map(\.location.z) == [0, 1, 3, 5])
        #expect(names() == ["L2", nil, nil, "L4"] && discs() == [nil, nil, nil, nil] && model.suggestedL3 == nil)

        model.revise(2, as: "L3", hidden: true)
        #expect(names() == ["L2", "L3", nil, "L4"] && discs() == ["L2–L3", "L3–L4", nil, nil] && model.suggestedL3 == 1)
        let markers = model.markers(on: sagittal, target: key)
        #expect(markers.map(\.text) == ["L2", "L2–L3", "L3", "L3–L4", "L4"])
        // Midway between the vertebrae at 12 and 0 mm, not the fragment at 6.
        #expect(markers.first { $0.text == "L3–L4" }?.point == SIMD2(2, 9))

        // A visible landmark in doubt still leaves the discs around it unnamed.
        model.revise(2, as: nil, hidden: false)
        #expect(names() == ["L2", "L3", nil, "L4"] && discs() == ["L2–L3", nil, nil, nil])
        model.revise(2, as: "L3", hidden: false)
        #expect(names() == ["L2", nil, nil, "L4"] && discs() == [nil, nil, nil, nil] && model.suggestedL3 == nil)
    }

    @Test func duplicatesEditsAndRestore() throws {
        let original = try SpineLevels(layer: layer(repeatLevel: true))
        var changed = original
        #expect(changed.displayed(1) == nil)
        #expect(changed.displayed(2) == nil)
        #expect(changed.interval(after: 0) == nil)
        changed.revise(2, as: "L3", hidden: false)
        #expect(changed.interval(after: 0) == "L1–L2")
        #expect(changed.interval(after: 1) == "L2–L3")
        #expect(changed.landmarks[2].original == "L2")
        changed.revise(1, as: "L2", hidden: true)
        #expect(changed.interval(after: 0) == nil && changed.interval(after: 1) == nil)
        changed = original
        #expect(changed.displayed(2) == nil)
        #expect(SpineLevels.level(.init(value: 1, name: "T1", red: 1, green: 0, blue: 0)) == nil)
    }
}
