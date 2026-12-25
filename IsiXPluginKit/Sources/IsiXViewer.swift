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

/// A client built with brush access must also load in a host that predates
/// it. Resolve this endpoint at run time without importing a new ABI symbol.
@objc(IsiXPluginBrushMaskAccess)
@MainActor
private final class BrushMaskAccess: NSObject {
    @objc static func readMask(_ box: NSMutableDictionary) {
        guard let viewer = box["viewer"] as? IsiXViewer, let id = box["id"] as? IsiXROIID else { return }
        do {
            try viewer.require(.roi)
            try viewer.require(.roiIdentity)
            guard let provider = viewer.backend as? any IsiXBrushMaskBackend else { return }
            box["mask"] = try provider.brushMask(of: id)
        } catch {
            box["failure"] = error
        }
    }
}

/// Identifies one viewer window for as long as the application runs.
public struct IsiXViewerID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID

    @_spi(IsiXHost)
    public init(rawValue: UUID) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue.uuidString }
}

/// Where a viewer is in its series.
public struct IsiXSlicePosition: Hashable, Sendable {
    public var slice: Int
    public var phase: Int

    public init(slice: Int, phase: Int) {
        self.slice = slice
        self.phase = phase
    }
}

/// A 2D viewer, as a plugin reaches it.
///
/// The handle does not keep the viewer open: once the user closes it,
/// `isOpen` is false and every call throws `IsiXPluginError.viewerClosed`.
/// What it returns are copies the plugin owns. Nothing it returns points into
/// the viewer's memory, so a plugin can keep and use them after the viewer
/// closes, and read them off the main actor.
@MainActor
public final class IsiXViewer {
    public nonisolated let id: IsiXViewerID
    let backend: any IsiXViewerBackend
    private let capabilities: Set<IsiXCapability>
    /// The plugin's registrations, for the overlays it adds; nil for a handle
    /// the host made itself.
    let registry: ObservationRegistry?

    @_spi(IsiXHost)
    public convenience init(backend: any IsiXViewerBackend, capabilities: Set<IsiXCapability>) {
        self.init(backend: backend, capabilities: capabilities, registry: nil)
    }

    init(backend: any IsiXViewerBackend, capabilities: Set<IsiXCapability>, registry: ObservationRegistry?) {
        self.id = backend.viewerID
        self.backend = backend
        self.capabilities = capabilities
        self.registry = registry
    }

    public var isOpen: Bool { backend.isOpen }

    func require(_ capability: IsiXCapability) throws {
        guard capabilities.contains(capability) else { throw IsiXPluginError.capabilityNotDeclared(capability) }
        guard backend.isOpen else { throw IsiXPluginError.viewerClosed }
    }

    // MARK: series and images

    public func series() throws -> IsiXSeriesSummary {
        try require(.viewerRead)
        return try backend.seriesSummary()
    }

    public func currentPosition() throws -> IsiXSlicePosition {
        try require(.viewerRead)
        return try backend.currentPosition()
    }

    /// Shows another slice of the current phase.
    public func setCurrentSlice(_ slice: Int) throws {
        try require(.viewerRead)
        try backend.setCurrentSlice(slice)
    }

    /// Shows another phase of a 4D series, at the same slice.
    public func setCurrentPhase(_ phase: Int) throws {
        try require(.viewerRead)
        try backend.setCurrentPhase(phase)
    }

    /// A copy of one image: the current slice and phase when nil.
    public func image(slice: Int? = nil, phase: Int? = nil) throws -> IsiXImage {
        try require(.viewerRead)
        return try backend.image(slice: slice, phase: phase)
    }

    /// The geometry of one image, without copying its pixels: the current
    /// slice and phase when nil.
    public func geometry(slice: Int? = nil, phase: Int? = nil) throws -> IsiXImageGeometry {
        try require(.viewerRead)
        return try backend.geometry(slice: slice, phase: phase)
    }

    /// The attributes of one image, without copying its pixels: the current
    /// slice and phase when nil.
    public func attributes(slice: Int? = nil, phase: Int? = nil) throws -> IsiXImageAttributes {
        try require(.viewerRead)
        return try backend.attributes(slice: slice, phase: phase)
    }

    // MARK: volumes

    /// Every image of `phase`, the phase shown when nil, as one block of
    /// voxels, with the geometry and the attributes of each image. Needs the
    /// `viewer.read` and `viewer.volume` capabilities.
    ///
    /// The host waits until the series has loaded and copies the images into
    /// the block off the main actor, without a copy of each image on the
    /// way: a series of 300 images of 512 x 512 is one block of 300 MB, the
    /// only copy made. Call it from an `IsiXTask` and pass its progress,
    /// which it reports to and whose cancellation stops it with
    /// `CancellationError`. Throws `phaseOutOfRange`, `dimensionMismatch`
    /// when the images differ in size, `invalidValue` for a colour series,
    /// `staleImage` when an image changed while it was copied (read again
    /// then), and `hostFailure`, whose text names the slices, when some have
    /// no acquired pixels: their files are incomplete or cannot be read, or
    /// the viewer inserted them empty to fill spacing gaps.
    public func volume(phase: Int? = nil, progress: IsiXTaskProgress? = nil) async throws -> IsiXVolume {
        try require(.viewerRead)
        try require(.viewerVolume)
        if let phase, phase < 0 { throw IsiXPluginError.phaseOutOfRange(phase) }
        return try await backend.volume(phase: phase, progress: progress)
    }

    /// The statistics of the ROIs `ids` over the images they lie on, as one
    /// region: the pixels each ROI measures on its image (the pixels of
    /// `statistics(of:)`), a pixel inside two ROIs of an image counted once.
    /// Needs the `roi` and `viewer.volume` capabilities.
    ///
    /// The ROIs must lie on one phase and enclose an area: rectangles,
    /// ovals, polygons and brushes. Throws `roiNotFound` for a ROI that is
    /// gone, `unsupportedROIKind` for one without an area, and `invalidROI`
    /// for an empty list or ROIs of several phases, and `hostFailure` for a
    /// ROI on a slice without acquired pixels, as `volume(phase:progress:)`,
    /// and for ROIs whose values, as the files map them, are of different
    /// quantities or units.
    /// Reports to `progress` and stops with `CancellationError` when it is
    /// cancelled.
    public func volumeStatistics(of ids: [IsiXROIID], progress: IsiXTaskProgress? = nil) async throws -> IsiXVolumeStatistics {
        try require(.roi)
        try require(.viewerVolume)
        guard !ids.isEmpty else { throw IsiXPluginError.invalidROI("No ROI to measure.") }
        return try await backend.volumeStatistics(of: ids, progress: progress)
    }

    /// The statistics of the voxels of the layer `id` that hold `label`, over
    /// every image of the layer's phase. Needs the `viewer.mask` and
    /// `viewer.volume` capabilities.
    ///
    /// The host waits until the series has loaded and measures off the main
    /// actor; call it from an `IsiXTask` and pass its progress, which it
    /// reports to and whose cancellation stops it with `CancellationError`.
    /// Throws `maskLayerNotFound` once the layer is gone, `invalidValue` for
    /// a label beyond the layer's kind, `dimensionMismatch` when a slice of
    /// the layer has no image where it was laid, `staleImage` when an image
    /// changed while it was measured, and `hostFailure` when slices of the
    /// phase have no acquired pixels, as `volume(phase:progress:)`.
    public func volumeStatistics(ofLabel label: Int, inMaskLayer id: IsiXMaskLayerID,
                                 progress: IsiXTaskProgress? = nil) async throws -> IsiXVolumeStatistics {
        try require(.viewerMask)
        try require(.viewerVolume)
        guard (1...65535).contains(label) else {
            throw IsiXPluginError.invalidValue("Label \(label) is outside 1...65535; 0 is the background.")
        }
        return try await backend.volumeStatistics(ofLabel: label, inMaskLayer: id, progress: progress)
    }

    public func windowLevel() throws -> IsiXWindowLevel {
        try require(.viewerRead)
        return try backend.windowLevel()
    }

    public func setWindowLevel(_ windowLevel: IsiXWindowLevel) throws {
        try require(.viewerWrite)
        try backend.setWindowLevel(windowLevel)
    }

    /// Replaces the pixels of the image `image` was read from, in memory, and
    /// redraws. The source files are not changed.
    ///
    /// Throws `staleImage` if that image changed or was replaced since it was
    /// read, and `dimensionMismatch` unless `pixels` has the same size and
    /// format as `image.pixels`.
    public func commit(_ pixels: IsiXPixelData, replacing image: IsiXImage) throws {
        try require(.viewerWrite)
        guard image.viewerID == id else { throw IsiXPluginError.staleImage }
        switch (pixels, image.pixels) {
        case (.float32(let new), .float32(let old)) where new.width == old.width && new.height == old.height && new.channels == old.channels:
            break
        case (.rgba8(let new), .rgba8(let old)) where new.width == old.width && new.height == old.height && new.channels == old.channels:
            break
        default:
            throw IsiXPluginError.dimensionMismatch
        }
        try backend.commit(pixels, replacing: image.version)
    }

    /// Opens a new viewer that shows `series`, and returns it. Each image
    /// takes the place, geometry, patient and study of the image of this
    /// viewer it names; the series stays in memory. Throws
    /// `dimensionMismatch` unless every image has its source's width and
    /// height, and one channel, and when a source is a colour image. With
    /// `IsiXDerivedSeries.sourceGeometry`, throws `staleImage` when a source
    /// is no longer where it was read, and opens nothing. The values have the
    /// unit `IsiXDerivedSeries.valueUnit` declares, and none without it.
    public func openDerivedSeries(_ series: IsiXDerivedSeries) throws -> IsiXViewer {
        try require(.viewerWrite)
        if series.valueUnit != nil { try require(.viewerUnit) }
        guard !series.images.isEmpty else { throw IsiXPluginError.hostFailure("A derived series needs at least one image.") }
        guard series.images.allSatisfy({ $0.pixels.channels == 1 }) else { throw IsiXPluginError.dimensionMismatch }
        try checkSource(series.sourceGeometry, at: series.images.map { ($0.sourceSlice, $0.sourcePhase) })
        return IsiXViewer(backend: try backend.openDerivedSeries(series), capabilities: capabilities, registry: registry)
    }

    /// Refuses a result computed from images that are no longer where they
    /// were read: `geometry` says where each of the images named by `places`
    /// lay then. The application turns the stack of a viewer end for end when
    /// it opens a reconstruction or a thick slab, so a slice number read
    /// before may name another image. Nil checks nothing.
    private func checkSource(_ geometry: [IsiXImageGeometry]?, at places: [(slice: Int?, phase: Int?)]) throws {
        guard let geometry else { return }
        try require(.viewerSource)
        guard geometry.count == places.count else { throw IsiXPluginError.dimensionMismatch }
        // Many ROIs may lie on one image.
        var shown: [[Int?]: IsiXImageGeometry] = [:]
        for (read, place) in zip(geometry, places) {
            let key = [place.slice, place.phase]
            let now: IsiXImageGeometry
            do {
                now = try shown[key] ?? backend.geometry(slice: place.slice, phase: place.phase)
            } catch IsiXPluginError.sliceOutOfRange, IsiXPluginError.phaseOutOfRange {
                throw IsiXPluginError.staleImage // The viewer shows fewer images than were read.
            }
            shown[key] = now
            guard read.liesWhere(now) else { throw IsiXPluginError.staleImage }
        }
    }

    // MARK: ROIs

    /// The ROIs of one image: the current slice and phase when nil.
    public func rois(slice: Int? = nil, phase: Int? = nil) throws -> [IsiXROI] {
        try require(.roi)
        return try backend.rois(slice: slice, phase: phase)
    }

    /// Creates a ROI. A colour or an opacity needs the `roi.color`
    /// capability; one out of 0...1 throws `invalidROI`. A comment, a group,
    /// a lock or a hidden state needs the `roi.attributes` capability.
    public func addROI(_ draft: IsiXROIDraft) throws -> IsiXROI {
        try require(.roi)
        try check(draft)
        return try backend.addROI(draft)
    }

    private func check(_ draft: IsiXROIDraft) throws {
        try checkStyle(color: draft.color, opacity: draft.opacity)
        if draft.comment != nil || draft.isLocked != nil || draft.isHidden != nil {
            try require(.roiAttributes)
        }
        try checkGroup(draft.group)
    }

    private func check(_ update: IsiXROIUpdate) throws {
        try checkStyle(color: update.color, opacity: update.opacity)
        if update.isLocked != nil || update.isHidden != nil { try require(.roiAttributes) }
        try checkGroup(update.group)
    }

    private func checkGroup(_ group: IsiXROIGroup?) throws {
        guard let group else { return }
        try require(.roiAttributes)
        if !group.rawValue.isFinite { throw IsiXPluginError.invalidROI("The group is not a number.") }
    }

    // MARK: ROIs many at a time

    /// Creates the ROIs, in the order given, on any images of the series
    /// (`IsiXROIDraft.slice` and `phase`), and returns them in that order.
    /// Needs the `roi.batch` capability.
    ///
    /// The application is told once that ROIs were added and redraws once,
    /// where `addROI(_:)` does both for each ROI: thousands of ROIs are made
    /// in the time of one redraw. Every draft is checked before any ROI is
    /// made: when one is refused the call throws what `addROI(_:)` would for
    /// it and no ROI is added. Observations get `roiChanged` with `.added`
    /// for each ROI, after all are there.
    @discardableResult
    public func addROIs(_ drafts: [IsiXROIDraft]) throws -> [IsiXROI] {
        try require(.roi)
        try require(.roiBatch)
        for draft in drafts { try check(draft) }
        guard !drafts.isEmpty else { return [] }
        return try backend.addROIs(drafts)
    }

    /// Creates the ROIs as `addROIs(_:)` does, unless an image they go on is
    /// no longer where it was when the plugin read it: then throws
    /// `staleImage` and adds none. `sourceGeometry` has the geometry read of
    /// the image of each draft, in the order of the drafts; another count
    /// throws `dimensionMismatch`. Needs the `roi.batch` and `viewer.source`
    /// capabilities.
    @discardableResult
    public func addROIs(_ drafts: [IsiXROIDraft], sourceGeometry: [IsiXImageGeometry]) throws -> [IsiXROI] {
        try require(.roi)
        try require(.roiBatch)
        try checkSource(sourceGeometry, at: drafts.map { ($0.slice, $0.phase) })
        return try addROIs(drafts)
    }

    /// The ROIs the query names, on every image and phase it allows, in the
    /// order of the phases, of the slices and of each image's list. Needs
    /// the `roi.batch` capability.
    public func rois(matching query: IsiXROIQuery) throws -> [IsiXROI] {
        try require(.roi)
        try require(.roiBatch)
        return try backend.rois(matching: query)
    }

    /// Changes every ROI the query names in the same way, and returns how
    /// many there were. Needs the `roi.batch` capability, and what the update
    /// itself needs (`roi.color`, `roi.attributes`).
    ///
    /// The application is told once and redraws once. Hiding the ROIs of a
    /// group is `updateROIs(matching: IsiXROIQuery(group: group),
    /// IsiXROIUpdate(isHidden: true))`. An update with points or a kind is
    /// for one ROI and throws `invalidROI` here: use `updateROI(_:_:)`.
    /// Observations get `roiChanged` with `.modified` for each ROI.
    @discardableResult
    public func updateROIs(matching query: IsiXROIQuery, _ update: IsiXROIUpdate) throws -> Int {
        try require(.roi)
        try require(.roiBatch)
        try check(update)
        guard update.points == nil, update.kind == nil else {
            throw IsiXPluginError.invalidROI("Points and a kind are given to one ROI, with updateROI.")
        }
        return try backend.updateROIs(matching: query, update)
    }

    /// Removes every ROI the query names, locked or not, and returns how
    /// many there were. Needs the `roi.batch` capability.
    ///
    /// The application redraws once. `IsiXROIQuery.all` removes every ROI of
    /// the viewer; add `isLocked: false` to leave the locked ones.
    /// Observations get `roiChanged` with `.removed` for each ROI a plugin
    /// was told of.
    @discardableResult
    public func removeROIs(matching query: IsiXROIQuery) throws -> Int {
        try require(.roi)
        try require(.roiBatch)
        return try backend.removeROIs(matching: query)
    }

    /// The ROI with this identifier, on whichever image of the series it
    /// is. Throws `roiNotFound` when the viewer has none. Needs the
    /// `roi.identity` capability: with it an identifier a plugin kept from
    /// another session finds its ROI again (see `IsiXROIID`).
    public func roi(withID id: IsiXROIID) throws -> IsiXROI {
        try require(.roi)
        try require(.roiIdentity)
        return try backend.roi(withID: id)
    }

    /// A detached copy of a brush on its own image, clipped to that image.
    /// Requires `roi` and `roi.identity`. Returns nil when the host predates
    /// brush access. A missing ROI or a non-brush throws on supported hosts.
    @_alwaysEmitIntoClient
    public func brushMask(of id: IsiXROIID) throws -> IsiXROIMask? {
        guard let access = NSClassFromString("IsiXPluginBrushMaskAccess") as? NSObject.Type else { return nil }
        let box = NSMutableDictionary()
        box["viewer"] = self
        box["id"] = id
        _ = access.perform(NSSelectorFromString("readMask:"), with: box)
        if let error = box["failure"] as? any Error { throw error }
        return box["mask"] as? IsiXROIMask
    }

    private func checkStyle(color: IsiXROIColor?, opacity: Double?) throws {
        guard color != nil || opacity != nil else { return }
        try require(.roiColor)
        if let color, !color.isValid { throw IsiXPluginError.invalidROI("A colour component is not between 0 and 1.") }
        if let opacity, !(opacity.isFinite && (0...1).contains(opacity)) {
            throw IsiXPluginError.invalidROI("The opacity is not between 0 and 1.")
        }
    }

    public func removeROI(_ id: IsiXROIID) throws {
        try require(.roi)
        try backend.removeROI(id)
    }

    /// Changes a ROI in place: its identifier stays the same. Returns the ROI
    /// as it is afterwards. Throws `roiNotFound` once the ROI is gone, and
    /// `invalidROI` for points its kind cannot take or a change of kind other
    /// than a rectangle or an oval becoming a polygon. A colour or an opacity
    /// needs the `roi.color` capability; one out of 0...1 throws `invalidROI`.
    /// A group, a lock or a hidden state needs the `roi.attributes`
    /// capability.
    @discardableResult
    public func updateROI(_ id: IsiXROIID, _ update: IsiXROIUpdate) throws -> IsiXROI {
        try require(.roi)
        try check(update)
        return try backend.updateROI(id, update)
    }

    public func statistics(of id: IsiXROIID) throws -> IsiXROIStatistics {
        try require(.roi)
        return try backend.statistics(of: id)
    }

    /// Measures the ROI on another image of this viewer: its outline, as it
    /// lies on its own image, laid on the image at `slice` and `phase`, as for
    /// a curve of the same region over the phases of a 4D series.
    public func statistics(of id: IsiXROIID, slice: Int, phase: Int) throws -> IsiXROIStatistics {
        try require(.roi)
        return try backend.statistics(of: id, slice: slice, phase: phase)
    }

    // MARK: mask layers

    /// The mask layers laid over the viewer's series, on every phase, in the
    /// order they were laid. Needs the `viewer.mask` capability.
    public func maskLayers() throws -> [IsiXMaskLayer] {
        try require(.viewerMask)
        return try backend.maskLayers()
    }

    /// Lays a label volume over the viewer's series, at the draft's phase or
    /// the one shown, and redraws: each image shows the labels of its slice,
    /// in the colours of the labels, blended over the picture. Needs the
    /// `viewer.mask` capability.
    ///
    /// The application keeps the volume's bytes as they are, without copying
    /// them. The layer stays while the viewer shows the series, and goes,
    /// unsaved, when the viewer closes or shows another series. Throws
    /// `dimensionMismatch` unless the volume has the columns and rows of the
    /// series' images and one slice for each of its images, `invalidValue`
    /// for a label out of 1...255 (1...65535 for `uint16`), a label given
    /// twice, a colour or an opacity out of 0...1, or a viewer that holds
    /// four layers already, and `phaseOutOfRange`. With
    /// `IsiXMaskLayerDraft.sourceGeometry`, throws `staleImage` when an image
    /// is no longer where it was read, and lays nothing.
    @discardableResult
    public func addMaskLayer(_ draft: IsiXMaskLayerDraft) throws -> IsiXMaskLayer {
        try require(.viewerMask)
        try Self.check(draft.labels, maximumLabel: draft.volume.storage.maximumLabel)
        try Self.checkOpacity(draft.opacity)
        if let phase = draft.phase, phase < 0 { throw IsiXPluginError.phaseOutOfRange(phase) }
        try checkSource(draft.sourceGeometry, at: (0..<draft.volume.slices).map { ($0, draft.phase) })
        return try backend.addMaskLayer(draft)
    }

    /// Changes a layer's name, opacity, visibility or labels, and redraws;
    /// returns the layer as it is afterwards. Each label of the update takes
    /// the place of the layer's label of the same value, or joins them: to
    /// hide label 7, give label 7 with `isVisible` false. A change of labels
    /// or of visibility costs no copy of the voxels. Needs the `viewer.mask`
    /// capability. Throws `maskLayerNotFound` once the layer is gone, and
    /// `invalidValue` as `addMaskLayer(_:)` does.
    @discardableResult
    public func updateMaskLayer(_ id: IsiXMaskLayerID, _ update: IsiXMaskLayerUpdate) throws -> IsiXMaskLayer {
        try require(.viewerMask)
        if let labels = update.labels { try Self.check(labels, maximumLabel: 65535) }
        if let opacity = update.opacity { try Self.checkOpacity(opacity) }
        return try backend.updateMaskLayer(id, update)
    }

    /// Replaces the labels of the slices `slices` of a layer with `storage`,
    /// which holds exactly those slices, in the layer's kind (8 or 16 bits),
    /// and redraws. The slices are numbered as in the volume the layer was
    /// given, whatever the order of the viewer's stack since. Needs the `viewer.mask` capability. Throws
    /// `dimensionMismatch` for another size or kind, and `maskLayerNotFound`.
    public func replaceMaskVoxels(_ id: IsiXMaskLayerID, slices: Range<Int>, with storage: IsiXLabelVolume.Storage) throws {
        try require(.viewerMask)
        guard !slices.isEmpty, slices.lowerBound >= 0 else { throw IsiXPluginError.dimensionMismatch }
        try backend.replaceMaskVoxels(id, slices: slices, with: storage)
    }

    /// Removes a layer and redraws. Needs the `viewer.mask` capability.
    /// Throws `maskLayerNotFound` once the layer is gone.
    public func removeMaskLayer(_ id: IsiXMaskLayerID) throws {
        try require(.viewerMask)
        try backend.removeMaskLayer(id)
    }

    /// Writes a layer as a DICOM segmentation series of the viewer's study,
    /// into the database, and returns the new series' instance UID; the
    /// layer's `savedSeriesInstanceUID` becomes it. Needs the `viewer.mask`
    /// and `dicom.seg` capabilities.
    ///
    /// Each label of the layer becomes a segment with the label's name,
    /// colour and codes; voxels whose value has no label are written as
    /// background. The frames lie where the images of the layer's phase lie
    /// and name them. A label map keeps every value; BINARY numbers the
    /// labels present from 1 (`IsiXSegmentationOptions.Encoding`). The
    /// encoding runs off the main actor: call it from an `IsiXTask` and pass
    /// its progress, which it reports to and whose cancellation stops it
    /// with `CancellationError` before anything is written. Throws
    /// `maskLayerNotFound` once the layer is gone and `invalidValue` for a
    /// layer without labels.
    public func saveMaskLayer(_ id: IsiXMaskLayerID, as options: IsiXSegmentationOptions = IsiXSegmentationOptions(),
                              progress: IsiXTaskProgress? = nil) async throws -> String {
        try require(.viewerMask)
        try require(.dicomSEG)
        return try await backend.saveMaskLayer(id, as: options, progress: progress)
    }

    private static func check(_ labels: [IsiXMaskLabel], maximumLabel: Int) throws {
        var seen = Set<Int>()
        for label in labels {
            guard (1...maximumLabel).contains(label.value) else {
                throw IsiXPluginError.invalidValue("Label \(label.value) is outside 1...\(maximumLabel); 0 is the background.")
            }
            guard seen.insert(label.value).inserted else {
                throw IsiXPluginError.invalidValue("Label \(label.value) is given more than once.")
            }
            guard label.color.isValid else {
                throw IsiXPluginError.invalidValue("A colour component of label \(label.value) is not between 0 and 1.")
            }
            if let opacity = label.opacity, !(opacity.isFinite && (0...1).contains(opacity)) {
                throw IsiXPluginError.invalidValue("The opacity of label \(label.value) is not between 0 and 1.")
            }
        }
    }

    private static func checkOpacity(_ opacity: Double) throws {
        guard opacity.isFinite, (0...1).contains(opacity) else {
            throw IsiXPluginError.invalidValue("The opacity of the layer is not between 0 and 1.")
        }
    }

    /// Redraws the viewer.
    public func setNeedsDisplay() {
        guard backend.isOpen else { return }
        backend.setNeedsDisplay()
    }
}

/// Zero-based inclusive image coordinates. Signed increments are in the
/// declared DICOM units per pixel. Different regions can overlap.
public typealias IsiXUltrasoundCalibration = (
    x0:Int, y0:Int, x1:Int, y1:Int, format:Int, dataType:Int, flags:Int,
    unitsX:Int, unitsY:Int, deltaX:Double, deltaY:Double
)

/// Collimator coordinates retain DICOM one-based indexing. Rectangles use
/// left, right, upper, lower. Circles and polygons use row, column order.
/// An empty list for a declared shape indicates unusable geometry.
public typealias IsiXPlanarCalibration = (
    regions:[IsiXUltrasoundCalibration], view:String, orientation:[String], apertures:[String:[Int]]
)

@_spi(IsiXHost)
@MainActor public protocol IsiXPlanarCalibrationBackend: AnyObject {
    func planarCalibration(slice:Int?, phase:Int?) throws -> IsiXPlanarCalibration
}

@MainActor @objc(IsiXPlanarCalibrationAccess)
private final class PlanarCalibrationAccess: NSObject {
    @objc static func read(_ box: NSMutableDictionary) {
        guard let viewer = box["viewer"] as? IsiXViewer else { return }
        do {
            try viewer.require(.viewerRead)
            guard let provider = viewer.backend as? any IsiXPlanarCalibrationBackend else { return }
            box["result"] = try provider.planarCalibration(slice:box["slice"] as? Int, phase:box["phase"] as? Int)
        } catch { box["failure"] = error }
    }
}

extension IsiXViewer {
    /// Reads calibration for precisely the requested frame. An older v1
    /// runtime returns nil. Missing regions never imply global US spacing.
    @_alwaysEmitIntoClient
    public func planarCalibration(slice:Int? = nil, phase:Int? = nil) throws -> IsiXPlanarCalibration? {
        guard let access = NSClassFromString("IsiXPlanarCalibrationAccess") as? NSObject.Type else { return nil }
        let box = NSMutableDictionary()
        box["viewer"] = self
        box["slice"] = slice
        box["phase"] = phase
        _ = access.perform(NSSelectorFromString("read:"), with:box)
        if let error = box["failure"] as? any Error { throw error }
        return box["result"] as? IsiXPlanarCalibration
    }
}
