//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

// The toolbar of a 2D viewer lives in a panel of its own, a strip along the
// top of the screen its viewer is on. The panel goes with its viewer: on
// screen only while the viewer is, on the viewer's screen and on the viewer's
// desktop. It gets there one way, whatever asked for it (a viewer that became
// the front one, a tiling, a window back from the Dock, another desktop in
// view, a display plugged in): given its frame while it is out of the screen,
// then ordered in. A panel that is on screen is given a frame only on the
// display it is already on. The app reads its windows into these values and
// does what comes back.

/// Where the detached toolbar panel of a 2D viewer goes, and when it shows.
public enum DetachedToolbarPanelPlacement {
    /// An attached toolbar still needs the title area. A separate toolbar
    /// does not occupy any space inside the viewer's own frame.
    public static func canExtendImage(compact: Bool, attachedToolbarVisible: Bool, fullscreen: Bool) -> Bool {
        compact && !attachedToolbarVisible && !fullscreen
    }

    /// Only the tiles against the upper edge meet the detached panel.
    /// Keep independent floating windows and interior seams in place.
    public static func adjusting(_ frame: CGRect, from old: CGRect, to new: CGRect) -> CGRect {
        guard !frame.isEmpty, !old.isEmpty, !new.isEmpty,
              abs(frame.maxY - old.maxY) <= 1 || (frame.maxY > new.maxY && frame.maxY <= old.maxY + 1),
              new.maxY > frame.minY else { return frame }
        return CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: new.maxY - frame.minY)
    }

    /// Only the top strip outside this display's usable area can hide the panel.
    public static func hiddenHeight(screenTop: Double, visibleTop: Double, panelHeight: Int) -> Int {
        let strip = screenTop - visibleTop
        guard strip.isFinite, strip > 0, strip < Double(panelHeight) else { return 0 }
        return Int(strip)
    }


    /// What asking a viewer's panel on screen does.
    public enum Step: Equatable, Sendable {
        /// The viewer is not on screen, has no screen, or is on a desktop that
        /// is not in view: the panel keeps its frame and stays in or out.
        case leaveAsItIs
        /// Given its frame, then ordered in above its viewer.
        case orderIn
        /// The panel is on screen away from its viewer, on another desktop or
        /// on another display: taken out, given its frame, then ordered in.
        case takeOutThenOrderIn
    }

    /// What asking a viewer's panel on screen does.
    ///
    /// A viewer on a desktop that is not in view keeps its panel as it is,
    /// since a panel ordered in then lands on the desktop in view, away from
    /// its viewer. A viewer whose window is on no screen has no place to give
    /// its panel. A panel that is on screen on another desktop or another
    /// display than its viewer is taken out first: ordered in again it comes
    /// on the viewer's desktop, and it is not carried from one display to the
    /// other while it shows.
    ///
    /// - Parameters:
    ///   - viewerHasScreen: the viewer's window is on one of the screens.
    ///   - panelOnViewerScreen: the panel is on the screen its viewer is on;
    ///     only read for a panel that is on screen.
    public static func step(viewerVisible: Bool, viewerOnActiveSpace: Bool, viewerHasScreen: Bool,
                            panelVisible: Bool, panelOnActiveSpace: Bool, panelOnViewerScreen: Bool) -> Step {
        guard viewerVisible, viewerOnActiveSpace, viewerHasScreen else { return .leaveAsItIs }
        return panelVisible && !(panelOnActiveSpace && panelOnViewerScreen) ? .takeOutThenOrderIn : .orderIn
    }

    /// What giving the panel its frame does when nothing asked it on screen:
    /// the screens changed, the toolbar's items changed, the panel is new.
    public enum Framing: Equatable, Sendable {
        /// The viewer's window is on no screen: the panel keeps the frame it
        /// has until there is one.
        case keepFrame
        /// The frame is set where the panel is: out of the screen, or on the
        /// display it is already on.
        case setFrame
        /// The panel is on screen on another display than its viewer: it is
        /// taken out with the frame it has, and the front viewer of each
        /// screen is asked for its panel (`step`), which gives this one its
        /// frame before it comes in again, if its viewer is one of them.
        case takeOut
    }

    /// What giving the panel its frame does when nothing asked it on screen.
    public static func framing(viewerHasScreen: Bool, panelVisible: Bool, panelOnViewerScreen: Bool) -> Framing {
        guard viewerHasScreen else { return .keepFrame }
        return panelVisible && !panelOnViewerScreen ? .takeOut : .setFrame
    }
}
