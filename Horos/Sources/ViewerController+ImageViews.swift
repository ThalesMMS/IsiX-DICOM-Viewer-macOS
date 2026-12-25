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

/// The image views: whether the tiling views are to be updated, and the fit to the window asked at opening. The current image view and its series view are fields of the viewer, where plugins of the former SDK read them.
final class ViewerImageViews: @unchecked Sendable {
    /// The fit asked at opening, waiting for the layout to settle.
    let openingScaleToFit = DeferredCalls()
    @MainActor lazy var mammographyCAD = ViewerMammographyCAD()
    /// The windows given to images made from a series, or to its images with other values, which the series does not keep.
    @MainActor lazy var derivedWindows = DerivedSeriesWindows()
    /// Whether the images made from the series are a mask, 0 and 1, and not its values: also cut in another plane,
    /// resampled or duplicated.
    @MainActor var isMask = false
    /// The windows the views had before the mask subtraction was switched on.
    @MainActor lazy var subtractionWindow = SubtractionWindow()

    /// Written out because the compiler cannot give an initializer of its own to a class with stored values of the
    /// main actor that is made outside it.
    init() {}

    /// Whether `viewer` shows an image with other values than those of its file: a division of two series can leave
    /// some as they were, but all of them have the one window.
    @MainActor static func hasOtherValues(_ viewer: ViewerController) -> Bool {
        viewer.horos_pixList(at: 0)?.contains { ($0 as? DCMPix)?.hasOtherValues == true } ?? false
    }

    /// Where `controller`, a 2D viewer that shows images made from a series, or its images with other values, or an
    /// orthogonal MPR of them, keeps their windows; nil for any other. Revert Series thus finds the window the series
    /// had before its values were changed. Once the window goes with the series, what the viewer kept is forgotten: a
    /// change of plane, whose images are for a moment of neither kind, would find a former window there.
    @MainActor static func derivedWindows(in controller: Any?) -> DerivedSeriesWindows? {
        guard let viewer = (controller as? ViewerController) ?? (controller as? OrthogonalMPRViewer)?.viewer() else { return nil }
        let shown = viewer.horos_pixList(at: 0), planeChanged = viewer.geometryState.planeChangedSeries
        guard !DerivedSeriesWindows.seriesKeepsWindow(postprocessed: viewer.horos_postprocessed,
                                                      onlyPlaneChanged: shown != nil && planeChanged === shown,
                                                      hasOtherValues: hasOtherValues(viewer)) else {
            viewer.imageViewsState.derivedWindows.forget()
            return nil
        }
        return viewer.imageViewsState.derivedWindows
    }

    /// Runs `change`, which gives `viewer` images read from files. The windows it kept for images made from a series
    /// are not of these, of the same series or not, unless it goes on showing what it showed.
    @MainActor static func givingFiles(to viewer: ViewerController, _ change: () -> Void) {
        let views = viewer.imageViewsState, windows = views.derivedWindows, shown = viewer.horos_pixList(at: 0)
        views.derivedWindows = DerivedSeriesWindows()
        change()
        let refused = viewer.horos_pixList(at: 0) === shown
        views.derivedWindows = refused ? windows : DerivedSeriesWindows()
        if !refused { views.isMask = false }
    }
}

extension ViewerController {
    var horos_updateTilingViews: Bool {
        get { _updateTilingViews }
        set { _updateTilingViews = newValue }
    }
    var horos_openingScaleToFitRequested: Bool {
        get { _openingScaleToFitRequested }
        set { _openingScaleToFitRequested = newValue }
    }
    var horos_openingContentBoundsByPixels: [AnyHashable: Any]? {
        get { _openingContentBoundsByPixels as? [AnyHashable: Any] }
        set { _openingContentBoundsByPixels = newValue as NSDictionary? }
    }
}
