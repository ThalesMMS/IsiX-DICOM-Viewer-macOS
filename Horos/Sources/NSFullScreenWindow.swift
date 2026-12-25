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

import AppKit

/// Full Screen Window
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/NSFullScreenWindow.h> are those of the former class.
@objc(NSFullScreenWindow)
public final class NSFullScreenWindow: NSWindow {

    public override var canBecomeKey: Bool {
        return true
    }

    /// The window whose content this one shows, when no delegate tells it:
    /// the 3D window behind the two screens of the stereo.
    weak var coveredWindow: NSWindow?

    // The borderless image window has no close button. The original 2D
    // window owns both the menu validation and the delegate's close policy.
    private var viewerWindowForClose: NSWindow? {
        if let coveredWindow { return coveredWindow }
        guard let viewer = delegate as? ViewerController,
              viewer.horos_FullScreenWindow === self,
              let original = viewer.horos_StartingWindow, original !== self else { return nil }
        return original
    }

    public override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(performClose(_:)), let original = viewerWindowForClose {
            return original.validateMenuItem(menuItem)
        }
        return super.validateMenuItem(menuItem)
    }

    public override func performClose(_ sender: Any?) {
        if let original = viewerWindowForClose {
            original.performClose(sender)
        } else {
            super.performClose(sender)
        }
    }
}
