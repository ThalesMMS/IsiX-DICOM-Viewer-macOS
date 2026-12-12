//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXDICOMFile
import IsiXImaging
@_spi(IsiXHost) import IsiXPluginKit
import IsiXSegmentation
import os
import simd

/// The mask layers of a 2D viewer: label volumes plugins laid over its
/// series, kept by the viewer, drawn over each of its images by the planar
/// renderer and in the volume of a volume rendering window opened from it,
/// and let go, unsaved and without a question, when the viewer
/// shows another series or closes. A change of plane of the series, its
/// Revert, and the same series chosen again keep them: the viewer still
/// shows the series they lie on.
///
/// A layer lies on one phase of the series, so a 4D series keeps the layers
/// of each phase while another is shown. Each layer records where every
/// slice lay when it was laid, and the pixel spacing: an image shown later at
/// another place - the series resliced in another orientation or turned end
/// for end - and the planes of the reformatting windows opened from the
/// viewer show its labels sampled on their plane, nearest voxel.
@MainActor
final class ViewerMaskLayers: NSObject {
    private static let key = IdentityToken()

    private weak var viewer: ViewerController?
    private var store = MaskLayerStore()
    /// The series the layers lie on, at phase 0; nil without a layer.
    private var series: MaskVolumeKey?
    /// The planes sampled lately for the views that draw these layers.
    private var sampled = MaskSampledPlanes()

    private init(viewer: ViewerController) {
        self.viewer = viewer
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(viewerClosed(_:)), name: .OsirixCloseViewer, object: viewer)
        center.addObserver(self, selector: #selector(viewerChanged(_:)), name: .OsirixViewerDidChange, object: viewer)
    }

    /// The viewer's layers, made on the first request.
    static func of(_ viewer: ViewerController) -> ViewerMaskLayers {
        if let kept = objc_getAssociatedObject(viewer, key.key) as? ViewerMaskLayers { return kept }
        let made = ViewerMaskLayers(viewer: viewer)
        objc_setAssociatedObject(viewer, key.key, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    /// The viewer posts this when its window closes, and also when it
    /// replaces its series and stays open - a change of plane, a series
    /// chosen in the thumbnails - before it holds the new one. Only a viewer
    /// whose window closes lets every layer go here; the one that stays
    /// announces the series it then shows (`viewerChanged`), which decides.
    @objc private func viewerClosed(_ notification: Notification) {
        if let viewer, !viewer.windowWillClose() { return }
        store.detach(keepingSeriesOf: nil)
        series = nil
        sampled.removeAll()
        changeHandler?(true)
    }

    /// The layers of a series the viewer no longer shows go; those of the
    /// series it shows, resliced or read again, stay with their phase.
    @objc private func viewerChanged(_ notification: Notification) {
        guard let viewer else { return }
        let shown = Self.seriesKey(of: viewer)
        store.detach(keepingSeriesOf: shown)
        if store.isEmpty || shown == nil {
            series = nil
            sampled.removeAll()
        }
        changeHandler?(false)
    }

    /// The series the viewer shows, at phase 0, by the identifiers the
    /// database stores; nil while it shows none.
    private static func seriesKey(of viewer: ViewerController) -> MaskVolumeKey? {
        guard let image = viewer.currentImage(), let uid = image.series?.seriesDICOMUID, !uid.isEmpty else { return nil }
        return MaskVolumeKey(studyInstanceUID: image.series?.study?.studyInstanceUID ?? "", seriesInstanceUID: uid,
                             frameOfReferenceUID: viewer.imageView()?.curDCM?.frameofReferenceUID ?? "", phase: 0)
    }

    private static func orientation(of pix: DCMPix) -> [Double] {
        var cosines = [Double](repeating: 0, count: 9)
        pix.orientationDouble(&cosines)
        return Array(cosines.prefix(6))
    }

    private static func origin(of pix: DCMPix) -> SIMD3<Double> { SIMD3(pix.originX, pix.originY, pix.originZ) }

    /// Draws the viewer's images again, and the planes and the volumes of
    /// the 3D windows opened from it: their masks changed, not they. The
    /// Masks panel hears of it.
    private func redraw() {
        guard let viewer else { return }
        for case let view as DCMView in viewer.imageViews() ?? [] { view.needsDisplay = true }
        for window in NSApp.windows {
            guard let controller = window.windowController as? Window3DController, controller.viewer() === viewer,
                  let content = window.contentView else { continue }
            Self.redrawImageViews(in: content)
            (controller as? VRController)?.volumeView?.needsDisplay = true
        }
        changeHandler?(false)
    }

    private static func redrawImageViews(in view: NSView) {
        if let image = view as? DCMView { image.needsDisplay = true }
        for subview in view.subviews { redrawImageViews(in: subview) }
    }

    // MARK: the plugin calls

    func layers() -> [IsiXMaskLayer] { store.layers.map(Self.pluginLayer) }

    func add(_ draft: IsiXMaskLayerDraft) throws -> IsiXMaskLayer {
        guard let viewer else { throw IsiXPluginError.viewerClosed }
        let phase = draft.phase ?? Int(viewer.curMovieIndex())
        guard (0..<max(Int(viewer.maxMovieIndex()), 1)).contains(phase) else { throw IsiXPluginError.phaseOutOfRange(phase) }
        guard let shown = Self.seriesKey(of: viewer) else { throw IsiXPluginError.hostFailure("The viewer shows no series.") }
        let images = (viewer.pixList(phase) ?? []).compactMap { $0 as? DCMPix }
        let volume = draft.volume
        guard !images.isEmpty, volume.slices == images.count,
              images.allSatisfy({ $0.pwidth == volume.columns && $0.pheight == volume.rows }) else {
            throw IsiXPluginError.dimensionMismatch
        }
        // A volume larger than a texture cannot be drawn by the 2D pass.
        guard volume.columns <= PlanarMetalRenderer.maximumTextureSide, volume.rows <= PlanarMetalRenderer.maximumTextureSide else {
            throw IsiXPluginError.invalidValue("A mask wider or taller than 16384 pixels cannot be shown.")
        }
        // With the pixel spacing, the labels can be sampled on any plane.
        let placement = MaskPlacement(orientation: Self.orientation(of: images[0]), origins: images.map(Self.origin),
                                      columnSpacing: images[0].pixelSpacingX, rowSpacing: images[0].pixelSpacingY,
                                      sliceThickness: images[0].sliceThickness)
        do {
            let storage = try Self.hostStorage(volume.storage)
            let layer = try MaskLayer(name: draft.name, key: shown.at(phase: phase),
                                      volume: try MaskLabelVolume(columns: volume.columns, rows: volume.rows, slices: volume.slices,
                                                                  storage: storage),
                                      labels: draft.labels.map(Self.hostLabel), opacity: draft.opacity, isVisible: draft.isVisible,
                                      placement: placement)
            // Layers of a series the viewer no longer shows go first.
            store.detach(keepingSeriesOf: shown)
            try store.add(layer)
            series = shown
            redraw()
            return Self.pluginLayer(layer)
        } catch {
            throw Self.pluginError(error)
        }
    }

    func update(_ id: IsiXMaskLayerID, _ update: IsiXMaskLayerUpdate) throws -> IsiXMaskLayer {
        Self.pluginLayer(try self.update(id.rawValue, name: update.name, opacity: update.opacity, isVisible: update.isVisible,
                                         labels: update.labels.map { $0.map(Self.hostLabel) }))
    }

    /// What a plugin's update changes, as the Masks panel changes it too:
    /// all or nothing, and the pictures drawn again.
    @discardableResult
    func update(_ id: UUID, name: String? = nil, opacity: Double? = nil, isVisible: Bool? = nil,
                labels: [MaskLabel]? = nil) throws -> MaskLayer {
        do {
            let layer = try store.modify(id) {
                try $0.update(name: name, opacity: opacity, isVisible: isVisible, labels: labels)
            }
            redraw()
            return layer
        } catch {
            throw Self.pluginError(error)
        }
    }

    func replace(_ id: IsiXMaskLayerID, slices: Range<Int>, with storage: IsiXLabelVolume.Storage) throws {
        do {
            let replacement = try Self.hostStorage(storage)
            try store.modify(id.rawValue) { try $0.replace(slices: slices, with: replacement) }
            redraw()
        } catch {
            throw Self.pluginError(error)
        }
    }

    func remove(_ id: IsiXMaskLayerID) throws {
        do {
            try store.remove(id.rawValue)
            if store.isEmpty {
                series = nil
                sampled.removeAll()
            }
            redraw()
        } catch {
            throw Self.pluginError(error)
        }
    }

    // MARK: the Masks panel

    /// Told when the layers change, by a plugin or by the panel, and when
    /// the viewer shows another series; `closing` when its window closes.
    var changeHandler: ((_ closing: Bool) -> Void)?

    /// The viewer's layers, kept if any: nil makes none.
    static func existing(for viewer: ViewerController) -> ViewerMaskLayers? {
        objc_getAssociatedObject(viewer, key.key) as? ViewerMaskLayers
    }

    /// Every layer, in the order they were laid.
    var hostLayers: [MaskLayer] { store.layers }

    func hostLayer(_ id: UUID) -> MaskLayer? { store.layer(id) }

    /// The series the viewer shows, nil while it shows none.
    var shownSeriesInstanceUID: String? { viewer.flatMap { Self.seriesKey(of: $0)?.seriesInstanceUID } }

    /// Whether every layer is hidden at once (Show/Hide Masks).
    var masksHidden: Bool { store.isHidden }

    /// Hides or shows every layer at once, each keeping its own visibility
    /// and its labels'. False when the viewer has no layer to hide.
    @discardableResult
    func setMasksHidden(_ hidden: Bool) -> Bool {
        guard !store.isEmpty else { return false }
        store.setHidden(hidden)
        redraw()
        return true
    }

    /// The opacity the viewer gives every layer, times each one's own.
    var globalOpacity: Double { store.globalOpacity }

    func setGlobalOpacity(_ value: Double) throws {
        do {
            try store.setGlobalOpacity(value)
            redraw()
        } catch {
            throw Self.pluginError(error)
        }
    }

    /// The layer `id` was read from the segmentation series `uid`: its
    /// label values are that series' segment numbers.
    func markRead(_ id: UUID, from uid: String) {
        _ = try? store.modify(id) { $0.segmentationSeriesInstanceUID = uid }
        changeHandler?(false)
    }

    // MARK: the 2D picture

    /// The planar snapshot of `view`'s own image, `pix`, with the masks laid
    /// over it under `masks`; without one, the snapshot as it was, so the
    /// picture is drawn as before, with no further pass. A series fused over
    /// the image gets none: the snapshot builder asks for the image's only.
    static func laid(over snapshot: NSMutableDictionary, of view: DCMView, image pix: DCMPix) -> NSMutableDictionary {
        if let masks = planes(for: view, image: pix) { snapshot["masks"] = masks }
        return snapshot
    }

    /// Whether the picture of `view` shows mask labels now. They are part of
    /// the picture, as a fusion is: a capture that keeps the modality's grey
    /// values would drop them, so a capture takes the screen's colours.
    static func showsMasks(in view: DCMView) -> Bool {
        guard let pix = view.curDCM else { return false }
        return planes(for: view, image: pix) != nil
    }

    /// The masks the planar picture of `view`, showing `pix`, lays over it:
    /// of each visible layer on the phase shown, the labels of the plane the
    /// picture shows, or nil when there is none.
    ///
    /// A view of the 2D viewer draws the viewer's layers: over an image a
    /// layer was laid on, the layer's own slice; over another - the series
    /// resliced in another orientation, or turned end for end - its labels
    /// sampled on the image's plane. The planes of the 3D MPR, of the
    /// orthogonal MPR and the three of the curved MPR window draw the layers
    /// of the 2D viewer they were opened from, sampled on their plane, and
    /// only over an image of the layers' frame of reference. Under a thick
    /// slab the slab's middle plane stands for it. The labels stop where
    /// the picture shows the volume (`MaskVolumeExtent`).
    static func planes(for view: DCMView, image pix: DCMPix) -> PlanarMaskPlanes? {
        guard let source = source(of: view),
              let layers = objc_getAssociatedObject(source.viewer, key.key) as? ViewerMaskLayers, !layers.store.isEmpty,
              let series = layers.series, let shown = middleImage(of: view, showing: pix) else { return nil }
        if !source.ownImages, let frame = pix.frameofReferenceUID, !frame.isEmpty, !series.frameOfReferenceUID.isEmpty,
           frame != series.frameOfReferenceUID {
            return nil
        }
        let image = shown.pix
        let place = source.ownImages
            ? MaskImagePlace(slice: shown.index, sliceCount: shown.count, columns: image.pwidth, rows: image.pheight,
                             origin: origin(of: image), orientation: orientation(of: image))
            : nil
        let plane = samplingPlane(image, cornerPlaced: source.cornerPlaced, extent: source.extent)
        let planes = layers.store.planes(on: series.at(phase: source.phase), at: place, sampling: plane, sampled: &layers.sampled)
        guard !planes.isEmpty else { return nil }
        return PlanarMaskPlanes(planes.map {
            PlanarMaskPlane(labels: $0.labels, bytesPerLabel: $0.bytesPerLabel, width: $0.columns, height: $0.rows,
                            palette: $0.palette.bytes, paletteRows: $0.palette.rows, planeKey: $0.planeKey, paletteKey: $0.paletteKey)
        })
    }

    /// The plugin and the labels use the same pixel centres, including the
    /// middle image of an orthogonal slab, even if no mask is loaded.
    static func reconstructionPlane(for view: DCMView) -> (image: DCMPix, plane: MaskSamplingPlane)? {
        guard let source = source(of: view), !source.ownImages, let pix = view.curDCM,
              let image = middleImage(of: view, showing: pix)?.pix,
              let plane = samplingPlane(image, cornerPlaced: source.cornerPlaced, extent: source.extent) else { return nil }
        return (image, plane)
    }

    private static func samplingPlane(_ image: DCMPix, cornerPlaced: Bool, extent: MaskVolumeExtent) -> MaskSamplingPlane? {
        cornerPlaced
            ? MaskSamplingPlane(corner: origin(of: image), orientation: orientation(of: image), columnSpacing: image.pixelSpacingX,
                                rowSpacing: image.pixelSpacingY, width: image.pwidth, height: image.pheight, extent: extent)
            : MaskSamplingPlane(origin: origin(of: image), orientation: orientation(of: image), columnSpacing: image.pixelSpacingX,
                                rowSpacing: image.pixelSpacingY, width: image.pwidth, height: image.pheight, extent: extent)
    }

    /// Where the layers `view` draws are kept: the 2D viewer, the phase they
    /// are drawn on, whether the view shows that viewer's own images,
    /// whether its image is placed by the corner of its first pixel rather
    /// than by its centre - the 3D MPR's and the curved MPR window's planes
    /// are, as the camera gives them - and how far its picture shows the
    /// volume. Nil for a view that draws none: another kind of window, and
    /// the straightened and stretched views of the curved MPR window, whose
    /// images are not planes.
    ///
    /// The images of the series, its reslices and the 3D MPR's Metal reslice
    /// show whole voxels, up to half a voxel past the outer centres. The
    /// curved MPR window's planes are the volume renderer's ray cast, whose
    /// rays stop at the centres of the outer voxels, so its picture is a
    /// voxel shorter along each axis; so is a 3D MPR plane left to that ray
    /// caster, which the plane's notice of the original renderer tells.
    private static func source(of view: DCMView)
        -> (viewer: ViewerController, phase: Int, ownImages: Bool, cornerPlaced: Bool, extent: MaskVolumeExtent)? {
        let controller = view.windowController()
        if let viewer = controller as? ViewerController {
            return (viewer: viewer, phase: Int(viewer.curMovieIndex()), ownImages: true, cornerPlaced: false, extent: .wholeVoxels)
        }
        if let mpr = controller as? MPRController, view is MPRDCMView, let viewer = mpr.viewer() as ViewerController? {
            let extent: MaskVolumeExtent = view.horosEngineNotice() == nil ? .wholeVoxels : .voxelCentres
            return (viewer: viewer, phase: Int(mpr.curMovieIndex), ownImages: false, cornerPlaced: true, extent: extent)
        }
        if let cpr = controller as? CPRController, view is CPRMPRDCMView, let viewer = cpr.viewer() as ViewerController? {
            return (viewer: viewer, phase: Int(cpr.curMovieIndex), ownImages: false, cornerPlaced: true, extent: .voxelCentres)
        }
        if let orthogonal = controller as? OrthogonalMPRViewer, view is OrthogonalMPRView,
           let viewer = orthogonal.viewer() as ViewerController? {
            return (viewer: viewer, phase: Int(orthogonal.curMovieIndex()), ownImages: false, cornerPlaced: false,
                    extent: .wholeVoxels)
        }
        return nil
    }

    /// The image whose plane the masks of `view` are drawn on, its index in
    /// its series and the series' size: under a thick slab the slab's middle
    /// image, which stands for the slab (`ThickSlabSpan.middle`); otherwise
    /// the image shown. Nil without a series.
    private static func middleImage(of view: DCMView, showing pix: DCMPix) -> (pix: DCMPix, index: Int, count: Int)? {
        let series = pix.seriesList ?? []
        if pix.stack > 1, series.count > 1, (0..<series.count).contains(pix.pixPos) {
            let middle = ThickSlabSpan(images: Int(pix.stack), at: pix.pixPos, of: series.count,
                                       towardsStart: pix.stackDirection != 0).middle
            if let image = series[middle] as? DCMPix, image.pwidth == pix.pwidth, image.pheight == pix.pheight {
                return (image, middle, series.count)
            }
        }
        guard let list = view.dcmPixList else { return nil }
        return (pix, view.curImage, list.count)
    }

    // MARK: the 3D picture

    /// What a volume rendering of the viewer's series draws at `phase`: each
    /// visible layer of that phase, its labels as they are, placed in the
    /// patient's millimetres, with its palette. None while every layer is
    /// hidden, none over a volume of another frame of reference, and not a
    /// layer whose slices are not evenly stacked, which one affine cannot place.
    func volumeLayers(phase: Int, frameOfReferenceUID: String?) -> [VolumeMaskLayer] {
        guard let series else { return [] }
        if let frame = frameOfReferenceUID, !frame.isEmpty, !series.frameOfReferenceUID.isEmpty, frame != series.frameOfReferenceUID {
            return []
        }
        func column(_ vector: SIMD3<Double>, _ last: Float) -> SIMD4<Float> {
            SIMD4(Float(vector.x), Float(vector.y), Float(vector.z), last)
        }
        return store.visibleLayers(on: series.at(phase: phase)).compactMap { layer in
            guard let affine = layer.grid?.affine else { return nil }
            let placed = simd_float4x4(columns: (column(affine.columnStep, 0), column(affine.rowStep, 0), column(affine.sliceStep, 0),
                                                 column(affine.origin, 1)))
            return try? VolumeMaskLayer(labels: layer.volume.storage.data, bytesPerLabel: layer.volume.bytesPerLabel,
                                        width: layer.volume.columns, height: layer.volume.rows, depth: layer.volume.slices,
                                        voxelToWorld: placed, palette: layer.palette.bytes, voxelKey: layer.voxelKey,
                                        paletteKey: layer.paletteKey)
        }
    }

    // MARK: conversions

    private static func pluginError(_ error: any Error) -> any Error {
        switch error as? MaskLayerError {
        case .layerNotFound: return IsiXPluginError.maskLayerNotFound
        case .dimensionMismatch: return IsiXPluginError.dimensionMismatch
        case .invalidValue(let reason): return IsiXPluginError.invalidValue(reason)
        case .tooManyLayers(let maximum):
            return IsiXPluginError.invalidValue("A viewer holds at most \(maximum) mask layers; remove one first.")
        case nil: return error
        }
    }

    /// The plugin's bytes, adopted as they are.
    private static func hostStorage(_ storage: IsiXLabelVolume.Storage) throws -> MaskLabelVolume.Storage {
        switch storage.bytesPerLabel {
        case 1: return .uint8(storage.data)
        case 2: return .uint16(storage.data)
        default: throw IsiXPluginError.dimensionMismatch
        }
    }

    private static func hostConcept(_ concept: IsiXCodedConcept) -> MaskCodedConcept {
        MaskCodedConcept(value: concept.value, scheme: concept.scheme, meaning: concept.meaning)
    }

    private static func pluginConcept(_ concept: MaskCodedConcept) -> IsiXCodedConcept {
        IsiXCodedConcept(value: concept.value, scheme: concept.scheme, meaning: concept.meaning)
    }

    private static func hostLabel(_ label: IsiXMaskLabel) -> MaskLabel {
        MaskLabel(value: label.value, name: label.name, red: label.color.red, green: label.color.green, blue: label.color.blue,
                  group: label.group, category: label.category.map(hostConcept), type: label.type.map(hostConcept),
                  isVisible: label.isVisible, opacity: label.opacity)
    }

    static func pluginLabel(_ label: MaskLabel) -> IsiXMaskLabel {
        IsiXMaskLabel(value: label.value, name: label.name, color: IsiXROIColor(red: label.red, green: label.green, blue: label.blue),
                      group: label.group, category: label.category.map(pluginConcept), type: label.type.map(pluginConcept),
                      isVisible: label.isVisible, opacity: label.opacity)
    }

    private static func pluginLayer(_ layer: MaskLayer) -> IsiXMaskLayer {
        IsiXMaskLayer(id: IsiXMaskLayerID(rawValue: layer.id), name: layer.name, labels: layer.labels.map(pluginLabel),
                      phase: layer.key.phase, columns: layer.volume.columns, rows: layer.volume.rows, slices: layer.volume.slices,
                      bytesPerLabel: layer.volume.bytesPerLabel, opacity: layer.opacity, isVisible: layer.isVisible,
                      savedSeriesInstanceUID: layer.savedSeriesInstanceUID)
    }
}

// MARK: - segmentation objects

/// A layer written as a DICOM segmentation series of its study, and a
/// segmentation series read back as layer drafts for a viewer's series
/// (MaskSegmentationStorage does the DICOM part, off the main actor).
extension ViewerMaskLayers {
    private static let log = OSLog(subsystem: Bundle.main.bundleIdentifier ?? "thalesmms.isis.workstation",
                                   category: "MaskSegmentation")

    /// Writes the layer as a segmentation series of its study, indexes it in
    /// the study's database as a generated object, and returns its series UID.
    func save(_ id: IsiXMaskLayerID, as options: IsiXSegmentationOptions, progress: IsiXTaskProgress?) async throws -> String {
        try await save(id, as: options, job: MaskJobProgress(progress))
    }

    /// `save` with the progress and the Cancel of a plugin's task or of a
    /// job of the Masks panel. A layer saved as a label map keeps its label
    /// values as segment numbers; saved as BINARY, its segments are numbered
    /// anew.
    func save(_ id: IsiXMaskLayerID, as options: IsiXSegmentationOptions, job: MaskJobProgress) async throws -> String {
        guard let viewer else { throw IsiXPluginError.viewerClosed }
        guard let layer = store.layer(id.rawValue) else { throw IsiXPluginError.maskLayerNotFound }
        guard let placement = layer.placement else {
            throw IsiXPluginError.invalidValue("The layer has no image positions to write.")
        }
        let images = (viewer.pixList(layer.key.phase) ?? []).compactMap { $0 as? DCMPix }
        let records = images.map { $0.imageObj() }
        guard let study = records.lazy.compactMap({ $0?.series?.study }).first, let context = study.managedObjectContext,
              let database = DicomDatabase(for: context) else {
            throw IsiXPluginError.hostFailure("The images of the layer are not in a database.")
        }
        // The images name the slices while they lie where the layer was laid.
        let named = images.count == layer.volume.slices && images.enumerated().allSatisfy { index, pix in
            layer.lies(on: MaskImagePlace(slice: index, sliceCount: images.count, columns: Int(pix.pwidth),
                                          rows: Int(pix.pheight), origin: Self.origin(of: pix),
                                          orientation: Self.orientation(of: pix)))
        }
        let slices = placement.origins.enumerated().map { index, origin in
            let record = named ? records[index] : nil
            let frames = record?.numberOfFrames?.intValue ?? 1
            return MaskSourceSlice(sopInstanceUID: record?.sopInstanceUID(),
                                   frameNumber: frames > 1 ? (record?.frameID?.intValue ?? 0) + 1 : nil,
                                   origin: origin, orientation: placement.orientation)
        }
        let first = records.lazy.compactMap { $0 }.first
        let source = MaskSegmentationSource(
            studyInstanceUID: layer.key.studyInstanceUID, seriesInstanceUID: layer.key.seriesInstanceUID,
            frameOfReferenceUID: layer.key.frameOfReferenceUID.isEmpty ? nil : layer.key.frameOfReferenceUID,
            slices: slices, sopClassUID: first?.series?.seriesSOPClassUID, columnSpacing: placement.columnSpacing,
            rowSpacing: placement.rowSpacing, sliceThickness: placement.sliceThickness,
            headerFile: first?.completePath().map { URL(fileURLWithPath: $0) })
        var write = MaskSegmentationWriteOptions()
        write.binary = options.encoding == .binary
        write.seriesDescription = options.seriesDescription ?? layer.name
        write.algorithmName = options.algorithmName
        write.algorithmVersion = options.algorithmVersion
        write.seriesNumber = KeyObjectDocumentContent.seriesNumber(
            after: (study.series ?? []).compactMap { ($0 as? DicomSeries)?.id?.intValue })
        write.manufacturer = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""
        write.softwareVersions = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

        let volume = layer.volume, labels = layer.labels, name = layer.name, settings = write
        let file = try await Self.offMain(job: job) { isCancelled, report in
            try MaskSegmentationStorage.encode(volume: volume, labels: labels, name: name, source: source,
                                               options: settings, isCancelled: isCancelled, report: report)
        }
        try Self.checkCancellation(job: job)
        var written: String?
        let indexed = GeneratedSeriesImport.process.add(into: database) { destination in
            guard (try? file.data.write(to: URL(fileURLWithPath: destination))) != nil else { return nil }
            written = destination
            return destination
        } ?? []
        guard written != nil, !indexed.isEmpty else {
            throw IsiXPluginError.hostFailure("The segmentation could not be added to the database.")
        }
        let labelMap = options.encoding == .labelMap
        _ = try? store.modify(id.rawValue) {
            $0.savedSeriesInstanceUID = file.seriesInstanceUID
            if labelMap { $0.segmentationSeriesInstanceUID = file.seriesInstanceUID }
        }
        changeHandler?(false)
        job.report(1)
        return file.seriesInstanceUID
    }

    /// The images a displayed 2D viewer shows of `seriesInstanceUID` at
    /// `phase`, as segmentation frames are matched against them.
    static func segmentationTarget(series seriesInstanceUID: String,
                                   phase: Int) throws -> (columns: Int, rows: Int, slices: [MaskSourceSlice]) {
        let viewers = ViewerController.getDisplayed2DViewers()?.compactMap { $0 as? ViewerController } ?? []
        guard let viewer = viewers.first(where: { seriesKey(of: $0)?.seriesInstanceUID == seriesInstanceUID }) else {
            throw IsiXPluginError.notFound("a viewer showing series \(seriesInstanceUID)")
        }
        guard (0..<max(Int(viewer.maxMovieIndex()), 1)).contains(phase) else { throw IsiXPluginError.phaseOutOfRange(phase) }
        let images = (viewer.pixList(phase) ?? []).compactMap { $0 as? DCMPix }
        guard let first = images.first else { throw IsiXPluginError.hostFailure("The viewer shows no image.") }
        let slices = images.map { pix in
            let record = pix.imageObj()
            let frames = record?.numberOfFrames?.intValue ?? 1
            return MaskSourceSlice(sopInstanceUID: record?.sopInstanceUID(),
                                   frameNumber: frames > 1 ? (record?.frameID?.intValue ?? 0) + 1 : nil,
                                   origin: origin(of: pix), orientation: orientation(of: pix))
        }
        return (Int(first.pwidth), Int(first.pheight), slices)
    }

    /// Layers read back, as drafts for `phase`.
    static func drafts(_ layers: [MaskSegmentationLayer], phase: Int) throws -> [IsiXMaskLayerDraft] {
        try layers.map { layer in
            let storage: IsiXLabelVolume.Storage
            switch layer.volume.storage {
            case .uint8(let data): storage = .uint8(data)
            case .uint16(let data): storage = .uint16(data)
            }
            let volume = try IsiXLabelVolume(columns: layer.volume.columns, rows: layer.volume.rows,
                                             slices: layer.volume.slices, storage: storage)
            return IsiXMaskLayerDraft(name: layer.name, labels: layer.labels.map(pluginLabel), volume: volume, phase: phase)
        }
    }

    /// Runs `work` on another thread, with the cancellation of `progress` and
    /// of the calling task, and its fractions reported to `progress`.
    static func offMain<Result: Sendable>(
        _ progress: IsiXTaskProgress?,
        _ work: @escaping @Sendable (_ isCancelled: () -> Bool, _ report: (Double) -> Void) throws -> Result
    ) async throws -> Result {
        try await offMain(job: MaskJobProgress(progress), work)
    }

    /// `offMain` with the progress and the Cancel of `job`.
    static func offMain<Result: Sendable>(
        job: MaskJobProgress,
        _ work: @escaping @Sendable (_ isCancelled: () -> Bool, _ report: (Double) -> Void) throws -> Result
    ) async throws -> Result {
        let running = Task.detached(priority: .userInitiated) {
            try work({ Task.isCancelled || job.isCancelled() }, { job.report($0 * 0.95) })
        }
        do {
            return try await withTaskCancellationHandler { try await running.value } onCancel: { running.cancel() }
        } catch let error as MaskSegmentationStorageError {
            throw segmentationError(error)
        }
    }

    static func checkCancellation(_ progress: IsiXTaskProgress?) throws {
        try checkCancellation(job: MaskJobProgress(progress))
    }

    static func checkCancellation(job: MaskJobProgress) throws {
        if Task.isCancelled || job.isCancelled() { throw CancellationError() }
    }

    /// The plugin API's error for a refusal of the DICOM part; the reason of
    /// a mismatch, which the error cannot carry, goes to the log.
    static func segmentationError(_ error: MaskSegmentationStorageError) -> any Error {
        switch error {
        case .cancelled: return CancellationError()
        case .dimensionMismatch(let reason):
            os_log("%{public}@", log: log, type: .error, reason)
            return IsiXPluginError.dimensionMismatch
        case .nothingToWrite(let reason), .notSegmentation(let reason), .unsupported(let reason):
            return IsiXPluginError.invalidValue(reason)
        }
    }
}

/// How far a mask job has come, and whether it is to stop: a plugin's task,
/// or a job of the Masks panel that Activity lists.
struct MaskJobProgress: Sendable {
    let isCancelled: @Sendable () -> Bool
    let report: @Sendable (Double) -> Void

    init(isCancelled: @escaping @Sendable () -> Bool, report: @escaping @Sendable (Double) -> Void) {
        self.isCancelled = isCancelled
        self.report = report
    }

    /// A plugin's task progress; without one, nothing is reported and only
    /// the calling task cancels.
    init(_ progress: IsiXTaskProgress?) {
        self.init(isCancelled: { progress?.isCancelled == true }, report: { progress?.report($0) })
    }
}
