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

/// The window of a series whose files state none and whose image shown first
/// has a single value: that image has no range, and the window made up for it,
/// twenty wide, showed a map of small values black in every slice.
@MainActor enum SeriesOpeningWindow {

    /// Gives `view`, of a 2D viewer, the full window of the first image of its
    /// series with more than one value, when it shows the window of a flat one:
    /// at the first drawing of images made in memory, and once every image of a
    /// series was read. The window a flat image left in the database at an
    /// earlier opening is replaced too; that of the file never is, which images
    /// made from a series may still have without being shown with it. Where each
    /// image has its own window, each has its own range.
    static func settle(_ view: DCMView?) {
        guard let view, view.is2DViewer(), view.horos_COPYSETTINGSINSERIES, let shown = view.curDCM, !shown.isRGB else { return }
        let window = view.windowLevelState
        if window.width == shown.savedWW && window.level == shown.savedWL { return }
        guard let range = ImageWindow.inPlaceOfFlat(level: window.level, width: window.width, extremes: extremes(of: view)) else { return }
        view.setWLWW(range.level, range.width)
    }

    /// The smallest and the largest value of each image already read, in order.
    private static func extremes(of view: DCMView) -> some Sequence<(low: Float, high: Float)> {
        (view.horos_dcmPixList as? [DCMPix] ?? []).lazy.compactMap { image -> (low: Float, high: Float)? in
            guard image.isLoaded(), !image.isRGB, let pixels = image.horos_fImage, image.pwidth * image.pheight > 0 else { return nil }
            return ImageWindow.extremes(pixels, count: image.pwidth * image.pheight)
        }
    }
}
