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
import IsiXImaging
import IsiXROI
import simd

/// A point marked with the Point tool in a plane of the 3D MPR or of the
/// curved MPR. The window keeps none of its own: the point becomes a point
/// ROI of the 2D viewer the window was opened from, on the image of the
/// series nearest to it, and each plane shows the points of the series that
/// lie in it.
@MainActor enum MPRSourcePoint {

    /// Adds the point at `patient` (mm) to `viewer`, on the image nearest to
    /// it of time point `phase`: the one the window shows, which need not be
    /// the one the viewer shows, and is the one whose points the planes read
    /// back. A point put in the viewer's own time point went to another
    /// phase of a series in 4D and was gone from the plane it was marked in.
    /// Nothing past either end of the series.
    ///
    /// The viewer's observers and the plugins are told of a new ROI, then of
    /// its change, as for a point drawn in the viewer itself: the change
    /// alone reached them as a ROI they had never been given.
    static func add(at patient: UnsafePointer<Float>, to viewer: ViewerController, phase: Int) {
        let movie = ROIPropagationPlan.movieIndex(phase, movieCount: Int(viewer.horos_maxMovieIndex))
        guard let images = viewer.horos_pixList(at: movie) as? [DCMPix], let slices = ViewerROISlices(viewer, movie: movie),
              let spot = place(SIMD3(patient[0], patient[1], patient[2]), in: images), let list = slices.list(at: spot.slice),
              let roi = ROI(type: .t2DPoint, Float(spot.image.pixelSpacingX), Float(spot.image.pixelSpacingY),
                            DCMPix.originCorrected(accordingToOrientation: spot.image)) else { return }
        roi.rect = NSRect(origin: spot.pixel, size: .zero)
        let view = viewer.imageView()
        view?.roiSet(roi)
        viewerArrayAdd(roi, to: list)
        if let view { ROIEventEmitter.added(roi, to: view, slice: Int32(spot.slice)) }
        ROIEventEmitter.changed(roi)
    }

    /// The image of `images` nearest to a point of the patient (mm), and the
    /// point in its pixels; nil past either end of the series.
    static func place(_ patient: SIMD3<Float>, in images: [DCMPix]) -> (slice: Int, image: DCMPix, pixel: NSPoint)? {
        guard let first = images.first else { return nil }
        var point = [patient.x, patient.y, patient.z], position = [Float](repeating: 0, count: 3)
        first.convertDICOMCoords(&point, toSliceCoords: &position, pixelCenter: true)
        let slice = Float(round(Double(Float(Double(position[2]) / first.sliceInterval))))
        guard slice >= 0, slice < Float(images.count) else { return nil }
        let image = images[Int(slice)]
        image.convertDICOMCoords(&point, toSliceCoords: &position, pixelCenter: true)
        return (Int(slice), image, NSPoint(x: Double(position[0]) / image.pixelSpacingX, y: Double(position[1]) / image.pixelSpacingY))
    }

    // MARK: - The mark of a point

    /// Gives `mark`, what a plane draws of `point`, the name and the colour of
    /// the point: with those of a new ROI, no mark told which point it was of.
    /// The colour is of this mark alone, not of the next ROI drawn.
    static func style(_ mark: ROI, as point: ROI) {
        mark.name = point.name
        mark.setColor(point.rgbcolor, globally: false)
    }

    /// Whether a change of `roi` can change the points `plane` shows of
    /// `viewer`: a ROI in the viewer's picture, or a point `plane` has a mark
    /// of. A point renamed or recoloured with others of its name, or from the
    /// list of ROIs, can be on an image the viewer has not shown yet, and then
    /// has no view.
    static func follows(_ roi: ROI?, in plane: DCMView, of viewer: ViewerController?) -> Bool {
        guard let roi else { return false }
        if let view = roi.curView, view === viewer?.imageView() { return true }
        return (plane.curRoiList ?? []).contains { ($0 as? ROI)?.parent === roi }
    }

    /// The planes about to read the points of the series again.
    private static var reading: Set<ObjectIdentifier> = []

    /// `roi` is being removed: with a mark of it in `plane`, whichever image
    /// it is on, `read` makes the marks of the plane again. The removal is told
    /// while the list of its image still has the point, so the points are read
    /// in the next turn of the run loop, once for all those removed together:
    /// read at once, the point had its mark again, and kept it until the plane
    /// moved.
    static func removed(_ roi: ROI?, markedIn plane: DCMView, thenRead read: @escaping @MainActor @Sendable () -> Void) {
        guard let roi, (plane.curRoiList ?? []).contains(where: { ($0 as? ROI)?.parent === roi }) else { return }
        let plane = ObjectIdentifier(plane)
        guard reading.insert(plane).inserted else { return }
        onMainRunLoop {
            reading.remove(plane)
            read()
        }
    }

    // MARK: - A press on a point

    /// A point of the series as a plane shows it, and where it was in the
    /// plane's picture when the mouse went down.
    struct Pressed {
        fileprivate weak var mark: ROI?
        fileprivate let start: NSPoint
    }

    /// The points of the series `plane` shows, as a press finds them.
    static func pressed(in plane: DCMView) -> [Pressed] {
        return (plane.curRoiList as? [ROI] ?? []).filter { $0.type == .t2DPoint && $0.parent != nil }
            .map { Pressed(mark: $0, start: $0.rect.origin) }
    }

    /// The press ended: each point of the series whose mark was dragged in
    /// `plane`, whose picture is `picture`, moves as far in the patient. A
    /// click leaves it as it is: the point was removed at every press and made
    /// again from its mark, at the middle of the slab and without its name,
    /// its colour and its comments.
    static func released(_ pressed: [Pressed], in plane: DCMView, picture: DCMPix?, viewer: ViewerController?, phase: Int) {
        guard let viewer, let picture else { return }
        var cosines = [Float](repeating: 0, count: 9)
        picture.orientation(&cosines)
        for press in pressed {
            guard let mark = press.mark, let point = mark.parent, plane.curRoiList?.contains(mark) == true else { continue }
            let pixels = SIMD2(Double(mark.rect.origin.x - press.start.x), Double(mark.rect.origin.y - press.start.y))
            guard pixels != .zero else { continue }
            move(point, in: viewer, phase: phase) {
                MPRPlaneRules.dragged($0, byPixels: pixels, spacing: SIMD2(picture.pixelSpacingX, picture.pixelSpacingY), cosines: cosines)
            }
        }
    }

    /// Moves `roi`, a point of time point `phase` of `viewer`, to where `drag`
    /// takes its place in the patient (mm). It is the same ROI, on the image
    /// nearest to it now. Dragged past either end of the series, or locked, it
    /// stays where it is.
    private static func move(_ roi: ROI, in viewer: ViewerController, phase: Int, by drag: (SIMD3<Double>) -> SIMD3<Double>) {
        let movie = ROIPropagationPlan.movieIndex(phase, movieCount: Int(viewer.horos_maxMovieIndex))
        guard !roi.locked, let images = viewer.horos_pixList(at: movie) as? [DCMPix], let slices = ViewerROISlices(viewer, movie: movie),
              let slice = (0..<slices.count).first(where: { index in slices.rois(at: index).contains { $0 === roi } }),
              slice < images.count else { return }
        var patient = [Float](repeating: 0, count: 3)
        images[slice].convertX(Float(roi.rect.origin.x), pixY: Float(roi.rect.origin.y), toDICOMCoords: &patient, pixelCenter: true)
        let moved = drag(SIMD3(Double(patient[0]), Double(patient[1]), Double(patient[2])))
        guard let spot = place(SIMD3<Float>(moved), in: images), let list = slices.list(at: spot.slice) else { return }
        if spot.slice != slice {
            viewer.horos_imageView?.stopROIEditingForce(true)
            viewerArrayAdd(roi, to: list)
            slices.list(at: slice)?.removeObject(identicalTo: roi)
            roi.pixelSpacingX = spot.image.pixelSpacingX
            roi.pixelSpacingY = spot.image.pixelSpacingY
            roi.imageOrigin = DCMPix.originCorrected(accordingToOrientation: spot.image)
        }
        roi.editByHand { $0.rect = NSRect(origin: spot.pixel, size: $0.rect.size) }
        viewer.imageView()?.roiSet(roi)
        roi.recompute()
        ROIEventEmitter.changed(roi)
    }

    /// Whether `plane` shows a point of `image`, one of the series, that is
    /// `distance` mm from the plane.
    static func shows(_ plane: DCMPix?, pointOf image: DCMPix?, at distance: Float) -> Bool {
        guard let plane, let image else { return false }
        var cosines = [Float](repeating: 0, count: 9), seriesCosines = cosines
        plane.orientation(&cosines)
        image.orientation(&seriesCosines)
        return Double(distance) < MPRPlaneRules.pointReach(slab: plane.sliceThickness, cosines: cosines,
                                                           sliceInterval: image.sliceInterval, seriesCosines: seriesCosines)
    }

    /// Removes `roi`, a point of time point `phase`, from `viewer`: what a
    /// plane does to the point of the series under the one it shows, when
    /// that one is deleted. The viewer's own removal looks only in the time
    /// point it shows: with the window at another phase the point stayed.
    static func remove(_ roi: ROI, from viewer: ViewerController, phase: Int) {
        viewer.horos_imageView?.stopROIEditingForce(true)
        let movie = ROIPropagationPlan.movieIndex(phase, movieCount: Int(viewer.horos_maxMovieIndex))
        ViewerROIEdits.remove(from: viewer, movie: movie) { $0 === roi }
    }

    /// Puts back `roi`, a point removed from time point `phase` of `viewer`, on
    /// `image`, the one it was on, wherever the viewer has it in the series now.
    /// False without that image, or with the point there again, as after an
    /// undo in the viewer, which puts back a copy with the point's tie.
    static func putBack(_ roi: ROI, on image: DCMPix?, of viewer: ViewerController, phase: Int) -> Bool {
        let movie = ROIPropagationPlan.movieIndex(phase, movieCount: Int(viewer.horos_maxMovieIndex))
        guard let image, let images = viewer.horos_pixList(at: movie) as? [DCMPix], let slice = images.firstIndex(where: { $0 === image }),
              let slices = ViewerROISlices(viewer, movie: movie), let list = slices.list(at: slice),
              !slices.rois(at: slice).contains(where: { $0 === roi || ($0.persistentID != nil && $0.persistentID == roi.persistentID)
                  || ($0.seriesTie != nil && $0.seriesTie === roi.seriesTie) }) else { return false }
        roi.isUnlistedCopy = false
        roi.roImode = ROI_sleep
        let view = viewer.imageView()
        view?.roiSet(roi)
        viewerArrayAdd(roi, to: list)
        if let view { ROIEventEmitter.added(roi, to: view, slice: Int32(slice)) }
        ROIEventEmitter.changed(roi)
        return true
    }
}
