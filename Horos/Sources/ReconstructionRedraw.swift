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

/// How the views of a 3D MPR or curved MPR window show new colours, a new
/// opacity table or another projection over the ROIs drawn in them. None of
/// these views has a list of ROIs per image: choosing the image again, as
/// `DCMView.setIndex` does, gives such a view a new list, empty, and every
/// measurement of the window went with the one before.
@MainActor
enum ReconstructionRedraw {

    /// Draws `views` with the colours or the opacity table they were just
    /// given, over the image they show.
    static func redraw(_ views: [DCMView?]) {
        for case let view? in views {
            view.reapplyWindowLevel()
            view.needsDisplay = true
        }
    }

    /// Makes a change that ends in `setIndex`, as `setFusion` does, on `view`,
    /// which has its ROIs again after it.
    static func keepingROIs(of view: DCMView, _ change: () -> Void) {
        let rois = view.curRoiList?.compactMap { $0 as? ROI } ?? []
        change()
        view.curRoiList?.setArray(rois)
    }
}
