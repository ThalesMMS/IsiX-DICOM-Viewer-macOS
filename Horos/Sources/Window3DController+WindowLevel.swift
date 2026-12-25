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
import IsiXImaging
import IsiXPreferences

/// The level and width the Set WL/WW sheet opened with, which Cancel restores.
/// One pair for every 3D window, as the former file statics were.
@MainActor private enum Window3DWindowLevelSheet {
    static var savedLevel: Float = 0
    static var savedWidth: Float = 0
}

// The window level presets of the 3D viewers: the sheet that sets the level and
// width by hand, by their values or by the range they show, and the sheet that
// names the current level and width as a preset (WLWW3 preference). The
// subclasses set and read the level and width of their own views. The fields
// read and print the values through WindowLevelText, as floats.
@objc(WindowLevelPresets) @implementation extension Window3DController {

    func setWLWW(_ wl: Float, _ ww: Float) {
        // Override
        NSLog("Error: inherited [Window3DController setWLWW] should not be called")
    }

    func getWLWW(_ wl: UnsafeMutablePointer<Float>!, _ ww: UnsafeMutablePointer<Float>!) {
        // Override
        NSLog("Error: inherited [Window3DController getWLWW] should not be called")
    }

    /// Follows the sheet's fields: the level and width (tag 0) or the range
    /// they show.
    @objc(updateSetWLWW:)
    func updateSetWLWW(_ sender: Any!) {
        if ViewerSender.tag(sender) == 0 {
            let level = Float(WindowLevelText.value(from: wlsetOutlet?.stringValue ?? "", fallback: .nan))
            let width = Float(WindowLevelText.width(from: wwsetOutlet?.stringValue ?? "", fallback: .nan))
            // A field without a number leaves the window as it is.
            guard level.isFinite, width.isFinite else { return }

            setWLWW(level, width)

            let range = ThreeDWindowLevelSheet.range(level: level, width: width)
            fromsetOutlet?.stringValue = WindowLevelText.string(for: Double(range.from))
            tosetOutlet?.stringValue = WindowLevelText.string(for: Double(range.to))
        } else {
            let from = Float(WindowLevelText.value(from: fromsetOutlet?.stringValue ?? "", fallback: .nan))
            let to = Float(WindowLevelText.value(from: tosetOutlet?.stringValue ?? "", fallback: .nan))
            guard from.isFinite, to.isFinite else { return }

            let levelAndWidth = ThreeDWindowLevelSheet.levelAndWidth(from: from, to: to)
            setWLWW(levelAndWidth.level, levelAndWidth.width)
            wlsetOutlet?.stringValue = WindowLevelText.string(for: Double(levelAndWidth.level))
            wwsetOutlet?.stringValue = WindowLevelText.string(for: Double(levelAndWidth.width))
        }
    }

    /// Opens the Set WL/WW sheet on the current level and width.
    @objc(SetWLWW:)
    func setWLWW(_ sender: Any!) {
        var iwl: Float = 2, iww: Float = 2

        getWLWW(&iwl, &iww)

        Window3DWindowLevelSheet.savedWidth = iww
        Window3DWindowLevelSheet.savedLevel = iwl

        wlsetOutlet?.stringValue = WindowLevelText.string(for: Double(iwl))
        wwsetOutlet?.stringValue = WindowLevelText.string(for: Double(iww))

        let range = ThreeDWindowLevelSheet.range(level: iwl, width: iww)
        fromsetOutlet?.stringValue = WindowLevelText.string(for: Double(range.from))
        tosetOutlet?.stringValue = WindowLevelText.string(for: Double(range.to))

        if let sheet = setWLWWWindowOutlet {
            window?.beginSheet(sheet, completionHandler: nil)
        }
    }

    /// Closes the Set WL/WW sheet: OK (a nonzero tag) applies its fields,
    /// Cancel restores the level and width it opened with.
    @objc(endSetWLWW:)
    func endSetWLWW(_ sender: Any!) {
        wlsetOutlet?.selectText(self)

        let tag = ViewerSender.tag(sender)
        setWLWWWindowOutlet?.orderOutAndEndSheet(returnCode: NSApplication.ModalResponse(rawValue: tag))

        if tag != 0 {
            let level = WindowLevelText.value(from: wlsetOutlet?.stringValue ?? "", fallback: Double(Window3DWindowLevelSheet.savedLevel))
            let width = WindowLevelText.width(from: wwsetOutlet?.stringValue ?? "", fallback: Double(Window3DWindowLevelSheet.savedWidth))
            setWLWW(Float(level), Float(width))

            // A level typed here is no preset's choice: a window that names
            // its level calls it «Other», unless the fields still say the
            // level and width the sheet opened with.
            let opened = [Window3DWindowLevelSheet.savedLevel, Window3DWindowLevelSheet.savedWidth].map { WindowLevelText.string(for: Double($0)) }
            if currentWLWWMenu != nil && [Float(level), Float(width)].map({ WindowLevelText.string(for: Double($0)) }) != opened {
                currentWLWWMenu = NSLocalizedString("Other", comment: "")
                announceWindowLevelName()
            }
        } else {
            setWLWW(Window3DWindowLevelSheet.savedLevel, Window3DWindowLevelSheet.savedWidth)
        }
    }

    /// Closes the sheet that names a preset: OK (a nonzero tag) saves the
    /// level and width under the name and makes it the current preset.
    @objc(endNameWLWW:)
    func endNameWLWW(_ sender: Any!) {
        NSLog("endNameWLWW")

        let iwl = Float(WindowLevelText.value(from: wlOutlet?.stringValue ?? "", fallback: .nan))
        let iww = Float(WindowLevelText.width(from: wwOutlet?.stringValue ?? "", fallback: .nan))

        let tag = ViewerSender.tag(sender)
        // A field without a number makes no preset: the sheet stays to be corrected.
        guard tag == 0 || (iwl.isFinite && iww.isFinite) else {
            NSSound.beep()
            return
        }
        addWLWWWindowOutlet?.orderOutAndEndSheet(returnCode: NSApplication.ModalResponse(rawValue: tag))

        if tag != 0 {
            let name = newNameOutlet?.stringValue ?? ""
            var presets = windowLevelPresets
            presets.set(IsiXPreferences.WindowLevelPreset(level: iwl, width: iww), named: name)
            presets.write(to: processGraph.preferences)

            currentWLWWMenu = name
            announceWindowLevelName()
        }
    }

    /// The end of the sheet that asks whether to delete a preset: Delete
    /// (return code 1) removes it. `contextInfo` is the preset's name, retained
    /// by the sheet's opener and released here.
    @objc(deleteWLWW:returnCode:contextInfo:)
    func deleteWLWW(_ sheet: NSWindow!, returnCode: Int32, contextInfo: UnsafeMutableRawPointer!) {
        guard let contextInfo else { return }
        let name = Unmanaged<NSString>.fromOpaque(contextInfo).takeRetainedValue()

        if returnCode == 1 {
            var presets = windowLevelPresets
            presets.set(nil, named: name as String)
            presets.write(to: processGraph.preferences)
            announceWindowLevelName()
        }
    }

    func wlwwPopup() -> NSPopUpButton! {
        return wlwwPopupOutlet
    }
}

extension Window3DController {
    /// Tells the presets menus the name of this window's level, after a sheet
    /// changed the name or the stored presets: each window, this one among
    /// them, builds its menu again and titles it with the name it keeps.
    fileprivate final func announceWindowLevelName() {
        NotificationCenter.default.post(name: .OsirixUpdateWLWWMenu, object: currentWLWWMenu, userInfo: nil)
    }

    /// The window level tool changed the level in a view of this window that
    /// looks for no preset: the level is no longer the one the menu names, so
    /// the window calls it «Other» and tells the menus, once for a drag.
    final func nameDraggedWindowLevel() {
        let other = NSLocalizedString("Other", comment: "")
        guard let name = currentWLWWMenu, name != other else { return }
        currentWLWWMenu = other
        announceWindowLevelName()
    }
}

// The sheet the MPR and CPR windows open to delete a window level preset
// (Shift with a preset of the menu). It is not part of the interface
// Window3DController.h declares: only those Swift subclasses ask for it.
extension Window3DController {
    /// Asks, in a sheet on the window, whether to delete the preset
    /// `menuString`; -deleteWLWW:returnCode:contextInfo: removes it on Delete
    /// and releases the name retained here.
    final func beginDeleteWLWWSheet(forPreset menuString: String) {
        guard let window else { return }
        HorosAlertPanel.begin(withTitle: NSLocalizedString("Delete a WL/WW preset", comment: ""),
                              message: String(format: NSLocalizedString("Are you sure you want to delete preset : '%@'?", comment: ""), menuString),
                              defaultButton: NSLocalizedString("Delete", comment: ""),
                              alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil,
                              modalFor: window) { [self] returnCode in
            // The sheet ends on the main thread.
            MainActor.assumeIsolated {
                let context = Unmanaged.passRetained(menuString as NSString).toOpaque()
                deleteWLWW(nil, returnCode: Int32(truncatingIfNeeded: returnCode), contextInfo: context)
            }
        }
    }
}

/// A window that keeps the name of the window level its own views show, by the
/// message its views send it; a window that does not answer it is told nothing.
@objc private protocol WindowLevelNameKeeping {
    @objc(setCurWLWWMenu:) optional func keepWindowLevelName(_ name: NSString?)
}

/// An image view announces the name of its window level, at the end of a press
/// or of a preset's hot key: the presets menus are told, and first the view's
/// own window when it keeps that name, since the notification does not say
/// which window announced. A press names the level only when it changed the
/// one it started from: a scroll, a zoom or a drawing leaves the window the
/// name it has, which the level may not find again (the default of the series,
/// on a resliced image that has none). A 2D viewer is told by its views while
/// the level changes, not here; a view without an image has no level to name.
@MainActor func announceWindowLevelPreset(_ name: String?, from view: DCMView, endingPress: Bool = false) {
    if let image = view.curDCM, !view.is2DViewer(), !endingPress || image.wl != view.startWL || image.ww != view.startWW {
        unsafeBitCast(view.windowController() as AnyObject?, to: WindowLevelNameKeeping?.self)?.keepWindowLevelName?(name as NSString?)
    }
    inputPost(.OsirixUpdateWLWWMenu, object: name)
}
