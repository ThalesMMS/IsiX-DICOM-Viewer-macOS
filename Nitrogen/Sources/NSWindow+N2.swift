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

// NSWindow (N2), implemented in Swift; the selectors and
// <Horos/NSWindow+N2.h> are those of the former category.

public extension NSWindow {

    @objc(contentSizeForFrameSize:)
    func contentSize(forFrameSize frameSize: NSSize) -> NSSize {
        contentRect(forFrameRect: NSRect(origin: frame.origin, size: frameSize)).size
    }

    @objc(frameSizeForContentSize:)
    func frameSize(forContentSize contentSize: NSSize) -> NSSize {
        frameRect(forContentRect: NSRect(origin: frame.origin, size: contentSize)).size // [self frame].origin isnt't correct but that doesnt matter
    }

    @objc(toolbarHeight)
    func toolbarHeight() -> CGFloat {
        if !(toolbar?.isVisible ?? false) {
            return 0
        }

        let windowFrame = NSWindow.contentRect(forFrameRect: frame, styleMask: styleMask)
        return windowFrame.size.height - NSHeight(contentView?.frame ?? NSZeroRect)
    }

    @objc(safelySetMovable:)
    func safelySetMovable(_ flag: Bool) {
        if responds(to: #selector(setter: NSWindow.isMovable)) {
            isMovable = flag
        } else {
            NSLog("Warning: -[NSWindow setMovable] is not available")
        }
    }

    /// Ends the edit of a field of the window, so that the field's action and
    /// binding run with what was typed: a click on a button leaves the edit in
    /// progress, and the button's action would read the value of before. False
    /// when the field refuses its text (a formatter): the window then stays,
    /// with the edit, and nothing is done.
    internal func endFieldEditing() -> Bool {
        makeFirstResponder(nil)
    }

    /// Ends the edit of a field of the window without its text: the field
    /// shows its value of before, and neither its action nor its binding runs.
    internal func discardFieldEditing() {
        (fieldEditor(false, for: nil)?.delegate as? NSControl)?.abortEditing()
    }

    /// Takes a sheet off the screen and ends it, so that the completion handler
    /// given to -beginSheet:completionHandler: runs with `returnCode`. A sheet
    /// that has been ordered out no longer answers its sheetParent, so the
    /// parent is read first. A window shown on its own is only ordered out.
    @objc(orderOutAndEndSheetWithReturnCode:)
    func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse) {
        let parent = sheetParent
        orderOut(nil)
        parent?.endSheet(self, returnCode: returnCode)
    }

    /// The same, ending the sheet as -endSheet: does.
    @objc(orderOutAndEndSheet)
    func orderOutAndEndSheet() {
        let parent = sheetParent
        orderOut(nil)
        parent?.endSheet(self)
    }

//    func safelySetUsesLightBottomGradient(_ flag: Bool) {
//        if responds(to: Selector(("_setUsesLightBottomGradient:"))) {
//            _setUsesLightBottomGradient(flag)
//        } else { NSLog("Warning: -[NSWindow _setUsesLightBottomGradient] is not available") }
//    }
}
