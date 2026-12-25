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

/// The way back of a 2D viewer from a change of plane to the plane its series
/// is in the files (ViewerPlaneChange), made for one call: the series is read
/// again, and shown as it was when its plane was left.
@MainActor struct ViewerFilesPlane {
    let viewer: ViewerController

    /// How the viewer shows its series now, which is in the plane `plane` in its files.
    func view(inPlane plane: Int32) -> PlaneChangeOriginals.FilesView {
        let view = viewer.horos_imageView, files = viewer.horos_fileList(at: Int(viewer.horos_curMovieIndex))
        let index = Int(view?.curImage ?? 0)
        return .init(plane: plane, image: index >= 0 && index < (files?.count ?? 0) ? files?.object(at: index) as? NSObject : nil, index: index,
                     scale: view?.scaleValue ?? 0, origin: view?.origin ?? .zero)
    }

    /// Reads `images` again from their files, in place of the slices made of
    /// them, with the window level on screen. The other windows on these keep
    /// them. False, with the viewer as it was, when an image or its file is
    /// gone, or the series could not be shown again.
    func read(_ images: [NSObject]) -> Bool {
        let shown = viewer.horos_pixList(at: 0)
        let browser = BrowserKeyImages(processGraph: viewer.sessionGraph.processGraph)
        guard let files = browser.filesToReadAgain(images) else { return false }
        var level: Float = 0, width: Float = 0
        viewer.horos_imageView?.getWLWW(&level, &width)
        let wasSUV = viewer.horos_imageView?.curDCM?.suvConverted

        viewer.horosSeriesLoad.keepingPreviousSeriesForOtherWindows {
            ViewerUnstoredROIs.leavingAsAccepted { browser.readAgain(files, into: viewer) }
        }
        if viewer.horos_pixList(at: 0) === shown { return false }
        viewer.checkEverythingLoaded()
        if viewer.horos_imageView?.curDCM?.suvConverted == wasSUV { viewer.horos_imageView?.setWLWW(level, width) }
        return true
    }

    /// Shows the image, the zoom and the pan of `kept`.
    func show(_ kept: PlaneChangeOriginals.FilesView) {
        guard let view = viewer.horos_imageView else { return }
        if let image = kept.image, let files = viewer.horos_fileList(at: 0) {
            let isThere = kept.index < files.count && files.object(at: kept.index) as AnyObject === image
            let index = isThere ? kept.index : files.indexOfObjectIdentical(to: image)
            if index != NSNotFound { view.setIndex(index) }
        }
        if kept.scale > 0 { view.scaleValue = kept.scale }
        view.origin = kept.origin
    }
}
