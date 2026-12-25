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

@Suite struct MaskLabelNavigationTests {
    private func layer(id: UUID = UUID(), phase: Int = 1, uid: String = "1.2.4") throws -> MaskLayer {
        let key = MaskVolumeKey(studyInstanceUID: "1.2", seriesInstanceUID: uid, frameOfReferenceUID: "1.2.3", phase: phase)
        let placement = MaskPlacement(orientation: [0.8,0.6,0,-0.6,0.8,0],
                                      origins: (0..<6).map { SIMD3(4, 2, Double(20 - $0 * 2)) },
                                      columnSpacing: 0.5, rowSpacing: 3)
        var values = Array(repeating: UInt16(0), count: 6 * 25)
        for z in [4, 5] {
            for offset in [7,11,13,17] { values[z * 25 + offset] = 500 }
        }
        values[12] = 500
        let volume = try MaskLabelVolume(columns: 5, rows: 5, slices: 6, storage: .uint16(values.withUnsafeBytes { Data($0) }))
        let labels = [500,21].map { MaskLabel(value: $0, name: "Region \($0)", red: 0.8, green: 0.3, blue: 0.1) }
        return try MaskLayer(id: id, name: "test", key: key, volume: volume, labels: labels, placement: placement)
    }

    @Test func maximumAreaInsideAndObliquePosition() throws {
        let original = try layer()
        let index = try MaskLabelNavigation(layer: original)
        let label = try #require(MaskLabelBrowsing.labels(original.labels, matching: "500").first)
        let target = try #require(try index.target(label: label.value, layer: original))
        #expect(target.slice == 4 && target.areaMM2 == 6)
        #expect(target.column == 1 && target.row == 2)
        let point = try #require(original.patientPosition(column: target.column, row: target.row, slice: target.slice))
        #expect(abs(point.x - 0.8) < 0.00001 && abs(point.y - 7.1) < 0.00001 && point.z == 12)
        #expect(try index.target(label: 21, layer: original) == nil)
        #expect(try index.target(label: 0, layer: original) == nil)
        #expect(try index.target(label: 65536, layer: original) == nil)
    }

    @Test func explicitSliceAndObjectIdentity() throws {
        var original = try layer()
        original.markRead(from: "1.2.5", complete: false, instance: "1.2.5.8")
        let index = try MaskLabelNavigation(layer: original)
        let target = try #require(try index.target(label: 500, layer: original, slice: 0))
        #expect(target.slice == 0 && target.areaMM2 == 1.5 && target.column == 2 && target.row == 2)
        #expect(try index.target(label: 500, layer: original, slice: 2) == nil)
        #expect(try index.target(label: 500, layer: original, slice: -1) == nil)
        #expect(try index.target(label: 500, layer: original, slice: 6) == nil)
        try original.update(opacity: 0.2)
        #expect(original.segmentationInstanceUID == "1.2.5.8")
        try original.replace(slices: 4..<5, with: .uint16(Data(count: 50)))
        #expect(original.segmentationInstanceUID == nil)
    }

    @Test func indexRejectsChangedVoxelPhaseSeriesAndLayer() throws {
        var original = try layer()
        let index = try MaskLabelNavigation(layer: original)
        #expect(try !index.matches(layer()))
        #expect(try !index.matches(layer(id: original.id, phase: 0)))
        #expect(try !index.matches(layer(id: original.id, uid: "1.2.5")))
        try original.update(opacity: 0, isVisible: false)
        #expect(index.matches(original))
        try original.replace(slices: 4..<5, with: .uint16(Data(count: 50)))
        #expect(try index.target(label: 500, layer: original) == nil)
        #expect(try MaskLabelNavigation(layer: original).target(label: 500, layer: original)?.slice == 5)
    }

    @Test func byteLayerCanNavigateWithoutInventingGeometry() throws {
        let original = try layer()
        let volume = try MaskLabelVolume(columns: 2, rows: 2, slices: 2, storage: .uint8(Data([0,0,0,0,0,0,21,0])))
        let flat = try MaskLayer(name: "Flat", key: original.key, volume: volume, labels: [original.labels[0]])
        let t = try #require(try MaskLabelNavigation(layer: flat).target(label: 21, layer: flat))
        #expect(t.column == 0 && t.row == 1 && t.slice == 1 && t.areaMM2 == nil)
        #expect(flat.patientPosition(column: 0, row: 1, slice: 1) == nil)
    }
}
