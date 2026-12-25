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
import IsiXPreferences
import IsiXROI

/// A window of the orthogonal MPR, whose rows of three views keep the ROIs
/// drawn on their reformatted planes.
@MainActor protocol ReconstructionROIWindow: AnyObject {
    /// The 2D viewer whose ROIs the original view of `row` edits; nil when
    /// these stay in the window too.
    func viewerOfROIs(in row: OrthogonalMPRController) -> ViewerController?
}

extension OrthogonalMPRViewer: ReconstructionROIWindow {
    func viewerOfROIs(in row: OrthogonalMPRController) -> ViewerController? { row.hasOwnROIs ? nil : viewer() }
}

/// The original view of the row of the PET edits the ROIs of the viewer of the
/// PET. What is drawn in the two other rows stays in the window, and an undo in
/// the viewer of the CT would change measures that are not shown here.
extension OrthogonalMPRPETCTViewer: ReconstructionROIWindow {
    func viewerOfROIs(in row: OrthogonalMPRController) -> ViewerController? {
        row === PETController && !row.hasOwnROIs ? blendingViewerController : nil
    }
}

/// The undo and redo of the ROIs of one row of three views: those the window
/// keeps, on the planes of the reformatted views and on the original one when
/// it has lists of its own, and those of the 2D viewer the original view edits,
/// which stay in that viewer's queue. ROIWindowUndo has the rule of the steps.
@MainActor final class ReconstructionROIUndo {

    /// The ROIs the window keeps, as copies.
    struct State {
        let volume: ReconstructionPlaneROIs.Volume
        /// Those of the two reformatted views.
        let planes: [[ReconstructionPlaneROIs.Entry]]
        /// Those of the original view, by slice.
        let slices: [[ROI]]
    }

    private weak var row: OrthogonalMPRController?
    private var steps = ROIWindowUndo<State>()

    init(of row: OrthogonalMPRController) { self.row = row }

    /// The steps `view` records in; nil for a view of another kind of window.
    static func of(_ view: DCMView) -> ReconstructionROIUndo? {
        guard let row = (view as? OrthogonalMPRView)?.controller(), row.viewer() is any ReconstructionROIWindow else { return nil }
        return row.roiUndo
    }

    // MARK: - Recording

    func gestureBegan(on view: DCMView) { begin(drawing: view.horos_drawingROI ? view.horos_curROI : nil) }

    func gestureEnded(on view: DCMView) { end(drawing: view.horos_drawingROI ? view.horos_curROI : nil) }

    /// -addToUndoQueue: of the window: an edit follows, and says no more. It
    /// ends with what comes next.
    func record(_ kind: String?) {
        guard kind == "roi" else { viewer?.add(toUndoQueue: kind); return }
        begin(drawing: nil)
    }

    /// `edit` changes the ROIs of the window, and those of the viewer with a
    /// step of the viewer's own: they are one step.
    func recording(_ edit: () -> Void) {
        end(drawing: nil)
        beginOwn(drawing: nil)
        edit()
        endOwn(drawing: nil)
    }

    private func begin(drawing roi: ROI?) {
        // One whose release never came ends here.
        end(drawing: roi)
        beginOwn(drawing: roi)
        if let viewer { ViewerUndoQueue.gestureBegan(in: viewer, drawing: roi) }
    }

    private func end(drawing roi: ROI?) {
        if let viewer { ViewerUndoQueue.gestureEnded(in: viewer, drawing: roi) }
        endOwn(drawing: roi)
    }

    private func beginOwn(drawing roi: ROI?) {
        guard policy.isEnabled, policy.recordsROIs else { return }
        steps.gestureBegan(drawing: roi.map { ObjectIdentifier($0) }, at: ProcessInfo.processInfo.systemUptime,
                           signature: { self.signature }, state: { self.state })
    }

    private func endOwn(drawing roi: ROI?) {
        steps.gestureEnded(drawing: roi.map { ObjectIdentifier($0) }, signature: { self.signature },
                           viewerStep: viewer.flatMap { ViewerUndoQueue.lastRecorded(.undo, in: $0) }, policy: policy)
    }

    private var policy: ROIUndoQueuePolicy { ViewerUndoQueue.policy(in: PreferencesSource.process.preferences) }

    private var viewer: ViewerController? {
        row.flatMap { ($0.viewer() as? any ReconstructionROIWindow)?.viewerOfROIs(in: $0) }
    }

    // MARK: - Undo and redo

    /// Undoes or redoes the last edit of the row, in the window, in the viewer
    /// or in both, and shows it; a beep with none.
    func step(_ direction: ViewerUndoQueue.Direction, _ sender: Any?) {
        guard let row else { return }
        end(drawing: nil) // With the button still down.
        // Another time of a 4D series has none of the ROIs of the one before.
        let shown = volume
        steps.discard { $0.volume != shown }

        let side: ROIWindowUndo<State>.Direction = direction == .undo ? .undo : .redo
        let viewer = self.viewer
        let next = steps.next(side, viewerStep: viewer.flatMap { ViewerUndoQueue.lastRecorded(direction, in: $0) })
        if next != .window {
            guard let viewer else { return NSSound.beep() }
            if direction == .undo { viewer.undo(sender) } else { viewer.redo(sender) } // It beeps when it has none.
        }
        if next == .window || next == .both {
            guard let current = state, let state = steps.take(side, current: current, at: ProcessInfo.processInfo.systemUptime) else {
                return NSSound.beep()
            }
            if next == .both, let viewer {
                steps.tieTaken(side, to: ViewerUndoQueue.lastRecorded(direction == .undo ? .redo : .undo, in: viewer))
            }
            putBack(state, in: row)
        }
        row.showListedROIs()
    }

    // MARK: - The ROIs of the window

    private var volume: ReconstructionPlaneROIs.Volume { OrthogonalMPRController.volume(of: row?.originalView()?.pixList()) }

    private var reformattedViews: [OrthogonalMPRView] { [row?.xReslicedView(), row?.yReslicedView()].compactMap { $0 } }

    /// The lists of the original view that are the window's own, by slice.
    private var ownLists: [NSMutableArray] {
        guard let row, row.hasOwnROIs else { return [] }
        return row.ownROILists(for: row.originalView()?.pixList()).compactMap { $0 as? NSMutableArray }
    }

    /// What tells one state of these ROIs from another.
    private var signature: Int {
        let planes = reformattedViews.map { $0.drawnROIs + $0.planeROIs.waiting }
        let slices = ownLists.map { $0.compactMap { $0 as? ROI } }
        return ROIUndoQueuePolicy.signature(ofImages: (planes + slices).map { $0.map { $0.editSignature } })
    }

    /// These ROIs as they are now; nil when one of them could not be put back.
    private var state: State? {
        let volume = self.volume
        let planes = reformattedViews.compactMap { $0.planeROIState(in: volume) }
        guard planes.count == reformattedViews.count else { return nil }
        var slices: [[ROI]] = []
        for list in ownLists {
            let rois = list.compactMap { $0 as? ROI }, copies = rois.compactMap { Self.copy(of: $0) }
            guard copies.count == rois.count else { return nil }
            slices.append(copies)
        }
        return State(volume: volume, planes: planes, slices: slices)
    }

    /// A copy of `roi` for a step, which stands for it once put back and is
    /// told to nobody before.
    static func copy(of roi: ROI) -> ROI? {
        let copy = roi.undoCopy()
        copy?.persistentID = roi.persistentID
        copy?.isUnlistedCopy = true
        return copy
    }

    /// Puts the ROIs of `state` in place of these. Those of a plane that is not
    /// on screen come back with it.
    private func putBack(_ state: State, in row: OrthogonalMPRController) {
        // A view goes on editing no ROI that leaves it.
        for view in reformattedViews + (row.hasOwnROIs ? [row.originalView()].compactMap { $0 } : []) {
            view.horos_curROI = nil
            view.horos_drawingROI = false
        }
        for (view, entries) in zip(reformattedViews, state.planes) { view.putBack(entries, in: state.volume) }
        let images = row.originalView()?.pixList() as? [DCMPix] ?? []
        for (index, (list, rois)) in zip(ownLists, state.slices).enumerated() {
            for roi in list { ViewerROIEdits.post(.OsirixRemoveROI, roi) }
            ROI.releasingAnnounced { list.setArray(rois) }
            let pix = index < images.count ? images[index] : nil
            for roi in rois {
                roi.isUnlistedCopy = false
                roi.pix = pix
                row.originalView()?.roiSet(roi)
            }
        }
    }
}
