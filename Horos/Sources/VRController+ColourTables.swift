/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork


import Cocoa
import IsiXImaging
import IsiXPreferences
import IsiXVolumeRendering

/// The window level, colour table, opacity and shading of the VR window:
/// the menus of the presets in the preferences (WLWW3, CLUT, OPACITY), the
/// 16-bit CLUTs of the CLUT editor, the shading panel and the rendering mode.
extension VRController {

    // MARK: - Menus

    @objc(UpdateOpacityMenu:)
    public final func updateOpacityMenu(_ note: Notification!) {
        let sortedKeys = opacityTablePresets.names.sorted { $0.caseInsensitiveCompare($1) == .orderedAscending }
        guard let menu = opacityPopup()?.menu else { return }
        menu.removeAllItems()
        let linear = NSLocalizedString("Linear Table", comment: "")
        menu.addItem(withTitle: linear, action: #selector(applyOpacity(_:)), keyEquivalent: "")
        menu.addItem(withTitle: linear, action: #selector(applyOpacity(_:)), keyEquivalent: "")
        for key in sortedKeys {
            menu.addItem(withTitle: key, action: #selector(applyOpacity(_:)), keyEquivalent: "")
        }
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: NSLocalizedString("Add an Opacity Table", comment: ""), action: #selector(addOpacity(_:)), keyEquivalent: "")
        menu.item(at: 0)?.title = horos_curOpacityMenu ?? ""
    }

    @objc(UpdateWLWWMenu:)
    public final func updateWLWWMenu(_ note: Notification!) {
        let sortedKeys = windowLevelPresets.names.sorted { $0.caseInsensitiveCompare($1) == .orderedAscending }
        guard let menu = wlwwPopup()?.menu else { return }
        menu.removeAllItems()
        menu.addItem(withTitle: NSLocalizedString("Other", comment: ""), action: nil, keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Other", comment: ""), action: #selector(applyWLWW(_:)), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Default WL & WW", comment: ""), action: #selector(applyWLWW(_:)), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Full dynamic", comment: ""), action: #selector(applyWLWW(_:)), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        for (i, key) in sortedKeys.enumerated() {
            menu.addItem(withTitle: String(format: "%d - %@", Int32(i + 1), key), action: #selector(applyWLWW(_:)), keyEquivalent: "")
        }
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: NSLocalizedString("Add Current WL/WW", comment: ""), action: #selector(addCurrentWLWW(_:)), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Set WL/WW Manually", comment: ""), action: NSSelectorFromString("SetWLWW:"), keyEquivalent: "")
        menu.item(at: 0)?.title = horos_curWLWWMenu ?? ""
    }

    // MARK: - Fusion

    @IBAction @objc(blendingSlider:)
    public final func blendingSlider(_ sender: Any!) {
        let value = (sender as? NSControl)?.floatValue ?? 0
        vrView?.setBlendingFactor(value)
        blendingPercentage?.stringValue = String(format: "%0.0f%%", 100.0 * value / 256.0)
    }

    @objc(updateBlendingImage)
    public final func updateBlendingImage() {
        var alphaTable: UnsafeMutablePointer<UInt8>?, redTable: UnsafeMutablePointer<UInt8>?
        var greenTable: UnsafeMutablePointer<UInt8>?, blueTable: UnsafeMutablePointer<UInt8>?
        viewer2DStorage?.imageView()?.blendingColorTables(&alphaTable, &redTable, &greenTable, &blueTable)
        vrView?.setBlendingCLUT(redTable, greenTable, blueTable)
        var iwl: Float = 0, iww: Float = 0
        blendingControllerStorage?.imageView()?.getWLWW(&iwl, &iww)
        vrView?.setBlendingWLWW(iwl, iww)
    }

    // MARK: - Window level

    public override func setWLWW(_ wl: Float, _ ww: Float) {
        vrView?.setWLWW(wl, ww)
    }

    public override func getWLWW(_ wl: UnsafeMutablePointer<Float>!, _ ww: UnsafeMutablePointer<Float>!) {
        vrView?.getWLWW(wl, ww)
    }

    @IBAction @objc(ApplyWLWW:)
    public final func applyWLWW(_ sender: Any!) {
        var menuString = (sender as? NSMenuItem)?.title ?? ((sender as AnyObject?)?.value(forKey: "title") as? String) ?? ""
        if menuString != NSLocalizedString("Other", comment: "") && menuString != NSLocalizedString("Default WL & WW", comment: "")
            && menuString != NSLocalizedString("Full dynamic", comment: "") {
            menuString = WindowLevel.presetName(fromMenuTitle: menuString) ?? ""
        }
        applyWLWW(for: menuString)
        NotificationCenter.default.post(name: .OsirixUpdateWLWWMenu, object: horos_curWLWWMenu, userInfo: nil)
    }

    @objc(applyWLWWForString:)
    public final func applyWLWW(for menuString: String!) {
        let menuString: String = menuString ?? ""
        if menuString == NSLocalizedString("Other", comment: "") {
        } else if menuString == NSLocalizedString("Default WL & WW", comment: "") {
            let first = pixLists[0]?.object(at: 0) as? DCMPix
            vrView?.setWLWW(first?.savedWL ?? 0, first?.savedWW ?? 0)
        } else if menuString == NSLocalizedString("Full dynamic", comment: "") {
            vrView?.setWLWW(0, 0)
        } else if NSApplication.shared.currentEvent?.modifierFlags.contains(.shift) == true {
            if let window {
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
        } else {
            let value = windowLevelPresets[menuString]
            vrView?.setWLWW(Float(value?.level ?? 0), Float(value?.width ?? 0))
        }
        wlwwPopup()?.menu?.item(at: 0)?.title = menuString
        horos_curWLWWMenu = menuString
    }

    @objc(AddCurrentWLWW:)
    public final func addCurrentWLWW(_ sender: Any!) {
        var iwl: Float = 0, iww: Float = 0
        vrView?.getWLWW(&iwl, &iww)
        wl?.stringValue = WindowLevelText.string(for: Double(iwl))
        ww?.stringValue = WindowLevelText.string(for: Double(iww))
        newName?.stringValue = NSLocalizedString("Unnamed", comment: "")
        if let sheet = addWLWWWindow { window?.beginSheet(sheet, completionHandler: nil) }
    }

    // MARK: - Shading

    @IBAction
    public override final func applyShading(_ sender: Any!) {
        guard let dict = (shadingsPresetsController?.selectedObjects as NSArray?)?.lastObject as AnyObject? else { return }
        let ambient = floatValue(dict.value(forKey: "ambient"))
        let diffuse = floatValue(dict.value(forKey: "diffuse"))
        let specular = floatValue(dict.value(forKey: "specular"))
        let specularpower = floatValue(dict.value(forKey: "specularPower"))

        var sambient: Float = 0, sdiffuse: Float = 0, sspecular: Float = 0, sspecularpower: Float = 0
        vrView?.getShadingValues(&sambient, &sdiffuse, &sspecular, &sspecularpower)
        if sambient != ambient || sdiffuse != diffuse || sspecular != specular || sspecularpower != specularpower {
            vrView?.setShadingValues(ambient, diffuse, specular, specularpower)
            horosShowShadingValues(.init(ambient: ambient, diffuse: diffuse, specular: specular, specularPower: specularpower))
            vrView?.needsDisplay = true
        }
    }

    /// The shading values beside the Shading check box, written the same way
    /// when the window opens, on Revert Series, for a shading preset and for a
    /// change in the shading panel (ShadingValuesText.localized). The
    /// endoscopy, a subclass, writes them through here too.
    final func horosShowShadingValues(_ values: VolumeRenderingOpening.ShadingValues) {
        shadingValues?.stringValue = ShadingValuesText.localized(values)
    }

    /// The shading preset whose values the view has, selected in the panel.
    @objc(findShadingPreset:)
    public final func findShadingPreset(_ sender: Any!) {
        var ambient: Float = 0, diffuse: Float = 0, specular: Float = 0, specularpower: Float = 0
        vrView?.getShadingValues(&ambient, &diffuse, &specular, &specularpower)
        for case let dict as AnyObject in (shadingsPresetsController?.arrangedObjects as? NSArray) ?? NSArray() {
            if ambient == floatValue(dict.value(forKey: "ambient")) && diffuse == floatValue(dict.value(forKey: "diffuse"))
                && specular == floatValue(dict.value(forKey: "specular")) && specularpower == floatValue(dict.value(forKey: "specularPower")) {
                shadingsPresetsController?.setSelectedObjects([dict])
                break
            }
        }
    }

    @IBAction @objc(editShadingValues:)
    public final func editShadingValues(_ sender: Any!) {
        shadingPanel?.makeKeyAndOrderFront(self)
        findShadingPreset(self)
    }

    /// -floatValue of a number or a string, 0 for anything else.
    final func floatValue(_ value: Any?) -> Float {
        if let number = value as? NSNumber { return number.floatValue }
        if let string = value as? NSString { return string.floatValue }
        return 0
    }

    // MARK: - Colour and opacity tables

    final func isBlackWhiteInverse(_ name: String?) -> Bool {
        name == NSLocalizedString("B/W Inverse", comment: "") || name == "B/W Inverse"
    }

    public override func applyCLUTString(_ str: String!) {
        let previousColorName = horos_curCLUTMenu ?? ""
        guard var str else { return }

        opacityPopup()?.isEnabled = true
        clutOpacityView?.cleanup()
        if clutOpacityDrawerOutlet?.isOpen == true { clutOpacityDrawerOutlet?.close() }

        applyOpacityString(horos_curOpacityMenu)

        let presets = colourTablePresets
        if !presets.contains(str) { str = NSLocalizedString("No CLUT", comment: "") }
        horos_curCLUTMenu = str

        if str == NSLocalizedString("No CLUT", comment: "") {
            vrView?.setCLUT(nil, nil, nil)
            if isBlackWhiteInverse(previousColorName) {
                vrView?.changeColor(with: NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 1))
            }
            NotificationCenter.default.post(name: .OsirixUpdateCLUTMenu, object: horos_curCLUTMenu, userInfo: nil)
            clutPopup()?.menu?.item(at: 0)?.title = str
        } else if let aCLUT = presets[str] {
            var (red, green, blue) = aCLUT.bytes
            vrView?.setCLUT(&red, &green, &blue)
            if isBlackWhiteInverse(horos_curCLUTMenu) {
                vrView?.changeColor(with: NSColor(deviceRed: 1, green: 1, blue: 1, alpha: 1))
            } else if isBlackWhiteInverse(previousColorName) {
                vrView?.changeColor(with: NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 1))
            }
            NotificationCenter.default.post(name: .OsirixUpdateCLUTMenu, object: horos_curCLUTMenu, userInfo: nil)
            clutPopup()?.menu?.item(at: 0)?.title = horos_curCLUTMenu ?? ""
        }
    }

    public override func applyOpacityString(_ str: String!) {
        // The linear table, or the table volume rendering opens with, of a state
        // or a preset saved when a language had its own words for it: under the
        // name the menu lists, by which the presets have the second.
        guard let str = AnyLanguage.tableName(stored: str) else { return }
        let table = opacityTable(named: str)
        horos_curOpacityMenu = table.name
        vrView?.setOpacity(table.points)
        NotificationCenter.default.post(name: .OsirixUpdateOpacityMenu, object: horos_curOpacityMenu, userInfo: nil)
        opacityPopup()?.menu?.item(at: 0)?.title = table.name
    }

    /// The opacity table the window and the previews of its presets draw for
    /// `name`: the stored one, or the linear one, which has no points and is
    /// not stored, when that is its name or when there is none of that name (a
    /// table deleted since). Neither keeps the table it had before.
    final func opacityTable(named name: String?) -> (name: String, points: [String]) {
        if let name, AnyLanguage.says(name, "Linear Table") { return (name, []) }
        if let name, let stored = opacityTablePresets[name] { return (name, stored.storedPoints) }
        return (NSLocalizedString("Linear Table", comment: ""), [])
    }

    @IBAction @objc(AddOpacity:)
    public final func addOpacity(_ sender: Any!) {
        if let aCLUT = colourTablePresets[horos_curCLUTMenu] {
            var (red, green, blue) = aCLUT.bytes
            opacityView?.setCurrentCLUT(&red, &green, &blue)
        }
        opacityName?.stringValue = NSLocalizedString("Unnamed", comment: "")
        if let sheet = addOpacityWindow { window?.beginSheet(sheet, completionHandler: nil) }
    }

    // MARK: - Mode, orientation, rendering

    @IBAction @objc(setModeIndex:)
    public final func setModeIndex(_ val: Int) {
        applyVolumeMode(val)
    }

    @IBAction @objc(setMode:)
    public final func setMode(_ sender: Any!) {
        if let popup = sender as? NSPopUpButton { applyVolumeMode(popup.selectedItem?.tag ?? 0) }
        else if let matrix = sender as? NSMatrix { applyVolumeMode(matrix.selectedCell()?.tag ?? 0) }
        else { applyVolumeMode((sender as AnyObject?)?.tag ?? 0) }
    }

    private func applyVolumeMode(_ selected: Int) {
        if selected == 5 || selected == 6 {
            modePopup?.selectItem(withTag: vrView?.cinematic != nil ? 4 : (modeMatrix?.selectedCell()?.tag ?? 0))
            if selected == 5 { vrView?.showVolumeStructures(self) }
            else { vrView?.showVolumeMeasurement(self) }
            return
        }
        let tag = selected == 4 ? 0 : selected
        modeMatrix?.selectCell(withTag: tag)
        modePopup?.selectItem(withTag: selected)
        vrView?.cinematic = selected == 4 ? CinematicDisplay() : nil
        vrView?.setMode(tag)
        vrView?.setBlendingMode(tag)
        if tag == 1 {
            renderingModeStorage = "MIP"
            shadingCheck?.isEnabled = false
        } else {
            renderingModeStorage = "VR"
            shadingCheck?.isEnabled = true
        }
    }

    @IBAction @objc(setOrientation:)
    public final func setOrientation(_ sender: Any!) {
        switch (sender as? NSMatrix)?.selectedCell()?.tag ?? ((sender as AnyObject?)?.selectedCell?()?.tag ?? -1) {
        case 0: vrView?.axView(self)
        case 1: vrView?.coView(self)
        case 2: vrView?.saView(self)
        case 3: vrView?.saViewOpposite(self)
        default: break
        }
    }

    @objc(bestRendering:)
    public final func bestRendering(_ sender: Any!) {
        vrView?.bestRendering(sender)
    }

    // MARK: - 16-bit CLUTs

    @objc(curCLUTMenu)
    public final func curCLUTMenu() -> String! { horos_curCLUTMenu }

    @objc(setCurCLUTMenu:)
    public final func setCurCLUTMenu(_ clut: String!) {
        horos_curCLUTMenu = clut
        clutPopup()?.menu?.item(at: 0)?.title = horos_curCLUTMenu ?? ""
    }

    /// The 16-bit CLUT editor, open on the volume's histogram, or closed.
    @IBAction @objc(showCLUTOpacityPanel:)
    public final func showCLUTOpacityPanel(_ sender: Any!) {
        if let first = pixLists[0]?.object(at: 0) as? DCMPix {
            clutOpacityView?.setVolumePointer(first.fImage, width: Int32(truncatingIfNeeded: first.pwidth),
                                              height: Int32(truncatingIfNeeded: first.pheight),
                                              numberOfSlices: Int32(truncatingIfNeeded: pixLists[0]?.count ?? 0))
        }
        computeMinMax()
        clutOpacityView?.setHUmin(minimumValueStorage, HUmax: maximumValueStorage)

        clutOpacityView?.window?.backgroundColor = .black
        if let drawer = clutOpacityDrawerOutlet {
            drawer.trailingOffset = drawer.leadingOffset
            if drawer.isClosed {
                drawer.open(onEdge: .minY)
            } else {
                drawer.close()
            }
        }
        clutOpacityView?.callComputeHistogram()
        clutOpacityView?.addCurveIfNeeded()
        clutOpacityView?.updateView()
        clutOpacityView?.setCLUTtoVRView(false)
        if vrView?.advancedCLUT() != true { setCurCLUTMenu(NSLocalizedString("16-bit CLUT", comment: "")) }
        opacityPopup()?.isEnabled = false
    }

    /// A saved 16-bit CLUT from its menu item, or with Shift, its deletion.
    @objc(loadAdvancedCLUTOpacity:)
    public final func loadAdvancedCLUTOpacity(_ sender: Any!) {
        let title = ((sender as AnyObject?)?.value(forKey: "title") as? String) ?? ""
        if NSApplication.shared.currentEvent?.modifierFlags.contains(.shift) == true {
            if let window, clutOpacityView?.savedCLUTFolder?.holds(title) != true {
                HorosAlertPanel.begin(withTitle: NSLocalizedString("Remove a Color Look Up Table", comment: ""),
                                      message: String(format: NSLocalizedString("The CLUT “%@” comes with the application and cannot be deleted.", comment: "Alert of the 3D window when a 16-bit CLUT of the application is chosen with Shift; %@ is its name"), title),
                                      defaultButton: nil, alternateButton: nil, otherButton: nil, modalFor: window)
            } else if let window {
                HorosAlertPanel.begin(withTitle: NSLocalizedString("Remove a Color Look Up Table", comment: ""),
                                      message: String(format: NSLocalizedString("Are you sure you want to delete this CLUT : '%@'", comment: ""), title),
                                      defaultButton: NSLocalizedString("Delete", comment: ""),
                                      alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil,
                                      modalFor: window) { [self] returnCode in
                    // The sheet ends on the main thread.
                    MainActor.assumeIsolated {
                        delete16BitCLUT(title, returnCode: Int32(truncatingIfNeeded: returnCode))
                    }
                }
            }
            NotificationCenter.default.post(name: .OsirixUpdateCLUTMenu, object: horos_curCLUTMenu, userInfo: nil)
        } else {
            clutOpacityView?.loadFromFile(withName: title)
            horos_curCLUTMenu = title
            clutOpacityView?.setCLUTtoVRView(false)
            clutOpacityView?.updateView()
            setCurCLUTMenu(title)
            opacityPopup()?.isEnabled = false
        }
    }

    /// The colour tables' menu, followed by the 16-bit CLUTs of the database's
    /// folder and of the application's, and the 16-bit CLUT editor.
    public override func updateCLUTMenu(_ note: Notification!) {
        super.updateCLUTMenu(note)

        // path 1 : /Horos Data/CLUTs/
        let path = browserWindowGraph?.database?.clutsDirPath() ?? ""
        // path 2 : /resources_bundle_path/CLUTs/
        let bundlePath = ((Bundle.main.resourcePath ?? "") as NSString).appendingPathComponent((path as NSString).lastPathComponent)

        var clutArray: [String] = []
        for folder in [path, bundlePath] {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else { continue }
            for item in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where !item.isEmpty && !item.hasPrefix(".") {
                let name = (item as NSString).deletingPathExtension
                if CLUTOpacityView.presetFromFile(withName: name) != nil {
                    clutArray.append(name)
                }
            }
        }
        clutArray.sort { $0.caseInsensitiveCompare($1) == .orderedAscending }

        guard let menu = clutPopup()?.menu else { return }
        menu.insertItem(withTitle: NSLocalizedString("8-bit CLUTs", comment: ""), action: NSSelectorFromString("noAction:"),
                        keyEquivalent: "", at: 3)
        if !clutArray.isEmpty {
            menu.insertItem(NSMenuItem.separator(), at: menu.numberOfItems - 2)
            menu.insertItem(withTitle: NSLocalizedString("16-bit CLUTs", comment: ""), action: NSSelectorFromString("noAction:"),
                            keyEquivalent: "", at: menu.numberOfItems - 2)
            for name in clutArray {
                let item = menu.insertItem(withTitle: name, action: #selector(loadAdvancedCLUTOpacity(_:)), keyEquivalent: "",
                                           at: menu.numberOfItems - 2)
                if vrView?.isRGB() == true { item.isEnabled = false }
            }
        }
        let item = menu.addItem(withTitle: NSLocalizedString("16-bit CLUT Editor", comment: ""),
                                action: #selector(showCLUTOpacityPanel(_:)), keyEquivalent: "")
        if (pixLists[0]?.object(at: 0) as? DCMPix)?.isRGB == true { item.isEnabled = false }
    }

    /// The end of the deletion sheet of a 16-bit CLUT: its file goes.
    @objc(delete16BitCLUT:returnCode:contextInfo:)
    public final func delete16BitCLUT(_ sheet: NSWindow!, returnCode: Int32, contextInfo: UnsafeMutableRawPointer!) {
        let name = contextInfo.map { Unmanaged<NSString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""
        delete16BitCLUT(name, returnCode: returnCode)
    }

    final func delete16BitCLUT(_ name: String, returnCode: Int32) {
        guard returnCode == 1, vrView?.isRGB() != true, let folder = clutOpacityView?.savedCLUTFolder else { return }
        do {
            try folder.delete(name)
            // The volume keeps the curves, which are no longer those of a saved CLUT.
            if horos_curCLUTMenu == name { horos_curCLUTMenu = NSLocalizedString("16-bit CLUT", comment: "") }
        } catch {
            if let window {
                HorosAlertPanel.begin(withTitle: NSLocalizedString("The CLUT could not be deleted", comment: "Title of an alert of the 3D window, followed by the system's reason"),
                                      message: error.localizedDescription, defaultButton: nil, alternateButton: nil, otherButton: nil, modalFor: window)
            }
        }
        NotificationCenter.default.post(name: .OsirixUpdateCLUTMenu, object: horos_curCLUTMenu, userInfo: nil)
    }
}

extension ShadingValuesText {
    /// The shading values in the user's language and region, as every 3D
    /// window writes them beside its Shading check box (VR, endoscopy, MPR):
    /// the catalog's text, two decimals and the region's decimal separator.
    static func localized(_ values: VolumeRenderingOpening.ShadingValues) -> String {
        string(values, template: NSLocalizedString("Ambient: %1$@\nDiffuse: %2$@\nSpecular: %3$@/%4$@",
                                                   comment: "The shading values beside the Shading check box of the 3D windows, three short lines: the ambient, diffuse and specular coefficients, and after the slash the specular power; the numbers come written with the region's decimal separator"))
    }
}
