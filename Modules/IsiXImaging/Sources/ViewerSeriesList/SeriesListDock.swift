/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import CoreGraphics
import Foundation

// The docked series list of the 2D viewer: the thickness its divider snaps
// to, and where the mouse keeps an automatically hidden list shown.

public enum SeriesListDock {
    /// The thickness a dragged divider leaves the list: the list's own
    /// thickness (`stripThickness`) or nothing. A strip across the top or
    /// the bottom snaps at half its thickness; down a side, the vertical
    /// scroller (`scrollerWidth`, 0 for an overlay one) is set aside, the
    /// rest rounded to one strip or none, and a shown strip gets the
    /// scroller and two points back, or one point without a scroller.
    public static func snappedThickness(_ thickness: CGFloat, stripThickness: CGFloat, scrollerWidth: CGFloat, across: Bool) -> CGFloat {
        if across { return thickness > stripThickness / 2 ? stripThickness : 0 }
        let rest = thickness - scrollerWidth
        // roundf of a float, converted to an unsigned integer as arm64 does:
        // below zero or NaN is 0.
        let rounded = roundf(Float(rest / stripThickness))
        var strips: UInt = rounded.isNaN || rounded <= 0 ? 0 : (rounded >= Float(UInt.max) ? UInt.max : UInt(rounded))
        if strips > 1 { strips = 1 }
        var snapped = stripThickness * CGFloat(strips)
        if snapped != 0 { snapped += scrollerWidth != 0 ? scrollerWidth + 2 : 1 }
        return snapped
    }

    /// The width of the floating panel that holds the list: a thumbnail
    /// (`cellWidth`) and ten points to spare. A scroller that takes room of
    /// its own (`scrollerWidth`, 0 for an overlay one) needs more than that:
    /// the thumbnail, the scroller and two points, as a docked strip. A
    /// narrower panel cuts the thumbnails on the right and lets the column
    /// scroll sideways.
    public static func floatingWidth(cellWidth: CGFloat, scrollerWidth: CGFloat) -> CGFloat {
        cellWidth + max(10, scrollerWidth != 0 ? scrollerWidth + 2 : 0)
    }

    /// The mouse is where an automatically hidden list shows: along the
    /// list's edge, `cellWidth` plus 13 points wide, over the split view's
    /// height (20 points less while the list is hidden).
    public static func mouseKeepsListShown(x: CGFloat, y: CGFloat, cellWidth: CGFloat, height: CGFloat, listShown: Bool) -> Bool {
        x >= 0 && x <= cellWidth + 13 && y >= 0 && y <= (listShown ? height : height - 20)
    }
}

// The dock's decisions the viewer's split view delegate and its automatic
// hiding take: the height of the thumbnails, the scroller set aside, when
// the list hides or shows by itself, when its visibility passes to the other
// viewers and when its scrolling does.
extension SeriesListDock {
    /// The height of the list's thumbnails: the matrix's cell height, or 120
    /// without a matrix or for a cell less than a point high.
    public static func thumbnailHeight(cellHeight: CGFloat?) -> CGFloat {
        guard let cellHeight, !(cellHeight < 1) else { return 120 }
        return cellHeight
    }

    /// The width of the vertical scroller a dragged divider sets aside: none
    /// across the top or the bottom, for overlay scrollers or a scroller not
    /// shown; `shownScrollerWidth` is the scroller's width when the scroll view
    /// has one and it is not hidden.
    public static func scrollerWidth(across: Bool, overlayScrollers: Bool, shownScrollerWidth: CGFloat?) -> CGFloat {
        guard !across, !overlayScrollers else { return 0 }
        return shownScrollerWidth ?? 0
    }

    /// The visibility the automatic hiding gives the list, nil to leave it: a
    /// list hides when its window is not the key window (out of full screen)
    /// or when the mouse leaves its edge, and shows again otherwise. Where the
    /// mouse is matters, and is asked, only when the window does not hide it.
    public static func autoHiddenVisibility(fullScreen: Bool, windowIsKey: Bool, listShown: Bool,
                                            mouseKeepsListShown: () -> Bool) -> Bool? {
        let hide = (!fullScreen && !windowIsKey) || !mouseKeepsListShown()
        return listShown == hide ? !hide : nil
    }

    /// The other viewers' lists follow a resize of this one's split view only
    /// when lists do not hide by themselves, out of full screen, and unless
    /// Option is held.
    public static func propagatesVisibility(autoHides: Bool, fullScreen: Bool, optionDown: Bool) -> Bool {
        !autoHides && !fullScreen && !optionDown
    }

    /// The other viewers' lists scroll with this one by the preference;
    /// Command reverses it.
    public static func syncsScrolling(preference: Bool, commandDown: Bool) -> Bool {
        commandDown ? !preference : preference
    }
}

// What a build of the list does for its window: the cells are the list's, the
// marks of the studies are the windows'.
extension SeriesListDock {
    /// What a build of the series list does.
    public enum Build: Sendable, Equatable {
        /// Nothing: the window is not on screen, or it closes.
        case nothing
        /// The list is hidden: no cell is made, and the studies of the
        /// windows are marked all the same.
        case marks
        /// The cells of the list, then the marks.
        case cellsAndMarks
    }

    /// What a build does for a window. "Previous", the frame and the colour
    /// of each window's study are what the windows show of their studies:
    /// they are given again at every build, whether the list shows or not,
    /// since a build is how a window learns that the others changed. Whether
    /// the list shows is asked only of a window that is on screen and stays.
    ///
    /// The marks are given once in a build, for every window at a time: not
    /// once for each view of the window, and not again by the series menu the
    /// build makes after them, which reads them.
    public static func build(windowVisible: Bool, windowClosing: Bool, listVisible: () -> Bool) -> Build {
        guard windowVisible, !windowClosing else { return .nothing }
        return listVisible() ? .cellsAndMarks : .marks
    }

    /// A window closed and no longer counts among the windows: those that
    /// remain build their lists again, and the build of any of them marks
    /// them all without it. A window off screen builds nothing: whether the
    /// marks have to be asked for apart, which is when none of the windows
    /// that remain is on screen (`remainingWindowsVisible`, one answer for
    /// each), all in the Dock for instance. With no window left there is
    /// nothing to mark.
    public static func marksApartAfterClosing(remainingWindowsVisible: some Collection<Bool>) -> Bool {
        !remainingWindowsVisible.isEmpty && !remainingWindowsVisible.contains(true)
    }
}
