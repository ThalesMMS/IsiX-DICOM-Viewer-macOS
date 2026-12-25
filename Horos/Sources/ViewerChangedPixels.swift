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

/// What follows a change of the pixels of a viewer's images in memory: the
/// ranges kept of them, their pictures, the window, the ROIs and the windows
/// that read the volume.
@MainActor enum ViewerChangedPixels {

    /// `images`, of any of the viewer's times, have other pixels: the range of
    /// each is measured again and its 8-bit picture dropped, `setWindow` sets
    /// the window with these ranges and redraws the viewer, and its ROIs are
    /// measured again. The windows that read the volume (MPR, 3D) are told
    /// last, and once: for each time that changed, by its list of images.
    static func show(_ images: [DCMPix], in viewer: ViewerController, setWindow: () -> Void) {
        for image in images {
            image.pixelsWereEdited()
            image.computePixMinPixMax()
            image.kill8bitsImage()
        }
        let changed = Set(images.map(ObjectIdentifier.init))
        var times: [Int] = []
        for time in 0..<max(viewer.horos_movieCount, 1) {
            let series = viewer.horos_pixArray(time)
            guard series.contains(where: { changed.contains(ObjectIdentifier($0)) }) else { continue }
            times.append(time)
            series.forEach { $0.forgetRangeOfSeries() }
        }
        setWindow()
        ViewerROISetPixels.recomputeROIs(in: viewer)
        for time in times { postViewerNotification(.OsirixUpdateVolumeData, viewer.horos_pixList(at: time)) }
    }
}

extension DCMPix {
    /// Zero has the range of the series found again when it is next read.
    final func forgetRangeOfSeries() {
        minValueOfSeries = 0
        maxValueOfSeries = 0
    }

    /// The pixels of this image alone were changed in place: its range is
    /// measured again, and that of its series when it is next read.
    final func measureChangedPixels() {
        computePixMinPixMax()
        for case let image as DCMPix in seriesList ?? [self] { image.forgetRangeOfSeries() }
    }
}
