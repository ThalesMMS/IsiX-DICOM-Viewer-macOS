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

/// The 8-bit colour capture of a curved MPR: its reformation, alone or with the
/// transverse sections shown beside it.
@MainActor
struct CPRCapture {
    /// The active reformation, whose bounds exclude the stenosis strip. The
    /// view that contains it has no pixels of its own to capture.
    let reformation: DCMView?
    let sections: [DCMView?]

    /// The path of the file written, or nil once the failure was reported. Each
    /// visible section keeps the rectangle of its own view.
    func write(through exporter: DICOMExport?, size: Int32, includeTransverse: Bool, exportsGeometry: Bool) -> String? {
        guard let reformation else { return failure() }
        var views: [DCMView] = []
        var rects: [NSValue] = []
        if includeTransverse {
            guard let window = reformation.window, isShown(reformation, in: window) else { return failure() }
            let shown = sections.compactMap { $0 }.filter { isShown($0, in: window) }
            guard !shown.isEmpty else { return failure() }
            views = [reformation] + shown
            rects = views.map { NSValue(rect: window.convertToBacking($0.convert($0.bounds, to: nil))) }
        }
        let result = reformation.exportDCMCurrentImage(exporter, size: size, views: views, viewsRect: rects,
                                                       exportSpacingAndOrigin: exportsGeometry)
        return result?["file"] as? String
    }

    private func isShown(_ view: DCMView, in window: NSWindow) -> Bool {
        view.window === window && !view.isHiddenOrHasHiddenAncestor && !view.visibleRect.isEmpty
    }

    private func failure() -> String? {
        ViewSecondaryCapture.reportFailure()
        return nil
    }
}
