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
import IsiXPreferences
import IsiXROI

/// A window of three planes, the 3D MPR or the curved MPR, that undoes the
/// deletion of ROIs in the queue of its cameras.
@MainActor protocol ReconstructionROIDeletionWindow: AnyObject {
    var roiDeletions: ReconstructionROIDeletions { get }
    var originalPix: DCMPix! { get }
    var curMovieIndex: Int32 { get }
    func viewer() -> ViewerController!
    func pushUndoEntry(_ entry: Any?)
    /// The planes mark again the points of the series that lie in them.
    func showSeriesPoints()
}

extension MPRController: ReconstructionROIDeletionWindow {}
extension CPRController: ReconstructionROIDeletionWindow {}

/// A view that keeps the ROIs of the planes it does not show.
@MainActor protocol ReconstructionROIPlane: DCMView {
    var planeROIs: ReconstructionPlaneROIs { get }
    /// The plane on screen, which the ROIs of the view's list are on.
    var shownPlane: PlaneInPatient? { get }
    /// `roi` left the list, and is to be kept with `shownPlane`.
    func leftScreen(_ roi: ROI)
    /// The ROIs kept for the plane on screen come back to it.
    func showKeptROIs(of volume: ReconstructionPlaneROIs.Volume)
}

extension ReconstructionROIPlane {
    func leftScreen(_ roi: ROI) {}

    fileprivate func showKept(on pix: DCMPix?, of volume: ReconstructionPlaneROIs.Volume) {
        guard let pix else { return }
        var cosines = [Float](repeating: 0, count: 9)
        pix.orientation(&cosines)
        planeROIs.restore(to: self, pix: pix, cosines: cosines, volume: volume)
    }

    fileprivate func planeShown(by pix: DCMPix?) -> PlaneInPatient? {
        var cosines = [Float](repeating: 0, count: 9)
        pix?.orientation(&cosines)
        return ReconstructionPlaneROIs.plane(cosines: cosines, pix: pix)
    }
}

extension MPRDCMView: ReconstructionROIPlane {
    var shownPlane: PlaneInPatient? { planeShown(by: pix) }
    func showKeptROIs(of volume: ReconstructionPlaneROIs.Volume) { showKept(on: pix, of: volume) }
}

extension CPRMPRDCMView: ReconstructionROIPlane {
    var shownPlane: PlaneInPatient? { planeShown(by: pix) }
    func showKeptROIs(of volume: ReconstructionPlaneROIs.Volume) { showKept(on: pix, of: volume) }
}

/// One deletion of ROIs in a view of such a window, an entry of its undo queue
/// beside those of the cameras: without one, the undo of a deletion undid the
/// last move of the planes, and the plane with the ROI left the screen. A ROI
/// comes back as it was to the plane it was on, or waits for it; the point of
/// the series that a mark is of comes back to the 2D viewer, on its image.
@MainActor final class ReconstructionROIDeletion {

    /// A ROI of a view and where it is: on a plane, or on the picture of the
    /// curved view, which has none.
    fileprivate struct Mark {
        weak var view: DCMView?
        let roi: ROI
        let kept: ReconstructionPlaneROIs.Entry?
        let picture: DCMPix?
        /// It was in the list of the view, not among those that wait for their plane.
        let isOnScreen: Bool
    }

    /// A point of the series and its image.
    fileprivate struct Point {
        let roi: ROI
        weak var image: DCMPix?
    }

    private let volume: ReconstructionPlaneROIs.Volume
    private var marks: [Mark]
    private var points: [Point]

    fileprivate init?(_ marks: [Mark], _ points: [Point], in volume: ReconstructionPlaneROIs.Volume) {
        if marks.isEmpty && points.isEmpty { return nil }
        (self.marks, self.points, self.volume) = (marks, points, volume)
        self.hold()
    }

    /// What the entry holds is in no list: nothing is said of it when the entry goes.
    private func hold() {
        for roi in marks.map(\.roi) + points.map(\.roi) { roi.isUnlistedCopy = true }
    }

    fileprivate static func volume(of window: any ReconstructionROIDeletionWindow) -> ReconstructionPlaneROIs.Volume {
        return ReconstructionPlaneROIs.Volume(of: window.originalPix, time: Int(window.curMovieIndex))
    }

    // MARK: - Undo and redo

    /// Puts the ROIs back. False when it has nothing to put back any more:
    /// those of the planes are of the time of a 4D series they were drawn on.
    func undo(in window: any ReconstructionROIDeletionWindow) -> Bool {
        let volume = Self.volume(of: window), returning = volume == self.volume ? marks.filter { $0.view != nil } : []
        for mark in returning {
            guard let view = mark.view else { continue }
            mark.roi.isUnlistedCopy = false
            mark.roi.roImode = ROI_sleep
            if let kept = mark.kept {
                (view as? any ReconstructionROIPlane)?.planeROIs.keep(kept, volume: volume)
            } else {
                mark.roi.followPath(from: mark.picture, to: view.curDCM)
                view.roiSet(mark.roi)
                view.curRoiList?.add(mark.roi)
                mark.roi.recompute()
                view.needsDisplay = true
            }
        }
        for view in Self.views(of: returning) { (view as? any ReconstructionROIPlane)?.showKeptROIs(of: volume) }
        for mark in returning {
            guard let view = mark.view, view.curRoiList?.contains(mark.roi) == true else { continue }
            ROIEventEmitter.added(mark.roi, to: view, slice: Int32(view.curImage))
            ROIEventEmitter.changed(mark.roi)
        }

        var hasPoint = false
        if let viewer = window.viewer() {
            for point in points where MPRSourcePoint.putBack(point.roi, on: point.image, of: viewer, phase: self.volume.time) { hasPoint = true }
        }
        if hasPoint { window.showSeriesPoints() }
        return hasPoint || !returning.isEmpty
    }

    /// Takes the ROIs away again, wherever they are now.
    func redo(in window: any ReconstructionROIDeletionWindow) -> Bool {
        let volume = Self.volume(of: window)
        var leaving: [Mark] = []
        for view in volume == self.volume ? Self.views(of: marks) : [] {
            var here = Self.marks(of: view, in: volume)
            for undone in marks where undone.view === view {
                guard let index = Self.index(of: undone, in: here) else { continue }
                let (roi, mark) = here.remove(at: index)
                Self.remove(roi, from: view)
                Self.left(mark)
                leaving.append(mark)
            }
        }
        let undone = points.map(\.roi)
        points = Self.points(of: window.viewer(), phase: self.volume.time).filter { point in undone.contains { $0 === point.roi } }
        if let viewer = window.viewer() { for point in points { MPRSourcePoint.remove(point.roi, from: viewer, phase: self.volume.time) } }
        if !points.isEmpty { window.showSeriesPoints() }
        marks = leaving
        self.hold()
        if !marks.isEmpty { ROIEventEmitter.removedFromList() }
        return !marks.isEmpty || !points.isEmpty
    }

    private static func views(of marks: [Mark]) -> [DCMView] {
        return marks.compactMap(\.view).reduce(into: []) { views, view in
            if !views.contains(where: { $0 === view }) { views.append(view) }
        }
    }

    /// Where the ROI of `mark`, put back, is among `here`, those of its view.
    /// The curved view makes its ROIs anew with each picture, in their order:
    /// there it can be the last of the same kind and name, and that one alone.
    private static func index(of mark: Mark, in here: [(roi: ROI, mark: Mark)]) -> Int? {
        return here.firstIndex { $0.roi === mark.roi }
            ?? (mark.kept == nil ? here.lastIndex { $0.roi.type == mark.roi.type && $0.roi.name == mark.roi.name } : nil)
    }

    private static func remove(_ roi: ROI, from view: DCMView) {
        if view.horos_curROI === roi {
            view.horos_curROI = nil
            view.horos_drawingROI = false
        }
        ROIEventEmitter.willRemove(roi)
        view.curRoiList?.removeObject(identicalTo: roi)
        (view as? any ReconstructionROIPlane)?.planeROIs.remove(roi)
        view.needsDisplay = true
    }

    /// The ROI of `mark` left its view.
    fileprivate static func left(_ mark: Mark) {
        guard mark.isOnScreen else { return }
        (mark.view as? any ReconstructionROIPlane)?.leftScreen(mark.roi)
    }

    // MARK: - The ROIs as they are

    /// The ROIs of `view`, each with what brings it back. One being edited, as
    /// one just drawn or clicked, is copied: Delete takes its points away
    /// before the ROI. The marks of the points of the series are not here.
    fileprivate static func marks(of view: DCMView, in volume: ReconstructionPlaneROIs.Volume) -> [(roi: ROI, mark: Mark)] {
        let shown = (view.curRoiList ?? []).compactMap { $0 as? ROI }.filter { $0.type != .t2DPoint }
        func kept(_ roi: ROI) -> ROI? {
            return roi.roImode == ROI_drawing || roi.roImode == ROI_selectedModify ? ReconstructionROIUndo.copy(of: roi) : roi
        }
        guard let plane = view as? any ReconstructionROIPlane else {
            return shown.filter { $0.valid() }.compactMap { roi in
                kept(roi).map { (roi, Mark(view: view, roi: $0, kept: nil, picture: view.curDCM, isOnScreen: true)) }
            }
        }
        var originals: [ObjectIdentifier: ROI] = [:]
        let entries = plane.planeROIs.state(of: shown, on: plane.shownPlane, volume: volume) { roi in
            let item = kept(roi)
            if let item { originals[ObjectIdentifier(item)] = roi }
            return item
        }
        return (entries ?? []).compactMap { entry in
            originals[ObjectIdentifier(entry.item)].map { roi in
                (roi, Mark(view: view, roi: entry.item, kept: entry, picture: nil, isOnScreen: shown.contains { $0 === roi }))
            }
        }
    }

    /// The points of time point `phase` of `viewer`, as the planes mark them.
    fileprivate static func points(of viewer: ViewerController?, phase: Int) -> [Point] {
        guard let viewer else { return [] }
        let movie = ROIPropagationPlan.movieIndex(phase, movieCount: Int(viewer.horos_maxMovieIndex))
        guard let images = viewer.horos_pixList(at: movie) as? [DCMPix], let slices = ViewerROISlices(viewer, movie: movie) else { return [] }
        return zip(images, slices.all).flatMap { image, rois in rois.filter { $0.type == .t2DPoint }.map { Point(roi: $0, image: image) } }
    }
}

/// Notes what a deletion under way in a window takes away.
@MainActor final class ReconstructionROIDeletions {

    /// The ROIs of a view and the points of the series before it.
    private struct Before {
        weak var view: DCMView?
        let volume: ReconstructionPlaneROIs.Volume
        let marks: [(roi: ROI, mark: ReconstructionROIDeletion.Mark)]
        let points: [ReconstructionROIDeletion.Point]
    }

    private var before: Before?

    /// Made anywhere, so that a window keeps one from its declaration.
    nonisolated init() {}

    /// A gesture that may delete ROIs of `view`, as the Delete key and Cut do,
    /// begins; nothing in another kind of window.
    static func began(on view: DCMView) {
        guard let window = view.windowController() as? any ReconstructionROIDeletionWindow else { return }
        window.roiDeletions.begin(view, in: window)
    }

    /// It ends: an entry goes on the undo queue if a ROI went.
    static func ended(on view: DCMView) {
        guard let window = view.windowController() as? any ReconstructionROIDeletionWindow else { return }
        _ = window.roiDeletions.end(in: window)
    }

    /// `edit` deletes ROIs of `view`, and tells of none.
    func recording(on view: DCMView, in window: any ReconstructionROIDeletionWindow, _ edit: () -> Void) {
        self.begin(view, in: window)
        edit()
        // The entry holds the ROIs, whose release told of them.
        let gone = self.end(in: window)
        for roi in gone { ROIEventEmitter.willRemove(roi) }
        if !gone.isEmpty { ROIEventEmitter.removedFromList() }
    }

    private func begin(_ view: DCMView, in window: any ReconstructionROIDeletionWindow) {
        before = nil
        let policy = ViewerUndoQueue.policy(in: PreferencesSource.process.preferences)
        guard policy.isEnabled, policy.recordsROIs else { return }
        let volume = ReconstructionROIDeletion.volume(of: window)
        before = Before(view: view, volume: volume, marks: ReconstructionROIDeletion.marks(of: view, in: volume),
                        points: ReconstructionROIDeletion.points(of: window.viewer(), phase: volume.time))
    }

    /// The ROIs of the view that went and that the entry itself holds.
    private func end(in window: any ReconstructionROIDeletionWindow) -> [ROI] {
        guard let before, let view = before.view else { return [] }
        self.before = nil
        guard before.volume == ReconstructionROIDeletion.volume(of: window) else { return [] }
        let left = (view.curRoiList ?? []).compactMap { $0 as? ROI } + ((view as? any ReconstructionROIPlane)?.planeROIs.waiting ?? [])
        let staying = Set(left.map { ObjectIdentifier($0) })
        // The curved view whose picture came during the gesture has made its ROIs anew: none of them was deleted.
        let gone = before.marks.filter { !staying.contains(ObjectIdentifier($0.roi)) && ($0.mark.kept != nil || $0.mark.picture === view.curDCM) }
        let pointsLeft = Set(ReconstructionROIDeletion.points(of: window.viewer(), phase: before.volume.time).map { ObjectIdentifier($0.roi) })
        for (_, mark) in gone { ReconstructionROIDeletion.left(mark) }
        guard let deletion = ReconstructionROIDeletion(gone.map(\.mark), before.points.filter { !pointsLeft.contains(ObjectIdentifier($0.roi)) },
                                                       in: before.volume) else { return [] }
        window.pushUndoEntry(deletion)
        return gone.filter { $0.roi === $0.mark.roi }.map(\.roi)
    }
}
