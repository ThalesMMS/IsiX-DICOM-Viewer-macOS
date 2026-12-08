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
    /// The segmentation series whose segment numbers the label values are:
    /// the series the layer was read from, or saved as a label map. What
    /// the user sets of its labels is remembered under it
    /// (`MaskLabelPresentationMemory`); nil for any other layer, a layer
    /// saved as BINARY among them, whose segments are numbered anew.
    public var segmentationSeriesInstanceUID: String?
    /// The opacity the viewer gives every layer, from 0 to 1, times the
    /// layer's own: the palette blends both (`MaskLayerStore.globalOpacity`).
    public private(set) var viewerOpacity: Double = 1
    public let placement: MaskPlacement?
    /// Where the voxels lie in the patient's millimetres, when the placement
    /// says so: what a reformatted plane samples. Nil without, and then the
    /// layer is drawn only over the images it was laid on.
    public let grid: MaskVolumeGrid?
    /// What the 2D picture blends: made again when a label, the opacity or
    /// the visibility changes, not when a slice is drawn.
    public private(set) var palette: MaskPalette
    /// Advance when the voxels, and when the palette, change: a texture made
    /// for one revision is not drawn for another.
    public private(set) var voxelRevision = 0
    public private(set) var paletteRevision = 0

    public init(id: UUID = UUID(), name: String, key: MaskVolumeKey, volume: MaskLabelVolume, labels: [MaskLabel],
                opacity: Double = 0.5, isVisible: Bool = true, placement: MaskPlacement? = nil) throws {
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
        byVolume[layer.key, default: []].append(laid)
        order.append(layer.id)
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
        guard let layer = layer(id) else { throw MaskLayerError.layerNotFound }
        byVolume[layer.key]?.removeAll { $0.id == id }
        if byVolume[layer.key]?.isEmpty == true { byVolume[layer.key] = nil }
        order.removeAll { $0 == id }
        if order.isEmpty { isHidden = false }
        return layer
    }

    /// The layers left when the viewer shows the series of `key`, any of its
    /// phases, are kept; the others are removed, and returned. Nil removes
    /// every layer: the viewer closes, or shows no series.
    @discardableResult
    public mutating func detach(keepingSeriesOf key: MaskVolumeKey?) -> [MaskLayer] {
        let leaving = layers.filter { layer in key.map { !layer.key.sameSeries(as: $0) } ?? true }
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
