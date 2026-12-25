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

@Suite struct MaskPanelModelTests {
    @Test func onlyALoadStopsWhenTheViewerCloses() {
        #expect(MaskPanelWork.load.stopsWithViewer)
        #expect(!MaskPanelWork.save.stopsWithViewer)
    }

    private static let series = MaskVolumeKey(studyInstanceUID: "1.2", seriesInstanceUID: "1.2.3", frameOfReferenceUID: "1.2.9", phase: 0)

    /// 100 labels, the first half in one group and the second in another, as the probe plug-in lays them.
    private static func labels(_ count: Int = 100) -> [MaskLabel] {
        (1...count).map {
            MaskLabel(value: $0, name: "Label \($0)", red: 1, green: 0, blue: 0, group: $0 <= count / 2 ? "first half" : "second half")
        }
    }

    private static func layer(opacity: Double = 0.5) throws -> MaskLayer {
        try MaskLayer(name: "grid", key: series,
                      volume: MaskLabelVolume(columns: 4, rows: 3, slices: 2, storage: .uint8(Data(repeating: 1, count: 24))),
                      labels: [MaskLabel(value: 1, name: "one", red: 1, green: 0, blue: 0)], opacity: opacity)
    }

    private static func place(_ slice: Int) -> MaskImagePlace {
        MaskImagePlace(slice: slice, sliceCount: 2, columns: 4, rows: 3, origin: SIMD3(0, 0, Double(slice)), orientation: [1, 0, 0, 0, 1, 0])
    }

    // MARK: searching and showing many labels

    @Test func searchFindsNamesGroupsAndValuesAsTyped() {
        let labels = Self.labels() + [MaskLabel(value: 101, name: "Fémur esquerdo", red: 0, green: 1, blue: 0, group: "Ossos")]
        #expect(MaskLabelBrowsing.labels(labels, matching: "").count == 101)
        #expect(MaskLabelBrowsing.labels(labels, matching: "   ").count == 101)
        // Case and accents aside, every word anywhere in the name or the group.
        #expect(MaskLabelBrowsing.labels(labels, matching: "femur").map(\.value) == [101])
        #expect(MaskLabelBrowsing.labels(labels, matching: "ESQUERDO ossos").map(\.value) == [101])
        #expect(MaskLabelBrowsing.labels(labels, matching: "esquerdo direito").isEmpty)
        // Each word anywhere: "Label 17" holds "label" and "7" too. The number alone is also the value.
        let sevens = (1...100).filter { String($0).contains("7") }
        #expect(MaskLabelBrowsing.labels(labels, matching: "label 7").map(\.value) == sevens)
        #expect(MaskLabelBrowsing.labels(labels, matching: "7").map(\.value) == sevens)
        #expect(MaskLabelBrowsing.labels(labels, matching: "Label 100").map(\.value) == [100])
        #expect(MaskLabelBrowsing.labels(labels, matching: "second").count == 50)
        // Within a group only, the order kept.
        let first = MaskLabelBrowsing.labels(labels, matching: "", group: "first half")
        #expect(first.map(\.value) == Array(1...50))
        #expect(MaskLabelBrowsing.labels(labels, matching: "label 7", group: "first half").map(\.value) == [7, 17, 27, 37, 47])
        #expect(MaskLabelBrowsing.labels(labels, matching: "", group: "none such").isEmpty)
    }

    @Test func groupsAreNamedOnceInFinderOrder() {
        var labels = Self.labels(4)
        labels[0].group = "Group 10"
        labels[1].group = "group 9"
        labels[2].group = nil
        labels[3].group = ""
        #expect(MaskLabelBrowsing.groups(of: labels) == ["group 9", "Group 10"])
        #expect(MaskLabelBrowsing.groups(of: Self.labels()) == ["first half", "second half"])
    }

    @Test func showingOrHidingManyChangesOnlyThoseThatDiffer() {
        var labels = Self.labels(6)
        labels[1].isVisible = false
        let hidden = MaskLabelBrowsing.setting(labels, visible: false)
        #expect(hidden.map(\.value) == [1, 3, 4, 5, 6] && hidden.allSatisfy { !$0.isVisible })
        let shown = MaskLabelBrowsing.setting(labels, visible: true)
        #expect(shown.map(\.value) == [2] && shown[0].isVisible)
        // The rest of each label stays as it was.
        #expect(hidden[0].name == "Label 1" && hidden[0].group == "first half" && hidden[0].red == 1)
    }

    // MARK: hiding every layer, the opacity of all

    @Test func everyLayerHidesAtOnceAndEachKeepsItsOwnState() throws {
        var store = MaskLayerStore()
        // Nothing to hide: a viewer without a layer stays as it is.
        store.setHidden(true)
        #expect(!store.isHidden)
        var layer = try Self.layer()
        try layer.update(isVisible: true, labels: [MaskLabel(value: 1, name: "one", red: 1, green: 0, blue: 0, isVisible: true)])
        try store.add(layer)
        var sampled = MaskSampledPlanes()
        #expect(store.planes(on: Self.series, at: Self.place(0)).count == 1)
        store.setHidden(true)
        #expect(store.isHidden)
        #expect(store.planes(on: Self.series, at: Self.place(0)).isEmpty)
        #expect(store.planes(on: Self.series, at: Self.place(0), sampling: nil, sampled: &sampled).isEmpty)
        // The layer and its label are still visible of themselves.
        #expect(store.layers[0].isVisible && store.layers[0].labels[0].isVisible)
        store.setHidden(false)
        #expect(store.planes(on: Self.series, at: Self.place(1)).count == 1)
        // A viewer left without a layer shows the next one it is given.
        store.setHidden(true)
        _ = store.detach(keepingSeriesOf: [])
        #expect(!store.isHidden)
        try store.add(try Self.layer())
        #expect(store.planes(on: Self.series, at: Self.place(0)).count == 1)
    }

    @Test func theGlobalOpacityMultipliesEachLayersOwn() throws {
        var store = MaskLayerStore()
        let first = try Self.layer(opacity: 0.8)
        try store.add(first)
        let before = try #require(store.layer(first.id))
        // Label 1 red, at 0.8 of the layer: alpha 204.
        #expect(before.palette.colour(of: 1) == [255, 0, 0, 204])
        try store.setGlobalOpacity(0.5)
        let after = try #require(store.layer(first.id))
        #expect(after.palette.colour(of: 1) == [255, 0, 0, 102])
        // The palette is another, under another key; the layer's own opacity is unchanged.
        #expect(after.paletteRevision == before.paletteRevision + 1 && after.plane(0).paletteKey != before.plane(0).paletteKey)
        #expect(after.opacity == 0.8)
        // Its own opacity still multiplies with the viewer's.
        try store.modify(first.id) { try $0.update(opacity: 0.4) }
        #expect(store.layer(first.id)?.palette.colour(of: 1) == [255, 0, 0, 51])
        // A layer laid later takes the viewer's opacity too; setting the same value changes nothing.
        let second = try Self.layer(opacity: 1)
        try store.add(second)
        #expect(store.layer(second.id)?.palette.colour(of: 1) == [255, 0, 0, 128])
        let revision = store.layer(second.id)?.paletteRevision
        try store.setGlobalOpacity(0.5)
        #expect(store.layer(second.id)?.paletteRevision == revision)
        #expect(throws: MaskLayerError.self) { try store.setGlobalOpacity(1.5) }
        #expect(throws: MaskLayerError.self) { try store.setGlobalOpacity(.nan) }
        #expect(store.globalOpacity == 0.5)
        // It stays when the layers go.
        _ = store.detach(keepingSeriesOf: [])
        #expect(store.globalOpacity == 0.5)
    }

    // MARK: the memory of what the user set

    @Test func whatTheUserSetComesBackForTheSameSeries() {
        var memory = MaskLabelPresentationMemory()
        var labels = Self.labels(5)
        labels[1].isVisible = false
        labels[2].opacity = 0.25
        memory.remember(labels, of: "1.2.840.1", at: Date(timeIntervalSinceReferenceDate: 10))
        // Only what differs from a label as read is kept.
        #expect(memory.presentation(of: 1, in: "1.2.840.1") == nil)
        #expect(memory.presentation(of: 2, in: "1.2.840.1") == .init(isVisible: false, opacity: nil))
        #expect(memory.presentation(of: 3, in: "1.2.840.1") == .init(isVisible: true, opacity: 0.25))
        // Read again, as the series gives them: shown, without an opacity.
        let read = Self.labels(5)
        let restored = memory.restoring(read, of: "1.2.840.1")
        #expect(restored.map(\.isVisible) == [true, false, true, true, true])
        #expect(restored.map(\.opacity) == [nil, nil, 0.25, nil, nil])
        #expect(restored.map(\.name) == read.map(\.name))
        // Another series is not touched.
        #expect(memory.restoring(read, of: "1.2.840.2") == read)
        // A label shown again is forgotten; the others of the series stay.
        var again = labels[1]
        again.isVisible = true
        memory.remember([again], of: "1.2.840.1")
        #expect(memory.presentation(of: 2, in: "1.2.840.1") == nil)
        #expect(memory.presentation(of: 3, in: "1.2.840.1")?.opacity == 0.25)
        // Nothing left of a series: the series goes.
        var plain = labels[2]
        plain.opacity = nil
        memory.remember([plain], of: "1.2.840.1")
        #expect(memory.count == 0)
    }

    @Test func theMemoryLastsInAPropertyListAndKeepsTheLatestSeries() throws {
        var memory = MaskLabelPresentationMemory(capacity: 2)
        var hidden = Self.labels(1)[0]
        hidden.isVisible = false
        memory.remember([hidden], of: "A", at: Date(timeIntervalSinceReferenceDate: 1))
        memory.remember([hidden], of: "B", at: Date(timeIntervalSinceReferenceDate: 2))
        memory.remember([hidden], of: "C", at: Date(timeIntervalSinceReferenceDate: 3))
        #expect(memory.count == 2 && memory.presentation(of: 1, in: "A") == nil && memory.presentation(of: 1, in: "C") != nil)
        // Through the property list, as the preferences keep it.
        let data = try PropertyListSerialization.data(fromPropertyList: memory.propertyList, format: .binary, options: 0)
        let read = try PropertyListSerialization.propertyList(from: data, format: nil)
        #expect(MaskLabelPresentationMemory(propertyList: read, capacity: 2) == memory)
        // Read with less room, the series changed last are kept.
        let smaller = MaskLabelPresentationMemory(propertyList: read, capacity: 1)
        #expect(smaller.count == 1 && smaller.presentation(of: 1, in: "C") != nil)
        // What is not a memory gives an empty one; a value out of range is dropped.
        #expect(MaskLabelPresentationMemory(propertyList: "nothing").count == 0)
        let odd: [String: Any] = ["D": ["used": 4.0, "labels": ["1": ["visible": true, "opacity": 7.0], "x": ["visible": false]]]]
        #expect(MaskLabelPresentationMemory(propertyList: odd).count == 0)
    }

    // MARK: the segmentation series of the study

    @Test func theNewestSeriesComeFirstAndLoadedOnesAreMarked() throws {
        func row(_ uid: String, _ description: String, _ date: Double?) -> MaskSegmentationListing.Row {
            MaskSegmentationListing.Row(seriesInstanceUID: uid, description: description, kind: .labelMap, segmentCount: 100,
                                        date: date.map { Date(timeIntervalSinceReferenceDate: $0) })
        }
        let rows = MaskSegmentationListing.rows([row("1", "Old", 10), row("2", "  ", nil), row("3", "New", 20), row("4", "Also new", 20)],
                                                loaded: ["3"])
        #expect(rows.map(\.seriesInstanceUID) == ["4", "3", "1", "2"])
        // A series without a description is named by its UID.
        #expect(rows.map(\.title) == ["Also new", "New", "Old", "2"])
        #expect(rows.map(\.isLoaded) == [false, true, false, false])
        #expect(MaskSegmentationListing.canLoad(rows[0], layerCount: 3))
        #expect(!MaskSegmentationListing.canLoad(rows[0], layerCount: MaskLayerStore.maximumLayers))
        #expect(!MaskSegmentationListing.canLoad(rows[1], layerCount: 0))
        // A layer stands for the series it was read from and the one it was saved as.
        var read = try Self.layer(), saved = try Self.layer(), plain = try Self.layer()
        read.segmentationSeriesInstanceUID = "R"
        saved.savedSeriesInstanceUID = "S"
        saved.segmentationSeriesInstanceUID = "S"
        plain.name = "plain"
        #expect(MaskSegmentationListing.loadedSeries(of: [read, saved, plain]) == ["R", "S"])
    }
}
