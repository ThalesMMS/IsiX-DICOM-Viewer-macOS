//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import CoreData
import IsiXContracts
import IsiXDICOMNetwork

/// The studies a retrieve left incomplete, as the application says it: the
/// mark of the study list, with its tool tip and its two commands, and the
/// notice before such a study is sent, exported or burnt.
///
/// IsiXDICOMNetwork's IncompleteStudyStore keeps what each retrieve left out,
/// on disk; here is a copy of the marks of each database the list shows, so that
/// drawing a row reads no file. Images that arrive by any way leave it, told by
/// the import; those that came unseen are found when a database is first shown.
@MainActor final class IncompleteStudyMarks: NSObject, NSMenuItemValidation {
    static let shared = IncompleteStudyMarks(processGraph: BrowserDatabaseSource.process.processGraph)

    private let processGraph: ProcessGraph
    private let store = DCMTKQueryNode.retrieveInventories.incompleteStudies
    /// By database folder, then by Study Instance UID.
    private var marks: [String: [String: IncompleteStudy.Mark]] = [:]
    /// The studies whose mark changed since: what the first reading of their
    /// database found of them is older.
    private var changed: Set<String> = []
    /// The folder of each database asked about, by its path as it has it.
    private var folders: [String: String] = [:]
    private var observers: [NSObjectProtocol] = []

    private var browser: BrowserController? { processGraph.currentBrowser }

    private init(processGraph: ProcessGraph) {
        self.processGraph = processGraph
        super.init()
    }

    /// The folder as the store names it, which it takes from a path of its own.
    nonisolated private static func folder(of database: DicomDatabase?) -> String? {
        guard let path = database?.dataBaseDirPath, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).path
    }

    // MARK: The marks

    /// The mark of a row of the list: a study of a local database that a
    /// retrieve left incomplete.
    func mark(ofRow item: Any?, shown: DicomDatabase?) -> IncompleteStudy.Mark? {
        guard let study = item as? DicomStudy, let database = FederatedStudySearch.database(of: study, shown: shown), database.isLocal(),
              let path = database.dataBaseDirPath, !path.isEmpty else { return nil }
        // Asked for each cell the list draws: the path is made once.
        let folder: String
        if let made = folders[path] {
            folder = made
        } else {
            guard let made = Self.folder(of: database) else { return nil }
            folders[path] = made
            folder = made
        }
        guard let known = marks[folder] else {
            marks[folder] = [:]
            read(folder)
            return nil
        }
        guard !known.isEmpty, let uid = study.studyInstanceUID else { return nil }
        return known[uid]?.counting(imagesOfStudy: study.noFilesExcludingMultiFrames()?.intValue ?? 0)
    }

    /// Reads the marks of a database on a thread of their own, once for each,
    /// and checks them against the database retrieves fill: an image that
    /// arrived while nobody looked is not missing, and a study without images
    /// was deleted.
    private func read(_ folder: String) {
        observe()
        let store = self.store, process = processGraph
        ActivityThread.startUnlisted(name: "Incomplete studies") { _ in
            autoreleasepool {
                let local = process.localStudyReader(reading: .activeLocal)
                for study in store.studies(database: folder) where Self.folder(of: process.activeLocalDatabase) == folder {
                    guard let here = try? local.sopInstanceUIDs(ofStudyInstanceUID: study.study, seriesInstanceUID: nil) else { continue }
                    if here.isEmpty {
                        store.forget(study: study.study, database: folder)
                    } else {
                        store.arrived(Set(here), study: study.study, database: folder)
                    }
                }
                let found = Dictionary(store.studies(database: folder).compactMap { study in study.mark.map { (study.study, $0) } },
                                       uniquingKeysWith: { first, _ in first })
                Task { @MainActor in
                    guard !found.isEmpty else { return }
                    let current = self.marks[folder] ?? [:]
                    self.marks[folder] = found.filter { !self.changed.contains($0.key) }.merging(current) { $1 }
                    self.redraw()
                }
            }
        }
    }

    private func observe() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        // The end of a retrieve, on its thread, which does not wait for the
        // list; what is on disk by then says it all.
        observers.append(center.addObserver(forName: IncompleteStudyStore.didChangeNotification, object: nil, queue: nil) { note in
            guard let study = note.object as? String, let folder = note.userInfo?["database"] as? String else { return }
            Task { @MainActor in IncompleteStudyMarks.shared.reread(study, in: folder) }
        })
        center.addObserver(self, selector: #selector(imagesAdded(_:)), name: .OsirixAddToDB, object: nil)
    }

    private func reread(_ study: String, in folder: String) {
        guard marks[folder] != nil else { return }
        changed.insert(study)
        marks[folder]?[study] = store.study(study, database: folder)?.mark
        redraw()
    }

    /// Images entered a database, by a retrieve, the listener or an import. An
    /// independent database tells it first, with images of its own context, whose
    /// queue the main thread must not enter; the main database tells it again.
    @objc private func imagesAdded(_ note: Notification) {
        guard let database = note.object as? DicomDatabase, database.isMainDatabase(),
              let folder = Self.folder(of: database), let known = marks[folder], !known.isEmpty else { return }
        var arrived: [String: Set<String>] = [:]
        for case let image as DicomImage in note.userInfo?[OsirixAddToDBNotificationImagesArray] as? [Any] ?? [] {
            guard let study = image.series?.study?.studyInstanceUID, known[study] != nil, let uid = image.sopInstanceUID() else { continue }
            arrived[study, default: []].insert(uid)
        }
        for (study, uids) in arrived { store.arrived(uids, study: study, database: folder) }
    }

    private func redraw() {
        browser?.horos_databaseOutline?.needsDisplay = true
    }

    // MARK: What the list shows

    /// The number of images of a marked study: those here, and those there are.
    func count(_ mark: IncompleteStudy.Mark) -> String {
        "\(mark.here)/\(mark.expected)"
    }

    func toolTip(_ mark: IncompleteStudy.Mark) -> String {
        String(format: NSLocalizedString("Incomplete retrieve: %ld of %ld images are here. Right-click to retrieve the missing images or to dismiss this mark.",
                                         comment: "Study list, tool tip of a study a retrieve left incomplete: images here, images the node listed"),
               mark.here, mark.expected)
    }

    /// Before the name of a marked study, in the place of the recency icons.
    static let icon: NSImage? = NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                                        accessibilityDescription: NSLocalizedString("Retrieve Incomplete", comment: ""))?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.systemOrange])))

    // MARK: The commands

    /// Adds the two commands to the list's contextual menu, which hides what
    /// their validation refuses: without a marked study selected, both.
    static func addContextualItems(to menu: NSMenu) {
        for (title, action) in [
            (NSLocalizedString("Retrieve Missing Images", comment: "Study list's contextual menu, on a study a retrieve left incomplete"),
             #selector(retrieveMissingImages(_:))),
            (NSLocalizedString("Dismiss Incomplete Mark", comment: "Study list's contextual menu, on a study a retrieve left incomplete"),
             #selector(dismissMark(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = shared
            menu.addItem(item)
        }
    }

    /// The marked studies of the selected rows, once each, with their folder.
    private func selection() -> [(study: DicomStudy, uid: String, folder: String)] {
        guard let browser else { return [] }
        var seen = Set<ObjectIdentifier>()
        return (browser.databaseSelection() ?? []).compactMap { row in
            guard let study = (row as? DicomStudy) ?? (row as? DicomSeries)?.study, seen.insert(ObjectIdentifier(study)).inserted,
                  mark(ofRow: study, shown: browser.database) != nil, let uid = study.studyInstanceUID,
                  let folder = Self.folder(of: FederatedStudySearch.database(of: study, shown: browser.database)) else { return nil }
            return (study, uid, folder)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        !selection().isEmpty
    }

    @objc private func dismissMark(_ sender: Any?) {
        for each in selection() { store.dismiss(study: each.uid, database: each.folder) }
    }

    /// Asks each node for what it listed and did not bring: a retrieve that is
    /// not forced asks only for what is not here.
    @objc private func retrieveMissingImages(_ sender: Any?) {
        var nodes: [DCMTKQueryNode] = [], gone = Set<String>()
        let servers = Self.servers()
        for each in selection() {
            for retrieve in store.study(each.uid, database: each.folder)?.shown ?? [] {
                guard let server = servers[retrieve.endpoint] else {
                    gone.insert(retrieve.endpoint)
                    continue
                }
                var identifier = QueryIdentifiers.node(study: each.uid)
                identifier.set(.specificCharacterSet, utf8: "ISO_IR 192")
                identifier.set(.patientName, utf8: each.study.name)
                identifier.set(.patientID, utf8: each.study.patientID)
                identifier.set(.studyDescription, utf8: each.study.studyName)
                if !retrieve.series.isEmpty { identifier.set(.seriesInstanceUID, utf8: retrieve.series) }
                nodes.append(Self.node(retrieve.series.isEmpty ? DCMTKStudyQueryNode.self : DCMTKSeriesQueryNode.self, identifier, of: server))
            }
        }
        if !gone.isEmpty {
            HorosAlertPanel.runCritical(title: NSLocalizedString("Retrieve Missing Images", comment: "Study list's contextual menu, on a study a retrieve left incomplete"),
                                        message: String(format: NSLocalizedString("The node the images were retrieved from is no longer in Locations: %@",
                                                                                  comment: "Retrieve Missing Images: AE title and address of the nodes"),
                                                        gone.sorted().joined(separator: ", ")),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
        guard !nodes.isEmpty else { return }
        let asked = nodes
        ActivityThread.startListed(name: NSLocalizedString("Retrieving images...", comment: "")) {
            autoreleasepool { QueryController.retrieveStudies(asked, showErrors: true) }
        }
    }

    private static func node(_ type: DCMTKQueryNode.Type, _ identifier: DICOMQueryIdentifier, of server: [String: Any]) -> DCMTKQueryNode {
        type.init(dataset: identifier.dataset(), callingAET: UserDefaults.defaultAETitle(), calledAET: server["AETitle"] as? String,
                  hostname: server["Address"] as? String, port: DCMTKQueryNode.int32(server["Port"]), transferSyntax: 0, compression: 0,
                  extraParameters: server)
    }

    /// The nodes of Locations, by the name the retrieve inventories give them.
    private static func servers() -> [String: [String: Any]] {
        let all = DICOMNodeService.store.dicomNodes().map(\.propertyList) + DICOMwebSources.queryRetrieveServers()
        return Dictionary(all.map { (node(DCMTKStudyQueryNode.self, DICOMQueryIdentifier(), of: $0).inventoryEndpoint(), $0) },
                          uniquingKeysWith: { first, _ in first })
    }

    // MARK: Before a study leaves

    /// Whether images may be sent, exported or burnt: at once when a retrieve
    /// left none of their studies incomplete, otherwise when the user, told
    /// how many images are missing, goes on. `title` names the operation.
    func confirmsLeaving(_ images: [NSManagedObject?], title: String) -> Bool {
        var selected: [ObjectIdentifier: (study: DicomStudy, series: Set<String>, count: Int)] = [:]
        var seen = Set<ObjectIdentifier>(), missing = 0
        // Core Data raises for an image deleted since it was chosen, or of an
        // index that was replaced: what leaves is then as whole as it was.
        if let raised = HorosObjCException.caught({
            for case let image as DicomImage in images {
                guard let series = image.series, seen.insert(ObjectIdentifier(series)).inserted, let study = series.study else { continue }
                var entry = selected[ObjectIdentifier(study)] ?? (study: study, series: [], count: 0)
                if let uid = series.seriesDICOMUID { entry.series.insert(uid) }
                if DicomStudy.displaySeries(withSOPClassUID: series.seriesSOPClassUID, andSeriesDescription: series.name) { entry.count += 1 }
                selected[ObjectIdentifier(study)] = entry
            }
            for (study, series, count) in selected.values {
                guard let folder = Self.folder(of: study.managedObjectContext.flatMap { DicomDatabase(for: $0) }), let uid = study.studyInstanceUID,
                      let mark = self.store.study(uid, database: folder)?.mark else { continue }
                missing += mark.missingCount(ofSeries: series, wholeStudy: count >= Int(study.numberOfImageSeries()))
            }
        }) {
            BrowserObjC.log(raised, stack: false, "-[IncompleteStudyMarks confirmsLeaving:title:]")
        }
        guard missing > 0 else { return true }
        let message = String(format: NSLocalizedString("Images missing from the selected studies: %ld. The last retrieve did not bring them, and only the images that are here will be included.",
                                                       comment: "Before a study a retrieve left incomplete is sent, exported or burnt"), missing)
        return HorosAlertPanel.run(title: title, message: message, defaultButton: NSLocalizedString("Continue", comment: ""),
                                   alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil) == HorosAlertPanel.defaultResponse
    }
}
