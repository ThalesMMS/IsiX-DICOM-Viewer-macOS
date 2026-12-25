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
@testable import IsiXSegmentation

@Suite struct VentricularProfileTests {
    private static let key = MaskVolumeKey(studyInstanceUID: "1.2", seriesInstanceUID: "1.2.3",
                                           frameOfReferenceUID: "1.2.4", phase: 0)

    private static var labels: [MaskLabel] {
        let parts = ["frontal_horn", "occipital_horn", "body", "temporal_horn", "trigone"]
        let names = ["left", "right"].flatMap { side in parts.map { "ventricle_\($0)_\(side)" } }
            + ["third_ventricle", "fourth_ventricle"]
        let paired = ["30399003", "52943005", "34803007", "53118009", "217"]
        let codes = paired + paired + ["49841001", "35918002"]
        return names.indices.map { i in
            MaskLabel(value: i + 1, name: names[i], red: 0, green: 0, blue: 1,
                      category: .init(value: "123037004", scheme: "SCT", meaning: "Anatomical Structure"),
                      type: .init(value: codes[i], scheme: codes[i] == "217" ? "NEU" : "SCT", meaning: names[i]))
        }
    }

    /// 9 x 8 pixels with 1.5 cubic millimetres per voxel. In patient space,
    /// two voxels of each left part and one of each right part at z = 2 mm.
    private static func layer(reversed: Bool = false, wide: Bool = false, swapped: Bool = false) throws -> MaskLayer {
        let depths = reversed ? [8, 6, 4, 2, 0] : [0, 2, 4, 6, 8]
        let origins = depths.map { SIMD3(-2.0, 0, Double($0)) }
        let placement = try #require(MaskPlacement(orientation: [1,0,0,0,1,0], origins: origins,
                                                   columnSpacing: 0.5, rowSpacing: 1.5))
        var pixels = [UInt8](repeating: 0, count: 9 * 8 * 5)
        let start = (reversed ? 3 : 1) * 72
        for y in 1...5 {
            let row = start + y * 9
            pixels[row + 6] = UInt8(swapped ? y + 5 : y)
            pixels[row + 7] = pixels[row + 6]
            pixels[row + 2] = UInt8(swapped ? y : y + 5)
        }
        pixels[start + 22] = 11
        pixels[start + 40] = 12
        let storage: MaskLabelVolume.Storage = wide
            ? .uint16(pixels.map(UInt16.init).withUnsafeBytes { Data($0) }) : .uint8(Data(pixels))
        let volume = try MaskLabelVolume(columns: 9, rows: 8, slices: 5, storage: storage)
        return try MaskLayer(name: "ventricle_parts", key: key, volume: volume, labels: labels, placement: placement)
    }

    private static func measure(_ layer: MaskLayer) throws -> VentricularProfile.Measurements {
        let profile = try #require(VentricularProfile(layer: layer, modality: "CT"))
        return try #require(try MaskLabelStatistics.ventricles(in: layer, profile: profile))
    }

    @Test(arguments: [false, true], [false, true])
    func sideAndVolumeSurviveSliceOrderAndCoronalResampling(reversed: Bool, wide: Bool) throws {
        let layer = try Self.layer(reversed: reversed, wide: wide)
        let profile = try #require(VentricularProfile(layer: layer, modality: "CT"))
        #expect(profile.sides == [.left, .right, .midline])
        #expect(profile.side(of: 2) == .left)
        #expect(profile.side(of: 7) == .right)
        #expect(profile.side(of: 12) == .midline)
        let result = try Self.measure(layer)
        #expect(result.missing.isEmpty)
        #expect(!result.touchesBoundary && !result.checkLaterality)
        #expect(abs(try #require(result.millilitres(for: .left)) - 0.015) < 1e-12)
        #expect(abs(try #require(result.millilitres(for: .right)) - 0.0075) < 1e-12)
        #expect(result.millilitres(for: .midline) == 0.003)
        #expect(abs(try #require(result.leftMinusRight) - 0.0075) < 1e-12)
        let nav = try MaskLabelNavigation(layer: layer)
        let target = try #require(try nav.target(label: 1, layer: layer))
        #expect(target.slice == (reversed ? 3 : 1))
        #expect(target.areaMM2 == 1.5)
        let coronal = try #require(MaskSamplingPlane(origin: SIMD3(2, 1.5, 0), orientation: [-1,0,0,0,0,1],
                                                     columnSpacing: 0.5, rowSpacing: 2, width: 9, height: 5))
        let plane = try #require(layer.grid?.sample(layer.volume, on: coronal))
        let row = wide ? plane.withUnsafeBytes { $0.bindMemory(to: UInt16.self).map(Int.init) } : plane.map(Int.init)
        #expect(Array(row[9..<18]) == [0, 1, 1, 0, 0, 0, 6, 0, 0])
    }

    @Test func editingInvalidatesTheOldProfileAndKeepsSegmentTerminology() throws {
        var layer = try Self.layer()
        let original = layer
        let profile = try #require(VentricularProfile(layer: layer, modality: "CT"))
        var change = Data(layer.volume.plane(1))
        change[16] = 0
        try layer.replace(slices: 1..<2, with: .uint8(change))
        #expect(try MaskLabelStatistics.ventricles(in: layer, profile: profile) == nil)
        #expect(try Self.measure(original).millilitres[1] == 0.003)
        let updated = try Self.measure(layer)
        #expect(updated.millilitres[1] == 0.0015)
        let labels = MaskSegmentPlan.segments(of: layer.labels).map {
            MaskSegmentDescription(number: $0.number, name: $0.label.name, cielab: $0.cielab,
                                   category: $0.category, type: $0.type).label
        }
        let restored = try MaskLayer(name: "SEG", key: layer.key, volume: layer.volume,
                                     labels: labels, placement: layer.placement)
        #expect(try Self.measure(restored).millilitres == updated.millilitres)
        #expect(labels.map(\.name) == original.labels.map(\.name))
    }

    @Test func missingOrTruncatedMapsAndSideConflictsCannotDriveTheDifference() throws {
        var layer = try Self.layer()
        var part = Data(layer.volume.plane(1))
        part[22] = 0
        try layer.replace(slices: 1..<2, with: .uint8(part))
        let partial = try Self.measure(layer)
        #expect(partial.missing == [11])
        #expect(partial.leftMinusRight == nil)
        try layer.replace(slices: 0..<1, with: .uint8(Data([11] + [UInt8](repeating: 0, count: 71))))
        let edge = try Self.measure(layer)
        #expect(edge.missing.isEmpty && edge.touchesBoundary)
        #expect(edge.leftMinusRight == nil)
        let swapped = try Self.measure(Self.layer(swapped: true))
        #expect(swapped.checkLaterality && swapped.leftMinusRight == nil)
        #expect(swapped.millilitres[1] == 0.0015)
    }

    @Test func noInferenceFromNumbersOrAnUncalibratedGrid() throws {
        var layer = try Self.layer()
        #expect(VentricularProfile(layer: layer, modality: "MR") == nil)
        let noGrid = try MaskLayer(name: "Missing calibration", key: Self.key, volume: layer.volume, labels: layer.labels)
        let profile = try #require(VentricularProfile(layer: noGrid, modality: "CT"))
        #expect(try MaskLabelStatistics.ventricles(in: noGrid, profile: profile) == nil)
        var label = layer.labels[0]
        label.name = "ventricle_frontal_horn_right"
        try layer.update(labels: [label])
        #expect(VentricularProfile(layer: layer, modality: "CT") == nil)
        label = Self.labels[0]
        label.type?.value = "0"
        try layer.update(labels: [label])
        #expect(VentricularProfile(layer: layer, modality: "CT") == nil)
    }

    @Test func overlappingWholeBrainAndUndeclaredVoxelsDoNotInflateTheSums() throws {
        var layer = try Self.layer()
        let data = Data(repeating: 90, count: 9 * 8 * 5)
        let brain = try MaskLayer(name: "total", key: layer.key,
                                  volume: MaskLabelVolume(columns: 9, rows: 8, slices: 5, storage: .uint8(data)),
                                  labels: [MaskLabel(value: 90, name: "brain", red: 0, green: 1, blue: 0)],
                                  placement: layer.placement)
        var store = MaskLayerStore()
        try store.add(brain)
        try store.add(layer)
        let candidates = store.layers(on: Self.key).filter { VentricularProfile(layer: $0, modality: "CT") != nil }
        #expect(candidates.map(\.id) == [layer.id])
        let measured = try Self.measure(try #require(candidates.first))
        #expect(abs(measured.millilitres.values.reduce(0, +) - 0.0255) < 1e-12)
        try layer.replace(slices: 1..<2, with: .uint8(Data(repeating: 90, count: 72)))
        let profile = try #require(VentricularProfile(layer: layer, modality: "CT"))
        #expect(try MaskLabelStatistics.ventricles(in: layer, profile: profile) == nil)
    }
}
