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
 OsiriX project.
 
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
import PreferencePanes

/// The Protocols preference pane: hanging protocols per modality, kept in the
/// HANGINGPROTOCOLS default.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// the xib's outlets, actions and bindings are those of the former class.
// Main actor: a preferences pane, which the preferences window creates, shows
// and hides on the main thread. Its NSPreferencePane overrides, nonisolated in
// the SDK, run their bodies on the main actor through assumeMainActor.
@MainActor
@objc(OSIHangingPreferencePanePref)
public final class OSIHangingPreferencePanePref: NSPreferencePane {
    // Stored properties are object references or scalars only, hence NSString
    // rather than String: tools/probe-hanging-protocols.m makes the pane with
    // class_createInstance, which zeroes them without running an initializer,
    // and reads the `hangingProtocols` instance variable by name.

    /// The copy of HANGINGPROTOCOLS the pane edits.
    private var hangingProtocols: NSMutableDictionary?
    /// What is stored cannot be edited, so it is not written back.
    private var hangingProtocolsUnusable = false

    @IBOutlet var mainWindow: NSWindow?
    @IBOutlet var windowsTilingPopup: NSMenu?
    @IBOutlet var imageTilingPopup: NSMenu?
    @IBOutlet var WLWWPopup: NSMenu?
    @IBOutlet var arrayController: NSArrayController?

    /// Retained by the former class as well, so the sheet outlives the nib's array.
    @IBOutlet var addWLWWWindow: NSWindow?
    @IBOutlet var newHangingProtocolButton: NSButton?

    private var currentWLWWProtocol: NSMutableDictionary?
    /// The presets the WL/WW menu lists, by which the protocols hold their tags.
    private var presetMenu: HangingProtocolPresetMenu?
    /// The pane is writing the tags itself: nobody chose an item.
    private var writingTags = false
    /// The token of the notice that a preference changed, a preset made in a viewer included.
    private var presetsObserver: NSObjectProtocol?
    /// The protocols the table showed when its WL/WW menus last changed.
    private var shownProtocols: NSArray?
    /// The nib's top-level objects.
    private var _tlos: NSArray?

    /// Bound in the xib; its setter also announces `currentHangingProtocol`.
    @objc public dynamic var modalityForHangingProtocols: NSString? {
        willSet {
            _ = paneWindow?.makeFirstResponder(nil)
            willChangeValue(forKey: "currentHangingProtocol")
        }
        didSet {
            didChangeValue(forKey: "currentHangingProtocol")
        }
    }

    /// Atomic and retained in the former header.
    @objc public dynamic var WLWWNewName: NSString?
    @objc public dynamic var WLnew: NSNumber?
    @objc public dynamic var WWnew: NSNumber?

    public override init(bundle: Bundle) {
        // The former -initWithBundle: called -[super init]: the pane loads its
        // nib from the main bundle.
        super.init()
        assumeMainActor(self) { $0.finishInitOnMainActor() }
    }

    private func finishInitOnMainActor() {
        var topLevelObjects: NSArray?
        instantiatePaneNib(named: "OSIHangingPreferencePanePref", topLevelObjects: &topLevelObjects)
        _tlos = topLevelObjects

        if let contentView = mainWindow?.contentView {
            mainView = contentView
        }
        mainViewDidLoad()

        // Windows/Image/WLWW menus
        let tilingMenu = AppController.shared()?.imageTilingMenu()

        windowsTilingPopup?.removeAllItems()
        imageTilingPopup?.removeAllItems()

        for item in tilingMenu?.items ?? [] {
            windowsTilingPopup?.addItem(item.copy() as! NSMenuItem)
            imageTilingPopup?.addItem(item.copy() as! NSMenuItem)
        }

        windowsTilingPopup?.addItem(NSMenuItem.separator())
        windowsTilingPopup?.addItem(withTitle: NSLocalizedString("All series", comment: ""), action: nil, keyEquivalent: "")
        windowsTilingPopup?.items.last?.tag = 1000

        for item in windowsTilingPopup?.items ?? [] {
            item.action = nil
        }

        for item in imageTilingPopup?.items ?? [] {
            item.action = nil
        }

        buildWLWWMenu()
    }

    deinit {
        NSLog("dealloc OSIHangingPreferencePanePref")
    }

    /// The pane's window. `mainView` is declared nonnull, but it is nil in a
    /// pane made without its nib (tools/probe-hanging-protocols.m).
    private var paneWindow: NSWindow? {
        let view: NSView? = mainView
        return view?.window
    }

    // MARK: - WL/WW menu tags

    @objc(convertWLWWToMenuTag:)
    public class func convertWLWWToMenuTag(_ hangingProtocol: NSMutableDictionary?) {
        guard let hangingProtocol else { return }
        tag(hangingProtocol, by: HangingProtocolPresetMenu(in: UserDefaults.standard))
    }

    @objc(convertMenuTagToWLWW:)
    public class func convertMenuTagToWLWW(_ hangingProtocol: NSMutableDictionary?) {
        guard let hangingProtocol else { return }
        untag(hangingProtocol, by: HangingProtocolPresetMenu(in: UserDefaults.standard))
    }

    /// Gives a protocol the tag of the item that shows its window.
    private static func tag(_ hangingProtocol: NSMutableDictionary, by menu: HangingProtocolPresetMenu) {
        let tag = menu.tag(level: floatValue(hangingProtocol.object(forKey: "WL")), width: floatValue(hangingProtocol.object(forKey: "WW")))
        hangingProtocol.setObject(NSNumber(value: tag), forKey: "WLWW" as NSString)
    }

    /// Gives a protocol the window of its tag in `menu`, and takes the tag away.
    private static func untag(_ hangingProtocol: NSMutableDictionary, by menu: HangingProtocolPresetMenu) {
        guard let stored = hangingProtocol.object(forKey: "WLWW") else { return }

        switch integerValue(stored) {
        case HangingProtocolPresetMenu.defaultTag:
            hangingProtocol.setObject(NSNumber(value: Int32(0)), forKey: "WL" as NSString)
            hangingProtocol.setObject(NSNumber(value: Int32(0)), forKey: "WW" as NSString)
        case HangingProtocolPresetMenu.fullDynamicTag:
            hangingProtocol.setObject(NSNumber(value: Int32(1)), forKey: "WL" as NSString)
            hangingProtocol.setObject(NSNumber(value: Int32(1)), forKey: "WW" as NSString)
        case let tag:
            // «Other» is a window that is no preset's, which only the protocol
            // keeps; an entry that is no window leaves it as it is too.
            if let preset = menu.preset(ofTag: tag) { setWindow(preset, of: hangingProtocol) }
        }
        hangingProtocol.removeObject(forKey: "WLWW")
    }

    private static func setWindow(_ preset: WindowLevelPreset, of hangingProtocol: NSMutableDictionary) {
        hangingProtocol.setObject(NSNumber(value: preset.level), forKey: "WL" as NSString)
        hangingProtocol.setObject(NSNumber(value: preset.width), forKey: "WW" as NSString)
    }

    /// The protocols being edited, of every modality.
    private var editedProtocols: [NSMutableDictionary] {
        (hangingProtocols?.allValues ?? []).flatMap { list in ((list as? NSArray) ?? NSArray()).compactMap { $0 as? NSMutableDictionary } }
    }

    /// Changes tags of protocols without taking it for a choice in the menu.
    private func writeTags(_ change: () -> Void) {
        let writing = writingTags
        writingTags = true
        change()
        writingTags = writing
    }

    /// Lists the presets as they are now, and takes every protocol of every
    /// modality to the item that shows its window there.
    private func listPresets() {
        let menu = HangingProtocolPresetMenu(in: UserDefaults.standard)
        let former = presetMenu
        presetMenu = menu
        guard let former, former != menu else { return }

        writeTags {
            for hangingProtocol in editedProtocols {
                guard let stored = hangingProtocol.object(forKey: "WLWW") else { continue }
                let tag = integerValue(stored)
                let carried = menu.carry(tag, from: former, level: floatValue(hangingProtocol.object(forKey: "WL")),
                                         width: floatValue(hangingProtocol.object(forKey: "WW")))
                if let preset = carried.preset { OSIHangingPreferencePanePref.setWindow(preset, of: hangingProtocol) }
                if carried.tag != tag { hangingProtocol.setValue(NSNumber(value: carried.tag), forKey: "WLWW") }
            }
        }
    }

    /// A preference changed: a preset may have been made, changed or removed in a viewer.
    private func preferencesChanged() {
        guard let presetMenu, presetMenu != HangingProtocolPresetMenu(in: UserDefaults.standard) else { return }
        buildWLWWMenu()
    }

    @objc(AddCurrentWLWW:)
    public func AddCurrentWLWW(_ sender: NSMutableDictionary?) {
        WLWWNewName = NSLocalizedString("Unnamed", comment: "") as NSString

        currentWLWWProtocol = sender

        // Swift cannot pass a nil window; the pane always has one once it is shown.
        if let addWLWWWindow, let window = paneWindow {
            window.beginSheet(addWLWWWindow, completionHandler: nil)
        }
    }

    @IBAction public func endNameWLWW(_ sender: Any?) {
        _ = addWLWWWindow?.makeFirstResponder(nil)

        let tag = (sender as? NSView)?.tag ?? (sender as? NSMenuItem)?.tag ?? 0

        if tag != 0 { // User clicks OK Button
            guard let WLnew, let WWnew else {
                _ = runAlertPanel(.critical, NSLocalizedString("WL / WW Error", comment: ""), NSLocalizedString("Provide values for WL and WW.", comment: ""), NSLocalizedString("OK", comment: ""), nil)
                return
            }

            let iwl = WLnew.floatValue
            var iww = WWnew.floatValue
            if iww < 1 { iww = 1 }

            if let name = WLWWNewName, name.length > 0 {
                let presetsDict = (UserDefaults.standard.dictionary(forKey: "WLWW3") as NSDictionary?)?.mutableCopy() as? NSMutableDictionary

                if presetsDict?.value(forKey: name as String) != nil {
                    if runAlertPanel(.informational, NSLocalizedString("WL / WW", comment: ""), NSLocalizedString("Another WL/WW setting with this name already exists. Are you sure you want to replace it with this one?", comment: ""), NSLocalizedString("OK", comment: ""), NSLocalizedString("Cancel", comment: "")) != alertDefaultReturn {
                        return
                    }
                }

                presetsDict?.setObject(NSArray(objects: NSNumber(value: iwl), NSNumber(value: iww)), forKey: name)
                UserDefaults.standard.set(presetsDict, forKey: "WLWW3")

                buildWLWWMenu()

                currentWLWWProtocol?.setValue(NSNumber(value: iwl), forKey: "WL")
                currentWLWWProtocol?.setValue(NSNumber(value: iww), forKey: "WW")

                writeTags {
                    currentWLWWProtocol?.setValue(NSNumber(value: presetMenu?.tag(ofPreset: name as String) ?? HangingProtocolPresetMenu.otherTag), forKey: "WLWW")
                }
            } else {
                _ = runAlertPanel(.critical, NSLocalizedString("WL / WW Error", comment: ""), NSLocalizedString("Provide a name for this setting.", comment: ""), NSLocalizedString("OK", comment: ""), nil)
                return
            }
        } else {
            currentWLWWProtocol?.setValue(NSNumber(value: Int32(0)), forKey: "WL")
            currentWLWWProtocol?.setValue(NSNumber(value: Int32(0)), forKey: "WW")
            currentWLWWProtocol?.setValue(NSNumber(value: Int32(100)), forKey: "WLWW") // Default
        }

        addWLWWWindow?.orderOutAndEndSheet(returnCode: NSApplication.ModalResponse(rawValue: tag))

        currentWLWWProtocol = nil
    }

    /// Bound in the xib (`self.currentHangingProtocol`): the protocols of the
    /// selected modality, the very array the pane edits.
    @objc public var currentHangingProtocol: NSArray? {
        guard let modality = modalityForHangingProtocols else { return nil }
        let a = hangingProtocols?.object(forKey: modality) as? NSArray

        for case let d as NSMutableDictionary in a ?? NSArray() {
            if intValue(d.value(forKey: "NumberOfComparativeToDisplay")) <= 0 {
                d.setValue(NSNumber(value: Int32(1)), forKey: "NumberOfComparativeToDisplay")
            }
        }

        return a
    }

    @objc public func buildWLWWMenu() {
        listPresets()

        WLWWPopup?.removeAllItems()

        WLWWPopup?.addItem(withTitle: NSLocalizedString("Default WL & WW", comment: ""), action: nil, keyEquivalent: "")
        lastWLWWItem?.tag = HangingProtocolPresetMenu.defaultTag

        WLWWPopup?.addItem(withTitle: NSLocalizedString("Full dynamic", comment: ""), action: nil, keyEquivalent: "")
        lastWLWWItem?.tag = HangingProtocolPresetMenu.fullDynamicTag

        WLWWPopup?.addItem(withTitle: NSLocalizedString("Other", comment: ""), action: nil, keyEquivalent: "")
        lastWLWWItem?.tag = HangingProtocolPresetMenu.otherTag

        WLWWPopup?.addItem(NSMenuItem.separator())

        for (index, name) in (presetMenu?.names ?? []).enumerated() {
            WLWWPopup?.addItem(withTitle: name, action: nil, keyEquivalent: "")
            lastWLWWItem?.tag = index + 1
        }

        // The nib's columns were drawn for the English headers and items ("Default WL & WW" in 150 points): where
        // a translation or a preset's name needs more, the column takes it from the columns with room to spare.
        if let table = protocolsTable {
            PaneFit.fitColumns(of: table)
            table.needsDisplay = true
        }
    }

    /// The table of the protocols, whose WLWW column shows the WL/WW menu.
    private var protocolsTable: NSTableView? {
        func find(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("WLWW")) != nil {
                return table
            }
            for child in view.subviews {
                if let table = find(child) { return table }
            }
            return nil
        }
        let root: NSView? = mainView
        return root.flatMap(find)
    }

    private var lastWLWWItem: NSMenuItem? {
        guard let WLWWPopup else { return nil }
        return WLWWPopup.item(at: WLWWPopup.items.count - 1)
    }

    /// The end of the sheet that confirms a preset's removal. `contextInfo` is
    /// the preset's name, retained by the caller as the former class did.
    @objc(deleteWLWW:returnCode:contextInfo:)
    public func deleteWLWW(_ sheet: NSWindow?, returnCode: Int32, contextInfo: UnsafeMutableRawPointer?) {
        guard let contextInfo else { return }
        let name = Unmanaged<NSString>.fromOpaque(contextInfo).takeRetainedValue()

        if returnCode == 1 {
            let presetsDict = (UserDefaults.standard.dictionary(forKey: "WLWW3") as NSDictionary?)?.mutableCopy() as? NSMutableDictionary

            // The protocols that use it go to the default window before it leaves
            // the menu; every other one keeps its preset when the menu changes.
            if let tag = presetMenu?.tag(ofPreset: name as String) {
                writeTags {
                    for p in editedProtocols where integerValue(p.value(forKey: "WLWW")) == tag {
                        p.setValue(NSNumber(value: Int32(0)), forKey: "WL")
                        p.setValue(NSNumber(value: Int32(0)), forKey: "WW")
                        p.setValue(NSNumber(value: HangingProtocolPresetMenu.defaultTag), forKey: "WLWW")
                    }
                }
            }

            presetsDict?.removeObject(forKey: name)
            UserDefaults.standard.set(presetsDict, forKey: "WLWW3")

            buildWLWWMenu()
        }
    }

    public override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        assumeMainActor((self, keyPath, object, change, context)) { $0.0.observeValueOnMainActor(forKeyPath: $0.1, of: $0.2, change: $0.3, context: $0.4) }
    }

    private func observeValueOnMainActor(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if keyPath == "arrangedObjects.WLWW" && !shownProtocolsChanged() && !writingTags {
            for case let d as NSMutableDictionary in arrayController?.selectedObjects ?? [] {
                let tag = intValue(d.value(forKey: "WLWW"))

                if tag == 0 {
                    AddCurrentWLWW(d)
                }

                if tag != 0 && tag != 100 && tag != 101 {
                    if NSApplication.shared.currentEvent?.modifierFlags.contains(.shift) ?? false { // Delete
                        if let name = presetMenu?.name(ofTag: Int(tag)) {
                            beginDeleteSheet(name as NSString)
                        }
                    }
                }
            }
        }

        if keyPath == "arrangedObjects.Study Description" {
            for case let d as NSMutableDictionary in arrayController?.selectedObjects ?? [] {
                if (arrayController?.arrangedObjects as? NSArray)?.index(of: d) == 0 {
                    let description = d.value(forKey: "Study Description")
                    if !isEqualString(description, NSLocalizedString("Default", comment: "")) && !isEqualString(description, "Default") {
                        _ = runAlertPanel(.critical, NSLocalizedString("Default Protocol", comment: ""), NSLocalizedString("Default protocol cannot be renamed", comment: ""), NSLocalizedString("OK", comment: ""), nil)

                        d.setValue(NSLocalizedString("Default", comment: ""), forKey: "Study Description")
                    }
                }
            }
        }
    }

    /// Whether the table shows other protocols than at the last call: another
    /// modality, a protocol added or removed, another order. The array
    /// controller reports it as it reports an item chosen in a WL/WW menu, and
    /// a protocol that is on «Other» already must not ask for its values then:
    /// cancelling that sheet would give it the default window.
    @discardableResult
    private func shownProtocolsChanged() -> Bool {
        let shown = (arrayController?.arrangedObjects as? NSArray).map { NSArray(array: $0) } ?? NSArray()
        let before = shownProtocols
        shownProtocols = shown
        guard let before, before.count == shown.count else { return true }
        return (0..<shown.count).contains { before.object(at: $0) as AnyObject !== shown.object(at: $0) as AnyObject }
    }

    /// NSBeginAlertSheet(…, self, @selector(deleteWLWW:returnCode:contextInfo:), NULL, [name retain], …),
    /// which Swift cannot call: it is variadic.
    private func beginDeleteSheet(_ name: NSString) {
        let alert = legacyAlert(.warning, NSLocalizedString("Remove a WL/WW preset", comment: ""),
                                String(format: NSLocalizedString("Are you sure you want to delete preset : '%@'?", comment: ""), name),
                                NSLocalizedString("Delete", comment: ""), NSLocalizedString("Cancel", comment: ""))
        let contextInfo = Unmanaged.passRetained(name).toOpaque()
        if let window = paneWindow {
            alert.beginSheetModal(for: window) { response in
                self.deleteWLWW(alert.window, returnCode: legacyReturn(response), contextInfo: contextInfo)
            }
        } else {
            deleteWLWW(nil, returnCode: legacyReturn(alert.runModal()), contextInfo: contextInfo)
        }
    }

    public override func mainViewDidLoad() {
    }

    @IBAction public func newHangingProtocol(_ sender: Any?) {
        let modality = modalityForHangingProtocols
        let list = modality.flatMap { hangingProtocols?.object(forKey: $0) } as? NSMutableArray

        let hangingProtocol = NSMutableDictionary()
        hangingProtocol.setObject(String(format: "%@ %d", NSLocalizedString("Character String", comment: ""), Int32(truncatingIfNeeded: list?.count ?? 0)), forKey: "Study Description" as NSString)
        hangingProtocol.setObject(NSNumber(value: Int32(0)), forKey: "WindowsTiling" as NSString)
        hangingProtocol.setObject(NSNumber(value: Int32(0)), forKey: "ImageTiling" as NSString)
        hangingProtocol.setObject(NSNumber(value: true), forKey: "Sync" as NSString)
        hangingProtocol.setObject(NSNumber(value: true), forKey: "Propagate" as NSString)
        hangingProtocol.setObject(NSNumber(value: Int32(0)), forKey: "WL" as NSString) // Default WL/WW
        hangingProtocol.setObject(NSNumber(value: Int32(0)), forKey: "WW" as NSString)
        hangingProtocol.setObject(NSNumber(value: Int32(100)), forKey: "WLWW" as NSString)
        hangingProtocol.setObject(NSNumber(value: Int32(1)), forKey: "NumberOfComparativeToDisplay" as NSString)

        willChangeValue(forKey: "currentHangingProtocol")
        list?.add(hangingProtocol)
        didChangeValue(forKey: "currentHangingProtocol")
    }

    @objc(deleteSelectedRow:)
    public func deleteSelectedRow(_ sender: Any?) {
        if runAlertPanel(.informational, NSLocalizedString("Delete Protocol", comment: ""), NSLocalizedString("Are you sure you want to delete the selected protocol?", comment: ""), NSLocalizedString("OK", comment: ""), NSLocalizedString("Cancel", comment: "")) == alertDefaultReturn {
            let modality = modalityForHangingProtocols
            let list = modality.flatMap { hangingProtocols?.object(forKey: $0) } as? NSMutableArray

            willChangeValue(forKey: "currentHangingProtocol")
            list?.removeObject(at: (sender as? NSTableView)?.selectedRow ?? 0)
            didChangeValue(forKey: "currentHangingProtocol")
        }
    }

    public override func willSelect() {
        assumeMainActor(self) { $0.willSelectOnMainActor() }
    }

    private func willSelectOnMainActor() {
        // The protocols are edited in a copy that is mutable at every level and shares
        // nothing with what NSUserDefaults holds. It was made by a recursive
        // copy in Nitrogen; Core Foundation makes the same copy of a property list.
        // The copy of the previous visit is released here: the pane lives as long as
        // the application, and each return to it kept one more.
        hangingProtocols = nil
        hangingProtocolsUnusable = false
        // The pane outlives its visits: the presets may have changed since the last one.
        buildWLWWMenu()

        let saved = UserDefaults.standard.object(forKey: "HANGINGPROTOCOLS")
        if let saved = saved as? NSDictionary {
            hangingProtocols = OSIHangingPreferencePanePref.mutableDeepCopy(saved)
        }
        if hangingProtocols == nil {
            // Missing, not a dictionary, or not a property list the copy can take: a
            // value this pane cannot have written. It is shown as the registered
            // protocols and is not written back, so leaving the pane does not replace
            // it (the old copy raised on it or wrote it over).
            if let saved {
                NSLog("---- HANGINGPROTOCOLS holds %@, which the Protocols pane cannot edit; it is left as it is", NSStringFromClass(type(of: saved as AnyObject)))
                hangingProtocolsUnusable = true
            }
            let registered = (UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain) as NSDictionary).object(forKey: "HANGINGPROTOCOLS")
            if let registered = registered as? NSDictionary {
                hangingProtocols = OSIHangingPreferencePanePref.mutableDeepCopy(registered)
            }
            if hangingProtocols == nil {
                hangingProtocols = NSMutableDictionary()
            }
        }

        let menu = presetMenu ?? HangingProtocolPresetMenu(in: UserDefaults.standard)
        for (_, list) in hangingProtocols ?? NSDictionary() {
            let list = list as? NSArray
            for case let hangingProtocol as NSMutableDictionary in list ?? NSArray() {
                OSIHangingPreferencePanePref.tag(hangingProtocol, by: menu)

                if list?.index(of: hangingProtocol) == 0 {
                    hangingProtocol.setValue(NSLocalizedString("Default", comment: ""), forKey: "Study Description")
                }

                if hangingProtocol.object(forKey: "Sync") == nil {
                    hangingProtocol.setObject(NSNumber(value: true), forKey: "Sync" as NSString)
                }

                if hangingProtocol.object(forKey: "Propagate") == nil {
                    hangingProtocol.setObject(NSNumber(value: true), forKey: "Propagate" as NSString)
                }

                if integerValue(hangingProtocol.object(forKey: "NumberOfSeriesPerComparative")) < 1 {
                    hangingProtocol.setObject(NSNumber(value: Int32(1)), forKey: "NumberOfSeriesPerComparative" as NSString)
                }
            }
        }
        modalityForHangingProtocols = "CR" as NSString

        arrayController?.addObserver(self, forKeyPath: "arrangedObjects.WLWW", options: [], context: nil)
        arrayController?.addObserver(self, forKeyPath: "arrangedObjects.Study Description", options: [], context: nil)
        shownProtocolsChanged()
        presetsObserver = PreferenceChangeNotice.observe { [weak self] in self?.preferencesChanged() }
    }

    public override func willUnselect() {
        assumeMainActor(self) { $0.willUnselectOnMainActor() }
    }

    private func willUnselectOnMainActor() {
        _ = paneWindow?.makeFirstResponder(nil)

        if let presetsObserver { NotificationCenter.default.removeObserver(presetsObserver) }
        presetsObserver = nil
        arrayController?.removeObserver(self, forKeyPath: "arrangedObjects.WLWW")
        arrayController?.removeObserver(self, forKeyPath: "arrangedObjects.Study Description")

        // By the menu the tags were taken from, whatever the presets are now.
        let menu = presetMenu ?? HangingProtocolPresetMenu(in: UserDefaults.standard)
        for (_, list) in hangingProtocols ?? NSDictionary() {
            for case let hangingProtocol as NSMutableDictionary in (list as? NSArray) ?? NSArray() {
                OSIHangingPreferencePanePref.untag(hangingProtocol, by: menu)

                hangingProtocol.setObject(NSNumber(value: WindowLayoutManager.windowsRows(forHangingProtocol: hangingProtocol as? [AnyHashable: Any])), forKey: "Rows" as NSString)
                hangingProtocol.setObject(NSNumber(value: WindowLayoutManager.windowsColumns(forHangingProtocol: hangingProtocol as? [AnyHashable: Any])), forKey: "Columns" as NSString)

                hangingProtocol.setObject(NSNumber(value: WindowLayoutManager.imagesRows(forHangingProtocol: hangingProtocol as? [AnyHashable: Any])), forKey: "Image Rows" as NSString)
                hangingProtocol.setObject(NSNumber(value: WindowLayoutManager.imagesColumns(forHangingProtocol: hangingProtocol as? [AnyHashable: Any])), forKey: "Image Columns" as NSString)
            }
        }
        if !hangingProtocolsUnusable {
            UserDefaults.standard.set(hangingProtocols, forKey: "HANGINGPROTOCOLS")
            UserDefaults.standard.synchronize()
        }
    }

    // MARK: - Helpers

    /// CFPropertyListCreateDeepCopy with mutable containers; nil when the value
    /// is not a property list the copy can take.
    private static func mutableDeepCopy(_ value: NSDictionary) -> NSMutableDictionary? {
        let copy: CFPropertyList? = CFPropertyListCreateDeepCopy(kCFAllocatorDefault, value,
                                                                 CFOptionFlags(CFPropertyListMutabilityOptions.mutableContainers.rawValue))
        return copy as? NSMutableDictionary
    }
}

// MARK: - The former messages to `id`

/// -floatValue, -intValue and -integerValue sent to a property list value: 0
/// for nil, as a message to nil was.
private func floatValue(_ value: Any?) -> Float {
    if let number = value as? NSNumber { return number.floatValue }
    if let string = value as? NSString { return string.floatValue }
    return 0
}

private func intValue(_ value: Any?) -> Int32 {
    if let number = value as? NSNumber { return number.int32Value }
    if let string = value as? NSString { return string.intValue }
    return 0
}

private func integerValue(_ value: Any?) -> Int {
    if let number = value as? NSNumber { return number.intValue }
    if let string = value as? NSString { return string.integerValue }
    return 0
}

/// -isEqualToString: sent to a value that may be nil.
private func isEqualString(_ value: Any?, _ string: String) -> Bool {
    (value as? NSString)?.isEqual(to: string) ?? false
}

// MARK: - NSRunAlertPanel and its variants

/// NSAlertDefaultReturn, NSAlertAlternateReturn and NSAlertOtherReturn.
private let alertDefaultReturn = 1

/// The NSAlert the NSRunAlertPanel family builds: title, message, a default and
/// an optional alternate button, in the style of the variant.
@MainActor private func legacyAlert(_ style: NSAlert.Style, _ title: String, _ message: String, _ defaultButton: String, _ alternateButton: String?) -> NSAlert {
    let alert = NSAlert()
    alert.alertStyle = style
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: defaultButton)
    if let alternateButton { alert.addButton(withTitle: alternateButton) }
    return alert
}

/// The legacy answer: 1 for the default button, 0 for the alternate, -1 for the other.
private func legacyReturn(_ response: NSApplication.ModalResponse) -> Int32 {
    switch response {
    case .alertFirstButtonReturn: return 1
    case .alertSecondButtonReturn: return 0
    default: return -1
    }
}

/// NSRunAlertPanel (.warning), NSRunInformationalAlertPanel (.informational)
/// and NSRunCriticalAlertPanel (.critical) are variadic, which Swift cannot
/// call. The messages passed here have no format arguments.
@MainActor private func runAlertPanel(_ style: NSAlert.Style, _ title: String, _ message: String, _ defaultButton: String, _ alternateButton: String?) -> Int {
    Int(legacyReturn(legacyAlert(style, title, message, defaultButton, alternateButton).runModal()))
}
