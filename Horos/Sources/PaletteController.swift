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

import Cocoa
import IsiXPreferences

/// Window Controller for ROI palette: the brush tool panel (PaletteBrush.xib),
/// which switches the brush between painting and erasing and sets its size.
/// There is one palette for all the 2D viewers, and its mode is that of the
/// brush in each of their views. The views hold it (DCMView's eraserFlag, which
/// plugins read and write); the palette gives it to them.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/PaletteController.h> are those of the former class.
///
/// The viewer creates the palette with alloc/init and keeps no reference to it:
/// the palette releases itself when its window closes (`-windowWillClose:`).
@objc(PaletteController)
public final class PaletteController: NSWindowController, NSWindowDelegate {
    /// Not retained, as the former ivar. When this viewer posts
    /// OsirixCloseViewerNotification, from its own -windowWillClose:, while it
    /// is still alive, the palette goes on with another 2D viewer, or closes
    /// when there is none. Nil until -initWithViewer: sets it, after the
    /// nib has loaded.
    private unowned(unsafe) var viewer: ViewerController?
    /// YES from -windowWillClose: on, as the flag of OSIWindowController: the
    /// lookups by nib name that reuse this window skip it, since its
    /// -windowWillClose: autoreleased it.
    @objc(windowWillClose) public private(set) var closing = false

    // Ivars in the former header; the nib sets them by name.
    @IBOutlet var modeControl: NSSegmentedControl!
    @IBOutlet var sizeSlider: NSSlider!
    @IBOutlet var sliderTextValue: NSTextField!

    /// The texts of the nib come from the catalog in a language that has no
    /// copy of it.
    public override func loadWindow() {
        if !loadWindowReadingCatalog() { super.loadWindow() }
    }

    public override var windowNibName: NSNib.Name? {
        return "PaletteBrush"
    }

    @IBAction @objc(changeBrushSize:)
    public func changeBrushSize(_ sender: Any!) {
        sliderTextValue?.intValue = PaletteController.control(sender)?.intValue ?? 0

        PreferencesSource.process.preferences.set(PaletteController.control(sender)?.floatValue ?? 0, for: ViewerPreferences.roiRegionThickness)
    }

    public override func awakeFromNib() {
        MainActor.assumeIsolated {
            // The thickness is a float, shown in whole points as the integer accessor read it.
            let thickness = PreferencesSource.process.preferences[ViewerPreferences.roiRegionThickness.reading(as: Int.self)]
            sliderTextValue?.intValue = Int32(truncatingIfNeeded: thickness)

            // init brush size
            sizeSlider?.intValue = Int32(truncatingIfNeeded: thickness)
        }
    }

    /// The brush of every view of `viewer` paints or erases, as the palette shows.
    func applyMode(to viewer: ViewerController) {
        Self.setErasing((modeControl?.selectedSegment ?? 0) != 0, in: [viewer])
    }

    /// Every 2D viewer open, on screen and off screen.
    private static var viewers: [ViewerController] { ViewerController.viewerRegistry.viewers ?? [] }

    private static func setErasing(_ erases: Bool, in viewers: [ViewerController]) {
        for viewer in viewers {
            for case let view as DCMView in viewer.imageViews() ?? [] { view.eraserFlag = erases }
        }
    }

    @IBAction @objc(changeMode:)
    public func changeMode(_ sender: Any!) {
        // Choosing the tool asks the palette for its mode (-brushTool:): the
        // palette shows the new one first, also when another control sends it.
        let selectedSegment = sender.map { unsafeBitCast($0 as AnyObject, to: NSSegmentedControl.self).selectedSegment } ?? 0
        if modeControl?.selectedSegment != selectedSegment { modeControl?.selectedSegment = selectedSegment }

        viewer?.setROIToolTag(.tPlain)
        Self.setErasing(selectedSegment != 0, in: Self.viewers)
    }

    /// -initWithWindowNibName:@"PaletteBrush"; the window is loaded here.
    @objc(initWithViewer:)
    public init(viewer v: ViewerController!) {
        super.init(window: nil)

        let preferences = PreferencesSource.process.preferences
        if preferences[ViewerPreferences.roiRegionThickness.reading(as: Int.self)] == 0 {
            preferences.set(Float(2.0), for: ViewerPreferences.roiRegionThickness)
        }

        window?.setFrameAutosaveName("BrushTool")
        window?.delegate = self

        viewer = v
        let nc = NotificationCenter.default

        nc.addObserver(self,
                       selector: #selector(closeViewerNotification(_:)),
                       name: .OsirixCloseViewer,
                       object: nil)

        showWindow(self)

        viewer?.setROIToolTag(.tPlain)
        Self.setErasing((modeControl?.selectedSegment ?? 0) != 0, in: Self.viewers)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    @objc(CloseViewerNotification:)
    func closeViewerNotification(_ note: Notification!) {
        guard !closing, (note.object as AnyObject?) === viewer else { return }
        if let other = Self.viewers.first(where: { $0 !== viewer && !$0.windowWillClose() }) {
            viewer = other
        } else {
            window?.close()
        }
    }

    deinit {
        NSLog("PaletteController dealloc")

        NotificationCenter.default.removeObserver(self)
    }

    @objc public func windowWillClose(_ notification: Notification) {
        closing = true
        window?.acceptsMouseMovedEvents = false

        // No palette says "Erase" any more: the brush paints.
        Self.setErasing(false, in: Self.viewers)

        // The former [self autorelease]: balances the reference the viewer's
        // alloc/init left, once the current autorelease pool drains.
        _ = Unmanaged.passUnretained(self).autorelease()
    }

    /// The sender, messaged as a control whatever it is, as the former `id` was.
    private static func control(_ sender: Any?) -> NSControl? {
        return sender.map { unsafeBitCast($0 as AnyObject, to: NSControl.self) }
    }
}
