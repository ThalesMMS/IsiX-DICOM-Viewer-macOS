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

/// Whether a double click filled a window of the 3D MPR or of the curved MPR
/// with one of its views, and where the dividers go when another brings them
/// all back. Each window has its own: kept once for the app, filling a window
/// took the lines of the planes off every other, and opening one while another
/// was filled left that one without a way back.
@MainActor final class ReconstructionPaneZoom {

    /// The pane of a split view that takes all of it.
    enum Pane { case first, second }

    private struct Divider {
        weak var split: NSSplitView?
        let position: CGFloat

        @MainActor init(_ split: NSSplitView?) {
            self.split = split
            let first = split?.subviews.first?.frame ?? .zero
            position = split?.isVertical == true ? first.maxX : first.maxY
        }

        @MainActor func putBack() { split?.setPosition(position, ofDividerAt: 0) }
    }

    /// The zoom and the pan of a view the fill leaves without a size. A view
    /// scales them by its change of size: down to nothing as it goes, and not
    /// back, for want of a size to compare with, as it returns.
    private struct Framing {
        weak var view: DCMView?
        let scale: Float, origin: NSPoint, width: Int?, height: Int?

        @MainActor init(_ view: DCMView) {
            (self.view, scale, origin) = (view, view.scaleValue, view.origin)
            (width, height) = (view.curDCM?.pwidth, view.curDCM?.pheight)
        }

        /// A picture of another size that came meanwhile has its own.
        @MainActor func putBack() {
            guard let view, view.curDCM?.pwidth == width, view.curDCM?.pheight == height else { return }
            view.origin = origin
            view.scaleValue = scale
        }
    }

    private(set) var isZoomed = false
    private var dividers: [Divider] = []
    private var framings: [Framing] = []

    /// Made anywhere, so that a window keeps one from its declaration.
    nonisolated init() {}

    /// Fills the window with a view: each split view is given to one pane, or
    /// left as it is, the inner split views first. `hidden` are the views left
    /// without a size whose zoom and pan come back with them.
    func fill(_ splits: [(split: NSSplitView?, with: Pane?)], hiding hidden: [DCMView] = []) {
        dividers = splits.map { Divider($0.split) }
        framings = hidden.map { Framing($0) }
        isZoomed = true
        for (split, pane) in splits {
            guard let split, let pane else { continue }
            split.setPosition(pane == .first ? split.maxPossiblePositionOfDivider(at: 0) : split.minPossiblePositionOfDivider(at: 0), ofDividerAt: 0)
        }
    }

    /// The zooms and the pans go back while the views have no size: from none
    /// the first change of size leaves them as they are, and the ones that
    /// follow, in a window resized meanwhile, scale them as always.
    private func putFramingsBack() {
        for framing in framings { framing.putBack() }
        framings = []
    }

    /// Brings the views back, the outer split views first.
    func bringBack() {
        isZoomed = false
        putFramingsBack()
        for divider in dividers.reversed() { divider.putBack() }
        dividers = []
    }

    /// The window is being laid out anew, all but `untouched`, which goes back
    /// to where it was: no view fills it any more.
    func layoutReplaced(except untouched: NSSplitView? = nil) {
        isZoomed = false
        putFramingsBack()
        dividers.first { $0.split != nil && $0.split === untouched }?.putBack()
        dividers = []
    }
}

extension MPRController {
    /// A double click on plane 1, 2 or 3 fills the window with it, or brings
    /// the three back. Plane 1 is above the horizontal divider, plane 3 past
    /// the vertical one.
    func togglePaneZoom(ofPlane plane: Int32) {
        if paneZoom.isZoomed {
            paneZoom.bringBack()
        } else {
            paneZoom.fill([(horizontalSplit, plane == 1 ? .first : .second), (verticalSplit, plane == 3 ? .second : .first)])
        }
    }
}

extension CPRController {
    /// A double click on plane 1, 2 or 3 fills the window with it, one on a
    /// view of the curve (nil) with the views of the curve, and another brings
    /// them all back.
    func togglePaneZoom(ofPlane plane: Int32?) {
        if paneZoom.isZoomed {
            paneZoom.bringBack()
            renderPlanesAgain()
        } else {
            splitPosition.0 = Int32(clamping: Int(verticalSplit?.subviews.first?.frame.maxX ?? 0))
            splitPosition.1 = Int32(clamping: Int(horizontalSplit1?.subviews.first?.frame.maxY ?? 0))
            splitPosition.2 = Int32(clamping: Int(horizontalSplit2?.subviews.first?.frame.maxY ?? 0))
            // A plane leaves no room to the views of the curve.
            let curve = (cprView?.stenosisReformationViews() ?? []).compactMap { $0 as? DCMView }
                + ([topTransverseView, middleTransverseView, bottomTransverseView] as [DCMView?]).compactMap { $0 }
            // Planes 1 and 2 are left of the vertical divider; plane 3 is above the views of the curve.
            switch plane {
            case 1: paneZoom.fill([(horizontalSplit1, .first), (horizontalSplit2, nil), (verticalSplit, .first)], hiding: curve)
            case 2: paneZoom.fill([(horizontalSplit1, .second), (horizontalSplit2, nil), (verticalSplit, .first)], hiding: curve)
            case 3: paneZoom.fill([(horizontalSplit1, nil), (horizontalSplit2, .first), (verticalSplit, .second)], hiding: curve)
            default: paneZoom.fill([(horizontalSplit1, .second), (horizontalSplit2, .second), (verticalSplit, .second)])
            }
        }
        publishPaneZoom()
    }

    /// The window is being laid out for a choice of its Views menu, or as
    /// Reset does: that places every divider but the one between planes 1 and 2.
    func paneLayoutReplaced() {
        guard paneZoom.isZoomed else { return }
        paneZoom.layoutReplaced(except: horizontalSplit1)
        publishPaneZoom()
    }

    /// The C globals of the former plugin SDK have the state of the window
    /// last changed, for plugins that look them up; the app does not read them.
    private func publishPaneZoom() {
        frameZoomed = ObjCBool(paneZoom.isZoomed)
    }

    /// Reconstructs the three planes at the size their views have now.
    func renderPlanesAgain(onLoading isLoading: Bool = false) {
        for plane in [mprView1, mprView2, mprView3] {
            plane?.restoreCamera()
            plane?.camera?.forceUpdate = true
            plane?.updateViewMPR(onLoading: isLoading)
        }
    }
}
