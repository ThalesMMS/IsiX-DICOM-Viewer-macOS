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

/// The volume a mask layer lies on: a series, by the DICOM identifiers the
/// database stores, and one phase of it. A 4D series has one volume a phase.
public struct MaskVolumeKey: Sendable, Hashable, CustomStringConvertible {
    public let studyInstanceUID: String
    public let seriesInstanceUID: String
    public let frameOfReferenceUID: String
    public let phase: Int

    public init(studyInstanceUID: String, seriesInstanceUID: String, frameOfReferenceUID: String, phase: Int) {
        self.studyInstanceUID = studyInstanceUID
        self.seriesInstanceUID = seriesInstanceUID
        self.frameOfReferenceUID = frameOfReferenceUID
        self.phase = phase
    }

    /// The same series, whatever the phase.
    public func sameSeries(as other: MaskVolumeKey) -> Bool {
        studyInstanceUID == other.studyInstanceUID && seriesInstanceUID == other.seriesInstanceUID
            && frameOfReferenceUID == other.frameOfReferenceUID
    }

    /// The same series at another phase.
    public func at(phase: Int) -> MaskVolumeKey {
        MaskVolumeKey(studyInstanceUID: studyInstanceUID, seriesInstanceUID: seriesInstanceUID,
                      frameOfReferenceUID: frameOfReferenceUID, phase: phase)
    }

    public var description: String { "\(studyInstanceUID)/\(seriesInstanceUID)@\(frameOfReferenceUID)[\(phase)]" }
}

/// Where each slice of the volume lay when the layer was laid on it: the
/// orientation of the images (the row and the column directions) and the
/// position of each one's first pixel, in millimetres. A slice shown later
/// at another place - the series resliced in another plane, or turned end
/// for end - is not the slice the labels were made for; with the pixel
/// spacing, the labels are sampled on such a plane instead (`MaskVolumeGrid`).
public struct MaskPlacement: Sendable, Equatable {
    public let orientation: [Double]
    public let origins: [SIMD3<Double>]
    /// The distance between the centres of two columns and of two rows, in
    /// millimetres, and the slices' thickness; nil when not known.
    public let columnSpacing: Double?
    public let rowSpacing: Double?
    public let sliceThickness: Double?

    /// Nil unless `orientation` has six finite values and every origin is
    /// finite. A spacing or a thickness that is not a positive number is not known.
    public init?(orientation: [Double], origins: [SIMD3<Double>], columnSpacing: Double? = nil, rowSpacing: Double? = nil,
                 sliceThickness: Double? = nil) {
        guard orientation.count == 6, orientation.allSatisfy(\.isFinite),
              origins.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        func known(_ value: Double?) -> Double? { value.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
        self.orientation = orientation
        self.origins = origins
        self.columnSpacing = known(columnSpacing)
        self.rowSpacing = known(rowSpacing)
        self.sliceThickness = known(sliceThickness)
    }

    /// Positions within a hundredth of a millimetre, directions within
    /// rounding: the same image read again.
    static let positionTolerance = 0.01, directionTolerance = 1e-4

    func holds(slice: Int, origin: SIMD3<Double>, orientation shown: [Double]) -> Bool {
        guard origins.indices.contains(slice), shown.count >= 6 else { return false }
        let delta = origins[slice] - origin
        return (delta * delta).sum().squareRoot() <= Self.positionTolerance
            && zip(orientation, shown.prefix(6)).allSatisfy { abs($0 - $1) <= Self.directionTolerance }
    }

    /// For each slice, the index in `shown` of the image that lies where the
    /// slice was laid: the viewer may have turned its stack end for end, or
    /// put it in the order of the positions, since. Nil unless each slice has
    /// one image and each image one slice. Images that share a position -
    /// several echoes, or images without one - are told apart only by a stack
    /// in the order it had, or in the opposite one.
    public func images(among shown: [(origin: SIMD3<Double>, orientation: [Double])]) -> [Int]? {
        guard shown.count == origins.count else { return nil }
        func lies(_ slice: Int, _ image: Int) -> Bool {
            holds(slice: slice, origin: shown[image].origin, orientation: shown[image].orientation)
        }
        let slices = Array(origins.indices)
        if slices.allSatisfy({ lies($0, $0) }) { return slices }
        let last = slices.count - 1
        if slices.allSatisfy({ lies($0, last - $0) }) { return slices.reversed() }
        var found: [Int] = []
        for slice in slices {
            let here = slices.filter { lies(slice, $0) }
            guard here.count == 1 else { return nil }
            found.append(here[0])
        }
        return Set(found).count == found.count ? found : nil
    }
}

/// The image of a file a slice of a layer was laid on. The stack a viewer
/// shows cannot answer it later: a change of plane makes every slice a copy of
/// the first, the image's record included, and the stack may be turned end for
/// end.
public struct MaskSliceImage: Sendable, Hashable {
    public let sopInstanceUID: String
    /// The frame of a multi-frame image, from 1; nil for a single frame.
    public let frameNumber: Int?

    /// Nil without an identifier.
    public init?(sopInstanceUID: String?, frameNumber: Int?) {
        guard let sopInstanceUID, !sopInstanceUID.isEmpty else { return nil }
        self.sopInstanceUID = sopInstanceUID
        self.frameNumber = frameNumber
    }

    /// The images of a layer's `slices`, when each is known and none stands
    /// for two slices; otherwise nil: the slices were computed, not read.
    static func known(_ images: [MaskSliceImage?], slices: Int) -> [MaskSliceImage]? {
        let named = images.compactMap { $0 }
        return named.count == slices && images.count == slices && Set(named).count == slices ? named : nil
    }
}

/// The image a 2D view shows, where a layer is asked for its labels.
public struct MaskImagePlace: Sendable, Equatable {
    public let slice: Int
    /// How many images the view's series has at this phase.
    public let sliceCount: Int
    public let columns: Int
    public let rows: Int
    public let origin: SIMD3<Double>
    /// The row and the column directions, six values.
    public let orientation: [Double]

    public init(slice: Int, sliceCount: Int, columns: Int, rows: Int, origin: SIMD3<Double>, orientation: [Double]) {
        self.slice = slice
        self.sliceCount = sliceCount
        self.columns = columns
        self.rows = rows
        self.origin = origin
        self.orientation = orientation
    }
}

/// One mask layer of a viewer: a label volume on one volume of a series,
/// its labels, and how it is shown.
public struct MaskLayer: Sendable {
    public let id: UUID
    public var name: String
    /// The volume the layer lies on.
    public let key: MaskVolumeKey
    public private(set) var volume: MaskLabelVolume
    /// In the order of their values.
    public private(set) var labels: [MaskLabel]
    /// From 0 to 1, times each label's opacity.
    public private(set) var opacity: Double
    public private(set) var isVisible: Bool
    /// The series the layer was saved as, once it was.
    public var savedSeriesInstanceUID: String?
    /// A complete persisted segmentation matching the current voxels and
    /// label meanings. Retain the historical UIDs for the panel after edits.
    public private(set) var currentSeriesInstanceUID: String?
    /// The title that segmentation was written with, which names the layer
    /// when it is opened again; `name` is what the viewer calls it meanwhile.
    public private(set) var savedTitle: String?
    /// Whether that segmentation was written from this layer, which then
    /// still holds its voxels and names as they were in memory, and not those
    /// the file gives back.
    public var isSavedHere: Bool { currentSeriesInstanceUID != nil && segmentationInstanceUID == nil }
    /// The segmentation series whose segment numbers the label values are:
    /// the series the layer was read from, or saved as a label map. What
    /// the user sets of its labels is remembered under it
    /// (`MaskLabelPresentationMemory`); nil for any other layer, a layer
    /// saved as BINARY among them, whose segments are numbered anew.
    public var segmentationSeriesInstanceUID: String?
    /// Original object of a layer, including when its series contains several
    /// objects or overlapping segments required more than one layer.
    public private(set) var segmentationInstanceUID: String?
    /// The opacity the viewer gives every layer, from 0 to 1, times the
    /// layer's own: the palette blends both (`MaskLayerStore.globalOpacity`).
    public private(set) var viewerOpacity: Double = 1
    public let placement: MaskPlacement?
    /// Where the voxels lie in the patient's millimetres, when the placement
    /// says so: what a reformatted plane samples. Nil without, and then the
    /// layer is drawn only over the images it was laid on.
    public let grid: MaskVolumeGrid?
    /// The image each slice was laid on, whatever stack the viewer shows
    /// since; nil for a layer laid on slices that are not the files'.
    public let sliceImages: [MaskSliceImage]?
    /// What the 2D picture blends: made again when a label, the opacity or
    /// the visibility changes, not when a slice is drawn.
    public private(set) var palette: MaskPalette
    /// Advance when the voxels, and when the palette, change: a texture made
    /// for one revision is not drawn for another.
    public private(set) var voxelRevision = 0
    /// DICOM Tracking UID by segment number, valid only for the directly
    /// loaded, unedited segmentation. Display-only changes preserve it.
    public private(set) var trackingUIDs = [Int: String]()
    /// What made each segment of the segmentation the layer was read from or
    /// saved as. An edit keeps it, as the origin of what was edited.
    public private(set) var segmentAlgorithms = [Int: MaskSegmentAlgorithm]()
    public private(set) var anatomyReview: AnatomyReviewRecord?
    public private(set) var paletteRevision = 0

    public init(id: UUID = UUID(), name: String, key: MaskVolumeKey, volume: MaskLabelVolume, labels: [MaskLabel],
                opacity: Double = 0.5, isVisible: Bool = true, placement: MaskPlacement? = nil,
                sliceImages: [MaskSliceImage?] = [], anatomyReview: AnatomyReviewRecord? = nil) throws {
        if let anatomyReview {
            guard anatomyReview.belongs(to: key),
                  Set(anatomyReview.regions.keys) == Set(labels.map(\.value)) else { throw MaskLayerError.dimensionMismatch }
            self.anatomyReview = anatomyReview
        }
        if let problem = MaskPalette.problem(with: labels, maximumLabel: volume.storage.maximumLabel) {
            throw MaskLayerError.invalidValue(problem)
        }
        guard opacity.isFinite, (0...1).contains(opacity) else {
            throw MaskLayerError.invalidValue("The opacity of the layer is not between 0 and 1.")
        }
        guard placement.map({ $0.origins.count == volume.slices }) ?? true else { throw MaskLayerError.dimensionMismatch }
        self.id = id
        self.name = name
        self.key = key
        self.volume = volume
        self.labels = labels.sorted { $0.value < $1.value }
        self.opacity = opacity
        self.isVisible = isVisible
        self.placement = placement
        self.sliceImages = MaskSliceImage.known(sliceImages, slices: volume.slices)
        grid = placement.flatMap { MaskVolumeGrid(columns: volume.columns, rows: volume.rows, placement: $0) }
        palette = MaskPalette(labels: self.labels, layerOpacity: opacity)
    }

    /// Changes what is given, all or nothing. Each label given takes the
    /// place of the label of its value, or joins the others; the labels not
    /// given stay as they are.
    public mutating func update(name: String? = nil, opacity: Double? = nil, isVisible: Bool? = nil,
                                labels changed: [MaskLabel]? = nil) throws {
        var merged = labels
        if let changed {
            if let problem = MaskPalette.problem(with: changed, maximumLabel: volume.storage.maximumLabel) {
                throw MaskLayerError.invalidValue(problem)
            }
            var byValue = Dictionary(uniqueKeysWithValues: labels.map { ($0.value, $0) })
            for label in changed { byValue[label.value] = label }
            merged = byValue.values.sorted { $0.value < $1.value }
        }
        if let opacity, !(opacity.isFinite && (0...1).contains(opacity)) {
            throw MaskLayerError.invalidValue("The opacity of the layer is not between 0 and 1.")
        }
        if let name { self.name = name }
        let paletteChanges = changed != nil || (opacity.map { $0 != self.opacity } ?? false)
        if changed != nil && !sameMeanings(as: merged) {
            currentSeriesInstanceUID = nil
            segmentationInstanceUID = nil
            trackingUIDs.removeAll()
            markAlgorithmsEdited()
            anatomyReview = nil
        }
        labels = merged
        if let opacity { self.opacity = opacity }
        if let isVisible { self.isVisible = isVisible }
        if paletteChanges {
            palette = MaskPalette(labels: labels, layerOpacity: self.opacity * viewerOpacity)
            paletteRevision += 1
        }
    }

    /// Sets the opacity the viewer gives every layer; a change makes the
    /// palette again, as a change of the layer's own opacity does.
    mutating func setViewerOpacity(_ value: Double) {
        guard value != viewerOpacity else { return }
        viewerOpacity = value
        palette = MaskPalette(labels: labels, layerOpacity: opacity * viewerOpacity)
        paletteRevision += 1
    }

    public mutating func replace(slices: Range<Int>, with storage: MaskLabelVolume.Storage) throws {
        try volume.replace(slices: slices, with: storage)
        voxelRevision += 1
        currentSeriesInstanceUID = nil
        segmentationInstanceUID = nil
        trackingUIDs.removeAll()
        markAlgorithmsEdited()
        anatomyReview = nil
    }

    /// A segment an algorithm made and someone changed is the work of both. A
    /// review is over with the change, and is not the origin of anything.
    private mutating func markAlgorithmsEdited() {
        segmentAlgorithms = segmentAlgorithms.filter { !$0.value.isAnatomyReview }.mapValues(\.edited)
    }

    private func sameMeanings(as other: [MaskLabel]) -> Bool {
        labels.elementsEqual(other) { a, b in
            a.value == b.value && a.name == b.name && a.category == b.category && a.type == b.type
        }
    }

    public mutating func markRead(from uid: String, complete: Bool, instance: String? = nil, tracking: [Int:String] = [:],
                                  algorithms: [Int:MaskSegmentAlgorithm] = [:], review: AnatomyReviewRecord? = nil) {
        segmentationSeriesInstanceUID = uid
        segmentationInstanceUID = voxelRevision == 0 ? instance : nil
        currentSeriesInstanceUID = complete && voxelRevision == 0 ? uid : nil
        // A part of a segmentation was made by its algorithm all the same.
        bind(tracking: tracking, algorithms: algorithms)
        anatomyReview = currentSeriesInstanceUID == nil ? nil : review.flatMap {
            $0.belongs(to: key) && Set($0.regions.keys) == Set(labels.map(\.value)) ? $0 : nil
        }
    }

    private mutating func bind(tracking: [Int:String], algorithms: [Int:MaskSegmentAlgorithm]) {
        let values = Set(labels.map(\.value))
        segmentAlgorithms = algorithms.filter { values.contains($0.key) }
        let occurrences = Dictionary(grouping:tracking.values,by:{ $0 })
        trackingUIDs = currentSeriesInstanceUID == nil ? [:] : tracking.filter { number,value in
            values.contains(number) && occurrences[value]?.count == 1 &&
            (1...64).contains(value.utf8.count) && value.contains(".") &&
            value.split(separator:".",omittingEmptySubsequences:false).allSatisfy { part in
                !part.isEmpty && (part.count == 1 || part.first != "0") && part.utf8.allSatisfy { (48...57).contains($0) }
            }
        }
    }

    /// Encoding is asynchronous. Never associate an older file with a layer
    /// edited while the writer ran, even if its total voxel count is unchanged.
    public mutating func markSaved(as uid: String, labelMap: Bool, snapshot: MaskLayer, title: String? = nil,
                                   tracking: [Int:String] = [:], algorithms: [Int:MaskSegmentAlgorithm] = [:]) {
        guard id == snapshot.id, voxelRevision == snapshot.voxelRevision,
              sameMeanings(as: snapshot.labels), anatomyReview == snapshot.anatomyReview else { return }
        savedSeriesInstanceUID = uid
        currentSeriesInstanceUID = uid
        // A Series Description holds 64 characters, without the spaces around them.
        savedTitle = title.map { String($0.prefix(64)).trimmingCharacters(in: .whitespaces) }
        bind(tracking: tracking, algorithms: algorithms)
        if labelMap { segmentationSeriesInstanceUID = uid }
    }

    /// Where each slice was laid and the image it was laid on, for what
    /// names them outside the viewer, whatever stack it shows since. The
    /// slices name no image when the layer does not know them; nil without
    /// positions.
    public var sourceSlices: [MaskSourceSlice]? {
        placement.map { placement in
            placement.origins.enumerated().map { index, origin in
                MaskSourceSlice(sopInstanceUID: sliceImages?[index].sopInstanceUID, frameNumber: sliceImages?[index].frameNumber,
                                origin: origin, orientation: placement.orientation)
            }
        }
    }

    /// The images the layer lies on, whatever stack the viewer shows since:
    /// its own, or `shown`, those of the stack, for a layer that knows none.
    /// These are put in the order of the slices, which the stack may have
    /// been turned from since.
    public func sourceSlices(shown: @autoclosure () -> [MaskSourceSlice]?) -> [MaskSourceSlice]? {
        guard sliceImages == nil else { return sourceSlices }
        guard let shown = shown() else { return nil }
        let places = placement?.images(among: shown.map { (origin: $0.origin, orientation: $0.orientation) })
        return places.map { $0.map { shown[$0] } } ?? shown
    }

    /// The same layer with its slices counted from the other end, as it would
    /// be laid on a stack turned end for end.
    func turned() throws -> MaskLayer {
        var copy = try MaskLayer(
            id: id, name: name, key: key, volume: volume.turned(), labels: labels, opacity: opacity, isVisible: isVisible,
            placement: placement.flatMap {
                MaskPlacement(orientation: $0.orientation, origins: $0.origins.reversed(), columnSpacing: $0.columnSpacing,
                              rowSpacing: $0.rowSpacing, sliceThickness: $0.sliceThickness)
            }, sliceImages: sliceImages?.reversed() ?? [], anatomyReview: anatomyReview)
        copy.setViewerOpacity(viewerOpacity)
        copy.savedSeriesInstanceUID = savedSeriesInstanceUID
        copy.currentSeriesInstanceUID = currentSeriesInstanceUID
        copy.savedTitle = savedTitle
        copy.segmentationSeriesInstanceUID = segmentationSeriesInstanceUID
        copy.segmentationInstanceUID = segmentationInstanceUID
        copy.voxelRevision = voxelRevision
        copy.trackingUIDs = trackingUIDs
        copy.segmentAlgorithms = segmentAlgorithms
        copy.paletteRevision = paletteRevision
        return copy
    }

    /// Whether the layer's labels are those of the image at `place`: the
    /// grid is the volume's, and the image lies where its slice lay.
    public func lies(on place: MaskImagePlace) -> Bool {
        guard place.columns == volume.columns, place.rows == volume.rows, place.sliceCount == volume.slices,
              (0..<volume.slices).contains(place.slice) else { return false }
        return placement?.holds(slice: place.slice, origin: place.origin, orientation: place.orientation) ?? true
    }

    /// The labels of one slice and the palette, for the 2D picture.
    public func plane(_ slice: Int) -> MaskPlane {
        MaskPlane(labels: volume.plane(slice), bytesPerLabel: volume.bytesPerLabel, columns: volume.columns,
                  rows: volume.rows, palette: palette, planeKey: "\(id.uuidString)/\(voxelRevision)/\(slice)",
                  paletteKey: paletteKey)
    }

    /// Names the palette's bytes, for a slice of the layer, a plane sampled
    /// from it or its whole volume.
    public var paletteKey: String { "\(id.uuidString)/\(paletteRevision)" }

    /// Names the voxels: a picture of the whole volume uploads them once for a key.
    public var voxelKey: String { "\(id.uuidString)/\(voxelRevision)" }
}

/// What the 2D picture of one image draws of one layer: the labels of its
/// slice and the layer's palette. The keys name what the bytes are, so that a
/// texture made for them is made once: scrolling changes the plane's key, a
/// change of a label or of the opacity the palette's.
public struct MaskPlane: Sendable {
    /// One label per pixel, row after row; see `MaskLabelVolume.plane(_:)`.
    public let labels: Data
    public let bytesPerLabel: Int
    public let columns: Int
    public let rows: Int
    public let palette: MaskPalette
    public let planeKey: String
    public let paletteKey: String
}

/// The mask layers of one viewer, kept by the volume each lies on: a series
/// and a phase. A viewer holds at most `maximumLayers`. The layers of a series
/// go when the viewer shows another series or closes (`detach`); those of the
/// other phases of its series stay while one phase is shown.
///
/// The viewer also hides every layer at once (`isHidden`) and gives them all
/// an opacity of its own (`globalOpacity`), without changing what each layer
/// and each label says of itself.
public struct MaskLayerStore: Sendable {
    public static let maximumLayers = 4

    private var byVolume: [MaskVolumeKey: [MaskLayer]] = [:]
    /// The order the layers were laid in, which is the order they are drawn in.
    private var order: [UUID] = []

    /// Save only the eye settings. Opacity, colour, edited voxels and
    /// segmentation metadata must survive a temporary isolation.
    private struct Isolation: Sendable {
        let id: UUID
        let hidden: Bool
        let labels: [Int: Bool]
        var layers: [UUID: Bool]
    }
    private var isolation: Isolation?
    public var volumeIsolation: UUID? { isolation?.id }

    /// The opacity the viewer gives every layer, from 0 to 1, times each
    /// layer's own. It stays when layers come and go.
    public private(set) var globalOpacity: Double = 1
    /// Whether every layer is hidden at once: no plane is drawn while it is,
    /// and each layer and each label keep their own visibility for when the
    /// layers are shown again. A viewer left without a layer shows the next
    /// ones it is given.
    public private(set) var isHidden = false

    public init() {}

    public var count: Int { order.count }
    public var isEmpty: Bool { order.isEmpty }

    /// Hides or shows every layer at once. A viewer without a layer has
    /// nothing to hide and stays as it is.
    public mutating func setHidden(_ hidden: Bool) {
        isHidden = hidden && !isEmpty
    }

    /// Sets the opacity the viewer gives every layer, now and to the layers
    /// laid later.
    public mutating func setGlobalOpacity(_ value: Double) throws {
        guard value.isFinite, (0...1).contains(value) else {
            throw MaskLayerError.invalidValue("The opacity of the masks is not between 0 and 1.")
        }
        globalOpacity = value
        for key in Array(byVolume.keys) {
            for index in byVolume[key]?.indices ?? 0..<0 { byVolume[key]?[index].setViewerOpacity(value) }
        }
    }

    /// Every layer, in the order they were laid.
    public var layers: [MaskLayer] { order.compactMap(layer) }

    public func layer(_ id: UUID) -> MaskLayer? {
        for layers in byVolume.values { if let found = layers.first(where: { $0.id == id }) { return found } }
        return nil
    }

    /// The layers of one volume, in the order they were laid.
    public func layers(on key: MaskVolumeKey) -> [MaskLayer] { byVolume[key] ?? [] }

    public mutating func add(_ layer: MaskLayer) throws {
        guard count < Self.maximumLayers else { throw MaskLayerError.tooManyLayers(maximum: Self.maximumLayers) }
        guard self.layer(layer.id) == nil else { throw MaskLayerError.invalidValue("The layer is laid already.") }
        var laid = layer
        laid.setViewerOpacity(globalOpacity)
        if let selected = volumeIsolation, self.layer(selected)?.key == layer.key {
            try laid.update(isVisible: false)
            isolation?.layers[layer.id] = layer.isVisible
        }
        byVolume[layer.key, default: []].append(laid)
        order.append(layer.id)
    }

    /// A nearer surface from another layer may obscure the selected label,
    /// even at a voxel inside it. Hide the other layers on this phase only.
    /// Commit the switch together so a rejected selection leaves the old one
    /// intact. With no active isolation, Restore shows the requested layer.
    public mutating func isolateInVolume(layer id: UUID, labels: Set<Int>?) throws {
        guard let target = layer(id) else { throw MaskLayerError.layerNotFound }
        var next = self
        try next.endIsolation()
        if let labels, let selected = next.layer(id) {
            guard !labels.isEmpty, labels.isSubset(of: Set(selected.labels.map(\.value))) else {
                throw MaskLayerError.invalidValue("Choose labels of the selected layer.")
            }
            let siblings = next.layers(on: selected.key)
            next.isolation = Isolation(id: id, hidden: next.isHidden,
                labels: Dictionary(uniqueKeysWithValues: selected.labels.map { ($0.value, $0.isVisible) }),
                layers: Dictionary(uniqueKeysWithValues: siblings.map { ($0.id, $0.isVisible) }))
            for sibling in siblings where sibling.id != id && sibling.isVisible {
                try next.modify(sibling.id) { try $0.update(isVisible: false) }
            }
            let chosen = selected.labels.map { label in
                var changed = label
                changed.isVisible = labels.contains(label.value)
                return changed
            }
            try next.modify(id) { try $0.update(isVisible: true, labels: chosen) }
            next.setHidden(false)
        } else if isolation == nil {
            let shown = MaskLabelBrowsing.setting(target.labels, visible: true)
            try next.modify(id) { try $0.update(isVisible: true, labels: shown) }
            next.setHidden(false)
        }
        self = next
    }

    private mutating func endIsolation() throws {
        guard let saved = isolation else { return }
        for (id, visible) in saved.layers {
            try modify(id) { layer in
                let labels = id == saved.id ? layer.labels.map { label in
                    var changed = label
                    changed.isVisible = saved.labels[label.value] ?? label.isVisible
                    return changed
                } : nil
                try layer.update(isVisible: visible, labels: labels)
            }
        }
        setHidden(saved.hidden)
        isolation = nil
    }

    /// Changes the layer `id` in place and returns it as it is afterwards.
    @discardableResult
    public mutating func modify(_ id: UUID, _ change: (inout MaskLayer) throws -> Void) throws -> MaskLayer {
        guard let key = byVolume.first(where: { $0.value.contains { $0.id == id } })?.key,
              let index = byVolume[key]?.firstIndex(where: { $0.id == id }), var layer = byVolume[key]?.remove(at: index) else {
            throw MaskLayerError.layerNotFound
        }
        // Taken out of the store while it changes, so that its label volume
        // is not shared and is changed in place; put back whatever happens.
        defer { byVolume[key]?.insert(layer, at: index) }
        try change(&layer)
        return layer
    }

    @discardableResult
    public mutating func remove(_ id: UUID) throws -> MaskLayer {
        if id == volumeIsolation { try endIsolation() }
        guard let layer = layer(id) else { throw MaskLayerError.layerNotFound }
        isolation?.layers[id] = nil
        byVolume[layer.key]?.removeAll { $0.id == id }
        if byVolume[layer.key]?.isEmpty == true { byVolume[layer.key] = nil }
        order.removeAll { $0 == id }
        if order.isEmpty { isHidden = false }
        return layer
    }

    /// The layers of the series of `shown`, the volumes of the phases the
    /// viewer shows, are kept on any phase: the phases may be one series each.
    /// The others are removed, and returned. Without a volume every layer is
    /// removed: the viewer closes, or shows no series.
    @discardableResult
    public mutating func detach(keepingSeriesOf shown: [MaskVolumeKey]) -> [MaskLayer] {
        let leaving = layers.filter { layer in !shown.contains(where: layer.key.sameSeries) }
        for layer in leaving { _ = try? remove(layer.id) }
        return leaving
    }

    /// What the 2D picture of the image at `place` of the volume `key` draws:
    /// the plane of each visible layer laid on that volume whose labels are
    /// those of the image, in the order they were laid; none while every
    /// layer is hidden.
    public func planes(on key: MaskVolumeKey, at place: MaskImagePlace) -> [MaskPlane] {
        guard !isHidden else { return [] }
        return layers(on: key).filter { $0.isVisible && $0.lies(on: place) }.map { $0.plane(place.slice) }
    }

    /// What a picture of the whole volume `key` draws, a volume rendering:
    /// its visible layers, in the order they were laid; none while every
    /// layer is hidden.
    public func visibleLayers(on key: MaskVolumeKey) -> [MaskLayer] {
        isHidden ? [] : layers(on: key).filter(\.isVisible)
    }

    /// What the picture of a plane of the volume `key` draws, in the order
    /// the layers were laid: of each visible layer, the labels of its own
    /// slice when the picture is an image the layer was laid on (`place`,
    /// nil for a reformatted plane), or else its labels sampled on `plane`,
    /// kept in `sampled`, when the layer knows where it lies. None while
    /// every layer is hidden.
    public func planes(on key: MaskVolumeKey, at place: MaskImagePlace?, sampling plane: MaskSamplingPlane?,
                       sampled: inout MaskSampledPlanes) -> [MaskPlane] {
        guard !isHidden else { return [] }
        return layers(on: key).filter(\.isVisible).compactMap { layer in
            if let place, layer.lies(on: place) { return layer.plane(place.slice) }
            return plane.flatMap { sampled.plane(of: layer, on: $0) }
        }
    }
}
