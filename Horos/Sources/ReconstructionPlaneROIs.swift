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

/// The ROIs of a plane of the 3D MPR or of the curved MPR that are not on the
/// screen: a ROI is drawn on one plane, so the view takes it out of its list
/// when its plane moves, and it used to be gone for good. The view now hands
/// it over here with the plane it was on, and gets it back when the plane
/// returns: parallel, and within half the thickness of the slab on screen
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

    private typealias Entry = PlaneMeasurementShelf<ROI, Volume>.Entry

    private var shelf = PlaneMeasurementShelf<ROI, Volume>()

    /// A ROI on screen that came back, and the plane it came back from: the
    /// one it is kept with again, so that it stays where it was first drawn.
    private struct Returned {
        weak var roi: ROI?
        let plane: PlaneInPatient
    }

    private var returned: [Returned] = []

    /// Made anywhere, so that a view keeps one from its declaration.
    nonisolated init() {}

    /// The plane of `view` moved: its ROIs leave its list, all but the
    /// mirrored points, and are kept with the plane they were on. `cosines`
    /// are that plane's 9, as the view keeps them, and `pix` still has its
    /// origin and thickness: the origin, in mm, places the plane.
    ///
    /// A ROI leaves unselected, and the one being drawn stops being the view's
    /// current one: no press goes on editing a ROI that is not on screen. An
    /// unfinished ROI, one without a pixel size and any ROI of a plane that
    /// cannot be placed are dropped, as every ROI was.
    func keep(from view: DCMView, pix: DCMPix?, cosines: [Float], volume: Volume) {
        letGo(shelf.show(volume))
        guard let list = view.curRoiList else { return }
        let plane = Self.plane(cosines: cosines, pix: pix)

        // Held until the end: the last reference of a ROI posts its removal,
        // and what observes it must find the list and the shelf whole.
        var leaving: [ROI] = []
        for index in stride(from: list.count - 1, through: 0, by: -1) {
            let roi = list.object(at: index) as? ROI
            if roi?.type == .t2DPoint { continue }
            if let roi { leaving.append(roi) }
            list.removeObject(at: index)
        }

        for roi in leaving.reversed() {
            if view.horos_curROI === roi {
                view.horos_curROI = nil
                view.horos_drawingROI = false
            }
            roi.roImode = ROI_sleep
            guard let plane, Self.pixelGrid(of: roi) != nil, roi.valid() else { continue }
            letGo(shelf.forget { $0 === roi })
            shelf.keep(roi, on: plane, firstOn: returned.first { $0.roi === roi }?.plane)
        }
        // Every ROI that had come back has left again, or is gone.
        returned.removeAll()
    }

    /// `view` shows a plane: the ROIs kept for it come back to its list, each
    /// where it is in the patient, asleep, with its statistics to compute
    /// again on the pixels now under it. `cosines` and `pix` are
    /// the plane's on screen.
    ///
    /// A ROI that would land outside the image stays kept until the image
    /// reaches it: a ROI off the image is not moved with the image afterwards.
    func restore(to view: DCMView, pix: DCMPix?, cosines: [Float], volume: Volume) {
        letGo(shelf.show(volume))
        guard !shelf.isEmpty, let list = view.curRoiList, let pix,
              let shown = Self.plane(cosines: cosines, pix: pix),
              let image = Self.pixelGrid(of: pix) else { return }

        // What was put back on the screen by other means, as after an export,
        // is not kept any more.
        letGo(shelf.forget { list.indexOfObjectIdentical(to: $0) != NSNotFound })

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
            returned.append(Returned(roi: roi, plane: entry.plane))
        }
        if !returning.isEmpty {
            view.needsDisplay = true
        }
    }

    /// Nothing is kept any more: the window closes, or the ROIs of the view
    /// are all deleted.
    func removeAll() {
        returned.removeAll()
        letGo(shelf.removeAll())
    }

    /// What left the shelf is released here, once the shelf is whole again.
    private func letGo(_ entries: [Entry]) {}

    // MARK: - Geometry

    private static func plane(cosines: [Float], pix: DCMPix?) -> PlaneInPatient? {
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
        guard let drawn = pixelGrid(of: roi) else { return nil }
        return PlaneReprojection(from: kept, grid: drawn, to: shown, grid: image)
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
            let lean = map.shown.inPlaneShift(of: map.kept)
            roi.imageOrigin = NSPoint(x: Double(roi.imageOrigin.x) + lean.x, y: Double(roi.imageOrigin.y) + lean.y)
            roi.setOriginAndSpacing(Float(map.shownGrid.spacing.x), Float(map.shownGrid.spacing.y), origin, false, false)
            return
        }

        func landed(_ point: NSPoint) -> NSPoint {
            let spot = map.pixel(pixel(point))
            return NSPoint(x: spot.x, y: spot.y)
        }

        if roi.type == .tText {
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
    private static func unlocked(_ roi: ROI, _ body: () -> Void) {
        let locked = !roi.hidden && roi.locked
        if locked { roi.locked = false }
        body()
        if locked { roi.locked = true }
    }
}
