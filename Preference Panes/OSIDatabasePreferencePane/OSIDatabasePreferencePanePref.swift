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
import PreferencePanes
import IsiXDICOMFile
import IsiXDatabase
import IsiXPreferences
import IsiXStorage

/// The Database preference pane.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// the xib's outlets, actions and bindings are those of the former class. The
/// defaults keys and the types written are the former ones.
// Main actor: a preferences pane, which the preferences window creates, shows
// and hides on the main thread. Its NSPreferencePane overrides, nonisolated in
// the SDK, run their bodies on the main actor through assumeMainActor.
@MainActor
@objc(OSIDatabasePreferencePanePref)
public final class OSIDatabasePreferencePanePref: NSPreferencePane {
    @IBOutlet var locationMatrix: NSMatrix?
    @IBOutlet var locationPathField: NSPathControl?
    @IBOutlet var seriesOrderMatrix: NSMatrix?
    @IBOutlet var reportsMode: NSPopUpButton?

    private var DICOMFieldsArray: NSArray?
    @IBOutlet var dicomFieldsMenu: NSPopUpButton?

    @IBOutlet var commentsDeleteMatrix: NSMatrix?
    @IBOutlet var commentsDeleteText: NSTextField?

    @IBOutlet var commentsGroup: NSTextField?
    @IBOutlet var commentsElement: NSTextField?

    // Auto-Cleaning

    @IBOutlet var older: NSButton?
    @IBOutlet var deleteOriginal: NSButton?
    @IBOutlet var olderType: NSMatrix?
    @IBOutlet var olderThanProduced: NSPopUpButton?
    @IBOutlet var olderThanOpened: NSPopUpButton?
    /// The local databases besides the default one, each checked while the
    /// rules apply to it too. Its title names those checked.
    @IBOutlet var cleanupScope: NSPopUpButton?

    @IBOutlet var mainWindow: NSWindow?

    /// The nib's top-level objects.
    private var _tlos: NSArray?

    /// Bound in the xib. Setting it shows the group and element of that
    /// auto-fill slot.
    @objc public dynamic var currentCommentsAutoFill: Int32 = 0 {
        didSet {
            let (group, element) = commentsKeys

            if intValue(UserDefaults.standard.string(forKey: group)) > 0 {
                commentsGroup?.stringValue = String(format: "0x%04X", intValue(UserDefaults.standard.string(forKey: group)))
                commentsElement?.stringValue = String(format: "0x%04X", intValue(UserDefaults.standard.string(forKey: element)))
            } else {
                commentsGroup?.stringValue = ""
                commentsElement?.stringValue = ""
            }
        }
    }

    /// Bound in the xib. Setting it stores the comment field auto-fill writes.
    @objc public dynamic var currentCommentsField: Int32 = 0 {
        didSet {
            let fields = Self.commentFields, index = Int(currentCommentsField) - 1
            // Not when it is only shown: nothing is written then.
            guard fields.indices.contains(index), fields[index] != UserDefaults.standard[DatabasePreferences.commentFieldForAutoFill] else { return }
            UserDefaults.standard.set(fields[index], for: DatabasePreferences.commentFieldForAutoFill)
        }
    }

    /// The comment fields auto-fill may write, in the order of the menu.
    private static let commentFields = ["comment", "comment2", "comment3", "comment4"]

    /// The rules of the automatic cleanup as the pane showed them when it read
    /// them or stored them last; what differs was changed here.
    private var cleaningAsShown: [String: NSObject] = [:]

    /// The fields of the patient's identifier as the pane showed them.
    private var patientUIDFieldsAsShown: [String: Bool] = [:]

    // Atomic in the former header; bound in the xib and written by the pane,
    // so dynamic for the bindings to see the pane's own changes.
    @objc public dynamic var newUsePatientIDForUID = false
    @objc public dynamic var newUsePatientBirthDateForUID = false
    @objc public dynamic var newUsePatientNameForUID = false

    public override init(bundle: Bundle) {
        // The former -initWithBundle: called -[super init]: the pane loads its
        // nib from the main bundle.
        super.init()
        assumeMainActor(self) { $0.finishInitOnMainActor() }
    }

    private func finishInitOnMainActor() {
        var topLevelObjects: NSArray?
        instantiatePaneNib(named: "OSIDatabasePreferencePanePref", topLevelObjects: &topLevelObjects)
        _tlos = topLevelObjects

        if let contentView = mainWindow?.contentView {
            mainView = contentView
        }
        mainViewDidLoad()

        NSUserDefaultsController.shared.addObserver(self, forKeyPath: "values.dbFontSize", options: .new, context: nil)
        NSUserDefaultsController.shared.addObserver(self, forKeyPath: Self.studyNameIconKeyPath, options: .new, context: nil)
    }

    deinit {
        NSLog("dealloc OSIDatabasePreferencePanePref")

        NSUserDefaultsController.shared.removeObserver(self, forKeyPath: "values.dbFontSize")
        NSUserDefaultsController.shared.removeObserver(self, forKeyPath: Self.studyNameIconKeyPath)
    }

    /// The default the menu of the icon before a study's name is bound to.
    private nonisolated static let studyNameIconKeyPath = "values." + DatabasePreferences.studyNameIcon.name

    /// The menu of the icon before a study's name, made by the pane.
    private var studyNameIconMenu: NSPopUpButton?

    /// Adds the choice of the icon before a study's name in the study list
    /// under the study-list options of the Database Display box, which the
    /// nib does not have: the label in the box's column of labels, the menu
    /// after it, both sized from their text so that every language fits. The
    /// box is found by the option above, the same in every localized nib.
    private func addStudyNameIconChoice() {
        let root: NSView? = mainView
        guard studyNameIconMenu == nil, let root,
              let above = Self.subview(of: root, boundTo: "values.clearSearchAndTimeIntervalWhenSelectingAlbum"),
              let box = above.superview else { return }
        let smallFont = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .small))

        let label = NSTextField(labelWithString: NSLocalizedString("Icon before the name:", comment: "Settings › Database: label of the menu that chooses what the icon before a study's name in the study list shows"))
        label.controlSize = .small
        label.font = smallFont
        label.alignment = .right
        label.lineBreakMode = .byClipping

        let menu = NSPopUpButton(frame: .zero, pullsDown: false)
        menu.controlSize = .small
        menu.font = smallFont
        (menu.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        let choices: [(StudyListRowStyle.IconMode, String)] = [
            (.recency, NSLocalizedString("Recently acquired or received", comment: "Settings › Database: the icon before a study's name shows how recently it was acquired or received")),
            (.notOpened, NSLocalizedString("Studies not opened", comment: "Settings › Database: the icon before a study's name marks the studies not opened yet")),
            (.none, NSLocalizedString("None", comment: "")),
        ]
        for (mode, title) in choices {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.tag = mode.rawValue
            menu.menu?.addItem(item)
        }
        menu.bind(.selectedTag, to: NSUserDefaultsController.shared, withKeyPath: Self.studyNameIconKeyPath, options: nil)
        menu.setAccessibilityTitleUIElement(label)

        // The nib's rows: labels 143 points wide at x 4, right-aligned, their
        // menus 3 points after them, each label 5 points above its menu.
        let labelWidth = max(143, ceil(label.fittingSize.width))
        label.frame = NSRect(x: 4, y: 6, width: labelWidth, height: 14)
        let menuX = label.frame.maxX + 3
        menu.sizeToFit()
        let menuWidth = min(ceil(menu.frame.width), max(0, box.bounds.width - menuX - 4))
        menu.frame = NSRect(x: menuX, y: 1, width: menuWidth, height: 22)
        for view in [label, menu] as [NSView] {
            view.autoresizingMask = [.maxXMargin, .minYMargin]
            box.addSubview(view)
        }
        studyNameIconMenu = menu
    }

    /// The first view under `view` whose value is bound to `keyPath`.
    private static func subview(of view: NSView, boundTo keyPath: String) -> NSView? {
        for subview in view.subviews {
            if subview.infoForBinding(.value)?[.observedKeyPath] as? String == keyPath { return subview }
            if let found = self.subview(of: subview, boundTo: keyPath) { return found }
        }
        return nil
    }

    /// The pane's window. `mainView` is declared nonnull, but a pane whose nib
    /// did not load has none.
    private var paneWindow: NSWindow? {
        let view: NSView? = mainView
        return view?.window
    }

    public override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        // The defaults controller reports a default on the thread that wrote it.
        let fromDefaults = (object as AnyObject?) === NSUserDefaultsController.shared
        onMainActor {
            if fromDefaults {
                if keyPath == "values.dbFontSize" {
                    // -refreshMatrix: does not read its sender, formerly the pane.
                    if let browser = BrowserController.currentBrowser() {
                        browser.setTableViewRowHeight()
                        browser.refreshMatrix(browser)
                        browser.window?.display()
                    }
                } else if keyPath == Self.studyNameIconKeyPath {
                    // The list draws the icon of the choice from its next redraw.
                    BrowserController.currentBrowser()?.horos_databaseOutline?.needsDisplay = true
                }
            }
        }
    }

    /// Bound in the xib. Displayed in DB window.
    @objc public var ListOfMediaSOPClassUID: NSArray {
        let l = NSMutableArray()

        l.add(NSLocalizedString("Displayed SOP Class UIDs", comment: ""))

        for case let s as String in sortedSyntaxes(DICOMSOPClass.imageSyntaxes()) {
            l.add(String(format: "%@ - %@", s, BrowserController.compressionString(s) ?? "(null)"))
        }

        return l
    }

    /// Bound in the xib.
    @objc public var ListOfMediaSOPClassUIDStored: NSArray {
        let l = NSMutableArray()

        l.add(NSLocalizedString("Stored SOP Class UIDs", comment: ""))

        for case let s as String in sortedSyntaxes(DICOMSOPClass.allSupportedSyntaxes()) {
            l.add(String(format: "%@ - %@", s, BrowserController.compressionString(s) ?? "(null)"))
        }

        return l
    }

    private func sortedSyntaxes(_ syntaxes: [Any]?) -> NSArray {
        ((syntaxes ?? []) as NSArray).sortedArray(using: #selector(NSString.compare(_:))) as NSArray
    }

    /// Tag of the reports menu's label over the report plugins in every localized
    /// nib. The label is found by this tag, not by position or title: the nib puts
    /// a separator before it, and its title is translated.
    private static let reportPluginsLabelTag = -1

    /// Fills the reports menu with the installed report plugins, below the nib's
    /// separator and "Plugins" label. Each plugin item carries its plugin name as
    /// represented object, which is what `setReportMode:` saves; the label is
    /// disabled and only names the group. Without plugins the label and its
    /// separator are taken out.
    @objc public func buildPluginsMenu() {
        guard let reportsMode, let menu = reportsMode.menu else { return }
        for item in menu.items where item.representedObject is String {
            menu.removeItem(item)
        }
        guard let label = menu.items.first(where: { $0.tag == Self.reportPluginsLabelTag && !$0.isSeparatorItem }) else { return }
        let labelIndex = menu.index(of: label)
        let separator = labelIndex > 0 ? menu.items[labelIndex - 1] : nil

        let names = (PluginManager.reportPlugins()?.allKeys ?? [])
            .compactMap { $0 as? String }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        if names.isEmpty {
            menu.removeItem(label)
            if let separator, separator.isSeparatorItem {
                menu.removeItem(separator)
            }
            return
        }

        if names.count == 1 {
            label.title = NSLocalizedString("Plugin", comment: "Reports menu label over a single report plugin")
        }
        reportsMode.autoenablesItems = false
        label.isEnabled = false
        label.target = nil
        label.action = nil

        // Items are added directly: -addItemWithTitle: would first remove an
        // existing item of the same title, such as one of the editors above.
        for name in names {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.indentationLevel = 1
            item.representedObject = name
            menu.addItem(item)
        }
    }

    /// Selects the report choice saved in the preferences: the saved plugin's item
    /// for mode 3, otherwise the item whose tag is the mode.
    private func selectSavedReportMode() {
        let defaults = UserDefaults.standard
        let mode = Int(intValue(defaults.string(forKey: "REPORTSMODE")))
        if mode == 3 {
            // A plugin that is no longer installed leaves nothing selected.
            let plugin = defaults[DatabasePreferences.reportsPlugin]
            reportsMode?.select(reportsMode?.itemArray.first { item in
                (item.representedObject as? String).map { $0 == plugin } ?? false
            })
        } else {
            reportsMode?.selectItem(withTag: mode)
        }
    }

    public override func willUnselect() {
        assumeMainActor(self) { $0.willUnselectOnMainActor() }
    }

    private func willUnselectOnMainActor() {
        if newUsePatientBirthDateForUID == false && newUsePatientNameForUID == false && newUsePatientIDForUID == false {
            _ = runAlertPanel(.critical, NSLocalizedString("Patient UID", comment: ""), NSLocalizedString("At least one parameter has to be selected to generate a valid Patient UID. Patient ID will be used.", comment: ""), NSLocalizedString("OK", comment: ""))

            newUsePatientIDForUID = true
        }

        // Only what was changed here: the others may have been loaded or
        // synchronized while the pane was open.
        let changed = patientUIDFields.filter { $0.value != patientUIDFieldsAsShown[$0.key] }

        if !changed.isEmpty {
            for (key, value) in changed {
                UserDefaults.standard.set(value, forKey: key)
            }
            patientUIDFieldsAsShown = patientUIDFields

            let wait = WaitRendering(NSLocalizedString("Recomputing Patient UIDs...", comment: ""))
            wait?.showWindow(self)
            wait?.start()

            DatabaseStartupRepairs.followPatientUIDFields()

            BrowserController.currentBrowser()?.refreshDatabase(self)

            wait?.end()
            wait?.close()
        }

        _ = paneWindow?.makeFirstResponder(nil)
    }

    /// The fields of the patient's identifier as the pane shows them, by preference.
    private var patientUIDFields: [String: Bool] {
        [DatabasePreferences.usePatientBirthDateForUID.name: newUsePatientBirthDateForUID,
         DatabasePreferences.usePatientNameForUID.name: newUsePatientNameForUID,
         DatabasePreferences.usePatientIDForUID.name: newUsePatientIDForUID]
    }

    public override func mainViewDidLoad() {
        assumeMainActor(self) { $0.mainViewDidLoadOnMainActor() }
    }

    private func mainViewDidLoadOnMainActor() {
        buildPluginsMenu()
        cleanupScope?.menu?.delegate = self
        showPreferences()
        addStudyNameIconChoice()
    }

    public override func willSelect() {
        assumeMainActor(self) { $0.showPreferences() }
    }

    /// Shows the preferences the nib does not bind. The pane is made once for
    /// the whole run, and they may be loaded, reset or synchronized meanwhile:
    /// it reads them each time it is shown.
    private func showPreferences() {
        let defaults = UserDefaults.standard

        //setup GUI

        let locationValue = defaults.integer(forKey: "DEFAULT_DATABASELOCATION")

        locationMatrix?.selectCell(withTag: locationValue)
        let locationPath = defaults.string(forKey: "DEFAULT_DATABASELOCATIONURL") ?? ""
        locationPathField?.url = locationPath.isEmpty ? nil : URL(fileURLWithPath: locationPath)
        showPendingLocation(reopening(for: defaults[DatabasePreferences.defaultLocation]) != nil)

        seriesOrderMatrix?.selectCell(withTag: defaults.integer(forKey: "SERIESORDER"))

        // COMMENTS
        let slot = currentCommentsAutoFill
        currentCommentsAutoFill = slot
        currentCommentsField = defaults[DatabasePreferences.commentFieldForAutoFill]
            .flatMap { Self.commentFields.firstIndex(of: $0) }.map { Int32($0 + 1) } ?? 0

        // REPORTS
        selectSavedReportMode()

        // DATABASE AUTO-CLEANING

        older?.state = defaults.bool(forKey: "AUTOCLEANINGDATE") ? .on : .off
        deleteOriginal?.state = defaults.bool(forKey: "AUTOCLEANINGDELETEORIGINAL") ? .on : .off
        olderType?.cell(withTag: 0)?.state = defaults.bool(forKey: "AUTOCLEANINGDATEPRODUCED") ? .on : .off
        olderType?.cell(withTag: 1)?.state = defaults.bool(forKey: "AUTOCLEANINGDATEOPENED") ? .on : .off
        olderType?.cell(withTag: 2)?.state = defaults.bool(forKey: "AUTOCLEANINGCOMMENTS") ? .on : .off

        commentsDeleteText?.stringValue = defaults.string(forKey: "AUTOCLEANINGCOMMENTSTEXT") ?? ""
        commentsDeleteMatrix?.selectCell(withTag: Int(intValue(defaults.string(forKey: "AUTOCLEANINGDONTCONTAIN"))))
        for (menu, days) in [(olderThanProduced, defaults[DatabasePreferences.autoCleanProducedDays]),
                             (olderThanOpened, defaults[DatabasePreferences.autoCleanOpenedDays])] {
            // A number of days the menu does not have shows as none, not as the choice of the last visit.
            menu?.select(nil)
            menu?.selectItem(withTag: Int(intValue(days)))
        }

        cleaningAsShown = shownCleaning

        newUsePatientBirthDateForUID = defaults[DatabasePreferences.usePatientBirthDateForUID]
        newUsePatientNameForUID = defaults[DatabasePreferences.usePatientNameForUID]
        newUsePatientIDForUID = defaults[DatabasePreferences.usePatientIDForUID]
        patientUIDFieldsAsShown = patientUIDFields

        showCleanupScope()
    }

    public override func didSelect() {
        assumeMainActor(self) { $0.didSelectOnMainActor() }
    }

    private func didSelectOnMainActor() {
        showCleanupScope()

        DICOMFieldsArray = (paneWindow?.windowController as? PreferencesWindowController)?.prepareDICOMFieldsArrays() as NSArray?

        guard let DICOMFieldsMenu = dicomFieldsMenu?.menu else { return }
        DICOMFieldsMenu.autoenablesItems = false
        dicomFieldsMenu?.removeAllItems()

        var item = NSMenuItem()
        item.title = NSLocalizedString("DICOM Fields", comment: "")
        item.isEnabled = false
        DICOMFieldsMenu.addItem(item)
        for field in DICOMFieldsArray ?? NSArray() {
            item = NSMenuItem()
            item.title = (field as? CIADICOMField)?.title() ?? ""
            item.representedObject = field
            DICOMFieldsMenu.addItem(item)
        }
        dicomFieldsMenu?.menu = DICOMFieldsMenu
    }

    @IBAction public func setReportMode(_ sender: Any?) {
        // report mode int value
        // 0 : Microsoft Word
        // 1 : TextEdit
        // 2 : Pages
        // 3 : Plugin
        // 4 : DICOM SR
        // 5 : OO

        let defaults = UserDefaults.standard
        guard let selected = reportsMode?.selectedItem else { return }

        if let plugin = selected.representedObject as? String {
            defaults.set(3, forKey: "REPORTSMODE")
            defaults.set(plugin, for: DatabasePreferences.reportsPlugin)
        } else if selected.tag == Self.reportPluginsLabelTag || selected.isSeparatorItem {
            // The label only names the plugins below it and is never a choice:
            // nothing is saved and the saved choice is shown again.
            selectSavedReportMode()
            return
        } else {
            defaults.set(selected.tag, forKey: "REPORTSMODE")
        }
        NotificationCenter.default.post(name: NSNotification.Name("reportModeChanged"), object: nil)
    }

    @IBAction public func regenerateAutoComments(_ sender: Any?) {
        BrowserController.currentBrowser()?.regenerateAutoComments(nil) // nil == all studies
    }

    /// COMMENTSGROUP/COMMENTSELEMENT for the first auto-fill slot, with the
    /// slot's number after it for the others.
    private var commentsKeys: (group: String, element: String) {
        if currentCommentsAutoFill > 0 {
            return (String(format: "COMMENTSGROUP%d", currentCommentsAutoFill + 1), String(format: "COMMENTSELEMENT%d", currentCommentsAutoFill + 1))
        }
        return ("COMMENTSGROUP", "COMMENTSELEMENT")
    }

    @IBAction public func setAutoComments(_ sender: Any?) {
        // COMMENTS

        let (group, element) = commentsKeys

        var val: UInt32 = 0
        var hexscanner = Scanner(string: commentsGroup?.stringValue ?? "")
        val = UInt32(clamping: hexscanner.scanUInt64(representation: .hexadecimal) ?? 0)

        if val > 0 {
            UserDefaults.standard.set(Int(val), forKey: group)

            val = 0
            hexscanner = Scanner(string: commentsElement?.stringValue ?? "")
            val = UInt32(clamping: hexscanner.scanUInt64(representation: .hexadecimal) ?? 0)
            UserDefaults.standard.set(Int(val), forKey: element)
        } else {
            UserDefaults.standard.set(nil as Any?, forKey: element)
            UserDefaults.standard.set(nil as Any?, forKey: group)
        }

        let slot = currentCommentsAutoFill
        currentCommentsAutoFill = slot
    }

    @IBAction public func setDICOMFieldMenu(_ sender: Any?) {
        let title = ((sender as? NSPopUpButton)?.selectedItem?.title ?? "") as NSString
        commentsGroup?.stringValue = title.substring(with: NSRange(location: 1, length: 6))
        commentsElement?.stringValue = title.substring(with: NSRange(location: 8, length: 6))

        setAutoComments(sender)
    }

    /// Switching the kiosk mode on deletes the whole database at the next
    /// start, so it asks first.
    @IBAction public func eraseEntireDatabaseChanged(_ sender: Any?) {
        guard let button = sender as? NSButton, button.state == .on else { return }
        let answer = HorosAlertPanel.runInformational(
            title: NSLocalizedString("Delete the Entire Database at Each Startup?", comment: "Kiosk mode confirmation"),
            message: NSLocalizedString("Every time IsiX DICOM Viewer starts, all the studies in the default database will be deleted. This cannot be undone.",
                                       comment: "Kiosk mode confirmation"),
            defaultButton: NSLocalizedString("Cancel", comment: ""), alternateButton: NSLocalizedString("OK", comment: ""), otherButton: nil)
        if answer != HorosAlertPanel.alternateResponse {
            button.state = .off
            UserDefaults.standard.set(false, forKey: "eraseEntireDBAtStartup")
        }
    }

    @IBAction public func databaseCleaning(_ sender: Any?) {
        if (olderType?.cell(withTag: 0)?.state ?? .off) == .off && (olderType?.cell(withTag: 1)?.state ?? .off) == .off {
            older?.state = .off
        }

        // Only the rule that was changed: the others may have been loaded or
        // synchronized while the pane was open.
        let shown = shownCleaning
        for (key, value) in shown where value != cleaningAsShown[key] {
            UserDefaults.standard.set(value, forKey: key)
        }
        cleaningAsShown = shown
    }

    /// The rules of the automatic cleanup as the pane shows them, by preference.
    private var shownCleaning: [String: NSObject] {
        func state(_ button: NSButton?) -> NSNumber { NSNumber(value: isSet(button?.state)) }
        func state(ofType tag: Int) -> NSNumber { NSNumber(value: isSet(olderType?.cell(withTag: tag)?.state)) }
        return [
            DatabasePreferences.autoCleanByDate.name: state(older),
            DatabasePreferences.autoCleanDeletesOriginals.name: state(deleteOriginal),
            DatabasePreferences.autoCleanByDateProduced.name: state(ofType: 0),
            DatabasePreferences.autoCleanByDateOpened.name: state(ofType: 1),
            DatabasePreferences.autoCleanCommentFilter.name: state(ofType: 2),
            DatabasePreferences.autoCleanCommentMode.name: NSNumber(value: commentsDeleteMatrix?.selectedCell()?.tag ?? 0),
            DatabasePreferences.autoCleanCommentText.name: (commentsDeleteText?.stringValue ?? "") as NSString,
            DatabasePreferences.autoCleanProducedDays.name: NSNumber(value: olderThanProduced?.selectedItem?.tag ?? 0),
            DatabasePreferences.autoCleanOpenedDays.name: NSNumber(value: olderThanOpened?.selectedItem?.tag ?? 0),
        ]
    }

    /// Fills the menu of the databases the automatic cleanup may also apply to,
    /// from the list of local databases as it is now.
    private func showCleanupScope() {
        guard let menu = cleanupScope?.menu else { return }
        let databases = AutoCleanupScope(preferences: PreferencesSource.process.preferences).otherDatabases
            .map { (database: $0, name: FederatedSearch.displayOrigin(name: $0.name, path: $0.path)) }
        let cleaned = databases.filter { $0.database.isCleaned }.map(\.name)

        menu.removeAllItems()
        // The first item of a pull-down menu is its title.
        menu.addItem(NSMenuItem(title: cleaned.isEmpty ? NSLocalizedString("No other database", comment: "Settings › Database, automatic cleaning: title of the menu of the databases the rules apply to besides the default one, when none is chosen") : cleaned.joined(separator: ", "),
                                action: nil, keyEquivalent: ""))
        for (database, name) in databases {
            let item = NSMenuItem(title: name, action: #selector(changeCleanupScope(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = database.path
            item.toolTip = database.path
            item.state = database.isCleaned ? .on : .off
            menu.addItem(item)
        }
        if databases.isEmpty {
            // The button gives an action to an item that has none, which would enable it.
            menu.autoenablesItems = false
            menu.addItem(NSMenuItem(title: NSLocalizedString("None", comment: ""), action: nil, keyEquivalent: ""))
            menu.items.last?.isEnabled = false
        }
    }

    @objc private func changeCleanupScope(_ item: NSMenuItem) {
        guard let path = item.representedObject as? String else { return }
        let preferences = PreferencesSource.process.preferences
        let sources = AutoCleanupScope(preferences: preferences).sources(cleaning: path, item.state != .on)
        preferences.set(sources, for: DatabasePreferences.localDatabaseSources)
        showCleanupScope()
    }

    @IBAction public func setSeriesOrder(_ sender: Any?) {
        UserDefaults.standard.set((sender as? NSControl)?.selectedCell()?.tag ?? 0, forKey: "SERIESORDER")
    }

    @IBAction public func setLocation(_ sender: Any?) {
        guard let mode = (sender as? NSControl)?.selectedCell()?.tag else { return }
        var folder: String?
        if mode == 1 {
            let path = UserDefaults.standard.string(forKey: "DEFAULT_DATABASELOCATIONURL") ?? ""
            guard !path.isEmpty else {
                setLocationURL(self)
                return
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
                _ = runAlertPanel(.warning, "IsiX DICOM Viewer Database Location", "This location is not valid. Select another location.", "OK")
                locationMatrix?.selectCell(withTag: UserDefaults.standard.integer(forKey: "DEFAULT_DATABASELOCATION"))
                return
            }
            guard DatabaseFirstUse.canKeepDatabase(inFolder: path) else {
                locationMatrix?.selectCell(withTag: UserDefaults.standard.integer(forKey: "DEFAULT_DATABASELOCATION"))
                return
            }
            folder = path
        }
        applyLocation(mode, folder: folder)
    }

    private func applyLocation(_ mode: Int, folder: String?) {
        locationMatrix?.selectCell(withTag: mode)
        ApplicationPreferencesSetup.endDocumentsStandIn()
        UserDefaults.standard.set(mode, forKey: "DEFAULT_DATABASELOCATION")
        UserDefaults.standard.removeObject(forKey: "ICLOUD_DRIVE_SYNC_RISK_USER_IGNORED")
        UserDefaults.standard.synchronize()
        (paneWindow?.windowController as? PreferencesWindowController)?.reopenDatabase()
        paneWindow?.makeKeyAndOrderFront(self)
        locationChanged(to: DatabaseLocationSetting(mode: mode, folder: folder))
    }

    @IBAction public func resetDate(_ sender: Any?) {
        let dateFormat = DateFormatter()
        dateFormat.dateStyle = .short
        dateFormat.timeStyle = .short
        UserDefaults.standard.set(dateFormat.dateFormat, forKey: "DBDateFormat2")
    }

    @IBAction public func resetDateOfBirth(_ sender: Any?) {
        let dateFormat = DateFormatter()
        dateFormat.dateStyle = .short
        UserDefaults.standard.set(dateFormat.dateFormat, forKey: "DBDateOfBirthFormat2")
    }

    @IBAction public func setLocationURL(_ sender: Any?) {
        let oPanel = NSOpenPanel()

        oPanel.canChooseFiles = false
        oPanel.canChooseDirectories = true

        // The radio button changes before its action. Keep the committed choice
        // visible until the panel and any database adoption prompt both succeed.
        locationMatrix?.selectCell(withTag: UserDefaults.standard.integer(forKey: "DEFAULT_DATABASELOCATION"))
        oPanel.begin { result in
            guard result == .OK, let selected = oPanel.url, SandboxFileAccess.remember(selected),
                  let confirmed = ForeignDatabaseChoice.confirmedPath(forChosenPath: selected.path),
                  // Before anything is stored: the next launch would find no database there.
                  DatabaseFirstUse.canKeepDatabase(inFolder: confirmed) else { return }
            var location = confirmed as NSString
            #if !MACAPPSTORE
            if DatabaseLocation.isOwnDataDirectoryName(location.lastPathComponent) {
                location = location.deletingLastPathComponent as NSString
            }
            if location.lastPathComponent == "DATABASE" && DatabaseLocation.isOwnDataDirectoryName((location.deletingLastPathComponent as NSString).lastPathComponent) {
                location = ((location.deletingLastPathComponent as NSString).deletingLastPathComponent) as NSString
            }
            #endif
            self.locationPathField?.url = URL(fileURLWithPath: location as String)
            UserDefaults.standard.set(location, forKey: "DEFAULT_DATABASELOCATIONURL")
            self.applyLocation(1, folder: location as String)
        }
    }

    /// Bound in the xib.
    @objc public var useSeriesDescription: Bool {
        get { UserDefaults.standard.bool(forKey: "useSeriesDescription") }
        set { UserDefaults.standard.set(newValue, forKey: "useSeriesDescription") }
    }

    /// Bound in the xib.
    @objc public var splitMultiEchoMR: Bool {
        get { UserDefaults.standard.bool(forKey: "splitMultiEchoMR") }
        set { UserDefaults.standard.set(newValue, forKey: "splitMultiEchoMR") }
    }
}

// MARK: - The former messages to `id`

/// -intValue sent to a string that may be nil.
private func intValue(_ value: String?) -> Int32 {
    (value as NSString?)?.intValue ?? 0
}

/// A control state as the BOOL the former -setBool:forKey: received: any
/// non-zero state is YES.
private func isSet(_ state: NSControl.StateValue?) -> Bool {
    (state?.rawValue ?? 0) != 0
}

// MARK: - NSRunAlertPanel and its variants

/// NSRunAlertPanel (.warning) and NSRunCriticalAlertPanel (.critical) are
/// variadic, which Swift cannot call. They build this alert, with a single
/// button here, and answered NSAlertDefaultReturn (1). The messages passed
/// have no format arguments.
@MainActor private func runAlertPanel(_ style: NSAlert.Style, _ title: String, _ message: String, _ defaultButton: String) -> Int {
    let alert = NSAlert()
    alert.alertStyle = style
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: defaultButton)
    return alert.runModal() == .alertFirstButtonReturn ? 1 : -1
}

// MARK: - Another default database

extension OSIDatabasePreferencePanePref {
    /// Tag of the line that says the location chosen is not the one open.
    private static let pendingLocationTag = 85107

    /// What opening the default database at `location` takes; nil when it is
    /// the one open.
    private func reopening(for location: DatabaseLocationSetting) -> DatabaseReopening? {
        func resolved(_ path: String?) -> String? { (path as NSString?)?.resolvingSymlinksAndAliases() }
        return DatabaseReopening(chosen: resolved(DatabaseLocation.path(of: location)),
                                 open: resolved(DicomDatabase.default()?.baseDirPath), in: UserDefaults.standard)
    }

    /// The location was stored: when it is not that of the open database, which
    /// stays open until the application ends, offers to reopen the application.
    private func locationChanged(to location: DatabaseLocationSetting) {
        let reopening = reopening(for: location)
        showPendingLocation(reopening != nil)
        guard let reopening else { return }
        // The panel that chose the folder may answer from the main queue, which a modal window would hold.
        onMainRunLoop { [weak self] in self?.askToReopen(reopening) }
    }

    private func askToReopen(_ reopening: DatabaseReopening) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Reopen IsiX DICOM Viewer to use the new database location?", comment: "Settings › Database, after another default database location was chosen")
        alert.informativeText = String(format: NSLocalizedString("The database in “%@” stays in use until IsiX DICOM Viewer is reopened: the studies received or imported until then go there, not to “%@”.", comment: "Settings › Database, after another default database location was chosen: the folder in use, then the new one"),
                                       (reopening.open as NSString).abbreviatingWithTildeInPath, (reopening.chosen as NSString).abbreviatingWithTildeInPath)
        alert.addButton(withTitle: NSLocalizedString("Reopen Now", comment: "Settings › Database, button: quits the application and opens it again on the new database location"))
        alert.addButton(withTitle: NSLocalizedString("Later", comment: "Settings › Database, button: the new database location waits for the next opening")).keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        (paneWindow?.windowController as? PreferencesWindowController)?.reopenApplication(droppingArgumentsFor: reopening.staleArguments)
    }

    /// Shows or takes away the line beside the first choice of location, over
    /// the button and the path of the second, where the nib has nothing.
    private func showPendingLocation(_ isPending: Bool) {
        guard let locationMatrix, let box = locationMatrix.superview else { return }
        box.viewWithTag(Self.pendingLocationTag)?.removeFromSuperview()
        guard isPending else { return }
        let text = NSLocalizedString("The new location is used the next time IsiX DICOM Viewer opens.", comment: "Settings › Database, beside the default database location, while another database is still open")
        let label = NSTextField(labelWithString: text)
        label.tag = Self.pendingLocationTag
        label.controlSize = .small
        label.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        label.textColor = .systemOrange
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = text
        label.autoresizingMask = [.maxXMargin, .minYMargin]
        // The nib was mirrored in a language written from right to left.
        let matrix = locationMatrix.frame, margin: CGFloat = 10
        let isMirrored = PaneMirror.isNeeded()
        let left = isMirrored ? box.bounds.minX + margin : matrix.maxX + 4
        let right = isMirrored ? matrix.minX - 4 : box.bounds.maxX - margin
        label.alignment = isMirrored ? .right : .left
        label.frame = NSRect(x: left, y: matrix.maxY - 15, width: max(0, right - left), height: 14)
        box.addSubview(label)
    }
}

// MARK: - The menu of the databases to clean

extension OSIDatabasePreferencePanePref: NSMenuDelegate {
    /// The menu of the databases the automatic cleanup may also apply to is about
    /// to open: one may have joined the list since it was filled.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        showCleanupScope()
    }
}
