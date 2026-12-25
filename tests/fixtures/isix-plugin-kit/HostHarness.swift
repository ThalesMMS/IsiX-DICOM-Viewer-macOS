//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// A host for tests/test-isix-plugin-kit.py: the application's loading path
// (inspection by IsiXPluginLoading, loading, entry resolution and the kit's
// runtime), with a synthetic viewer in place of the application's. It prints
// one JSON object with what happened; the test checks it.
//
//     HostHarness <example.isixplugin> <probe.isixplugin> <refused.isixplugin>...
//
// With --measure-volume or --measure-volume-former in place of the bundles it
// prints instead the time and the memory of a plugin's read of a series of
// 300 images of 512 x 512 as one volume.

import AppKit
import MachO
@_spi(IsiXHost) import IsiXPluginKit
import IsiXPluginLoading
import Synchronization

@MainActor
final class FakeViewer: IsiXViewerBackend {
    let viewerID = IsiXViewerID(rawValue: UUID())
    var isOpen = true
    let columns: Int, rows: Int
    var slices: [[Float]]
    var tokens: [UInt64]
    var current = 2
    var stored: [IsiXROI] = []
    var redraws = 0
    /// What the application's observers of ROIs were told, and how often
    /// the viewer redrew for its ROIs.
    var roiNotices = 0
    var roiRedraws = 0
    let rowDirection = IsiXVector3(x: 0.6, y: 0.8, z: 0)
    let columnDirection = IsiXVector3(x: 0, y: 0, z: -1)

    init(sliceCount: Int = 4, columns: Int = 8, rows: Int = 6) {
        self.columns = columns
        self.rows = rows
        slices = (0..<sliceCount).map { s in
            (0..<rows).flatMap { r in (0..<columns).map { c in Float(s * 100 + r * 10 + c) } }
        }
        tokens = Array(repeating: 1, count: sliceCount)
    }

    /// The stack turned end for end, and the interval measured again, as the
    /// application does when it opens a reconstruction.
    var isReversed = false
    var interval = 2.0
    /// The derived series opened, and how many images each has.
    var derived: [Int] = []
    /// The unit each was declared in.
    var derivedUnits: [IsiXValueUnit?] = []

    func openDerivedSeries(_ series: IsiXDerivedSeries) throws -> any IsiXViewerBackend {
        for image in series.images { _ = try slice(image.sourceSlice, image.sourcePhase) }
        derived.append(series.images.count)
        derivedUnits.append(series.valueUnit)
        return FakeViewer(sliceCount: series.images.count, columns: columns, rows: rows)
    }

    func geometry(_ shown: Int) -> IsiXImageGeometry {
        let slice = isReversed ? slices.count - 1 - shown : shown
        let normal = rowDirection.cross(columnDirection)
        return IsiXImageGeometry(columns: columns, rows: rows, columnSpacing: 0.75, rowSpacing: 0.5,
                                 imagePosition: IsiXVector3(x: -10, y: 20, z: 30) + normal * (2.0 * Double(slice)),
                                 rowDirection: rowDirection, columnDirection: columnDirection,
                                 sliceThickness: 2, sliceInterval: isReversed ? -interval : interval, sliceLocation: 2 * Double(slice))
    }

    private func slice(_ slice: Int?, _ phase: Int?) throws -> Int {
        guard isOpen else { throw IsiXPluginError.viewerClosed }
        if let phase, phase != 0 { throw IsiXPluginError.phaseOutOfRange(phase) }
        let s = slice ?? current
        guard slices.indices.contains(s) else { throw IsiXPluginError.sliceOutOfRange(s) }
        return s
    }

    func seriesSummary() throws -> IsiXSeriesSummary {
        _ = try slice(nil, nil)
        return IsiXSeriesSummary(sliceCount: slices.count, phaseCount: 1, currentSlice: current, currentPhase: 0,
                                 studyInstanceUID: "1.2.3", seriesInstanceUID: "1.2.3.4", seriesDescription: "Synthetic", modality: "MR")
    }

    func currentPosition() throws -> IsiXSlicePosition { IsiXSlicePosition(slice: try slice(nil, nil), phase: 0) }

    func setCurrentSlice(_ value: Int) throws { current = try slice(value, nil) }

    let imageAttributes = IsiXImageAttributes(modality: "MR", seriesInstanceUID: "1.2.3.4", echoTime: 20)

    func image(slice value: Int?, phase: Int?) throws -> IsiXImage {
        let s = try slice(value, phase)
        return IsiXImage(version: IsiXImageVersion(viewer: viewerID, slice: s, phase: 0, token: tokens[s]),
                         geometry: geometry(s),
                         attributes: imageAttributes,
                         pixels: .float32(try IsiXPixelBuffer(width: columns, height: rows, samples: slices[s])))
    }

    func windowLevel() throws -> IsiXWindowLevel { _ = try slice(nil, nil); return IsiXWindowLevel(center: 40, width: 400) }

    func setWindowLevel(_ windowLevel: IsiXWindowLevel) throws { _ = try slice(nil, nil) }

    func commit(_ pixels: IsiXPixelData, replacing version: IsiXImageVersion) throws {
        let s = try slice(version.slice, version.phase)
        guard version.viewer == viewerID, version.hostToken == tokens[s] else { throw IsiXPluginError.staleImage }
        guard case .float32(let buffer) = pixels else { throw IsiXPluginError.dimensionMismatch }
        slices[s] = buffer.samples
        tokens[s] += 1
        redraws += 1
    }

    func rois(slice value: Int?, phase: Int?) throws -> [IsiXROI] {
        let s = try slice(value, phase)
        return stored.filter { $0.slice == s }
    }

    private func make(_ draft: IsiXROIDraft) throws -> IsiXROI {
        let s = try slice(draft.slice, draft.phase)
        let needed: Int
        switch draft.kind {
        case .point, .text: needed = 1
        case .line, .rectangle, .oval: needed = 2
        case .angle: needed = 3
        default: throw IsiXPluginError.unsupportedROIKind(draft.kind)
        }
        guard draft.points.count == needed else { throw IsiXPluginError.invalidROI("points") }
        let g = geometry(s)
        // Green at half opacity stands for the application's default.
        return IsiXROI(id: IsiXROIID(rawValue: UUID()), kind: draft.kind, name: draft.name ?? "", comment: draft.comment ?? "",
                       slice: s, phase: 0, points: draft.points, patientPoints: draft.points.map { g.patientPoint(of: $0) },
                       color: draft.color ?? IsiXROIColor(red: 0, green: 1, blue: 0), opacity: draft.opacity ?? 0.5,
                       group: draft.group == IsiXROIGroup.none ? nil : draft.group,
                       isLocked: draft.isLocked ?? false, isHidden: draft.isHidden ?? false)
    }

    private func change(_ index: Int, _ update: IsiXROIUpdate) {
        if let name = update.name { stored[index].name = name }
        if let comment = update.comment { stored[index].comment = comment }
        if let color = update.color { stored[index].color = color }
        if let opacity = update.opacity { stored[index].opacity = opacity }
        if let group = update.group { stored[index].group = group == .none ? nil : group }
        if let isLocked = update.isLocked { stored[index].isLocked = isLocked }
        if let isHidden = update.isHidden { stored[index].isHidden = isHidden }
    }

    /// As the application does for one ROI: it tells that a ROI was added
    /// and that it changed, and redraws.
    func addROI(_ draft: IsiXROIDraft) throws -> IsiXROI {
        let roi = try make(draft)
        stored.append(roi)
        roiNotices += 2
        roiRedraws += 1
        return roi
    }

    func updateROI(_ id: IsiXROIID, _ update: IsiXROIUpdate) throws -> IsiXROI {
        guard let index = stored.firstIndex(where: { $0.id == id }) else { throw IsiXPluginError.roiNotFound }
        change(index, update)
        roiNotices += 1
        roiRedraws += 1
        return stored[index]
    }

    func removeROI(_ id: IsiXROIID) throws {
        _ = try slice(nil, nil)
        guard stored.contains(where: { $0.id == id }) else { throw IsiXPluginError.roiNotFound }
        stored.removeAll { $0.id == id }
        roiNotices += 1
        roiRedraws += 1
    }

    // ROIs many at a time: all or none, told once, drawn once.

    func addROIs(_ drafts: [IsiXROIDraft]) throws -> [IsiXROI] {
        let made = try drafts.map(make)
        guard !made.isEmpty else { return [] }
        stored += made
        roiNotices += 1
        roiRedraws += 1
        return made
    }

    func rois(matching query: IsiXROIQuery) throws -> [IsiXROI] {
        _ = try slice(nil, nil)
        return stored.filter(query.matches).sorted { $0.slice < $1.slice }
    }

    func updateROIs(matching query: IsiXROIQuery, _ update: IsiXROIUpdate) throws -> Int {
        _ = try slice(nil, nil)
        let found = stored.indices.filter { query.matches(stored[$0]) }
        guard !found.isEmpty else { return 0 }
        for index in found { change(index, update) }
        roiNotices += 1
        roiRedraws += 1
        return found.count
    }

    func removeROIs(matching query: IsiXROIQuery) throws -> Int {
        _ = try slice(nil, nil)
        let count = stored.count
        stored.removeAll(where: query.matches)
        guard stored.count < count else { return 0 }
        roiNotices += 1
        roiRedraws += 1
        return count - stored.count
    }

    func roi(withID id: IsiXROIID) throws -> IsiXROI {
        _ = try slice(nil, nil)
        guard let roi = stored.first(where: { $0.id == id }) else { throw IsiXPluginError.roiNotFound }
        return roi
    }

    /// The pixels a rectangle covers on its image, edges included, by index.
    private func pixels(of roi: IsiXROI) -> [Int] {
        let (a, b) = (roi.points[0], roi.points[1])
        var inside: [Int] = []
        for r in 0..<rows where Double(r) >= min(a.y, b.y) && Double(r) <= max(a.y, b.y) {
            for c in 0..<columns where Double(c) >= min(a.x, b.x) && Double(c) <= max(a.x, b.x) {
                inside.append(r * columns + c)
            }
        }
        return inside
    }

    /// Mean and sample deviation (n - 1), as the application measures.
    private static func meanAndDeviation(_ values: [Double]) -> (mean: Double, deviation: Double) {
        let mean = values.reduce(0, +) / Double(values.count)
        let squares = values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +)
        return (mean, values.count > 1 ? (squares / Double(values.count - 1)).squareRoot() : 0)
    }

    func statistics(of id: IsiXROIID) throws -> IsiXROIStatistics {
        _ = try slice(nil, nil)
        guard let roi = stored.first(where: { $0.id == id }), roi.kind == .rectangle else { throw IsiXPluginError.roiNotFound }
        let (a, b) = (roi.points[0], roi.points[1])
        let values = pixels(of: roi).map { Double(slices[roi.slice][$0]) }
        let (mean, deviation) = Self.meanAndDeviation(values)
        let g = geometry(roi.slice)
        return IsiXROIStatistics(mean: mean, standardDeviation: deviation, minimum: values.min()!, maximum: values.max()!,
                                 sum: values.reduce(0, +),
                                 area: abs(b.x - a.x) * g.columnSpacing * abs(b.y - a.y) * g.rowSpacing, length: nil)
    }

    // A phase read as one volume, and regions measured over it, as the
    // application answers: the copy and the label scan run off the main
    // actor, and a voxel is 0.75 x 0.5 x 2 mm.

    static let voxelVolume = 0.75 * 0.5 * 2

    /// How many reads of a volume and of statistics over it the viewer answered.
    var volumeReads = 0

    func volume(phase: Int?, progress: IsiXTaskProgress?) async throws -> IsiXVolume {
        _ = try slice(nil, phase)
        volumeReads += 1
        let images = slices, plane = columns * rows
        let voxels = try await Task.detached {
            try [Float](unsafeUninitializedCapacity: plane * images.count) { block, initialized in
                for (z, image) in images.enumerated() {
                    if progress?.isCancelled == true { throw CancellationError() }
                    image.withUnsafeBufferPointer { (block.baseAddress! + z * plane).initialize(from: $0.baseAddress!, count: plane) }
                    initialized = (z + 1) * plane
                    progress?.report(Double(z + 1) / Double(images.count))
                }
            }
        }.value
        return try IsiXVolume(viewerID: viewerID, phase: 0, columns: columns, rows: rows, voxels: voxels,
                              geometries: images.indices.map { geometry($0) }, attributes: images.map { _ in imageAttributes })
    }

    private static func statistics(_ values: [Double]) -> IsiXVolumeStatistics {
        guard !values.isEmpty else {
            return IsiXVolumeStatistics(voxelCount: 0, mean: 0, standardDeviation: 0, minimum: 0, maximum: 0, sum: 0, volume: 0)
        }
        let (mean, deviation) = meanAndDeviation(values)
        return IsiXVolumeStatistics(voxelCount: values.count, mean: mean, standardDeviation: deviation, minimum: values.min()!,
                                    maximum: values.max()!, sum: values.reduce(0, +), volume: Double(values.count) * voxelVolume)
    }

    func volumeStatistics(of ids: [IsiXROIID], progress: IsiXTaskProgress?) async throws -> IsiXVolumeStatistics {
        _ = try slice(nil, nil)
        volumeReads += 1
        var inside: [Int: Set<Int>] = [:]
        for id in ids {
            guard let roi = stored.first(where: { $0.id == id }) else { throw IsiXPluginError.roiNotFound }
            guard roi.kind == .rectangle else { throw IsiXPluginError.unsupportedROIKind(roi.kind) }
            inside[roi.slice, default: []].formUnion(pixels(of: roi))
        }
        let values = inside.keys.sorted().flatMap { s in inside[s]!.sorted().map { Double(slices[s][$0]) } }
        progress?.report(1)
        return Self.statistics(values)
    }

    func volumeStatistics(ofLabel label: Int, inMaskLayer id: IsiXMaskLayerID,
                          progress: IsiXTaskProgress?) async throws -> IsiXVolumeStatistics {
        let storage = masks[try maskIndex(id)].storage
        guard label <= storage.maximumLabel else { throw IsiXPluginError.invalidValue("Label \(label) is beyond the labels of the layer.") }
        volumeReads += 1
        let images = slices, plane = columns * rows
        let values = await Task.detached { () -> [Double] in
            storage.data.withUnsafeBytes { raw in
                var found: [Double] = []
                for z in images.indices {
                    for i in 0..<plane {
                        let at = z * plane + i
                        let value = storage.bytesPerLabel == 1 ? Int(raw[at]) : Int(raw.loadUnaligned(fromByteOffset: at * 2, as: UInt16.self))
                        if value == label { found.append(Double(images[z][i])) }
                    }
                }
                return found
            }
        }.value
        progress?.report(1)
        return Self.statistics(values)
    }

    func setNeedsDisplay() { redraws += 1 }

    // Mask layers, as the application keeps them: in the order laid, four at
    // most, each with the bytes it was given, redrawn at each change.

    var masks: [(layer: IsiXMaskLayer, storage: IsiXLabelVolume.Storage)] = []
    var maskRedraws = 0

    private func maskIndex(_ id: IsiXMaskLayerID) throws -> Int {
        _ = try slice(nil, nil)
        guard let index = masks.firstIndex(where: { $0.layer.id == id }) else { throw IsiXPluginError.maskLayerNotFound }
        return index
    }

    func maskLayers() throws -> [IsiXMaskLayer] {
        _ = try slice(nil, nil)
        return masks.map(\.layer)
    }

    func addMaskLayer(_ draft: IsiXMaskLayerDraft) throws -> IsiXMaskLayer {
        _ = try slice(nil, draft.phase)
        let volume = draft.volume
        guard volume.columns == columns, volume.rows == rows, volume.slices == slices.count else { throw IsiXPluginError.dimensionMismatch }
        guard masks.count < 4 else { throw IsiXPluginError.invalidValue("A viewer holds at most 4 mask layers; remove one first.") }
        let layer = IsiXMaskLayer(id: IsiXMaskLayerID(rawValue: UUID()), name: draft.name,
                                  labels: draft.labels.sorted { $0.value < $1.value }, phase: draft.phase ?? 0,
                                  columns: columns, rows: rows, slices: slices.count, bytesPerLabel: volume.storage.bytesPerLabel,
                                  opacity: draft.opacity, isVisible: draft.isVisible, savedSeriesInstanceUID: nil)
        masks.append((layer, volume.storage))
        maskRedraws += 1
        return layer
    }

    func updateMaskLayer(_ id: IsiXMaskLayerID, _ update: IsiXMaskLayerUpdate) throws -> IsiXMaskLayer {
        let index = try maskIndex(id)
        var layer = masks[index].layer
        if let labels = update.labels {
            guard labels.allSatisfy({ $0.value <= masks[index].storage.maximumLabel }) else {
                throw IsiXPluginError.invalidValue("A label is beyond the layer's kind.")
            }
            var byValue = Dictionary(uniqueKeysWithValues: layer.labels.map { ($0.value, $0) })
            for label in labels { byValue[label.value] = label }
            layer.labels = byValue.values.sorted { $0.value < $1.value }
        }
        if let name = update.name { layer.name = name }
        if let opacity = update.opacity { layer.opacity = opacity }
        if let isVisible = update.isVisible { layer.isVisible = isVisible }
        masks[index].layer = layer
        maskRedraws += 1
        return layer
    }

    func replaceMaskVoxels(_ id: IsiXMaskLayerID, slices range: Range<Int>, with storage: IsiXLabelVolume.Storage) throws {
        let index = try maskIndex(id)
        let plane = columns * rows * storage.bytesPerLabel
        guard storage.bytesPerLabel == masks[index].storage.bytesPerLabel, range.upperBound <= slices.count,
              storage.data.count == plane * range.count else { throw IsiXPluginError.dimensionMismatch }
        var data = masks[index].storage.data
        data.replaceSubrange((range.lowerBound * plane)..<(range.upperBound * plane), with: storage.data)
        masks[index].storage = storage.bytesPerLabel == 1 ? .uint8(data) : .uint16(data)
        maskRedraws += 1
    }

    func removeMaskLayer(_ id: IsiXMaskLayerID) throws {
        masks.remove(at: try maskIndex(id))
        maskRedraws += 1
    }

    /// Where a saved layer goes: the host's database of segmentation series.
    var segmentations: FakeSegmentations?

    func saveMaskLayer(_ id: IsiXMaskLayerID, as options: IsiXSegmentationOptions,
                       progress: IsiXTaskProgress?) async throws -> String {
        let index = try maskIndex(id)
        guard let segmentations else { throw IsiXPluginError.noDatabase }
        let mask = masks[index]
        guard !mask.layer.labels.isEmpty else { throw IsiXPluginError.invalidValue("The layer has no label to write.") }
        progress?.report(0.5, message: "encoding")
        if progress?.isCancelled == true { throw CancellationError() }
        let uid = segmentations.save(mask.layer, storage: mask.storage, onto: "1.2.3.4", options: options)
        masks[index].layer.savedSeriesInstanceUID = uid
        progress?.report(1)
        return uid
    }

    /// The label the first layer holds at a voxel, for the test.
    func maskLabel(column: Int, row: Int, slice: Int) -> Int {
        guard let first = masks.first else { return -1 }
        let at = (slice * rows + row) * columns + column
        return Int(first.storage.data[first.storage.data.startIndex + at * first.storage.bytesPerLabel])
    }
}

/// The segmentation series a host wrote, as its database keeps them: each
/// with the series it lies on and the layer's labels and bytes. A BINARY
/// series numbers the labels present from 1, as the application does.
@MainActor
final class FakeSegmentations {
    struct Saved {
        let uid: String
        let source: String
        let description: String
        let kind: IsiXSegmentationSummary.Kind
        let labels: [IsiXMaskLabel]
        let volume: IsiXLabelVolume
        /// The layers its segments need so that none overlaps another: one
        /// for a label map; more for segments of a BINARY series that overlap.
        var layersNeeded = 1
    }

    var saved: [Saved] = []

    /// A BINARY series made elsewhere, whose segments overlap so that they
    /// need six layers.
    func addOverlapping(onto source: String, labels: [IsiXMaskLabel], volume: IsiXLabelVolume) -> String {
        let uid = "2.25.\(9000 + saved.count)"
        saved.append(Saved(uid: uid, source: source, description: "Overlapping", kind: .binary, labels: labels, volume: volume,
                           layersNeeded: 6))
        return uid
    }

    func save(_ layer: IsiXMaskLayer, storage: IsiXLabelVolume.Storage, onto source: String,
              options: IsiXSegmentationOptions) -> String {
        let uid = "2.25.\(9000 + saved.count)"
        let volume = try? IsiXLabelVolume(columns: layer.columns, rows: layer.rows, slices: layer.slices, storage: storage)
        if let volume {
            saved.append(Saved(uid: uid, source: source, description: options.seriesDescription ?? layer.name,
                               kind: options.encoding == .binary ? .binary : .labelMap, labels: layer.labels, volume: volume))
        }
        return uid
    }
}

/// A viewer of a host written before ROIs could be asked for many at a time:
/// it answers the calls it had, and the kit makes the others from them.
@MainActor
final class FormerViewer: IsiXViewerBackend {
    let inner: FakeViewer
    init(_ inner: FakeViewer) { self.inner = inner }

    var viewerID: IsiXViewerID { inner.viewerID }
    var isOpen: Bool { inner.isOpen }
    func seriesSummary() throws -> IsiXSeriesSummary { try inner.seriesSummary() }
    func currentPosition() throws -> IsiXSlicePosition { try inner.currentPosition() }
    func setCurrentSlice(_ slice: Int) throws { try inner.setCurrentSlice(slice) }
    func image(slice: Int?, phase: Int?) throws -> IsiXImage { try inner.image(slice: slice, phase: phase) }
    func windowLevel() throws -> IsiXWindowLevel { try inner.windowLevel() }
    func setWindowLevel(_ windowLevel: IsiXWindowLevel) throws { try inner.setWindowLevel(windowLevel) }
    func commit(_ pixels: IsiXPixelData, replacing version: IsiXImageVersion) throws { try inner.commit(pixels, replacing: version) }
    func rois(slice: Int?, phase: Int?) throws -> [IsiXROI] { try inner.rois(slice: slice, phase: phase) }
    func addROI(_ draft: IsiXROIDraft) throws -> IsiXROI { try inner.addROI(draft) }
    func updateROI(_ id: IsiXROIID, _ update: IsiXROIUpdate) throws -> IsiXROI { try inner.updateROI(id, update) }
    func removeROI(_ id: IsiXROIID) throws { try inner.removeROI(id) }
    func statistics(of id: IsiXROIID) throws -> IsiXROIStatistics { try inner.statistics(of: id) }
    func setNeedsDisplay() { inner.setNeedsDisplay() }
}

/// A viewer of a host written before masks were saved: it shows them, and
/// answers a save with the kit's default.
@MainActor
final class MasksOnlyViewer: IsiXViewerBackend {
    let inner: FakeViewer
    init(_ inner: FakeViewer) { self.inner = inner }

    var viewerID: IsiXViewerID { inner.viewerID }
    var isOpen: Bool { inner.isOpen }
    func seriesSummary() throws -> IsiXSeriesSummary { try inner.seriesSummary() }
    func currentPosition() throws -> IsiXSlicePosition { try inner.currentPosition() }
    func setCurrentSlice(_ slice: Int) throws { try inner.setCurrentSlice(slice) }
    func image(slice: Int?, phase: Int?) throws -> IsiXImage { try inner.image(slice: slice, phase: phase) }
    func windowLevel() throws -> IsiXWindowLevel { try inner.windowLevel() }
    func setWindowLevel(_ windowLevel: IsiXWindowLevel) throws { try inner.setWindowLevel(windowLevel) }
    func commit(_ pixels: IsiXPixelData, replacing version: IsiXImageVersion) throws { try inner.commit(pixels, replacing: version) }
    func rois(slice: Int?, phase: Int?) throws -> [IsiXROI] { try inner.rois(slice: slice, phase: phase) }
    func addROI(_ draft: IsiXROIDraft) throws -> IsiXROI { try inner.addROI(draft) }
    func updateROI(_ id: IsiXROIID, _ update: IsiXROIUpdate) throws -> IsiXROI { try inner.updateROI(id, update) }
    func removeROI(_ id: IsiXROIID) throws { try inner.removeROI(id) }
    func statistics(of id: IsiXROIID) throws -> IsiXROIStatistics { try inner.statistics(of: id) }
    func setNeedsDisplay() { inner.setNeedsDisplay() }
    func maskLayers() throws -> [IsiXMaskLayer] { try inner.maskLayers() }
    func addMaskLayer(_ draft: IsiXMaskLayerDraft) throws -> IsiXMaskLayer { try inner.addMaskLayer(draft) }
    func updateMaskLayer(_ id: IsiXMaskLayerID, _ update: IsiXMaskLayerUpdate) throws -> IsiXMaskLayer {
        try inner.updateMaskLayer(id, update)
    }
    func replaceMaskVoxels(_ id: IsiXMaskLayerID, slices: Range<Int>, with storage: IsiXLabelVolume.Storage) throws {
        try inner.replaceMaskVoxels(id, slices: slices, with: storage)
    }
    func removeMaskLayer(_ id: IsiXMaskLayerID) throws { try inner.removeMaskLayer(id) }
}

@MainActor
class FakeHost: IsiXHostBackend {
    var mpr: [any IsiXMPRBackend] = []
    func mprWindows() -> [any IsiXMPRBackend] { mpr }
    var viewers: [FakeViewer] = []
    /// Set for a host whose viewers predate the calls for many ROIs.
    var formerViewers = false
    /// Set for a host whose viewers show masks but do not save them.
    var masksOnlyViewers = false

    private func backend(_ viewer: FakeViewer) -> any IsiXViewerBackend {
        if formerViewers { return FormerViewer(viewer) }
        return masksOnlyViewers ? MasksOnlyViewer(viewer) as any IsiXViewerBackend : viewer
    }
    var commandChanges = 0
    /// The tasks the plugins started, kept as a host that lists them keeps
    /// them, and what the host was told of each start and each end.
    var listedTasks: [IsiXTask] = []
    var taskStarts: [String] = []
    var taskEnds: [String] = []

    func frontmostViewer() -> (any IsiXViewerBackend)? { viewers.first { $0.isOpen }.map(backend) }
    func openViewers() -> [any IsiXViewerBackend] { viewers.filter { $0.isOpen }.map(backend) }
    func viewer(withID id: IsiXViewerID) -> (any IsiXViewerBackend)? { viewers.first { $0.isOpen && $0.viewerID == id }.map(backend) }
    func parentWindow(forViewer id: IsiXViewerID?) -> NSWindow? { nil }
    func selectedStudies() async throws -> [IsiXStudy] { throw IsiXPluginError.noDatabase }
    func study(withInstanceUID uid: String) async throws -> IsiXStudy? { throw IsiXPluginError.noDatabase }
    func series(inStudy studyInstanceUID: String) async throws -> [IsiXSeries] { throw IsiXPluginError.noDatabase }
    func importFiles(at urls: [URL]) async throws -> IsiXImportResult { throw IsiXPluginError.noDatabase }
    func commandsDidChange() { commandChanges += 1 }

    /// Set for a host that writes and reads segmentation series.
    var segmentations: FakeSegmentations?

    func segmentations(forSeries seriesInstanceUID: String) async throws -> [IsiXSegmentationSummary] {
        guard let segmentations else { throw IsiXPluginError.hostFailure("This application cannot read DICOM segmentations for plugins.") }
        guard seriesInstanceUID == "1.2.3.4" else { throw IsiXPluginError.notFound("series \(seriesInstanceUID)") }
        return segmentations.saved.filter { $0.source == seriesInstanceUID }.map {
            IsiXSegmentationSummary(seriesInstanceUID: $0.uid, seriesDescription: $0.description, kind: $0.kind,
                                    segmentCount: $0.labels.count, date: nil)
        }
    }

    func readSegmentation(seriesInstanceUID: String, ontoSeries: String, phase: Int,
                          progress: IsiXTaskProgress?) async throws -> [IsiXMaskLayerDraft] {
        guard let segmentations else { throw IsiXPluginError.hostFailure("This application cannot read DICOM segmentations for plugins.") }
        guard let saved = segmentations.saved.first(where: { $0.uid == seriesInstanceUID }) else {
            throw IsiXPluginError.notFound("series \(seriesInstanceUID)")
        }
        guard viewers.contains(where: { $0.isOpen }), ontoSeries == saved.source else {
            throw IsiXPluginError.notFound("a viewer showing series \(ontoSeries)")
        }
        guard phase == 0 else { throw IsiXPluginError.phaseOutOfRange(phase) }
        progress?.report(1)
        // Four layers at most, as the application lays segments that overlap.
        return (0..<min(saved.layersNeeded, 4)).map { index in
            IsiXMaskLayerDraft(name: index == 0 ? saved.description : "\(saved.description) \(index + 1)", labels: saved.labels,
                               volume: saved.volume, phase: phase)
        }
    }

    func readSegmentationResult(seriesInstanceUID: String, ontoSeries: String, phase: Int,
                                progress: IsiXTaskProgress?) async throws -> IsiXSegmentationReadResult {
        let drafts = try await readSegmentation(seriesInstanceUID: seriesInstanceUID, ontoSeries: ontoSeries, phase: phase,
                                                progress: progress)
        let needed = segmentations?.saved.first { $0.uid == seriesInstanceUID }?.layersNeeded ?? 1
        return IsiXSegmentationReadResult(drafts: drafts, isIncomplete: needed > drafts.count)
    }

    func taskDidStart(_ task: IsiXTask, of plugin: IsiXPluginInfo) {
        listedTasks.append(task)
        taskStarts.append("\(plugin.identifier) \(task.name) indeterminate \(task.progress.isIndeterminate)")
    }

    func taskDidFinish(_ task: IsiXTask, of plugin: IsiXPluginInfo) {
        taskEnds.append("\(task.name) cancelled \(task.progress.isCancelled) finished \(task.isFinished)")
    }
}

/// A host with a database of series named by their UIDs, which opens a
/// viewer for a series and records the series it was asked to open together,
/// for which it opens a viewer too. The rest of the database is not there.
@MainActor
final class FakeDatabaseHost: FakeHost, IsiXDatabaseBackend {
    var known: Set<String> = []
    var opened4D: [[String]] = []
    /// The derived series asked for.
    var derived: [IsiXDerivedSeriesRequest] = []

    func databaseSelection() throws -> IsiXDatabaseSelection { throw IsiXPluginError.noDatabase }
    func studies(matching query: IsiXStudyQuery) throws -> [IsiXStudy] { throw IsiXPluginError.noDatabase }
    func seriesRecords(inStudy studyInstanceUID: String) throws -> [IsiXSeries] { throw IsiXPluginError.noDatabase }
    func seriesRecord(withInstanceUID uid: String) throws -> IsiXSeries? { throw IsiXPluginError.noDatabase }
    func images(inSeries seriesInstanceUID: String) throws -> [IsiXDatabaseImage] { throw IsiXPluginError.noDatabase }
    func images(withSOPInstanceUID uid: String) throws -> [IsiXDatabaseImage] { throw IsiXPluginError.noDatabase }
    func updateStudy(_ studyInstanceUID: String, _ update: IsiXStudyUpdate) throws -> IsiXStudy { throw IsiXPluginError.noDatabase }
    func updateSeries(_ seriesInstanceUID: String, _ update: IsiXSeriesUpdate) throws -> IsiXSeries { throw IsiXPluginError.noDatabase }
    func updateImage(_ sopInstanceUID: String, frame: Int, _ update: IsiXImageUpdate) throws -> IsiXDatabaseImage { throw IsiXPluginError.noDatabase }
    func albums() throws -> [IsiXAlbum] { throw IsiXPluginError.noDatabase }
    func studies(inAlbum name: String) throws -> [IsiXStudy] { throw IsiXPluginError.noDatabase }
    func createAlbum(named name: String) throws -> IsiXAlbum { throw IsiXPluginError.noDatabase }
    func addStudies(_ studyInstanceUIDs: [String], toAlbum name: String) throws { throw IsiXPluginError.noDatabase }
    func removeStudies(_ studyInstanceUIDs: [String], fromAlbum name: String) throws { throw IsiXPluginError.noDatabase }
    func importFilesNow(at urls: [URL]) throws -> IsiXImportResult { throw IsiXPluginError.noDatabase }
    func writeDerivedSeriesNow(_ request: IsiXDerivedSeriesRequest) throws -> [URL] {
        derived.append(request)
        return request.images.indices.map { URL(fileURLWithPath: "/derived-\($0)") }
    }

    func openViewer(forSeries seriesInstanceUID: String) throws -> (any IsiXViewerBackend)? {
        guard known.contains(seriesInstanceUID) else { throw IsiXPluginError.notFound("series \(seriesInstanceUID)") }
        let viewer = FakeViewer()
        viewers.append(viewer)
        return viewer
    }

    func open4DViewer(forSeries seriesInstanceUIDs: [String]) throws -> (any IsiXViewerBackend)? {
        if let missing = seriesInstanceUIDs.first(where: { !known.contains($0) }) { throw IsiXPluginError.notFound("series \(missing)") }
        opened4D.append(seriesInstanceUIDs)
        let viewer = FakeViewer()
        viewers.append(viewer)
        return viewer
    }
}

/// A host whose database predates the call that opens series together.
@MainActor
final class FormerDatabaseHost: FakeHost, IsiXDatabaseBackend {
    func databaseSelection() throws -> IsiXDatabaseSelection { throw IsiXPluginError.noDatabase }
    func studies(matching query: IsiXStudyQuery) throws -> [IsiXStudy] { throw IsiXPluginError.noDatabase }
    func seriesRecords(inStudy studyInstanceUID: String) throws -> [IsiXSeries] { throw IsiXPluginError.noDatabase }
    func seriesRecord(withInstanceUID uid: String) throws -> IsiXSeries? { throw IsiXPluginError.noDatabase }
    func images(inSeries seriesInstanceUID: String) throws -> [IsiXDatabaseImage] { throw IsiXPluginError.noDatabase }
    func images(withSOPInstanceUID uid: String) throws -> [IsiXDatabaseImage] { throw IsiXPluginError.noDatabase }
    func updateStudy(_ studyInstanceUID: String, _ update: IsiXStudyUpdate) throws -> IsiXStudy { throw IsiXPluginError.noDatabase }
    func updateSeries(_ seriesInstanceUID: String, _ update: IsiXSeriesUpdate) throws -> IsiXSeries { throw IsiXPluginError.noDatabase }
    func updateImage(_ sopInstanceUID: String, frame: Int, _ update: IsiXImageUpdate) throws -> IsiXDatabaseImage { throw IsiXPluginError.noDatabase }
    func albums() throws -> [IsiXAlbum] { throw IsiXPluginError.noDatabase }
    func studies(inAlbum name: String) throws -> [IsiXStudy] { throw IsiXPluginError.noDatabase }
    func createAlbum(named name: String) throws -> IsiXAlbum { throw IsiXPluginError.noDatabase }
    func addStudies(_ studyInstanceUIDs: [String], toAlbum name: String) throws { throw IsiXPluginError.noDatabase }
    func removeStudies(_ studyInstanceUIDs: [String], fromAlbum name: String) throws { throw IsiXPluginError.noDatabase }
    func importFilesNow(at urls: [URL]) throws -> IsiXImportResult { throw IsiXPluginError.noDatabase }
    func writeDerivedSeriesNow(_ request: IsiXDerivedSeriesRequest) throws -> [URL] { throw IsiXPluginError.noDatabase }
    func openViewer(forSeries seriesInstanceUID: String) throws -> (any IsiXViewerBackend)? { throw IsiXPluginError.noDatabase }
}

/// A host with the network: a send takes 5 ms a file and stops after the one
/// its thread is cancelled in, as the application's does, and a query answers
/// only when `answers` says so.
@MainActor
final class FakeNetworkHost: FakeHost, IsiXNetworkBackend {
    /// The files sent, and the queries that ended, by node.
    nonisolated let done = Mutex<[String: Int]>([:])
    nonisolated let answers = DispatchSemaphore(value: 0)

    nonisolated func networkNodes() throws -> [IsiXDICOMNode] { [] }
    nonisolated func send(_ request: IsiXSendRequest, toNode id: String) throws -> IsiXSendResult {
        var sent = 0
        for _ in request.files {
            Thread.sleep(forTimeInterval: 0.005)
            sent += 1
            done.withLock { $0[id] = sent }
            if Thread.current.isCancelled { break }
        }
        return IsiXSendResult(sent: sent, failed: request.files.count - sent, failureReason: nil)
    }
    nonisolated func find(_ query: IsiXNetworkQuery, onNode id: String) throws -> [IsiXQueryMatch] {
        done.withLock { $0[id] = 0 }
        _ = answers.wait(timeout: .now() + 10)
        done.withLock { $0[id] = 1 }
        return []
    }
}

/// The network calls of a plugin's tasks, cancelled and not.
@MainActor
func exerciseNetwork(_ url: URL) -> [String: Any] {
    var network: [String: Any] = [:]
    let host = FakeNetworkHost()
    guard let runtime = load(url, entry: "ProbePlugins.NetworkPlugin", host: host,
                             capabilities: [.networkSend, .networkQuery], output: &network) else { return network }
    func done(_ node: String) -> Int? { host.done.withLock { $0[node] } }
    func cancel(_ name: String) { host.listedTasks.first { $0.name == name }?.cancel() }
    cancel("early")
    spin { (done("half-way") ?? 0) >= 3 && done("query") != nil }
    cancel("half-way")
    let sent = done("half-way") ?? 0
    cancel("query")
    spin { runtime.runningTaskCount == 0 }
    network["record"] = describe(runtime.instance)
    network["early"] = done("early") ?? 0
    // The file on its way when the send was cancelled, and none after it.
    network["filesAfterCancel"] = (done("half-way") ?? 0) - sent
    network["queryAnswered"] = done("query") ?? -1
    host.answers.signal()
    runtime.deactivate()
    return network
}

/// Whether dyld has mapped the file at `path` into this process.
func isMapped(_ path: String) -> Bool {
    let wanted = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    for index in 0..<_dyld_image_count() {
        if let name = _dyld_get_image_name(index),
           URL(fileURLWithPath: String(cString: name)).resolvingSymlinksInPath().path == wanted {
            return true
        }
    }
    return false
}

/// Runs the main run loop until `done` or two seconds pass.
@MainActor
func spin(until done: () -> Bool) {
    let deadline = Date().addingTimeInterval(2)
    while !done() && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
}

@MainActor
func describe(_ plugin: (any IsiXPlugin)?) -> String {
    plugin.map { String(describing: $0) } ?? ""
}

func message(_ error: any Error) -> String {
    if let error = error as? IsiXEntryError { return "entry: " + error.message }
    return "\(error)"
}

@MainActor
func load(_ url: URL, entry: String? = nil, host: FakeHost, capabilities: Set<IsiXCapability>? = nil,
          output: inout [String: Any]) -> IsiXPluginRuntime? {
    let inspection = PluginInspector().inspect(bundleAt: url)
    guard inspection.isLoadable, let manifest = inspection.manifest else {
        output["diagnostics"] = inspection.diagnostics.map { "\($0)" }
        output["renamedLegacy"] = inspection.isRenamedLegacyPlugin
        return nil
    }
    let executable = url.appendingPathComponent("Contents/MacOS").appendingPathComponent(manifest.executableName)
    guard let bundle = Bundle(url: url) else { output["error"] = "no bundle"; return nil }
    do {
        try bundle.loadAndReturnError()
        let type = try IsiXPluginRuntime.resolveEntry(named: entry ?? manifest.principalClass, executableURL: executable)
        let info = IsiXPluginInfo(identifier: manifest.identifier, name: manifest.name, version: manifest.version, bundleURL: url,
                                  capabilities: capabilities ?? Set(manifest.capabilities.map(IsiXCapability.init(rawValue:))))
        let runtime = IsiXPluginRuntime(info: info, bundle: bundle, entry: type, host: host)
        do {
            try runtime.activate()
        } catch {
            output["activationError"] = message(error)
        }
        output["state"] = "\(runtime.state)"
        output["commands"] = runtime.commands.map { "\($0.id)|\($0.placement)|\($0.requirement)" }
        output["observations"] = runtime.observationCount
        return runtime
    } catch {
        output["error"] = message(error)
        return nil
    }
}

@MainActor
private final class FakeMPR: IsiXMPRBackend {
    let id = UUID()
    let viewer = FakeViewer()
    var closed = false
    var calls = [String]()
    var plane: IsiXMPRPlane {
        IsiXMPRPlane(index: 0, geometry: viewer.geometry(0), slabThickness: 2, projection: .mean,
                     isInteractive: true, measurements: [])
    }
    func snapshot() throws -> IsiXMPRSnapshot {
        guard !closed else { throw IsiXPluginError.viewerClosed }
        return IsiXMPRSnapshot(kind: .oblique, source: viewer.viewerID, phase: 0, planes: [plane], cross: nil)
    }
    func redraw(_ index: Int) { calls.append("redraw") }
    func moveCross(to point: IsiXVector3) throws { calls.append("move") }
    func align(_ plane: Int, through points: [IsiXVector3]) throws { calls.append("align") }
}

@MainActor
private func exerciseMPR(_ url: URL) -> [String] {
    let permissions: [Set<IsiXCapability>] = [[.viewerRead], [.viewerMPR], [.viewerRead, .viewerMPR],
                                               [.viewerRead, .viewerMPR, .viewerMPRDrive]]
    return permissions.map { capabilities in
        let host = FakeHost(), window = FakeMPR()
        host.mpr = [window]
        var info = [String: Any]()
        guard let runtime = load(url, entry: "ProbePlugins.MPRPlugin", host: host, capabilities: capabilities, output: &info)
        else { return "load failed" }
        guard runtime.usesMPR else { return info["activationError"] == nil ? "unexpected activation" : "refused" }
        runtime.deliverMPR(.opened(window.id))
        runtime.deliverMPR(.planesChanged(window.id))
        let input = IsiXMPRInput(windowID: window.id, plane: window.plane, kind: .mouseDown,
                                 location: .init(x: 0, y: 0), modifierFlags: [])
        guard runtime.handleMPRInput(input), runtime.inputKinds.isEmpty else { return "input" }
        let canvas = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        runtime.drawMPR(UUID(), plane: window.plane, in: canvas)
        runtime.drawMPR(window.id, plane: window.plane, in: canvas)
        window.closed = true
        runtime.deliverMPR(.willClose(window.id))
        runtime.drawMPR(window.id, plane: window.plane, in: canvas)
        let trace = describe(runtime.instance) + "|" + window.calls.joined(separator: ",")
        runtime.deactivate()
        guard !runtime.handleMPRInput(input), runtime.observationCount == 0 else { return "leak" }
        return trace
    }
}

@MainActor
func run() -> [String: Any] {
    let arguments = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
    var result: [String: Any] = ["hostArchitecture": MachOImage.hostArchitecture]

    result["mpr"] = exerciseMPR(arguments[1])
    if CommandLine.arguments[1] == "--mpr" { return result }

    // The example: commands, viewer, pixels, geometry, ROIs, commit, events, closing, deactivation.
    let host = FakeHost()
    var example: [String: Any] = [:]
    if let runtime = load(arguments[0], host: host, output: &example) {
        let plugin = runtime.instance
        example["commandChanges"] = host.commandChanges
        example["canRunWithoutViewer"] = runtime.canRun(commandID: "inspect-image", frontmostViewerOpen: false)
        do { try runtime.run(commandID: "inspect-image") } catch { example["noViewerError"] = message(error) }
        let viewer = FakeViewer()
        host.viewers = [viewer]
        example["canRunWithViewer"] = runtime.canRun(commandID: "inspect-image", frontmostViewerOpen: true)
        var errors: [String] = []
        for command in ["inspect-image", "mark-centre", "negate-slice"] {
            do { try runtime.run(commandID: command) } catch { errors.append("\(command): \(message(error))") }
        }
        spin { describe(plugin).contains("pixels ") && runtime.runningTaskCount == 0 }
        example["commandErrors"] = errors
        example["roisStored"] = viewer.stored.map { "\($0.kind) \($0.points.map { "\($0.x),\($0.y)" }.joined(separator: " ")) \($0.name)" }
        example["negatedSlice"] = Array(viewer.slices[2].prefix(3))
        example["untouchedSlice"] = Array(viewer.slices[1].prefix(3))

        runtime.deliver(.sliceChanged(viewer.viewerID, IsiXSlicePosition(slice: 3, phase: 0)))
        runtime.deliver(.roiChanged(viewer.viewerID, viewer.stored[0].id, .added))

        // A handle and a snapshot kept across the viewer closing.
        let handle = IsiXViewer(backend: viewer, capabilities: [.viewerRead, .roi])
        let snapshot = try? handle.image()
        do { try handle.commit(snapshot!.pixels, replacing: snapshot!) } catch { example["undeclaredWrite"] = message(error) }
        runtime.deliver(.viewerWillClose(viewer.viewerID))
        viewer.isOpen = false
        var afterClose: [String] = []
        do { _ = try handle.image() } catch { afterClose.append(message(error)) }
        do { _ = try handle.rois() } catch { afterClose.append(message(error)) }
        let writer = IsiXViewer(backend: viewer, capabilities: [.viewerRead, .viewerWrite])
        do { try writer.commit(snapshot!.pixels, replacing: snapshot!) } catch { afterClose.append(message(error)) }
        handle.setNeedsDisplay()
        example["afterClose"] = afterClose
        example["snapshotAfterClose"] = snapshot?.scalarPixels?.samples.count ?? -1
        example["isOpenAfterClose"] = handle.isOpen
        example["canRunAfterClose"] = runtime.canRun(commandID: "inspect-image", frontmostViewerOpen: host.frontmostViewer() != nil)

        runtime.deactivate()
        runtime.deliver(.sliceChanged(viewer.viewerID, IsiXSlicePosition(slice: 1, phase: 0)))
        example["afterDeactivate"] = ["state": "\(runtime.state)", "commands": runtime.commands.count,
                                      "observations": runtime.observationCount, "tasks": runtime.runningTaskCount]
        do { try runtime.run(commandID: "inspect-image") } catch { example["runAfterDeactivate"] = message(error) }
        example["record"] = describe(plugin)
    }
    result["example"] = example

    // The probe bundle: one class per misbehaviour.
    var probe: [String: Any] = [:]
    for entry in ["ProbePlugins.ThrowingPlugin", "ProbePlugins.NotAPlugin", "NSObject", "ThrowingPlugin", "ProbePlugins.Missing"] {
        let probeHost = FakeHost()
        var output: [String: Any] = [:]
        _ = load(arguments[1], entry: entry, host: probeHost, output: &output)
        output["commandChanges"] = probeHost.commandChanges
        probe[entry] = output
    }
    let observerHost = FakeHost()
    let viewer = FakeViewer()
    observerHost.viewers = [viewer]
    var observer: [String: Any] = [:]
    if let runtime = load(arguments[1], entry: "ProbePlugins.ObserverPlugin", host: observerHost, output: &observer) {
        let plugin = runtime.instance
        runtime.deliver(.sliceChanged(viewer.viewerID, IsiXSlicePosition(slice: 1, phase: 0)))
        runtime.deliver(.sliceChanged(viewer.viewerID, IsiXSlicePosition(slice: 2, phase: 0)))
        observer["observationsAfterDrop"] = runtime.observationCount
        try? runtime.run(commandID: "invalidate")
        runtime.deliver(.roiChanged(viewer.viewerID, IsiXROIID(rawValue: UUID()), .modified))
        observer["observationsAfterInvalidate"] = runtime.observationCount
        observer["tasksBeforeDeactivate"] = runtime.runningTaskCount
        runtime.deactivate()
        spin { describe(plugin).contains("cancelled true") }
        observer["record"] = describe(plugin)
        observer["tasksAfterDeactivate"] = runtime.runningTaskCount
        // The host that listed the task is told of its end after the
        // deactivation that cancelled it.
        spin { !observerHost.taskEnds.isEmpty }
        observer["taskStarts"] = observerHost.taskStarts
        observer["taskEnds"] = observerHost.taskEnds
    }
    probe["observer"] = observer

    // A suggested shortcut reaches the host with its command, needs its
    // capability and a usable key; a task is announced to the host when it
    // starts, read by it while it runs, cancelled by it as the user would,
    // and announced again when it ends.
    var shortcutTask: [String: Any] = [:]
    let shortcutTaskCapabilities: [(String, Set<IsiXCapability>)] = [("declared", [.commandShortcut, .taskIndeterminate]),
                                                                     ("undeclared", [])]
    for (name, capabilities) in shortcutTaskCapabilities {
        let taskHost = FakeHost()
        var output: [String: Any] = [:]
        if let runtime = load(arguments[1], entry: "ProbePlugins.ShortcutTaskPlugin", host: taskHost, capabilities: capabilities,
                              output: &output) {
            let plugin = runtime.instance
            func shown(_ task: IsiXTask?) -> String {
                task.map { "\($0.progress.fractionCompleted) \($0.progress.isIndeterminate) \($0.progress.message ?? "nil")" } ?? "no task"
            }
            output["shortcuts"] = runtime.commands.map { command in
                "\(command.id) " + (command.shortcut.map { "\($0.key) \($0.modifiers.rawValue)" } ?? "none")
            }
            output["started"] = taskHost.taskStarts
            let task = taskHost.listedTasks.first
            spin { task?.progress.message == "quarter" }
            output["reported"] = shown(task)
            try? runtime.run(commandID: "plain")
            spin { describe(plugin).contains("indeterminate") }
            output["afterIndeterminate"] = shown(task)
            output["tasksBeforeCancel"] = runtime.runningTaskCount
            output["endsBeforeCancel"] = taskHost.taskEnds.count
            task?.cancel()
            spin { !taskHost.taskEnds.isEmpty }
            output["finished"] = taskHost.taskEnds
            output["tasksAfterCancel"] = runtime.runningTaskCount
            runtime.deactivate()
            output["record"] = describe(plugin)
        }
        shortcutTask[name] = output
    }
    probe["shortcutTask"] = shortcutTask

    // The events of the database, each to a plugin that declared what it needs.
    var databaseEvents: [String: Any] = [:]
    for (name, capabilities) in [("declared", [IsiXCapability.databaseRead, .databaseArrival]), ("read", [.databaseRead]),
                                 ("arrival", [.databaseArrival])] {
        var output: [String: Any] = [:]
        guard let runtime = load(arguments[1], entry: "ProbePlugins.DatabaseEventPlugin", host: FakeHost(), capabilities: Set(capabilities),
                                 output: &output) else { continue }
        runtime.deliver(.imagesAdded(IsiXImagesAdded(images: [], sopInstanceUIDsByCallingAETitle: [:], isComplete: true)))
        runtime.deliver(.studyArrived(IsiXStudyArrival(study: IsiXStudy(studyInstanceUID: "1.2", patientID: nil, patientName: nil,
                                                                        studyDescription: nil, studyDate: nil, modalities: [], seriesCount: 1))))
        databaseEvents[name] = describe(runtime.instance)
        runtime.deactivate()
    }
    probe["databaseEvents"] = databaseEvents

    // Several series in one viewer: what the kit refuses itself, what the
    // host answers, the order kept, and the capabilities the call needs.
    var fourD: [String: Any] = [:]
    let seriesHost = FakeDatabaseHost()
    seriesHost.known = ["1.2.1", "1.2.2", "1.2.3"]
    var declared: [String: Any] = [:]
    if let runtime = load(arguments[1], entry: "ProbePlugins.FourDPlugin", host: seriesHost,
                          capabilities: [.databaseRead, .viewerRead, .viewer4D], output: &declared) {
        fourD["declared"] = describe(runtime.instance)
        runtime.deactivate()
    }
    fourD["hostOpened"] = seriesHost.opened4D.map { $0.joined(separator: " ") }
    let blindHost = FakeDatabaseHost()
    blindHost.known = seriesHost.known
    if let runtime = load(arguments[1], entry: "ProbePlugins.FourDPlugin", host: blindHost,
                          capabilities: [.databaseRead, .viewer4D], output: &declared) {
        fourD["withoutViewerRead"] = describe(runtime.instance)
        runtime.deactivate()
    }
    fourD["hostOpenedWithoutViewerRead"] = blindHost.opened4D.count
    let undeclaredHost = FakeDatabaseHost()
    undeclaredHost.known = seriesHost.known
    if let runtime = load(arguments[1], entry: "ProbePlugins.FourDPlugin", host: undeclaredHost,
                          capabilities: [.databaseRead, .viewerRead], output: &declared) {
        fourD["undeclared"] = describe(runtime.instance)
        runtime.deactivate()
    }
    fourD["hostOpenedUndeclared"] = undeclaredHost.opened4D.count
    if let runtime = load(arguments[1], entry: "ProbePlugins.FourDPlugin", host: FormerDatabaseHost(),
                          capabilities: [.databaseRead, .viewerRead, .viewer4D], output: &declared) {
        fourD["formerHost"] = describe(runtime.instance)
        runtime.deactivate()
    }
    probe["fourD"] = fourD

    // A derived series: what the kit refuses before the host writes anything.
    var derivedSeries: [String: Any] = [:]
    for (name, capabilities) in [("", [.databaseModality]), ("Undeclared", [])] as [(String, Set<IsiXCapability>)] {
        let derivedHost = FakeDatabaseHost()
        if let runtime = load(arguments[1], entry: "ProbePlugins.DerivedSeriesPlugin", host: derivedHost,
                              capabilities: capabilities.union([.databaseRead, .databaseImport]), output: &declared) {
            derivedSeries["record" + name] = describe(runtime.instance)
            runtime.deactivate()
        }
        derivedSeries["written" + name] = derivedHost.derived.map { request in
            "window \(request.windowLevel.map { "\($0.center) \($0.width)" } ?? "none"), \(request.geometries?.count ?? 0) geometries"
                + (request.keepsSourceModality ? ", modality of \(request.sourceSOPInstanceUID ?? "none")" : "")
        }
    }
    probe["derivedSeries"] = derivedSeries

    // ROI colour and opacity: set on creation and by an update, the
    // application's default left alone when nil, refused out of 0...1 and
    // without roi.color.
    var roiColor: [String: Any] = [:]
    for (key, capabilities) in [("declared", [IsiXCapability.viewerRead, .roi, .roiColor]), ("undeclared", [.viewerRead, .roi])] {
        let colorHost = FakeHost()
        colorHost.viewers = [FakeViewer()]
        var output: [String: Any] = [:]
        if let runtime = load(arguments[1], entry: "ProbePlugins.ROIColorPlugin", host: colorHost,
                              capabilities: Set(capabilities), output: &output) {
            roiColor[key] = describe(runtime.instance)
            runtime.deactivate()
        }
    }
    probe["roiColor"] = roiColor

    // ROIs many at a time, their comment, group, lock and hidden state,
    // their identifier, and the text and angle kinds: on a host that has the
    // calls, on one that predates them, and without the capabilities.
    var roiBatch: [String: Any] = [:]
    let everyROICapability: Set<IsiXCapability> = [.viewerRead, .roi, .roiBatch, .roiAttributes, .roiIdentity]
    UserDefaults.standard.set(6, forKey: "IsiXROIBatchProbeCount")
    for (key, capabilities, former) in [("declared", everyROICapability, false), ("formerHost", everyROICapability, true),
                                        ("undeclared", [.viewerRead, .roi], false)] {
        let batchHost = FakeHost()
        let batchViewer = FakeViewer()
        batchHost.viewers = [batchViewer]
        batchHost.formerViewers = former
        var output: [String: Any] = [:]
        if let runtime = load(arguments[1], entry: "ProbePlugins.ROIBatchPlugin", host: batchHost, capabilities: capabilities,
                              output: &output) {
            var lines: [String] = []
            for command in ["contract", "batch", "ids", "hide", "lock", "remove", "single", "remove-single"] {
                let before = (batchViewer.roiNotices, batchViewer.roiRedraws)
                do { try runtime.run(commandID: command) } catch { lines.append("\(command) threw \(message(error))"); continue }
                // The elapsed time a line ends with is not compared.
                let line = describe(runtime.instance).components(separatedBy: " ms ")[0]
                lines.append("\(line) [\(batchViewer.roiNotices - before.0) notices, \(batchViewer.roiRedraws - before.1) redraws]")
            }
            output["lines"] = lines
            output["left"] = batchViewer.stored.map(\.name)
            runtime.deactivate()
        }
        roiBatch[key] = output
    }
    UserDefaults.standard.removeObject(forKey: "IsiXROIBatchProbeCount")
    probe["roiBatch"] = roiBatch

    // Mask layers: declared, on a host whose viewers predate them, and undeclared.
    var mask: [String: Any] = [:]
    for (key, capabilities, former): (String, Set<IsiXCapability>, Bool) in [("declared", [.viewerRead, .viewerMask], false),
                                                                           ("formerHost", [.viewerRead, .viewerMask], true),
                                                                           ("undeclared", [.viewerRead], false)] {
        let maskHost = FakeHost()
        let maskViewer = FakeViewer()
        maskHost.viewers = [maskViewer]
        maskHost.formerViewers = former
        var output: [String: Any] = [:]
        if let runtime = load(arguments[1], entry: "ProbePlugins.MaskLayerPlugin", host: maskHost, capabilities: capabilities,
                              output: &output) {
            var lines: [String] = []
            for command in ["contract", "mask", "show", "remove"] {
                let before = maskViewer.maskRedraws
                do { try runtime.run(commandID: command) } catch { lines.append("\(command) threw \(message(error))"); continue }
                lines.append("\(describe(runtime.instance)) [\(maskViewer.maskRedraws - before) redraws]")
                if command == "mask" {
                    // The grid's first block, its last one on the first slice, and the shift of a slice.
                    output["voxels"] = [maskViewer.maskLabel(column: 0, row: 0, slice: 0), maskViewer.maskLabel(column: 7, row: 5, slice: 0),
                                        maskViewer.maskLabel(column: 0, row: 0, slice: 3)]
                }
            }
            output["lines"] = lines
            output["left"] = maskViewer.masks.count
            runtime.deactivate()
        }
        mask[key] = output
    }
    probe["mask"] = mask

    // Segmentation series: a layer saved as a label map and as BINARY, listed
    // and laid again; on a host that knows none; without the capability.
    var segmentation: [String: Any] = [:]
    let segmentationCases: [(String, Set<IsiXCapability>, Bool)] = [
        ("declared", [.viewerRead, .viewerMask, .databaseRead, .dicomSEG], true),
        ("formerHost", [.viewerRead, .viewerMask, .databaseRead, .dicomSEG], false),
        ("undeclared", [.viewerRead, .viewerMask, .databaseRead], true)]
    for (key, capabilities, supported) in segmentationCases {
        let segHost = FakeHost()
        let segViewer = FakeViewer()
        segHost.viewers = [segViewer]
        segHost.masksOnlyViewers = !supported
        let store = FakeSegmentations()
        if supported {
            segHost.segmentations = store
            segViewer.segmentations = store
        }
        var output: [String: Any] = [:]
        if let runtime = load(arguments[1], entry: "ProbePlugins.MaskLayerPlugin", host: segHost, capabilities: capabilities,
                              output: &output) {
            var lines: [String] = []
            for command in ["mask", "seg-labelmap", "seg-binary", "seg-list", "seg-load", "remove"] {
                do { try runtime.run(commandID: command) } catch { lines.append("\(command) threw \(message(error))"); continue }
                spin { !describe(runtime.instance).hasSuffix("started") }
                lines.append(describe(runtime.instance))
            }
            output["lines"] = lines
            output["saved"] = store.saved.map { "\($0.kind) \($0.description) \($0.labels.count)" }
            output["left"] = segViewer.masks.count
            runtime.deactivate()
        }
        segmentation[key] = output
    }
    probe["segmentation"] = segmentation

    // Volumes: a phase read as one block, ROIs and mask labels measured over
    // it, segmentation series read with what overlap left out; on a host
    // whose viewers predate the calls, and without the capability.
    var volumeProbe: [String: Any] = [:]
    let volumeCases: [(String, Set<IsiXCapability>, Bool)] = [
        ("declared", [.viewerRead, .roi, .viewerMask, .viewerVolume, .databaseRead, .dicomSEG], false),
        ("formerHost", [.viewerRead, .roi, .viewerMask, .viewerVolume, .databaseRead, .dicomSEG], true),
        ("undeclared", [.viewerRead, .roi, .viewerMask, .databaseRead, .dicomSEG], false)]
    for (key, capabilities, former) in volumeCases {
        let volumeHost = FakeHost()
        let volumeViewer = FakeViewer()
        volumeHost.viewers = [volumeViewer]
        volumeHost.formerViewers = former
        if !former {
            let store = FakeSegmentations()
            let labels = [IsiXMaskLabel(value: 1, name: "one", color: IsiXROIColor(red: 1, green: 0, blue: 0))]
            let grid = try! IsiXLabelVolume(columns: 8, rows: 6, slices: 4, storage: .uint8(Data(count: 8 * 6 * 4)))
            store.saved.append(FakeSegmentations.Saved(uid: "2.25.8000", source: "1.2.3.4", description: "Organs", kind: .labelMap,
                                                       labels: labels, volume: grid))
            _ = store.addOverlapping(onto: "1.2.3.4", labels: labels, volume: grid)
            volumeHost.segmentations = store
        }
        var output: [String: Any] = [:]
        if let runtime = load(arguments[1], entry: "ProbePlugins.VolumeProbePlugin", host: volumeHost, capabilities: capabilities,
                              output: &output) {
            var lines: [String] = []
            for command in ["volume-slices", "volume-rois", "volume-labels", "volume-segmentations", "volume-contract"] {
                do { try runtime.run(commandID: command) } catch { lines.append("\(command) threw \(message(error))"); continue }
                spin { !describe(runtime.instance).hasSuffix("started") }
                lines.append(describe(runtime.instance))
            }
            output["lines"] = lines
            output["reads"] = volumeViewer.volumeReads
            output["left"] = volumeViewer.masks.count + volumeViewer.stored.count
            runtime.deactivate()
        }
        volumeProbe[key] = output
    }
    probe["volume"] = volumeProbe

    // Results given with the geometry they were computed from: the stack as
    // it was read, its interval measured again, and turned end for end.
    var sourceChecks: [String: Any] = [:]
    for (key, capabilities): (String, Set<IsiXCapability>) in [
        ("declared", [.viewerRead, .viewerWrite, .roi, .roiBatch, .viewerMask, .viewerSource, .viewerUnit]),
        ("undeclared", [.viewerRead, .viewerWrite, .roi, .roiBatch, .viewerMask])] {
        let sourceHost = FakeHost()
        let sourceViewer = FakeViewer()
        sourceHost.viewers = [sourceViewer]
        var output: [String: Any] = [:]
        if let runtime = load(arguments[1], entry: "ProbePlugins.SourceGeometryPlugin", host: sourceHost, capabilities: capabilities,
                              output: &output) {
            var lines: [String] = []
            func deliver(_ command: String, _ state: String) {
                sourceViewer.masks.removeAll()
                sourceViewer.stored.removeAll()
                sourceViewer.derived.removeAll()
                do { try runtime.run(commandID: command) } catch { lines.append("\(command) threw \(message(error))") }
                lines.append("\(state) \(command): \(describe(runtime.instance)) made \(sourceViewer.masks.count) "
                             + "\(sourceViewer.stored.count) \(sourceViewer.derived.count)")
            }
            deliver("read", "as read")
            deliver("checked", "as read")
            deliver("short", "as read")
            sourceViewer.interval = 2.5
            deliver("checked", "interval")
            sourceViewer.isReversed = true
            deliver("checked", "reversed")
            deliver("unchecked", "reversed")
            sourceViewer.isReversed = false
            sourceViewer.slices.removeLast()
            deliver("checked", "fewer")
            output["lines"] = lines
            sourceViewer.derivedUnits.removeAll()
            do { try runtime.run(commandID: "units") } catch { output["units"] = message(error) }
            output["units"] = "\(describe(runtime.instance)) opened " + sourceViewer.derivedUnits.map {
                switch $0 {
                case nil: "none"
                case .source: "the source's"
                case .named(let unit): unit
                @unknown default: "another"
                }
            }.joined(separator: "|")
            runtime.deactivate()
        }
        sourceChecks[key] = output
    }
    probe["source"] = sourceChecks

    // Input and drawing: what the image view of a viewer gives the plugins.
    let interactionHost = FakeHost()
    let shown = FakeViewer()
    interactionHost.viewers = [shown]
    var interaction: [String: Any] = [:]
    if let runtime = load(arguments[1], entry: "ProbePlugins.InteractionPlugin", host: interactionHost, output: &interaction) {
        let plugin = runtime.instance
        func input(_ kind: IsiXViewerInput.Kind, _ x: Double, _ characters: String? = nil) -> Bool {
            runtime.handleInput(IsiXViewerInput(kind: kind, viewerID: shown.viewerID, position: IsiXSlicePosition(slice: 2, phase: 0),
                                                location: IsiXPixelPoint(x: x, y: 3), characters: characters))
        }
        interaction["inputKinds"] = runtime.inputKinds.rawValue
        interaction["taken"] = [input(.mouseDown, 1), input(.mouseDown, 6), input(.mouseDragged, 1), input(.keyDown, 0, "x"), input(.keyDown, 0, "y")]
        interaction["overlaysBefore"] = runtime.hasOverlays(on: shown.viewerID)
        try? runtime.run(commandID: "overlay")
        interaction["overlaysAfter"] = runtime.hasOverlays(on: shown.viewerID)
        interaction["redrawsForOverlay"] = shown.redraws
        // An 8 x 6 image drawn 4 device pixels a pixel, rows down, the centre of the first pixel at (0, 0).
        if let context = CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 32 * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.translateBy(x: 0, y: 24)
            context.scaleBy(x: 4, y: -4)
            context.translateBy(x: 0.5, y: 0.5)
            context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            runtime.drawOverlays(IsiXOverlayContext(cgContext: context, viewerID: shown.viewerID,
                                                    position: IsiXSlicePosition(slice: 2, phase: 0), pointSize: 0.5))
            // Each overlay starts from a graphics state of its own, and leaves the host's as it was.
            context.fill(CGRect(x: 6.5, y: 4.5, width: 1, height: 1))
            let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
            interaction["greenPixels"] = (0..<6).flatMap { r in (0..<8).compactMap { c -> String? in
                bytes[((4 * r + 2) * 32 + 4 * c + 2) * 4 + 1] > 200 ? "\(c),\(r)" : nil } }
            interaction["bluePixels"] = (0..<6).flatMap { r in (0..<8).compactMap { c -> String? in
                bytes[((4 * r + 2) * 32 + 4 * c + 2) * 4 + 2] > 200 ? "\(c),\(r)" : nil } }
        }
        try? runtime.run(commandID: "drop")
        interaction["inputKindsAfterDrop"] = runtime.inputKinds.rawValue
        interaction["overlaysAfterDrop"] = runtime.hasOverlays(on: shown.viewerID)
        interaction["takenAfterDrop"] = input(.mouseDown, 1)
        try? runtime.run(commandID: "overlay")
        runtime.deactivate()
        interaction["overlaysAfterDeactivate"] = runtime.hasOverlays(on: shown.viewerID)
        interaction["takenAfterDeactivate"] = input(.mouseDown, 1)
        interaction["record"] = describe(plugin)
    }
    probe["interaction"] = interaction

    // A viewer the plugin opened itself, alone or with several series: the
    // plugin draws over it and takes its input as on one the context gave it.
    var openedViewer: [String: Any] = [:]
    let openingHost = FakeDatabaseHost()
    openingHost.known = ["1.2.1", "1.2.2"]
    if let runtime = load(arguments[1], entry: "ProbePlugins.OpenedViewerPlugin", host: openingHost,
                          capabilities: [.databaseRead, .viewerRead, .viewer4D], output: &openedViewer) {
        let plugin = runtime.instance
        let viewers = openingHost.viewers
        openedViewer["overlays"] = viewers.map { runtime.hasOverlays(on: $0.viewerID) }
        openedViewer["redrawsForOverlay"] = viewers.map(\.redraws)
        var taken: [Bool] = []
        if let context = CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 8 * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            for viewer in viewers {
                let position = IsiXSlicePosition(slice: 2, phase: 0)
                runtime.drawOverlays(IsiXOverlayContext(cgContext: context, viewerID: viewer.viewerID, position: position, pointSize: 1))
                taken.append(runtime.handleInput(IsiXViewerInput(kind: .mouseDown, viewerID: viewer.viewerID, position: position,
                                                                 location: IsiXPixelPoint(x: 1, y: 3), characters: nil)))
            }
        }
        openedViewer["taken"] = taken
        try? runtime.run(commandID: "drop")
        openedViewer["overlaysAfterDrop"] = viewers.map { runtime.hasOverlays(on: $0.viewerID) }
        runtime.deactivate()
        openedViewer["record"] = describe(plugin)
    }
    probe["openedViewer"] = openedViewer
    probe["network"] = exerciseNetwork(arguments[1])
    result["probe"] = probe

    // Bundles refused before loading: none of their code may be mapped.
    var refused: [String: Any] = [:]
    for url in arguments.dropFirst(2) {
        var output: [String: Any] = [:]
        let runtime = load(url, host: FakeHost(), output: &output)
        let executable = url.appendingPathComponent("Contents/MacOS")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: executable.path)) ?? []
        output["mapped"] = files.contains { isMapped(executable.appendingPathComponent($0).path) }
        output["loaded"] = runtime != nil
        refused[url.lastPathComponent] = output
    }
    result["refused"] = refused
    return result
}

/// The peak of the memory the process has held, in MB.
func peakResidentMB() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_maxrss) / 1_048_576
}

/// What a measurement found, and whether it is over.
@MainActor
final class Measurement {
    var fields: [String: Any] = [:]
    var finished = false
}

/// The time and the memory a plugin's read of a series of 300 images of
/// 512 x 512 takes through the kit: `--measure-volume` on a host that has
/// the call (one block filled off the main actor), `--measure-volume-former`
/// on one that predates it (the kit copies the images one at a time).
@MainActor
func measureVolume(former: Bool) -> [String: Any] {
    let large = FakeViewer(sliceCount: 300, columns: 512, rows: 512)
    let backend: any IsiXViewerBackend = former ? FormerViewer(large) : large
    let viewer = IsiXViewer(backend: backend, capabilities: [.viewerRead, .viewerVolume])
    let before = peakResidentMB()
    let measurement = Measurement()
    measurement.fields = ["host": former ? "former" : "current", "viewerMB": Double(512 * 512 * 300 * 4) / 1_048_576]
    Task { @MainActor in
        let clock = ContinuousClock(), started = clock.now
        do {
            let volume = try await viewer.volume(phase: 0)
            let elapsed = clock.now - started
            measurement.fields["seconds"] = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            measurement.fields["voxels"] = volume.voxels.count
            let corners = volume[0, 0, 0] == 0 && volume[511, 511, 299] == Float(35_521)
            let middle = Array(volume.values(ofSlice: 150)) == large.slices[150]
            measurement.fields["equal"] = corners && middle
        } catch {
            measurement.fields["error"] = "\(error)"
        }
        measurement.finished = true
    }
    let deadline = Date().addingTimeInterval(300)
    while !measurement.finished && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    measurement.fields["peakBeforeMB"] = before
    measurement.fields["peakAfterMB"] = peakResidentMB()
    return measurement.fields
}

let data = MainActor.assumeIsolated {
    let measuring = CommandLine.arguments.dropFirst().first
    let report = measuring == "--measure-volume" || measuring == "--measure-volume-former"
        ? measureVolume(former: measuring == "--measure-volume-former") : run()
    return try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
}
print(String(decoding: data, as: UTF8.self))
