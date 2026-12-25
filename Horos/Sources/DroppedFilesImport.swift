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
import IsiXDatabase
import IsiXPreferences

/// A URL import on its thread, and what it found, handed to the completion
/// on the main thread when it ends.
/// @unchecked Sendable: the thread writes the result once, before it asks the
/// main run loop for the completion, which alone reads it afterwards.
private final class URLImportJob: @unchecked Sendable {
    private let operation: URLImportOperation
    private let completion: ([Any]?, String?, Bool) -> Void
    private var files: [Any] = []
    private var report: String?
    private var succeeded = false

    init(operation: URLImportOperation, completion: @escaping ([Any]?, String?, Bool) -> Void) {
        self.operation = operation
        self.completion = completion
    }

    /// The import, on the calling thread; then the completion, which may
    /// answer with an alert, from the main run loop.
    func run() {
        autoreleasepool {
            if let exception = HorosObjCException.caught({
                let result = operation.run()
                files = result.files
                report = result.report
                succeeded = result.succeeded
            }) {
                report = exception.reason
            }
            onMainRunLoop { self.completion(self.files, self.report, self.succeeded) }
        }
    }
}

/// The database something goes into (ImportDestinationChoice), chosen when it was dropped, which is still the one it
/// goes into when the browser has switched to another by the time it was read.
/// @unchecked Sendable: the thread that reads the drop only carries it from the
/// main thread and back.
private struct DropTarget: @unchecked Sendable {
    let database: DicomDatabase?
}

/// What a drop holds, read before anything of it is imported.
private struct DropContents: Sendable {
    /// The files to import, those a DICOMDIR names among them, each once, in the
    /// order of the drop.
    var files: [String] = []
    /// The lists to download and the archives to expand.
    var others: [DroppedAction] = []
    /// The folders the user let the application read, for a DICOMDIR given alone.
    var allowedFolders: [String] = []
    /// The files the DICOMDIRs name that are not there, which the user is told.
    var missing: [String] = []
    /// The DICOMDIRs that gave no file, which the user is told.
    var refusals: [DicomdirRefusal] = []
}

/// What is dropped on the browser or chosen in its open panel, and the URLs
/// it is given: each path, and each file of a dropped folder, is imported,
/// expanded (ArchiveImport), downloaded (a WADO manifest or a list of URLs)
/// or read as a DICOMDIR, as IsiXDatabase's DroppedItemsPlan decides; the
/// files go to the database shown, copied into its data folder or linked
/// where they are (DatabaseCopyRule), through MediaImportJob and so
/// DatabaseIngest. A `.sql` file opens that database instead, and plugin
/// bundles go to the plugin installation.
///
/// The panels and the sheets are the browser's, on the main thread; the
/// reading of what the user drops or chooses, the downloads and the indexing
/// run on threads of the Activity list
/// (ActivityThread), under the names Activity has always shown.
@MainActor final class DroppedFilesImport {
    private unowned let browser: BrowserController
    private let preferences: any PreferenceStore

    init(browser: BrowserController, preferences: any PreferenceStore) {
        self.browser = browser
        self.preferences = preferences
    }

    // MARK: Files and folders

    /// Imports files and folders: each dropped path, and each file of a
    /// dropped folder, is imported, expanded, downloaded or read as a
    /// DICOMDIR (DroppedItemsPlan); the files go to the database, copied or
    /// linked as the preferences say.
    ///
    /// For a caller that counts on the folders being read when this returns, as
    /// plugins and scripts do; what the user drops or chooses is read by
    /// `addInBackground`, which does not hold the window.
    func add(_ paths: [String]) {
        take(Self.contents(of: paths), of: paths, into: ImportDestinationChoice.database(shown: browser.database))
    }

    /// `add`, the folders and the DICOMDIRs read on a thread of the Activity
    /// list, which counts the files found: on a disc, a slow stick or a network
    /// folder it takes long. Cancelled there, nothing is imported. The questions
    /// and the import come after it, into the database shown now. `copying`
    /// copies the files whatever the preferences say, for this import alone.
    /// `started` is told, on the main thread, whether it came to the import:
    /// not when it was cancelled before.
    func addInBackground(_ paths: [String], copying: Bool = false, started: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }) {
        guard !paths.isEmpty else { return started(false) }
        let target = DropTarget(database: ImportDestinationChoice.database(shown: browser.database))
        ActivityThread.startListed(name: NSLocalizedString("Scanning directories...", comment: "")) { [self] in
            let contents = Self.contents(of: paths, continuing: Self.showsProgress())
            let isCancelled = Thread.current.isCancelled
            onMainRunLoop { started(!isCancelled && self.take(contents, of: paths, into: target.database, copying: copying)) }
        }
    }

    /// For the reading of a drop on a thread of the Activity list: shows there,
    /// at most ten times a second, how many files were found, and answers
    /// whether to go on.
    nonisolated private static func showsProgress() -> (Int) -> Bool {
        var due = ContinuousClock.now
        return { found in
            let thread = Thread.current, now = ContinuousClock.now
            if found > 0, now >= due {
                thread.status = BrowserObjC.singularPlural(found, NSLocalizedString("file", comment: ""), NSLocalizedString("files", comment: ""))
                due = now + .milliseconds(100)
            }
            return !thread.isCancelled
        }
    }

    /// Imports what was found in `paths`; false when the user, asked whether to
    /// copy the files, cancelled.
    @discardableResult
    private func take(_ contents: DropContents, of paths: [String], into database: DicomDatabase?, copying: Bool = false) -> Bool {
        // Told to this import: the settings of the user are not written.
        let overrides: [AnyHashable: Any] = copying ? [
            "COPYDATABASE": NSNumber(value: true),
            "COPYDATABASEMODE": NSNumber(value: DatabaseCopyRule.always),
        ] : [:]
        for action in contents.others {
            autoreleasepool {
                if let exception = HorosObjCException.caught({ dispatch(action, into: database) }) {
                    BrowserObjC.log(exception, stack: true, "-[BrowserController addFilesAndFolderToDatabase:]")
                }
            }
        }

        let options = MediaImportRequest.dropOptions(preferences: preferences).merging(overrides) { _, override in override }
        let imports = importFiles(contents.files, options: options, given: paths + contents.allowedFolders, into: database) {
            ImportFeedback.process.alertMissingFiles(contents.missing)
        }
        // The lists of URLs go to the active local database whatever is shown.
        if ImportDestinationChoice.passes(browser.database, into: database), imports, !contents.files.isEmpty || contents.others.contains(where: { $0.item == .archive }) {
            ImportDestinationChoice.tell(database, in: browser)
        }
        Self.tell(contents.refusals)
        return imports
    }

    /// What `paths` hold: each of them, each file of a folder among them, and
    /// the files a DICOMDIR names. `continuing` is asked along the way, with
    /// how many were found; after a false one the contents are not whole.
    nonisolated private static func contents(of paths: [String], continuing: @escaping (Int) -> Bool = { _ in true }) -> DropContents {
        let plan = DroppedItemsPlan.actions(forDroppedPaths: paths, continuing: continuing, isArchive: { ArchiveImportLedger.isArchiveName($0) })
        var contents = DropContents()
        for action in plan {
            switch action.item {
            case .file:
                contents.files.append(action.path)
            case .dicomdir:
                guard continuing(plan.count) else { return contents }
                autoreleasepool {
                    if let refusal = read(dicomdir: action.path, into: &contents, continuing: { continuing(plan.count) }), refusal.isTold(amid: plan) {
                        contents.refusals.append(refusal)
                    }
                }
            case .wadoManifest, .wadoURLList, .archive:
                contents.others.append(action)
            case .folder, .ignore:
                break
            }
        }
        contents.files = DroppedItemsPlan.withoutRepeats(contents.files)
        return contents
    }

    /// Adds the files a DICOMDIR names to `contents`; why, when there is none.
    /// In the App Sandbox the application may read a DICOMDIR given alone and
    /// not the images beside it: the user is asked for its folder.
    nonisolated private static func read(dicomdir: String, into contents: inout DropContents,
                                         continuing: @escaping () -> Bool) -> DicomdirRefusal? {
        let parser = DicomDirParser(dicomdir)
        parser.continuing = continuing
        let listed = NSMutableArray()
        parser.parseArray(listed)
        #if MACAPPSTORE
        if DicomdirRefusal(dicomdir, files: listed.count, listingError: parser.listingError)?.reason == .noAccess,
           let folder = onMainRunLoopSync({ allowedFolder(of: dicomdir) }) {
            contents.allowedFolders.append(folder)
            parser.parseArray(listed)
        }
        #endif
        contents.files.append(contentsOf: listed.compactMap { $0 as? String })
        // An index with none of its files there is told as a refusal, or
        // describes other files than those of its folder.
        let missing = listed.count == 0 ? [] : parser.missingFiles()
        if !missing.isEmpty {
            NSLog("%@: %ld file(s) it names were not found: %@", dicomdir, missing.count, ImportFeedback.firstLines(of: missing, separator: ", "))
            contents.missing += missing
        }
        return DicomdirRefusal(dicomdir, files: listed.count, listingError: parser.listingError)
    }

    #if MACAPPSTORE
    /// Asks for the folder of a DICOMDIR, whose images are there, in the open
    /// panel, which gives the access to what is chosen in it: the folder, or
    /// one that holds it. nil when refused.
    private static func allowedFolder(of dicomdir: String) -> String? {
        let folder = (dicomdir as NSString).deletingLastPathComponent
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        panel.prompt = NSLocalizedString("Allow Access", comment: "")
        panel.message = String(format: NSLocalizedString("The images %@ lists are in the folder %@. Allow access to this folder to import them.", comment: "Open panel, when a DICOMDIR is imported alone: the name of the file, then its folder"),
                               (dicomdir as NSString).lastPathComponent, (folder as NSString).abbreviatingWithTildeInPath)
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
    #endif

    /// Tells the DICOMDIRs that gave nothing to import, and why.
    private static func tell(_ refusals: [DicomdirRefusal]) {
        guard !refusals.isEmpty else { return }
        let lines = refusals.prefix(5).map { refusal in
            let format = switch refusal.reason {
            case .noAccess: NSLocalizedString("No image of %@ was imported: the application has no access to its folder.", comment: "%@ is the path of a DICOMDIR")
            case .filesNotFound: NSLocalizedString("No image of %@ was imported: none of the files it lists was found in its folder.", comment: "%@ is the path of a DICOMDIR")
            }
            return String(format: format, (refusal.dicomdir as NSString).abbreviatingWithTildeInPath)
        }
        ImportFeedback.process.alertIncompleteImport(lines.joined(separator: "\n\n") + (refusals.count > lines.count ? "\n\n…" : ""))
    }

    /// One action of a drop that is not a file to import.
    private func dispatch(_ action: DroppedAction, into database: DicomDatabase?) {
        switch action.item {
        case .wadoManifest:
            DroppedFilesImport.downloadWADOManifest(URL(fileURLWithPath: action.path))
        case .wadoURLList:
            DroppedFilesImport.startDownload(ofList: action.path)
        case .archive:
            browser.archiveImport.expandIntoIncomingFolder(action.path, of: database)
        case .dicomdir, .file, .folder, .ignore:
            break
        }
    }

    /// The sheet's "Add", or files chosen in Finder: a `.sql` file opens that
    /// database and the rest is imported, except the plugin bundles of either
    /// API, which are answered for the plugin installation to install a
    /// version 1 plugin or refuse a former one with its reason. `inBackground`
    /// reads what the files are on a thread of the Activity list.
    func addOrOpen(_ paths: [String], inBackground: Bool) -> [String] {
        if openDatabaseFile(paths) { return [] }

        let plugins = paths.filter {
            ["isixplugin", "horosplugin", "osirixplugin"].contains(($0 as NSString).pathExtension.lowercased())
        }
        let files = paths.filter { !plugins.contains($0) }
        if inBackground { addInBackground(files) } else { add(files) }
        return plugins
    }

    /// Opens the database of a `.sql` file given alone, chosen or dropped on
    /// the study list; false when `paths` are anything else. A file that is no
    /// database is refused with an alert, before a database is made beside it
    /// and shown in the place of this one, and one that cannot be opened leaves
    /// the database shown.
    func openDatabaseFile(_ paths: [String]) -> Bool {
        guard paths.count == 1, let path = paths.first, (path as NSString).pathExtension.lowercased() == "sql" else { return false }
        guard Self.isDatabaseIndex(path) else {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Cannot Open Database", comment: ""),
                                            message: NSLocalizedString("This file is not a IsiX DICOM Viewer database. It has not been imported or modified.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return true
        }
        guard ForeignDatabaseChoice.confirmOpening(path: path) else { return true }
        SandboxFileAccess.remember(URL(fileURLWithPath: path))
        if let database = DicomDatabase(atPath: path) { browser.database = database }
        return true
    }

    /// Whether the file is the index of a database, in a folder of any name. An
    /// index that is open may be locked by a write, and one with a journal is
    /// whole again only once it is opened: neither can be judged from outside.
    private static func isDatabaseIndex(_ path: String) -> Bool {
        if HorosIsDatabaseFile(path) { return true }
        return (path as NSString).lastPathComponent == DatabaseLocation.indexFileName
            && (DicomDatabase.existingDatabase(atPath: path) != nil || FileManager.default.fileExists(atPath: path + "-journal"))
    }

    /// The open panel of "Import Files".
    func chooseFilesAndFolders(_ sender: Any?) {
        let panel = NSOpenPanel()
        browser.window?.makeKeyAndOrderFront(sender)
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.begin { [browser] result in
            guard result == .OK else { return }
            browser.addChosenFiles(panel.urls.map { $0.path }, inBackground: true)
        }
    }

    // MARK: WADO

    /// Downloads the images of a WADO XML manifest (as Weasis writes them).
    /// Called on the XML-RPC connection threads too: it reads the manifest and
    /// hands the download to a thread of its own.
    /// Answers whether the manifest gave anything to download.
    @discardableResult
    nonisolated static func downloadWADOManifest(_ url: URL?) -> Bool {
        let manifest = WADOXML()
        manifest.parseURL(url)
        let urls = manifest.getWADOUrls().compactMap { $0 as? URL }
        ActivityThread.startListed(name: NSLocalizedString("WADO Retrieve...", comment: ""), configure: { thread in
            thread.status = url?.lastPathComponent
        }) {
            WADODownload().WADODownload(urls)
        }
        return !urls.isEmpty
    }

    /// A thread that downloads the URLs of a `.dcmURLs` list, then deletes the
    /// list if all of them arrived.
    private static func startDownload(ofList list: String) {
        ActivityThread.startListed(name: NSLocalizedString("WADO Retrieve...", comment: ""), configure: { thread in
            thread.status = (list as NSString).lastPathComponent
        }) {
            autoreleasepool { download(list: list) }
        }
    }

    nonisolated private static func download(list: String) {
        let text = try? NSString(contentsOfFile: list, usedEncoding: nil)
        let addresses = DownloadURLList(text: text as String?)
        for line in addresses.refused { NSLog("asyncWADODownload: %@ is not a URL; it is skipped", line) }
        let download = WADODownload()
        if !addresses.urls.isEmpty { download.WADODownload(addresses.urls) }
        // The download tells what did not arrive. The list is what it is asked
        // for again with.
        if addresses.isSpent(arrived: download.manifest?.isComplete == true) {
            try? FileManager.default.removeItem(atPath: list)
        } else if addresses.isEmpty {
            ImportFeedback.process.alertIncompleteImport(String(format: NSLocalizedString("The list %@ could not be read, or has no address to download. The file was kept.", comment: "%@ is the name of a .dcmURLs file, a list of addresses of images"),
                                                                (list as NSString).lastPathComponent))
        } else if !addresses.refused.isEmpty {
            ImportFeedback.process.alertIncompleteImport(String(format: NSLocalizedString("Lines of the list %@ that are not addresses and were skipped: %ld. The file was kept.", comment: "%@ is the name of a .dcmURLs file, a list of addresses of images, and %ld the number of lines; the first of them follow"),
                                                                (list as NSString).lastPathComponent, addresses.refused.count)
                + "\n\n" + ImportFeedback.firstLines(of: addresses.refused, separator: "\n"))
        }
    }

    // MARK: URLs

    /// A URL import, waited for on the calling thread, which must not be the
    /// main thread: the UI and AppleScript use importURLs(_:completion:), so
    /// that neither blocks the event loop. A URLImportOperation waits for the
    /// downloads, follows cancellation, decides by content where each payload
    /// goes, publishes it to the import folder of the database the browser
    /// shows, imports a DICOM object before answering, and composes the result.
    nonisolated static func importURLsWaiting(_ urls: [URL], shownBy browser: BrowserController) -> (files: [Any], report: String?) {
        if Thread.isMainThread {
            return ([], "Use asynchronous URL import on the main thread.")
        }
        let database = DispatchQueue.main.sync { ImportDestinationChoice.database(shown: browser.database) }
        guard let database else {
            return ([], NSLocalizedString("No database is open", comment: ""))
        }
        let result = URLImportOperation(urls: urls, database: database).run()
        return (result.files, result.report)
    }

    /// Imports URLs on a thread of the Activity list into the database shown
    /// now, which a switch during the import does not change, and calls
    /// `completion` on the main thread with the files, the report and whether
    /// it succeeded. The thread, or nil without a database.
    func importURLs(_ urls: [URL], completion: @escaping ([Any]?, String?, Bool) -> Void) -> Thread? {
        guard let database = ImportDestinationChoice.database(shown: browser.database) else { return nil }
        let passesShown = ImportDestinationChoice.passes(browser.database, into: database)
        let job = URLImportJob(operation: URLImportOperation(urls: urls, database: database)) { [browser] files, report, succeeded in
            completion(files, report, succeeded)
            if passesShown && succeeded { ImportDestinationChoice.tell(database, in: browser) }
        }
        var started: Thread?
        ActivityThread.startListed(name: NSLocalizedString("Import URLs", comment: ""), configure: { started = $0 }) {
            job.run()
        }
        return started
    }

    /// The "Add URL" sheet, with the last URL given.
    func showURLSheet() {
        browser.horos_urlString?.stringValue = preferences[ApplicationPreferences.lastURL] ?? ""
        if let sheet = browser.horos_urlWindow {
            browser.window?.beginSheet(sheet, completionHandler: nil)
        }
    }

    /// The "Add URL" sheet's buttons: tag 1 imports the URL.
    func endURLSheet(_ sender: Any?) {
        let tag = (sender as? NSView)?.tag ?? (sender as? NSMenuItem)?.tag ?? 0
        let url = NSURL(string: browser.horos_urlString?.stringValue ?? "")
        if tag == 1 && url == nil {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("URL Error", comment: ""), message: NSLocalizedString("Invalid URL.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }
        browser.horos_urlWindow?.orderOutAndEndSheet(returnCode: NSApplication.ModalResponse(rawValue: tag))
        if tag == 1, let url {
            preferences.set(browser.horos_urlString?.stringValue, for: ApplicationPreferences.lastURL)
            _ = importURLs([url as URL]) { _, report, succeeded in
                if !succeeded {
                    _ = HorosAlertPanel.runCritical(title: NSLocalizedString("URL Error", comment: ""),
                                                    message: report ?? NSLocalizedString("Nothing was downloaded.", comment: ""),
                                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                }
            }
        }
    }

    // MARK: Copying into the database

    /// Imports files into the database, copied into its data folder or linked
    /// where they are, as the "Copy files" preference (or `options`) says;
    /// `COPYDATABASEMODE` may ask. False when the user cancelled. A shared
    /// database always gets copies, which it sends to its server as it does
    /// those of an archive, and it tells when the server does not take them.
    /// `completion` runs on the thread of the import, once it ended or was cut
    /// short; not when nothing was imported. `given` are the files and folders
    /// the user gave, where `paths` are: a sandboxed build keeps the access to
    /// those whose files are linked, which are read again after the application
    /// is opened again. The files copied need only the access of this run.
    /// `into` is the database, the one shown when nil, unless that is a disc being browsed.
    @discardableResult
    func importFiles(_ paths: [String], options: [AnyHashable: Any], given: [String] = [], into target: DicomDatabase? = nil,
                     completion: (@Sendable () -> Void)? = nil) -> Bool {
        guard let database = target ?? ImportDestinationChoice.database(shown: browser.database), !paths.isEmpty else { return true }
        var copyEnabled = preferences[DatabasePreferences.copyToDatabase]
        var mode = preferences[DatabasePreferences.copyToDatabaseMode]
        if let value = options["COPYDATABASE"] as? NSNumber { copyEnabled = value.boolValue }
        if let value = options["COPYDATABASEMODE"] as? NSNumber { mode = value.intValue }
        let options = ImportDestinationChoice.passes(browser.database, into: database)
            ? options.merging(ImportDestinationChoice.optionsPastTheShown) { $1 } : options

        let dataDirectory = database.dataDirPath() ?? ""
        let outside = DatabaseCopyRule.filesOutside(dataDirectory: dataDirectory, in: paths)
        let first = paths.first ?? ""

        var copyFiles: Bool
        switch DatabaseCopyRule.decision(copyEnabled: copyEnabled, mode: mode, hasFilesOutside: !outside.isEmpty, firstPath: first, isShared: !database.isLocal(),
                                         isOnCD: { path in NSLog("%@", path); return ArchiveImport.isOnCD(path) }) {
        case .copy:
            copyFiles = true
            if mode == DatabaseCopyRule.notMainDrive { NSLog("not the main drive!") }
        case .link:
            copyFiles = false
        case .askUser:
            switch HorosAlertPanel.runInformational(title: NSLocalizedString("IsiX DICOM Viewer Database", comment: ""),
                                                    message: NSLocalizedString("Should I copy these files in IsiX DICOM Viewer Database folder, or only copy links to these files?", comment: ""),
                                                    defaultButton: NSLocalizedString("Copy Files", comment: ""),
                                                    alternateButton: NSLocalizedString("Cancel", comment: ""),
                                                    otherButton: NSLocalizedString("Copy Links", comment: "")) {
            case HorosAlertPanel.defaultResponse:
                copyFiles = true
            case HorosAlertPanel.otherResponse:
                copyFiles = false
            case HorosAlertPanel.alternateResponse:
                return false
            default:
                copyFiles = true
            }
        }

        let mountedVolume = (options["mountedVolume"] as? NSNumber)?.boolValue ?? false
        if copyFiles {
            FileManager.default.confirmNoIndexDirectory(atPath: database.dataDirPath())
            if (options["async"] as? NSNumber)?.boolValue == true {
                startImportThread(database: database, files: paths, copy: true, mountedVolume: mountedVolume, options: options,
                                  linked: [], name: mountedVolume ? NSLocalizedString("Copying and indexing files from CD/DVD...", comment: "")
                                                                      : NSLocalizedString("Copying and indexing files...", comment: ""), completion: completion)
            } else {
                // A caller that does not ask for `async` may delete its files on
                // return: the copy ends here. What is in the data folder already stays.
                importJob(database: database, files: outside, copy: true, mountedVolume: mountedVolume, options: options).run()
                completion?()
            }
        } else {
            startImportThread(database: database, files: paths, copy: false, mountedVolume: mountedVolume, options: options,
                              linked: DatabaseCopyRule.origins(given, ofLinked: outside),
                              name: mountedVolume ? NSLocalizedString("Indexing files from CD/DVD...", comment: "")
                                                  : NSLocalizedString("Indexing files...", comment: ""), completion: completion)
        }
        return true
    }

    /// The import, on a thread of the Activity list: it copies (or not) and
    /// indexes on a private-queue context of its own. The access to `linked`,
    /// what was given to be read where it is, is kept there too: a bookmark
    /// takes half a millisecond.
    private func startImportThread(database: DicomDatabase, files: [String], copy: Bool, mountedVolume: Bool,
                                   options: [AnyHashable: Any], linked: [String], name: String, completion: (@Sendable () -> Void)?) {
        let job = importJob(database: database, files: files, copy: copy, mountedVolume: mountedVolume, options: options)
        let status = BrowserObjC.singularPlural(files.count, NSLocalizedString("file", comment: ""), NSLocalizedString("files", comment: ""))
        ActivityThread.startUnlisted(name: name, configure: { thread in
            thread.status = status
            thread.supportsCancel = true
        }) { listInActivity in
            listInActivity()
            if !linked.isEmpty { SandboxFileAccess.remember(linked.map { URL(fileURLWithPath: $0) }) }
            job.run()
            completion?()
        }
    }

    private func importJob(database: DicomDatabase, files: [String], copy: Bool, mountedVolume: Bool, options: [AnyHashable: Any]) -> MediaImportJob {
        var parameters: [AnyHashable: Any] = ["filesInput": files, "copyFiles": NSNumber(value: copy), "mountedVolume": NSNumber(value: mountedVolume)]
        parameters.merge(options) { _, given in given }
        return MediaImportJob(database: database, request: MediaImportRequest(options: parameters), ingest: DatabaseIngest.process)
    }
}
