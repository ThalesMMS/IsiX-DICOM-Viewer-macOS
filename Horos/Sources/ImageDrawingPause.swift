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

/// Image views draw nothing while the application is quitting.
///
/// Quitting closes the viewers, and their series' pixels are released, in the
/// same pass of the run loop in which AppKit then waits for the reply to its
/// question: the windows and views just closed are still alive, AppKit goes on
/// displaying layers during that wait, and a view drawn then reads what its
/// series left behind. Nothing of them is on screen any more. When quitting is
/// called off, the views that are still shown draw again.
@MainActor enum ImageDrawingPause {
    private(set) static var isOn = false

    static func set(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        if !on {
            for window in NSApp.windows { redisplayImageViews(in: window.contentView) }
        }
    }

    /// Asks the image views under `view` to draw again. Each has its own layer:
    /// a view that contains them draws again without them.
    static func redisplayImageViews(in view: NSView?) {
        guard let view else { return }
        if view is DCMView { view.needsDisplay = true }
        for subview in view.subviews { redisplayImageViews(in: subview) }
    }
}
