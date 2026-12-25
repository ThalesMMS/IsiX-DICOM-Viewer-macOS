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

/// The ROIs of a plane of the 3D MPR, of the curved MPR, of a section across
/// its path or of a reformatted view of the orthogonal MPR that are not on
/// the screen: a ROI is drawn on
/// one plane, so the view takes it out of its list when its plane moves, and
/// it used to be gone for good. The view now hands it over here with the plane
/// it was on, and gets it back when the plane returns: parallel, and within
/// half the thickness of the slab on screen
/// (PlaneInPatient, in IsiXImaging, has the rule).
///
/// The ROIs are kept as they are, in memory only, for as long as the window
/// shows the same volume and the same time of a 4D series; nothing is written
/// with the series. The points mirrored from the 2D viewer are not kept: the
/// view makes them again for each plane. A ROI deleted on screen is not here,
/// so it does not come back.
@MainActor
final class ReconstructionPlaneROIs {

    /// What the planes cut: the image the window opened the series with, and
    /// the time of a 4D series.
    struct Volume: Equatable {
        let series: ObjectIdentifier?
        let time: Int

        init(of pix: DCMPix?, time: Int) {
            series = pix.map { ObjectIdentifier($0) }
            self.time = time
        }
    }

    typealias Entry = PlaneMeasurementShelf<ROI, Volume>.Entry

    private var shelf = PlaneMeasurementShelf<ROI, Volume>()

    /// The plane each ROI on screen was drawn on.
    private var drawn = MeasurementAnchors<ROI>()

    /// Made anywhere, so that a view keeps one from its declaration.
    nonisolated init() {}

    /// The plane of `view` goes from `previous` to `next`, however far: the
    /// ROIs drawn on a plane that `next` does not show leave its list, all but
    /// the mirrored points, and are kept with the plane they were drawn on. A
    /// ROI drawn since the last move was drawn on `previous`. A brush leaves
    /// too when the plane is turned inside itself: its mask has the rows and
    /// the columns of the image it was painted on, and would lose pixels
    /// resampled at each step of the turn.
    ///
    /// A ROI leaves unselected, and the one being drawn stops being the view's
    /// current one: no press goes on editing a ROI that is not on screen. An
    /// unfinished ROI, one without a pixel size and any ROI of a plane that
    /// cannot be placed are dropped, as every ROI was.
    func keep(from view: DCMView, movedFrom previous: PlaneInPatient?, to next: PlaneInPatient?, volume: Volume) {
        letGo(shelf.show(volume))
        guard let list = view.curRoiList else { return }

        // Held until the end: the last reference of a ROI posts its removal,
        // and what observes it must find the list and the shelf whole.
        let leaving = drawn.leaving(list.compactMap { $0 as? ROI }.filter { $0.type != .t2DPoint }, from: previous, to: next) { $0.type == .tPlain }
        for roi in leaving { list.removeObject(identicalTo: roi) }

        for roi in leaving {
            if view.horos_curROI === roi {
                view.horos_curROI = nil
                view.horos_drawingROI = false
            }
            roi.roImode = ROI_sleep
            guard let previous, Self.pixelGrid(of: roi) != nil, roi.valid() else { continue }
            letGo(shelf.forget { $0 === roi })
            shelf.keep(roi, on: previous, firstOn: drawn.plane(of: roi))
        }
        drawn.forget(leaving)
    }

    /// The ROIs left on `view`, whose plane went from `previous` to `next`, go
    /// with the image, which `pix` now is: each stays where it is in the
    /// patient, moved and scaled, or turned with the plane. That is not an
    /// edit: a locked ROI goes too, and is still locked. `grid` is where the
    /// image is on its plane, when `pix` does not say it.
    func follow(in view: DCMView, pix: DCMPix?, from previous: PlaneInPatient?, to next: PlaneInPatient?, grid: PlanePixelGrid? = nil) {
        guard let pix, let image = grid ?? Self.pixelGrid(of: pix) else { return }
        for case let roi as ROI in view.curRoiList ?? [] {
            if let previous, let next, next.keepsAxes(of: previous) ? next.middle != nil : roi.type != .tPlain,
               let map = Self.reprojection(of: roi, drawnOn: previous, to: next, image: image) {
                Self.unlocked(roi) { Self.place(roi, by: map) }
                roi.recompute()
            } else {
                roi.setOriginAndSpacing(Float(image.spacing.x), Float(image.spacing.y), NSPoint(x: image.origin.x, y: image.origin.y), false, false)
            }
        }
    }

    /// `view` shows a plane: the ROIs kept for it come back to its list, each
    /// where it is in the patient, asleep, with its statistics to compute
    /// again on the pixels now under it. `shown` is the plane on screen, which
    /// `pix` shows, by its place and thickness: those of the slab, whichever
    /// of its images `pix` is.
    ///
    /// A ROI that would land outside the image stays kept until the image
    /// reaches it: a ROI off the image is not moved with the image afterwards.
    /// `grid` is where the image is on its plane, when `pix` does not say it.
    func restore(to view: DCMView, pix: DCMPix?, shown: PlaneInPatient?, volume: Volume, grid: PlanePixelGrid? = nil) {
        letGo(shelf.show(volume))
        guard !shelf.isEmpty, let list = view.curRoiList, let pix, let shown,
              let image = grid ?? Self.pixelGrid(of: pix) else { return }

        // What was put back on the screen by other means, as after an export,
        // is not kept any more, and still belongs to the plane it was drawn on.
        let putBack = shelf.forget { list.indexOfObjectIdentical(to: $0) != NSNotFound }
        for entry in putBack { drawn.set(entry.plane, for: entry.item) }

        let width = Double(pix.pwidth), height = Double(pix.pheight)
        let returning = shelf.take(shownOn: shown) { entry in
            guard let map = Self.reprojection(of: entry.item, drawnOn: entry.plane, to: shown, image: image) else { return false }
            return Self.returns(entry.item, by: map, width: width, height: height)
        }

        for entry in returning {
            let roi = entry.item
            guard let map = Self.reprojection(of: roi, drawnOn: entry.plane, to: shown, image: image) else { continue }
            Self.unlocked(roi) { Self.place(roi, by: map) }
            roi.pix = pix
            view.roiSet(roi)
            roi.recompute()
            list.add(roi)
            drawn.set(entry.plane, for: roi)
        }
        if !returning.isEmpty {
            view.needsDisplay = true
        }
    }

    /// The same, for a view whose image has the plane's place and thickness.
    func restore(to view: DCMView, pix: DCMPix?, cosines: [Float], volume: Volume) {
        restore(to: view, pix: pix, shown: Self.plane(cosines: cosines, pix: pix), volume: volume)
    }

    /// The ROIs of a view as they are now, copies each with the plane it was
    /// drawn on: `shown`, those on screen, on `plane`, and the ones that wait for
    /// theirs. An unfinished one is left out. Nil when one cannot be placed or
    /// `copied`.
    func state(of shown: [ROI], on plane: PlaneInPatient?, volume: Volume, copied: (ROI) -> ROI?) -> [Entry]? {
        var state = PlaneMeasurementShelf<ROI, Volume>()
        for entry in shelf.volume == volume ? shelf.entries : [] {
            guard let copy = copied(entry.item) else { return nil }
            state.keep(copy, on: entry.plane)
        }
        for roi in shown where roi.valid() {
            guard let plane, Self.pixelGrid(of: roi) != nil, let copy = copied(roi) else { return nil }
            state.keep(copy, on: plane, firstOn: drawn.plane(of: roi))
        }
        return state.entries
    }

    /// `entries`, a state, take the place of the ROIs of the view, whose list
    /// has none of them any more: each waits for its plane, the one shown included.
    func putBack(_ entries: [Entry], volume: Volume) {
        drawn.removeAll()
        letGo(shelf.show(volume))
        letGo(shelf.removeAll())
        for entry in entries { shelf.keep(entry.item, on: entry.plane) }
    }

    /// The ROI of `entry`, one of a state, waits for its plane with the others.
    func keep(_ entry: Entry, volume: Volume) {
        letGo(shelf.show(volume))
        shelf.keep(entry.item, on: entry.plane)
    }

    /// `roi` is deleted: it waits for no plane.
    func remove(_ roi: ROI) {
        letGo(shelf.forget { $0 === roi })
        drawn.forget([roi])
    }

    /// The ROIs of the planes that are not on screen.
    var waiting: [ROI] { shelf.entries.map(\.item) }

    /// Delete All in `view`: its ROIs leave its list, all but the locked ones,
    /// as in the 2D viewer, and its image is shown again. `deletePoint` takes
    /// out of the series the point each mark that goes is of; the mark of a
    /// locked point is locked.
    static func deleteUnlocked(in view: DCMView, deletePoint: (ROI) -> Void) {
        func unlocked() -> [ROI] { (view.curRoiList ?? []).compactMap { $0 as? ROI }.filter { !$0.locked } }
        for point in unlocked().compactMap(\.parent) { deletePoint(point) }
        // Read again: a view makes its marks again when a point goes. Held
        // until the end: the last reference of a ROI posts its removal.
        let leaving = unlocked()
        withExtendedLifetime(leaving) {
            for roi in leaving { view.curRoiList?.removeObject(identicalTo: roi) }
            // Shown again without them. The view starts a new list each time:
            // its images are of no series, whose lists it would read.
            let staying = (view.curRoiList ?? []).compactMap { $0 as? ROI }
            view.setIndex(view.curImage)
            guard let list = view.curRoiList else { return }
            for roi in staying where list.indexOfObjectIdentical(to: roi) == NSNotFound { list.add(roi) }
        }
    }

    /// The same for the planes that are not on screen: only their locked ROIs
    /// come back.
    func removeUnlocked() {
        letGo(shelf.forget { !$0.locked })
    }

    /// Nothing is kept any more: the window closes.
    func removeAll() {
        drawn.removeAll()
        letGo(shelf.removeAll())
    }

    /// What left the shelf is released here, once the shelf is whole again.
    private func letGo(_ entries: [Entry]) {}

    // MARK: - Geometry

    /// The plane of `cosines`, the 9 the view keeps, that `pix` shows: its
    /// origin, in mm, and its thickness place it. nil when it is nowhere.
    static func plane(cosines: [Float], pix: DCMPix?) -> PlaneInPatient? {
        guard let pix else { return nil }
        return PlaneInPatient(cosines: cosines.map(Double.init),
                              imageOrigin: [pix.originX, pix.originY, pix.originZ], slabThickness: pix.sliceThickness)
    }

    /// The pixels of the image, as a ROI on it has them.
    private static func pixelGrid(of pix: DCMPix) -> PlanePixelGrid? {
        let origin = DCMPix.originCorrected(accordingToOrientation: pix)
        return PlanePixelGrid(origin: SIMD2(Double(origin.x), Double(origin.y)), spacing: SIMD2(pix.pixelSpacingX, pix.pixelSpacingY))
    }

    /// The pixels the ROI's points are in: those of the image it was last on.
    private static func pixelGrid(of roi: ROI) -> PlanePixelGrid? {
        let origin = roi.imageOrigin
        return PlanePixelGrid(origin: SIMD2(Double(origin.x), Double(origin.y)), spacing: SIMD2(roi.pixelSpacingX, roi.pixelSpacingY))
    }

    private static func reprojection(of roi: ROI, drawnOn kept: PlaneInPatient, to shown: PlaneInPatient,
                                     image: PlanePixelGrid) -> PlaneReprojection? {
        let laid = kept.laid(on: shown)
        guard let drawn = pixelGrid(of: roi), let grid = PlanePixelGrid(origin: drawn.origin + laid.shift, spacing: drawn.spacing) else { return nil }
        return PlaneReprojection(from: laid.plane, grid: grid, to: shown, grid: image)
    }

    private static func pixel(_ point: NSPoint) -> SIMD2<Double> {
        return SIMD2(Double(point.x), Double(point.y))
    }

    /// Whether the ROI can be put on the image that shows its plane now. A
    /// ROI made of points, a rectangle, an oval and a text are placed on any
    /// image of the plane, turned or mirrored, when one of their points lands
    /// on it. A brush's mask, a layer and the other kinds only move and scale:
    /// they wait for an image with the axes of the one they were drawn on.
    private static func returns(_ roi: ROI, by map: PlaneReprojection, width: Double, height: Double) -> Bool {
        switch roi.type {
        case .tText:
            return map.lands([pixel(roi.rect.origin)], inWidth: width, height: height)
        case .tROI, .tOval, .tMesure, .tArrow, .tAngle, .tDynAngle, .tAxis, .tTAGT, .tCPolygon, .tOPolygon, .tPencil:
            var pixels: [SIMD2<Double>] = []
            for case let point as MyPoint in roi.points {
                pixels.append(pixel(point.point))
            }
            return map.lands(pixels, inWidth: width, height: height)
        default:
            return map.shown.keepsAxes(of: map.kept)
        }
    }

    /// Puts the ROI's geometry on the image shown. With the same axes it
    /// moves and scales, as the ROIs a view keeps on screen do. On an image
    /// turned inside the plane or seen from behind, each point goes through
    /// its place in the patient; a rectangle and an oval become the polygon
    /// of their outline, as when they are rotated.
    private static func place(_ roi: ROI, by map: PlaneReprojection) {
        let origin = NSPoint(x: map.shownGrid.origin.x, y: map.shownGrid.origin.y)

        if map.shown.keepsAxes(of: map.kept) {
            let lean = map.shown.inPlaneShift(of: map.kept), kept = map.keptGrid.origin
            roi.moveImageOrigin(by: NSPoint(x: kept.x - roi.imageOrigin.x + lean.x, y: kept.y - roi.imageOrigin.y + lean.y))
            roi.setOriginAndSpacing(Float(map.shownGrid.spacing.x), Float(map.shownGrid.spacing.y), origin, false, false)
            return
        }

        func landed(_ point: NSPoint) -> NSPoint {
            let spot = map.pixel(pixel(point))
            return NSPoint(x: spot.x, y: spot.y)
        }

        if roi.type == .tText || roi.type == .t2DPoint {
            var rect = roi.rect
            rect.origin = landed(rect.origin)
            rect.size.width *= CGFloat(map.keptGrid.spacing.x / map.shownGrid.spacing.x)
            rect.size.height *= CGFloat(map.keptGrid.spacing.y / map.shownGrid.spacing.y)
            roi.rect = rect
        } else {
            if roi.type == .tROI || roi.type == .tOval {
                let outline = roi.points
                if roi.type == .tROI { roi.isSpline = false }
                roi.type = .tCPolygon
                roi.points = outline
            }
            for case let point as MyPoint in roi.points {
                point.point = landed(point.point)
            }
        }
        roi.imageOrigin = origin
        roi.pixelSpacingX = map.shownGrid.spacing.x
        roi.pixelSpacingY = map.shownGrid.spacing.y
    }

    /// A lock keeps the user's hand off a ROI, and a locked ROI does not
    /// move: the plane's own move is not an edit, so the lock is lifted for
    /// it. A hidden ROI answers locked whatever its lock, which stays as it is.
    /// So does the mark of a point of the series, whose lock is that point's:
    /// put back on the mark, it would lock for good a point that is only hidden.
    private static func unlocked(_ roi: ROI, _ body: () -> Void) {
        let locked = roi.parent == nil && !roi.hidden && roi.locked
        if locked { roi.locked = false }
        body()
        if locked { roi.locked = true }
    }
}
