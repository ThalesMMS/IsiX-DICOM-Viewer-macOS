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
import CoreData
import IsiXDatabase
import IsiXImaging
import IsiXPreferences

/// The menus of the main menu bar that the application fills in: the menus
/// found by their resource identifier, the presets menus of the Viewer menu
/// (window level and width, colour tables, convolution filters, opacity
/// tables), the workspace states saved as DICOM SR, and Recent Studies.
///
/// MainMenu.xib keeps the application controller as the delegate of the
/// workspace menu and as the owner of the Recent Studies outlet; it hands
/// both over to this object.
@MainActor
final class ApplicationMenus: NSObject, NSMenuItemValidation {

    typealias MenuSource = @MainActor () -> NSMenu?

    private let processGraph: ProcessGraph
    /// The Recent Studies menu of the nib, read when needed: the nib sets the
    /// outlet after this object is made.
    private let recentStudiesMenu: MenuSource

    /// The studies opened last, the latest first, of every database, and the
    /// album each was opened from. The menu shows those of the database the
    /// database window shows.
    private var recentStudies = RecentStudies()
    /// Tells when the database window shows another database, whose recent
    /// studies the menu then shows.
    private var shownDatabaseObservation: NSKeyValueObservation? = nil

    /// Made by the process graph, the one set of menus of the process.
    init(recentStudiesMenu: @escaping MenuSource, processGraph: ProcessGraph) {
        self.recentStudiesMenu = recentStudiesMenu
        self.processGraph = processGraph
        super.init()
    }

    // MARK: - Lookup

    // Resource identifiers remain stable when menu titles or positions change.
    func viewerMenu() -> NSMenu? { ApplicationMenuLookup.submenu(in: NSApp.mainMenu, identifier: "org.horos.menu.viewer") }
    func fileMenu() -> NSMenu? { ApplicationMenuLookup.submenu(in: NSApp.mainMenu, identifier: "org.horos.menu.file") }
    func exportMenu() -> NSMenu? { ApplicationMenuLookup.submenu(in: fileMenu(), identifier: "org.horos.menu.export") }
    func imageTilingMenu() -> NSMenu? { ApplicationMenuLookup.submenu(in: viewerMenu(), identifier: "org.horos.menu.image-tiling") }
    func orientationMenu() -> NSMenu? { ApplicationMenuLookup.submenu(in: viewerMenu(), identifier: "org.horos.menu.orientation") }
    func opacityMenu() -> NSMenu? { ApplicationMenuLookup.submenu(in: viewerMenu(), identifier: "org.horos.menu.opacity") }
    func wlwwMenu() -> NSMenu? { ApplicationMenuLookup.submenu(in: viewerMenu(), identifier: "org.horos.menu.wlww") }
    func convMenu() -> NSMenu? { ApplicationMenuLookup.submenu(in: viewerMenu(), identifier: "org.horos.menu.convolution") }
    func clutMenu() -> NSMenu? { ApplicationMenuLookup.submenu(in: viewerMenu(), identifier: "org.horos.menu.clut") }
    func workspaceMenu() -> NSMenu? { ApplicationMenuLookup.submenu(in: viewerMenu(), identifier: "org.horos.menu.workspace") }

    /// In debug builds, says in the log which menu a nib change lost.
    func testMenus() {
        #if DEBUG
        NSLog("Testing localization for menus")
        let menus: [(String, NSMenu?)] = [
            ("viewerMenu", viewerMenu()), ("fileMenu", fileMenu()), ("wlwwMenu", wlwwMenu()),
            ("imageTilingMenu", imageTilingMenu()), ("orientationMenu", orientationMenu()),
            ("opacityMenu", opacityMenu()), ("convMenu", convMenu()), ("clutMenu", clutMenu()),
            ("workspaceMenu", workspaceMenu()), ("exportMenu", exportMenu()),
        ]
        // The lookup no longer depends on the language: the localized pass
        // finds what the first one found.
        for suffix in ["", " Localized"] {
            for (name, menu) in menus where menu == nil {
                NSLog("******* WARNING MENU MOVED / RENAMED ! %@%@", name as NSString, suffix as NSString)
            }
        }
        #endif
    }

    // MARK: - Presets menus

    /// A presets menu of the Viewer menu, rebuilt when its presets change.
    private enum PresetMenu: CaseIterable {
        case opacity, windowLevel, convolution, colourTable

        /// The preference that holds the presets.
        var preferenceName: String {
            switch self {
            case .opacity: return ImagePresetPreferences.opacityTables.name
            case .windowLevel: return ImagePresetPreferences.windowLevelPresets.name
            case .convolution: return ImagePresetPreferences.convolutionPresets.name
            case .colourTable: return ImagePresetPreferences.colourTables.name
            }
        }

        /// The notification a change of the presets, or of the current one, posts.
        var notification: Notification.Name {
            switch self {
            case .opacity: return .OsirixUpdateOpacityMenu
            case .windowLevel: return .OsirixUpdateWLWWMenu
            case .convolution: return .OsirixUpdateConvolutionMenu
            case .colourTable: return .OsirixUpdateCLUTMenu
            }
        }
    }

    /// Each presets menu once found, and the presets it was last built from.
    private var presetMenus: [PresetMenu: NSMenu] = [:]
    private var builtPresets: [PresetMenu: AnyObject] = [:]

    /// Rebuilds the presets menus whenever a viewer, a 3D window or the
    /// preferences tell that their presets may have changed.
    func observePresetChanges() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(opacityPresetsDidChange(_:)), name: PresetMenu.opacity.notification, object: nil)
        center.addObserver(self, selector: #selector(windowLevelPresetsDidChange(_:)), name: PresetMenu.windowLevel.notification, object: nil)
        center.addObserver(self, selector: #selector(convolutionPresetsDidChange(_:)), name: PresetMenu.convolution.notification, object: nil)
        center.addObserver(self, selector: #selector(colourTablePresetsDidChange(_:)), name: PresetMenu.colourTable.notification, object: nil)
    }

    /// Builds the four presets menus from the preferences, as the launch does.
    func updatePresetMenus() {
        for presets in PresetMenu.allCases { updatePresetMenu(presets) }
    }

    @objc private func opacityPresetsDidChange(_ note: Notification) { updatePresetMenu(.opacity) }
    @objc private func windowLevelPresetsDidChange(_ note: Notification) { updatePresetMenu(.windowLevel) }
    @objc private func convolutionPresetsDidChange(_ note: Notification) { updatePresetMenu(.convolution) }
    @objc private func colourTablePresetsDidChange(_ note: Notification) { updatePresetMenu(.colourTable) }

    private func menu(for presets: PresetMenu) -> NSMenu? {
        switch presets {
        case .opacity: return opacityMenu()
        case .windowLevel: return wlwwMenu()
        case .convolution: return convMenu()
        case .colourTable: return clutMenu()
        }
    }

    /// Rebuilds the menu of `presets` when the preference holds another
    /// dictionary than the one it was built from. The preferences hand out
    /// the same object until the value changes, so this compares objects,
    /// not contents; a value that is not a dictionary counts as none.
    private func updatePresetMenu(_ presets: PresetMenu) {
        if presetMenus[presets] == nil {
            presetMenus[presets] = menu(for: presets)
        }
        let stored = processGraph.preferences.object(forKey: presets.preferenceName)
        let dictionary = stored as? [String: Any]
        let current: AnyObject? = dictionary == nil ? nil : stored.map { $0 as AnyObject }
        guard current !== builtPresets[presets] else { return }
        builtPresets[presets] = current
        let names = ViewerPresetMenus.sortedNames(dictionary.map { Array($0.keys) } ?? [])
        guard let menu = presetMenus[presets] else { return }
        menu.removeAllItems()
        switch presets {
        case .opacity:
            menu.addItem(withTitle: NSLocalizedString("Linear Table", comment: ""), action: NSSelectorFromString("ApplyOpacity:"), keyEquivalent: "")
            for name in names {
                menu.addItem(withTitle: name, action: NSSelectorFromString("ApplyOpacity:"), keyEquivalent: "")
            }
            menu.addItem(NSMenuItem.separator())
            menu.addItem(withTitle: NSLocalizedString("Add an Opacity Table", comment: ""), action: NSSelectorFromString("AddOpacity:"), keyEquivalent: "")
        case .windowLevel:
            menu.addItem(withTitle: NSLocalizedString("Default WL & WW", comment: ""), action: NSSelectorFromString("ApplyWLWW:"), keyEquivalent: "l")
            menu.addItem(withTitle: NSLocalizedString("Other", comment: ""), action: NSSelectorFromString("ApplyWLWW:"), keyEquivalent: "")
            menu.addItem(withTitle: NSLocalizedString("Full dynamic", comment: ""), action: NSSelectorFromString("ApplyWLWW:"), keyEquivalent: "y")
            menu.addItem(NSMenuItem.separator())
            for (index, name) in names.enumerated() {
                menu.addItem(withTitle: ViewerPresetMenus.wlwwPresetTitle(index: index, name: name), action: NSSelectorFromString("ApplyWLWW:"), keyEquivalent: "")
            }
            menu.addItem(NSMenuItem.separator())
            menu.addItem(withTitle: NSLocalizedString("Add Current WL/WW", comment: ""), action: NSSelectorFromString("AddCurrentWLWW:"), keyEquivalent: "")
            // This opened the preset-naming sheet, the same one as the item above it,
            // so setting a window without saving it as a preset was reachable only
            // from the viewer's own pop-up menu, which wires it correctly.
            menu.addItem(withTitle: NSLocalizedString("Set WL/WW manually", comment: ""), action: NSSelectorFromString("SetWLWW:"), keyEquivalent: "")
        case .convolution:
            menu.addItem(withTitle: NSLocalizedString("No Filter", comment: ""), action: NSSelectorFromString("ApplyConv:"), keyEquivalent: "")
            menu.addItem(NSMenuItem.separator())
            for name in names {
                menu.addItem(withTitle: name, action: NSSelectorFromString("ApplyConv:"), keyEquivalent: "")
            }
            menu.addItem(NSMenuItem.separator())
            menu.addItem(withTitle: NSLocalizedString("Add a Filter", comment: ""), action: NSSelectorFromString("AddConv:"), keyEquivalent: "")
        case .colourTable:
            menu.addItem(withTitle: NSLocalizedString("No CLUT", comment: ""), action: NSSelectorFromString("ApplyCLUT:"), keyEquivalent: "")
            menu.addItem(NSMenuItem.separator())
            for name in names {
                menu.addItem(withTitle: name, action: NSSelectorFromString("ApplyCLUT:"), keyEquivalent: "")
            }
            menu.addItem(NSMenuItem.separator())
            menu.addItem(withTitle: NSLocalizedString("Add a CLUT", comment: ""), action: NSSelectorFromString("AddCLUT:"), keyEquivalent: "")
        }
    }

    // MARK: - Workspace states saved as DICOM SR

    /// What an item of the Load Workspace State DICOM SR menu loads.
    private final class SavedWorkspaceState {
        let study: DicomStudy
        let windowsState: [Any]
        init(study: DicomStudy, windowsState: [Any]) {
            self.study = study
            self.windowsState = windowsState
        }
    }

    /// The 2D viewers on screen.
    private func displayedViewers() -> [ViewerController] {
        ViewerController.getDisplayed2DViewers()?.compactMap { $0 as? ViewerController } ?? []
    }

    /// Fills the Load Workspace State DICOM SR menu with the states saved for
    /// the study selected in the database window, when it is the key window,
    /// or else for the study of the viewer the user is working in, a 3D window
    /// standing for the 2D viewer it was opened from.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        var study: DicomStudy? = nil
        if let browser = processGraph.currentBrowser, browser.window?.isKeyWindow == true {
            study = browser.selectedStudy()
        }
        if study == nil {
            // The viewers are listed in the order they were opened, which says
            // nothing of the one in use: they serve only when that one has no study.
            study = StudyViewers.activeViewer()?.currentStudy()
                ?? displayedViewers().lazy.compactMap { $0.currentStudy() }.first
        }

        if let study {
            var index: Int32 = 1
            for case let image as DicomImage in (study.allWindowsStateSRSeries() ?? []) {
                // The DICOM SR of a state is read by DCMTK through Objective-C,
                // which raises on a file it cannot read: that file is left out.
                let failure = HorosObjCException.caught {
                    let r: SRAnnotation? = SRAnnotation(contentsOfFile: image.completePathResolved())
                    let dataEncapsulated: Data? = r?.dataEncapsulated()
                    let viewers = dataEncapsulated.flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) } as? [Any]
                    guard let viewers, !viewers.isEmpty else { return }
                    let last = viewers.last as? [String: Any]

                    var name = last?["name"] as? String
                    if (name ?? "").isEmpty {
                        if last?["date"] != nil {
                            name = UserDefaults.formatDateTime(last?["date"] as? Date)
                        } else {
                            name = NSLocalizedString("State", comment: "").appendingFormat(" %d", index)
                            index += 1
                        }
                    }

                    let mi = NSMenuItem(title: name ?? "", action: #selector(ApplicationMenus.loadWindowsStateDICOMSR(_:)), keyEquivalent: "")
                    mi.representedObject = SavedWorkspaceState(study: study, windowsState: viewers)
                    mi.target = self
                    menu.addItem(mi)
                }
                if let failure { _N2LogExceptionImpl(failure, false, "-[AppController menuNeedsUpdate:]") }
            }
        }

        if menu.numberOfItems == 0 {
            menu.addItem(withTitle: NSLocalizedString("No saved state", comment: ""), action: nil, keyEquivalent: "")
        }
    }

    @objc private func loadWindowsStateDICOMSR(_ menuItem: NSMenuItem) {
        guard let saved = menuItem.representedObject as? SavedWorkspaceState else { return }
        let state: [Any]? = saved.windowsState
        let windowsState: Data? = state.flatMap { try? PropertyListSerialization.data(fromPropertyList: $0, format: .xml, options: 0) }
        guard let windowsState else { return }

        // Replace the current windows state of the study, with the content of the DICOM SR
        saved.study.windowsState = windowsState

        // The browser opens the study with its state only while the automatic
        // workspace load is on: on for this opening and this process, nothing stored.
        TemporaryPreferenceWork.during(ViewerPreferences.automaticWorkspaceLoad, at: true) {
            processGraph.currentBrowser?.databaseOpenStudy(saved.study)
        }
    }

    // MARK: - Recent Studies

    /// Puts the study first in Recent Studies, with the album the database
    /// window shows, and keeps the number of studies the preferences allow,
    /// those of the databases not shown counted with the others.
    ///
    /// The study is kept with its own database, which is not always the one
    /// shown: a search across the local databases lends their rows to the
    /// list. Such a study is in the menu when its database is shown.
    func addRecentStudy(_ studyID: NSManagedObjectID) {
        let shown = processGraph.browserDatabase?.baseDirPath
        guard let own = database(ofStudy: studyID)?.baseDirPath else { return }

        // The album selected in the window is one of the database it shows.
        let album: String? = own == shown ? processGraph.currentBrowser?.selectedAlbumName : nil
        // The preference is compared as an unsigned count, as the former code did.
        recentStudies.add(study: studyID.uriRepresentation().absoluteString, database: own, album: album,
                          limit: UInt(bitPattern: processGraph.preferences[DatabasePreferences.maxNumberOfRecentStudies]))

        followShownDatabase()
        buildRecentStudiesMenu()
    }

    /// The database a study's row belongs to: the open one whose store the
    /// ID names. An ID of no open database is taken for a row of the database
    /// shown, where it leaves the list unless that database finds it.
    private func database(ofStudy studyID: NSManagedObjectID) -> DicomDatabase? {
        let shown = processGraph.browserDatabase
        guard let coordinator = studyID.persistentStore?.persistentStoreCoordinator else { return shown }
        if shown?.managedObjectContext?.persistentStoreCoordinator === coordinator { return shown }
        let open = DicomDatabase.allDatabases()?.compactMap { $0 as? DicomDatabase } ?? []
        return open.first { $0.managedObjectContext?.persistentStoreCoordinator === coordinator } ?? shown
    }

    /// Rebuilds the menu each time the database window shows another
    /// database, from the first recent study on: the studies of the database
    /// left are hidden, those of the database shown come back.
    private func followShownDatabase() {
        guard shownDatabaseObservation == nil, let browser = processGraph.currentBrowser else { return }
        // The browser tells of its database on the main thread, where it switches.
        shownDatabaseObservation = browser.observe(\.database) { [weak self] _, _ in
            guard let self else { return }
            assumeMainActor(self) { $0.buildRecentStudiesMenu() }
        }
    }

    /// The study of a Recent Studies item, nil when the database shown no
    /// longer has it.
    private func recentStudy(of item: NSMenuItem?) -> DicomStudy? {
        guard let study = processGraph.browserDatabase?.object(withID: item?.representedObject) as? DicomStudy,
              !study.isDeleted else { return nil }
        return study
    }

    /// Opens the study of a Recent Studies item, in its album, alone. The
    /// viewers close only for a study that is there to open: one that is gone
    /// only leaves the menu, with a beep.
    @objc func loadRecentStudy(_ sender: Any?) {
        guard let study = recentStudy(of: sender as? NSMenuItem) else {
            buildRecentStudiesMenu()
            NSSound.beep()
            return
        }

        guard ViewerUnstoredROIs.allowsLeaving(processGraph.viewerRegistry.displayedViewers) else { return }
        ViewerController.closeAllWindows()

        let browser = processGraph.currentBrowser
        if let albumName = recentStudies.album(ofStudy: study.objectID.uriRepresentation().absoluteString, in: processGraph.browserDatabase?.baseDirPath) {
            browser?.selectAlbum(withName: albumName)
        }
        _ = browser?.selectThisStudy(study)
        browser?.databaseOpenStudy(study)
    }

    /// The Recent Studies menu: the recent studies of the database shown that
    /// it still has, found again by the URI of their rows. Those it no longer
    /// has leave the list; those of the other databases stay in it, out of
    /// the menu until their database is shown.
    func buildRecentStudiesMenu() {
        let menu = recentStudiesMenu()
        menu?.removeAllItems()

        let database = processGraph.browserDatabase
        let studies: [DicomStudy] = recentStudies.shown(in: database?.baseDirPath) { database?.object(withID: $0.study) as? DicomStudy }
        for study in studies {
            var components: [String] = []
            if let name = study.name, !name.isEmpty { components.append(name) }
            if let date = study.date { components.append(UserDefaults.dateTimeFormatter().string(from: date)) }
            if let studyName = study.studyName, !studyName.isEmpty { components.append(studyName) }
            if let modality = study.modality, !modality.isEmpty { components.append(modality) }

            let title = NSAttributedString(string: components.joined(separator: " / "), attributes: [NSAttributedString.Key.font: NSFont.boldSystemFont(ofSize: 14)])

            let menuItem = NSMenuItem(title: title.string, action: #selector(ApplicationMenus.loadRecentStudy(_:)), keyEquivalent: "")
            menuItem.attributedTitle = title
            menuItem.target = self
            menuItem.representedObject = study.objectID
            menu?.addItem(menuItem)
        }
    }

    /// Recent Studies: an item whose study is gone is off and disabled, one
    /// whose study a 2D viewer shows is checked. The workspace states are
    /// always enabled. AppKit asks for each item and enables it as answered,
    /// so that only the answer can disable it.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(ApplicationMenus.loadRecentStudy(_:)) else { return true }
        let study = recentStudy(of: item)
        let isShown = study.map { study in displayedViewers().contains { $0.currentStudy()?.objectID == study.objectID } } ?? false
        item.state = isShown ? .on : .off
        return study != nil
    }
}
