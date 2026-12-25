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

import AppKit
import CoreData
import IsiXContracts
import IsiXDICOMNetwork
import IsiXDatabase
import IsiXPreferences

/// `keyPath type value`, as predicateWithFormat: builds it from a %@ that
/// may be nil.
nonisolated func comparison(_ keyPath: String, _ type: NSComparisonPredicate.Operator, _ value: Any?,
                            options: NSComparisonPredicate.Options = []) -> NSPredicate {
    return NSComparisonPredicate(leftExpression: NSExpression(forKeyPath: keyPath), rightExpression: NSExpression(forConstantValue: value),
                                 modifier: .direct, type: type, options: options)
}

/// What the study list reads of a row: a study of a database or of a node.
enum StudyListItem {
    static func studyInstanceUID(_ item: Any) -> String? {
        if let study = item as? DicomStudy { return study.studyInstanceUID }
        return (item as? DCMTKStudyQueryNode)?.studyInstanceUID()
    }

    static func patientUID(_ item: Any) -> String? {
        if let study = item as? DicomStudy { return study.patientUID }
        return (item as? DCMTKStudyQueryNode)?.patientUID()
    }

    /// The patient of a row: of the study, for a series.
    static func patientUID(ofRow item: Any) -> String? {
        if let series = item as? DicomSeries { return series.study?.patientUID }
        return patientUID(item)
    }

    static func patientID(_ item: Any) -> String? {
        if let study = item as? DicomStudy { return study.patientID }
        return (item as? DCMTKQueryNode)?.patientID()
    }

    static func rawFiles(_ item: Any) -> Int32 {
        if let study = item as? DicomStudy { return study.rawNoFiles()?.int32Value ?? 0 }
        return (item as? DCMTKStudyQueryNode)?.rawNoFiles()?.int32Value ?? 0
    }

    static func files(_ item: Any) -> Int32 {
        if let study = item as? DicomStudy { return study.noFiles()?.int32Value ?? 0 }
        return (item as? DCMTKStudyQueryNode)?.noFiles()?.int32Value ?? 0
    }

    /// How many of the files `distant`, a study as a node lists it, has are here
    /// in `item`, a row of the same study. A ROI, a report or an image made on
    /// this computer does not stand for one that did not come. On the queue of
    /// the study's context; `count` when it was read before.
    static func filesHere(_ item: Any, of distant: Any?, count: LocalFileCount? = nil) -> Int32 {
        guard let study = item as? DicomStudy else { return rawFiles(item) }
        let node = distant as? DCMTKStudyQueryNode, reported = Int(node?.noFiles()?.int32Value ?? 0)
        return Int32(clamping: (count ?? study.localFileCount).here(reported: reported) { node?.lastRetrieveStands(reported: reported) ?? false })
    }

    /// Whether `distant`, a study as a node lists it, has files that `item`, a
    /// row of the same study, has not: what the list and the web portal prefer
    /// or retrieve it for.
    static func hasMoreFiles(_ distant: Any?, than item: Any) -> Bool {
        guard let distant else { return false }
        return filesHere(item, of: distant) < files(distant)
    }

    static func isExpanded(_ item: Any) -> Bool {
        if let study = item as? DicomStudy { return study.expanded?.boolValue ?? false }
        return (item as? DCMTKStudyQueryNode)?.expanded()?.boolValue ?? false
    }

    /// The rows sorted by `descriptors`, the first that tells two rows apart
    /// deciding, the order of equal rows kept.
    static func sorted(_ items: [Any], by descriptors: [NSSortDescriptor]) -> [Any] {
        guard !descriptors.isEmpty else { return items }
        return items.enumerated().sorted { a, b in
            for descriptor in descriptors {
                switch descriptor.compare(a.element, to: b.element) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: continue
                }
            }
            return a.offset < b.offset
        }.map(\.element)
    }
}

/// The counts of the albums table as the database switch and the toolbar
/// still reach them: the number of rows counted, and forgetting them.
final class AlbumCountsAccess: Sendable {
    private let catalog: DatabaseAlbumCatalog

    init(catalog: DatabaseAlbumCatalog) {
        self.catalog = catalog
    }

    /// Whether any row is counted: 0 or 1.
    var count: Int { catalog.hasCounts ? 1 : 0 }

    /// Forgets the counts and the smart albums' distant studies.
    func removeAllObjects() {
        catalog.forgetCounts()
    }
}

/// What the browser's study list shows and how its albums table follows:
/// the list built from the database, the album, the time interval, the
/// modality and the search field, with the studies the PACS On-Demand nodes
/// found and a patient's other studies; the albums table, its counts, its
/// editing and the order and columns of the list for each album; and the
/// periodic refresh. The browser's nib actions, its tables' data source and
/// delegate and the selectors the plugins send forward here.
///
/// It lives on the main actor because it is the state of the window; the
/// albums and their counts are kept by the album catalog, which any thread
/// reads, and the counts are made on a thread of their own.
@MainActor final class StudyListContent {
    private unowned let browser: BrowserController
    private let processGraph: ProcessGraph
    private let preferences: any PreferenceStore

    /// The albums of the database shown, their counts and their rules.
    var catalog: DatabaseAlbumCatalog { browser.albumState.catalog }
    private var scheduler: AlbumCountScheduler<DatabaseAlbumCounter> { browser.albumState.countScheduler }

    /// The album whose order and columns the list shows, and the database it
    /// belongs to (compared only).
    private var shownLayout: AlbumLayoutKey?
    private var shownLayoutDatabase: ObjectIdentifier?

    /// What the status line under the list says of the list, as its last
    /// refresh found it.
    private var listDescription = ""

    /// What the list the last refresh built was asked for, and the second try
    /// of a refresh whose fetch failed.
    private var listed: ListRequest?
    private var entireDatabaseCount: Task<Void, Never>?
    private var failedRefreshRetry = FailedRefreshRetry()

    /// What the list showed when the index of a shared database was replaced,
    /// until the refresh that shows the new one.
    private var heldList: HeldOutlineList?

    /// The other databases the rows of the list come from, those a search
    /// across the databases added (FederatedListOrigins). Nothing else keeps
    /// them open, and a study whose database is gone has no context: it shows
    /// no database, a redraw leaves its row blank and reading it raises. Held
    /// from the refresh that lists the rows to the one that lists none of
    /// that database.
    private var federatedOrigins: [DicomDatabase] = []

    init(browser: BrowserController, processGraph: ProcessGraph, preferences: any PreferenceStore) {
        self.browser = browser
        self.processGraph = processGraph
        self.preferences = preferences
    }

    private var database: DicomDatabase? { browser.database }
    private var albumTable: NSTableView? { browser.horos_albumTable }

    // MARK: The albums

    /// The database's albums, from the catalog.
    func albums() -> [DicomAlbum] {
        database.map { CoreDataAlbumStore(database: $0).albums(cachedIn: catalog) } ?? []
    }

    /// The rows of the albums table: "Database" first, then the albums.
    func albumRows() -> [Any] {
        guard let database, database.managedObjectContext != nil else { return [] }
        let all: [String: String] = ["name": NSLocalizedString("Database", comment: "")]
        return [all] + albums()
    }

    /// The album at `row` of the albums table; nil for "Database" and past the albums.
    func album(atRow row: Int) -> DicomAlbum? {
        let rows = albumRows()
        return row >= 0 && row < rows.count ? rows[row] as? DicomAlbum : nil
    }

    /// The album selected in the table, found by name in `d`: the browser's
    /// database on the main thread, a private-queue one of it elsewhere when
    /// `d` is nil. Asked on any thread.
    nonisolated static func currentAlbumID(of browser: BrowserController, in d: DicomDatabase?) -> NSManagedObjectID? {
        let database: DicomDatabase? = d ?? (Thread.isMainThread ? browser.database : browser.database?.privateQueueIndependentDatabase() as? DicomDatabase)
        guard let albumName = browser.selectedAlbumName, let database else { return nil }
        return CoreDataAlbumStore(database: database).albumID(named: albumName)
    }

    /// Selects the album's row, when the table has it, and answers whether it has.
    @discardableResult
    func selectAlbumRow(_ album: DicomAlbum) -> Bool {
        guard let albumTable, let index = albumRows().firstIndex(where: { ($0 as AnyObject) === album }) else { return false }
        albumTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        return true
    }

    private var selectedAlbum: DicomAlbum? { album(atRow: albumTable?.selectedRow ?? -1) }

    /// Shows the albums as the database has them now, some added, renamed or
    /// deleted, with `album` selected. The albums are sorted by name and the table
    /// keeps the row selected, which another album may have by now. `sameList`: it
    /// was selected already, and the search and the time interval stay, whatever
    /// the settings say of an album selected.
    private func reloadAlbums(selecting album: DicomAlbum?, sameList: Bool = true) {
        catalog.forgetAlbums()
        albumTable?.reloadData()
        guard let album else { return }
        if sameList {
            BrowserController.searchKeptForDatabase.whileWorking { selectAlbumRow(album) }
        } else {
            let row = albumTable?.selectedRow
            // In the row of the album selected before, sorted after it now, the
            // table has no change to tell of, and the list is of another album.
            if selectAlbumRow(album), albumTable?.selectedRow == row {
                browser.tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification, object: albumTable))
            }
        }
        // The table tells of another row, not of another name in the same one, and
        // the imports and the nodes ask for the album selected by its name.
        if selectedAlbum === album { browser.selectedAlbumName = album.name }
    }

    /// Selects the albums of that name.
    /// Answers whether a row has an album of that name.
    @discardableResult
    func selectAlbum(named name: String?) -> Bool {
        var found = false
        for album in database.map({ CoreDataAlbumStore(database: $0).fetchAlbums() }) ?? [] where BrowserObjC.literallyEqual(album.name, name) {
            if selectAlbumRow(album) { found = true }
        }
        return found
    }

    /// Adds the default albums the database lacks.
    func addDefaultAlbums() {
        let selected = selectedAlbum
        database?.addDefaultAlbums()
        reloadAlbums(selecting: selected)
        refreshAlbums()
    }

    // MARK: Editing the albums

    /// The album name sheet, run modally on the browser: whether it ended with OK.
    private func runAlbumNameSheet() -> Bool {
        guard let sheet = browser.horos_newAlbum else { return false }
        browser.window?.beginSheet(sheet, completionHandler: nil)
        let result = NSApplication.shared.runModal(for: sheet)
        sheet.makeFirstResponder(nil)
        sheet.sheetParent?.endSheet(sheet)
        sheet.orderOut(nil)
        return result == .stop
    }

    /// Asks for a name and adds an album under it.
    func addAlbum() {
        guard runAlbumNameSheet(), let database else { return }
        let selected = selectedAlbum
        CoreDataAlbumStore(database: database).addAlbum(named: browser.horos_newAlbumName?.stringValue ?? "")
        reloadAlbums(selecting: selected)
        refreshAlbums()
        browser.outlineViewRefresh()
    }

    /// Asks for a smart album's name and filter and adds it.
    func addSmartAlbum() {
        let controller = SmartWindowController(database: database, browserWindow: processGraph.browserWindow)
        guard let sheet = controller.window else { return }
        browser.window?.beginSheet(sheet) { returnCode in
            self.smartAlbumSheetEnded(sheet, returnCode: returnCode.rawValue, album: nil)
            _ = controller
        }
    }

    /// The end of the smart album sheet: `album` is the album edited, nil for a new one.
    func smartAlbumSheetEnded(_ sheet: NSWindow, returnCode: Int, album existing: DicomAlbum?) {
        sheet.orderOut(nil)
        guard returnCode == NSApplication.ModalResponse.stop.rawValue, let database else { return }

        let controller = sheet.windowController as? SmartWindowController
        let selected = selectedAlbum
        // What the album edited was, read before the editor's name is stored.
        let formerName = existing?.name
        let wasSmart = existing?.smartAlbum?.boolValue ?? false
        let album = CoreDataAlbumStore(database: database).saveSmartAlbum(existing, name: controller?.name,
                                                                          predicateFormat: controller?.predicate?.predicateFormat)
        // The PACS On-Demand filter of a smart album is saved under the
        // album's name: renamed here, it is renamed with it, before the list
        // asks the nodes for the album again.
        if existing != nil, database.isLocal() {
            PACSOnDemandAlbumFilters(preferences: preferences).albumRenamed(from: formerName, isSmart: wasSmart, to: album?.name)
        }
        reloadAlbums(selecting: album, sameList: album === selected)

        browser.outlineViewRefresh()
        refreshAlbums()
    }

    /// Edits the album of a row, not the database's: the smart album sheet for
    /// a smart album, the name sheet for the others.
    func editAlbum(atRow row: Int?) {
        guard let row, row > 0, let database, database.isLocal(), let album = album(atRow: row) else { return }

        if album.smartAlbum?.boolValue == true {
            let controller = SmartWindowController(database: database, browserWindow: processGraph.browserWindow)
            // Before its window: the sheet chooses between the rows and the
            // text of the filter as its nib loads.
            controller.name = album.name
            controller.predicate = NSPredicate(format: album.predicateString ?? "")
            controller.album = album
            guard let sheet = controller.window else { return }
            browser.window?.beginSheet(sheet) { returnCode in
                self.smartAlbumSheetEnded(sheet, returnCode: returnCode.rawValue, album: album)
                _ = controller
            }
            return
        }

        browser.horos_newAlbumName?.stringValue = album.name ?? ""
        guard runAlbumNameSheet() else { return }
        let selected = selectedAlbum
        guard CoreDataAlbumStore(database: database).rename(album, to: browser.horos_newAlbumName?.stringValue ?? "") else { return }
        reloadAlbums(selecting: album, sameList: album === selected)
        refreshAlbums()
        browser.outlineViewRefresh()
    }

    /// Deletes the album; asks first unless it is an empty album.
    func remove(_ album: DicomAlbum) {
        let isSmart = album.smartAlbum?.boolValue ?? false
        if DatabaseAlbumCatalog.asksBeforeDeleting(isSmart: isSmart, studyCount: album.studies?.count ?? 0) {
            let message = String(format: NSLocalizedString("Are you sure you want to delete the album named %@?", comment: ""), album.name ?? "(null)")
            guard HorosAlertPanel.runInformational(title: NSLocalizedString("Delete Album", comment: ""), message: message,
                                                   defaultButton: NSLocalizedString("OK", comment: ""),
                                                   alternateButton: NSLocalizedString("Cancel", comment: ""),
                                                   otherButton: nil) == HorosAlertPanel.defaultResponse else { return }
        }
        guard let database else { return }
        let name = album.name, selected = selectedAlbum
        CoreDataAlbumStore(database: database).delete(album) {
            catalog.forgetAlbums()
            catalog.forgetCounts()
            albumTable?.reloadData()
        }
        // The PACS On-Demand filter of a smart album is saved under the
        // album's name and goes with the album: an album created later under
        // that name starts without one. Only for an album that was deleted,
        // and of a local database, whose albums the filters are saved for.
        if database.isLocal(), album.isDeleted || album.managedObjectContext == nil {
            PACSOnDemandAlbumFilters(preferences: preferences).albumDeleted(named: name, isSmart: isSmart)
        }
        // In the place of the album selected, deleted, the table selects the next one.
        reloadAlbums(selecting: selected === album ? selectedAlbum : selected)
        refreshAlbums()
        browser.outlineViewRefresh()
    }

    // MARK: The albums file

    /// Writes the albums to the file the person chose, and says why when it was
    /// not written.
    func saveAlbumsFile(toPath path: String) {
        guard let database else { return }
        do {
            guard try CoreDataAlbumStore(database: database).exportAlbumsFile(toPath: path) == 0 else { return }
            tell(NSLocalizedString("There are no albums to save.", comment: "Save Albums, in a database without albums"))
        } catch {
            tell(NSLocalizedString("The albums were not saved.", comment: "Save Albums, followed by the reason"), because: error)
        }
    }

    /// Adds the albums of the file the person chose or dropped, and says how many
    /// came in, or why none did.
    func importAlbumsFile(atPath path: String) {
        guard let database else { return }
        do {
            let selected = selectedAlbum
            let imported = try CoreDataAlbumStore(database: database).importAlbumsFile(atPath: path)
            reloadAlbums(selecting: selected)
            refreshAlbums()
            browser.outlineViewRefresh()
            tell(String(format: NSLocalizedString("Albums added: %1$ld\nAlbums already in the database: %2$ld", comment: "Import Albums, once the file was read; followed by the numbers of albums"),
                        imported.added, imported.found), style: .informational)
        } catch {
            tell(NSLocalizedString("The albums were not imported.", comment: "Import Albums, followed by the reason"), because: error)
        }
    }

    /// An alert on the window of the browser, which does not hold the work of
    /// the application while it is open.
    private func tell(_ message: String, because error: (any Error)? = nil, style: NSAlert.Style = .warning) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = message
        alert.informativeText = error?.localizedDescription ?? ""
        if let window = browser.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: The albums table

    /// The cell of a row of the albums table: the album's icon, its name and
    /// its number of studies, which is counted when the row has none yet.
    func willDisplayAlbumCell(_ cell: PrettyCell?, row: Int) {
        let size = CGFloat(browser.fontSize("dbAlbumFont"))
        cell?.font = row == 0 ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)

        let rows = albumRows()
        let item: Any? = row >= 0 && row < rows.count ? rows[row] : nil
        let isSmart = (item as? DicomAlbum)?.smartAlbum?.boolValue ?? false
        let isLocal = database?.isLocal() ?? false
        if isSmart {
            cell?.image = NSImage(named: isLocal ? "small_smartAlbum.tif" : "small_sharedSmartAlbum.tif")
        } else {
            cell?.image = NSImage(named: isLocal ? "small_album.tif" : "small_sharedAlbum.tif")
        }

        if let album = item as? DicomAlbum {
            cell?.title = album.name ?? ""
        } else if let all = item as? [String: String] {
            cell?.title = all["name"] ?? ""
        } else {
            cell?.title = ""
        }

        let noOfStudies: String
        switch catalog.count(atRow: row) {
        case .unknown:
            refreshAlbums()
            // It will be computed in a separate thread, and then displayed later.
            noOfStudies = "#"
        case .failed:
            noOfStudies = "#"
        case .counted(let count):
            noOfStudies = BrowserController.horos_decimalNumberFormatter.string(for: NSNumber(value: Int32(truncatingIfNeeded: count))) ?? "#"
        }
        cell?.rightText = noOfStudies as NSString
    }

    /// Whether a drop on `row` adds to an album: not to the database, nor to
    /// a smart album.
    func acceptsDrop(onRow row: Int) -> Bool {
        guard row != 0, let album = album(atRow: row) else { return false }
        return !(album.smartAlbum?.boolValue ?? false)
    }

    /// Adds the studies of the dragged rows (studies, series or images) to
    /// the album at `row`.
    func acceptDrop(_ info: any NSDraggingInfo, row: Int) -> Bool {
        guard acceptsDrop(onRow: row), let album = album(atRow: row), let database else { return false }

        // One pasteboard item per dragged row: read them all, not the first.
        let xids = BrowserController.databaseObjectXIDs(on: info.draggingPasteboard) ?? []
        var studies: [DicomStudy] = []
        for case let xid as String in xids {
            switch database.object(withID: NSManagedObject.uid(forXid: xid)) {
            case let study as DicomStudy: studies.append(study)
            case let series as DicomSeries: if let study = series.study { studies.append(study) }
            case let image as DicomImage: if let study = image.series?.study { studies.append(study) }
            default: break
            }
        }

        guard !studies.isEmpty else { return false }
        database.addStudies(studies, to: album)
        _ = database.save()
        refreshAlbums()
        return true
    }

    /// Another album is selected: the list shows it, the search and the time
    /// interval are cleared when `clearsSearch`, a smart album asks the nodes,
    /// and the list takes the album's order and columns.
    func albumSelectionChanged(clearsSearch: Bool) {
        let row = albumTable?.selectedRow ?? -1
        let rows = albumRows()

        browser.selectedAlbumName = nil
        if row >= 0 && row < rows.count {
            browser.selectedAlbumName = (rows[row] as? DicomAlbum)?.name ?? (rows[row] as? [String: String])?["name"]
        }

        if clearsSearch {
            // Clear search field
            browser.searchString = nil

            // Clear the time interval
            if (CustomIntervalPanel.sharedCustomIntervalPanel()?.window?.isVisible ?? false) == false {
                browser.timeIntervalType = 0
            }

            browser.modalityFilter = nil
        } else {
            browser.searchString = browser.searchString
        }

        refreshAlbums()

        // Distant Smart Albums
        if preferences[NetworkPreferences.searchesSmartAlbumStudiesOnDICOMNodes], row > 0,
           let album = album(atRow: row), album.smartAlbum?.boolValue == true {
            browser.search(forSmartAlbumDistantStudies: album.name)
        }

        // outlineview sortdescriptors
        saveLoadSortDescriptors()
    }

    // MARK: The order and the columns of the list for each album

    /// The album a layout belongs to: the whole database or an album.
    private enum AlbumLayoutKey: Equatable {
        case database
        case album(NSManagedObjectID)
    }

    /// What the user asks the list for (compared only). A refresh for the same
    /// is not the user's: the database changed, or the time passed.
    private struct ListRequest: Equatable {
        let album: AlbumLayoutKey
        /// The filter of a smart album as it is written, without its dates.
        let albumFilter: String?
        let database: ObjectIdentifier?
        /// The time interval chosen: its item of the menu, whose dates follow
        /// the time, with the dates when the user gives them.
        let interval: Int32
        let intervalStart: Date?, intervalEnd: Date?
        let modality: String?
        let search: String?, test: String?
    }

    private func layoutKey(of item: Any?) -> AlbumLayoutKey {
        (item as? DicomAlbum).map { .album($0.objectID) } ?? .database
    }

    /// The file of the layouts, in the database's folder.
    private var layoutFilePath: String? {
        database.map { ($0.dataBaseDirPath as NSString).appendingPathComponent("AlbumSortDescriptors.plist") }
    }

    /// The key of a layout in the file: the album's XID, or "Database".
    private func fileKey(_ key: AlbumLayoutKey) -> String? {
        switch key {
        case .database: return AlbumColumnLayout.databaseKey
        case .album(let objectID): return (database?.object(withID: objectID) as? NSManagedObject)?.xid()
        }
    }

    private func readLayoutFile() -> [String: Any]? {
        guard let path = layoutFilePath, let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// Keeps the list's order and columns of the album shown, and shows those
    /// of the album selected when it is another one.
    func saveLoadSortDescriptors() {
        guard browser.horos_databaseOutline != nil else { return }

        let shownDatabase = database.map(ObjectIdentifier.init)
        if shownDatabase != shownLayoutDatabase {
            shownLayout = nil
        }
        shownLayoutDatabase = shownDatabase

        let albums = albumRows()
        if albums.isEmpty { return }

        if let shownLayout {
            saveLayout(for: shownLayout)
        }

        // A selected row past the end of the albums, when the table has not
        // been reloaded since the albums changed, is taken as no selection.
        var selectedAlbum: Any?
        let selection = albumTable?.selectedRow ?? 0
        if selection >= 0 && selection < albums.count {
            selectedAlbum = albums[selection]
            if let shownLayout, layoutKey(of: selectedAlbum) == shownLayout {
                return
            }
        }

        shownLayout = database == nil ? nil : layoutKey(of: selectedAlbum)

        if let shownLayout {
            loadLayout(for: shownLayout)
        }
    }

    /// Stores the list's order and visible columns as the layout of `key`,
    /// dropping the layouts of the albums that are gone.
    private func saveLayout(for key: AlbumLayoutKey) {
        guard database != nil, let path = layoutFilePath, let fileKey = fileKey(key) else { return }
        let outline = browser.horos_databaseOutline

        var data: Data?
        do {
            let descriptors: [NSSortDescriptor]? = outline?.sortDescriptors
            data = try descriptors.map { try NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true) }
        } catch {
            NSLog("Unable to save album sort descriptors: %@", (error as NSError).localizedDescription)
            return
        }
        if let data, RestrictedUnarchiver.sortDescriptors(with: data) == nil { return }

        let columns = (outline?.tableColumns ?? []).filter { !$0.isHidden }
            .map { AlbumColumnLayout.Column(identifier: $0.identifier.rawValue, width: Int($0.width)) }
        let living = Set(albumRows().compactMap { ($0 as? DicomAlbum)?.xid() })
        let file = AlbumColumnLayout.file(readLayoutFile() ?? [:], storing: AlbumColumnLayout(sortDescriptors: data, columns: columns),
                                          under: fileKey, living: living)
        if let written = try? PropertyListSerialization.data(fromPropertyList: file, format: .xml, options: 0) {
            try? written.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    /// Shows the list in the order and with the columns of the album, unless
    /// Command is held.
    func loadLayout(of album: Any?) {
        guard album != nil else { return }
        loadLayout(for: layoutKey(of: album))
    }

    private func loadLayout(for key: AlbumLayoutKey) {
        if NSApplication.shared.currentEvent?.modifierFlags.contains(.command) == true {
            return
        }
        guard database != nil, let fileKey = fileKey(key), let layout = AlbumColumnLayout(propertyList: readLayoutFile()?[fileKey]) else { return }

        let outline = browser.horos_databaseOutline
        // The plist is in the database folder, which may come from another
        // computer: the descriptors are decoded securely, as an array of
        // NSSortDescriptors on plain keys with a known comparison, and
        // anything else sorts by name, the default.
        outline?.sortDescriptors = RestrictedUnarchiver.sortDescriptors(with: layout.sortDescriptors)
            ?? [NSSortDescriptor(key: "name", ascending: true, selector: #selector(NSString.caseInsensitiveCompare(_:)))]

        // The columns shown and placed first and their widths last: the list
        // shares width among its columns whenever one is shown or hidden.
        if let outline {
            StudyListColumnArranger.apply(layout.steps(for: outline.tableColumns.map(\.identifier.rawValue)), to: outline)
        }
    }

    // MARK: The counts of the albums

    /// Counts the studies of the albums again, on a thread, unless a count
    /// is running already (then in 20 seconds) or the server mode hides the
    /// window.
    func refreshAlbums() {
        guard let database else { return }
        // Server Mode: dont refresh albums
        guard !preferences[NetworkPreferences.hidesListenerErrors] || browser.window?.isVisible == true else { return }

        let counter = DatabaseAlbumCounter(database: database, browser: browser, catalog: catalog, preferences: preferences,
                                           search: processGraph.pacsOnDemand, retrieves: browser.comparativeState.retrieves)
        let catalog = self.catalog, scheduler = self.scheduler
        Task {
            await scheduler.request(counter,
                                    progress: { counts in
                                        catalog.updateCounts(counts)
                                        Task { @MainActor in self.albumTable?.reloadData() }
                                    },
                                    deliver: { counts in
                                        catalog.setCounts(counts)
                                        await self.reloadAlbumTable()
                                    },
                                    again: { await self.refreshAlbums() })
        }
    }

    private func reloadAlbumTable() {
        albumTable?.reloadData()
    }

    // MARK: The list

    /// Shows, under a filtered album, how many studies the search finds in
    /// the whole database or on the nodes when that is more than the list.
    func showEntireDatabaseResult(displayed: Int) {
        let shown = EntireDatabaseResult.shownCount(distant: browser.horos_distantEntireDBResultCount,
                                                    local: browser.horos_localEntireDBResultCount,
                                                    displayed: displayed)
        if let shown {
            browser.horos_searchInEntireDBResult?.title = BrowserObjC.singularPlural(Int(shown),
                NSLocalizedString("result in entire DB", comment: "Try to keep this string **short**"),
                NSLocalizedString("results in entire DB", comment: "Try to keep this string **short**"))
            browser.horos_searchInEntireDBResult?.isHidden = false
        } else {
            browser.horos_searchInEntireDBResult?.isHidden = true
        }
    }

    private static func heldRow(_ item: Any, besides database: DicomDatabase) -> HeldOutlineRow? {
        OutlineSelectionRestore.identifier(for: item).map {
            HeldOutlineRow(identifier: $0, origin: FederatedStudySearch.origin(of: item, besides: database)?.baseDirPath,
                           patientUID: StudyListItem.patientUID(ofRow: item))
        }
    }

    /// Keeps the selection, the open rows and the position of the list, whose
    /// objects are about to go with the index of the shared database shown:
    /// the refresh that lists the new index puts them back.
    func holdList() {
        guard let outline = browser.horos_databaseOutline, let database, heldList?.database !== database else { return }
        if let raised = HorosObjCException.caught({
            self.heldList = HeldOutlineList(outline, of: database, thumbnails: self.browser.previewPane.selectedThumbnails(),
                                            describe: { Self.heldRow($0, besides: database) })
        }) {
            BrowserObjC.log(raised, stack: true, "-[BrowserController willChangeContext]")
        }
    }

    /// Whether the list waits for the series of a study of a node, asked in
    /// the middle of the expansion of its row: the whole refresh is then done
    /// after it, since it also expands rows and selects them again.
    private func waitsForChildren(whileHidden: Bool) -> Bool {
        guard let wait = browser.horos_databaseOutline?.childrenWait, wait.isWaiting else { return false }
        wait.hold(once: "refresh \(whileHidden)") { [weak self] in _ = self?.refresh(whileHidden: whileHidden) }
        return true
    }

    /// Builds the 'root' array of the outline: the studies of the album, the
    /// time interval, the modality and the search, with the distant studies
    /// found for them, sorted, a patient's other studies with each when
    /// asked, and the timeline events. Reselects what was selected and says
    /// what the list shows. Answers the exception that emptied the list.
    ///
    /// A fetch the store refuses, or an exception, would show an empty list
    /// under an album that has studies. The refresh is then tried once more,
    /// a moment later; until then the list stays as it was when it shows the
    /// same album, and the album keeps its content when only the fetch of its
    /// patients' other studies failed.
    ///
    /// With hideListenerError, the server mode, the list of a hidden browser
    /// window is not rebuilt for every change of the database; an order to
    /// select a study rebuilds it `whileHidden`.
    func refresh(whileHidden: Bool) -> String? {
        catalog.forgetAlbums()

        guard let databaseOutline = browser.horos_databaseOutline else { return nil }
        if !BrowserController.horos_loadingIsOver { return nil }
        if waitsForChildren(whileHidden: whileHidden) { return nil }
        if !whileHidden && preferences[NetworkPreferences.hidesListenerErrors] {
            if browser.window?.isVisible != true { return nil }
        }

        entireDatabaseCount?.cancel()
        entireDatabaseCount = nil
        let database = self.database
        var description = ""
        var exception: String?
        // The step that failed, for the log; nil when none did.
        var failure: String?

        if heldList?.database !== database { heldList = nil }
        let held = heldList

        var previousObjects: [Any] = held?.rows ?? []
        for index in held == nil ? databaseOutline.selectedRowIndexes : [] {
            if let item = databaseOutline.item(atRow: index) {
                previousObjects.append(item)
            }
        }

        if let sourcesTableView = browser.horos_sourcesTableView, sourcesTableView.selectedRow >= 0,
           let bs = browser.sourceIdentifier(atRow: Int32(truncatingIfNeeded: sourcesTableView.selectedRow)) {
            description += String(format: NSLocalizedString("%@: %@ / ", comment: ""),
                                  database?.isLocal() == true ? NSLocalizedString("Local Database", comment: "") : NSLocalizedString("Remote Database", comment: ""),
                                  bs.description)
        }

        // ALBUMS
        var smartAlbumName: String?
        var smartAlbumFilter: NSPredicate?
        var albumContent: [Any]?
        var listAlbum = AlbumLayoutKey.database, listAlbumFilter: String?
        let selectedAlbumRow = albumTable?.selectedRow ?? 0
        if selectedAlbumRow > 0 {
            if let album = album(atRow: selectedAlbumRow) {
                listAlbum = layoutKey(of: album)
                if album.smartAlbum?.boolValue ?? false {
                    smartAlbumName = album.name
                    listAlbumFilter = album.predicateString
                    smartAlbumFilter = CoreDataAlbumStore.filterPredicate(of: album)
                    let content = database?.objects(forEntity: database?.studyEntity(), predicate: smartAlbumFilter)
                    if content == nil, database != nil { failure = "the fetch of the smart album's studies" }
                    albumContent = content ?? []
                    description += String(format: NSLocalizedString("Smart Album selected: %@", comment: ""), smartAlbumName ?? "(null)")
                } else {
                    albumContent = (album.studies ?? []).map { $0 as Any }
                    description += String(format: NSLocalizedString("Album selected: %@", comment: ""), album.name ?? "(null)")
                }
            }
        } else {
            description += NSLocalizedString("No album selected", comment: "")
        }

        // TIME INTERVAL, MODALITY FILTER, SEARCH FIELD
        let timeIntervalStart = browser.horos_timeIntervalStart, timeIntervalEnd = browser.horos_timeIntervalEnd
        if timeIntervalStart != nil || timeIntervalEnd != nil {
            let formatter = UserDefaults.dateTimeFormatter()
            if let start = timeIntervalStart, let end = timeIntervalEnd {
                description += String(format: NSLocalizedString(" / Time Interval: from: %@ to: %@", comment: ""),
                                      formatter?.string(from: start) ?? "(null)", formatter?.string(from: end) ?? "(null)")
            } else {
                description += String(format: NSLocalizedString(" / Time Interval: since: %@", comment: ""),
                                      timeIntervalStart.flatMap { formatter?.string(from: $0) } ?? "(null)")
            }
        }
        let modality = browser.horos_modalityFilterForQueries
        if let modality {
            description += String(format: NSLocalizedString(" / Modality: %@", comment: ""), modality)
        }
        let filterPredicate = browser.filterPredicate
        if filterPredicate != nil {
            description += browser.filterPredicateDescription ?? ""
        }
        let made = StudyListPredicate.make(start: timeIntervalStart, end: timeIntervalEnd, modality: modality,
                                           filter: filterPredicate, test: browser.testPredicate)
        let predicate = made.predicate
        var filtered = made.filtered

        let previousList = browser.horos_outlineViewList, previousCount = browser.horos_outlineViewRowCount
        browser.horos_outlineViewArray = nil
        var list: [Any]?
        // The databases the search opened for the studies it adds: kept open
        // here while the list is built, then by the list for those it shows.
        var searchedOrigins: [DicomDatabase] = []
        if let raised = HorosObjCException.caught({
            if let raised = HorosObjCException.caught({
                list = self.matchingStudies(albumContent, predicate: predicate, filter: filterPredicate, origins: &searchedOrigins)
            }) {
                list = []
                failure = failure ?? "the filter of the studies (exception)"
                BrowserObjC.log(raised, stack: true, "-[BrowserController outlineViewRefresh]")
            } else if list == nil, database != nil {
                failure = failure ?? "the fetch of the database's studies"
            }

            // Smart Album Distant Studies, if available. Not after a fetch
            // that failed: every distant study would be missing from a list
            // that is empty, and an album that retrieves would retrieve them all.
            if failure == nil,
               let merged = self.mergingDistantStudies(into: list ?? [], predicate: predicate, smartAlbum: smartAlbumName,
                                                       albumFilter: smartAlbumFilter, filtered: filtered, hasFilter: filterPredicate != nil) {
                list = merged
            }

            // Nor is the count of a list a failed fetch emptied the album's.
            let row = albumTable?.selectedRow ?? 0
            if !filtered, failure == nil, catalog.setCount(list?.count ?? 0, atRow: row) {
                albumTable?.reloadData()
            }
        }) {
            BrowserObjC.log(raised, stack: true, "-[BrowserController outlineViewRefresh]")
            list = []
            exception = raised.description
            failure = failure ?? "the building of the list (exception)"
        }

        let customInterval = Int(browser.timeIntervalType) == StudyDateInterval.custom
        let request = ListRequest(album: listAlbum, albumFilter: listAlbumFilter, database: database.map(ObjectIdentifier.init),
                                  interval: browser.timeIntervalType, intervalStart: customInterval ? timeIntervalStart : nil,
                                  intervalEnd: customInterval ? timeIntervalEnd : nil, modality: modality,
                                  search: filterPredicate?.predicateFormat, test: browser.testPredicate?.predicateFormat)
        if let failure {
            // The list that was shown is put back while the second try is
            // awaited, when it is this album's: the second try shows what it
            // finds, even nothing.
            triesAgain(afterFailure: failure)
            if failedRefreshRetry.isAwaited, previousCount > 0, listed?.album == request.album, listed?.database == request.database {
                browser.horos_storeOutlineViewArray(previousList)
                return exception
            }
        }

        if (albumTable?.selectedRow ?? 0) > 0 { filtered = true }

        let sortDescriptors = StudyListOrder.descriptors(databaseOutline.sortDescriptors)
        func sortedStudies(_ rows: [Any]) -> [Any] {
            if let context = database?.managedObjectContext { StudyListOrder.readSeries(of: rows, sortedBy: sortDescriptors, in: context) }
            return StudyListOrder.sorted(rows, by: sortDescriptors)
        }

        let count = list?.count ?? 0
        var regroupFailure: String?
        if filtered && preferences[DatabasePreferences.keepStudiesOfSamePatientTogether] && count > 0 && count < 500 {
            if let raised = HorosObjCException.caught({
                if preferences[DatabasePreferences.keepStudiesOfSamePatientTogetherAndGrouped] {
                    let sorted = sortedStudies(list ?? [])
                    list = sorted
                    browser.horos_setOriginalOutlineViewArray(sorted)
                    do {
                        list = try groupedByPatient(sorted, in: database)
                    } catch {
                        NSLog("**** executeFetchRequest: %@", error as NSError)
                        regroupFailure = "the fetch of the patients' other studies"
                    }
                } else {
                    // A row without a patient UID asks for no other study, a
                    // study of a node merged above is not in the database
                    // and stays, as does a study of another database the
                    // search added, and the list keeps what it found when
                    // the fetch fails.
                    let listed = list ?? []
                    browser.horos_setOriginalOutlineViewArray(listed)
                    var fetched: [Any]?
                    if let context = database?.managedObjectContext {
                        do {
                            fetched = try SamePatientStudies.studies(ofPatients: listed.map { StudyListItem.patientUID($0) }, in: context)
                        } catch {
                            NSLog("**** executeFetchRequest: %@", error as NSError)
                            regroupFailure = "the fetch of the patients' other studies"
                        }
                    }
                    let rows = SamePatientStudies.rows(listed: listed, fetched: fetched, patientUID: { StudyListItem.patientUID($0) },
                                                       distant: { $0 is DCMTKStudyQueryNode },
                                                       federated: { FederatedStudySearch.origin(of: $0, besides: database) != nil },
                                                       studyUID: StudyListItem.studyInstanceUID)
                    list = sortedStudies(rows)
                }
            }) {
                BrowserObjC.log(raised, stack: true, "-[BrowserController outlineViewRefresh]")
                regroupFailure = regroupFailure ?? "the patients' other studies (exception)"
            }
        } else {
            browser.horos_setOriginalOutlineViewArray(nil)
            list = list.map(sortedStudies)
        }

        let timelineEvents = browser.surgicalProcedureTimelineEvents() as? [[String: Any]] ?? []
        let listedStudies = SurgicalProcedureOutline.studies(list ?? [], hidingReportsOf: timelineEvents)

        var images: Int = 0
        for obj in listedStudies {
            images += Int(StudyListItem.files(obj))
        }

        let formatter = BrowserController.horos_decimalNumberFormatter
        description += String(format: NSLocalizedString(" / Result = %@ studies (%@ images)", comment: ""),
                              formatter.string(for: NSNumber(value: Int32(truncatingIfNeeded: listedStudies.count))) ?? "(null)",
                              formatter.string(for: NSNumber(value: Int32(truncatingIfNeeded: images))) ?? "(null)")

        if !timelineEvents.isEmpty {
            list = SurgicalProcedureOutline.array(insertingEvents: timelineEvents, intoStudies: listedStudies)
        }

        browser.horos_storeOutlineViewArray(list)
        // The list keeps the databases of the rows it has now, the studies
        // found as well as those shown. Those of the list before go at the
        // end of the refresh, which still reads the rows that were selected.
        let previousOrigins = federatedOrigins
        if searchedOrigins.isEmpty {
            federatedOrigins = []
        } else {
            let held: [Any] = (list ?? []) + (browser.horos_originalOutlineViewArray ?? [])
            federatedOrigins = FederatedListOrigins.kept(rows: held, origin: { FederatedStudySearch.origin(of: $0, besides: database) })
        }
        // The update of a shared database is nobody's either.
        let automatic = held != nil || listed == request
        listed = request
        // A refresh counts once: one whose first fetch failed is counted above.
        if failure == nil {
            if let regroupFailure {
                triesAgain(afterFailure: regroupFailure)
            } else {
                _ = failedRefreshRetry.triesAgain(afterFailure: false)
            }
        }
        let shown = list ?? []

        OutlineSelectionRestore.willReload(databaseOutline, automatic: automatic)
        databaseOutline.reloadData()
        browser.patientHistory.reload()

        if let raised = HorosObjCException.caught({
            // The index of a shared database brings the rows open on the computer
            // that shares it: those open here stay as they are.
            for case let study as DicomStudy in shown {
                if let expanded = held?.isExpanded(study), expanded != StudyListItem.isExpanded(study) { study.expanded = NSNumber(value: expanded) }
            }
            for obj in shown where StudyListItem.isExpanded(obj) {
                databaseOutline.expandItem(obj)
            }
        }) {
            BrowserObjC.log(raised, stack: true, "-[BrowserController outlineViewRefresh]")
        }

        if !previousObjects.isEmpty {
            // The selected rows are found again by what they are, not by object
            // identity: refreshing a remote index replaces the objects, and
            // -rowForItem: then answers -1, which as an index is NSUIntegerMax. The
            // selection was lost on every refresh and the first patient took its
            // place. A row that really is gone is simply not selected, nor is
            // another in its place unless the user asked for another list.
            var currentItems: [Any] = []
            for row in 0..<max(databaseOutline.numberOfRows, 0) {
                currentItems.append(databaseOutline.item(atRow: row) ?? NSNull())
            }
            var rows = OutlineSelectionRestore.rows(matching: OutlineSelectionRestore.identifiers(for: previousObjects), in: currentItems)
            // An exam and a copy of it have one identifier: only the one that
            // was selected is.
            rows = OutlineSelectionRestore.rows(among: rows, listed: currentItems, selected: previousObjects, patient: { StudyListItem.patientUID(ofRow: $0) })
            // A study two databases have is listed once for each, under one
            // identifier: of those rows, the one of the selected row's
            // database. Only a list with rows of other databases, now or
            // before, is looked at again.
            if !rows.isEmpty, !(federatedOrigins.isEmpty && previousOrigins.isEmpty) {
                rows = FederatedSelectionRestore.rows(among: rows, listed: currentItems, selected: previousObjects,
                                                      identifier: { OutlineSelectionRestore.identifier(for: $0) },
                                                      origin: { ($0 as? HeldOutlineRow)?.origin ?? FederatedStudySearch.origin(of: $0, besides: database)?.baseDirPath })
            }
            if let held, let database {
                rows = rows.filteredIndexSet { !held.leftUnselected(Self.heldRow(currentItems[$0], besides: database)) }
            }
            if held != nil {
                // The thumbnails shown are of the objects that went.
                browser.horos_previousItem = nil
                browser.previewPane.thumbnailsToSelect = held?.thumbnails ?? []
            }
            if !rows.isEmpty {
                databaseOutline.selectRowIndexes(rows, byExtendingSelection: false)
            } else if automatic {
                OutlineSelectionRestore.selectNone(in: databaseOutline)
            }
        }

        // A refresh that failed leaves them for the one that lists the index.
        if let held, failure == nil {
            held.scrollBack(databaseOutline)
            heldList = nil
        }

        // Also of an empty list, when the exams selected were the last it had.
        if !shown.isEmpty || (automatic && !previousObjects.isEmpty) {
            browser.announceListSelection()
        }
        browser.previewPane.thumbnailsToSelect = []

        if database?.incomingImportWaitingForSpace == true {
            description = NSLocalizedString("IMPORT PAUSED: free space or reconnect storage; incoming files are preserved. / ", comment: "") + description
        }

        // A refused file is the reason a study arrives with images missing, and it
        // used to be said in the log only - which is where "rejected with no visible
        // error" comes from. The whole sentence is in the tooltip.
        if let summary = database?.lastImportRefusalSummary, !summary.isEmpty {
            description = NSLocalizedString("LAST IMPORT: ", comment: "") + summary + " / " + description
        }
        listDescription = description
        showDescription()

        // A database no row of the list is of any more closes here.
        withExtendedLifetime(previousOrigins) {}
        return exception
    }

    /// A refresh failed at `failure`: says so in the log and, for the first
    /// failure since a refresh that succeeded, asks for the list and the
    /// albums' counts again in a moment, as a change of the database does (an
    /// edit of the list in progress keeps its field editor).
    private func triesAgain(afterFailure failure: String) {
        let again = failedRefreshRetry.triesAgain(afterFailure: true)
        NSLog("Study list refresh: %@ failed; %@", failure,
              again ? String(format: "trying again in %.0f s", FailedRefreshRetry.delay) : "already tried again, not asked a third time")
        guard again else { return }
        Task { @MainActor [weak self, weak browser = self.browser] in
            try? await Task.sleep(for: .seconds(FailedRefreshRetry.delay))
            guard let self, let browser else { return }
            self.failedRefreshRetry.secondTryStarts()
            browser._refreshDatabaseDisplay()
        }
    }

    /// Writes the status line under the list: the notice of a study that is
    /// opening and waits for a node, that of a shared database whose server
    /// does not answer, then what the last refresh said of the list. The
    /// opening and the updates of a shared database call this when their notice
    /// comes or goes, so that it shows at once and does not wait for a refresh,
    /// nor is lost to one. The line is dim; with a notice it takes the colour of
    /// the labels, so that the answer to a double click is not missed.
    func showDescription() {
        let notice = browser.viewerOpener.openingNotice
        let contact = (database as? RemoteDicomDatabase)?.contactNotice
        let description = (notice ?? "") + (contact?.text ?? "") + listDescription
        guard let line = browser.horos_databaseDescription else { return }
        line.toolTip = [description, contact?.reason ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        line.stringValue = description
        // The nib's own colour is a dark grey, unreadable on a dark window.
        line.textColor = notice == nil && contact == nil ? .secondaryLabelColor : .labelColor
    }

    private func countInEntireDatabase(_ filter: NSPredicate, displayed: Int) {
        browser.horos_distantEntireDBResultCount = 0
        browser.horos_localEntireDBResultCount = 0
        guard let database else { return }
        guard database.isLocal(), let context = database.managedObjectContext,
              let request = StudyListCount(predicate: filter, context: context) else {
            let all = database.objects(forEntity: database.studyEntity(), predicate: nil) ?? []
            let count = all.reduce(into: 0) { if filter.evaluate(with: $1) { $0 += 1 } }
            browser.horos_localEntireDBResultCount = Int32(truncatingIfNeeded: count)
            showEntireDatabaseResult(displayed: displayed)
            return
        }
        entireDatabaseCount = Task { @MainActor [weak self, weak browser, weak database] in
            guard !Task.isCancelled else { return }
            do {
                let count = try await request.count()
                guard !Task.isCancelled, let self, let browser, let database, database === self.database else { return }
                browser.horos_localEntireDBResultCount = Int32(truncatingIfNeeded: count)
                self.showEntireDatabaseResult(displayed: displayed)
            } catch {
                NSLog("Study list count failed: %@", error as NSError)
            }
        }
    }

    /// The studies of the album, or of the whole database, the list's
    /// predicate keeps, with those of the other databases the search finds.
    /// Under an album, a search also counts what it finds in the whole database.
    /// `origins` receives the other databases the studies added come from,
    /// which only the caller keeps open.
    private func matchingStudies(_ albumContent: [Any]?, predicate: NSPredicate, filter filterPredicate: NSPredicate?,
                                 origins: inout [DicomDatabase]) -> [Any]? {
        let database = self.database
        browser.horos_searchInEntireDBResult?.isHidden = true

        var list: [Any]?
        if let albumContent {
            list = albumContent.filter { predicate.evaluate(with: $0) }

            if let filterPredicate {
                countInEntireDatabase(filterPredicate, displayed: list?.count ?? 0)
            }
        } else {
            do {
                let useStore = database?.isLocal() == true && StudyListPredicate.evaluation(of: predicate) == .store
                let all = try database?.objects(forEntity: database?.studyEntity(), predicate: useStore ? predicate : nil, error: ())
                list = useStore ? all : all.map { $0.filter { predicate.evaluate(with: $0) } }
            } catch {
                NSLog("**** executeFetchRequest: %@", error as NSError)
                list = nil
            }
        }

        // The search field triggers federation. Every source must also
        // honor the list's modality and time interval.
        guard filterPredicate != nil, let local = list else { return list }
        let found = FederatedStudySearch(source: .process).found(matching: predicate, excludingDatabasePath: database?.baseDirPath,
                                                                user: nil)
        let federated: [Any] = found.studies
        guard !federated.isEmpty else { return list }
        origins = found.origins
        let localKeys: [String?] = local.map { study in
            FederatedSearch.identityKey(patientUID: StudyListItem.patientUID(study), studyUID: StudyListItem.studyInstanceUID(study),
                                        originPath: database?.baseDirPath)
        }
        let federatedKeys: [String?] = federated.map { study in
            let origin = (study as? NSManagedObject).flatMap { $0.managedObjectContext }.flatMap { DicomDatabase(for: $0) }
            return FederatedSearch.identityKey(patientUID: StudyListItem.patientUID(study), studyUID: StudyListItem.studyInstanceUID(study),
                                               originPath: origin?.baseDirPath)
        }
        return local + DistantStudyMerge.federated(localKeys: localKeys, federatedKeys: federatedKeys).map { federated[$0] }
    }

    /// The list with the studies the PACS On-Demand nodes found for the
    /// smart album or the search shown merged in, the retrieves the merge
    /// chose started; nil when the distant studies are not for this list.
    /// The nodes are asked only for a date and a modality: what they found
    /// for a smart album also passes the album's filter, as its local
    /// studies did.
    private func mergingDistantStudies(into local: [Any], predicate: NSPredicate, smartAlbum smartAlbumName: String?,
                                       albumFilter: NSPredicate?, filtered: Bool, hasFilter: Bool) -> [Any]? {
        let distantSummaries = processGraph.pacsOnDemand.listStudies.studies
        let useDistantArray = DistantStudiesInList.apply(
            hasDistantStudies: distantSummaries != nil, smartAlbum: smartAlbumName, distantAlbum: browser.smartAlbumDistantName,
            start: browser.horos_timeIntervalStart, end: browser.horos_timeIntervalEnd,
            distantStart: browser.distantTimeIntervalStart, distantEnd: browser.distantTimeIntervalEnd,
            hasFilter: hasFilter, searchType: browser.horos_searchType, distantSearchType: browser.distantSearchType,
            searchString: browser.horos_searchString, distantSearchString: browser.distantSearchString)
        guard useDistantArray, let distantSummaries else { return nil }

        let listed = QueryControllerDistantStudies.nodes(of: distantSummaries).filter { predicate.evaluate(with: $0) }
        let distant = QueryControllerDistantStudies.nodes(listed, keptByAlbumFilter: smartAlbumName == nil ? nil : albumFilter)
        let summaries = QueryControllerDistantStudies.summaries(of: distant)

        // Merge local and distant studies; autoretrieve?
        let retrieves = browser.comparativeState.retrieves
        var autoretrieve = false
        if !retrieves.isAutoretrieving {
            autoretrieve = DatabaseAlbumCatalog.retrievesAutomatically(preferences[WebPortalPreferences.smartAlbumStudiesDICOMNodes], album: smartAlbumName)
        }

        // Counted together, and only if one is compared.
        let distantUIDs = distant.map(StudyListItem.studyInstanceUID)
        lazy var counts = HorosLocalQueryReader.localFileCounts(of: local.compactMap { $0 as? DicomStudy }
            .filter { distantUIDs.contains($0.studyInstanceUID) })

        let merge = DistantStudyMerge.list(
            localUIDs: local.map(StudyListItem.studyInstanceUID), distantUIDs: distantUIDs,
            preferMoreImages: preferences[WebPortalPreferences.prefersStudyWithMoreImages],
            autoretrieve: autoretrieve,
            retrievePartial: preferences[NetworkPreferences.automaticallyRetrievePartialStudies],
            inRetrieveQueue: { retrieves.isRetrieving(studyInstanceUID: StudyListItem.studyInstanceUID(distant[$0])) },
            localRawFiles: { row in
                let study = distantUIDs.firstIndex(of: StudyListItem.studyInstanceUID(local[row])).map { distant[$0] }
                return StudyListItem.filesHere(local[row], of: study, count: (local[row] as? DicomStudy).flatMap { counts[$0.objectID] })
            },
            distantRawFiles: { StudyListItem.rawFiles(distant[$0]) },
            distantFiles: { StudyListItem.files(distant[$0]) })

        var list = local
        for replacement in merge.replaced {
            list[replacement.row] = distant[replacement.distant]
        }

        // filtered == NO, we want only if ALL studies are displayed (not limited by Search String or Time Interval, for example
        if let smartAlbumName, !filtered, BrowserObjC.literallyEqual(browser.smartAlbumDistantName, smartAlbumName) {
            catalog.setDistantStudies(merge.added.map { summaries[$0] }, of: smartAlbumName)
        }

        let studyToAutoretrieve = merge.retrieved.map { distant[$0] }
        if !retrieves.isAutoretrieving && !studyToAutoretrieve.isEmpty {
            retrieves.startAutoretrieve(studyToAutoretrieve, name: NSLocalizedString("Auto-Retrieving...", comment: ""))
        }

        return list + merge.added.map { distant[$0] }
    }

    /// Each study of `sorted` followed by the other studies of its patient
    /// the list does not have, the latest first, within the related studies
    /// limit. The studies of all the patients are fetched at once.
    private func groupedByPatient(_ sorted: [Any], in database: DicomDatabase?) throws -> [Any] {
        let limit = (preferences as? UserDefaults).map(AssociationContract.relatedStudiesLimit(in:)) ?? AssociationContract.defaultRelatedStudiesLimit
        let patients = sorted.map { SamePatientStudies.groupedPatientUID(StudyListItem.patientUID($0), patientID: StudyListItem.patientID($0)) }
        let fetched: [Any] = try database?.managedObjectContext.map { try SamePatientStudies.studies(ofPatients: patients, in: $0) } ?? []
        let others = StudyListItem.sorted(fetched, by: [NSSortDescriptor(key: "date", ascending: false)])
        let otherUIDs = others.map(StudyListItem.studyInstanceUID)
        let uids = sorted.map(StudyListItem.studyInstanceUID)
        // A study without a study UID is not another one than itself.
        let relatedStudies = zip(uids, SamePatientStudies.related(to: patients, among: others.map { StudyListItem.patientUID($0) }))
            .map { uid, related in uid == nil ? related.filter { otherUIDs[$0] != nil } : related }
        let rows = StudyListOrder.groupedByPatient(uids: uids, limit: limit) { index in
            relatedStudies[index].map { otherUIDs[$0] }
        }
        return rows.compactMap { row in
            switch row {
            case .study(let index): return sorted[index]
            case .related(let index, let other): return others[relatedStudies[index][other]]
            }
        }
    }

    // MARK: The periodic refresh

    /// The periodic refresh: a smart album's list and the albums' counts, the
    /// rest only redrawn (for filters depending on time), and the open query
    /// window. Nothing while the session is inactive, a process runs, or the
    /// list is being edited.
    func refreshDatabase() {
        if processGraph.isSessionInactive || BrowserController.horos_waitForRunningProcess { return }
        if database == nil { return }
        if browser.horos_DatabaseIsEdited { return }
        if let outline = browser.horos_databaseOutline, outline.editedRow != -1 { return }

        let rows = albumRows()
        let selectedRow = albumTable?.selectedRow ?? 0
        if selectedRow < 0 || selectedRow >= rows.count { return }

        if (rows[selectedRow] as? DicomAlbum)?.smartAlbum?.boolValue ?? false {
            if let raised = HorosObjCException.caught({
                _ = self.refresh(whileHidden: false)
                self.refreshAlbums()
            }) {
                BrowserObjC.log(raised, stack: true, "-[BrowserController refreshDatabase:]")
            }
        } else {
            //For filters depending on time....
            refreshAlbums()
            browser.horos_databaseOutline?.reloadData()
            browser.patientHistory.reload()
        }

        if let query = QueryController.current() {
            query.refresh(browser)
        } else if let query = QueryController.currentAuto() {
            query.refresh(browser)
        }
    }
}
