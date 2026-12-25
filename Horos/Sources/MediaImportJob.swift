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
import IsiXPreferences
import Synchronization

// The files of a folder or a medium copied into the database folder (or read
// where they are) and indexed. The copying runs on the calling thread, five
// seconds of it at a time; each batch goes to a lane of its own and is indexed
// through the single entry, on a private-queue context, while the next one is
// copied. Cancelling stops the copying; what is already copied is indexed. An
// import that took less than it was given says so in the log, and in an alert
// when a file failed.
//
// Quitting is the exception: it cancels every thread, those of the batches
// too, and waits for them only so long. A batch of copies is therefore written
// down in the database folder before it is indexed (`CopiedFilesJournal`) and
// struck out once it is: what quitting, or anything else that ends the
// process, leaves copied and not indexed is indexed at the next launch.

/// How an import ended.
struct MediaImportOutcome: Sendable {
    /// The import was cancelled or the index could not be committed.
    let stopped: Bool
    /// The files that could not be copied, and those refused as damaged.
    var lostFiles = 0
}

/// What the import read of the browser before it began, so that a choice the
/// user makes during a long import does not move the files of the one under way.
private struct MediaImportDestination: Sendable {
    /// The browser, to select the first study; nil when none is to be selected.
    var browser: BrowserController?
    /// The album the browser shows, when it shows the database of the import.
    var album: NSManagedObjectID?
    /// The name of that album.
    var albumName: String?
}

/// The destination, read on the main thread as soon as the import starts. The
/// import does not wait for it: its caller may hold anything, a context's queue
/// included. The first batch does, on a thread that holds nothing, and not for
/// long: the main thread may be waiting for the import, or be quitting, and the
/// files then go in with no album and no selection.
private final class MediaImportDestinationReading: @unchecked Sendable {
    private let read = DispatchSemaphore(value: 0)
    /// Written before `read` is signalled, and read after it.
    private var destination = MediaImportDestination()
    /// The batches run one at a time, so that they share this without a lock.
    private var patience: TimeInterval = 5

    /// `needed` false asks nothing of the main thread: the destination is empty.
    init(needed: Bool, _ reading: @escaping @MainActor @Sendable () -> MediaImportDestination) {
        let finish: @MainActor @Sendable () -> Void = { [self] in
            destination = reading()
            read.signal()
        }
        if !needed {
            read.signal()
        } else if Thread.isMainThread {
            MainActor.assumeIsolated(finish)
        } else {
            onMainRunLoop(finish)
        }
    }

    /// Waits for the reading, which may have ended long ago. Never on the main thread.
    func value() -> MediaImportDestination {
        if read.wait(timeout: .now() + patience) == .timedOut {
            patience = 0
            NSLog("(copyFilesThread): the main thread did not say what the browser shows; importing with no album or selection")
            return MediaImportDestination()
        }
        read.signal()
        return destination
    }
}

/// One batch of copied files.
private struct MediaImportBatch: Sendable {
    let files: [String]
    /// The file each copy came from: copies have a name of the database's own.
    let sources: [String: String]
    /// Where the batch is written down until it is indexed; nil for files
    /// indexed where they are, which the database folder does not hold.
    let recorded: CopiedFilesJournal.Entry?
}

/// What the copying thread and the indexing share.
private final class MediaImportTally: Sendable {
    struct Counts {
        var copied = 0
        var indexed = 0
        var indexingFailed = false
        /// The damaged files, which the validation before importing or the
        /// indexing refused, as the user gave them.
        var refusedSources: [String] = []
        var studySelected = false
    }

    let counts = Mutex(Counts())
}

/// Indexes the batches of an import. Runs on threads of the Activity list, one
/// at a time, none of them the import's: cancelling the copy leaves them alone.
///
/// `@unchecked Sendable`: `DicomDatabase` is not Sendable, and a conformance
/// would have to be in the file of the class. The reference never changes, and
/// its contexts are entered on their own queues.
private struct MediaImportIndexer: @unchecked Sendable {
    let database: DicomDatabase
    let request: MediaImportRequest
    let ingest: DatabaseIngest
    let tally: MediaImportTally
    let destination: MediaImportDestinationReading

    /// The import waits for its batches, so each is part of it for the gate: a
    /// batch of files already copied is not refused because quitting has begun.
    func index(_ batch: MediaImportBatch) {
        ingest.asPartOfAdmittedImport {
            if let exception = HorosObjCException.caught({ indexRaising(batch) }) {
                tally.counts.withLock { $0.indexingFailed = true }
                DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase copyFilesThread:]_block_invoke")
            }
        }
    }

    private func indexRaising(_ batch: MediaImportBatch) {
        let thread = Thread.current

        // The files the validation refuses are left out, and only
        // those: the rest of the batch is indexed.
        var acceptedFiles = batch.files

        // Quitting has begun: the batch stays written down and the next
        // launch indexes it. Begun now, its indexing would be cancelled part
        // way, and would read files while the process exits.
        if batch.recorded != nil, IncomingImportGate.shared.isStopped {
            NSLog("(copyFilesThread): quitting; %lu copied file(s) are left for the next launch to index", UInt(batch.files.count))
            return
        }

        #if !OSIRIX_LIGHT
        thread.status = NSLocalizedString("Validating the files...", comment: "")
        if MediaScanRules.validatesBeforeIndexing(preference: ingest.processGraph.preferences[DatabasePreferences.validateFilesBeforeImporting],
                                                  mountedVolume: request.mountedVolume) { // mountedVolume : it's too slow to test the files now from a CD
            // A missing delimiter can make the preflight decoder reject the
            // entire dataset. Let the indexer attempt its stricter recovery
            // (including full frame decoding) before disposing of that input.
            let refused = (DicomDatabase.filesRefused(byValidation: batch.files) ?? []).compactMap { $0 as? String }
                .filter { !DICOMTriageFile(path: $0).hasRepairableOpenJPEG }
            if !refused.isEmpty {
                let refusedSet = NSSet(array: refused)
                acceptedFiles = batch.files.filter { !refusedSet.contains($0) }

                tally.counts.withLock { counts in
                    counts.refusedSources += refused.map { batch.sources[$0] ?? $0 }
                }

                if request.copyFiles {
                    for f in refused {
                        try? FileManager.default.removeItem(atPath: f)
                    }
                }
            }
        }
        #endif

        guard !acceptedFiles.isEmpty else {
            strikeOut(batch, ran: true)
            return
        }

        thread.status = NSLocalizedString("Indexing the files...", comment: "")

        // Before the indexing, which can raise: they are in the database folder.
        tally.counts.withLock { $0.copied += acceptedFiles.count }

        let shown = destination.value()
        var ran = false
        let refusals = ImportRefusals(considered: acceptedFiles.count, sources: batch.sources)
        let indexed = ingest.indexOnOwnContext(acceptedFiles, preset: request.preset, of: database, refusals: refusals) { worker, objectIDs in
            ran = true
            if let album = shown.album {
                add(objectIDs, toAlbum: album, named: shown.albumName, in: worker)
            }
        } ?? []
        tally.counts.withLock { $0.refusedSources += refusals.damagedFiles }
        strikeOut(batch, ran: ran)
        guard ran else {
            tally.counts.withLock { $0.indexingFailed = true }
            return
        }

        let selecting = tally.counts.withLock { counts in
            counts.indexed += indexed.count
            let first = !indexed.isEmpty && !counts.studySelected
            if first { counts.studySelected = true }
            return first
        }

        if selecting, let browser = shown.browser, let image = indexed.first as? NSManagedObjectID {
            onMainRunLoop { browser.selectStudy(withObjectID: image) }
        }
    }

    /// Strikes the batch out of what the next launch indexes, once its
    /// indexing ran to the end on this thread. One that raised does not come
    /// here, and one that quitting cancelled stopped before some of its files:
    /// both stay written down.
    private func strikeOut(_ batch: MediaImportBatch, ran: Bool) {
        guard let recorded = batch.recorded else { return }
        if CopiedFilesJournal.isIndexed(ran: ran, cancelled: Thread.current.isCancelled) {
            ingest.copiedFilesJournal(of: database)?.clear(recorded)
        } else {
            NSLog("(copyFilesThread): the indexing of %lu copied file(s) was cut short; the next launch indexes what is left",
                  UInt(batch.files.count))
        }
    }

    /// Adds the studies of the images to the album, on the queue of `worker`;
    /// not to a smart one, which shows what its filter finds.
    private func add(_ objectIDs: [Any]?, toAlbum albumID: NSManagedObjectID, named name: String?, in worker: DicomDatabase) {
        let studies = Set((worker.objects(withIDs: objectIDs) ?? []).compactMap { ($0 as? DicomImage)?.series?.study })
        guard worker.isLocal() else {
            // A shared database tells its server, whose index takes the place of
            // this one, and its album, at the next update. One may have come since
            // the import began, where the identifier read then is of no album: the
            // album goes by its name.
            guard let name, let album = CoreDataAlbumStore(database: worker).sharedAlbum(named: name, creating: false) else { return }
            let held = Set((album.studies ?? []).compactMap { $0 as? DicomStudy })
            let missing = Array(studies.subtracting(held))
            guard !missing.isEmpty else { return }
            worker.addStudies(missing, to: album)
            _ = worker.save()
            return
        }
        guard let album = worker.object(withID: albumID) as? NSManagedObject else { return }
        if AlbumStudies.add(Array(studies), to: album) {
            _ = worker.save()
        }
    }
}

/// One import of files. Run on a thread of its own, or on that of a scan; the
/// thread's name, status, progress and cancellation are the import's.
///
/// `@unchecked Sendable`, as `MediaImportIndexer`: only the reference to the
/// database goes to the thread that runs it.
struct MediaImportJob: @unchecked Sendable {
    let database: DicomDatabase
    let request: MediaImportRequest
    let ingest: DatabaseIngest
    /// The damaged files the scan of the medium left out of the request, for
    /// the one notice at the end; none when the user was told already.
    var damagedOnMedium: [String] = []

    /// Quitting refuses it or cancels it, and waits for its batches too.
    @discardableResult
    func run() -> MediaImportOutcome {
        ingest.whileAdmitted { importing() } ?? MediaImportOutcome(stopped: true)
    }

    private func importing() -> MediaImportOutcome {
        autoreleasepool {
            // What was taken and what became a row. A medium pulled out mid-import
            // leaves the files it managed to copy in the database folder; whether any
            // of them were indexed was not written down anywhere, so the two counts
            // are kept and reported together at the end.
            let tally = MediaImportTally()
            let indexer = MediaImportIndexer(database: database, request: request, ingest: ingest, tally: tally,
                                             destination: destinationReading())
            let lane = IngestBatchLane<MediaImportBatch> { batch in
                await ActivityThread.runWithoutCancel(name: NSLocalizedString("Adding files...", comment: "")) {
                    indexer.index(batch)
                }
            }

            let copyFiles = request.copyFiles
            let mountedVolume = request.mountedVolume
            let journal = copyFiles ? ingest.copiedFilesJournal(of: database) : nil
            let presetName = request.preset.name
            var failedCopies = 0
            var firstFailure: String?
            var deliveredBatches = 0
            // The files of a medium read where they are that did not open.
            let unread = ImportRefusals(considered: request.files.count)
            let filesInput = request.orderedFiles // sorting the array should make the data access faster on optical media
            // One import, however many batches: what they refuse adds up.
            let pass = UUID()
            if !filesInput.isEmpty { database.importFeedbackLog.importBegins(pass) }
            defer { database.importFeedbackLog.importEnds(pass) }
            // The headers being imported, to know which .img files come with one.
            var inputHeaders = Set<String>()
            for path in filesInput where ((path as NSString).pathExtension as NSString).lowercased == "hdr" {
                inputHeaders.insert((path as NSString).lowercased)
            }

            var i = 0
            while i < filesInput.count {
                if Thread.current.isCancelled { break }

                let stop: Bool = autoreleasepool {
                    var stopped = false
                    // Kept out of what an exception ends: the files copied before
                    // it are in the database folder, and are indexed all the same.
                    var copiedFiles: [String] = []
                    var sourceOfCopy: [String: String] = [:]
                    let firstOfPass = i
                    if let exception = HorosObjCException.caught({
                        var lastGUIUpdate: TimeInterval = 0
                        let twentySeconds = Date.timeIntervalSinceReferenceDate + 5 // actually fiveSeconds

                        while i < filesInput.count && twentySeconds > Date.timeIntervalSinceReferenceDate {
                            if Thread.current.isCancelled { break }

                            if Date.timeIntervalSinceReferenceDate - lastGUIUpdate > 1 {
                                lastGUIUpdate = Date.timeIntervalSinceReferenceDate

                                Thread.current.status = DicomDatabaseObjC.localizedCount(filesInput.count - i, NSLocalizedString("file left", comment: ""), NSLocalizedString("files left", comment: ""))
                                Thread.current.progress = CGFloat(Float(i) / Float(filesInput.count))
                            }

                            let srcPath = filesInput[i]

                            if copyFiles {
                                // An image whose header is imported too is copied with it, under
                                // the header's new name: copied on its own, under a number of its
                                // own, neither file could be read.
                                if let imageHeader = HeaderImagePair.headerPath(forImage: srcPath), inputHeaders.contains((imageHeader as NSString).lowercased) {
                                    i += 1
                                    continue
                                }

                                let fileExtension = DataFileExtension.forImportedFile(pathExtension: (srcPath as NSString).pathExtension, isDICOM: false)

                                // Without a place for this file there is none for the next
                                // ones: the disk of the database is gone, or may not be
                                // written. The copy ends here, and says how much is left.
                                var dstPath: String?
                                let refusal = HorosObjCException.caught { dstPath = database.uniquePathForNewDataFile(withExtension: fileExtension) }
                                guard dstPath != nil else {
                                    failedCopies += filesInput.count - i
                                    if firstFailure == nil {
                                        firstFailure = refusal?.reason ?? NSLocalizedString("The file could not be copied.", comment: "")
                                    }
                                    NSLog("(copyFilesThread): no place in the database folder for a new file: %@", firstFailure ?? "")
                                    stopped = true
                                    break
                                }

                                if let exception = HorosObjCException.caught({
                                    HorosObjCException.synchronized(BrowserController.horos_oneCopyAtATimeLock()) {
                                        var copyError: NSError? = nil
                                        let copySucceeded = DicomDatabaseCopyFileForPublication(srcPath, dstPath ?? "", mountedVolume, &copyError)
                                        if !copySucceeded {
                                            failedCopies += 1
                                            if firstFailure == nil {
                                                firstFailure = copyError?.localizedDescription ?? NSLocalizedString("The file could not be copied.", comment: "")
                                            }
                                        }
                                        let pairedImage = copySucceeded ? HeaderImagePair.imagePath(forHeader: srcPath) : nil
                                        if let pairedImage, DicomDatabaseCopyFileForPublication(pairedImage, HeaderImagePair.imagePath(besideStoredHeader: dstPath ?? ""),
                                                                                                mountedVolume, &copyError) == false {
                                            failedCopies += 1
                                            if firstFailure == nil {
                                                firstFailure = copyError?.localizedDescription ?? NSLocalizedString("The file could not be copied.", comment: "")
                                            }
                                        }
                                        if copySucceeded, var copied = dstPath {
                                            if fileExtension != "dcm" {
                                                if DicomFile.isDICOMFile(copied) {
                                                    let newPathExtension = ((copied as NSString).deletingPathExtension as NSString).appendingPathExtension("dcm")
                                                    if let newPathExtension, (try? FileManager.default.moveItem(atPath: copied, toPath: newPathExtension)) != nil {
                                                        copied = newPathExtension
                                                    }
                                                }
                                            }
                                            dstPath = copied
                                            // Only its name identifies a file that is not DICOM: the
                                            // number it has now joined photos of different patients.
                                            if (copied as NSString).pathExtension != "dcm" {
                                                ImportedFileNames.remember(ImportedFileOrigin(path: srcPath, importedBy: pass.uuidString), forPath: copied)
                                            }

                                            copiedFiles.append(copied)
                                            sourceOfCopy[copied] = srcPath
                                        }
                                    }
                                }) {
                                    DicomDatabaseObjC.log(exception, stack: false, "-[DicomDatabase copyFilesThread:]")
                                }
                            } else {
                                if FileManager.default.fileExists(atPath: srcPath) {
                                    if mountedVolume {
                                        if let exception = HorosObjCException.caught({
                                            // Keep a recoverable input in the batch when
                                            // the medium's cache warm-up rejects its header.
                                            // A movie has none, and reading it would decode it.
                                            if DicomFile.isMovieFile(srcPath) || DicomFile(srcPath) != nil || DICOMTriageFile(path: srcPath).hasRepairableOpenJPEG {
                                                copiedFiles.append(srcPath)
                                            } else {
                                                unread.refuse(srcPath)
                                            }
                                        }) {
                                            unread.refuse(srcPath)
                                            DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase copyFilesThread:]")
                                        }
                                    } else {
                                        if ingest.processGraph.preferences[DatabasePreferences.validateFilesBeforeImporting] { // mountedVolume : it's too slow to test the files now from a CD
                                            // Pre-load for faster validating
                                            _ = NSData(contentsOfFile: srcPath)
                                        }
                                        copiedFiles.append(srcPath)
                                    }
                                } else if mountedVolume {
                                    unread.refuse(srcPath)
                                }
                            }

                            if Thread.current.isCancelled {
                                break
                            }
                            i += 1
                        }
                    }) {
                        DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase copyFilesThread:]")
                        // The next pass begins with the file that raised. One that
                        // raises again there is left out: no file is tried for ever.
                        if i == firstOfPass {
                            failedCopies += 1
                            if firstFailure == nil { firstFailure = exception.reason }
                            i += 1
                        }
                    }

                    if !copiedFiles.isEmpty {
                        deliveredBatches += 1
                        // Written down before anything can cut the import
                        // short between the copy and the index.
                        let recorded = journal?.record(copiedFiles, preset: presetName)
                        lane.deliver(MediaImportBatch(files: copiedFiles, sources: sourceOfCopy, recorded: recorded))
                    }

                    return stopped || Thread.current.isCancelled
                }
                if stop { break }
            }

            // The lane indexes files that are already in the database folder; it does
            // not touch the medium. Cancelling it threw that away: pulling a disc
            // out cancels the scan thread, which cancels this one, and the batch
            // holding the files copied so far was cancelled before it could run.
            // Measured on a disc of 1200 instances pulled out one second in: 373 files
            // copied, 0 indexed, and 373 files left in the database folder that no row
            // pointed at. Cancelling stops the copying; what is already copied is
            // indexed, so a cut-short import is a smaller import and not a hidden one.
            if deliveredBatches != 0 {
                Thread.current.status = NSLocalizedString("Waiting for subtasks to complete...", comment: "")
            }
            lane.finishAndWait()
            let counts = tally.counts.withLock { $0 }

            // An import that took less than it was given says so, whether the shortfall
            // was in the copying or in the indexing, or it was stopped. Both counts
            // matter: files copied into the database folder and never indexed are
            // invisible to the browser and to every clean-up that works from the database.
            if Thread.current.isCancelled || ImportShortfall.copyIsIncomplete(failedCopies: failedCopies, copied: counts.copied, indexed: counts.indexed) {
                NSLog("%@", ImportShortfall.copyLogLine(offered: filesInput.count, copied: counts.copied, indexed: counts.indexed,
                                                        failedCopies: failedCopies, firstFailure: firstFailure))
            }

            // Damaged files, refused by the validation before importing or by the
            // indexing: how many, and the first of them, so that the user knows
            // which are missing. Their number is not the difference between the
            // files copied and the images indexed: a multiframe file has many.
            if unread.count != 0 { NSLog("(copyFilesThread): %@", unread.summary) }
            let damaged = unread.damagedFiles + counts.refusedSources
            let refusedSources = damagedOnMedium + damaged
            if !refusedSources.isEmpty {
                NSLog("(copyFilesThread): %lu damaged file(s) refused: %@", UInt(refusedSources.count), refusedSources)
            }

            Self.alertShortfall(failedCopies: failedCopies, firstFailure: firstFailure, refusedSources: refusedSources, ingest: ingest)

            if counts.indexingFailed {
                ImportFeedback(processGraph: ingest.processGraph).alertIncompleteImport(
                    NSLocalizedString("The database index could not be saved. Check disk space and write access. Keep the original files.", comment: ""))
                return MediaImportOutcome(stopped: true)
            }

            if MediaScanRules.ejectsAfterImport(asked: request.ejectCDDVD, copied: copyFiles, failedCopies: failedCopies + damaged.count,
                                                ejectPreference: ingest.processGraph.preferences[DatabasePreferences.ejectsMedia]),
               let first = filesInput.first {
                _ = NSWorkspace.shared.unmountAndEjectDevice(atPath: first)
            }

            return MediaImportOutcome(stopped: Thread.current.isCancelled, lostFiles: failedCopies + damaged.count)
        }
    }

    /// Says what an import did not take, when it left something out.
    static func alertShortfall(failedCopies: Int, firstFailure: String?, refusedSources: [String], ingest: DatabaseIngest) {
        if let message = ImportShortfall.alertMessage(
            failedCopies: failedCopies, firstFailure: firstFailure, refusedFiles: refusedSources,
            copyFailed: NSLocalizedString("%lu file(s) could not be copied and were not indexed. Source files were preserved.\n\n%@\n\nFor OneDrive or another cloud provider, make the files available offline and retry. Also check access permissions and free disk space.", comment: ""),
            oneRefused: NSLocalizedString("1 file was not imported: it is damaged or could not be read.", comment: "Import incomplete alert, followed by the file"),
            manyRefused: NSLocalizedString("%lu files were not imported: they are damaged or could not be read.", comment: "Import incomplete alert, followed by the first of the files")) {
            ImportFeedback(processGraph: ingest.processGraph).alertIncompleteImport(message)
        }
    }

    /// Reads what the import needs of the browser.
    private func destinationReading() -> MediaImportDestinationReading {
        let job = self
        return MediaImportDestinationReading(needed: request.usesBrowser) {
            let browser = job.ingest.browser
            let main = job.database.isMainDatabase() ? job.database : job.database.mainDatabase as? DicomDatabase
            let showsIt = job.request.addToAlbum && browser?.database === main
            return MediaImportDestination(browser: job.request.selectStudy ? browser : nil,
                                          album: showsIt ? browser?.currentAlbumID(main) : nil,
                                          albumName: showsIt ? browser?.selectedAlbumName : nil)
        }
    }
}

/// The dictionary of -copyFilesThread: is the part plugins know.
@objc(MediaCopy) @implementation extension DicomDatabase {

    func copyFilesThread(_ dict: [AnyHashable: Any]!) {
        MediaImportJob(database: self, request: MediaImportRequest(options: dict ?? [:]), ingest: DatabaseIngest.process).run()
    }
}
