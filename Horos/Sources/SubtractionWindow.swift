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

/// The windows of a 2D viewer's views while its mask subtraction is on.
///
/// The level and width of a subtracted image are not values of its pixels:
/// DCMPix reads them as the gamma and the zero of the subtraction
/// (SubtractionSliders). All the images of the run have the same ones, also
/// when each image keeps a window of its own, and neither the series nor an
/// image records them. The window each view had is kept here, and given back
/// when the subtraction ends.
@MainActor final class SubtractionWindow {
    private struct Kept {
        weak var view: DCMView?
        weak var image: DCMPix?
        let level: Float, width: Float
    }
    private var kept: [Kept] = []

    /// Gives the views of `viewer`, whose images have their mask by now, a
    /// gamma of 1 and no zero. A new mask, taken with the subtraction on, does
    /// it too, and leaves the windows kept as they are.
    func begin(in viewer: ViewerController) {
        if kept.isEmpty {
            kept = Self.views(of: viewer).map { Kept(view: $0, image: $0.curDCM, level: $0.curWL, width: $0.curWW) }
        }
        // The other views take the window of this one: -[DCMView changeWLWW:].
        viewer.horos_imageView?.setWLWW(128, 256)
    }

    /// Gives the views of `viewer`, whose images have no mask any more, the
    /// window they had. A view that shows another image than then, where each
    /// keeps its own window, takes the one of its image.
    func end(in viewer: ViewerController) {
        let kept = self.kept
        self.kept = []
        for view in Self.views(of: viewer) {
            guard let former = kept.first(where: { $0.view === view }) ?? kept.first else { continue }
            guard let image = view.curDCM else {
                // Between two phases of a 4D series: the image given next takes it.
                view.windowLevelState.mirrorWithoutImage(level: former.level, width: former.width)
                continue
            }
            if view.horos_COPYSETTINGSINSERIES || (former.view === view && former.image === image) {
                view.setWLWW(former.level, former.width)
            } else {
                view.updatePresentationState(fromSeriesOnlyImageLevel: true)
            }
        }
    }

    /// `view` shows a subtracted image: its window is that of the view the
    /// viewer works in, when it is another one (a view added to the tiling).
    static func follow(in view: DCMView) {
        guard let shown = (view.windowController() as? ViewerController)?.horos_imageView, shown !== view,
              shown.curDCM?.subtractedfImage != nil, (shown.curWL, shown.curWW) != (view.curWL, view.curWW) else { return }
        view.setWLWW(shown.curWL, shown.curWW)
    }

    private static func views(of viewer: ViewerController) -> [DCMView] {
        (viewer.horos_seriesView?.imageViews() as? [DCMView]) ?? []
    }
}
