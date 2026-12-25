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
import IsiXDatabase
import IsiXStorage

// File > Import > Import Studies from Horos or OsiriX…: the studies of the
// data folder an earlier application left ("Horos Data", "OsiriX Data") come
// into the database that is open. The folder is found in the documents folder
// or chosen; its database is only read (LegacyDatabase), to say how many
// studies there are and how much room their files take, and to carry over
// what the earlier application recorded apart from the files: albums,
// comments, states and locks. The files go through the import every dropped file
// goes through (DroppedFilesImport), copied or indexed where they are, on a
// thread of the Activity list.
//
// The reports are documents of the earlier application's reports folder, which
// its database names. They are attached at the end of the import
// (LegacyReportsImport), and those that did not come are counted.
//
// A database that indexed its files where they were lists them by their full
// path, on another disk as a rule. Those that cannot be read (the disk is not
// connected, or the application has no leave to read there) are counted, with
// the folders they were expected in, and the dialog asks for those folders.
//
// The files of the earlier image folder that its database no longer lists
// (LegacyFileIndex) are what that application took out of its list and left
// on disk, the studies deleted there among them: they are left out, counted,
// and imported too only when asked. A database that cannot be read, or that
// does not say where its files are, leaves no file out, and that is said.
//
// The report templates, 3D presets and 16-bit colour tables the user made are
// files of the data folder too (LegacyUserFiles): they are copied, replacing
// none here, unless the box that counts them is taken off.

/// The import of the studies of an earlier application's data folder.
@MainActor final class LegacyStudiesImport: NSObject {
    static let shared = LegacyStudiesImport()

    /// The notes of the studies still to arrive, of every import under way.
    /// Kept for the run of the application: an import cut short by quitting is
    /// started again from the command, which reads them again.
    private var notes = LegacyStudyNotes()
    /// The database of each import under way, kept until it ends: the notes
    /// know it by its identity.
    private var databases: [LegacyStudyNotes.Import: DicomDatabase] = [:]
    private var isObserving = false

    // MARK: - The command

    /// Whether the database shown can take the studies.
    static func canImport(into browser: BrowserController?) -> Bool {
        guard let database = browser?.database else { return false }
        return database.isLocal() && !database.isReadOnly
    }

    /// Asks which folder and how, then starts the import.
    func run(in browser: BrowserController) {
        guard Self.canImport(into: browser), let database = browser.database else {
            NSSound.beep()
            return
        }
        let openFolder = database.dataDirPath() ?? ""
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        var folders = documents.map { LegacyDatabase.found(inDocuments: $0) } ?? []
        folders.removeAll { Self.isSame($0, as: openFolder) }
        if folders.isEmpty {
            guard let chosen = Self.chooseFolder(openFolder: openFolder) else { return }
            folders = [chosen]
        }
        ask(folders, openFolder: openFolder, database: database, browser: browser)
    }

    /// The dialog of the import on `folders`, and the import it asks for;
    /// false when it is cancelled.
    @discardableResult
    private func ask(_ folders: [LegacyDatabase], openFolder: String, database: DicomDatabase, browser: BrowserController) -> Bool {
        let preferences = BrowserDatabaseSource.process.processGraph.preferences
        let isCleaned = AutoCleanupScope(preferences: preferences).includes(database.baseDirPath)
        let dialog = LegacyImportDialog(folders: folders, openFolder: openFolder, location: Self.location(of: database),
                                        cleanup: isCleaned ? AutoCleanupPreferences(defaults: preferences) : nil)
        guard let (choice, survey, files, userFiles) = dialog.run() else { return false }
        if let userFiles { Self.copy(userFiles, of: dialog.folder) }
        let waiting = prepareNotes(survey.contents, in: database)
        let reports = LegacyReportsImport(survey.contents, into: database)
        browser.droppedFiles.importFiles(files, options: [
            "COPYDATABASE": NSNumber(value: choice == .copy),
            "COPYDATABASEMODE": NSNumber(value: DatabaseCopyRule.always),
            "async": NSNumber(value: true),
        ], completion: { self.notesEnded(waiting); reports.run() })
        // Without a file there is no import, and no end of it.
        if files.isEmpty { withdrawNotes(of: waiting) }
        return true
    }

    // MARK: - Templates, presets and colour tables

    fileprivate static func location(of database: DicomDatabase) -> DocumentsLocation {
        DocumentsLocation(documentsDirectory: database.baseDirPath, dataDirectory: database.dataBaseDirPath)
    }

    /// What the application itself puts in the data folder, or offers beside
    /// it: a file of these contents is not the user's.
    nonisolated fileprivate static func shippedFiles() -> [URL] {
        guard let resources = Bundle.main.resourceURL else { return [] }
        let templates = ["ReportTemplate.docx", "ReportTemplate.pages", "ReportTemplate.rtf", "ReportTemplate.odt", "QTExportPatientsTemplate.html",
                         "QTExportStudiesTemplate.html", "QTExportSeriesTemplate.html", "QTExportStyle.css"].map { resources.appendingPathComponent($0) }
        return templates + [DocumentsLocation.DataFolder.presets3D, .colourTables].flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: resources.appendingPathComponent(folder.rawValue), includingPropertiesForKeys: nil)) ?? []
        }
    }

    /// Copies them, and says how many could not be.
    private static func copy(_ userFiles: LegacyUserFiles, of legacy: LegacyDatabase) {
        let failed = userFiles.copy()
        NSLog("Database: %ld templates, presets and colour tables of an earlier database, %ld of them not copied", userFiles.count, failed)
        guard failed != 0 else { return }
        ImportFeedback(processGraph: DatabaseIngest.process.processGraph).alertIncompleteImport(
            String(format: NSLocalizedString("Report templates, 3D presets and colour tables that could not be copied: %@. They are still in %@.", comment: "Import from an earlier application: a count, then the earlier data folder"),
                   NumberFormatter.localizedString(from: NSNumber(value: failed), number: .decimal), (legacy.folder.path as NSString).abbreviatingWithTildeInPath))
    }

    /// What the command does without its dialog, for scripts and checks: reads
    /// the data folder at `path` and starts the import, copying or not, the
    /// files its database no longer lists left out. The number of files handed
    /// to the import, -1 when the folder holds no such database or the
    /// database shown cannot take them.
    func importFolder(atPath path: String, copying: Bool, into browser: BrowserController) -> Int {
        importFolder(atPath: path, copying: copying, includingUnlisted: false, into: browser)
    }

    /// The same, with the files the earlier database no longer lists when
    /// `includingUnlisted` says so.
    func importFolder(atPath path: String, copying: Bool, includingUnlisted: Bool, into browser: BrowserController) -> Int {
        guard Self.canImport(into: browser), let database = browser.database,
              let legacy = LegacyDatabase.resolving(URL(fileURLWithPath: path, isDirectory: true)),
              !Self.isSame(legacy, as: database.dataDirPath() ?? ""), let survey = legacy.survey() else { return -1 }
        let files = survey.files.paths + (includingUnlisted ? survey.files.unlisted : [])
        Self.log(survey, imported: files.count)
        Self.copy(LegacyUserFiles(of: legacy, missingFrom: Self.location(of: database), shipped: Self.shippedFiles()), of: legacy)
        let waiting = prepareNotes(survey.contents, in: database)
        let reports = LegacyReportsImport(survey.contents, into: database)
        browser.droppedFiles.importFiles(files, options: [
            "COPYDATABASE": NSNumber(value: copying),
            "COPYDATABASEMODE": NSNumber(value: DatabaseCopyRule.always),
            "async": NSNumber(value: true),
        ], completion: { self.notesEnded(waiting); reports.run() })
        // Without a file there is no import, and no end of it.
        if files.isEmpty { withdrawNotes(of: waiting) }
        return files.count
    }

    // MARK: - An image folder chosen on the way to a database

    /// Imports the image folder of an earlier application's database, as
    /// choosing that database at first use or as the database location asks.
    /// When its database lies beside the folder, the import is the command's
    /// own: the same dialog, on that folder, with the same choice between
    /// copying the files and indexing them where they are, the same count of
    /// what the database no longer lists and of what could not be read. A
    /// folder without a database beside it is imported whole, copied whatever
    /// the settings say when `copyingWholeFolder` says so. `started` is told, on
    /// the main thread, whether an import began: not when the user cancelled.
    func importImagesFolder(_ folder: String, into browser: BrowserController, copyingWholeFolder: Bool = false,
                            started: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }) {
        guard let legacy = LegacyDatabase.holding(imagesFolder: URL(fileURLWithPath: folder, isDirectory: true)) else {
            guard Self.canImport(into: browser) else {
                NSSound.beep()
                return started(false)
            }
            browser.droppedFiles.addInBackground([folder], copying: copyingWholeFolder, started: started)
            return
        }
        // From the main run loop, where a modal holds neither the main queue
        // nor the main actor.
        onMainRunLoop { started(self.askForChosenFolder(legacy, in: browser)) }
    }

    private func askForChosenFolder(_ legacy: LegacyDatabase, in browser: BrowserController) -> Bool {
        let title = NSLocalizedString("Import Studies from Horos or OsiriX", comment: "")
        guard Self.canImport(into: browser), let database = browser.database else {
            NSLog("Database: the database shown cannot take the studies of an earlier database")
            NSSound.beep()
            return false
        }
        let openFolder = database.dataDirPath() ?? ""
        guard !Self.isSame(legacy, as: openFolder) else {
            _ = HorosAlertPanel.runCritical(title: title, message: NSLocalizedString("This folder is the database that is open.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return false
        }
        return ask([legacy], openFolder: openFolder, database: database, browser: browser)
    }

    /// How many files the database links to could not be read, and where
    /// they were expected.
    fileprivate static func unreadLinkedText(_ files: LegacyDatabase.Files) -> String {
        String(format: NSLocalizedString("Files the database links to that could not be read: %@, in %@. They are left out. Check that their disk is connected, or choose Allow Access… and select that folder.", comment: ""),
               NumberFormatter.localizedString(from: NSNumber(value: files.unreadLinked.count), number: .decimal),
               LegacyDatabase.foldersHolding(files.unreadLinked).map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: ", "))
    }

    /// Where `reports` are: their folders and web sites.
    nonisolated fileprivate static func placesText(_ reports: [LegacyDatabase.Report]) -> String {
        LegacyDatabase.Report.places(of: reports).map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: ", ")
    }

    /// How many files of the folder the database no longer lists, and what
    /// becomes of them: imported too when `imported` says they were asked
    /// for, else left out unless asked for.
    fileprivate static func unlistedText(_ files: LegacyDatabase.Files, imported: Bool = false) -> String {
        let format = imported
            ? NSLocalizedString("Files in the folder that the database no longer lists, such as those of deleted studies: %@ (%@). They are imported too.", comment: "")
            : NSLocalizedString("Files in the folder that the database no longer lists, such as those of deleted studies: %@ (%@). They are left out unless you choose to import them too.", comment: "")
        return String(format: format,
                      NumberFormatter.localizedString(from: NSNumber(value: files.unlisted.count), number: .decimal),
                      ByteCountFormatter.string(fromByteCount: files.unlistedBytes, countStyle: .file))
    }

    /// Why no file of the folder is left out, when the database did not say
    /// which it lists; nil when it did.
    fileprivate static func unreadText(_ listing: LegacyDatabase.Survey.Listing) -> String? {
        let everything = NSLocalizedString("Every file in the folder is imported, including those of studies deleted in the earlier application.", comment: "")
        switch listing {
        case .read:
            return nil
        case .unreadable(let failure):
            return String(format: NSLocalizedString("This database could not be read: %@", comment: ""), failure.description) + "\n" + everything
        case .unknown:
            return NSLocalizedString("This database does not record where its files are.", comment: "") + " " + everything
        }
    }

    /// The counts of an import, without a path or a name.
    fileprivate static func log(_ survey: LegacyDatabase.Survey, imported: Int) {
        let listing: String
        switch survey.listing {
        case .read: listing = "read"
        case .unreadable: listing = "unreadable"
        case .unknown: listing = "without file paths"
        }
        NSLog("Database: importing %ld files of an earlier database (index %@); %ld files it no longer lists, %ld listed or linked, %ld linked that could not be read",
              imported, listing, survey.files.unlisted.count, survey.files.paths.count, survey.files.unreadLinked.count)
    }

    /// Whether a data folder is the one of the database that is open.
    fileprivate static func isSame(_ legacy: LegacyDatabase, as openFolder: String) -> Bool {
        !openFolder.isEmpty && legacy.imagesFolder.resolvingSymlinksInPath().path == URL(fileURLWithPath: openFolder).resolvingSymlinksInPath().path
    }

    /// The open panel of the data folder; nil when cancelled or when the
    /// folder holds no database of an earlier application, which is said.
    fileprivate static func chooseFolder(openFolder: String) -> LegacyDatabase? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        panel.prompt = NSLocalizedString("Choose", comment: "")
        panel.message = NSLocalizedString("Choose the Horos Data or OsiriX Data folder", comment: "")
        guard panel.runModal() == .OK, let url = panel.url, keepAccess(to: url) else { return nil }
        guard let legacy = LegacyDatabase.resolving(url) else {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Import Studies from Horos or OsiriX", comment: ""),
                                            message: NSLocalizedString("No Horos or OsiriX database was found in this folder.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return nil
        }
        guard !isSame(legacy, as: openFolder) else {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Import Studies from Horos or OsiriX", comment: ""),
                                            message: NSLocalizedString("This folder is the database that is open.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return nil
        }
        return legacy
    }

    /// Keeps the access the user gave to a chosen folder, and says why when
    /// it cannot be kept: without it nothing of the folder can be read.
    fileprivate static func keepAccess(to url: URL) -> Bool {
        do {
            try SandboxFileAccess.retain(url)
            return true
        } catch {
            NSLog("Unable to retain folder access: %@", error.localizedDescription)
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Import Studies from Horos or OsiriX", comment: ""),
                                            message: String(format: NSLocalizedString("Access to this folder could not be kept: %@", comment: ""), error.localizedDescription),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return false
        }
    }

    /// Asks for the folder of files the database links to, so that the
    /// application may read them: the open panel starts at `folder`, or at
    /// the nearest folder above it that exists. Whether access was given.
    fileprivate static func allowAccess(toLinkedFolder folder: String) -> Bool {
        var start = URL(fileURLWithPath: folder, isDirectory: true)
        while start.path != "/" && !FileManager.default.fileExists(atPath: start.path) { start.deleteLastPathComponent() }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = start
        panel.prompt = NSLocalizedString("Allow Access", comment: "")
        panel.message = String(format: NSLocalizedString("Select the folder of the files the database links to, to let the application read them: %@", comment: ""),
                               (folder as NSString).abbreviatingWithTildeInPath)
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return keepAccess(to: url)
    }

    // MARK: - Albums, comments, states and locks

    /// Makes the albums the database lacks and keeps the notes of the
    /// studies, to give each as it arrives. The studies already here get
    /// theirs now. Another import may be under way: its notes keep waiting.
    private func prepareNotes(_ contents: LegacyDatabase.Contents, in database: DicomDatabase) -> LegacyStudyNotes.Import {
        createAlbums(contents.albums, in: database)
        let waiting = notes.begin(contents.studies, into: ObjectIdentifier(database))
        databases[waiting] = database
        if !isObserving {
            isObserving = true
            NotificationCenter.default.addObserver(self, selector: #selector(studiesAdded(_:)), name: .OsirixAddToDB, object: nil)
        }
        applyNotes(to: notes.studies(waitingFor: waiting), in: database)
        return waiting
    }

    /// The import ended or was cut short, on its thread.
    nonisolated private func notesEnded(_ waiting: LegacyStudyNotes.Import) {
        onMainActor { self.withdrawNotes(of: waiting) }
    }

    /// Takes back the notes of an import that ended, first giving those of the
    /// studies that are in: the notice of its last images may still be on its way.
    private func withdrawNotes(of waiting: LegacyStudyNotes.Import) {
        guard let database = databases.removeValue(forKey: waiting) else { return }
        applyNotes(to: notes.studies(waitingFor: waiting), in: database)
        notes.end(waiting)
    }

    /// An album of the same name is the same album: it is left as it is.
    private func createAlbums(_ albums: [LegacyDatabase.Album], in database: DicomDatabase) {
        guard let context = database.managedObjectContext else { return }
        let existing = (database.objects(forEntity: database.albumEntity()) ?? []).compactMap { $0 as? DicomAlbum }
        var names = Set(existing.compactMap(\.name)), count = existing.count
        for album in albums where names.insert(album.name).inserted {
            guard let created = NSEntityDescription.insertNewObject(forEntityName: DicomDatabaseAlbumEntityName, into: context) as? DicomAlbum else { continue }
            created.name = album.name
            created.smartAlbum = NSNumber(value: album.predicate != nil)
            created.predicateString = album.predicate
            created.index = NSNumber(value: count)
            count += 1
        }
        if count != existing.count {
            _ = database.save()
            BrowserDatabaseSource.process.processGraph.currentBrowser?.refreshAlbums()
        }
    }

    /// Images were added to a database: the studies among them that have
    /// notes waiting get them.
    @objc private func studiesAdded(_ notification: Notification) {
        guard !notes.isEmpty, let database = notification.object as? DicomDatabase else { return }
        let waiting = notes.studies(waitingIn: ObjectIdentifier(database))
        guard !waiting.isEmpty else { return }
        let images = notification.userInfo?[OsirixAddToDBNotificationImagesArray] as? [Any]
        let identifiers = images?.compactMap { ($0 as? DicomImage)?.series?.study?.studyInstanceUID }
        applyNotes(to: identifiers.map { waiting.intersection($0) } ?? waiting, in: database)
    }

    /// Gives the studies of `identifiers` that `database` has the notes they
    /// lack, of every import that waits for them there.
    private func applyNotes(to identifiers: Set<String>, in database: DicomDatabase) {
        let wanted = Array(identifiers)
        guard !wanted.isEmpty else { return }
        let albums = Dictionary((database.objects(forEntity: database.albumEntity()) ?? []).compactMap { $0 as? DicomAlbum }
            .filter { $0.smartAlbum?.boolValue != true }.compactMap { album in album.name.map { ($0, album) } }, uniquingKeysWith: { first, _ in first })
        var changed = false
        for start in stride(from: 0, to: wanted.count, by: 400) {
            let slice = Array(wanted[start..<min(start + 400, wanted.count)])
            let found = database.objects(forEntity: DicomDatabaseStudyEntityName, predicate: NSPredicate(format: "studyInstanceUID IN %@", slice)) ?? []
            for case let study as DicomStudy in found {
                guard let uid = study.studyInstanceUID, let brought = notes.take(uid, in: ObjectIdentifier(database)) else { continue }
                changed = Self.apply(brought, to: study, albums: albums) || changed
            }
        }
        if changed {
            _ = database.save()
            let browser = BrowserDatabaseSource.process.processGraph.currentBrowser
            browser?.refreshAlbums()
            _ = browser?.outlineViewRefresh()
        }
    }

    private static let commentKeys = ["comment", "comment2", "comment3", "comment4"]

    /// Writes what the study lacks, as the annotations of a study's files are
    /// applied: the values are stored without rewriting its files.
    private static func apply(_ notes: LegacyDatabase.Study, to study: DicomStudy, albums: [String: DicomAlbum]) -> Bool {
        let current = commentKeys.map { study.primitiveValue(forKey: $0) as? String ?? "" }
        let member = Set(albums.filter { $0.value.studies?.contains(study) == true }.keys)
        let missing = notes.notesMissing(comments: current, state: (study.primitiveValue(forKey: "stateText") as? NSNumber)?.intValue ?? 0, albums: member,
                                         isLocked: study.lockedStudy?.boolValue ?? false)
        guard !missing.isEmpty else { return false }
        for (place, comment) in missing.comments where place < commentKeys.count {
            study.willChangeValue(forKey: commentKeys[place])
            study.setPrimitiveValue(comment, forKey: commentKeys[place])
            study.didChangeValue(forKey: commentKeys[place])
        }
        if let state = missing.state {
            study.willChangeValue(forKey: "stateText")
            study.setPrimitiveValue(NSNumber(value: state), forKey: "stateText")
            study.didChangeValue(forKey: "stateText")
        }
        for name in missing.albums {
            albums[name]?.addStudiesObject(study)
        }
        if missing.locks { study.lockedStudy = true }
        return true
    }
}

/// The reports of the studies of an import. They are attached on its thread,
/// once its files are in: a report SR among them, which may hold an earlier
/// version, would otherwise take the place of the document.
///
/// `@unchecked Sendable`, as `MediaImportJob`: only the reference to the
/// database goes to the thread that runs it.
private struct LegacyReportsImport: @unchecked Sendable {
    private let database: DicomDatabase
    private let reports: [(studyUID: String, report: LegacyDatabase.Report)]
    /// The reports the studies had here before the import: they keep them. A
    /// newer report SR among the files takes the place of any other, and the
    /// document it replaces leaves the reports folder, so each is copied apart.
    private let kept: [String: Kept]
    /// Where the copies are until the end of the import.
    private let keptFolder: String

    private struct Kept {
        /// The full path of the document, or the web address.
        let location: String
        /// Its copy, or the web address; nil when it could not be copied.
        let copy: String?
    }

    @MainActor init(_ contents: LegacyDatabase.Contents, into database: DicomDatabase) {
        self.database = database
        let reports = contents.studies.compactMap { study in study.report.map { (studyUID: study.uid, report: $0) } }
        self.reports = reports
        let identifiers = contents.studies.map(\.uid), files = FileManager.default
        let folder = ((database.tempDirPath() ?? NSTemporaryDirectory()) as NSString).appendingPathComponent("reports-" + UUID().uuidString)
        var kept: [String: Kept] = [:]
        for start in stride(from: 0, to: identifiers.count, by: 400) {
            let slice = Array(identifiers[start..<min(start + 400, identifiers.count)])
            let found = database.objects(forEntity: DicomDatabaseStudyEntityName, predicate: NSPredicate(format: "studyInstanceUID IN %@ AND reportURL != NIL", slice)) ?? []
            for case let study as DicomStudy in found {
                // The identifier first: it reads the row, which the report does not.
                guard let uid = study.studyInstanceUID,
                      let location = ReportAttachment.document(of: study.reportURL, fileExists: files.fileExists(atPath:)),
                      ReportAttachment.isReachable(stored: location, inDatabaseAt: database.baseDirPath, fileExists: files.fileExists(atPath:)) else { continue }
                kept[uid] = Kept(location: location, copy: Self.copy(location, into: folder))
            }
        }
        self.kept = kept
        keptFolder = folder
    }

    /// A copy of the report at `location` in a folder of its own in `folder`: a
    /// clone, on the volume of the database. A web address is its own copy.
    private static func copy(_ location: String, into folder: String) -> String? {
        if location.hasPrefix("http://") || location.hasPrefix("https://") { return location }
        let place = (folder as NSString).appendingPathComponent(UUID().uuidString)
        let copy = (place as NSString).appendingPathComponent((location as NSString).lastPathComponent)
        do {
            try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: location, toPath: copy)
            return copy
        } catch {
            NSLog("Database: the report of a study could not be copied before the import of an earlier database: %@", error.localizedDescription)
            return nil
        }
    }

    /// Attaches the reports and says how many did not come, and where they are.
    /// Nothing is attached or said once quitting has begun.
    func run() {
        let ingest = DatabaseIngest.process
        defer { try? FileManager.default.removeItem(atPath: keptFolder) }
        guard !reports.isEmpty || !kept.isEmpty, let left = ingest.whileAdmitted({ attaching() }), !IncomingImportGate.shared.isStopped else { return }
        NSLog("Database: %ld reports of an earlier database, %ld of them not imported", reports.count, left.count)
        if left.count < reports.count || !kept.isEmpty {
            onMainRunLoop { _ = BrowserDatabaseSource.process.processGraph.currentBrowser?.outlineViewRefresh() }
        }
        guard !left.isEmpty else { return }
        ImportFeedback(processGraph: ingest.processGraph).alertIncompleteImport(
            String(format: NSLocalizedString("Reports that were not imported: %@. The earlier database has them in %@.\n\nA report is not imported when its study has another report here, when its study was not imported, or when its file could not be found or read.", comment: ""),
                   NumberFormatter.localizedString(from: NSNumber(value: left.count), number: .decimal), LegacyStudiesImport.placesText(left)))
    }

    /// The reports that did not come. They are attached through a context of
    /// this thread, which reads the studies as the import left them.
    private func attaching() -> [LegacyDatabase.Report] {
        guard let worker = database.privateQueueIndependentDatabase() as? DicomDatabase else { return reports.map { $0.report } }
        Thread.current.status = NSLocalizedString("Importing the reports...", comment: "")
        // An import that was cancelled may have replaced some already.
        for (uid, report) in kept { autoreleasepool { giveBack(report, toStudyWithUID: uid, in: worker) } }
        return reports.filter { study in
            autoreleasepool { Thread.current.isCancelled || !attach(study.report, toStudyWithUID: study.studyUID, in: worker) }
        }.map { $0.report }
    }

    /// The report the study has now.
    private func currentReport(ofStudyWithUID uid: String, in worker: DicomDatabase) -> String? {
        var current: String?
        worker.performBlockAndWait {
            let study = worker.objects(forEntity: DicomDatabaseStudyEntityName, predicate: NSPredicate(format: "studyInstanceUID == %@", uid))?.first as? DicomStudy
            // The identifier first, as above.
            if study?.studyInstanceUID != nil { current = study?.reportURL }
        }
        return current
    }

    /// Attaches again the report the study had here, when a report SR of the
    /// import took its place.
    private func giveBack(_ report: Kept, toStudyWithUID uid: String, in worker: DicomDatabase) {
        guard ReportAttachment.wasTaken(from: report.location, now: currentReport(ofStudyWithUID: uid, in: worker), reportsFolder: worker.reportsDirPath(),
                                        fileExists: FileManager.default.fileExists(atPath:)) else { return }
        do {
            try StudyReports.attach(report.copy ?? report.location, toStudyWithUID: uid, in: worker, importing: true)
        } catch {
            NSLog("Database: a report replaced by one of an earlier database could not be attached again: %@", error.localizedDescription)
        }
    }

    /// Whether the study has the report in the end: its document, or the same
    /// one that came in its report SR.
    private func attach(_ report: LegacyDatabase.Report, toStudyWithUID uid: String, in worker: DicomDatabase) -> Bool {
        if DicomDatabaseReportsHaveSameContents(currentReport(ofStudyWithUID: uid, in: worker), report.location) { return true }
        guard kept[uid] == nil else { return false }
        do {
            try StudyReports.attach(report.location, toStudyWithUID: uid, in: worker, importing: true)
            return true
        } catch {
            NSLog("Database: a report of an earlier database could not be attached: %@", error.localizedDescription)
            return false
        }
    }
}

/// The dialog of the import: the data folder, what it holds, and the choice
/// between copying the files and indexing them where they are. The folder is
/// read on a thread of its own; the buttons wait for it.
@MainActor private final class LegacyImportDialog: NSObject {
    enum Choice { case copy, link }

    typealias Survey = LegacyDatabase.Survey

    private let alert = NSAlert()
    private let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 440, height: 26), pullsDown: false)
    private let summary = NSTextField(wrappingLabelWithString: "")
    /// Shown when the folder holds files its database no longer lists.
    private let unlisted = NSButton(checkboxWithTitle: NSLocalizedString("Also import the files the database no longer lists", comment: ""), target: nil, action: nil)
    /// Shown, and checked, when the folder has templates, presets or colour
    /// tables the open database has not.
    private let bringsUserFiles = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    /// Shown when the database links to files that could not be read.
    private let access = NSButton(title: NSLocalizedString("Allow Access…", comment: ""), target: nil, action: nil)
    private let accessory = NSView(frame: NSRect(x: 0, y: 0, width: LegacyImportDialog.width, height: 188))
    private static let width: CGFloat = 440
    private var folders: [LegacyDatabase]
    private var selected = 0
    private let openFolder: String
    private let location: DocumentsLocation
    /// The rules of the automatic cleanup; nil when they do not apply to the
    /// database that is open.
    private let cleanup: AutoCleanupPreferences?
    private var reading: Task<Void, Never>?
    private var survey: Survey?
    private var userFiles: LegacyUserFiles?
    var folder: LegacyDatabase { folders[selected] }

    init(folders: [LegacyDatabase], openFolder: String, location: DocumentsLocation, cleanup: AutoCleanupPreferences?) {
        self.folders = folders
        self.openFolder = openFolder
        self.location = location
        self.cleanup = cleanup
        super.init()
        alert.messageText = NSLocalizedString("Import Studies from Horos or OsiriX", comment: "")
        alert.informativeText = NSLocalizedString("The studies are imported into the database that is open. The earlier database is only read: nothing in it is changed. Albums, comments, states and locks come with the studies.", comment: "")
        alert.addButton(withTitle: NSLocalizedString("Copy Files", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Copy Links", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "")).keyEquivalent = "\u{1b}"

        popup.target = self
        popup.action = #selector(folderChosen(_:))
        summary.preferredMaxLayoutWidth = Self.width
        summary.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summary.textColor = .secondaryLabelColor
        unlisted.target = self
        unlisted.action = #selector(unlistedChosen(_:))
        unlisted.isHidden = true
        bringsUserFiles.target = self
        bringsUserFiles.action = #selector(unlistedChosen(_:))
        bringsUserFiles.isHidden = true
        bringsUserFiles.cell?.wraps = true
        bringsUserFiles.cell?.lineBreakMode = .byWordWrapping
        access.bezelStyle = .rounded
        access.controlSize = .small
        access.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        access.sizeToFit()
        access.target = self
        access.action = #selector(allowAccess(_:))
        access.isHidden = true
        for view in [popup, summary, bringsUserFiles, unlisted, access] as [NSView] { accessory.addSubview(view) }
        layOut()
        alert.accessoryView = accessory
        fillPopup()
    }

    /// The choice, what was read of the chosen folder, the files to import and
    /// the templates, presets and colour tables to copy; nil when cancelled.
    func run() -> (Choice, Survey, [String], LegacyUserFiles?)? {
        read()
        let response = alert.runModal()
        reading?.cancel()
        guard let survey, response != .alertThirdButtonReturn else { return nil }
        LegacyStudiesImport.log(survey, imported: chosenFiles(of: survey).count)
        return (response == .alertFirstButtonReturn ? .copy : .link, survey, chosenFiles(of: survey), copiesUserFiles ? userFiles : nil)
    }

    private var copiesUserFiles: Bool { !bringsUserFiles.isHidden && bringsUserFiles.state == .on }

    /// The files the database lists, and with the box checked the files of
    /// its folder it no longer lists.
    private func chosenFiles(of survey: Survey) -> [String] {
        survey.files.paths + (unlisted.state == .on ? survey.files.unlisted : [])
    }

    @objc private func unlistedChosen(_ sender: Any?) {
        if let survey { show(survey) }
    }

    /// Asks for each folder of the files that could not be read, one per
    /// disk, until one is refused, then reads the database again.
    @objc private func allowAccess(_ sender: Any?) {
        guard let survey else { return }
        var allowed = false
        for folder in LegacyDatabase.foldersHolding(survey.files.unreadLinked) {
            guard LegacyStudiesImport.allowAccess(toLinkedFolder: folder) else { break }
            allowed = true
        }
        if allowed { read() }
    }

    /// The popup at the top, the summary under it at the height of its text,
    /// then the box and the button that are shown. The alert is laid out
    /// again when the height changes while it is on screen.
    private func layOut() {
        let text = max(128, ceil(summary.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: Self.width, height: 10_000)).height ?? 128))
        var y: CGFloat = 0
        if !access.isHidden {
            access.setFrameOrigin(NSPoint(x: 0, y: y))
            y += access.frame.height + 6
        }
        // The box keeps its place when hidden, as before it had a button under it.
        unlisted.frame = NSRect(x: 0, y: y, width: Self.width, height: 18)
        y += 26
        if !bringsUserFiles.isHidden {
            // Two lines in some languages: the count is at the end.
            let height = max(18, ceil(bringsUserFiles.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: Self.width, height: 10_000)).height ?? 18))
            bringsUserFiles.frame = NSRect(x: 0, y: y, width: Self.width, height: height)
            y += height + 8
        }
        summary.frame = NSRect(x: 0, y: y, width: Self.width, height: text)
        y += text + 8
        popup.setFrameOrigin(NSPoint(x: 0, y: y))
        y += 26
        guard accessory.frame.height != y else { return }
        accessory.setFrameSize(NSSize(width: Self.width, height: y))
        if alert.window.isVisible { alert.layout() }
    }

    private func fillPopup() {
        popup.removeAllItems()
        for folder in folders {
            popup.addItem(withTitle: (folder.folder.path as NSString).abbreviatingWithTildeInPath)
        }
        popup.menu?.addItem(.separator())
        popup.addItem(withTitle: NSLocalizedString("Choose Folder…", comment: ""))
        popup.selectItem(at: selected)
    }

    @objc private func folderChosen(_ sender: Any?) {
        if popup.indexOfSelectedItem >= folders.count {
            if let chosen = LegacyStudiesImport.chooseFolder(openFolder: openFolder) {
                selected = folders.firstIndex(of: chosen) ?? folders.count
                if selected == folders.count { folders.append(chosen) }
            }
            fillPopup()
        } else {
            selected = popup.indexOfSelectedItem
        }
        read()
    }

    private func setButtons(copy: Bool, link: Bool) {
        alert.buttons[0].isEnabled = copy
        alert.buttons[1].isEnabled = link
    }

    /// Reads the selected folder, the buttons off until it is read.
    private func read() {
        reading?.cancel()
        survey = nil
        setButtons(copy: false, link: false)
        unlisted.isHidden = true
        unlisted.state = .off
        userFiles = nil
        bringsUserFiles.isHidden = true
        bringsUserFiles.state = .on
        access.isHidden = true
        summary.stringValue = NSLocalizedString("Reading the database…", comment: "")
        layOut()
        let database = folders[selected], location = location
        reading = Task.detached(priority: .userInitiated) { [weak self] in
            guard let read = database.survey(isCancelled: { Task.isCancelled }), !Task.isCancelled else { return }
            let userFiles = LegacyUserFiles(of: database, missingFrom: location, shipped: LegacyStudiesImport.shippedFiles())
            await MainActor.run { [weak self] in
                guard let self, self.folders[self.selected] == database else { return }
                self.survey = read
                self.userFiles = userFiles
                self.show(read)
            }
        }
    }

    /// The free space the automatic cleanup keeps, when copying `needed` bytes
    /// would leave less. The free space is read as the cleanup reads it: the
    /// one the summary shows also counts what the system can give back.
    private func cleanupLimitCrossed(byCopying needed: Int64) -> String? {
        guard let cleanup, let volume = try? FileManager.default.attributesOfFileSystem(forPath: openFolder),
              let free = (volume[.systemFreeSize] as? NSNumber)?.uint64Value, let capacity = (volume[.systemSize] as? NSNumber)?.uint64Value,
              let megabytes = AutoCleanupPolicy.thresholdCrossed(byCopying: UInt64(max(needed, 0)), free: free, capacity: capacity, preferences: cleanup) else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(megabytes) * 1048576, countStyle: .memory)
    }

    /// The summary of what was read, for the files chosen now, and the
    /// buttons that can import them.
    private func show(_ read: Survey) {
        let files = chosenFiles(of: read).count
        let needed = read.files.bytes + (unlisted.state == .on ? read.files.unlistedBytes : 0)
        let free = LegacyDatabase.freeSpace(at: URL(fileURLWithPath: openFolder, isDirectory: true))
        var studies = NumberFormatter.localizedString(from: NSNumber(value: read.contents.studies.count), number: .decimal)
        var text = ""
        if let unread = LegacyStudiesImport.unreadText(read.listing) {
            // Nothing of the database came, when it could not be read at all.
            if case .unreadable = read.listing {
                studies = "—"
                text = unread + " " + NSLocalizedString("Albums, comments, states, locks and report documents do not come with them.", comment: "") + "\n"
            } else {
                text = unread + "\n"
            }
        }
        text += String(format: NSLocalizedString("Studies: %@\nFiles: %@\nSpace needed to copy: %@\nFree space on the database disk: %@", comment: ""),
                       studies, NumberFormatter.localizedString(from: NSNumber(value: files), number: .decimal),
                       ByteCountFormatter.string(fromByteCount: needed, countStyle: .file),
                       free.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
        if read.reportCount != 0 {
            text += "\n" + String(format: NSLocalizedString("Reports: %@", comment: ""), NumberFormatter.localizedString(from: NSNumber(value: read.reportCount), number: .decimal))
        }
        if !read.missingReports.isEmpty {
            text += "\n" + String(format: NSLocalizedString("Reports whose file was not found: %@, in %@.", comment: ""),
                                  NumberFormatter.localizedString(from: NSNumber(value: read.missingReports.count), number: .decimal),
                                  LegacyStudiesImport.placesText(read.missingReports))
        }
        if !read.files.unlisted.isEmpty {
            // Shown again whenever the box changes: the line says what the box asks for now.
            text += "\n" + LegacyStudiesImport.unlistedText(read.files, imported: unlisted.state == .on)
        }
        if !read.files.unreadLinked.isEmpty {
            text += "\n" + LegacyStudiesImport.unreadLinkedText(read.files)
        }
        let fits = free.map { $0 > needed } ?? true
        if files == 0 {
            // Said, where the buttons alone were left off.
            text += "\n" + NSLocalizedString("No file of this database was found to import.", comment: "")
        } else if !fits {
            text += "\n" + NSLocalizedString("There is not enough free space to copy these files.", comment: "")
        } else if let limit = cleanupLimitCrossed(byCopying: needed) {
            text += "\n" + String(format: NSLocalizedString("Copying these files leaves less than the %@ the automatic cleanup keeps free: it may delete studies that are neither locked nor in an album.", comment: ""), limit)
        }
        summary.stringValue = text
        unlisted.isHidden = read.files.unlisted.isEmpty
        let found = userFiles?.count ?? 0
        bringsUserFiles.title = String(format: NSLocalizedString("Also copy report templates, 3D presets and colour tables: %@", comment: "Import from an earlier application: a check box, with how many there are"),
                                       NumberFormatter.localizedString(from: NSNumber(value: found), number: .decimal))
        bringsUserFiles.isHidden = found == 0
        access.isHidden = read.files.unreadLinked.isEmpty
        layOut()
        // An earlier database with no image left may still have templates.
        setButtons(copy: fits && (files > 0 || copiesUserFiles), link: files > 0)
    }
}
