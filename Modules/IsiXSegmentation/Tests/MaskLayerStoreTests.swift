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

@Suite struct MaskLayerStoreTests {
    private static let series = MaskVolumeKey(studyInstanceUID: "1.2", seriesInstanceUID: "1.2.3", frameOfReferenceUID: "1.2.9", phase: 0)

    /// A volume of `slices` slices of 4 x 3 whose voxel (c, r, s) holds (s * 12 + r * 4 + c) % 101.
    private static func volume(slices: Int = 5, wide: Bool = false) throws -> MaskLabelVolume {
        let values = (0..<(slices * 12)).map { $0 % 101 }
        let storage: MaskLabelVolume.Storage = wide
            ? .uint16(values.map { UInt16($0 * 600) }.withUnsafeBytes { Data($0) })
            : .uint8(Data(values.map(UInt8.init)))
        return try MaskLabelVolume(columns: 4, rows: 3, slices: slices, storage: storage)
    }

    private static func labels(_ count: Int) -> [MaskLabel] {
        (1...count).map { MaskLabel(value: $0, name: "label \($0)", red: 1, green: Double($0) / Double(count), blue: 0) }
    }

    private static func place(_ slice: Int, slices: Int = 5) -> MaskImagePlace {
        MaskImagePlace(slice: slice, sliceCount: slices, columns: 4, rows: 3, origin: SIMD3(0, 0, Double(slice) * 2.5),
                       orientation: [1, 0, 0, 0, 1, 0])
    }

    private static func placement(slices: Int = 5) -> MaskPlacement? {
        MaskPlacement(orientation: [1, 0, 0, 0, 1, 0], origins: (0..<slices).map { SIMD3(0, 0, Double($0) * 2.5) })
    }

    @Test func volumeAdoptsItsBytesAndChecksItsSize() throws {
        // Planes larger than the few bytes Data keeps inline, as every real one is.
        let bytes = Data((0..<160).map { UInt8($0 % 101) })
        let large = try MaskLabelVolume(columns: 8, rows: 4, slices: 5, storage: .uint8(bytes))
        #expect(large.planeByteCount == 32 && large.bytesPerLabel == 1)
        #expect(Array(large.plane(2)) == Array(bytes[64..<96]))
        // The volume adopts the bytes, and a plane is a view of them, not a copy.
        let start = bytes.withUnsafeBytes { UInt(bitPattern: $0.baseAddress!) }
        #expect(large.storage.data.withUnsafeBytes { UInt(bitPattern: $0.baseAddress!) } == start)
        #expect(large.plane(2).withUnsafeBytes { UInt(bitPattern: $0.baseAddress!) } == start + 64)
        #expect(throws: MaskLayerError.dimensionMismatch) {
            try MaskLabelVolume(columns: 4, rows: 3, slices: 5, storage: .uint8(Data(count: 59)))
        }
        #expect(throws: MaskLayerError.dimensionMismatch) {
            try MaskLabelVolume(columns: 4, rows: 3, slices: 5, storage: .uint16(Data(count: 60)))
        }
        #expect(throws: MaskLayerError.dimensionMismatch) {
            try MaskLabelVolume(columns: 0, rows: 3, slices: 5, storage: .uint8(Data()))
        }
        #expect(MaskLabelVolume.byteCount(columns: Int.max, rows: 2, slices: 1, bytesPerLabel: 1) == nil)
        // 512 x 512 x 500: 125 MiB at eight bits, 250 at sixteen.
        #expect(MaskLabelVolume.byteCount(columns: 512, rows: 512, slices: 500, bytesPerLabel: 1) == 125 << 20)
        #expect(MaskLabelVolume.byteCount(columns: 512, rows: 512, slices: 500, bytesPerLabel: 2) == 250 << 20)
    }

    @Test func slicesAreReplacedWholeAndInTheirKind() throws {
        var volume = try Self.volume()
        let wide = try Self.volume(wide: true)
        #expect(Array(wide.plane(1)).count == 24)
        try volume.replace(slices: 1..<3, with: .uint8(Data(repeating: 7, count: 24)))
        #expect(Array(volume.plane(1)) == [UInt8](repeating: 7, count: 12))
        #expect(Array(volume.plane(2)) == [UInt8](repeating: 7, count: 12))
        #expect(Array(volume.plane(3)) == (36..<48).map { UInt8($0 % 101) })
        #expect(throws: MaskLayerError.dimensionMismatch) { try volume.replace(slices: 4..<6, with: .uint8(Data(count: 24))) }
        #expect(throws: MaskLayerError.dimensionMismatch) { try volume.replace(slices: 0..<1, with: .uint16(Data(count: 24))) }
        #expect(throws: MaskLayerError.dimensionMismatch) { try volume.replace(slices: 0..<1, with: .uint8(Data(count: 11))) }
        #expect(throws: MaskLayerError.dimensionMismatch) { try volume.replace(slices: 2..<2, with: .uint8(Data())) }
    }

    @Test func onlyAnUnchangedCompleteMaskCanCertifyMeasurements() throws {
        var layer = try MaskLayer(name: "A", key: Self.series, volume: Self.volume(), labels: Self.labels(100))
        layer.markRead(from: "R", complete: false)
        #expect(layer.currentSeriesInstanceUID == nil)
        #expect(layer.segmentationSeriesInstanceUID == "R")
        layer.markRead(from: "R", complete: true, tracking: [1:"1.2.345",2:"1.2.3",3:"1.2.3",4:"bad",5:"1.2.03"])
        #expect(layer.trackingUIDs == [1:"1.2.345"])
        #expect(layer.currentSeriesInstanceUID == "R")
        let original = layer
        var presentation = layer.labels[0]
        presentation.isVisible = false
        presentation.opacity = 0.8
        try layer.update(opacity: 0.9, labels: [presentation])
        #expect(layer.trackingUIDs == [1:"1.2.345"])
        #expect(layer.currentSeriesInstanceUID == "R")
        layer.markSaved(as: "S", labelMap: false, snapshot: original)
        #expect(layer.trackingUIDs.isEmpty)
        #expect(layer.currentSeriesInstanceUID == "S")
        #expect(throws: MaskLayerError.dimensionMismatch) {
            try layer.replace(slices: 0..<1, with: .uint8(Data(count: 11)))
        }
        #expect(layer.currentSeriesInstanceUID == "S")
        var plane = Array(layer.volume.plane(0))
        plane.swapAt(1, 2)
        try layer.replace(slices: 0..<1, with: .uint8(Data(plane)))
        layer.markSaved(as: "old", labelMap: true, snapshot: original)
        #expect(layer.currentSeriesInstanceUID == nil)
        #expect(MaskSegmentationListing.loadedSeries(of: [layer]) == ["R", "S"])
        let edited = layer
        layer.markSaved(as: "new", labelMap: true, snapshot: edited)
        layer.markSaved(as: "old", labelMap: true, snapshot: original)
        #expect(layer.currentSeriesInstanceUID == "new" && layer.savedSeriesInstanceUID == "new")
        #expect(layer.segmentationSeriesInstanceUID == "new")
        presentation.name = "Different target"
        try layer.update(labels: [presentation])
        layer.markSaved(as: "former", labelMap: false, snapshot: edited)
        #expect(layer.currentSeriesInstanceUID == nil)
        #expect(layer.savedSeriesInstanceUID == "new")
    }

    @Test func anEditKeepsTheAlgorithmAsTheOriginOfTheSegment() throws {
        let automatic = MaskSegmentAlgorithm(name: "organs", version: "2.1", kind: .automatic)
        let drawn = MaskSegmentAlgorithm(name: "brush", version: nil, kind: .manual)
        let made = [1: automatic, 2: drawn, 3: AnatomyReviewRecord.algorithm]
        let edited = [1: MaskSegmentAlgorithm(name: "organs", version: "2.1", kind: .semiautomatic), 2: drawn]
        var read = try MaskLayer(name: "A", key: Self.series, volume: Self.volume(), labels: Self.labels(100))
        read.markRead(from: "R", complete: true, algorithms: made)
        #expect(read.segmentAlgorithms == made)

        // Saving it says what the file says, and showing it otherwise changes nothing.
        var layer = read
        try layer.update(opacity: 0.4)
        layer.markSaved(as: "S", labelMap: false, snapshot: read, algorithms: made)
        #expect(layer.segmentAlgorithms == made)

        try layer.replace(slices: 0..<1, with: .uint8(Data(count: 12)))
        #expect(layer.segmentAlgorithms == edited)
        var renamed = read, label = read.labels[0]
        label.name = "another structure"
        try renamed.update(labels: [label])
        #expect(renamed.segmentAlgorithms == edited)

        // One of the layers of a segmentation whose segments overlap.
        var part = try MaskLayer(name: "A", key: Self.series, volume: Self.volume(), labels: Self.labels(100))
        part.markRead(from: "R", complete: false, tracking: [1: "1.2.345"], algorithms: made)
        #expect(part.segmentAlgorithms == made && part.trackingUIDs.isEmpty && part.currentSeriesInstanceUID == nil)
    }

    @Test func paletteHoldsVisibleLabelsTimesTheLayerOpacity() throws {
        var labels = Self.labels(100)
        labels[6].isVisible = false
        labels[9].opacity = 0.5
        let palette = MaskPalette(labels: labels, layerOpacity: 0.8)
        #expect(palette.rows == 1 && palette.bytes.count == 1024)
        #expect(palette.colour(of: 0) == [0, 0, 0, 0])
        #expect(palette.colour(of: 7) == [0, 0, 0, 0])
        #expect(palette.colour(of: 1) == [255, 3, 0, 204])
        #expect(palette.colour(of: 10) == [255, 26, 0, 102])
        #expect(palette.colour(of: 100) == [255, 255, 0, 204])
        #expect(palette.colour(of: 101) == [0, 0, 0, 0])
        // Sixteen-bit labels: one row of 256 values up to the largest.
        let wide = MaskPalette(labels: [MaskLabel(value: 600, name: "a", red: 0, green: 0, blue: 1)], layerOpacity: 1)
        #expect(wide.rows == 3 && wide.colour(of: 600) == [0, 0, 255, 255] && wide.colour(of: 70_000) == [0, 0, 0, 0])
        #expect(MaskPalette(labels: [], layerOpacity: 1).rows == 1)
    }

    @Test func labelsAreCheckedBeforeAnything() {
        let bad: [([MaskLabel], String)] = [
            ([MaskLabel(value: 0, name: "", red: 0, green: 0, blue: 0)], "Label 0 is outside 1...255; 0 is the background."),
            ([MaskLabel(value: 256, name: "", red: 0, green: 0, blue: 0)], "Label 256 is outside 1...255; 0 is the background."),
            (Self.labels(2) + [MaskLabel(value: 2, name: "", red: 0, green: 0, blue: 0)], "Label 2 is given more than once."),
            ([MaskLabel(value: 3, name: "", red: 1.5, green: 0, blue: 0)], "A colour component of label 3 is not between 0 and 1."),
            ([MaskLabel(value: 3, name: "", red: 1, green: .nan, blue: 0)], "A colour component of label 3 is not between 0 and 1."),
            ([MaskLabel(value: 4, name: "", red: 0, green: 0, blue: 0, opacity: -0.1)], "The opacity of label 4 is not between 0 and 1."),
        ]
        for (labels, reason) in bad {
            #expect(MaskPalette.problem(with: labels, maximumLabel: 255) == reason)
        }
        #expect(MaskPalette.problem(with: [MaskLabel(value: 65535, name: "", red: 0, green: 0, blue: 0)], maximumLabel: 65535) == nil)
    }

    @Test func storeKeepsFourLayersByVolumeInTheirOrder() throws {
        var store = MaskLayerStore()
        let phases = (0..<3).map { Self.series.at(phase: $0) }
        let first = try MaskLayer(name: "a", key: phases[0], volume: Self.volume(), labels: Self.labels(100))
        let second = try MaskLayer(name: "b", key: phases[1], volume: Self.volume(), labels: Self.labels(3))
        let third = try MaskLayer(name: "c", key: phases[0], volume: Self.volume(wide: true), labels: [])
        let fourth = try MaskLayer(name: "d", key: phases[2], volume: Self.volume(), labels: [])
        for layer in [first, second, third, fourth] { try store.add(layer) }
        #expect(store.layers.map(\.name) == ["a", "b", "c", "d"])
        #expect(store.layers(on: phases[0]).map(\.name) == ["a", "c"])
        #expect(throws: MaskLayerError.tooManyLayers(maximum: 4)) {
            try store.add(MaskLayer(name: "e", key: phases[0], volume: Self.volume(), labels: []))
        }
        #expect(throws: MaskLayerError.invalidValue("The layer is laid already.")) {
            var other = MaskLayerStore()
            try other.add(first)
            try other.add(first)
        }
        try store.remove(second.id)
        #expect(store.layers.map(\.name) == ["a", "c", "d"] && store.layers(on: phases[1]).isEmpty)
        #expect(throws: MaskLayerError.layerNotFound) { try store.remove(second.id) }
        #expect(throws: MaskLayerError.layerNotFound) { try store.modify(second.id) { $0.name = "x" } }
    }

    @Test func volumeIsolationRestoresOverlappingLayersAndRetainsPresentationEdits() throws {
        var store = MaskLayerStore()
        let front = try MaskLayer(name: "front", key: Self.series, volume: Self.volume(), labels: Self.labels(51))
        var labels = Self.labels(51)
        labels[0].isVisible = false
        let back = try MaskLayer(name: "back", key: Self.series, volume: Self.volume(), labels: labels, isVisible: false)
        let other = try MaskLayer(name: "phase", key: Self.series.at(phase: 1), volume: Self.volume(), labels: labels)
        for layer in [front, back, other] { try store.add(layer) }
        store.setHidden(true)

        try store.isolateInVolume(layer: back.id, labels: [1, 51])
        #expect(store.volumeIsolation == back.id && !store.isHidden)
        #expect(store.visibleLayers(on: Self.series).map(\.id) == [back.id])
        #expect(store.planes(on: Self.series, at: Self.place(0)).map(\.planeKey) == [back.plane(0).planeKey])
        #expect(store.visibleLayers(on: other.key).map(\.id) == [other.id])
        let selected = try #require(store.layer(back.id))
        #expect(selected.labels.filter(\.isVisible).map(\.value) == [1, 51])
        var updated = selected.labels[0]
        updated.opacity = 0.3
        updated.blue = 0.7
        try store.modify(back.id) { try $0.update(labels: [updated]) }
        #expect(throws: MaskLayerError.self) { try store.isolateInVolume(layer: front.id, labels: [52]) }
        #expect(store.volumeIsolation == back.id && store.layer(front.id)?.isVisible == false)

        try store.isolateInVolume(layer: front.id, labels: [51])
        #expect(store.visibleLayers(on: Self.series).map(\.id) == [front.id])
        try store.isolateInVolume(layer: front.id, labels: nil)
        #expect(store.volumeIsolation == nil && store.isHidden)
        #expect(store.layer(front.id)?.labels == front.labels)
        let restored = try #require(store.layer(back.id))
        #expect(!restored.isVisible && !restored.labels[0].isVisible)
        #expect(restored.labels[0].opacity == 0.3 && restored.labels[0].blue == 0.7)
        #expect(restored.labels[50] == labels[50] && restored.voxelKey == back.voxelKey)
    }

    @Test func volumeIsolationEndsWhenSelectionIsRemovedOrSeriesChanges() throws {
        var store = MaskLayerStore()
        let a = try MaskLayer(name: "a", key: Self.series, volume: Self.volume(), labels: Self.labels(51))
        let b = try MaskLayer(name: "b", key: Self.series, volume: Self.volume(), labels: Self.labels(51))
        let c = try MaskLayer(name: "c", key: Self.series, volume: Self.volume(), labels: Self.labels(51))
        try store.add(a)
        try store.add(b)
        try store.isolateInVolume(layer: a.id, labels: [1])
        try store.add(c)
        #expect(store.visibleLayers(on: Self.series).map(\.id) == [a.id])
        try store.remove(b.id)
        try store.remove(a.id)
        #expect(store.volumeIsolation == nil && store.layer(c.id)?.isVisible == true)
        try store.isolateInVolume(layer: c.id, labels: [51])
        let other = MaskVolumeKey(studyInstanceUID: "1.2", seriesInstanceUID: "1.2.4", frameOfReferenceUID: "1.2.9", phase: 0)
        store.detach(keepingSeriesOf: [other])
        #expect(store.volumeIsolation == nil && store.isEmpty)
        let replacement = try MaskLayer(name: "d", key: other, volume: Self.volume(), labels: Self.labels(51), isVisible: false)
        try store.add(replacement)
        store.setHidden(true)
        try store.isolateInVolume(layer: replacement.id, labels: nil)
        #expect(!store.isHidden && store.visibleLayers(on: other).map(\.id) == [replacement.id])
    }

    @Test func aChangeOfSeriesDetachesTheOtherSeries() throws {
        var store = MaskLayerStore()
        let other = MaskVolumeKey(studyInstanceUID: "1.2", seriesInstanceUID: "1.2.4", frameOfReferenceUID: "1.2.9", phase: 0)
        try store.add(MaskLayer(name: "phase 0", key: Self.series, volume: Self.volume(), labels: []))
        try store.add(MaskLayer(name: "phase 1", key: Self.series.at(phase: 1), volume: Self.volume(), labels: []))
        try store.add(MaskLayer(name: "other", key: other, volume: Self.volume(), labels: []))
        // Another phase of the same series keeps both phases' layers.
        #expect(store.detach(keepingSeriesOf: [Self.series.at(phase: 1)]).map(\.name) == ["other"])
        #expect(store.layers.map(\.name) == ["phase 0", "phase 1"])
        #expect(store.detach(keepingSeriesOf: [other]).map(\.name) == ["phase 0", "phase 1"])
        #expect(store.isEmpty)
        try store.add(MaskLayer(name: "again", key: other, volume: Self.volume(), labels: []))
        #expect(store.detach(keepingSeriesOf: []).map(\.name) == ["again"] && store.isEmpty)
    }

    @Test func aViewerOfSeveralSeriesKeepsTheLayersOfEachPhase() throws {
        // Two series opened together, a phase each.
        let second = MaskVolumeKey(studyInstanceUID: "1.2", seriesInstanceUID: "1.2.4", frameOfReferenceUID: "1.2.9", phase: 1)
        let shown = [Self.series, second]
        var store = MaskLayerStore()
        let first = try MaskLayer(name: "first", key: Self.series, volume: Self.volume(), labels: Self.labels(3), placement: Self.placement())
        let later = try MaskLayer(name: "second", key: second, volume: Self.volume(), labels: Self.labels(3), placement: Self.placement())
        for layer in [first, later] {
            #expect(store.detach(keepingSeriesOf: shown).isEmpty)
            try store.add(layer)
        }
        // A change of plane, in either order of the phases, keeps both; each
        // is drawn on its own phase.
        #expect(store.detach(keepingSeriesOf: shown.reversed()).isEmpty)
        #expect(store.layers.map(\.name) == ["first", "second"])
        #expect(store.planes(on: Self.series, at: Self.place(0)).map(\.planeKey) == ["\(first.id.uuidString)/0/0"])
        #expect(store.planes(on: second, at: Self.place(0)).map(\.planeKey) == ["\(later.id.uuidString)/0/0"])
        #expect(store.visibleLayers(on: Self.series.at(phase: 1)).isEmpty)
        // One of the two alone lets the other's layers go; another series, all.
        var alone = store
        #expect(alone.detach(keepingSeriesOf: [Self.series]).map(\.name) == ["second"] && alone.layers.map(\.name) == ["first"])
        let other = MaskVolumeKey(studyInstanceUID: "1.2", seriesInstanceUID: "1.2.5", frameOfReferenceUID: "1.2.9", phase: 0)
        #expect(store.detach(keepingSeriesOf: [other]).map(\.name) == ["first", "second"] && store.isEmpty)
    }

    @Test func eachSliceFindsTheImageThatLiesWhereItWasLaid() throws {
        let placement = try #require(Self.placement())
        let axial = [1.0, 0, 0, 0, 1, 0]
        func shown(_ order: [Int], axes: [Double] = axial, moved: Double = 0) -> [(origin: SIMD3<Double>, orientation: [Double])] {
            order.map { (SIMD3(0, 0, Double($0) * 2.5 + moved), axes) }
        }
        let volume = try Self.volume()
        // The values of the image at each position: one slice holds 40 times its number, and the pixel's.
        let values = (0..<5).map { slice in (0..<12).map { Float(slice * 40 + $0) } }
        func measure(_ order: [Int], _ images: [Int]) throws -> [Double] {
            let buffers = order.map { slice in
                let buffer = UnsafeMutablePointer<Float>.allocate(capacity: 12)
                buffer.initialize(from: values[slice], count: 12)
                return buffer
            }
            defer { buffers.forEach { $0.deallocate() } }
            let found = try MaskLabelStatistics.measure(label: 17, in: volume, voxelVolumesMm3: [Double](repeating: 1, count: 5),
                                                        values: { UnsafePointer(buffers[images[$0]]) })
            return [Double(found.count), found.mean, found.minimum, found.maximum]
        }
        let before = try measure([0, 1, 2, 3, 4], [0, 1, 2, 3, 4])
        #expect(before == [1, 45, 45, 45])
        for order in [[0, 1, 2, 3, 4], [4, 3, 2, 1, 0], [2, 0, 4, 1, 3]] {
            let images = try #require(placement.images(among: shown(order)))
            #expect(images.map { order[$0] } == [0, 1, 2, 3, 4])
            #expect(try measure(order, images) == before)
        }
        // By its number alone, the slice is measured on the mirrored image.
        #expect(try measure([4, 3, 2, 1, 0], [0, 1, 2, 3, 4]) != before)
        // Without an image at a slice's place, or with two there.
        #expect(placement.images(among: shown([0, 1, 2, 3])) == nil)
        #expect(placement.images(among: shown([0, 1, 2, 3, 5])) == nil)
        #expect(placement.images(among: shown([0, 1, 2, 3, 3])) == nil)
        #expect(placement.images(among: shown([0, 1, 2, 3, 4], axes: [0, 1, 0, 0, 0, 1])) == nil)
        #expect(placement.images(among: shown([0, 1, 2, 3, 4], moved: 0.5)) == nil)
        // Images without a position of their own keep their order.
        let flat = try #require(MaskPlacement(orientation: axial, origins: Array(repeating: .zero, count: 5)))
        #expect(flat.images(among: Array(repeating: (.zero, axial), count: 5)) == [0, 1, 2, 3, 4])
    }

    @Test func updatesMergeLabelsAndAdvanceThePaletteOnly() throws {
        var store = MaskLayerStore()
        let layer = try MaskLayer(name: "organs", key: Self.series, volume: Self.volume(), labels: Self.labels(100),
                                  placement: Self.placement())
        try store.add(layer)
        let before = store.layer(layer.id)!.plane(2)
        var hidden = Self.labels(100)[6]
        hidden.isVisible = false
        let after = try store.modify(layer.id) { try $0.update(labels: [hidden]) }
        #expect(after.labels.count == 100 && after.labels[6].isVisible == false && after.labels[5].isVisible)
        #expect(after.palette.colour(of: 7) == [0, 0, 0, 0] && after.palette.colour(of: 8)[3] == 128)
        let plane = after.plane(2)
        // Hiding a label changes the palette, not the plane.
        #expect(plane.planeKey == before.planeKey && plane.paletteKey != before.paletteKey)
        // A new value joins the labels; a refused update changes nothing.
        let added = try store.modify(layer.id) {
            try $0.update(name: "renamed", labels: [MaskLabel(value: 200, name: "new", red: 0, green: 1, blue: 0)])
        }
        #expect(added.labels.count == 101 && added.labels.last?.value == 200 && added.name == "renamed")
        #expect(throws: MaskLayerError.invalidValue("The opacity of the layer is not between 0 and 1.")) {
            try store.modify(layer.id) { try $0.update(name: "lost", opacity: 2) }
        }
        #expect(store.layer(layer.id)?.name == "renamed")
        // Visibility and the name leave the palette as it is; the opacity does not.
        let shown = try store.modify(layer.id) { try $0.update(isVisible: false) }
        #expect(shown.paletteRevision == added.paletteRevision && !shown.isVisible)
        let faded = try store.modify(layer.id) { try $0.update(opacity: 0.25) }
        #expect(faded.paletteRevision == shown.paletteRevision + 1 && faded.palette.colour(of: 1)[3] == 64)
    }

    @Test func voxelsReplacedChangeThePlaneKey() throws {
        var store = MaskLayerStore()
        let layer = try MaskLayer(name: "a", key: Self.series, volume: Self.volume(), labels: Self.labels(3))
        try store.add(layer)
        let before = layer.plane(1)
        let after = try store.modify(layer.id) { try $0.replace(slices: 1..<2, with: .uint8(Data(repeating: 3, count: 12))) }
        #expect(after.plane(1).planeKey != before.planeKey && after.plane(1).paletteKey == before.paletteKey)
        #expect(Array(after.plane(1).labels) == [UInt8](repeating: 3, count: 12))
        #expect(throws: MaskLayerError.dimensionMismatch) {
            try store.modify(layer.id) { try $0.replace(slices: 0..<1, with: .uint16(Data(count: 24))) }
        }
        #expect(store.layer(layer.id)?.voxelRevision == 1)
    }

    @Test func planesAreThoseOfTheVisibleLayersThatLieOnTheImage() throws {
        var store = MaskLayerStore()
        let placed = try MaskLayer(name: "placed", key: Self.series, volume: Self.volume(), labels: Self.labels(3),
                                   placement: Self.placement())
        let free = try MaskLayer(name: "free", key: Self.series, volume: Self.volume(), labels: [])
        try store.add(placed)
        try store.add(free)
        #expect(store.planes(on: Self.series, at: Self.place(2)).map(\.planeKey)
                == [placed.id, free.id].map { "\($0.uuidString)/0/2" })
        // Another phase draws its own layers only.
        #expect(store.planes(on: Self.series.at(phase: 1), at: Self.place(2)).isEmpty)
        // An image elsewhere than the slice was: the series turned or resliced.
        let moved = MaskImagePlace(slice: 2, sliceCount: 5, columns: 4, rows: 3, origin: SIMD3(0, 0, 7.5),
                                   orientation: [1, 0, 0, 0, 1, 0])
        #expect(store.planes(on: Self.series, at: moved).map(\.planeKey) == ["\(free.id.uuidString)/0/2"])
        let turned = MaskImagePlace(slice: 2, sliceCount: 5, columns: 4, rows: 3, origin: SIMD3(0, 0, 5),
                                    orientation: [1, 0, 0, 0, 0, -1])
        #expect(store.planes(on: Self.series, at: turned).count == 1)
        // Another grid draws nothing.
        let other = MaskImagePlace(slice: 2, sliceCount: 6, columns: 4, rows: 3, origin: SIMD3(0, 0, 5), orientation: [1, 0, 0, 0, 1, 0])
        #expect(store.planes(on: Self.series, at: other).isEmpty)
        try store.modify(placed.id) { try $0.update(isVisible: false) }
        #expect(store.planes(on: Self.series, at: Self.place(2)).map(\.planeKey) == ["\(free.id.uuidString)/0/2"])
        #expect(throws: MaskLayerError.dimensionMismatch) {
            try MaskLayer(name: "short", key: Self.series, volume: Self.volume(), labels: [], placement: Self.placement(slices: 4))
        }
        #expect(MaskPlacement(orientation: [1, 0, 0], origins: []) == nil)
    }

    @Test func aPictureOfTheVolumeDrawsItsVisibleLayers() throws {
        var store = MaskLayerStore()
        let shown = try MaskLayer(name: "shown", key: Self.series, volume: try Self.volume(), labels: Self.labels(3))
        let hidden = try MaskLayer(name: "hidden", key: Self.series, volume: try Self.volume(), labels: Self.labels(3), isVisible: false)
        let later = try MaskLayer(name: "later", key: Self.series.at(phase: 1), volume: try Self.volume(), labels: Self.labels(3))
        for layer in [shown, hidden, later] { try store.add(layer) }
        #expect(store.visibleLayers(on: Self.series).map(\.id) == [shown.id])
        #expect(store.visibleLayers(on: Self.series.at(phase: 1)).map(\.id) == [later.id])
        store.setHidden(true)
        #expect(store.visibleLayers(on: Self.series).isEmpty)
        store.setHidden(false)

        // The keys name the voxels and the palette apart.
        let before = try #require(store.layer(shown.id))
        let recoloured = try store.modify(shown.id) { try $0.update(opacity: 0.25) }
        #expect(recoloured.voxelKey == before.voxelKey && recoloured.paletteKey != before.paletteKey)
        let replaced = try store.modify(shown.id) { try $0.replace(slices: 0..<1, with: .uint8(Data(repeating: 2, count: 12))) }
        #expect(replaced.voxelKey != recoloured.voxelKey && replaced.paletteKey == recoloured.paletteKey)
    }
}
