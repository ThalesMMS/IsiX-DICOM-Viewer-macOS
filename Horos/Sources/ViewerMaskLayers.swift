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
/// A layer lies on one phase, so a 4D viewer keeps the layers of each phase
/// while another is shown, whether the phases are one series or a series
/// each. Each layer records where every
/// slice lay when it was laid, and the pixel spacing: an image shown later at
/// another place - the series resliced in another orientation or turned end
/// for end - and the planes of the reformatting windows opened from the
/// viewer show its labels sampled on their plane, nearest voxel.
@MainActor
final class ViewerMaskLayers: NSObject {
    private static let key = IdentityToken()

    private weak var viewer: ViewerController?
    private var store = MaskLayerStore()
    /// The volume of each phase the viewer shows, as they are asked for,
    /// until it shows another series.
    private var volumes: [Int: MaskVolumeKey] = [:]
    /// The saves going on, and the layers that left the viewer meanwhile, as
    /// they were then: what is known of a layer goes to the segmentation it is
    /// saved as, the viewer closed or not.
    private var saves = 0 { didSet { if saves == 0 { leaving.removeAll() } } }
    private var leaving: [UUID: MaskLayer] = [:]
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
        detach(keepingSeriesOf: [])
        volumes.removeAll()
        sampled.removeAll()
        SpineLevelsWindow.invalidateIfNeeded()
        RegionReviewWindow.sourceChanged()
        AortaProfileWindow.invalidateIfNeeded()
        closeHandler?()
        changeHandler?(true)
    }

    /// The layers of a series the viewer no longer shows go; those of the
    /// series it shows, resliced or read again, stay with their phase.
    ///
    /// A viewer whose series is replaced has its first phase only when it
    /// says so, and is given the others before the event ends. Which series
    /// the later phases are is then known in the next turn of the run loop,
    /// in its default mode: an alert about a phase does not count as one.
    @objc private func viewerChanged(_ notification: Notification) {
        volumes.removeAll()
        guard store.layers.contains(where: { $0.key.phase > 0 }) else { return keepLayersShown() }
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.keepLayersShown() }
        }
    }

    private func keepLayersShown() {
        guard let viewer, !viewer.windowWillClose() else { return }
        volumes.removeAll()
        detachOthers()
        if store.isEmpty { sampled.removeAll() }
        SpineLevelsWindow.invalidateIfNeeded()
        RegionReviewWindow.sourceChanged()
        AortaProfileWindow.invalidateIfNeeded()
        changeHandler?(false)
        ViewerLesionFollowUp.masksChanged()
    }

    /// The layers of the series the viewer no longer shows on any phase go.
    private func detachOthers() {
        guard let viewer, !store.isEmpty else { return }
        detach(keepingSeriesOf: (0..<max(Int(viewer.maxMovieIndex()), 1)).compactMap(shownVolume(at:)))
    }

    private func detach(keepingSeriesOf shown: [MaskVolumeKey]) {
        let gone = store.detach(keepingSeriesOf: shown)
        if saves > 0 { for layer in gone { leaving[layer.id] = layer } }
    }

    /// The volume the viewer shows at `phase`; nil while it shows none there.
    private func shownVolume(at phase: Int) -> MaskVolumeKey? {
        if let known = volumes[phase] { return known }
        volumes[phase] = viewer.flatMap { Self.seriesKey(of: $0, phase: phase) }
        return volumes[phase]
    }

    /// The index in `images`, those the viewer shows at the layer's phase, of
    /// the image that lies where each slice was laid; nil when a slice has
    /// none of its own. A layer without positions keeps the order.
    static func images(of layer: MaskLayer, among images: [DCMPix]) -> [Int]? {
        guard let placement = layer.placement else { return Array(0..<layer.volume.slices) }
        return placement.images(among: images.map { (origin: origin(of: $0), orientation: orientation(of: $0)) })
    }

    /// The images the slices of a layer were laid on, in the order of the
    /// slices, and the index of each in the viewer's stack.
    struct LaidImages {
        let images: [DCMPix]
        let indices: [Int]

        /// The slice that lies on the image at `index` of the stack.
        func slice(at index: Int) -> Int? { indices.firstIndex(of: index) }
    }

    /// The images of the viewer's stack that lie where the slices of `layer`
    /// were laid; nil unless each slice has its own. The stack may have been
    /// turned end for end since, as a 3D window opened from it does.
    private func laidImages(of layer: MaskLayer) -> LaidImages? {
        guard let viewer, shownVolume(at: layer.key.phase) == layer.key,
              let images = viewer.pixList(layer.key.phase) as? [DCMPix], images.count == layer.volume.slices,
              let places = Self.images(of: layer, among: images) else { return nil }
        return LaidImages(images: places.map { images[$0] }, indices: places)
    }

    /// The image of the viewer's stack that lies where a slice of `layer` was
    /// laid, with its index; nil while the viewer shows none there.
    private func image(ofSlice slice: Int, of layer: MaskLayer) -> (pix: DCMPix, index: Int, count: Int)? {
        guard let laid = laidImages(of: layer), laid.images.indices.contains(slice) else { return nil }
        return (laid.images[slice], laid.indices[slice], laid.images.count)
    }

    /// The number the viewer writes on the image a slice of `layer` lies on.
    func shownNumber(ofSlice slice: Int, of layer: MaskLayer) -> Int? {
        image(ofSlice: slice, of: layer).map { ShownSliceNumber.of($0.index, among: $0.count, in: viewer) }
    }

    /// The Instance Number of the image a slice of `layer` was laid on. After
    /// a change of plane every image shown has the record of the first of the
    /// series, whose number is no other's.
    func instanceNumber(ofSlice slice: Int, of layer: MaskLayer) -> Int? {
        guard let pix = image(ofSlice: slice, of: layer)?.pix else { return nil }
        if let sources = layer.sliceImages {
            guard sources.indices.contains(slice), sources[slice].sopInstanceUID == pix.imageObj()?.sopInstanceUID() else { return nil }
        }
        return ShownSliceNumber.instance(of: pix)
    }

    /// The volume the viewer shows at the phase on screen.
    private static func seriesKey(of viewer: ViewerController) -> MaskVolumeKey? {
        seriesKey(of: viewer, phase: Int(viewer.curMovieIndex()))
    }

    /// The volume of `phase`, by the identifiers the database stores, from its
    /// first image: a 4D viewer may show a series for each phase. Nil without
    /// that phase, whose list the viewer would answer with another's.
    private static func seriesKey(of viewer: ViewerController, phase: Int) -> MaskVolumeKey? {
        guard (0..<max(Int(viewer.maxMovieIndex()), 1)).contains(phase), let pix = viewer.pixList(phase)?.firstObject as? DCMPix,
              let series = pix.imageObj()?.series, let uid = series.seriesDICOMUID, !uid.isEmpty else { return nil }
        pix.checkLoad() // The frame of reference is known once the file is read.
        return MaskVolumeKey(studyInstanceUID: series.study?.studyInstanceUID ?? "", seriesInstanceUID: uid,
                             frameOfReferenceUID: pix.frameofReferenceUID ?? "", phase: phase)
    }

    private static func orientation(of pix: DCMPix) -> [Double] {
        var cosines = [Double](repeating: 0, count: 9)
        pix.orientationDouble(&cosines)
        return Array(cosines.prefix(6))
    }

    private static func origin(of pix: DCMPix) -> SIMD3<Double> { SIMD3(pix.originX, pix.originY, pix.originZ) }

    /// The image of a file `pix` shows; nil for a generated image, and for a
    /// multi-frame one whose record does not say the frame.
    private static func sliceImage(of pix: DCMPix) -> MaskSliceImage? {
        guard !pix.generated, let record = pix.imageObj() else { return nil }
        let frames = record.numberOfFrames?.intValue ?? 1
        guard frames > 1 else { return MaskSliceImage(sopInstanceUID: record.sopInstanceUID(), frameNumber: nil) }
        guard let index = record.frameID?.intValue, (0..<frames).contains(index) else { return nil }
        return MaskSliceImage(sopInstanceUID: record.sopInstanceUID(), frameNumber: index + 1)
    }

    /// Draws the viewer's images again, and the planes and the volumes of
    /// the 3D windows opened from it: their masks changed, not they. The
    /// Masks panel hears of it.
    private func redraw() {
        guard let viewer else { return }
        SpineLevelsWindow.invalidateIfNeeded()
        RegionReviewWindow.sourceChanged()
        AortaProfileWindow.invalidateIfNeeded()
        for case let view as DCMView in viewer.imageViews() ?? [] { view.needsDisplay = true }
        for window in NSApp.windows {
            guard let controller = window.windowController as? Window3DController, controller.viewer() === viewer,
                  let content = window.contentView else { continue }
            Self.redrawImageViews(in: content)
            (controller as? VRController)?.volumeView?.needsDisplay = true
        }
        changeHandler?(false)
        ViewerLesionFollowUp.masksChanged()
    }

    private static func redrawImageViews(in view: NSView) {
        if let image = view as? DCMView { image.needsDisplay = true }
        for subview in view.subviews { redrawImageViews(in: subview) }
    }

    // MARK: the plugin calls

    func layers() -> [IsiXMaskLayer] { store.layers.map(Self.pluginLayer) }

    /// Adds a layer over the images shown at its phase. A `review` is of the
    /// layer `source`, which lies on those images: the new one keeps the
    /// images and the positions `source` was laid with, which the stack no
    /// longer has after a change of plane and back.
    func add(_ draft: IsiXMaskLayerDraft, review: AnatomyReviewRecord? = nil, of source: MaskLayer? = nil) throws -> IsiXMaskLayer {
        guard let viewer else { throw IsiXPluginError.viewerClosed }
        let phase = draft.phase ?? Int(viewer.curMovieIndex())
        guard (0..<max(Int(viewer.maxMovieIndex()), 1)).contains(phase) else { throw IsiXPluginError.phaseOutOfRange(phase) }
        guard let key = shownVolume(at: phase) else { throw IsiXPluginError.hostFailure("The viewer shows no series.") }
        var images = (viewer.pixList(phase) ?? []).compactMap { $0 as? DCMPix }
        let volume = draft.volume
        guard !images.isEmpty, volume.slices == images.count,
              images.allSatisfy({ $0.pwidth == volume.columns && $0.pheight == volume.rows }) else {
            throw IsiXPluginError.dimensionMismatch
        }
        // A source that names no image lies on those shown at its positions.
        if let source, source.volume.slices == images.count, let places = Self.images(of: source, among: images) {
            images = places.map { images[$0] }
        }
        // A volume larger than a texture cannot be drawn by the 2D pass.
        guard volume.columns <= PlanarMetalRenderer.maximumTextureSide, volume.rows <= PlanarMetalRenderer.maximumTextureSide else {
            throw IsiXPluginError.invalidValue("A mask wider or taller than 16384 pixels cannot be shown.")
        }
        // With the pixel spacing, the labels can be sampled on any plane.
        let placement = source?.placement
            ?? MaskPlacement(orientation: Self.orientation(of: images[0]), origins: images.map(Self.origin),
                             columnSpacing: images[0].pixelSpacingX, rowSpacing: images[0].pixelSpacingY,
                             sliceThickness: images[0].sliceThickness)
        let sliceImages: [MaskSliceImage?] = source?.sliceImages ?? images.map(Self.sliceImage)
        do {
            let storage = try Self.hostStorage(volume.storage)
            let layer = try MaskLayer(name: draft.name, key: key,
                                      volume: try MaskLabelVolume(columns: volume.columns, rows: volume.rows, slices: volume.slices,
                                                                  storage: storage),
                                      labels: draft.labels.map(Self.hostLabel), opacity: draft.opacity, isVisible: draft.isVisible,
                                      placement: placement, sliceImages: sliceImages, anatomyReview: review)
            // Layers of a series the viewer no longer shows go first.
            detachOthers()
            try store.add(layer)
            // A newly added layer on the isolated phase starts hidden.
            let added = store.layer(layer.id) ?? layer
            redraw()
            return Self.pluginLayer(added)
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
            if store.isEmpty { sampled.removeAll() }
            redraw()
        } catch {
            throw Self.pluginError(error)
        }
    }

    // MARK: the Masks panel

    /// Told when the layers change, by a plugin or by the panel, and when
    /// the viewer shows another series; `closing` when its window closes.
    var changeHandler: ((_ closing: Bool) -> Void)?

    /// Told when the viewer's window closes, the panel open or not: what the
    /// panel started and has no use without the viewer ends then.
    var closeHandler: (() -> Void)?

    /// Told when the viewer shows a phase (`setMovieIndex:`); the layers of
    /// every phase stay as they are.
    var phaseHandler: (() -> Void)?

    /// The viewer's layers, kept if any: nil makes none.
    static func existing(for viewer: ViewerController) -> ViewerMaskLayers? {
        objc_getAssociatedObject(viewer, key.key) as? ViewerMaskLayers
    }

    /// Every layer, in the order they were laid.
    var hostLayers: [MaskLayer] { store.layers }

    func hostLayer(_ id: UUID) -> MaskLayer? { store.layer(id) }

    /// The images shown under every slice of `layer`, found by their
    /// positions: the stack may count them from the other end since the layer
    /// was laid. Nil when the viewer shows another phase, series or plane.
    func navigationImages(layer: MaskLayer) -> LaidImages? {
        guard let viewer, Int(viewer.curMovieIndex()) == layer.key.phase, let laid = laidImages(of: layer),
              laid.images.allSatisfy({ $0.pwidth == layer.volume.columns && $0.pheight == layer.volume.rows }) else { return nil }
        return laid
    }

    /// A missing frame can still be navigated and can even have a display
    /// buffer filled with zeros. Check the final decode before using its
    /// pixels for a measurement or an overlay on the source image.
    func maskSamples(layer: MaskLayer, slice: Int, calibrated: Bool = false)
        -> (image: DCMPix, pixels: UnsafeBufferPointer<Float>)? {
        guard let images = navigationImages(layer: layer)?.images, images.indices.contains(slice) else { return nil }
        return Self.samples(of: images[slice], layer: layer, calibrated: calibrated)
    }

    /// The slice of `layer` on the screen; nil while it lies on none of the images shown.
    func shownSlice(of layer: MaskLayer) -> Int? {
        guard let index = viewer?.imageView()?.curImage else { return nil }
        return navigationImages(layer: layer)?.slice(at: Int(index))
    }

    /// The pixels of `image`, one the layer lies on.
    static func samples(of image: DCMPix, layer: MaskLayer, calibrated: Bool = false)
        -> (image: DCMPix, pixels: UnsafeBufferPointer<Float>)? {
        guard let data = image.fImage,
              !image.notAbleToLoadImage, image.missingPixelsReason == nil, !image.isRGB,
              image.pwidth == layer.volume.columns, image.pheight == layer.volume.rows else { return nil }
        if calibrated {
            guard PixelValueUnit.isHounsfieldCT(rescaleType: image.rescaleType, calculated: image.calculatedUnit, modality: image.modalityString),
                  image.slope.isFinite, image.slope != 0, image.offset.isFinite,
                  image.pixelSpacingX == layer.placement?.columnSpacing,
                  image.pixelSpacingY == layer.placement?.rowSpacing else { return nil }
        }
        return (image, UnsafeBufferPointer(start: data, count: image.pwidth * image.pheight))
    }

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
    func markRead(_ id: UUID, from uid: String, complete: Bool, metadata: MaskSegmentationLayer) {
        _ = try? store.modify(id) {
            $0.markRead(from: uid, complete: complete, instance: metadata.instanceUID, tracking: metadata.trackingUIDs,
                        algorithms: metadata.algorithms, review: metadata.review)
        }
        changeHandler?(false)
        ViewerLesionFollowUp.masksChanged()
    }

    // MARK: the 2D picture

    /// The planar snapshot of `view`'s own image, `pix`, with the masks laid
    /// over it under `masks`; without one, the snapshot as it was, so the
    /// picture is drawn as before, with no further pass. A series fused over
    /// the image gets none: the snapshot builder asks for the image's only.
    static func laid(over snapshot: NSMutableDictionary, of view: DCMView, image pix: DCMPix) -> NSMutableDictionary {
        let masks = [overlay(of: pix, in: view, table: snapshot["clut"] as? Data)].compactMap { $0 }
            + (planes(for: view, image: pix)?.planes ?? [])
        if !masks.isEmpty { snapshot["masks"] = PlanarMaskPlanes(masks) }
        return snapshot
    }

    /// The DICOM overlays of the image, when they are shown: a layer under the
    /// masks, in the colour `table` (RGBA, 256 entries) gives the brightest
    /// value, black in an inverse one. The pass lays its colours after the
    /// inversion of the view, which this colour therefore has in it.
    private static func overlay(of pix: DCMPix, in view: DCMView, table: Data?) -> PlanarMaskPlane? {
        guard let overlay = pix.shownOverlay, let table, table.count == 1024,
              max(overlay.width, overlay.height) <= PlanarMetalRenderer.maximumTextureSide else { return nil }
        let inverted = ViewCaptureRequest.readsInverted(invertColors: DCMView.horos_static_gInvertColors,
                                                        stringID: view.horos_stringID as String?)
        let white = table.suffix(4).prefix(3).map { inverted ? 255 - $0 : $0 }
        return PlanarMaskPlane(labels: overlay.labels, bytesPerLabel: 1, width: overlay.width, height: overlay.height,
                               palette: OverlayLayer.palette(red: white[0], green: white[1], blue: white[2]), paletteRows: 1,
                               planeKey: "overlay/\(overlay.key)", paletteKey: "overlay/\(white)", isStrokes: true)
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
              let volume = layers.shownVolume(at: source.phase), let shown = middleImage(of: view, showing: pix) else { return nil }
        if !source.ownImages, let frame = pix.frameofReferenceUID, !frame.isEmpty, !volume.frameOfReferenceUID.isEmpty,
           frame != volume.frameOfReferenceUID {
            return nil
        }
        let image = shown.pix
        let place = source.ownImages
            ? MaskImagePlace(slice: shown.index, sliceCount: shown.count, columns: image.pwidth, rows: image.pheight,
                             origin: origin(of: image), orientation: orientation(of: image))
            : nil
        let plane = samplingPlane(image, cornerPlaced: source.cornerPlaced, extent: source.extent)
        let planes = layers.store.planes(on: volume, at: place, sampling: plane, sampled: &layers.sampled)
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

    /// The same patient-space plane and phase used for mask sampling,
    /// including related viewers without a mask layer of their own.
    static func annotationPlane(for view: DCMView) -> (MaskVolumeKey, MaskSamplingPlane)? {
        guard let source = source(of: view), let pix = view.curDCM,
              let volume = seriesKey(of: source.viewer, phase: source.phase),
              let image = middleImage(of: view, showing: pix)?.pix,
              let plane = samplingPlane(image, cornerPlaced: source.cornerPlaced, extent: source.extent) else { return nil }
        if let frame = image.frameofReferenceUID, !frame.isEmpty, frame != volume.frameOfReferenceUID { return nil }
        return (volume, plane)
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

    var volumeIsolation: UUID? { store.volumeIsolation }

    func isolateInVolume(layer id: UUID, labels: Set<Int>?) throws {
        do {
            try store.isolateInVolume(layer: id, labels: labels)
            redraw()
        } catch {
            throw Self.pluginError(error)
        }
    }

    /// The layers shown over the viewer's series at `phase`; none while every layer is hidden.
    func visibleLayers(phase: Int) -> [MaskLayer] {
        guard let volume = shownVolume(at: phase) else { return [] }
        return store.visibleLayers(on: volume)
    }

    /// What a volume rendering of the viewer's series draws at `phase`: each
    /// visible layer of that phase, its labels as they are, placed in the
    /// patient's millimetres, with its palette. None while every layer is
    /// hidden, none over a volume of another frame of reference, and not a
    /// layer whose slices are not evenly stacked, which one affine cannot place.
    func volumeLayers(phase: Int, frameOfReferenceUID: String?) -> [VolumeMaskLayer] {
        guard !store.isEmpty, let volume = shownVolume(at: phase) else { return [] }
        if let frame = frameOfReferenceUID, !frame.isEmpty, !volume.frameOfReferenceUID.isEmpty, frame != volume.frameOfReferenceUID {
            return []
        }
        func column(_ vector: SIMD3<Double>, _ last: Float) -> SIMD4<Float> {
            SIMD4(Float(vector.x), Float(vector.y), Float(vector.z), last)
        }
        return store.visibleLayers(on: volume).compactMap { layer in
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
                      savedSeriesInstanceUID: layer.currentSeriesInstanceUID)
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
        guard let placement = layer.placement, let slices = layer.sourceSlices else {
            throw IsiXPluginError.invalidValue("The layer has no image positions to write.")
        }
        let images = (viewer.pixList(layer.key.phase) ?? []).compactMap { $0 as? DCMPix }
        let records = images.map { $0.imageObj() }
        guard let study = records.lazy.compactMap({ $0?.series?.study }).first, let context = study.managedObjectContext,
              let database = DicomDatabase(for: context) else {
            throw IsiXPluginError.hostFailure("The images of the layer are not in a database.")
        }
        let first = records.lazy.compactMap { $0 }.first
        let source = MaskSegmentationSource(
            studyInstanceUID: layer.key.studyInstanceUID, seriesInstanceUID: layer.key.seriesInstanceUID,
            frameOfReferenceUID: layer.key.frameOfReferenceUID.isEmpty ? nil : layer.key.frameOfReferenceUID,
            // The layer names its own images: the stack shown now may be
            // another plane, or in another order.
            slices: slices,
            seriesInstances: layer.sliceImages == nil
                ? Self.seriesInstances(of: records.compactMap { $0 }, phase: layer.key.phase, in: viewer) : [],
            sopClassUID: first?.series?.seriesSOPClassUID, columnSpacing: placement.columnSpacing,
            rowSpacing: placement.rowSpacing, sliceThickness: placement.sliceThickness,
            headerFile: first?.completePath().map { URL(fileURLWithPath: $0) })
        var write = MaskSegmentationWriteOptions()
        write.binary = options.encoding == .binary
        write.seriesDescription = options.seriesDescription ?? layer.name
        write.algorithmName = options.algorithmName
        write.algorithmVersion = options.algorithmVersion
        write.origins = layer.segmentAlgorithms
        write.review = layer.anatomyReview
        write.trackingUIDs = layer.trackingUIDs
        if layer.anatomyReview != nil && layer.sliceImages == nil { throw IsiXPluginError.dimensionMismatch }
        write.seriesNumber = KeyObjectDocumentContent.seriesNumber(
            after: (study.series ?? []).compactMap { ($0 as? DicomSeries)?.id?.intValue })
        write.manufacturer = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""
        write.softwareVersions = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

        saves += 1
        defer { saves -= 1 }
        // The last thing read from the viewer, which may close while the file is written.
        let reviewed = namedFrames(of: layer) ?? slices
        let settings = write, labelMap = options.encoding == .labelMap
        let (file, saved, layerKeys) = try await Self.offMain(job: job) { isCancelled, report in
            let file = try MaskSegmentationStorage.encode(volume: layer.volume, labels: layer.labels, name: layer.name, source: source,
                                                          options: settings, isCancelled: isCancelled, report: report)
            var saved = layer
            saved.markSaved(as: file.seriesInstanceUID, labelMap: labelMap, snapshot: layer, title: settings.seriesDescription,
                            tracking: file.trackingUIDs, algorithms: file.algorithms)
            return (file, saved, MaskLesionKeys.moved(from: layer, to: saved))
        }
        // The review of a nodule mask may go on while the file is written: the
        // one carried over is the last, with nothing between it and the save.
        func review() async -> PulmonaryReviewTransfer? {
            guard PulmonaryCandidates.accepts(layer) else { return nil }
            do {
                return try await Self.offMain(job: job) { _, _ in
                    try PulmonaryReviewTransfer(from: layer, to: saved, frames: reviewed)
                }
            } catch {
                os_log("The review of a nodule mask could not be read to go with its segmentation: %{public}@", log: Self.log,
                       type: .error, LogText.error(error))
                return nil
            }
        }
        var transfer = await review()
        while let read = transfer, !read.isCurrent { transfer = await review() }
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
        func mark(_ kept: inout MaskLayer) {
            kept.markSaved(as: file.seriesInstanceUID, labelMap: labelMap, snapshot: layer, title: settings.seriesDescription,
                           tracking: file.trackingUIDs, algorithms: file.algorithms)
        }
        let shown = try? store.modify(id.rawValue, mark)
        var last = shown ?? leaving[id.rawValue]
        if shown == nil, last != nil { mark(&last!) }
        // Not for a layer edited meanwhile: the file is not what it holds now.
        if let live = last, live.currentSeriesInstanceUID == file.seriesInstanceUID {
            var keys = layerKeys
            do {
                // A layer that already was a segmentation keeps its links, as in `keys(of:as:)`.
                if let transfer, try transfer.finish(on: live), layer.currentSeriesInstanceUID == nil {
                    keys.merge(transfer.followUpKeys) { first, _ in first }
                }
            } catch {
                os_log("The review of a saved nodule mask could not be written: %{public}@", log: Self.log, type: .error,
                       LogText.error(error))
            }
            FollowUpJournal.move(keys)
            if shown != nil { ViewerPulmonarySource.layerSaved(live) }
        }
        changeHandler?(false)
        ViewerLesionFollowUp.masksChanged()
        job.report(1)
        return file.seriesInstanceUID
    }

    /// The images `layer` names, as a review of it takes them from the stack
    /// (`ViewerPulmonarySource.frames`), whichever phase and end it shows.
    private func namedFrames(of layer: MaskLayer) -> [MaskSourceSlice]? {
        guard let names = layer.sliceImages, let laid = laidImages(of: layer) else { return nil }
        return zip(names, laid.images).map { name, pix in
            MaskSourceSlice(sopInstanceUID: name.sopInstanceUID, frameNumber: name.frameNumber,
                            origin: Self.origin(of: pix), orientation: Self.orientation(of: pix))
        }
    }

    /// The images a layer that names none is of: every image of its series, or
    /// in a time series held by one DICOM series, whose other images are of
    /// other phases, only those the phase shown still names, `shown`.
    private static func seriesInstances(of shown: [DicomImage], phase: Int, in viewer: ViewerController) -> [String] {
        guard let series = shown.first?.series else { return [] }
        let isShared = (0..<max(Int(viewer.maxMovieIndex()), 1)).contains { other in
            other != phase && (viewer.pixList(other)?.firstObject as? DCMPix)?.imageObj()?.series === series
        }
        let images = isShared ? shown : ((series.images as NSSet?)?.allObjects ?? []).compactMap { $0 as? DicomImage }
        return Set(images.compactMap { $0.sopInstanceUID() }.filter { !$0.isEmpty }).sorted()
    }

    /// A panel knows its viewer. A plugin that supplies only a UID cannot
    /// choose between two windows, which may show different reformats.
    static func segmentationViewer(series seriesInstanceUID: String, preferred: ViewerController?) throws -> ViewerController {
        if let preferred {
            guard !preferred.windowWillClose() else { throw CancellationError() }
            guard seriesKey(of: preferred)?.seriesInstanceUID == seriesInstanceUID else { throw MaskTargetChanged() }
            return preferred
        }
        let viewers = (ViewerController.getDisplayed2DViewers() ?? []).compactMap { $0 as? ViewerController }.filter {
            !$0.windowWillClose() && seriesKey(of: $0)?.seriesInstanceUID == seriesInstanceUID
        }
        guard let viewer = viewers.first else {
            throw IsiXPluginError.notFound("a viewer showing series \(seriesInstanceUID)")
        }
        guard viewers.count == 1 else { throw IsiXPluginError.dimensionMismatch }
        return viewer
    }

    /// Identities catch replacement of the stack, geometry catches in-place
    /// changes while the segmentation is being decoded.
    struct SegmentationTarget: Equatable, Sendable {
        let columns: Int
        let rows: Int
        let slices: [MaskSourceSlice]
        let images: [ObjectIdentifier]
        let phaseCount: Int
    }

    static func segmentationTarget(viewer: ViewerController, phase: Int) throws -> SegmentationTarget {
        let phaseCount = max(Int(viewer.maxMovieIndex()), 1)
        guard (0..<phaseCount).contains(phase) else { throw IsiXPluginError.phaseOutOfRange(phase) }
        guard let images = viewer.pixList(phase) as? [DCMPix], let first = images.first else {
            throw IsiXPluginError.hostFailure("The viewer shows no image.")
        }
        let slices = try images.map { pix in
            guard pix.pwidth == first.pwidth, pix.pheight == first.pheight else {
                throw IsiXPluginError.dimensionMismatch
            }
            let record = pix.imageObj()
            let frames = record?.numberOfFrames?.intValue ?? 1
            var number: Int?
            if frames > 1 {
                guard let index = record?.frameID?.intValue, (0..<frames).contains(index) else {
                    throw IsiXPluginError.dimensionMismatch
                }
                number = index + 1
            }
            let uid = pix.frameofReferenceUID ?? ""
            return MaskSourceSlice(sopInstanceUID: record?.sopInstanceUID(), frameNumber: number,
                                   origin: origin(of: pix), orientation: orientation(of: pix),
                                   pixelSpacing: SIMD2(pix.pixelSpacingY, pix.pixelSpacingX),
                                   frameOfReferenceUID: uid.isEmpty ? nil : uid)
        }
        return SegmentationTarget(columns: Int(first.pwidth), rows: Int(first.pheight), slices: slices,
                                  images: images.map(ObjectIdentifier.init), phaseCount: phaseCount)
    }

    /// Throws `MaskTargetChanged` when `viewer`, which showed `target` when a
    /// segmentation began to be read, shows something else by now, and
    /// `CancellationError` when the panel's own, `preferred`, was closed.
    static func check(_ target: SegmentationTarget, series seriesInstanceUID: String, phase: Int,
                      in viewer: ViewerController, preferred: ViewerController?) throws {
        guard try segmentationViewer(series: seriesInstanceUID, preferred: preferred) === viewer,
              (try? segmentationTarget(viewer: viewer, phase: phase)) == target else { throw MaskTargetChanged() }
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
        case .nothingToWrite(let reason), .notSegmentation(let reason), .unsupported(let reason), .damaged(let reason):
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
