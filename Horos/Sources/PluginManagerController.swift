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

#if MACAPPSTORE
import AppKit
import IsiXPluginLoading
import IsiXPreferences

/// The plugin manager of the store package: the plugins that came inside the
/// package, each with its switch, and nothing else. The package is sealed, so
/// this window installs, removes, updates and downloads nothing, and shows no
/// folder. The loader reads the switches as the application opens
/// (`PluginChannelRule`): a change is for the next launch, which the window
/// says under the list.
///
/// MainMenu.xib creates one with -init, gives it the plugin menus and sends
/// it -showWindow: from the Plugins menu; the window is made in code, the
/// first time it is asked for.
@MainActor @objc(PluginManagerController)
public final class PluginManagerController: NSWindowController {
    @IBOutlet @objc var filtersMenu: NSMenu?
    @IBOutlet @objc var roisMenu: NSMenu?
    @IBOutlet @objc var othersMenu: NSMenu?
    @IBOutlet @objc var dbMenu: NSMenu?

    /// The plugins listed, in the order of their rows: the tag of a switch is
    /// the place of its plugin here.
    private var listed: [EmbeddedPlugin] = []
    /// One switch per plugin, with the line its bundle describes it by.
    private let rows = NSStackView()
    private var windowMade = false

    /// The width of the window's text, between its margins.
    private static let textWidth: CGFloat = 420
    private static let margin: CGFloat = 20
    /// How far a plugin's description stands in from its switch, with the
    /// spacing of the line it is in.
    private static let descriptionInset: CGFloat = 12

    /// The plugins of the former API the database window asks for at first
    /// launch: this build loads none. The method the other build has, so
    /// that the browser's call compiles in both.
    @objc public func plugins() -> NSMutableArray! { NSMutableArray() }
    @objc public func refreshPluginList() {}

    public override func showWindow(_ sender: Any?) {
        if !windowMade {
            windowMade = true
            window = makeWindow()
        }
        fillRows()
        super.showWindow(sender)
    }

    private func makeWindow() -> NSWindow {
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 12

        // Said once, under the list: what every change of a switch waits for.
        let note = NSTextField(wrappingLabelWithString: NSLocalizedString("Restart IsiX DICOM Viewer to apply the changes to the plugins.", comment: ""))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = Self.textWidth

        let content = NSStackView(views: [rows, note])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 16
        content.edgeInsets = NSEdgeInsets(top: Self.margin, left: Self.margin, bottom: Self.margin, right: Self.margin)
        content.widthAnchor.constraint(equalToConstant: Self.textWidth + 2 * Self.margin).isActive = true

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.textWidth + 2 * Self.margin, height: 120),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = NSLocalizedString("Plugin Manager", comment: "")
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.center()
        return window
    }

    /// The rows as the package and the preferences are now: a plugin inside
    /// the package that the rule gives a switch, on unless it was turned off.
    private func fillRows() {
        let rule = PluginManager.embeddedPluginRule()
        listed = PluginManager.embeddedPlugins().filter { rule.hasSwitch($0.candidate) }
        for view in rows.arrangedSubviews {
            rows.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (place, plugin) in listed.enumerated() {
            let title = plugin.version.isEmpty ? plugin.name : "\(plugin.name) \(plugin.version)"
            let toggle = NSButton(checkboxWithTitle: title, target: self, action: #selector(switchChanged(_:)))
            toggle.tag = place
            toggle.state = rule.verdict(for: plugin.candidate) == .switchedOff ? .off : .on
            rows.addArrangedSubview(toggle)
            guard let summary = plugin.summary else { continue }
            let description = NSTextField(wrappingLabelWithString: summary)
            description.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            description.textColor = .secondaryLabelColor
            // The inset and the spacing of its line are taken from the width.
            description.preferredMaxLayoutWidth = Self.textWidth - Self.descriptionInset - 8
            let inset = NSView()
            inset.widthAnchor.constraint(equalToConstant: Self.descriptionInset).isActive = true
            inset.heightAnchor.constraint(equalToConstant: 1).isActive = true
            let line = NSStackView(views: [inset, description])
            line.spacing = 8
            line.alignment = .top
            rows.setCustomSpacing(2, after: toggle)
            rows.addArrangedSubview(line)
        }
        // A package without plugins shows the line alone, at the top margin.
        rows.isHidden = listed.isEmpty
        if let window, let content = window.contentView {
            content.layoutSubtreeIfNeeded()
            window.setContentSize(content.fittingSize)
        }
    }

    /// Keeps the switch of the row: the plugins turned off are what is
    /// stored, and nothing is loaded or unloaded now.
    @objc private func switchChanged(_ sender: NSButton) {
        guard listed.indices.contains(sender.tag), let identifier = listed[sender.tag].identifier else { return }
        let preferences = PreferencesSource.process.preferences
        var switches = PluginSwitches(stored: preferences[ApplicationPreferences.embeddedPluginsSwitchedOff])
        switches.set(sender.state == .on, for: identifier)
        if switches.stored.isEmpty {
            preferences.remove(ApplicationPreferences.embeddedPluginsSwitchedOff)
        } else {
            preferences.set(switches.stored, for: ApplicationPreferences.embeddedPluginsSwitchedOff)
        }
    }
}
#else
import AppKit
import IsiXDatabase
import IsiXPluginLoading
import IsiXStorage
import Synchronization
import UniformTypeIdentifiers

/// The class methods of PluginManager this window sends, by their Objective-C
/// selectors. PluginManager.h declares them for the application's Objective-C
/// only (OSIRIX_VIEWER), which Swift does not see; the messages go to the
/// PluginManager class object, as [PluginManager ...] did.
@objc private protocol PluginManagerMessages {
    @objc(pluginsList) func pluginsList() -> NSArray?
    @objc(setMenus::::) func setMenus(_ filtersMenu: NSMenu?, _ roisMenu: NSMenu?, _ othersMenu: NSMenu?, _ dbMenu: NSMenu?)
    @objc(activatePluginWithName:) func activatePlugin(withName pluginName: String?)
    @objc(deactivatePluginWithName:) func deactivatePlugin(withName pluginName: String?)
    @objc(changeAvailabilityOfPluginWithName:to:) func changeAvailabilityOfPlugin(withName pluginName: String?, to availability: String?)
    @discardableResult
    @objc(deletePluginWithName:) func deletePlugin(withName pluginName: String?) -> String?
    @objc(userActivePluginsDirectoryPath) func userActivePluginsDirectoryPath() -> String?
    @objc(movePluginFromPath:toPath:) func movePlugin(fromPath sourcePath: String?, toPath destinationPath: String?) -> Bool
    @objc(loadPluginAtPath:) func loadPlugin(atPath path: String?)
}

private var pluginManager: PluginManagerMessages {
    unsafeBitCast(PluginManager.self as AnyObject, to: PluginManagerMessages.self)
}

/// The plugin table of PluginManager.xib: Delete and Backspace send -delete:
/// to its delegate, the PluginManagerController.
@objc(PluginsTableView)
public final class PluginsTableView: NSTableView {

    public override func keyDown(with event: NSEvent) {
        guard let characters = event.characters as NSString?, characters.length != 0 else {
            return
        }

        let c = Int(characters.character(at: 0))

        if (c == NSDeleteFunctionKey || c == NSDeleteCharacter || c == NSBackspaceCharacter || c == NSDeleteCharFunctionKey) && self.selectedRow >= 0 && self.numberOfRows > 0 {
            _ = (self.delegate as AnyObject?)?.perform(NSSelectorFromString("delete:"), with: self)
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Window Controller for PluginFilter management: the plugin manager window
/// (the installed plugins, and the download and installation of the updates
/// of installed plugins).
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/PluginManagerController.h> are those of the former class.
/// MainMenu.xib creates one with -init, and
/// PluginManager.xib has it as File's Owner.
@objc(PluginManagerController)
public final class PluginManagerController: NSWindowController {

    // Outlets the xibs set: ivars of the former class.
    @IBOutlet @objc var filtersMenu: NSMenu?
    @IBOutlet @objc var roisMenu: NSMenu?
    @IBOutlet @objc var othersMenu: NSMenu?
    @IBOutlet @objc var dbMenu: NSMenu?

    @IBOutlet @objc var pluginsArrayController: NSArrayController?
    @IBOutlet @objc var pluginTable: PluginsTableView?
    @IBOutlet @objc var uninstallPluginButton: NSButton?

    private let catalogPane = PluginCatalogPane()
    @IBOutlet @objc var tabView: NSTabView?
    @IBOutlet @objc var installedPluginsTabViewItem: NSTabViewItem?

    /// The status line below the plugin list: where a plugin update reports
    /// its download and installation.
    @IBOutlet @objc var downloadStatusTextField: NSTextField?
    @IBOutlet @objc var downloadStatusProgressIndicator: NSProgressIndicator?

    @IBOutlet @objc var protectedModeLabel: NSTextField?

    // Instance variables of an older header of the former Horos and OsiriX
    // plugin SDK, each exported at its field's offset for the plugins built
    // with it. Its statusTextField and statusProgressIndicator are the two
    // outlets of the status line above. downloadURL and downloadedFilePath
    // are written as the download of an update is asked for and as its file
    // is installed, and never read: several downloads may run at once, each
    // kept by its path (downloadingPlugins), and these name the last one
    // asked for and the last one installed. The others stay NO and nil,
    // never retained: the catalog of the plugins to download, its web view,
    // its tab, its list and its button left the window, and a change of the
    // plugins asks for a restart at once, with no reload pending.
    final var downloadURL: NSString?, downloadedFilePath: NSString?
    final var pluginsNeedToReload = false
    final unowned(unsafe) var webView: AnyObject?, webViewTabViewItem: NSTabViewItem?, pluginsListURLs: NSArray?, pluginsListPopUp: NSPopUpButton?
    final unowned(unsafe) var downloadButton: NSButton?

    /// What -plugins returns: the array PluginManager.xib's controller binds
    /// to, emptied and refilled in place by -refreshPluginList.
    private var pluginsArray = NSMutableArray()

    /// Path -> transfer. The activity thread takes a snapshot under this mutex;
    /// AppKit and installation remain on the main actor.
    private nonisolated let downloadingPlugins = Mutex<[String: PluginPackageDownload]>([:])

    // NSWindowController's -init is a convenience initializer: this one
    // replaces it without `override`, as the former -init did.
    @objc public convenience init() {
        self.init(windowNibName: "PluginManager")

        pluginsArray = NSMutableArray(array: (pluginManager.pluginsList() as? [Any]) ?? [])
    }

    public override init(window: NSWindow?) {
        super.init(window: window)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // Keep the selector for existing plugins. The notice stays in the window across focus changes.
    @objc(windowDidBecomeMain:)
    public func windowDidBecomeMain(_ notification: Notification) {}

    // MARK: -
    // MARK: installed

    @objc private func installPlugin(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        let extensions = PluginAdmission.formerExtensions.union([PluginContract.bundleExtension])
        panel.allowedContentTypes = extensions.sorted().compactMap { UTType(filenameExtension: $0, conformingTo: .package) }
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            BrowserDatabaseSource.process.processGraph.appController?.installPlugins([url.path])
        }
    }

    @objc(plugins)
    public func plugins() -> NSMutableArray! {
        return pluginsArray
    }

    /// What the Availability column offers: the folders a plugin can be
    /// moved to. The application itself is not one of them.
    @objc(availabilities)
    public func availabilities() -> NSArray! {
        return PluginManager.offeredAvailabilities() as NSArray
    }

    /// A table action can arrive without a clicked or selected row.
    private func arrangedPlugin(atRow row: Int) -> NSDictionary? {
        guard let pluginsList = pluginsArrayController?.arrangedObjects as? NSArray,
              row >= 0, row < pluginsList.count else { return nil }
        return pluginsList.object(at: row) as? NSDictionary
    }

    private static func boolValue(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? NSString { return string.boolValue }
        return false
    }

    /// What %@ printed for an object: its description, or (null).
    private static func formatted(_ value: Any?) -> String {
        guard let value = value else { return "(null)" }
        return String(describing: value as AnyObject)
    }

    @IBAction @objc(modifiyActivation:)
    public func modifiyActivation(_ sender: Any!) {
        guard let clickedRow = pluginTable?.clickedRow, let plugin = arrangedPlugin(atRow: clickedRow),
              let entryPath = plugin["entryPath"] as? String else { return }
        let pluginIsActive = Self.boolValue(plugin["active"])

        if !pluginIsActive {
            pluginManager.deactivatePlugin(withName: entryPath)
        } else {
            pluginManager.activatePlugin(withName: entryPath)
        }

        refreshPluginList()
        if clickedRow < (pluginTable?.numberOfRows ?? 0) {
            pluginTable?.selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
        }
    }

    @IBAction @objc(delete:)
    public func delete(_ sender: Any!) {
        // Capture the entry before the confirmation runs a nested event loop.
        guard let row = pluginTable?.selectedRow,
              let entryPath = arrangedPlugin(atRow: row)?["entryPath"] as? String else { return }

        if HorosAlertPanel.runInformational(title: NSLocalizedString("Delete a plugin", comment: ""),
                                            message: NSLocalizedString("Are you sure you want to delete the selected plugin?", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""),
                                            alternateButton: NSLocalizedString("Cancel", comment: ""),
                                            otherButton: nil) == HorosAlertPanel.defaultResponse {
            pluginManager.deletePlugin(withName: entryPath)
            refreshPluginList()
        }
    }

    @IBAction @objc(modifiyAvailability:)
    public func modifiyAvailability(_ sender: Any!) {
        guard let row = pluginTable?.clickedRow,
              let entryPath = arrangedPlugin(atRow: row)?["entryPath"] as? String else { return }
        pluginManager.changeAvailabilityOfPlugin(withName: entryPath, to: (sender as? NSControl)?.selectedCell()?.title)

        refreshPluginList() // needed to restore the availability menu in case the user did provided a good admin password
    }

    @IBAction @objc(loadPlugins:)
    public func loadPlugins(_ sender: Any!) {
        pluginManager.setMenus(filtersMenu, roisMenu, othersMenu, dbMenu)
    }

    @objc(windowWillClose:)
    public func windowWillClose(_ aNotification: Notification) {
        self.window?.acceptsMouseMovedEvents = false
        let downloads = downloadingPlugins.withLock { downloads in
            let pending = Array(downloads.values)
            downloads.removeAll()
            return pending
        }
        for download in downloads { download.cancel() }
        downloadStatusProgressIndicator?.stopAnimation(self)
        downloadStatusProgressIndicator?.isHidden = true

        do {
            try HorosObjCException.perform {
                self.refreshPluginList()
            }
        } catch {
            NSLog("windowwillClose exception pluginmanagercontroller: %@", Self.formatted((error as NSError).userInfo[HorosObjCExceptionKey]))
        }
    }

    @IBAction public override func showWindow(_ sender: Any?) {
        if self.window?.isVisible == true {
            self.window?.makeKeyAndOrderFront(nil)
            return
        }

        // The viewers stay open: nothing done here unloads the code of a plugin, and what needs it asks for a restart.
        super.showWindow(sender)

        refreshPluginList()

        showProtectedModeNotice()

        configurePluginLoadDetails()

        downloadStatusTextField?.isHidden = true
        downloadStatusProgressIndicator?.isHidden = true

        // If we need to remove a plugin with a custom pref pane
        for window in NSApp.windows {
            if window.windowController is PreferencesWindowController {
                window.close()
            }
        }

        self.window?.makeKeyAndOrderFront(nil)
    }

    @objc(configurePluginLoadDetails)
    public func configurePluginLoadDetails() {
        guard let view = installedPluginsTabViewItem?.view, let uninstallPluginButton,
              view.viewWithTag(16601) == nil else { return }
        // The nib gives the button that uninstalls a plugin the width of its
        // English title, and its row, shared with three more buttons, has no
        // room for the widest translation of each in every language: the
        // button takes what its own title needs, from its trailing edge.
        if let needed = uninstallPluginButton.cell?.cellSize.width.rounded(.up), needed > uninstallPluginButton.frame.width {
            var frame = uninstallPluginButton.frame
            frame.origin.x -= needed - frame.width
            frame.size.width = needed
            uninstallPluginButton.frame = frame
        }
        let install = NSButton(title: NSLocalizedString("Install Plugin...", comment: ""), target: self, action: #selector(installPlugin(_:)))
        let details = NSButton(title: NSLocalizedString("Loading Details...", comment: ""), target: self, action: #selector(showPluginLoadDetails(_:)))
        details.tag = 16601
        let actions = NSStackView(views: [install, details])
        actions.alignment = .centerY
        actions.spacing = 8
        actions.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(actions)
        // At the other end of the row, under the list's left edge: installers of
        // plugins made for Horos or OsiriX only know those applications' folders.
        let importAgain = NSButton(title: NSLocalizedString("Import Plugins from Horos or OsiriX…", comment: ""), target: self, action: #selector(importLegacyPlugins(_:)))
        importAgain.tag = Self.importButtonTag
        importAgain.translatesAutoresizingMaskIntoConstraints = false
        importAgain.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        importAgain.lineBreakMode = .byTruncatingTail
        view.addSubview(importAgain)
        NSLayoutConstraint.activate([
            actions.trailingAnchor.constraint(equalTo: uninstallPluginButton.leadingAnchor, constant: -8),
            actions.centerYAnchor.constraint(equalTo: uninstallPluginButton.centerYAnchor),
            importAgain.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Self.protectedModeNoticeInset),
            importAgain.centerYAnchor.constraint(equalTo: uninstallPluginButton.centerYAnchor),
            importAgain.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -8),
        ])
    }

    static let importButtonTag = 16602

    /// Looks again in the plugins folders of Horos and OsiriX for what was
    /// installed or updated there since the copy offered at the first launch.
    @objc(importLegacyPlugins:)
    public func importLegacyPlugins(_ sender: Any?) {
        guard let window else { return }
        LegacySupportImportPrompt.importPluginsAgain(attachedTo: window,
            replace: { source, installed in try PluginManager.replaceInstalledPlugin(at: installed, with: source) },
            finished: { [weak self] changed in
                guard changed else { return }
                self?.refreshPluginList()
                PluginManager.askForRestartAfterPluginChanges()
            })
    }

    /// Why every plugin reads Blocked while protected mode is on, and how to
    /// get them back. The nib's label is one line of a fixed width, which cut
    /// the sentence in the longer languages: here it takes the width of the
    /// list and the lines it needs between the list and the buttons.
    private func showProtectedModeNotice() {
        guard let label = protectedModeLabel else { return }
        label.isHidden = !DCMPix.isRunOsiriXInProtectedModeActivated()
        guard !label.isHidden, let container = label.superview else { return }
        label.stringValue = NSLocalizedString("Protected Mode: plugins are not loaded in this session. Quit IsiX DICOM Viewer and open it again to load them.", comment: "")
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.cell?.isScrollable = false
        label.cell?.wraps = true
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.frame = NSRect(x: Self.protectedModeNoticeInset, y: 46, width: container.bounds.width - 2 * Self.protectedModeNoticeInset, height: Self.protectedModeNoticeHeight)
        label.autoresizingMask = [.width, .maxYMargin]
    }

    /// The notice's margin in the tab, the list's own, and the height left
    /// between the list and the buttons.
    static let protectedModeNoticeInset: CGFloat = 11
    static let protectedModeNoticeHeight: CGFloat = 44

    /// What Loading Details says of a row: why the plugin is in its state, and
    /// where its bundle is. A row can be a symbolic link or an alias to a
    /// bundle kept elsewhere, and two rows can be one bundle: the location is
    /// the row's path with every link and alias in it resolved, and is left
    /// out when that leads nowhere.
    static func loadDetails(reason: String, path: String?) -> String {
        guard let path, let location = PluginFolderScan.destination(ofEntryAt: path) else { return reason }
        let line = String(format: NSLocalizedString("Bundle location: %@", comment: "Where the bundle of a plugin is on disk"), location)
        return reason.isEmpty ? line : reason + "\n\n" + line
    }

    @objc(showPluginLoadDetails:)
    public func showPluginLoadDetails(_ sender: Any!) {
        let rows = pluginsArrayController?.arrangedObjects as? NSArray
        let row = pluginTable?.selectedRow ?? 0
        let alert = NSAlert()
        if row < 0 || row >= (rows?.count ?? 0) {
            alert.messageText = NSLocalizedString("Select a plugin first", comment: "")
        } else {
            let plugin = rows?.object(at: row) as? NSDictionary
            alert.messageText = "\(Self.formatted(plugin?["name"])): \(Self.formatted(plugin?["loadState"]))"
            alert.informativeText = Self.loadDetails(reason: plugin?["loadReason"] as? String ?? "", path: plugin?["path"] as? String)
        }
        alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
        if let window = self.window {
            alert.beginSheetModal(for: window, completionHandler: nil)
        }
    }

    /// The texts of the nib come from the catalog in a language that has no
    /// copy of it.
    public override func loadWindow() {
        if !loadWindowReadingCatalog() { super.loadWindow() }
    }

    public override func awakeFromNib() {
        super.awakeFromNib()

    }

    /// The nib holds every column of the list of the installed plugins at
    /// one width, and their sum is 9 points more than the list's view, which
    /// has no horizontal scroller: the column of the names, the widest, is
    /// let narrow to 200 points and gives the list the width of its view,
    /// then and when the window is made narrower. A column whose header
    /// needs more than the nib gave it, in a language with a longer one,
    /// takes the room from the names too, and none can be made narrower than
    /// its header after that.
    public override func windowDidLoad() {
        super.windowDidLoad()
        addClinicalUseNotice()
        if let item = tabView?.tabViewItems.first(where: { ($0.identifier as? String) == "catalog" }) {
            catalogPane.attach(to: self, item: item)
        }
        guard let pluginTable else { return }
        if let names = pluginTable.tableColumns.max(by: { $0.width < $1.width }) {
            names.minWidth = min(names.minWidth, 200)
        }
        PaneFit.fitColumns(of: pluginTable)
        for column in pluginTable.tableColumns where !column.title.isEmpty {
            column.minWidth = max(column.minWidth, ceil(column.headerCell.cellSize.width))
        }
        pluginTable.sizeToFit()
    }

    // The footer belongs to the window so it stays visible on both tabs, outside the scrolling lists.
    private func addClinicalUseNotice() {
        guard let tabView, let content = tabView.superview else { return }
        let notice = NSTextField(wrappingLabelWithString: NSLocalizedString("IsiX does not validate plugins for clinical use.", comment: "Plugin Manager footer"))
        notice.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        notice.textColor = .secondaryLabelColor
        notice.alignment = .center
        var tabs = tabView.frame
        notice.preferredMaxLayoutWidth = tabs.width
        let height = ceil(notice.fittingSize.height)
        notice.frame = NSRect(x: tabs.minX, y: tabs.minY, width: tabs.width, height: height)
        notice.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(notice)
        tabs.origin.y += height + 4
        tabs.size.height -= height + 4
        tabView.frame = tabs
    }

    @objc(refreshPluginList)
    public func refreshPluginList() {
        let selectedIndexes = pluginTable?.selectedRowIndexes

        pluginManager.setMenus(filtersMenu, roisMenu, othersMenu, dbMenu)

        self.willChangeValue(forKey: "plugins")
        pluginsArray.removeAllObjects()
        pluginsArray.addObjects(from: (pluginManager.pluginsList() as? [Any]) ?? [])
        self.didChangeValue(forKey: "plugins")

        if let selectedIndexes = selectedIndexes {
            pluginTable?.selectRowIndexes(selectedIndexes, byExtendingSelection: false)
        }
    }

    // MARK: NSTabView Delegate methods

    @objc(tabView:willSelectTabViewItem:)
    public func tabView(_ tabView: NSTabView, willSelect tabViewItem: NSTabViewItem?) {
        if tabViewItem?.identifier as? String == "catalog" { catalogPane.reload() }
        if tabViewItem?.isEqual(to: installedPluginsTabViewItem) == true {
            refreshPluginList()
        }
    }

    // MARK: download

    @objc(fakeThread:)
    nonisolated public func fakeThread(_ downloadedFilePath: String!) {
        guard let downloadedFilePath,
              let download = downloadingPlugins.withLock({ $0[downloadedFilePath] }) else { return }
        autoreleasepool {
            while true {
                if Thread.current.isCancelled { download.cancel() }
                let state = download.waitForProgress()
                if state.expected > 0 {
                    Thread.current.progress = CGFloat(Double(state.received) / Double(state.expected))
                }
                if state.finished { break }
            }
        }
    }

    /// Starts the download of a plugin to the temporary folder, unless the same file is
    /// already downloading.
    private func downloadPlugin(from downloadURL: String?) {
        guard let downloadURL, let components = URLComponents(string: downloadURL),
              let encodedName = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).last,
              let fileName = String(encodedName).removingPercentEncoding,
              !fileName.isEmpty, !fileName.contains("/"), fileName != ".", fileName != ".." else {
            NSLog("Invalid plugin download filename")
            return
        }
        // Query/fragment belong to the request URL, never to the local filename.
        let downloadedFilePath = (FileManager.default.tmpDirPath() as NSString).appendingPathComponent(fileName)

        guard let url = components.url, PluginPackageDownload.accepts(url) else {
            downloadStatusTextField?.isHidden = false
            downloadStatusTextField?.stringValue = NSLocalizedString("Download failed", comment: "")
            return
        }
        guard downloadingPlugins.withLock({ $0[downloadedFilePath] == nil }) else {
            NSLog("---- Already downloading...")
            return
        }
        let download = PluginPackageDownload(url: url, destination: URL(fileURLWithPath: downloadedFilePath),
            progress: { [weak self] download, received, expected in
                DispatchQueue.main.async {
                    guard let self, self.downloadingPlugins.withLock({ $0[downloadedFilePath] === download }) else { return }
                    let (_, indicator) = self.statusControls(forPath: downloadedFilePath)
                    indicator?.isIndeterminate = expected <= 0
                    if expected > 0 { indicator?.doubleValue = 100 * Double(received) / Double(expected) }
                }
            }, completion: { [weak self] download, error in
                // From the main run loop: a failure, a refused plugin or a
                // replaced one is a modal alert, and the main queue goes on meanwhile.
                onMainRunLoop {
                    guard let self else { download.cancel(); return }
                    self.finishDownload(download, atPath: downloadedFilePath, error: error)
                }
            })
        downloadingPlugins.withLock { $0[downloadedFilePath] = download }
        let (field, indicator) = statusControls(forPath: downloadedFilePath)
        field?.isHidden = false
        field?.stringValue = NSLocalizedString("Downloading...", comment: "")
        indicator?.isHidden = false
        indicator?.isIndeterminate = true
        indicator?.startAnimation(self)
        let thread = PluginDownloadActivity(onCancel: { download.cancel() }) { [weak self] in
            self?.fakeThread(downloadedFilePath)
        }
        thread.name = NSLocalizedString("Plugin download...", comment: "")
        thread.status = downloadURL
        thread.supportsCancel = true
        ThreadsManager.default().addThreadAndStart(thread)
        download.start()
    }

    /// Downloads and installs a newer version of an installed plugin, found by
    /// PluginManager's update check, and reports in the status line below the
    /// plugin list.
    @objc(downloadPluginUpdate:)
    public func downloadPluginUpdate(_ downloadURL: String!) {
        self.downloadURL = downloadURL as NSString?
        downloadPlugin(from: downloadURL)
    }

    private func statusControls(forPath path: String) -> (NSTextField?, NSProgressIndicator?) {
        return (downloadStatusTextField, downloadStatusProgressIndicator)
    }

    private func finishDownload(_ download: PluginPackageDownload, atPath path: String, error: Error?) {
        // A closed window removes its transfers before cancellation. A queued
        // success from that generation must never reach installation.
        guard downloadingPlugins.withLock({ $0[path] === download }) else { return }
        _ = downloadingPlugins.withLock { $0.removeValue(forKey: path) }
        let (field, indicator) = statusControls(forPath: path)
        indicator?.isHidden = true
        indicator?.stopAnimation(self)
        if let error = error ?? download.terminalError {
            field?.isHidden = false
            field?.stringValue = NSLocalizedString("Download failed", comment: "")
            if (error as NSError).code != NSURLErrorCancelled {
                HorosAlertPanel.runCritical(title: NSLocalizedString("Download failed", comment: ""), message: error.localizedDescription,
                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            }
            return
        }
        field?.stringValue = NSLocalizedString("Plugin downloaded", comment: "")
        installDownloadedPlugin(atPath: path)
        NotificationCenter.default.post(name: .AppPluginDownloadInstallDidFinish, object: self, userInfo: nil)
    }

    // MARK: install / uinstall

    @objc(installDownloadedPluginAtPath:)
    public func installDownloadedPlugin(atPath path: String!) {
        downloadedFilePath = path as NSString?
        let statusTextField = downloadStatusTextField
        let statusProgressIndicator = downloadStatusProgressIndicator

        statusProgressIndicator?.isHidden = false
        statusProgressIndicator?.startAnimation(self)

        statusTextField?.stringValue = NSLocalizedString("Installing...", comment: "")

        var pluginPath: String? = path

        if isZippedFile(atPath: path) && unZipFile(atPath: path) {
            pluginPath = (path as NSString).deletingPathExtension
            try? FileManager.default.removeItem(atPath: path)
        } else {
            statusTextField?.stringValue = NSLocalizedString("Error: bad zip file", comment: "")
            statusProgressIndicator?.isHidden = true
            statusProgressIndicator?.stopAnimation(self)
            return
        }

        let pluginFileName = (pluginPath as NSString?)?.lastPathComponent

        // Checked before the installed copy is touched: a download that does
        // not inspect clean by its format's rules replaces nothing.
        if let refusal = PluginManager.pluginInstallRefusal(atPath: pluginPath) {
            statusTextField?.isHidden = true
            statusProgressIndicator?.isHidden = true
            statusProgressIndicator?.stopAnimation(self)
            HorosAlertPanel.runCritical(title: NSLocalizedString("Plugin", comment: ""),
                                        message: String(format: NSLocalizedString("The plugin cannot be installed. The existing installation was preserved. %@", comment: ""), refusal),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }

        guard let pluginPath, let pluginFileName else { return }
        let installed = (pluginManager.pluginsList() ?? []).compactMap { row -> (path: String, active: Bool)? in
            guard let row = row as? NSDictionary, let path = row["entryPath"] as? String,
                  (path as NSString).lastPathComponent == pluginFileName else { return nil }
            return (path, row["active"] as? Bool ?? false)
        }
        guard installed.count <= 1 else {
            statusProgressIndicator?.isHidden = true
            statusProgressIndicator?.stopAnimation(self)
            statusTextField?.isHidden = true
            HorosAlertPanel.runCritical(title: NSLocalizedString("Plugin", comment: ""),
                                        message: NSLocalizedString("Multiple installations of this plugin exist. Resolve the duplicates in Plugins Manager before updating. No installation was changed.", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }
        let installedPath: String
        if let existing = installed.first {
            // Keep the old installation until the replacement has passed
            // preflight and can be swapped in, including for disabled plugins.
            installedPath = existing.path
            do {
                let source = URL(fileURLWithPath: pluginPath)
                let destination = URL(fileURLWithPath: installedPath)
                try PluginManager.replaceInstalledPlugin(at: destination, with: source)
                if source.resolvingSymlinksInPath() != destination.resolvingSymlinksInPath() {
                    try? FileManager.default.removeItem(at: source)
                }
                PluginManager.askForRestartAfterPluginChanges()
            } catch {
                statusProgressIndicator?.isHidden = true
                statusProgressIndicator?.stopAnimation(self)
                statusTextField?.isHidden = true
                HorosAlertPanel.runCritical(title: NSLocalizedString("Plugin", comment: ""),
                                            message: String(format: NSLocalizedString("The plugin update could not be completed. The existing installation was preserved. Check destination permissions and available space. %@", comment: ""), error.localizedDescription),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                return
            }
        } else {
            let installDirectoryPath = pluginManager.userActivePluginsDirectoryPath()
            installedPath = (installDirectoryPath as NSString?)?.appendingPathComponent(pluginFileName) ?? ""
            guard !installedPath.isEmpty, pluginManager.movePlugin(fromPath: pluginPath, toPath: installedPath) else {
                statusTextField?.stringValue = NSLocalizedString("The plugin could not be moved. Its activation or location change was not completed. Check folder permissions and try again.", comment: "")
                statusProgressIndicator?.isHidden = true
                statusProgressIndicator?.stopAnimation(self)
                return
            }
        }

        // Load only the bundle actually installed, and never report a failed move as success.
        if installed.first?.active != false { pluginManager.loadPlugin(atPath: installedPath) }

        statusTextField?.stringValue = NSLocalizedString("Plugin Installed", comment: "")
        statusProgressIndicator?.isHidden = true
        statusProgressIndicator?.stopAnimation(self)

        refreshPluginList()
    }

    @objc(isZippedFileAtPath:)
    public func isZippedFile(atPath path: String!) -> Bool {
        return ((path as NSString?)?.pathExtension as NSString?)?.isEqual(to: "zip") ?? false
    }

    @objc(unZipFileAtPath:)
    public func unZipFile(atPath path: String!) -> Bool {
        if ((path as NSString?)?.length ?? 0) == 0 {
            return false
        }

        do {
            let literal = try ZipLiteralPath(path)
            defer { literal.remove() }
            try HorosObjCException.perform {
                let aTask = Process()
                var args = [String]()

                args.append("-o")
                args.append(literal.path)
                args.append("-d")
                args.append((path as NSString).deletingLastPathComponent)
                aTask.launchPath = "/usr/bin/unzip"
                aTask.arguments = args
                aTask.launch()
                while aTask.isRunning {
                    Thread.sleep(forTimeInterval: 0.1)
                }

                //[aTask waitUntilExit];		// <- This is VERY DANGEROUS : the main runloop is continuing...
            }
        } catch {
            NSLog("***** exception in %@: %@", "-[PluginManagerController unZipFileAtPath:]", Self.formatted((error as NSError).userInfo[HorosObjCExceptionKey] ?? error.localizedDescription))
        }

        if FileManager.default.fileExists(atPath: (path as NSString).deletingPathExtension) {
            return true
        } else {
            return false
        }
    }

}

/// The immutable Sendable callbacks can run on the activity and cancelling
/// threads. Forward cancellation even before Thread starts its main method.
/// This adapter goes away when ThreadsManager accepts an async activity.
private final class PluginDownloadActivity: Thread {
    private let onCancel: @Sendable () -> Void
    private let work: @Sendable () -> Void

    init(onCancel: @escaping @Sendable () -> Void, work: @escaping @Sendable () -> Void) {
        self.onCancel = onCancel
        self.work = work
        super.init()
    }

    override func main() { work() }

    override func cancel() {
        super.cancel()
        onCancel()
    }
}

/// One package transfer, shared by URLSession's serial delegate queue and the
/// activity thread. Every mutable transfer field is protected by `condition`;
/// session/task are configured before publication and never replaced. This
/// synchronous delegate/activity bridge needs @unchecked Sendable until the
/// legacy ThreadsManager activity becomes an async consumer.
private final class PluginPackageDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    // The legacy selector supplies only a URL. The catalog separately verifies
    // its pinned package hash. Neither path should downgrade to plaintext.
    nonisolated static func accepts(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(Self.accepts) == true ? request : nil)
    }

    private let condition = NSCondition()
    private let destination: URL
    private let progress: @Sendable (PluginPackageDownload, Int64, Int64) -> Void
    private let completion: @Sendable (PluginPackageDownload, Error?) -> Void
    private var session: URLSession!
    private var task: URLSessionDownloadTask!
    private var received: Int64 = 0
    private var expected: Int64 = -1
    private var finished = false
    private var staged = false
    private var failure: Error?

    init(url: URL, destination: URL,
         progress: @escaping @Sendable (PluginPackageDownload, Int64, Int64) -> Void,
         completion: @escaping @Sendable (PluginPackageDownload, Error?) -> Void) {
        self.destination = destination
        self.progress = progress
        self.completion = completion
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        task = session.downloadTask(with: url)
    }

    func start() { task.resume() }

    var terminalError: Error? {
        condition.lock()
        defer { condition.unlock() }
        return failure
    }

    func waitForProgress() -> (finished: Bool, received: Int64, expected: Int64) {
        condition.lock()
        defer { condition.unlock() }
        if !finished { _ = condition.wait(until: Date(timeIntervalSinceNow: 0.1)) }
        return (finished, received, expected)
    }

    func cancel() {
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        condition.lock()
        failure = error
        let notify = !finished
        finished = true
        if staged { try? FileManager.default.removeItem(at: destination); staged = false }
        condition.broadcast()
        condition.unlock()
        session.invalidateAndCancel()
        if notify { completion(self, error) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        condition.lock()
        guard !finished else { condition.unlock(); return }
        received = totalBytesWritten
        expected = totalBytesExpectedToWrite
        condition.signal()
        condition.unlock()
        progress(self, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode), response.statusCode != 206 else {
                throw NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP \((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0)"])
            }
            let size = (try FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?.int64Value ?? 0
            // Content-Length describes the encoded representation. Foundation
            // may decompress it, so compare only when no encoding is applied.
            if size == 0 || (response.value(forHTTPHeaderField: "Content-Encoding") == nil &&
                            response.expectedContentLength >= 0 && size != response.expectedContentLength) {
                throw NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotDecodeContentData)
            }
            // Test the central directory AND every member CRC before allowing
            // extraction. A complete HTTP body may still be a truncated ZIP.
            let validation = Process()
            validation.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            validation.arguments = ["-tq", location.path]
            validation.standardOutput = FileHandle.nullDevice
            validation.standardError = FileHandle.nullDevice
            try validation.run()
            validation.waitUntilExit()
            guard validation.terminationStatus == 0 else {
                throw NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotDecodeContentData)
            }
            condition.lock()
            defer { condition.unlock() }
            guard !finished else { return }
            // URLSession deletes its temporary file after this callback. Move
            // only the fully validated package to the existing destination.
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            staged = true
        } catch {
            condition.lock()
            if !finished { failure = error }
            condition.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        condition.lock()
        guard !finished else { condition.unlock(); return }
        failure = error ?? failure
        if failure == nil && !staged { failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotCreateFile) }
        if failure != nil && staged { try? FileManager.default.removeItem(at: destination); staged = false }
        finished = true
        let result = failure
        condition.broadcast()
        condition.unlock()
        session.finishTasksAndInvalidate()
        completion(self, result)
    }
}

#endif
