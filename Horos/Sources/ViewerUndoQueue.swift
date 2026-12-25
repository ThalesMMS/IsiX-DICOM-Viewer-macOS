/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit
import IsiXPreferences
import IsiXROI

// The ROI undo and redo of the 2D viewer: a state is a copy of every ROI of
// every image and time point, kept in the viewer's undo and redo queues
// (their mutable arrays, which the series load empties); the size rule of the
// queue (UndoQueueSize, DontUseUndoQueueForROIs) is ROIUndoQueuePolicy's
// (IsiXROI).

/// A state of the ROIs of a viewer: for each time point, the copies of the
/// ROIs of each of its images. A ROI listed on several images or time points
/// (a volume length, by its identifier, a ROI shown on every image or one
/// propagated as aliases) is one copy in all those lists, so that it stays
/// one ROI after an undo or a redo. -prepareObjectForUndo:
/// answers it; Objective-C reads it as it read the former {type, rois}
/// dictionary, by key or by subscript.
@MainActor final class ViewerUndoState: NSObject {
    /// The kind of state, "roi".
    @objc(type) let kind: String
    @objc private(set) var rois: [[[ROI]]]
    /// When it was taken, in seconds since the Mac started.
    let recorded = ProcessInfo.processInfo.systemUptime
    /// A guided copy also changes the local finding journal. Its inverse
    /// travels with this snapshot in both directions, never as another step.
    var restoreAssociations: ((Bool) -> Void)?
    var isUndo = true

    init(kind: String, rois: [[[ROI]]]) {
        self.kind = kind
        self.rois = rois
        super.init()
    }

    /// The slices of time point `movie` moved among themselves, the one at `i`
    /// to `places[i]`: each keeps its ROIs. Answers them, slice by slice, but
    /// for those an earlier time point has too, which moved with it.
    func moveSlices(of movie: Int, to places: [Int]) -> [[ROI]] {
        guard rois.indices.contains(movie), rois[movie].count == places.count else { return [] }
        let before = rois[movie]
        for (slice, place) in places.enumerated() { rois[movie][place] = before[slice] }
        let earlier = Set(rois[..<movie].joined().joined().map { ObjectIdentifier($0) })
        return rois[movie].map { $0.filter { !earlier.contains(ObjectIdentifier($0)) } }
    }

    /// `state[@"type"]` and `state[@"rois"]`; nil for another key.
    @objc(objectForKeyedSubscript:)
    func object(forKeyedSubscript key: String?) -> Any? {
        switch key {
        case "type": return kind
        case "rois": return rois
        default: return nil
        }
    }
}

/// A reversible operation on the volume shares the order of edits with
/// the ROI snapshots without copying or replacing any of the viewer's ROIs.
@MainActor protocol ViewerPixelEdit: AnyObject {
    func apply(in viewer: ViewerController, undo: Bool) -> Bool
}

/// The undo and redo of a viewer's ROIs and volume edits.
@MainActor enum ViewerUndoQueue {
    /// The queue a step takes its state from.
    enum Direction {
        case undo, redo
    }

    /// The size rule of the queue, from the preferences.
    static func policy(of viewer: ViewerController) -> ROIUndoQueuePolicy {
        policy(in: viewer.sessionGraph.preferences)
    }

    static func policy(in preferences: any PreferenceStore) -> ROIUndoQueuePolicy {
        ROIUndoQueuePolicy(size: preferences[ReconstructionPreferences.undoQueueSize],
                           recordsROIs: !preferences[ReconstructionPreferences.doesNotUseUndoQueueForROIs])
    }

    /// The current state of the ROIs of `viewer` for the `kind` of state
    /// ("roi"); nil for another kind, or when a copy raised.
    static func state(of viewer: ViewerController, kind: String?) -> ViewerUndoState? {
        guard kind == "roi" else { return nil }
        var state: ViewerUndoState? = nil
        if let exception = HorosObjCException.caught({
            var movies: [[[ROI]]] = []
            var sharedCopies: [ObjectIdentifier: ROI] = [:]
            for movie in 0..<Int(viewer.horos_maxMovieIndex) {
                var volumeCopies: [String: ROI] = [:]
                let slices = ViewerROISlices(viewer, movie: movie)
                var images: [[ROI]] = []
                for index in 0..<(slices?.count ?? 0) {
                    var copies: [ROI] = []
                    for roi in slices?.rois(at: index) ?? [] {
                        // A copy that comes back nil raises, as adding it to the list did:
                        // the state is not taken.
                        guard let duplicate = copy(of: roi, volumes: &volumeCopies, shared: &sharedCopies) else {
                            return viewerRaiseNilInsertion()
                        }
                        // Reinstating a snapshot restores the original ROI.
                        // A normal copy/paste still gets a fresh identity.
                        duplicate.persistentID = roi.persistentID
                        duplicate.isUnlistedCopy = true
                        copies.append(duplicate)
                    }
                    images.append(copies)
                }
                movies.append(images)
            }
            state = ViewerUndoState(kind: "roi", rois: movies)
        }) {
            _N2LogExceptionImpl(exception, false, "-[ViewerController prepareObjectForUndo:]")
        }
        return state
    }

    /// The copy of `roi` in a state: one per volume identifier in each time
    /// point, and one per ROI, shared by every list that holds it.
    private static func copy(of roi: ROI, volumes: inout [String: ROI], shared: inout [ObjectIdentifier: ROI]) -> ROI? {
        if let identifier = (roi as? HorosVolumeLengthROI)?.volumeIdentifier, !identifier.isEmpty {
            if let copy = volumes[identifier] { return copy }
            let copy = roi.undoCopy()
            volumes[identifier] = copy
            return copy
        }
        if let copy = shared[ObjectIdentifier(roi)] { return copy }
        let copy = roi.undoCopy()
        shared[ObjectIdentifier(roi)] = copy
        return copy
    }

    /// Records the current state of the `kind` ("roi") in the undo queue, as
    /// the preferences allow, the oldest state going beyond the size.
    static func record(_ kind: String?, in viewer: ViewerController) {
        let policy = policy(of: viewer)
        guard policy.isEnabled else { return }

        if policy.recordsROIs, let undoQueue = viewer.horos_undoQueue {
            viewerArrayAdd(viewer.prepareObject(forUndo: kind), to: undoQueue)
        }

        if let undoQueue = viewer.horos_undoQueue, policy.dropsOldest(count: undoQueue.count) {
            undoQueue.removeObject(at: 0)
        }
    }

    // MARK: The step of a gesture

    /// The gesture under way in a viewer, or its last one, and the step it recorded.
    private final class Gesture {
        var rule = ROIUndoGesture()
        weak var step: ViewerUndoState?
    }

    /// Under it a viewer keeps its gesture.
    private static var gestureKey: UInt8 = 0

    private static func gesture(of viewer: ViewerController) -> Gesture {
        if let gesture = objc_getAssociatedObject(viewer, &gestureKey) as? Gesture { return gesture }
        let gesture = Gesture()
        objc_setAssociatedObject(viewer, &gestureKey, gesture, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return gesture
    }

    /// A press of the mouse that may edit the ROIs, or the Delete key, begins,
    /// with `roi` still being drawn since earlier clicks, if any. Its step goes
    /// in the queue now, for what looks at the last one during it, and pushes
    /// out the oldest only when it stays (-gestureEnded).
    static func gestureBegan(in viewer: ViewerController, drawing roi: ROI?) {
        // One whose release never came ends here.
        gestureEnded(in: viewer, drawing: roi)
        let policy = policy(of: viewer)
        guard policy.isEnabled, policy.recordsROIs, let queue = viewer.horos_undoQueue else { return }
        let gesture = gesture(of: viewer)
        let last = gesture.step.map { queue.lastObject as AnyObject? === $0 } ?? false
        guard gesture.rule.begins(drawing: roi.map(ObjectIdentifier.init), stepIsLast: last, signature: { signature(of: viewer) }) else { return }
        let step = viewer.prepareObject(forUndo: "roi") as? ViewerUndoState
        if let step { queue.add(step) }
        gesture.step = step
    }

    /// The gesture ends, with `roi` going on being drawn, if any: its step
    /// stays only if the ROIs changed. Nothing without a gesture.
    static func gestureEnded(in viewer: ViewerController, drawing roi: ROI?) {
        guard let queue = viewer.horos_undoQueue else { return }
        let gesture = gesture(of: viewer)
        guard gesture.rule.isOpen else { return }
        let stays = gesture.rule.ends(drawing: roi.map(ObjectIdentifier.init), signature: signature(of: viewer))
        guard let step = gesture.step else { return }
        if stays {
            let policy = policy(of: viewer)
            while policy.isEnabled, policy.dropsOldest(count: queue.count) { queue.removeObject(at: 0) }
        } else {
            queue.removeObject(identicalTo: step)
        }
    }

    /// Whether a gesture is under way whose step, the ROIs as they were before
    /// it, is the last of the queue: undoing it also gives back what else
    /// changes them meanwhile, as a plugin does in answer to the gesture.
    static func gestureHoldsLastStep(in viewer: ViewerController) -> Bool {
        let gesture = gesture(of: viewer)
        guard gesture.rule.isOpen, let step = gesture.step else { return false }
        return viewer.horos_undoQueue?.lastObject as AnyObject? === step
    }

    static func recordPixels(_ edit: any ViewerPixelEdit, in viewer: ViewerController) {
        viewer.horos_redoQueue?.removeAllObjects()
        let policy = policy(of: viewer)
        guard policy.isEnabled, let queue = viewer.horos_undoQueue else { return }
        stamp(edit)
        queue.add(edit)
        if policy.dropsOldest(count: queue.count) { queue.removeObject(at: 0) }
    }

    static func discardPixels(in viewer: ViewerController) {
        for queue in [viewer.horos_undoQueue, viewer.horos_redoQueue].compactMap({ $0 }) {
            for i in (0..<queue.count).reversed() where queue.object(at: i) is any ViewerPixelEdit {
                queue.removeObject(at: i)
            }
        }
    }

    /// Undoes or redoes one step: the current state goes to the other queue
    /// and the last state of this one is restored; a beep with none.
    ///
    /// What was undone can be done again only while the ROIs are as the last
    /// step left them. A ROI drawn or changed since starts another course:
    /// the states left to redo are of the one given up, and restoring one
    /// would put back what was undone in place of the new edit. They go, and
    /// Redo has nothing to do. A command that changed nothing may record a
    /// state as an edit does, so the queue is not emptied when a state is
    /// recorded: the ROIs themselves are compared.
    static func step(_ direction: Direction, in viewer: ViewerController) {
        gestureEnded(in: viewer, drawing: nil) // With the button still down.
        if !ROIUndoQueuePolicy.redoStillApplies(lastStep: lastStepSignature(of: viewer), now: signature(of: viewer)) {
            viewer.horos_redoQueue?.removeAllObjects()
        }
        let from = direction == .undo ? viewer.horos_undoQueue : viewer.horos_redoQueue
        let to = direction == .undo ? viewer.horos_redoQueue : viewer.horos_undoQueue
        guard let from, from.count != 0 else {
            NSSound.beep()
            return
        }
        if let edit = from.lastObject as? any ViewerPixelEdit {
            guard edit.apply(in: viewer, undo: direction == .undo) else {
                from.removeLastObject()
                NSSound.beep()
                return
            }
            from.removeLastObject()
            stamp(edit)
            to?.add(edit)
        } else {
            let state = viewer.prepareObject(forUndo: (from.lastObject as? ViewerUndoState)?.kind)
            if let inverse = state as? ViewerUndoState, let entry = from.lastObject as? ViewerUndoState {
                inverse.restoreAssociations = entry.restoreAssociations
                inverse.isUndo = !entry.isUndo
            }
            if let to { viewerArrayAdd(state, to: to) }
            viewer.executeUndo(from)
        }
        objc_setAssociatedObject(viewer, &lastStepKey, signature(of: viewer), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Under it an edit of the pixels keeps when it went in a queue, as a state of the ROIs does.
    private static var recordedKey: UInt8 = 0

    private static func stamp(_ edit: any ViewerPixelEdit) {
        objc_setAssociatedObject(edit, &recordedKey, ProcessInfo.processInfo.systemUptime, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// When the step that `direction` takes next was recorded, in seconds since
    /// the Mac started, for a window that has steps of its own beside these; nil
    /// when there is none.
    static func lastRecorded(_ direction: Direction, in viewer: ViewerController) -> TimeInterval? {
        if direction == .redo, !ROIUndoQueuePolicy.redoStillApplies(lastStep: lastStepSignature(of: viewer), now: signature(of: viewer)) { return nil }
        let last = (direction == .undo ? viewer.horos_undoQueue : viewer.horos_redoQueue)?.lastObject
        if let edit = last as? any ViewerPixelEdit { return objc_getAssociatedObject(edit, &recordedKey) as? TimeInterval ?? 0 }
        return (last as? ViewerUndoState)?.recorded
    }

    // MARK: Slices moved among themselves

    /// Runs `move`, which reverses or sorts the slices of `viewer` with their
    /// ROIs and calls -slicesMoved for each time point. No ROI is edited by
    /// it: what could be done again before still can.
    static func keepingRedo(in viewer: ViewerController, while move: () -> Void) {
        let redoes = (viewer.horos_redoQueue?.count ?? 0) != 0
            && ROIUndoQueuePolicy.redoStillApplies(lastStep: lastStepSignature(of: viewer), now: signature(of: viewer))
        move()
        if redoes { objc_setAssociatedObject(viewer, &lastStepKey, signature(of: viewer), .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// The slices of time point `movie` moved, the one at `i` to `places[i]`.
    /// A state has its ROIs by the position of their slice: left as they were,
    /// an undo would put each ROI on the slice that took the place of its own.
    /// `follow` gets the ROIs of each state, by slice, once they moved too.
    static func slicesMoved(in viewer: ViewerController, movie: Int, to places: [Int], follow: ([[ROI]]) -> Void) {
        for queue in [viewer.horos_undoQueue, viewer.horos_redoQueue].compactMap({ $0 }) {
            for case let state as ViewerUndoState in queue { follow(state.moveSlices(of: movie, to: places)) }
        }
    }

    /// The slices of time point `movie` got another place in the patient: the
    /// notes of a measure between them lose its millimetres, and so do those of
    /// the states, which an undo would put back. What could be done again still can.
    static func expireMeasures(ofMovie movie: Int, in viewer: ViewerController) {
        keepingRedo(in: viewer) {
            for roi in (ViewerROISlices(viewer, movie: movie)?.all ?? []).joined() { ViewerIntersliceMeasure.expire(roi) }
            for queue in [viewer.horos_undoQueue, viewer.horos_redoQueue].compactMap({ $0 }) {
                for case let state as ViewerUndoState in queue where state.rois.indices.contains(movie) {
                    for roi in state.rois[movie].joined() { ViewerIntersliceMeasure.expire(roi) }
                }
            }
        }
    }

    // MARK: Telling one state of the ROIs from another

    /// Under it a viewer keeps the signature of its ROIs after its last undo or redo.
    private static var lastStepKey: UInt8 = 0

    private static func lastStepSignature(of viewer: ViewerController) -> Int? {
        objc_getAssociatedObject(viewer, &lastStepKey) as? Int
    }

    /// What tells one state of the ROIs of `viewer` from another: for each
    /// time point and image, what each ROI says of itself (-editSignature), in
    /// any order. One listed on several images is asked once.
    static func signature(of viewer: ViewerController) -> Int {
        var images: [[Int]] = []
        var known: [ObjectIdentifier: Int] = [:]
        for movie in 0..<Int(viewer.horos_maxMovieIndex) {
            guard let slices = ViewerROISlices(viewer, movie: movie) else { continue }
            for index in 0..<slices.count {
                images.append(slices.rois(at: index).map { roi in
                    let id = ObjectIdentifier(roi)
                    let signature = known[id] ?? roi.editSignature
                    known[id] = signature
                    return signature
                })
            }
        }
        return ROIUndoQueuePolicy.signature(ofImages: images)
    }

    /// The versioned plugin host, the calcium scoring window, which keeps the
    /// ROIs it sums, and the propagation of ROIs between series receive one
    /// batch with the known viewer, the ROIs, none when the state has none, and
    /// when the state was recorded.
    /// Legacy observers still receive the original per-ROI notifications.
    static let restoredROIs = Notification.Name("IsiXRestoredROIs")
    private(set) static var announcingRestoredROI: ROI?

    private static func announceRestored(_ roi: ROI) {
        let previous = announcingRestoredROI
        announcingRestoredROI = roi
        defer { announcingRestoredROI = previous }
        ViewerROIEdits.post(.OsirixROIChange, roi)
    }

    /// The viewer whose ROIs an undo or a redo is putting back.
    private(set) static weak var restoring: ViewerController?

    /// Puts back the ROIs of `last` (a state of the queue) in every image and
    /// time point, each announced, after ending any edit in the view; false,
    /// with nothing changed, for something else.
    static func restore(_ last: Any?, in viewer: ViewerController) -> Bool {
        let outer = restoring
        restoring = viewer
        defer { restoring = outer }
        viewer.horos_imageView?.cancelLengthPlacement()
        viewer.horos_imageView?.stopROIEditing()

        guard let state = last as? ViewerUndoState, state.kind == "roi" else { return false }
        let movies = 0..<Int(viewer.horos_maxMovieIndex)

        for movie in movies {
            guard let slices = ViewerROISlices(viewer, movie: movie) else { continue }
            for index in 0..<slices.count {
                guard let list = slices.list(at: index) else { continue }
                for roi in list {
                    ViewerROIEdits.post(.OsirixRemoveROI, roi)
                }
                ROI.releasingAnnounced { list.removeAllObjects() }
            }
        }

        var restored: [ROI] = []
        var placed: Set<ObjectIdentifier> = []
        let shown = (movie: Int(viewer.horos_curMovieIndex), image: Int(viewer.horos_imageView?.curImage ?? 0))
        for movie in movies {
            guard let slices = ViewerROISlices(viewer, movie: movie) else { continue }
            let saved = movie < state.rois.count ? state.rois[movie] : []
            let images = viewer.horos_pixList(at: movie)
            for index in 0..<slices.count {
                guard let list = slices.list(at: index) else { continue }
                let rois = index < saved.count ? saved[index] : []
                list.addObjects(from: rois)
                for roi in rois {
                    roi.isUnlistedCopy = false
                    // Snapshots do not retain image buffers. Restore each
                    // planar ROI on its own slice, even when another is shown,
                    // with the scale the slice has now: the snapshot has the
                    // one of before a calibration, which only drawing the ROI
                    // would correct. Its points, in pixels, do not move.
                    // One listed on several images stays on the one shown,
                    // or on the first of them.
                    let isFirst = placed.insert(ObjectIdentifier(roi)).inserted
                    var isRescaled = false
                    if isFirst || roi.isAliased || (movie, index) == shown, !(roi is HorosVolumeLengthROI), let images, index < images.count {
                        let pix = images.object(at: index) as? DCMPix
                        if !roi.isAliased { roi.pix = pix }
                        if let pix {
                            // As Floats, which a ROI is made and archived with.
                            isRescaled = Float(roi.pixelSpacingX) != Float(pix.pixelSpacingX) || Float(roi.pixelSpacingY) != Float(pix.pixelSpacingY)
                            roi.pixelSpacingX = pix.pixelSpacingX
                            roi.pixelSpacingY = pix.pixelSpacingY
                        }
                    }
                    viewer.horos_imageView?.roiSet(roi)
                    // The note of a measure recorded before the calibration has the former millimetres.
                    if isRescaled { ViewerIntersliceMeasure.expire(roi) }
                    announceRestored(roi)
                    restored.append(roi)
                }
            }
        }

        for movie in movies {
            for roi in viewer.volumeLengthROIs(forMovieIndex: movie) ?? [] {
                viewer.register(roi, movieIndex: movie, anchor: nil)
                viewer.attach(roi, movieIndex: movie)
            }
        }
        if let view = viewer.horos_imageView {
            view.setIndex(view.curImage)
        }

        postViewerNotification(restoredROIs, viewer, ["rois": restored, "recorded": state.recorded])
        state.restoreAssociations?(state.isUndo)
        NSLog("roi undo")
        return true
    }
}
