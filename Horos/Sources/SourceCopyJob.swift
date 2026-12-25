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
import IsiXDatabase
import IsiXContracts
import IsiXDICOMNetwork
import IsiXPreferences

/// Where the server of a shared database is asked to send images on: an
/// address, a port, an AE title and a transfer syntax.
struct ForwardTarget: Sendable, Equatable {
    var address: String?
    var port = 0
    var aeTitle: String?
    var transferSyntax = 0

    /// Without an address, a port and an AE title the other IsiX would send
    /// the images nowhere.
    var isComplete: Bool {
        !(address ?? "").isEmpty && port != 0 && !(aeTitle ?? "").isEmpty
    }
}

/// `-integerValue` of a number or a text, 0 otherwise.
private func integerValue(_ value: Any?) -> Int {
    if let number = value as? NSNumber { return number.intValue }
    if let text = value as? String { return (text as NSString).integerValue }
    return 0
}

/// A message of a copy with its count of files: `format` takes N2LocalizedDecimal(count) and "file" or "files".
private func status(_ format: String, files count: Int) -> String {
    String(format: format, NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal),
           count == 1 ? NSLocalizedString("file", comment: "") : NSLocalizedString("files", comment: ""))
}

/// The images dropped on a source of the Sources list, copied there on a
/// thread of their own that the Activity window lists: into another local
/// database, uploaded to a shared database, fetched from a shared database, or
/// sent on by a shared database's server to another one. A DICOM node is handed
/// to the send window instead, for the images of a shared database too: sent
/// by its server, which answers nothing about it, those a node refused or that
/// the server could not reach looked sent.
///
/// The main thread reads what the copy needs into this value; the thread uses
/// the databases only through private-queue databases it makes of them, and
/// indexes what it copies through the single entry, as a source copy.
struct SourceCopyJob: Sendable {
    /// The destination of the copy, as the main thread read it.
    struct Destination: Sendable {
        var location: String?
        var port: UInt
        var name: String?
        /// Where a shared database receives, as far as its entry says; its
        /// server completes it.
        var target: ForwardTarget
    }

    /// The databases of the copy. `@unchecked Sendable`: the thread asks each
    /// only for a private-queue database of itself, its read-only flag, the
    /// cache of a shared database's files and the requests to its server.
    private struct Databases: @unchecked Sendable {
        let source: DicomDatabase?
        /// The destination's database, made on the main thread when it is local.
        let target: DicomDatabase?
    }

    let route: SourceListRules.CopyRoute
    let imageIDs: [NSManagedObjectID]?
    let destination: Destination
    private let databases: Databases
    private let ingest: DatabaseIngest
    /// Told, on the main run loop, once a copy to a local database ended:
    /// whether every image of it arrived.
    private var ended: (@MainActor @Sendable (_ isWhole: Bool) -> Void)?

    // MARK: Starting a copy

    private static func kind(of destination: DataNodeIdentifier?) -> SourceListRules.CopyDestination? {
        if destination is LocalDatabaseNodeIdentifier { return .localDatabase }
        if destination is RemoteDatabaseNodeIdentifier { return .sharedDatabase }
        if destination is DicomNodeIdentifier { return .dicomNode }
        return nil
    }

    /// Where a shared database's server is asked to send to, from what the
    /// destination, another shared database, says of itself: its address, and
    /// the port and AE title its entry stores.
    static func forwardTarget(of destination: DataNodeIdentifier?) -> ForwardTarget {
        var target = ForwardTarget()
        if let destination = destination as? RemoteDatabaseNodeIdentifier {
            var address: NSString?
            _ = RemoteDatabaseNodeIdentifier.location(destination.location, port: destination.port, toAddress: &address, port: nil)
            target.address = address as String?
            target.port = integerValue(destination.dictionary?["port"])
            target.aeTitle = destination.dictionary?["AETitle"] as? String
        }
        return target
    }

    /// The place of the node of a drop among the destinations of the send window;
    /// nil once the user has read that it is not one of them. The window would
    /// open on the destination of the last send, and the images go there.
    @MainActor
    private static func sendDestination(of node: DataNodeIdentifier) -> Int? {
        let servers = DICOMNodeService.dicomNodes(sendOnly: true, queryRetrieveOnly: false).map(\.propertyList)
        if let node = node as? DicomNodeIdentifier {
            // One Bonjour found has the name of its service as AE title.
            let hosts = node.entered ? [] : DICOMNodeService.hosts(ofServiceNamed: node.aetitle ?? "")
            if let index = node.index(among: servers, alsoAt: hosts) { return index }
        }
        let message = String(format: NSLocalizedString("%@ is not one of the destinations of a DICOM send, and nothing was sent. In Settings > Locations, check that it is listed with its address and port, and that Send is on for it.", comment: "Images dropped on a DICOM node of the Sources list; its name"),
                             node.description ?? node.location ?? "")
        HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Send", comment: ""), message: message, defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        return nil
    }

    /// Copies `images`, all of `database`, which the browser may not show, to
    /// `destination`; false without images, or when there is no way to. `ended`
    /// is told how a copy from one local database to another went.
    @MainActor
    static func initiate(images: [Any], of database: DicomDatabase?, to destination: DataNodeIdentifier?, from browser: BrowserController,
                         preferences: any PreferenceStore, ended: (@MainActor @Sendable (_ isWhole: Bool) -> Void)? = nil) -> Bool {
        guard !images.isEmpty, let destination,
              let route = SourceListRules.copyRoute(fromLocalDatabase: database?.isLocal() == true, to: kind(of: destination)) else {
            return false
        }
        var target: DicomDatabase?
        switch route {
        case .toNode:
            // The send window opens on this node, and shows what it refuses.
            // It reads the files as it opens: those of a shared database are
            // downloaded first, behind a window that can be cancelled, or the
            // application would answer nothing until the last of them came.
            guard sendDestination(of: destination) != nil else { return true }
            var images = images
            if database?.isLocal() != true {
                let downloaded = SelectionDownload.run(images, from: ShownDatabaseFiles(database: database), sender: browser)
                SelectionDownload.tellMissing(downloaded.missing.count)
                images = downloaded.images
                guard !images.isEmpty else { return true }
            }
            // Asked again: a node Bonjour found may have gone during the download.
            guard let index = sendDestination(of: destination) else { return true }
            preferences.set(index, for: NetworkPreferences.lastSendServer)
            browser.selectServer(images)
            return true
        case .localToLocal:
            // The destination's main database is made on the main thread.
            target = DicomDatabase(atPath: destination.location)
        case .sharedToLocal:
            _ = DicomDatabase(atPath: destination.location)
        case .localToShared, .sharedToShared:
            break
        }
        var job = SourceCopyJob(route: route,
                                imageIDs: images.compactMap { ($0 as? NSManagedObject)?.objectID },
                                destination: Destination(location: destination.location, port: destination.port,
                                                         name: destination.description, target: forwardTarget(of: destination)),
                                databases: Databases(source: database, target: target),
                                ingest: DatabaseIngest.process)
        job.ended = ended
        ActivityThread.startListed(name: job.activityName) { [job] in job.run() }
        return true
    }

    private var activityName: String {
        switch route {
        case .localToLocal, .sharedToLocal: return NSLocalizedString("Copying images...", comment: "")
        case .localToShared: return NSLocalizedString("Sending images...", comment: "")
        case .sharedToShared, .toNode: return NSLocalizedString("Initiating image transfer...", comment: "")
        }
    }

    // MARK: The copy

    /// Runs the copy on the current thread, which shows its progress.
    func run() {
        autoreleasepool {
            switch route {
            case .localToLocal: copyToLocalDatabase()
            case .localToShared: uploadToSharedDatabase()
            case .sharedToLocal: fetchFromSharedDatabase()
            case .sharedToShared: forwardFromSharedDatabase()
            case .toNode: break
            }
        }
    }

    /// The images of `database` with the IDs of the copy, read on its queue.
    private func images(in database: DicomDatabase?) -> [DicomImage] {
        (database?.objects(withIDs: imageIDs) ?? []).compactMap { $0 as? DicomImage }
    }

    /// Each image whose file is not one of an image before it, with its file.
    private func distinctFiles(of images: [DicomImage]) -> [(image: DicomImage, path: String?)] {
        var seen = Set<String?>()
        return images.compactMap { image in
            let path = image.completePath()
            return seen.insert(path).inserted ? (image, path) : nil
        }
    }

    private func copyToLocalDatabase() {
        var failures = 0
        defer {
            reportFailures(failures)
            let isWhole = failures == 0 && !Thread.current.isCancelled
            if let ended { onMainRunLoop { ended(isWhole) } }
        }
        guard imageIDs != nil, let target = databases.target else {
            failures = max(1, imageIDs?.count ?? 0)
            NSLog("******* copyImagesToLocalBrowserSource : the images or the destination are missing")
            return
        }
        let raised = HorosObjCException.caught {
            let thread = Thread.current
            let source = databases.source

            // The paths are read on a private-queue context of the source, on
            // its queue; only the paths leave it.
            var sourcePaths: [String] = []
            // Those of them that are the header of an Analyze or NIfTI pair.
            var headers = Set<String>()
            var sourceDataFolder: String?
            if let reader = source?.privateQueueIndependentDatabase() as? DicomDatabase {
                reader.performBlockAndWait {
                    let rows = images(in: reader)
                    let files = distinctFiles(of: rows)
                    sourceDataFolder = reader.dataDirPath()
                    sourcePaths = files.compactMap { $0.path }
                    headers = Set(files.compactMap { file in
                        file.path.flatMap { HeaderImagePair.isHeader($0, fileType: file.image.fileType()) ? $0 : nil }
                    })
                    failures += max(0, (imageIDs?.count ?? 0) - rows.count) + files.count - sourcePaths.count
                }
            } else {
                failures += imageIDs?.count ?? 0
                return
            }

            thread.status = NSLocalizedString("Opening database...", comment: "")
            // The copies are indexed on a private-queue context of the destination, on its queue.
            let destination = target.privateQueueIndependentDatabase() as? DicomDatabase

            thread.status = status(NSLocalizedString("Copying %@ %@...", comment: ""), files: sourcePaths.count)
            let copied = copiesAwaitingIndex(in: destination)
            var nextIndexing = Date.timeIntervalSinceReferenceDate + 5
            var nextStatus = Date.timeIntervalSinceReferenceDate + 1

            for (index, sourcePath) in sourcePaths.enumerated() {
                thread.progress = CGFloat(Double(index) / Double(sourcePaths.count))
                ActivityProgressCount.set(done: index, total: sourcePaths.count, on: thread)
                if thread.isCancelled { break }

                if let copyPath = destination?.uniquePathForNewDataFile(withExtension: "dcm"), !copyPath.isEmpty {
                    HorosObjCException.synchronized(BrowserController.horos_oneCopyAtATimeLock()) {
                        do {
                            // A file that is not DICOM takes the extension of its
                            // source, and it is under that name that it is indexed.
                            var kept = copyPath
                            let isHeader = headers.contains(sourcePath)
                            if isHeader {
                                // Read only with its voxels beside it, under the same name.
                                kept = (copyPath as NSString).deletingPathExtension + ".hdr"
                                try DatabaseFileCopy.copyPair(header: sourcePath, image: HeaderImagePair.imagePath(forHeader: sourcePath), to: kept,
                                                              beside: HeaderImagePair.imagePath(besideStoredHeader: kept),
                                                              readOnly: source?.isReadOnly == true)
                            } else {
                                try DatabaseFileCopy.copy(sourcePath, to: copyPath, readOnly: source?.isReadOnly == true)
                            }
                            if isHeader || !DicomFile.isDICOMFile(copyPath) {
                                let renamed = ((copyPath as NSString).deletingPathExtension as NSString)
                                    .appendingPathExtension((sourcePath as NSString).pathExtension)
                                if !isHeader, let renamed, (try? FileManager.default.moveItem(atPath: copyPath, toPath: renamed)) != nil {
                                    kept = renamed
                                }
                                // What a stored file is called is written in it, and came
                                // with it. One the source only links to has its own name.
                                if !DatabaseCopyRule.isManagedFile(sourcePath, in: sourceDataFolder) {
                                    ImportedFileNames.remember(ImportedFileOrigin(inPlace: sourcePath), forPath: kept)
                                }
                            }
                            copied.add(kept)
                        } catch {
                            failures += 1
                        }
                    }
                } else {
                    failures += 1
                }

                if nextIndexing < Date.timeIntervalSinceReferenceDate {
                    thread.status = status(NSLocalizedString("Indexing %@ %@...", comment: ""), files: copied.count)
                    failures += indexCopies(copied, preset: .sourceCopyBatch, in: destination)
                    nextIndexing = Date.timeIntervalSinceReferenceDate + 5
                }
                if nextStatus < Date.timeIntervalSinceReferenceDate {
                    thread.status = status(NSLocalizedString("Copying %@ %@...", comment: ""), files: sourcePaths.count - index)
                    nextStatus = Date.timeIntervalSinceReferenceDate + 1
                }
            }

            thread.status = status(NSLocalizedString("Indexing %@ %@...", comment: ""), files: copied.count)
            thread.progress = -1
            failures += indexCopies(copied, preset: .sourceCopy, in: destination)
        }
        if let raised {
            failures += 1
            BrowserObjC.log(raised, "-[BrowserController(SourcesCopy) copyImagesToLocalBrowserSource:]")
        }
    }

    private func reportFailures(_ count: Int) {
        ImportFeedback(processGraph: ingest.processGraph).alertFilesNotCopied(count)
    }

    /// The copies put in the data folder of `database` and not indexed yet.
    /// Each is written down in its folder as soon as its copy ended: a copy
    /// indexes only now and then, or only at its end, and quitting, a
    /// cancellation or a crash in between left its files there with no row
    /// for good. What stays written down is indexed at the next launch, as
    /// the last batch of a copy is, under the data folder as the database
    /// names it, so that the rows keep the files by their number as the
    /// copy's own indexing does.
    private func copiesAwaitingIndex(in database: DicomDatabase?) -> CopiedFilesAwaitingIndex {
        CopiedFilesAwaitingIndex(journal: database.flatMap { ingest.copiedFilesJournal(of: $0) },
                                 preset: IngestPreset.sourceCopy.name)
    }

    /// Indexes the copies through the single entry, on the queue of the
    /// destination's private-queue database, and strikes them out of what the
    /// next launch indexes once the indexing ran to its end. One that raised
    /// does not come back here, and one that was cancelled stopped before
    /// some of its files: both stay written down. Returns how many of the
    /// files were not indexed, those the index refused included.
    private func indexCopies(_ copied: CopiedFilesAwaitingIndex, preset: IngestPreset, in database: DicomDatabase?) -> Int {
        copied.writeDown()
        guard let database else { return copied.count }
        // Quitting has begun: begun now, the indexing would be cancelled part
        // way, and would read files while the process exits.
        if copied.isWrittenDown, IncomingImportGate.shared.isStopped {
            NSLog("(source copy): quitting; %lu copied file(s) are left for the next launch to index", UInt(copied.count))
            copied.settle(ran: false, cancelled: false)
            return 0
        }
        let paths = copied.files
        let pass = UUID()
        if !paths.isEmpty { database.importFeedbackLog.importBegins(pass) }
        defer { database.importFeedbackLog.importEnds(pass) }
        var ran = false
        let refusals = ImportRefusals(considered: paths.count)
        database.performBlockAndWait {
            guard ingest.indexReturningIDs(paths, preset: preset, in: database, refusals: refusals).objectIDs != nil else { return }
            ran = true
        }
        copied.settle(ran: ran, cancelled: Thread.current.isCancelled)
        return ran ? refusals.count : paths.count
    }

    /// Tells the person what was not sent to the destination, whose name
    /// `format` takes before `values`, from the main run loop: the copy ends
    /// without waiting for the answer. Nothing is said once it was cancelled.
    private func tellNotSent(_ format: String, _ values: CVarArg...) {
        guard !Thread.current.isCancelled else { return }
        tell(String(format: format, arguments: [(destination.name ?? destination.location ?? "") as NSString] + values))
    }

    private func tell(_ message: String) {
        onMainRunLoop {
            _ = HorosAlertPanel.run(title: NSLocalizedString("Network Error", comment: ""), message: message,
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    private func uploadToSharedDatabase() {
        // The files to send, and those of them that did not arrive.
        var total = 0, failures = 0
        defer {
            if failures > 0 {
                tellNotSent(NSLocalizedString("Files that arrived at %@: %ld of %ld. Keep the originals, check the connection with the other computer and send them again.", comment: "After a copy to a shared database that did not take every file: the name of that database, how many files arrived and how many were to be sent"),
                            total - failures, total)
            }
        }
        let thread = Thread.current
        // The source's images are read on a private-queue context, on its
        // queue, for as long as they are used.
        let reader = databases.source?.privateQueueIndependentDatabase() as? DicomDatabase
        N2ManagedObjectContextPerformAndWait(reader?.managedObjectContext) {
            let rows = images(in: reader), files = distinctFiles(of: rows)
            // One that is not there does not keep the others from going.
            let paths = files.compactMap { $0.path }.filter { FileManager.default.fileExists(atPath: $0) }
            total = files.count + max(0, (imageIDs?.count ?? 0) - rows.count)
            failures = total - paths.count
            guard !paths.isEmpty else { return }
            thread.status = NSLocalizedString("Opening database...", comment: "")
            if let raised = HorosObjCException.caught({
                let server = RemoteDicomDatabase.database(forLocation: destination.location, port: destination.port,
                                                          name: destination.name, update: false)
                thread.status = status(NSLocalizedString("Sending %@ %@...", comment: ""), files: paths.count)
                let missing = server?.upload(filesAt: paths, imageObjects: nil, generatedByOsiriX: false)
                failures += missing ?? paths.count
            }) {
                thread.status = NSLocalizedString("Error: destination is unavailable", comment: "")
                failures = total
                BrowserObjC.log(raised, stack: true, "-[BrowserController(SourcesCopy) copyImagesToRemoteBrowserSource:]")
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }

    private func fetchFromSharedDatabase() {
        var failures = 0
        defer { reportFailures(failures) }
        let thread = Thread.current
        let server = databases.source as? RemoteDicomDatabase
        let reader = server?.privateQueueIndependentDatabase() as? DicomDatabase
        N2ManagedObjectContextPerformAndWait(reader?.managedObjectContext) {
            let rows = images(in: reader)
            failures += max(0, (imageIDs?.count ?? 0) - rows.count)
            let fetched = distinctFiles(of: rows).map { $0.image }
            thread.status = NSLocalizedString("Opening database...", comment: "")

            // Indexed on a private-queue context of the destination, on its queue.
            let local = DicomDatabase(atPath: destination.location, name: destination.name)?
                .privateQueueIndependentDatabase() as? DicomDatabase

            thread.status = status(NSLocalizedString("Fetching %@ %@...", comment: ""), files: fetched.count)
            let copied = copiesAwaitingIndex(in: local)
            for (index, image) in fetched.enumerated() {
                if let raised = HorosObjCException.caught({
                    guard let cached = server?.cacheData(for: image, maxFiles: 0) else {
                        failures += 1
                        return
                    }
                    let isHeader = HeaderImagePair.isHeader(cached, fileType: image.fileType())
                    let ext = isHeader ? "hdr" : DicomFile.isDICOMFile(cached) ? "dcm" : (cached as NSString).pathExtension
                    guard let copyPath = local?.uniquePathForNewDataFile(withExtension: ext), !copyPath.isEmpty else {
                        failures += 1
                        return
                    }
                    do {
                        if isHeader, let server {
                            let voxels = fetchVoxels(beside: cached, of: image, from: server)
                            try DatabaseFileCopy.copyPair(header: cached, image: voxels, to: copyPath,
                                                          beside: HeaderImagePair.imagePath(besideStoredHeader: copyPath), readOnly: false)
                            if let voxels { _ = unlink(voxels) }
                        } else {
                            try DatabaseFileCopy.copy(cached, to: copyPath, readOnly: false)
                        }
                        copied.add(copyPath)
                        // What was fetched goes. The file of an object made here is the one its sending
                        // reads, which may not have ended, and the one this computer shows.
                        if server?.isSentFromHere(image) != true { _ = unlink(cached) }
                    } catch {
                        failures += 1
                    }
                }) {
                    failures += 1
                    BrowserObjC.log(raised, stack: true, "-[BrowserController(SourcesCopy) copyRemoteImagesToLocalBrowserSource:]")
                }
                thread.progress = CGFloat(Double(index) / Double(fetched.count))
                if thread.isCancelled { break }
            }

            thread.status = NSLocalizedString("Indexing files...", comment: "")
            thread.progress = -1
            failures += indexCopies(copied, preset: .sourceCopy, in: local)
        }
    }

    /// The voxels of an Analyze or NIfTI image of a shared database, whose
    /// index has the header alone, fetched beside the header `cached` here. The
    /// server finds them by the header's number; nil when it does not give them,
    /// as those of a file it only links to.
    private func fetchVoxels(beside cached: String, of image: DicomImage, from server: RemoteDicomDatabase) -> String? {
        let voxels = HeaderImagePair.imagePath(besideStoredHeader: cached)
        if FileManager.default.fileExists(atPath: voxels) { return voxels }
        guard let header = server.serverPath(of: image) else { return nil }
        return server.downloadRemotePaths([HeaderImagePair.imagePath(besideStoredHeader: header)], toLocalPaths: [voxels]) ? voxels : nil
    }

    private func forwardFromSharedDatabase() {
        let thread = Thread.current
        let server = databases.source as? RemoteDicomDatabase
        let reader = server?.privateQueueIndependentDatabase() as? DicomDatabase
        N2ManagedObjectContextPerformAndWait(reader?.managedObjectContext) {
            let forwarded = distinctFiles(of: images(in: reader)).map { $0.image }
            var target = destination.target
            // A shared database says itself where its node receives.
            if target.aeTitle == nil || target.port == 0 || target.transferSyntax == 0 {
                thread.status = NSLocalizedString("Fetching destination information...", comment: "")
                var info: [String: Any]?
                if let raised = HorosObjCException.caught({
                    info = RemoteDicomDatabase.database(forLocation: destination.location, port: destination.port,
                                                        name: destination.name, update: false)?
                        .fetchDicomDestinationInfo() as? [String: Any]
                }) {
                    thread.status = NSLocalizedString("Error: destination is unavailable", comment: "")
                    BrowserObjC.log(raised, stack: true, "-[BrowserController(SourcesCopy) copyRemoteImagesToRemoteBrowserSource:]")
                    Thread.sleep(forTimeInterval: 1)
                }
                if let aeTitle = info?["AETitle"] { target.aeTitle = aeTitle as? String }
                if let port = info?["Port"] { target.port = integerValue(port) }
                if let syntax = info?["TransferSyntax"] { target.transferSyntax = integerValue(syntax) }
            }

            guard target.isComplete else {
                thread.status = NSLocalizedString("Error: destination is unavailable", comment: "")
                tellNotSent(NSLocalizedString("Nothing was sent to %@: its address, port or AE title is not known. Check that the other computer is on and shares its database, then try again.", comment: "Images of a shared database that its server cannot be asked to send to another shared database, whose name is given"))
                return
            }
            thread.status = NSLocalizedString("Sending SCU request...", comment: "")
            var isAsked: Bool? = false
            if let raised = HorosObjCException.caught({
                isAsked = server?.requestStoreSCU(forwarded, toDestinationAETitle: target.aeTitle, address: target.address, port: target.port,
                                                  transferSyntax: Int32(truncatingIfNeeded: target.transferSyntax))
            }) {
                BrowserObjC.log(raised, stack: true, "-[BrowserController(SourcesCopy) copyRemoteImagesToRemoteBrowserSource:]")
            }
            if isAsked == true {
                // Its server says nothing of how the sending goes: the row in
                // Activity says who sends for as long as it takes to read it.
                thread.status = NSLocalizedString("Handed over: the computer that shares the database sends these files", comment: "Status in Activity, once the server of a shared database was asked to send images to another shared database")
                Thread.sleep(forTimeInterval: 3)
            } else if isAsked == false {
                tellNotSent(NSLocalizedString("Nothing was sent to %@: the computer that shares the database did not answer. Check the connection and try again.", comment: "Images of a shared database that its server was asked to send to another shared database, whose name is given"))
            }
        }
    }

}

extension ImportFeedback {
    /// A copy into a database, between sources or of the files it only linked
    /// to, that `count` files did not get to the end of. Nothing is said of none.
    func alertFilesNotCopied(_ count: Int) {
        guard count > 0 else { return }
        alertIncompleteImport(String(format: NSLocalizedString("%lu file(s) could not be copied or indexed. Keep the originals and check access permissions and free disk space.", comment: ""), UInt(count)))
    }
}

// MARK: Routing by hand

extension SourceCopyJob {

    /// Tries the filter of every routing rule of the preferences on the images
    /// of one study of `database`, and says which one has a syntax error.
    @MainActor
    static func checkRoutingFilters(of database: DicomDatabase?, preferences: any PreferenceStore,
                                    predicate: (String?) -> NSPredicate?) {
#if !OSIRIX_LIGHT
        guard preferences[NetworkPreferences.autoroutingActivated] else { return }
        let rules = RoutingRule.rules(fromPropertyList: preferences.object(forKey: RoutingRule.preferenceKey))
        guard let context = database?.managedObjectContext else { return }

        N2ManagedObjectContextPerformAndWait(context) {
            // A study to try the filters on.
            let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
            request.predicate = NSPredicate(value: true)
            request.fetchLimit = 1
            guard let study = (try? context.fetch(request))?.first as? DicomStudy else { return }
            let images = (study.images() as NSSet?)?.allObjects ?? []

            for rule in rules {
                if let exception = HorosObjCException.caught({
                    guard rule.filterType == 0 else { return }
                    // Tried on the first study; no predicate is an invalid argument there too.
                    guard let filter = predicate(rule.filter) else {
                        NSException(name: .invalidArgumentException, reason: "-[NSArray filteredArrayUsingPredicate:]: predicate cannot be nil",
                                    userInfo: nil).raise()
                        return
                    }
                    _ = images.filter { filter.evaluate(with: $0) }
                }) {
                    let message = String(format: NSLocalizedString("Syntax error in this routing filter: %@\r\r%@\r\r%@", comment: ""),
                                         rule[RoutingRule.Key.name]?.text ?? "(null)", rule[RoutingRule.Key.filter]?.text ?? "(null)",
                                         exception.description)
                    _ = HorosAlertPanel.run(title: NSLocalizedString("Routing Filter Error", comment: ""), message: message,
                                            defaultButton: nil, alternateButton: nil, otherButton: nil)
                    BrowserObjC.log(exception, stack: true, "-[BrowserController testAutorouting]")
                }
            }
        }
#endif
    }

    /// Sends `images` of `database` through the rule a menu item or a cell
    /// carries, although it is off, or through every activated rule of the
    /// preferences when none: the contextual menu of the database window. Says
    /// so when an image was not queued.
    @MainActor
    static func route(_ images: [Any], through representedRule: Any?, in database: DicomDatabase?) {
        guard let database else { return }
        let images = images.compactMap { $0 as? DicomImage }
        let rule: RoutingRule?
        if let representedRule {
            NSLog(" Autorouting trigger: %d image(s) sent through one rule by hand, from the database window", Int32(images.count))
            rule = RoutingRule(propertyList: representedRule)
            guard rule != nil else { return }
        } else {
            NSLog(" Autorouting trigger: %d image(s) sent through every rule by hand, from the database window", Int32(images.count))
            rule = nil
        }
        let outcomes = DatabaseRouting.process.applyByHand(rule, to: images, in: database)
        guard let notice = notice(of: outcomes, images: Set(images.map(\.objectID)).count) else { return }
        HorosAlertPanel.runInformational(title: NSLocalizedString("Routing", comment: "Panel in preferences window"), message: notice,
                                         defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    /// What the rules did with `images` images, a line each; nil when all of
    /// them were queued for sending.
    private static func notice(of outcomes: [RoutingSelection.Outcome], images: Int) -> String? {
        guard RoutingSelection.Outcome.takenCount(outcomes) < images else { return nil }
        guard !outcomes.isEmpty else {
            return NSLocalizedString("Nothing was sent: no routing rule is activated.", comment: "Routing by hand, through all the rules")
        }
        func number(_ count: Int) -> String { NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal) }
        return outcomes.map { outcome in
            let name = outcome.rule[RoutingRule.Key.name]?.text ?? ""
            switch outcome.refusal {
            case nil:
                return String(format: NSLocalizedString("Rule \"%@\": %@ of %@ images were queued for sending. The others do not match the rule, or the destination already has them.", comment: "Routing by hand: name of the rule, and two numbers of images"),
                              name, number(outcome.taken.count), number(images))
            case .noMatch:
                return String(format: NSLocalizedString("Rule \"%@\": nothing was sent, because no selected image matches the rule.", comment: "Routing by hand: name of the rule"), name)
            case .filterError(let reason):
                return String(format: NSLocalizedString("Rule \"%@\": nothing was sent, because the filter of the rule has an error: %@", comment: "Routing by hand: name of the rule, and the error"), name, reason)
            case .alreadyThere:
                return String(format: NSLocalizedString("Rule \"%@\": no selected image was sent, because the destination already has those that match the rule.", comment: "Routing by hand: name of the rule"), name)
            case .failed(let reason):
                return String(format: NSLocalizedString("Rule \"%@\": nothing was sent, because the rule could not be applied: %@", comment: "Routing by hand: name of the rule, and the error"), name, reason)
            case .waits(let date):
                return String(format: NSLocalizedString("Rule \"%@\": nothing was sent yet. The rule has a schedule and will be applied to the selected images at this time: %@", comment: "Routing by hand: name of the rule, and a date and time"),
                              name, DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short))
            case .unreadableWindow:
                return String(format: NSLocalizedString("Rule \"%@\": nothing was sent, because the times of its schedule cannot be read. Set them again in the Routing preferences.", comment: "Routing by hand: name of the rule"), name)
            case .notLocal:
                return String(format: NSLocalizedString("Rule \"%@\": nothing was sent, because the selected images are not in a local database.", comment: "Routing by hand: name of the rule"), name)
            }
        }.joined(separator: "\n\n")
    }
}
