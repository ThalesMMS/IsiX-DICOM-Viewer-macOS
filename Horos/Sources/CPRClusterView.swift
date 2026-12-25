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

/// The container of the CPR window's views: the CPR view on the left, and the
/// three transverse views stacked on its right, each a third of the height and
/// square at most. Setting a view or the frame lays them out again.
/// @usableFromInline because plugins built against the former SDK look up its
/// Objective-C class: without it, the class symbol of an internal Swift class is
/// private external, which a Release build, having no testability, leaves
/// unexported. The attribute gives it public linkage and changes nothing else.
@objc(CPRClusterView) @usableFromInline
class CPRClusterView: NSView {
    // SDK clients subclass this view in Objective-C. A final Swift class can
    // send super.init to its own initializer on those derived instances.
    // The instance variables of the former Horos and OsiriX plugin SDK: a
    // plugin reads and writes each at the offset the application exports for
    // it, so each is a stored field of this class, never private, lazy, weak
    // or observed; the outlets lay the views out when one changes. A view a
    // plugin writes directly is laid out with the next frame.
    final var _mainView: NSView?, _topView: NSView?, _middleView: NSView?, _bottomView: NSView?

    /// A window can move its views into a replacement cluster while a client
    /// keeps the original container. Preserve the outlets during editing.
    /// At close, drop only the moved views belonging to this controller.
    /// Assign the storage directly to avoid laying out another container.
    final func disconnectMovedViews(panorama: NSView?, top: NSView?, middle: NSView?, bottom: NSView?) {
        guard superview == nil, window == nil else { return }
        if _mainView === panorama, panorama?.superview !== self { _mainView = nil }
        if _topView === top, top?.superview !== self { _topView = nil }
        if _middleView === middle, middle?.superview !== self { _middleView = nil }
        if _bottomView === bottom, bottom?.superview !== self { _bottomView = nil }
    }

    /// A replacement subview tree may outlive the window. Let AppKit
    /// finish closing it, then detach only this abandoned panorama.
    final func detachAbandonedPanorama(_ panorama: CPRView?) {
        guard superview == nil, window == nil, let panorama, let container = panorama.superview, container !== self else { return }
        DispatchQueue.main.async { [weak panorama, weak container] in
            guard let panorama, let container, panorama.superview === container,
                  panorama.window == nil, panorama.delegate == nil else { return }
            panorama.removeFromSuperview()
        }
    }

    @IBOutlet @objc dynamic var mainView: NSView? {
        get { _mainView }
        set { if newValue !== _mainView { _mainView = newValue; updateClusterViewFrames() } }
    }

    @IBOutlet @objc dynamic var topView: NSView? {
        get { _topView }
        set { if newValue !== _topView { _topView = newValue; updateClusterViewFrames() } }
    }

    @IBOutlet @objc dynamic var middleView: NSView? {
        get { _middleView }
        set { if newValue !== _middleView { _middleView = newValue; updateClusterViewFrames() } }
    }

    @IBOutlet @objc dynamic var bottomView: NSView? {
        get { _bottomView }
        set { if newValue !== _bottomView { _bottomView = newValue; updateClusterViewFrames() } }
    }

    override dynamic var frame: NSRect {
        didSet { updateClusterViewFrames() }
    }

    // A subclass may place the panorama in a different container. Dispatch
    // both outlet and frame changes through its original layout selector.
    @objc(_updateClusterViewFrames) dynamic func updateClusterViewFrames() {
        let rightViewHeight = floor(bounds.height / 3)
        let rightViewWidth = min(rightViewHeight, bounds.width)
        let rightViewX = bounds.width - rightViewWidth

        // A client can move the panorama out of this cluster and retain the
        // outlet for synchronization. Its new parent owns its constraints
        // and size. Still initialize the frame of an unattached outlet.
        let panorama = mainView
        let localPanorama = panorama?.superview == nil || panorama?.superview === self ? panorama : nil
        for view in [bottomView, middleView, topView, localPanorama] {
            view?.translatesAutoresizingMaskIntoConstraints = true
        }

        bottomView?.frame = NSRect(x: rightViewX, y: 0, width: rightViewWidth, height: rightViewHeight)
        middleView?.frame = NSRect(x: rightViewX, y: rightViewHeight, width: rightViewWidth, height: rightViewHeight)
        topView?.frame = NSRect(x: rightViewX, y: rightViewHeight * 2.0, width: rightViewWidth,
                                height: bounds.height - 2.0 * rightViewHeight)
        localPanorama?.frame = NSRect(x: 0, y: 0, width: rightViewX, height: bounds.height)
    }
}
