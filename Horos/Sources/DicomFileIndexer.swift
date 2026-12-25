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
import IsiXDICOMFile
import IsiXPreferences

// The indexer of a database: DicomFileIndexer reads each file (DicomFile) into
// a dictionary of its attributes, in chunks of 20000, refuses and disposes of
// what it cannot read, and hands the dictionaries to the database's
// -addFilesDescribedInDictionaries:, which comes back to the indexer to find or
// make the study, the series and the image of each, save the context, and post
// what was added: at once, or after the save of a context that defers its saves.
// The categories of DicomDatabase at the end of this file keep the selectors,
// and only forward.
//
// Every message to a dictionary's value is sent as Objective-C sent it: a nil
// value compares as the message to nil answered, and a value is stored by key
// as it was read. The methods run on the queue of the database's context, as
// before; the work of each file is an @try (HorosObjCException.caught), so that
// a file that raises is logged and the next one is read.

/// `[object isEqualToString:string]`: NO for nil, and for an object that is not a string.
private func isEqualString(_ object: Any?, _ string: String?) -> Bool {
    guard let object = object as? NSString, let string else { return false }
    return object.isEqual(to: string)
}

/// `[object length]`: 0 for nil.
private func objcLength(_ object: Any?) -> Int {
    if let string = object as? NSString { return string.length }
    if let data = object as? NSData { return data.length }
    return 0
}

/// `[object count]`: 0 for nil.
private func objcCount(_ object: Any?) -> Int {
    return (object as? NSArray)?.count ?? 0
}

/// `[object intValue]`: 0 for nil.
private func objcIntValue(_ object: Any?) -> Int32 {
    if let number = object as? NSNumber { return number.int32Value }
    if let string = object as? NSString { return string.intValue }
    return 0
}

/// `[array indexOfObject:object]`: NSNotFound for nil.
private func indexOfObject(_ object: Any?, in array: NSArray?) -> Int {
    guard let object, let array else { return NSNotFound }
    return array.index(of: object)
}

/// `[set addObject:object]`, which raised on nil.
private func addObject(_ object: Any?, to set: NSMutableSet) {
    if let object { set.add(object) } else { _ = set.perform(#selector(NSMutableSet.add(_:)), with: nil) }
}

/// Which study owns each referenced SOP Instance. There is no index on the SOP
/// column, so this is one SQL scan; faulting every image instead took minutes per
/// import batch on a database of millions of images.
private func studyUIDs(forSOPInstanceUIDs uids: [String], in context: NSManagedObjectContext?) -> [String: String] {
    var encoded: [Data] = []
    for uid in uids where (uid as NSString).length != 0 {
        guard let data = DicomImage.sopInstanceUIDEncode(uid) else { continue }
        encoded.append(data)
    }
    guard !encoded.isEmpty, let context else { return [:] }

    let request = NSFetchRequest<NSManagedObject>(entityName: "Image")
    request.predicate = SOPInstanceSearch.images(encoded: encoded)
    var images: [NSManagedObject] = []
    do {
        images = try context.fetch(request)
    } catch {
        DicomDatabaseObjC.logError(String(format: "Cloud report SOP lookup failed: %@", error as NSError), "HorosStudyUIDsForSOPInstanceUIDs")
        // Do not trust an in-batch match when the database could not be checked.
        return Dictionary(uids.map { ($0, "") }, uniquingKeysWith: { first, _ in first })
    }

    var owners: [String: String] = [:]
    for case let image as DicomImage in images {
        let sop = image.sopInstanceUID()
        let study = image.value(forKeyPath: "series.study.studyInstanceUID") as? String
        if let sop, !sop.isEmpty {
            CloudReportCatalog.record(studyUID: study ?? "", for: sop, in: &owners)
        }
    }
    return owners
}

/// Whether a described file may be a report from the cloud: what its SOP
/// class, modality, series description and manufacturer say (IsiXDatabase's
/// CloudReportCandidate). Missing metadata must not trigger the full study/SOP scan.
private func incomingLooksLikeCloudReport(_ dict: NSDictionary) -> Bool {
    let sop = dict.object(forKey: "SOPClassUID") as? String
    return CloudReportCandidate.looksLikeReport(isPDFOrStructuredReport: DICOMSOPClass.isPDF(sop) || DICOMSOPClass.isStructuredReport(sop),
                                                modality: dict.object(forKey: "modality") as? String,
                                                seriesDescription: dict.object(forKey: "seriesDescription") as? String,
                                                manufacturer: dict.object(forKey: "manufacturer") as? String)
}

/// Groups a Cloud/PDF report with the study it references. Name alone does not
/// join patients or studies. The file keeps its original Study Instance UID.
private func associateCloudReports(_ dicomFilesArray: NSArray, allStudies: () -> NSArray, _ context: NSManagedObjectContext?) {
    // Study identity only, and only for a batch with a cloud report. Check image
    // ownership in one query for all reports that would change their grouping key.
    CloudReportAssociation.associateReports(inFiles: dicomFilesArray, mayBeReport: incomingLooksLikeCloudReport, existingStudies: {
        allStudies().compactMap { study -> [String: String]? in
            guard let study = study as? DicomStudy else { return nil }
            var entry: [String: String] = [:]
            entry["studyID"] = study.studyInstanceUID
            entry["patientUID"] = study.patientUID
            entry["patientName"] = study.name
            entry["patientID"] = study.patientID
            return entry
        }
    }, studyUIDsForSOPInstanceUIDs: { uids in studyUIDs(forSOPInstanceUIDs: uids, in: context) })
}

/// Adds files to the index of one database, on the queue of its context: the
/// single entry, DatabaseIngest, and the selectors of DicomDatabase come here.
///
/// Not Sendable: it holds the database, whose context is used on its own
/// queue, and runs where its caller runs. What it needs of the rest of the
/// application comes in: the preferences, what it tells the person and where
/// the files it cannot index go.
struct DicomFileIndexer {
    let database: DicomDatabase
    let preferences: UserDefaults
    let feedback: ImportFeedback
    let disposal: ImportDisposal
    var rebuilding = false
    var sourceCopyBatch = false
    /// Of the files being written, by indexDescribedFiles.
    private let interruption = ImportInterruption()
    /// Whether what it adds is offered to the routing rules, as the preset of
    /// the import says. Nil for the selectors of DicomDatabase, which have no
    /// such option: what they return is routed.
    var appliesRoutingRules: Bool?
    /// Where the files it refuses go besides the log, for the import that asks:
    /// it says too what each file is a copy of.
    var importRefusals: ImportRefusals?
    private let serverTakesNamedFiles = RemoteDicomDatabase.NamedFilesAnswer()

    init(database: DicomDatabase, preferences: UserDefaults, feedback: ImportFeedback) {
        self.database = database
        self.preferences = preferences
        self.feedback = feedback
        disposal = ImportDisposal(database: database)
    }

    /// The indexer of `database` with what the process graph gives.
    init(database: DicomDatabase, processGraph: ProcessGraph) {
        self.init(database: database, preferences: processGraph.preferences, feedback: ImportFeedback(processGraph: processGraph))
    }


    // MARK: - Add files

    // A cancelled pass indexes nothing from the chunk it was in, nor from those after
    // it. unindexedPaths, when given, receives those files - what was read under the
    // name it was read from - so that a caller who moved them into the database
    // folder can take them out again.
    func addFiles(atPaths paths: NSArray?, postNotifications: Bool, dicomOnly: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool,
                  importedFiles: Bool, returnArray: Bool, unindexedPaths: NSMutableArray?) -> NSArray? {
        let thread = Thread.current
        var stopped = false
        var failed = false

        database.checkForCorrectContextThread()

        let retArray: NSMutableArray? = returnArray ? NSMutableArray() : nil // This array can be HUGE when rebuild a DB with millions of images

        let errorsDirPath = database.errorsDirPath()
        let dataDirPath = database.dataDirPath()
        let reportsDirPath = database.reportsDirPath()
        let total = paths?.count ?? 0

        thread.enterOperation()
        thread.status = String(format: NSLocalizedString("Scanning %@", comment: ""), DicomDatabaseObjC.localizedFileCount(total))

        let chunkRanges = paths?.splitArrayIntoChunks(ofMinSize: 20000, maxChunks: 0) ?? NSArray()
        var chunkIndex = 0
        while chunkIndex < chunkRanges.count {
            let chunkRange = (chunkRanges.object(at: chunkIndex) as! NSValue).rangeValue
            let endOfPass: Bool = autoreleasepool {
                let deleteFileListener = preferences[DatabasePreferences.deletesListenerFiles]
                let dicomFilesArray = NSMutableArray(capacity: chunkRange.length)

                // A file that cannot be turned into an instance was dropped in silence
                // unless it was already inside the database folder. On a medium that means
                // a study quietly missing images, with nothing to say which.
                let refusals = ImportRefusals(considered: chunkRange.length, sources: importRefusals?.sources ?? [:])
                let recovery = DICOMImportRecovery()

                if let dataDirPath, !FileManager.default.fileExists(atPath: dataDirPath) {
                    try? FileManager.default.createDirectory(atPath: dataDirPath, withIntermediateDirectories: true, attributes: nil)
                }

                if let reportsDirPath, !FileManager.default.fileExists(atPath: reportsDirPath) {
                    try? FileManager.default.createDirectory(atPath: reportsDirPath, withIntermediateDirectories: true, attributes: nil)
                }

                if chunkRange.length == 0 {
                    return true
                }

                var start = Date.timeIntervalSinceReferenceDate

                let end = chunkRange.location + chunkRange.length
                var i = chunkRange.location
                var parsed = ParsedDICOMFiles()
                while i < end {
                    if !parsed.holds(i) { parsed.parse(paths, from: i, to: end) }
                    if Date.timeIntervalSinceReferenceDate - start > 0.5 || i == end - 1 {
                        thread.progress = CGFloat(1.0 * Double(i) / Double(total))
                        ActivityProgressCount.set(done: ImportShortfall.progressDone(index: i, total: total), total: total, on: thread)
                        start = Date.timeIntervalSinceReferenceDate
                    }

                    autoreleasepool {
                        let read = dicomFilesArray.count
                        if let exception = HorosObjCException.caught({
                            self.readFile(paths?.object(at: i) as? String, parsed: parsed.take(i), dicomOnly: dicomOnly, dataDirPath: dataDirPath,
                                          errorsDirPath: errorsDirPath, deleteFileListener: deleteFileListener, refusals: refusals,
                                          recovery: recovery, into: dicomFilesArray)
                        }) {
                            refusals.refuse(paths?.object(at: i) as? String ?? "")
                            DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase addFilesAtPaths:postNotifications:dicomOnly:rereadExistingItems:generatedByOsiriX:importedFiles:returnArray:unindexedPaths:]")
                        }
                        // Nothing to index came out of it, unless the reading was
                        // interrupted: it goes back to be read again.
                        if recovery.interruptedPath == nil, dicomFilesArray.count == read, let path = paths?.object(at: i) as? String {
                            ImportedArchiveTracker.shared.refused([path])
                        }
                    }

                    stopped = thread.isCancelled
                    if recovery.interruptedPath != nil { stopped = true }
                    for operation in OperationQueue.current?.operations ?? [] where operation.isCancelled {
                        stopped = true
                    }
                    if stopped {
                        if let source = recovery.interruptedPath { unindexedPaths?.add(source) }
                        for case let read as NSDictionary in dicomFilesArray {
                            if let original = recovery.cancel(read) {
                                unindexedPaths?.add(original)
                            } else if let readPath = read.object(forKey: "filePath") {
                                unindexedPaths?.add(readPath)
                            }
                        }
                        if let paths {
                            unindexedPaths?.addObjects(from: paths.subarray(with: NSRange(location: i + 1, length: paths.count - (i + 1))))
                        }
                        dicomFilesArray.removeAllObjects()
                        break
                    }
                    i += 1
                }

                if refusals.count != 0 {
                    NSLog("(addFilesAtPaths): %@", refusals.summary)
                    // One batch, or scan, of an import: they add up, and the import
                    // that begins after a quiet while starts anew (ImportFeedbackLog).
                    if refusals.damagedFiles.isEmpty {
                        database.importFeedbackLog.addRefusals(refusals.summary, ofDICOM: false)
                    } else {
                        database.addImportRefusalSummary(refusals.summary)
                    }
                    importRefusals?.include(refusals)
                }

                thread.enterOperationIgnoringLowerLevels()
                thread.status = String(format: NSLocalizedString("Adding %@", comment: ""), DicomDatabaseObjC.localizedFileCount(dicomFilesArray.count))

                let objectIDs: [Any]?
                if rebuilding || sourceCopyBatch {
                    // Keep the rebuild's preservation policy across both phases.
                    // This entry never runs on remote databases.
                    objectIDs = addDescribedFiles(dicomFilesArray as? [Any], postNotifications: postNotifications,
                                                  rereadExistingItems: rereadExistingItems, generatedByOsiriX: generatedByOsiriX,
                                                  importedFiles: importedFiles, returnArray: false)
                } else if returnArray && appliesRoutingRules == false {
                    // The selector below routes what it returns. The scan of a
                    // medium, whose database is never remote, wants the images
                    // back and none of them routed.
                    objectIDs = addDescribedFiles(dicomFilesArray as? [Any], postNotifications: postNotifications,
                                                  rereadExistingItems: rereadExistingItems, generatedByOsiriX: generatedByOsiriX,
                                                  importedFiles: importedFiles, returnArray: true)
                } else {
                    objectIDs = database.addFilesDescribed(inDictionaries: dicomFilesArray as? [Any], postNotifications: postNotifications,
                                                           rereadExistingItems: rereadExistingItems, generatedByOsiriX: generatedByOsiriX,
                                                           importedFiles: importedFiles, returnArray: returnArray)
                }
                failed = (returnArray || rebuilding || sourceCopyBatch) && objectIDs == nil
                    || dicomFilesArray.contains(where: { ($0 as? NSDictionary)?.object(forKey: Self.interruptedKey) != nil })
                for case let fields as NSDictionary in dicomFilesArray where !failed && fields.object(forKey: Self.refusedKey) != nil {
                    importRefusals?.refuse((fields.object(forKey: Self.sourceFileKey) ?? fields.object(forKey: "filePath")) as? String ?? "",
                                           reason: "was read and could not be indexed")
                }
                recovery.finish(in: database, stopped: stopped || failed)

                thread.exitOperation()

                if failed {
                    if let paths {
                        unindexedPaths?.addObjects(from: paths.subarray(with: NSRange(location: chunkRange.location,
                                                                                     length: paths.count - chunkRange.location)))
                    }
                    return true
                }
                if let retArray {
                    retArray.addObjects(from: objectIDs ?? [])
                } else {
                    // Open viewers retain the image records in the UI context.
                    // Only a clean background context may release the chunk.
                    if let context = database.managedObjectContext,
                       context.concurrencyType == .privateQueueConcurrencyType,
                       !context.hasChanges {
                        context.reset()
                    }

                    NSLog("%d / %d", Int32(truncatingIfNeeded: chunkIndex), Int32(truncatingIfNeeded: chunkRanges.count))
                }

                return stopped
            }
            if endOfPass { break }
            chunkIndex += 1
        }

        thread.exitOperation()

        if failed || (rebuilding && stopped) { return nil }
        return rebuilding || sourceCopyBatch ? [] : retArray
    }

    /// Reads one file of -addFilesAtPaths: into `dicomFilesArray`, or refuses it
    /// and disposes of it.
    private func readFile(_ path: String?, parsed: DicomFile?, dicomOnly: Bool, dataDirPath: String?, errorsDirPath: String?, deleteFileListener: Bool,
                          refusals: ImportRefusals, recovery: DICOMImportRecovery, into dicomFilesArray: NSMutableArray) {
        var newFile = path
        var curFile: DicomFile? = parsed
        // Reading a movie decodes it, to count its frames: one this database
        // does not take is refused by its name, whatever its length.
        let refusedMovie = dicomOnly && DicomFile.isMovieFile(newFile)
        // One read where it is, and not in the data folder, has its name and its folder.
        if curFile == nil, let newFile, ImportFormats.isIdentifiedByName((newFile as NSString).pathExtension),
           !DatabaseCopyRule.isManagedFile(newFile, in: dataDirPath) {
            ImportedFileNames.rememberInPlace(newFile)
        }

        if curFile == nil, !refusedMovie, let exception = HorosObjCException.caught({ curFile = DicomFile(newFile) }) {
            DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase addFilesAtPaths:postNotifications:dicomOnly:rereadExistingItems:generatedByOsiriX:importedFiles:returnArray:unindexedPaths:]")
        }

        // An incomplete sequence can also yield an apparently usable header.
        // Never hand a failed repair to the ordinary unreadable-file disposal.
        if !rebuilding, let source = newFile, dataDirPath != nil {
            do {
                curFile = try recovery.read(source, parsed: curFile, database: database)
                if let record = curFile?.dicomElements()?[DICOMImportRecovery.recordKey] as? DICOMImportRecovery.Record {
                    newFile = record.copy
                }
            } catch {
                recovery.refuse(error, source: source)
                // The recovery sums up its own refusals for the window.
                if recovery.interruptedPath == nil { importRefusals?.refuse(unreadable: source, reason: error.localizedDescription) }
                if recovery.interruptedPath == nil, ImportDisposal.readFailure(source) == nil,
                   DatabaseCopyRule.isManagedFile(source, in: dataDirPath),
                   let context = database.managedObjectContext {
                    N2ManagedObjectContextPerformAndWait(context) {
                        _ = DicomDatabaseQuarantineUnindexedImport(context, source, dataDirPath, errorsDirPath)
                    }
                }
                return
            }
        }

        // Bytes after the dataset's Pixel Data that do not parse - zeros,
        // or part of another file written past the image - made the whole
        // file unreadable. Its intact part is written into the
        // database folder and indexed if it reads; a file imported in place
        // is left as it is, the database's own copy is replaced.
        if !rebuilding, curFile == nil, let dataDirPath, let source = newFile, DICOMTrailingDataRepair.intactLength(ofFileAt: source) != nil {
            let intact = database.uniquePathForNewDataFile(withExtension: "dcm")
            let dropped: Int64 = intact.map { DICOMTrailingDataRepair.writeIntactCopy(ofFileAt: source, to: $0) } ?? -1
            if dropped > 0, let intact {
                if let exception = HorosObjCException.caught({ curFile = DicomFile(intact) }) {
                    DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase addFilesAtPaths:postNotifications:dicomOnly:rereadExistingItems:generatedByOsiriX:importedFiles:returnArray:unindexedPaths:]")
                }

                if curFile != nil {
                    NSLog("---- import: %@ has %lld bytes after its Pixel Data that do not parse; imported without them as %@",
                          (source as NSString).lastPathComponent, dropped, (intact as NSString).lastPathComponent)
                    if DatabaseCopyRule.isManagedFile(source, in: dataDirPath) {
                        N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
                            DicomDatabaseRetireImportedFileAfterSave(database.managedObjectContext, source, intact)
                        }
                    }
                    newFile = intact
                } else {
                    try? FileManager.default.removeItem(atPath: intact)
                }
            }
        }

        guard curFile != nil || refusedMovie else {
            if let newFile, let reason = ImportDisposal.readFailure(newFile) {
                refusals.refuse(unreadable: newFile, reason: reason)
                return
            }
            refusals.refuse(newFile ?? "")
            if !rebuilding, let newFile { disposal.disposeOfUnreadable(newFile, dataDirPath: dataDirPath, errorsDirPath: errorsDirPath, deleteFileListener: deleteFileListener) }
            return
        }

        var curDict: NSMutableDictionary? = curFile?.dicomElements()
        // A file the reader understood, refused because this database
        // indexes only DICOM. Saying it could not be read would send
        // someone looking for a fault in a file that has none.
        var refusedByPolicy: String? = nil
        let kind = refusedMovie ? "IMAGE" : curDict?.object(forKey: "fileType") as? String
        if !(kind?.hasPrefix("DICOM") ?? false) {
            refusedByPolicy = refusalOfPairInSharedDatabase(newFile) ?? (dicomOnly
                ? String(format: NSLocalizedString("is %@, and this database indexes only DICOM (see the onlyDICOM preference)", comment: ""),
                         objcLength(kind) != 0 ? kind! : NSLocalizedString("not DICOM", comment: ""))
                : (database as? RemoteDicomDatabase)?.refusalOfNamedFile(newFile, serverTakesNamedFiles))
            if refusedByPolicy != nil { curDict = nil }
        }

        if let curDict {
            // A repaired copy is indexed in place of the file that came.
            if let path, path != newFile { curDict.setObject(path, forKey: Self.sourceFileKey as NSString) }
            dicomFilesArray.add(curDict)
            // What the database will not show of a file it takes is said where the refusals are.
            if !rebuilding, let note = curDict.object(forKey: DicomFile.importNoteKey) as? String {
                let name = ((ImportedFileNames.name(forPath: newFile) ?? newFile ?? "") as NSString).lastPathComponent
                NSLog("---- import: %@ %@", name, note)
                database.addImportRefusalSummary("\(name) \(note)")
            }
        } else {
            if let newFile, let reason = ImportDisposal.readFailure(newFile) {
                refusals.refuse(unreadable: newFile, reason: reason)
                return
            } else if let refusedByPolicy {
                // By the name it arrived with, when the database copied it in under a number of its own.
                refusals.refuse(ImportedFileNames.name(forPath: newFile) ?? newFile ?? "", reason: refusedByPolicy)
            } else {
                refusals.refuse(newFile ?? "")
            }
            if !rebuilding, let newFile { disposal.disposeOfUnreadable(newFile, dataDirPath: dataDirPath, errorsDirPath: errorsDirPath, deleteFileListener: deleteFileListener) }
        }
    }

    /// Why a shared database does not take an Analyze or NIfTI volume in two
    /// files; nil for any other file, and in a local database. A client sends
    /// the file of each row, the header, and the server gives it a number of its
    /// own, so the voxels sent too would not be found beside it.
    private func refusalOfPairInSharedDatabase(_ path: String?) -> String? {
        guard !database.isLocal(), HeaderImagePair.imagePath(forHeader: path) != nil else { return nil }
        return NSLocalizedString("is an image in two files (.hdr and .img), which a shared database cannot keep together: import it on the computer that shares the database",
                                 comment: "Follows the name of a refused file")
    }

    /// The key of the file that came, in the dictionary of its repaired copy.
    static let sourceFileKey = "IsiXSourceFile"

    /// The key, in the dictionary of a multiframe file, that its import was
    /// cancelled before it had all its rows, and that nothing of its batch was kept.
    static let interruptedKey = "IsiXInterruptedImport"

    /// The key, in the dictionary of a file, that no row was made for it.
    static let refusedKey = "IsiXRefusedFile"

    /// No row was made for the described file of these fields: who reads the
    /// files is told, and an archive that brought it, that the database does not
    /// have it.
    private func refuse(_ fields: NSMutableDictionary?) {
        fields?.setObject(true, forKey: Self.refusedKey as NSString)
        if let path = (fields?.object(forKey: Self.sourceFileKey) ?? fields?.object(forKey: "filePath")) as? String {
            ImportedArchiveTracker.shared.refused([path])
        }
    }

    // MARK: - Add files described in dictionaries

    /*
     Keys in (MUTABLE) dictionaries:

     filePath, SOPClassUID, seriesDescription, seriesID, fileType, studyID,
     patientUID, modality, accessionNumber, patientBirthDate, patientSex,
     patientName, patientID, studyNumber, studyDescription,
     referringPhysiciansName, performingPhysiciansName, institutionName, hasDICOM,
     studyDate, date, seriesDICOMUID, seriesNumber, protocolName, numberOfFrames,
     SOPUID* (), imageID* (), sliceLocation, height, width, numberOfSeries,
     numberOfROIs, referencedSOPInstanceUID, commentsAutoFill, seriesComments,
     studyComments, stateText, keyFrames, album
     */

    /// Indexes the described files inside the database's writer gate, then
    /// publishes what they added. Started again over the new index when Rebuild
    /// SQL File replaced the context while the import waited at the gate. While a
    /// complete rebuild has the index out of its place there is none to go to, and
    /// nothing is added: the files stay where the caller keeps those it could not index.
    func addDescribedFiles(_ dicomFilesArray: [Any]?, postNotifications: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool, importedFiles: Bool, returnArray: Bool) -> [Any]? {
        database.checkForCorrectContextThread()

        let files = (dicomFilesArray as NSArray?) ?? NSArray()
        let thread = Thread.current
        thread.status = String(format: NSLocalizedString("Adding %@", comment: ""), DicomDatabaseObjC.localizedFileCount(files.count))

        let added = DicomDatabaseImportBatch(returnArray: returnArray || appliesRoutingRules == true, capacity: files.count)
        var restart = false, objectIDs: [Any]? = nil

        repeat {
            // Started again, the import goes on the queue of the context in place, publishing and answering there.
            N2ManagedObjectContextPerformAndWait(restart ? database.managedObjectContext : nil) { autoreleasepool {
                // Not in a rebuild: until its end no study is in its albums or locked, and the rule would delete those too.
                // Nor through a context of an index a rebuild took away, whose rows are other studies' in the new one.
                if !rebuilding && !database.databaseWriterGate.isRetired(database.managedObjectContext?.persistentStoreCoordinator) {
                    database.cleanForFreeSpace()
                }

                // The context's queue comes first: off the main thread a main-queue
                // context waits for the main thread at every use, and the main
                // thread may be waiting for the gate.
                var raised: NSException? = nil
                var saved = false
                N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
                    let entered = database.managedObjectContext
                    raised = database.databaseWriterGate.withExclusiveWrite {
                        restart = DatabaseRebuildService.contextWasReplaced(of: database, since: entered)
                        guard !restart else { return nil }
                        if database.databaseWriterGate.isRetired(entered?.persistentStoreCoordinator) {
                            NSLog("---- import: %lu file(s) not indexed: the index of the database is being rebuilt", UInt(files.count))
                            return nil
                        }
                        let exception = HorosObjCException.caught {
                            saved = self.indexDescribedFiles(files, into: added, thread: thread, rereadExistingItems: rereadExistingItems, generatedByOsiriX: generatedByOsiriX, importedFiles: importedFiles)
                        }
                        if !saved { entered?.rollback() }
                        return exception
                    }
                }
                if restart { return }
                if let raised { DicomDatabaseObjC.log(raised, stack: true, "-[DicomDatabase addFilesDescribedInDictionaries:postNotifications:rereadExistingItems:generatedByOsiriX:importedFiles:returnArray:]") }
                guard saved else { return }

                // A report the app archived itself - after an edit that may have come from a client of the shared database -
                // is no reason to stop the computer serving it with a modal alert: it is logged.
                if added.rejectedReports != 0 && generatedByOsiriX {
                    NSLog("---- import: %lu report archive(s) written by Horos could not be read back; existing reports were preserved", UInt(added.rejectedReports))
                } else if added.rejectedReports != 0 && !((database.managedObjectContext as? N2ManagedObjectContext)?.defersSaves ?? false) {
                    feedback.alertRejectedReports(added.rejectedReports)
                }

                let publishImportChanges = {
                    self.publish(added, postNotifications: postNotifications, rereadExistingItems: rereadExistingItems,
                                 generatedByOsiriX: generatedByOsiriX, returnArray: returnArray)
                }
                if let importContext = database.managedObjectContext as? N2ManagedObjectContext, importContext.defersSaves {
                    importContext.perform(afterNextSuccessfulSave: publishImportChanges)
                } else {
                    publishImportChanges()
                }
                objectIDs = returnArray ? added.addedImageObjects?.value(forKey: "objectID") as? [Any] : nil
                if rebuilding || sourceCopyBatch { objectIDs = [] }
            } }
        } while restart

        return objectIDs
    }

    /// Finds or makes the study, the series and the images of each described
    /// file, then saves, inside the writer gate: the studies it reads include
    /// those of the import before it. `thread`, the import's, shows the progress.
    private func indexDescribedFiles(_ dicomFilesArray: NSArray, into added: DicomDatabaseImportBatch, thread: Thread, rereadExistingItems: Bool, generatedByOsiriX: Bool, importedFiles: Bool) -> Bool {
        let context = database.managedObjectContext
        // Before the studies are read: a report can take the Study UID of a study already in the database.
        associateCloudReports(dicomFilesArray, allStudies: { (database.objects(forEntity: database.studyEntity()) as NSArray?) ?? NSArray() }, context)

        let studiesArray = studies(describedIn: dicomFilesArray)
        let modifiedStudiesArray = NSMutableArray()

        let defaultDate = DicomDatabaseUndefinedStudyDate()

        var studiesArrayStudyInstanceUID = DicomDatabaseImportStudyUIDs(studiesArray)
        var cursor = DicomDatabaseImportCursor()

        let today = Date()
        let dataDirPath = database.dataDirPath()
        let reportsDirPath = database.reportsDirPath()
        let errorsDirPath = database.errorsDirPath()
        let settings = DicomDatabaseImportSettings(
            combineProjectionSeries: preferences[DatabasePreferences.combineProjectionSeries],
            combineProjectionSeriesMode: preferences[DatabasePreferences.combineProjectionSeriesMode] ? 1 : 0,
            commentsAutoFill: preferences[DatabasePreferences.commentsAutoFill],
            deleteFileListener: preferences[DatabasePreferences.deletesListenerFiles],
            commentField: preferences[DatabasePreferences.commentFieldForAutoFill],
            commentsAutoFillSeriesLevel: preferences[DatabasePreferences.commentsAutoFillSeriesLevel],
            commentsAutoFillStudyLevel: preferences[DatabasePreferences.commentsAutoFillStudyLevel])

        interruption.watch(thread)
        if rebuilding { readFiledRows(of: dicomFilesArray.compactMap { ($0 as? NSDictionary)?.object(forKey: "filePath") as? String }, into: cursor) }

        var start = Date.timeIntervalSinceReferenceDate
        // Add the new files
        for i in 0..<dicomFilesArray.count {
            if Date.timeIntervalSinceReferenceDate - start > 0.5 || i == dicomFilesArray.count - 1 {
                thread.progress = CGFloat(1.0 * Double(i) / Double(dicomFilesArray.count))
                ActivityProgressCount.set(done: ImportShortfall.progressDone(index: i, total: dicomFilesArray.count), total: dicomFilesArray.count, on: thread)
                start = Date.timeIntervalSinceReferenceDate
            }

            autoreleasepool {
                let report = PreparedImportReport()
                let fields = dicomFilesArray.object(at: i) as? NSMutableDictionary
                func index(into batch: DicomDatabaseImportBatch) -> Bool {
                    if let exception = HorosObjCException.caught({
                        self.indexFile(fields, cursor: cursor, added: batch,
                                       studiesArray: studiesArray, studiesArrayStudyInstanceUID: studiesArrayStudyInstanceUID,
                                       modifiedStudiesArray: modifiedStudiesArray, defaultDate: defaultDate, today: today,
                                       dataDirPath: dataDirPath, reportsDirPath: reportsDirPath, errorsDirPath: errorsDirPath,
                                       settings: settings, rereadExistingItems: rereadExistingItems, generatedByOsiriX: generatedByOsiriX,
                                       importedFiles: importedFiles, report: report)
                    }) {
                        DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase addFilesDescribedInDictionaries:postNotifications:rereadExistingItems:generatedByOsiriX:importedFiles:returnArray:]")
                        return false
                    }
                    return true
                }
                if let record = fields?[DICOMImportRecovery.recordKey] as? DICOMImportRecovery.Record {
                    let before = studiesArray.count, modified = modifiedStudiesArray.count
                    let pending = DicomDatabaseImportBatch(returnArray: added.addedImageObjects != nil, capacity: record.frames)
                    if record.indexAtomically(in: database, { index(into: pending) }) {
                        added.include(pending)
                    } else {
                        refuse(fields)
                        while studiesArray.count > before { studiesArray.removeLastObject() }
                        while modifiedStudiesArray.count > modified { modifiedStudiesArray.removeLastObject() }
                        studiesArrayStudyInstanceUID = DicomDatabaseImportStudyUIDs(studiesArray)
                        cursor = DicomDatabaseImportCursor()
                    }
                } else {
                    if !index(into: added) { refuse(fields) }
                }
                // @finally
                if let preparedReportPath = report.path, (preparedReportPath as NSString).length != 0,
                   !preparedReportPath.hasPrefix("http://"), !preparedReportPath.hasPrefix("https://") {
                    try? FileManager.default.removeItem(atPath: preparedReportPath)
                    DicomDatabaseCleanReportExtractionParent(preparedReportPath)
                }
            }
            // A file with some of its frames would look whole. Nothing of the batch
            // is kept, and its files go back as those a cancelled pass has not read.
            if interruption.happened {
                (dicomFilesArray.object(at: i) as? NSMutableDictionary)?.setObject(true, forKey: Self.interruptedKey as NSString)
                NSLog("---- import: cancelled while a multiframe file was indexed; %lu file(s) not indexed", UInt(dicomFilesArray.count))
                return false
            }
        }

        attachReportsOfFormerNames(to: added)
        takeDatesReadAgain(of: added.rereadStudies, defaultDate: defaultDate)

        for case let study as DicomStudy in modifiedStudiesArray {
            // Compute no of images in studies/series
            _ = study.noFiles()
            // Reapply annotations from DICOMSR file
            study.reapplyAnnotationsFromDICOMSR()
        }
        // A rebuild reads the SRs the database had, of which the latest speaks for all.
        if !rebuilding { AnnotationsSRArrivals.take(from: added, in: database) }

        markKeyObjectSelections(of: added)

        thread.status = NSLocalizedString("Synchronizing database...", comment: "")
        thread.progress = -1

        // This is the step the progress panel stops on when an import goes wrong,
        // so a save that fails names its error. One that raises goes on to the
        // caller, which lets the writer gate go first.
        do {
            guard context != nil else { return false }
            try context?.save()
            return true
        } catch {
            let saveError = error as NSError
            // The files are already in the database folder and their rows
            // are not written, so say what state that leaves: they are not
            // lost, and rebuilding the index finds them.
            NSLog("(addFilesDescribedInDictionaries): the database could not be saved: %@; %lu file(s) are in the database folder and not in the index, and rebuilding the database index will bring them in",
                  saveError.localizedDescription, UInt(dicomFilesArray.count))
            thread.status = String(format: NSLocalizedString("The database could not be saved: %@", comment: ""), saveError.localizedDescription)
            return false
        }
    }

    /// The studies of the UIDs these files name, not every study of the
    /// database: a study this batch does not name cannot be one of its files'.
    /// A few hundred UIDs a query, within what SQLite takes in one statement.
    private func studies(describedIn files: NSArray) -> NSMutableArray {
        let found = NSMutableArray()
        guard let context = database.managedObjectContext else { return found }
        var uids = Set<String>()
        for case let file as NSDictionary in files {
            if let uid = file.object(forKey: "studyID") as? String { uids.insert(uid) }
        }
        let names = Array(uids)
        for start in stride(from: 0, to: names.count, by: 500) {
            let request = NSFetchRequest<NSManagedObject>()
            request.entity = database.studyEntity()
            request.predicate = NSPredicate(format: "studyInstanceUID IN %@", Array(names[start..<min(start + 500, names.count)]))
            if let studies = try? context.fetch(request) { found.addObjects(from: studies) }
        }
        return found
    }

    /// The rows of a series by SOP Instance UID and frame, read once per
    /// batch: going through the series for each file was quadratic.
    func imageRows(of series: DicomSeries, cursor: DicomDatabaseImportCursor) -> [DicomDatabaseImportImageKey: DicomImage] {
        if let rows = cursor.imageRows[series.objectID] { return rows }
        var rows: [DicomDatabaseImportImageKey: DicomImage] = [:]
        let request = NSFetchRequest<NSManagedObject>()
        request.entity = database.imageEntity()
        request.predicate = NSPredicate(format: "series == %@", series)
        request.returnsObjectsAsFaults = false
        for case let image as DicomImage in (try? database.managedObjectContext?.fetch(request)) ?? [] {
            guard let uid = image.sopInstanceUID() else { continue }
            let key = DicomDatabaseImportImageKey(sopInstanceUID: uid, frame: objcIntValue(image.frameID))
            if rows[key] == nil { rows[key] = image }
        }
        cursor.imageRows[series.objectID] = rows
        return rows
    }

    /// The key images that the key object selections "Of Interest" of the
    /// studies of this import select, among the images it wrote: set before
    /// the save, so that they are part of the same write.
    private func markKeyObjectSelections(of added: DicomDatabaseImportBatch) {
        KeyObjectSelectionIndexing.markKeyImages(among: added.indexedImages)
    }

    /// A report file whose name does not say the study goes to a study of this
    /// import only now that the others it brought are there to claim it too. A
    /// rebuild brings them in several of these, and does this at its end.
    private func attachReportsOfFormerNames(to added: DicomDatabaseImportBatch) {
        if rebuilding { return }
        for study in added.filledStudies { database.checkForExistingReport(forStudy: study) }
    }

    /// Keep the extraction path for cleanup after an Objective-C exception.
    /// An inout access spanning the exception boundary could still be active
    /// when Core Data calls back into Swift to undo partially inserted frames.
    private final class PreparedImportReport {
        var path: String?
    }

    /// One described file: the body of the former loop's @try.
    private func indexFile(_ curDict: NSMutableDictionary?, cursor: DicomDatabaseImportCursor, added: DicomDatabaseImportBatch,
                           studiesArray: NSMutableArray, studiesArrayStudyInstanceUID: DicomDatabaseImportStudyUIDs, modifiedStudiesArray: NSMutableArray,
                           defaultDate: Date, today: Date, dataDirPath: String?, reportsDirPath: String?, errorsDirPath: String?,
                           settings: DicomDatabaseImportSettings, rereadExistingItems: Bool, generatedByOsiriX: Bool, importedFiles: Bool,
                           report: PreparedImportReport) {
        let context = database.managedObjectContext
        var importedDate = curDict?.object(forKey: "studyDate") as? Date
        if importedDate == defaultDate { importedDate = nil }

        let newFile = curDict?.object(forKey: "filePath") as? String
        cursor.newFile = newFile
        cursor.newFileIsLinked = importedFiles && !DatabaseCopyRule.isManagedFile(newFile, in: dataDirPath)

        var DICOMSR = false
        var inParseExistingObject = rereadExistingItems

        let SOPClassUID = curDict?.object(forKey: "SOPClassUID") as? String

        if DICOMSOPClass.isStructuredReport(SOPClassUID) {
            // Check if it is an OsiriX Annotations SR
            if isEqualString(curDict?.object(forKey: "seriesDescription"), "OsiriX Annotations SR") {
                curDict?.setObject("OsiriX Annotations SR", forKey: "seriesID" as NSString)
                inParseExistingObject = true
                DICOMSR = true
            }

            // Check if it is an OsiriX ROI SR
            if isEqualString(curDict?.object(forKey: "seriesDescription"), "OsiriX ROI SR") {
                curDict?.setObject("OsiriX ROI SR", forKey: "seriesID" as NSString)

                inParseExistingObject = true
                DICOMSR = true
            }

            // Check if it is an OsiriX Report SR
            if isEqualString(curDict?.object(forKey: "seriesDescription"), "OsiriX Report SR") {
                var extractionError: NSError? = nil
                report.path = DicomDatabase.extractReportSR(newFile, contentDate: curDict?.object(forKey: "studyDate") as? Date, error: &extractionError)
                if let extractionError {
                    added.rejectedReports += 1
                    refuse(curDict)
                    if !rebuilding, DatabaseCopyRule.isManagedFile(newFile, in: dataDirPath) {
                        _ = DicomDatabaseQuarantineUnindexedImport(context, newFile, dataDirPath, errorsDirPath)
                    }
                    NSLog("Report import rejected before indexing: %@", extractionError.localizedDescription)
                    return
                }
                curDict?.setObject("OsiriX Report SR", forKey: "seriesID" as NSString)

                inParseExistingObject = true
                DICOMSR = true
            }

            // Check if it is an OsiriX WindowsState SR
            if isEqualString(curDict?.object(forKey: "seriesDescription"), "OsiriX WindowsState SR") {
                curDict?.setObject("OsiriX WindowsState SR", forKey: "seriesID" as NSString)

                inParseExistingObject = true
                DICOMSR = true
            }
        }

        // What a client of the shared database or this app wrote is the edit
        // itself, whatever the clock of that computer says. What the web portal or
        // a plugin brings is marked as generated too, but it is imported: it can be
        // an old copy of the exam.
        cursor.comparesVersion = DICOMSR && !(generatedByOsiriX && !importedFiles)
        cursor.ownReportArrivals = [:]
        (cursor.newFileIsNamed, cursor.newFileIsRedundant) = (false, false)

        if preferences[DatabasePreferences.acceptsUnsupportedSOPClassUID] == false {
            if let SOPClassUID {
                var supportedSOPClass = false
                for s in DICOMSOPClass.allSupportedSyntaxes() where SOPClassUID.hasPrefix(s) {
                    supportedSOPClass = true
                    break
                }

                if supportedSOPClass == false {
                    NSLog("unsupported DICOM SOP CLASS (%@)-> for the file : %@", SOPClassUID, DicomDatabaseObjC.arg(newFile))
                }
            }
        }

        if curDict?.object(forKey: "SOPClassUID") == nil && ((curDict?.object(forKey: "fileType") as? String)?.hasPrefix("DICOM") ?? false) {
            NSLog("no DICOM SOP CLASS -> for the file: %@", DicomDatabaseObjC.arg(newFile))
        }

        guard let curDict else {
            // This file was not readable -> If it is located in the DATABASE folder, we have to delete it or to move it to the 'NOT READABLE' folder
            if !rebuilding {
                disposal.removeUnreadableDescribedFile(newFile, dataDirPath: dataDirPath, errorsDirPath: errorsDirPath, deleteFileListener: settings.deleteFileListener)
            }
            return
        }
        if isFiledElsewhere({ curDict.object(forKey: $0) }, cursor: cursor) { return }

        let studyID = curDict.object(forKey: "studyID") as? String
        if !ImportMatching.namesNoStudy(fileType: curDict.object(forKey: "fileType") as? String, studyID: studyID), isEqualString(studyID, cursor.studyID) &&
            ImportMatching.isSamePatient(file: curDict.object(forKey: "patientUID") as? String, study: cursor.patientUID) {
            if !isLinkToStoredStudy(cursor.study, cursor: cursor, dataDirPath: dataDirPath),
               !isOlderOwnReport(curDict, in: cursor.study, cursor: cursor, dataDirPath: dataDirPath) {
                if ImportMatching.studyTakesFileModality(study: cursor.study?.modality) {
                    cursor.study?.modality = curDict.object(forKey: "modality") as? String
                }
                takeStudyDate(curDict.object(forKey: "studyDate") as? Date, into: cursor.study, defaultDate: defaultDate)
            }
        } else {
            findStudy(curDict, cursor: cursor, added: added, studiesArray: studiesArray, studiesArrayStudyInstanceUID: studiesArrayStudyInstanceUID,
                      modifiedStudiesArray: modifiedStudiesArray, defaultDate: defaultDate, today: today, dataDirPath: dataDirPath, SOPClassUID: SOPClassUID,
                      inParseExistingObject: inParseExistingObject, importedFiles: importedFiles)
        }

        let noOfSeries = objcIntValue(curDict.object(forKey: "numberOfSeries"))
        var seriesIndex: Int32 = 0
        while seriesIndex < noOfSeries {
            let seriesNum = seriesIndex != 0 ? String(format: "%d", seriesIndex) : ""
            let curDictSeriesID = curDict.object(forKey: "seriesID" + seriesNum) as? String
            // The key a multiframe volume had as a series of its own. The series
            // of such a file is looked for each time: the file before it, of the
            // same key, may be in a series this one is not in.
            let formerSeriesID = curDict.object(forKey: "formerSeriesID" + seriesNum) as? String

            if formerSeriesID != nil || !isEqualString(curDictSeriesID, cursor.seriesID) {
                /********************************************/
                /*********** Find series object *************/

                let seriesArray = (cursor.study?.value(forKey: "series") as? NSSet)?.allObjects as NSArray?
                let seriesKeys = seriesArray?.value(forKey: "seriesInstanceUID") as? NSArray
                let inFormerSeries = ImportMatching.staysInFormerSeries(formerKey: formerSeriesID) { indexOfObject($0, in: seriesKeys) != NSNotFound }
                var seriesKey = curDict.object(forKey: "seriesID" + seriesNum)
                if inFormerSeries, let formerSeriesID { seriesKey = formerSeriesID }

                let index = indexOfObject(seriesKey, in: seriesKeys)
                if index == NSNotFound {
                    // Fields
                    cursor.series = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context!)
                    cursor.series?.setValue(today, forKey: "dateAdded")

                    cursor.newObject = true
                } else {
                    cursor.series = seriesArray?.object(at: index) as? NSManagedObject
                    cursor.newObject = false
                }

                if cursor.newObject || (inParseExistingObject && !isLinkToStoredSeries(cursor.series, cursor: cursor, dataDirPath: dataDirPath)
                                        && !isOlderOwnReport(curDict, in: cursor.study, cursor: cursor, dataDirPath: dataDirPath)) {
                    let seriesTable = cursor.series
                    if let uid = curDict.object(forKey: "seriesDICOMUID") { seriesTable?.setValue(uid, forKey: "seriesDICOMUID") }
                    if let uid = curDict.object(forKey: "SOPClassUID") { seriesTable?.setValue(uid, forKey: "seriesSOPClassUID") }
                    seriesTable?.setValue(seriesKey, forKey: "seriesInstanceUID")
                    seriesTable?.setValue(curDict.object(forKey: "seriesDescription" + seriesNum), forKey: "name")
                    seriesTable?.setValue(curDict.object(forKey: "modality"), forKey: "modality")
                    seriesTable?.setValue(curDict.object(forKey: "seriesNumber" + seriesNum), forKey: "id")
                    seriesTable?.setValue(importedDate, forKey: "date")
                    seriesTable?.setValue(curDict.object(forKey: "protocolName"), forKey: "seriesDescription")

                    // Relations
                    seriesTable?.setValue(cursor.study, forKey: "study")
                    // If a study has an SC or other non primary image  series. May need to change modality to true modality
                    let fileModality = curDict.object(forKey: "modality") as? String
                    if ImportMatching.seriesGivesStudyModality(study: cursor.study?.modality, file: fileModality) {
                        cursor.study?.modality = fileModality
                    }
                }

                cursor.seriesID = inFormerSeries ? formerSeriesID : curDictSeriesID
            }

            indexImages(curDict, seriesNum: seriesNum, cursor: cursor, added: added, importedDate: importedDate, today: today,
                        dataDirPath: dataDirPath, reportsDirPath: reportsDirPath, settings: settings, DICOMSR: DICOMSR,
                        inParseExistingObject: inParseExistingObject, generatedByOsiriX: generatedByOsiriX, importedFiles: importedFiles,
                        preparedReportPath: report.path)
            seriesIndex += 1
        }

        // One file has all the frames: only now is it known whether a row names it. The record of a
        // recovered file disposes of a redundant copy, and one cut short by a cancelled import goes back.
        if cursor.newFileIsRedundant, !cursor.newFileIsNamed, !rebuilding, !interruption.happened, curDict[DICOMImportRecovery.recordKey] == nil,
           let newFile, DatabaseCopyRule.isManagedFile(newFile, in: dataDirPath) {
            try? FileManager.default.removeItem(atPath: newFile)
        }
    }

    /// Finds the study of a described file: same Study Instance UID and same
    /// patient UID (see patientUID function in DicomFile, based on patientName,
    /// patientID and patientBirthDate), or makes it; then fills it.
    private func findStudy(_ curDict: NSMutableDictionary, cursor: DicomDatabaseImportCursor, added: DicomDatabaseImportBatch,
                           studiesArray: NSMutableArray, studiesArrayStudyInstanceUID: DicomDatabaseImportStudyUIDs, modifiedStudiesArray: NSMutableArray,
                           defaultDate: Date, today: Date, dataDirPath: String?, SOPClassUID: String?, inParseExistingObject: Bool, importedFiles: Bool) {
        /*******************************************/
        /*********** Find study object *************/
        // match: StudyInstanceUID and patientUID (see patientUID function in dicomFile.m, based on patientName, patientID and patientBirthDate)
        var study: DicomStudy? = nil
        cursor.seriesID = nil

        let index = studiesArrayStudyInstanceUID.first(curDict.object(forKey: "studyID"))

        cursor.newObject = false

        let SOPUID = curDict.object(forKey: "SOPUID") as? String
        let namesNoStudy = ImportMatching.namesNoStudy(fileType: curDict.object(forKey: "fileType") as? String, studyID: curDict.object(forKey: "studyID") as? String)
        if namesNoStudy {
            study = unnamedStudy(holding: SOPUID, among: studiesArrayStudyInstanceUID.unnamed, cursor: cursor)
        } else if index != NSNotFound {
            if ((curDict.object(forKey: "fileType") as? String)?.hasPrefix("DICOM") ?? false) == false { // We do this double check only for DICOM files.
                study = studiesArray.object(at: index) as? DicomStudy
            } else {
                let tstudy = studiesArray.object(at: index) as? DicomStudy

                // is this actually an empty study? if so, treat it as a newObject
                let series = tstudy?.series
                let only = series?.anyObject() as? DicomSeries
                if let only, ImportMatching.isAlbumMarkerOnly(seriesCount: series?.count ?? 0, onlySeriesName: only.name, onlySeriesID: objcIntValue(only.id)) {
                    cursor.newObject = true
                    tstudy?.dateAdded = today
                    tstudy?.patientUID = curDict.object(forKey: "patientUID") as? String
                }

                if tstudy?.patientUID == nil {
                    tstudy?.patientUID = curDict.object(forKey: "patientUID") as? String
                }

                if ImportMatching.namesStudyByKey(curDict.object(forKey: "studyID") as? String) || ImportMatching.isSamePatient(file: curDict.object(forKey: "patientUID") as? String, study: tstudy?.patientUID) {
                    study = tstudy
                } else {
                    // A mounted volume may reuse a study UID across patients.
                    // Keep the same identity check on every medium.
                    for i in studiesArrayStudyInstanceUID.all(curDict.object(forKey: "studyID")) {
                        if ImportMatching.isSamePatient(file: curDict.object(forKey: "patientUID") as? String, study: (studiesArray.object(at: i) as? DicomStudy)?.patientUID) {
                            study = studiesArray.object(at: i) as? DicomStudy
                        }
                    }

                    if study == nil {
                        // Two identifiers side by side leave the reader to
                        // spot the difference and then work out which tag
                        // produced it. A differing key can be a genuinely
                        // different person, so name what differs.
                        let existingUID = (studiesArray.object(at: index) as? DicomStudy)?.patientUID
                        let arrivingUID = curDict.object(forKey: "patientUID") as? String
                        NSLog("-*-*-*-*-* same studyUID (%@), but not same patientUID: %@", DicomDatabaseObjC.arg(curDict.object(forKey: "studyID")),
                              PatientIdentity.difference(betweenUID: arrivingUID ?? "", andUID: existingUID ?? ""))
                    }
                }
            }
        }

        if study == nil {
            // Fields
            study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: database.managedObjectContext) as? DicomStudy

            cursor.newObject = true
            added.newStudy = true

            study?.dateAdded = today

            if let study {
                added.newStudies.add(study)
                studiesArray.add(study)
                if namesNoStudy, let SOPUID { cursor.unnamedStudies?[SOPUID] = study }
            }
            if let studyID = curDict.object(forKey: "studyID") {
                studiesArrayStudyInstanceUID.append(studyID)
            } else {
                DicomDatabaseObjC.logStackTrace("no studyID !")
                studiesArrayStudyInstanceUID.append("noStudyID")
            }

            cursor.seriesID = nil
        }
        cursor.study = study

        let isOlderReport = !cursor.newObject && isOlderOwnReport(curDict, in: study, cursor: cursor, dataDirPath: dataDirPath)
        let keepsFields = isOlderReport || (!cursor.newObject && isLinkToStoredStudy(study, cursor: cursor, dataDirPath: dataDirPath))
        // A new study takes all the file says. One the database has keeps what a file that joins it does not say,
        // and all it says already over one of the app's own reports, which may be from before it was corrected.
        let isOwnReport = StudyFilling.isOwnReport(curDict.object(forKey: "seriesID") as? String)
        let known: StudyFilling.Known = cursor.newObject ? .nothing : self.known(of: study)
        let isReport = DICOMSOPClass.isStructuredReport(SOPClassUID) || DICOMSOPClass.isPDF(SOPClassUID)
        // A report never had all the fields: what was taken out of a study is in its images, when it has any.
        let empties = !cursor.newObject && inParseExistingObject && !isOwnReport
            && ImportMatching.rereadEmpties(hasInstance: hasInstance(curDict.object(forKey: "SOPUID") as? String, in: study), isImported: importedFiles,
                                            isReport: isReport && hasImages(study))
        let filling = StudyFilling.of(isNew: cursor.newObject, rereads: inParseExistingObject, empties: empties, isOwnReport: isOwnReport, known: known)
        if keepsFields {
            // The file is not the one the study opens: neither is what it says.
        } else if filling != .leaves {
            study?.modality = study?.modalities()
            if filling != .completes {
                study?.studyInstanceUID = curDict.object(forKey: "studyID") as? String
                study?.patientUID = curDict.object(forKey: "patientUID") as? String
            }
            if filling != .completes || (study?.name ?? "").isEmpty { study?.name = curDict.object(forKey: "patientName") as? String }

            func take(_ key: String, over stored: String?, _ kind: ImportMatching.StudyText = .plain, _ write: (String?) -> Void) {
                let value = curDict.object(forKey: key) as? String
                if filling.takes(value, over: stored, kind) { write(value) }
            }
            take("accessionNumber", over: study?.accessionNumber) { study?.accessionNumber = $0 }
            take("patientSex", over: study?.patientSex) { study?.patientSex = $0 }
            take("patientID", over: study?.patientID) { study?.patientID = $0 }
            take("studyNumber", over: study?.id, .studyID) { study?.id = $0 }
            take("studyDescription", over: study?.studyName, .description) { study?.studyName = $0 }
            take("referringPhysiciansName", over: study?.referringPhysician) { study?.referringPhysician = $0 }
            take("performingPhysiciansName", over: study?.performingPhysician) { study?.performingPhysician = $0 }
            take("institutionName", over: study?.institutionName) { study?.institutionName = $0 }
            let dateOfBirth = curDict.object(forKey: "patientBirthDate") as? Date
            if filling.takes(dateOfBirth, over: study?.dateOfBirth) { study?.dateOfBirth = dateOfBirth }

            // The name of a report's series, which a study without a description had from it, says nothing of the images.
            let seriesDescription = curDict.object(forKey: "seriesDescription") as? String
            if ImportMatching.isMissingStudyName(study?.studyName)
                || !isOwnReport && StudyFilling.isOwnReport(study?.studyName) && !ImportMatching.isMissingStudyName(seriesDescription) {
                study?.studyName = seriesDescription
            }

            //need to know if is DICOM so only DICOM is queried for Q/R
            if let hasDICOM = curDict.object(forKey: "hasDICOM") {
                study?.hasDICOM = hasDICOM as? NSNumber
            }

            if cursor.newObject {
                DatabaseReportConsistency(database: database).attachExistingReport(to: study, formerNames: false)
                if let study { added.filledStudies.append(study) }
            }
        } else {
            if ImportMatching.studyTakesFileModality(study: study?.modality) {
                study?.modality = curDict.object(forKey: "modality") as? String
            }

            if ImportMatching.isMissingStudyName(study?.studyName) {
                study?.studyName = curDict.object(forKey: "studyDescription") as? String
            }
            if ImportMatching.isMissingStudyName(study?.studyName) {
                study?.studyName = curDict.object(forKey: "seriesDescription") as? String
            }
        }

        if !keepsFields {
            takeStudyDate(curDict.object(forKey: "studyDate") as? Date, into: study, defaultDate: defaultDate)
        }

        // An older report leaves the study to be filled by the next file of it, and one that came before the images, to be corrected.
        // One written again here leaves it to an image written again with it, which can empty fields (rereadEmpties).
        let leavesTheStudy = isOlderReport || (isOwnReport && known != .images) || (isReport && !cursor.newObject && inParseExistingObject && !importedFiles)
        cursor.studyID = leavesTheStudy ? nil : curDict.object(forKey: "studyID") as? String
        cursor.patientUID = curDict.object(forKey: "patientUID") as? String

        DicomDatabaseObjC.add(study, to: modifiedStudiesArray)
    }

    /// The study without an identifier that has the image `SOPUID` already: the
    /// file is read again. Those studies are read once per batch.
    private func unnamedStudy(holding SOPUID: String?, among studies: [DicomStudy], cursor: DicomDatabaseImportCursor) -> DicomStudy? {
        if cursor.unnamedStudies == nil {
            var found: [String: DicomStudy] = [:]
            for study in studies {
                for case let series as DicomSeries in study.series?.allObjects ?? [] {
                    for key in imageRows(of: series, cursor: cursor).keys { found[key.sopInstanceUID] = study }
                }
            }
            cursor.unnamedStudies = found
        }
        return SOPUID.flatMap { cursor.unnamedStudies?[$0] }
    }

    /// Whether `study` already has an image of the SOP Instance UID of a file.
    private func hasInstance(_ sopInstanceUID: String?, in study: DicomStudy?) -> Bool {
        guard let study, let sopInstanceUID, let encoded = DicomImage.sopInstanceUIDEncode(sopInstanceUID), let context = database.managedObjectContext else { return false }
        let request = NSFetchRequest<NSManagedObject>(entityName: "Image")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [NSPredicate(format: "series.study == %@", study), SOPInstanceSearch.images(encoded: [encoded])])
        request.fetchLimit = 1
        return (try? context.count(for: request)) ?? 0 > 0
    }

    /// Whether the file being read is imported as a link and `study` has images the
    /// database holds copies of. The copies stay the files that open, and a
    /// rebuild reads them alone, so what the study says comes from them: the
    /// linked file may be the original of a copy whose description, names or
    /// dates were edited here since. An image it brings that the database does
    /// not have enters all the same.
    private func isLinkToStoredStudy(_ study: DicomStudy?, cursor: DicomDatabaseImportCursor, dataDirPath: String?) -> Bool {
        cursor.newFileIsLinked && (study?.series?.allObjects ?? []).contains {
            guard let series = $0 as? DicomSeries, !StudyFilling.isOwnReport(series.seriesInstanceUID) else { return false }
            return isLinkToStoredSeries(series, cursor: cursor, dataDirPath: dataDirPath)
        }
    }

    /// The same of one series, whose name and date come from its own copies. A
    /// copy that is gone from the disk protects nothing: the link takes its place.
    private func isLinkToStoredSeries(_ series: NSManagedObject?, cursor: DicomDatabaseImportCursor, dataDirPath: String?) -> Bool {
        guard cursor.newFileIsLinked, let series = series as? DicomSeries else { return false }
        if let known = cursor.storedSeries[series.objectID] { return known }
        let stored = imageRows(of: series, cursor: cursor).values.contains { image in
            let path = DicomImage.completePath(forLocalPath: image.path(), directory: database.dataBaseDirPath)
            return DatabaseCopyRule.keepsStoredCopy(path, whenManagedFileArrives: false, in: dataDirPath)
        }
        cursor.storedSeries[series.objectID] = stored
        return stored
    }

    /// The study keeps the earliest real date of its files. Every file of the
    /// study passes here, the first through findStudy and the ones after it
    /// through the cursor, so the date does not depend on their order: a first
    /// file without a date, or with a later one, gives way to the files after it.
    private func takeStudyDate(_ studyDate: Date?, into study: DicomStudy?, defaultDate: Date) {
        if ImportMatching.takesStudyDate(studyDate, over: study?.date, undefined: defaultDate) {
            study?.date = studyDate
        }
    }

    /// The images of one series of a described file, one per frame.
    private func indexImages(_ curDict: NSMutableDictionary, seriesNum: String, cursor: DicomDatabaseImportCursor, added: DicomDatabaseImportBatch,
                             importedDate: Date?, today: Date, dataDirPath: String?, reportsDirPath: String?,
                             settings: DicomDatabaseImportSettings, DICOMSR: Bool, inParseExistingObject: Bool, generatedByOsiriX: Bool,
                             importedFiles: Bool, preparedReportPath: String?) {
        /*******************************************/
        /*********** Find image object *************/

        let study = cursor.study
        let seriesTable = cursor.series
        let newFile = cursor.newFile
        let local = DatabaseCopyRule.isManagedFile(newFile, in: dataDirPath)

        // The rows this file may already have. A study can hold several series of
        // one of the app's own SRs, whose id is the SR's name: their rows are all
        // looked at, and the row found goes to the series picked below.
        let studySeries = (study?.series?.allObjects ?? []).compactMap { $0 as? DicomSeries }
        let searchedSeries = (seriesTable as? DicomSeries).map {
            ImportMatching.seriesHoldingRows(of: $0, ownSR: DICOMSR, studySeries: studySeries, id: { $0.seriesInstanceUID })
        } ?? []
        // Before this file takes the row of one: the document the study has may be in it. A rebuild retires them all at its end.
        let formerArchives = !rebuilding && DICOMSR && isEqualString(curDict.object(forKey: "seriesDescription"), "OsiriX Report SR")
            ? DatabaseReportConsistency(database: database).reportArchives(of: study) : []
        var numberOfFrames = objcIntValue(curDict.object(forKey: "numberOfFrames"))
        if numberOfFrames == 0 {
            numberOfFrames = 1
        }

        var f: Int32 = 0
        while f < numberOfFrames {
            defer { f += 1 }
            if numberOfFrames > 1, interruption.stops() { return }
            var image: DicomImage? = nil
            var replacesLink = false, adopted = false
            var keepsStoredCopy = false
            var keepsNewerReport = false
            var isReadAgain = false

            let SOPUID = curDict.object(forKey: "SOPUID" + seriesNum) as? String

            if let SOPUID {
                let key = DicomDatabaseImportImageKey(sopInstanceUID: SOPUID, frame: f)
                image = searchedSeries.lazy.compactMap { imageRows(of: $0, cursor: cursor)[key] }.first
                    ?? (DICOMSR ? rowOfAnotherVersion(curDict, in: searchedSeries, cursor: cursor) : nil)
            }

            if let existing = image, f == 0, let newFile, !(((curDict.object(forKey: "fileType") as? String)?.hasPrefix("DICOM")) ?? false),
               DatabaseCopyRule.isOtherContent(newFile, thanStored: DicomImage.completePath(forLocalPath: existing.path(), directory: database.dataBaseDirPath)) {
                // It has the image's identifiers, which come from its name, and is another file.
                cursor.newObject = false
                refuse(curDict)
                disposal.keepOtherContent(newFile, dataDirPath: dataDirPath, rebuilding: rebuilding)
                return
            }

            if let existing = image {
                isReadAgain = inParseExistingObject && !DICOMSR && !isLinkToStoredStudy(study, cursor: cursor, dataDirPath: dataDirPath)
                // The image was imported as a link, and this is the copy the database did not have.
                replacesLink = DatabaseCopyRule.takesPlaceOfLink(DicomImage.completePath(forLocalPath: existing.path(), directory: database.dataBaseDirPath),
                                                                 isInDatabaseFolder: existing.inDatabaseFolder()?.boolValue == true,
                                                                 whenManagedFileArrives: local, in: dataDirPath)
                // Does this image contain a valid image path? If not replace it, with the new one
                if DicomDatabaseObjC.fileExists(DicomImage.completePath(forLocalPath: existing.value(forKey: "path") as? String, directory: database.dataBaseDirPath)) &&
                    inParseExistingObject == false &&
                    !preferences[DatabasePreferences.replacesWithNewIncomingFile] {
                    // A multiframe file can fill gaps among existing rows, of frames
                    // that were deleted: indexFile disposes of a fully redundant copy.
                    if replacesLink, let newFile, DicomDatabaseObjC.fileExists(newFile) {
                        // Its window, comments and key image stay, and the linked file is not touched.
                        existing.takeDatabaseFile(named: (newFile as NSString).lastPathComponent, in: seriesTable)
                        (adopted, cursor.newFileIsNamed) = (true, true)
                    } else if local, isEqualString(existing.value(forKey: "path"), (newFile as NSString?)?.lastPathComponent) {
                        cursor.newFileIsNamed = true
                    } else {
                        cursor.newFileIsRedundant = true
                    }

                    cursor.newObject = false
                } else {
                    let imPath = DicomImage.completePath(forLocalPath: existing.value(forKey: "path") as? String, directory: database.dataBaseDirPath)

                    // The row keeps describing the file it opens: neither its path
                    // nor what was read from the linked file goes into it.
                    keepsStoredCopy = DatabaseCopyRule.keepsStoredCopy(imPath, whenManagedFileArrives: local, in: dataDirPath)
                    let arrival: OwnReportArrival = keepsStoredCopy || !cursor.comparesVersion ? .replaces
                        : ownReportArrival(over: imPath, seriesDescription: curDict.object(forKey: "seriesDescription") as? String, cursor: cursor)
                    keepsNewerReport = arrival == .keepsStored
                    cursor.newObject = !keepsStoredCopy && !keepsNewerReport
                    if cursor.newObject, !rebuilding, !inParseExistingObject, !isEqualString(imPath, newFile), !isLinkToStoredStudy(study, cursor: cursor, dataDirPath: dataDirPath) {
                        takeCorrections({ curDict.object(forKey: $0) }, seriesNum: seriesNum, importedDate: importedDate, replacing: existing, cursor: cursor)
                    }

                    if keepsNewerReport {
                        NSLog("--- an older version of an SR of the database was not imported: %@",
                              DicomDatabaseObjC.arg(curDict.object(forKey: "seriesDescription")))
                        if local && !rebuilding { DicomDatabaseRetireImportedFileAfterSave(database.managedObjectContext, newFile, imPath) }
                    } else if !keepsStoredCopy, !rebuilding, (existing.value(forKey: "inDatabaseFolder") as? NSNumber)?.boolValue == true,
                       let imPath, !isEqualString(imPath as NSString, newFile), DatabaseCopyRule.isManagedFile(imPath, in: dataDirPath),
                       arrival != .replacesKeepingFile || setAsideReport(imPath) {
                        DicomDatabaseRetireImportedFileAfterSave(database.managedObjectContext, imPath, newFile)
                    }
                }
            } else {
                image = database.newObject(forEntity: database.imageEntity()) as? DicomImage
                cursor.newObject = true
            }

            DicomDatabaseObjC.add(image, to: added.completeAddedImageObjects)

            var imagePrivateInformationCreatorUID = curDict.object(forKey: "PrivateInformationCreatorUID") as? String
            if objcLength(imagePrivateInformationCreatorUID) == 0 {
                imagePrivateInformationCreatorUID = preferences[NetworkPreferences.aeTitle]
            }

            added.addImage(image, forCreator: imagePrivateInformationCreatorUID, complete: true)

            let arrived = adopted || DICOMSR == false && ImportArrival.isArrival(storedPath: image?.path(), file: newFile, insideDataFolder: local, rereading: inParseExistingObject)

            if !keepsStoredCopy && !keepsNewerReport && (cursor.newObject || inParseExistingObject) {
                if arrived {
                    seriesTable?.setValue(today, forKey: "dateAdded")
                    study?.dateAdded = today
                }

                if numberOfFrames > 1 {
                    image?.setValue(NSNumber(value: f), forKey: "frameID")

                    let modality = study?.modality
                    if settings.combineProjectionSeries && settings.combineProjectionSeriesMode == 0 &&
                        (isEqualString(modality, "MG") || isEqualString(modality, "CR") || isEqualString(modality, "DR") || isEqualString(modality, "DX") || isEqualString(modality, "RF")) {
                        // *******Combine all CR and DR Modality series in a study into one series
                        var imageInstance = Int(objcIntValue(curDict.object(forKey: "imageID" + seriesNum)))
                        imageInstance *= 10000
                        imageInstance += Int(f)
                        image?.setValue(NSNumber(value: imageInstance), forKey: "instanceNumber")
                    } else if objcCount(curDict.object(forKey: "instanceNumberArray")) > Int(f) {
                        // The acquisition numbered its own frames.
                        // Adding the file's instance number to the
                        // frame index numbers them by where they
                        // happen to be stored instead.
                        image?.setValue((curDict.object(forKey: "instanceNumberArray") as? NSArray)?.object(at: Int(f)), forKey: "instanceNumber")
                    } else {
                        let instanceNumber = objcIntValue(curDict.object(forKey: "imageID" + seriesNum))
                        image?.setValue(NSNumber(value: instanceNumber &+ f), forKey: "instanceNumber")
                    }
                } else {
                    image?.setValue(curDict.object(forKey: "imageID" + seriesNum), forKey: "instanceNumber")
                }

                if local {
                    image?.setValue((newFile! as NSString).lastPathComponent, forKey: "path")
                } else {
                    image?.setValue(newFile, forKey: "path")
                }

                cursor.newFileIsNamed = true

                image?.setValue(NSNumber(value: local), forKey: "inDatabaseFolder")

                image?.setValue(importedDate, forKey: "date")
                if isReadAgain, let study { added.rereadStudies.insert(study) }

                image?.setValue(SOPUID, forKey: "sopInstanceUID")

                if let originalUID = curDict.object(forKey: "cloudReportOriginalStudyUID") {
                    if objcLength(originalUID) != 0 {
                        let provenance = String(format: "Horos Cloud report originally StudyInstanceUID %@", DicomDatabaseObjC.arg(originalUID))
                        if image?.value(forKey: "comment") == nil {
                            image?.setValue(provenance, forKey: "comment")
                        }
                        if seriesTable?.value(forKey: "comment") == nil {
                            seriesTable?.setValue(provenance, forKey: "comment")
                        }
                    }
                }

                if objcCount(curDict.object(forKey: "sliceLocationArray")) > Int(f) {
                    image?.setValue((curDict.object(forKey: "sliceLocationArray") as? NSArray)?.object(at: Int(f)), forKey: "sliceLocation")
                } else {
                    image?.setValue(curDict.object(forKey: "sliceLocation"), forKey: "sliceLocation")
                }

                if !replacesLink, objcCount(curDict.object(forKey: "imageCommentPerFrame")) > Int(f) {
                    image?.setValue((curDict.object(forKey: "imageCommentPerFrame") as? NSArray)?.object(at: Int(f)), forKey: "comment")
                }

                image?.setValue((((newFile as NSString?)?.pathExtension) as NSString?)?.lowercased, forKey: "extension")
                image?.setValue(curDict.object(forKey: "fileType"), forKey: "fileType")

                image?.setValue(DocumentPageSizes.value("height", ofFrame: Int(f), curDict.object(forKey:)), forKey: "height")
                image?.setValue(DocumentPageSizes.value("width", ofFrame: Int(f), curDict.object(forKey:)), forKey: "width")
                image?.setValue(curDict.object(forKey: "numberOfFrames"), forKey: "numberOfFrames")
                image?.setValue(curDict.object(forKey: "numberOfSeries"), forKey: "numberOfSeries")

                image?.setThumbnail(curDict.object(forKey: "NSImageThumbnail") as? NSImage)

                if importedFiles {
                    image?.importedFile = NSNumber(value: true)
                } else {
                    image?.importedFile = nil
                }

                // Read again, or received again, what was made here stays marked: the
                // automatic cleanup keeps a study for a mask made here. The new index
                // of a rebuild has no marks, and the file says who wrote it.
                if generatedByOsiriX || (rebuilding && curDict.object(forKey: DICOMImportRules.madeHereKey) != nil) {
                    image?.setValue(true, forKey: "generatedByOsiriX")
                }

                if replacesLink {
                    (seriesTable as? DicomSeries)?.mountedVolume = false
                } else if cursor.newObject {
                    seriesTable?.setValue(nil, forKey: "windowWidth")
                    seriesTable?.setValue(nil, forKey: "windowLevel")
                }

                image?.setValue(curDict.object(forKey: "modality"), forKey: "modality")
                study?.modality = study?.modalities()
                seriesTable?.setValue(nil, forKey: "thumbnail")

                // A ROI report whose ROIs could not be read has no number of them,
                // and is still found by the image it refers to.
                if DICOMSR, (curDict.object(forKey: "seriesDescription") as? NSString)?.hasPrefix("OsiriX ROI SR") == true,
                   let s = curDict.object(forKey: "referencedSOPInstanceUID") {
                    image?.setValue(s, forKey: "comment")
                    image?.setValue(curDict.object(forKey: "numberOfROIs"), forKey: "scale")
                }

                // Relations
                image?.setValue(seriesTable, forKey: "series")
                if let series = seriesTable as? DicomSeries, let image, let SOPUID {
                    _ = imageRows(of: series, cursor: cursor)
                    cursor.imageRows[series.objectID]?[DicomDatabaseImportImageKey(sopInstanceUID: SOPUID, frame: f)] = image
                }

                if DICOMSR == false && !replacesLink { // The link's were taken with it, and may have been changed here.
                    notingComments(of: curDict, seriesTable: seriesTable as? DicomSeries, study: study, settings: settings, in: added.copiedComments) {
                        fillComments(curDict, image: image, seriesTable: seriesTable, study: study, frame: f, settings: settings, generatedByOsiriX: generatedByOsiriX)
                    }
                }

                if DICOMSR && isEqualString(curDict.object(forKey: "seriesDescription"), "OsiriX WindowsState SR") {
                    let reportSR = study?.windowsStateImage() // return the most recent sr

                    if let reportSR, reportSR === image { // Because we can have multiple sr -> only the most recent one is valid
                        if let exception = HorosObjCException.caught({
                            let r = SRAnnotation(contentsOfFile: newFile)
                            let viewers = r?.dataEncapsulated().flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) } as? NSArray

                            if (viewers?.count ?? 0) > 0 {
                                study?.willChangeValue(forKey: "windowsState")
                                study?.setPrimitiveValue(r?.dataEncapsulated(), forKey: "windowsState")
                                study?.didChangeValue(forKey: "windowsState")
                            }
                        }) {
                            DicomDatabaseObjC.log(exception, stack: false, "-[DicomDatabase addFilesDescribedInDictionaries:postNotifications:rereadExistingItems:generatedByOsiriX:importedFiles:returnArray:]")
                        }
                    }
                }

                if DICOMSR && isEqualString(curDict.object(forKey: "seriesDescription"), "OsiriX Report SR") {
                    // The study's own archive of its attached report is a
                    // copy of that file. If they differ, the editor saved
                    // during the archive: keep the file the editor has open,
                    // and the next synchronization archives it again.
                    let reportUpToDate = ReportArchiveIndexing.isIndexingOwnArchive(atPath: newFile) ||
                        DicomDatabaseReportsHaveSameContents(study?.reportURL, preparedReportPath)

                    if reportUpToDate == false {
                        let reportSR = study?.reportImage()

                        if let reportSR, reportSR === image, let study, let newFile, database.isLocal(),
                           DatabaseReportConsistency(database: database).hasEditedReport(study, archivedIn: formerArchives + [newFile]) {
                            // Edited here after this SR was written: a rebuild reads one from
                            // before the edit, and a client that corrects the study sends it
                            // back. It is archived again over the SR, by the rebuild at its end.
                            NSLog("--- the report of a study was edited after its SR, and stays: %@", DicomDatabaseObjC.arg(curDict.object(forKey: "patientName")))
                            if !rebuilding, DatabaseReportConsistency(database: database)
                                .keepReceived(preparedReportPath, archivedIn: formerArchives, telling: tellingOfOtherReport(of: study)) {
                                added.editedReports.append(study)
                            }
                        } else if let reportSR, reportSR === image { // Because we can have multiple reports -> only the most recent one is valid
                            var reportURL: String? = nil
                            let reportPath = preparedReportPath

                            if let reportPath {
                                if (reportPath as NSString).length > 8 && (reportPath.hasPrefix("http://") || reportPath.hasPrefix("https://")) {
                                    reportURL = reportPath
                                } else { // It's a file!
                                    var reportError: NSError? = nil
                                    reportURL = DatabaseReportConsistency(database: database).formerReport(of: study, withContentsOf: reportPath)
                                        ?? DicomDatabasePrepareImportedReport(database.managedObjectContext, reportPath, reportsDirPath,
                                                                              ReportFileName.imported((reportPath as NSString).lastPathComponent), &reportError)
                                    if reportURL == nil {
                                        NSException(name: NSExceptionName("ReportImport"),
                                                    reason: String(format: "Could not prepare the extracted report: %@", DicomDatabaseObjC.arg(reportError?.localizedDescription)),
                                                    userInfo: nil).raise()
                                    }
                                }

                                NSLog("--- DICOM SR -> Report : %@", DicomDatabaseObjC.arg(curDict.object(forKey: "patientName")))
                            }

                            let formerReport = study?.primitiveValue(forKey: "reportURL") as? String
                            study?.willChangeValue(forKey: "reportURL")
                            if objcLength(reportURL) > 0 {
                                study?.setPrimitiveValue(reportURL, forKey: "reportURL")
                                if !rebuilding, formerReport != reportURL {
                                    DatabaseReportConsistency(database: database).retireReport(formerReport, archivedIn: formerArchives, telling: tellingOfOtherReport(of: study))
                                }
                            } else {
                                study?.setPrimitiveValue(nil, forKey: "reportURL")
                            }
                            study?.didChangeValue(forKey: "reportURL")
                        }
                    }
                }

                DicomDatabaseObjC.add(image, to: added.addedImageObjects)
                if let image { added.indexedImages.append(image) }
                if image != nil, let recovery = curDict[DICOMImportRecovery.recordKey] as? DICOMImportRecovery.Record {
                    recovery.indexedFrame(existing: nil)
                }

                added.addImage(image, forCreator: imagePrivateInformationCreatorUID, complete: false)

                if DICOMSR == false && curDict.object(forKey: "album") != nil {
                    addToAlbum(curDict.object(forKey: "album"), image: image)
                }
            } else {
                if let recovery = curDict[DICOMImportRecovery.recordKey] as? DICOMImportRecovery.Record,
                   let existing = image?.completePath() {
                    recovery.indexedFrame(existing: adopted ? nil : existing)
                }
                if keepsStoredCopy {
                    // The import still answers with this image, which the
                    // selection and the album of the import are made from.
                    DicomDatabaseObjC.add(image, to: added.addedImageObjects)
                    added.addImage(image, forCreator: imagePrivateInformationCreatorUID, complete: false)
                }
                if keepsStoredCopy || keepsNewerReport {
                    // Finding the study and the series left it the modality of this file.
                    study?.modality = study?.modalities()
                }
                if arrived {
                    seriesTable?.setValue(today, forKey: "dateAdded")
                    study?.dateAdded = today
                }
            }
        }
    }

    /// Runs `fill`, which gives the study and the series the comments of a file,
    /// and notes in `copies` those it changed: they are the file's, not the
    /// user's. Not in a rebuild, whose files may bring what the user wrote, saved
    /// in them: the marks made when they arrived stay.
    private func notingComments(of curDict: NSMutableDictionary, seriesTable: DicomSeries?, study: DicomStudy?,
                                settings: DicomDatabaseImportSettings, in copies: CopiedComments, _ fill: () -> Void) {
        var fields: Set<String> = []
        if !rebuilding {
            if settings.commentsAutoFill, curDict.object(forKey: "commentsAutoFill") != nil, let field = settings.commentField { fields.insert(field) }
            if curDict.object(forKey: "seriesComments") != nil || curDict.object(forKey: "studyComments") != nil { fields.insert("comment") }
        }
        let former = fields.map { (field: $0, ofSeries: seriesTable?.value(forKey: $0) as? String, ofStudy: study?.value(forKey: $0) as? String) }
        fill()
        guard let study, let uid = study.studyInstanceUID else { return }
        for (field, ofSeries, ofStudy) in former {
            copies.copied(study.value(forKey: field) as? String, over: ofStudy, at: CommentPlace(study: uid, field: field))
            if let seriesTable, let seriesUID = seriesTable.seriesInstanceUID {
                copies.copied(seriesTable.value(forKey: field) as? String, over: ofSeries, at: CommentPlace(study: uid, series: seriesUID, field: field))
            }
        }
    }

    /// The comments, the state and the key frames a described file brings.
    private func fillComments(_ curDict: NSMutableDictionary, image: DicomImage?, seriesTable: NSManagedObject?, study: DicomStudy?, frame f: Int32,
                              settings: DicomDatabaseImportSettings, generatedByOsiriX: Bool) {
        if settings.commentsAutoFill, let commentsAutoFill = curDict.object(forKey: "commentsAutoFill"), let commentField = settings.commentField {
            seriesTable?.willChangeValue(forKey: commentField)
            study?.willChangeValue(forKey: commentField)

            if settings.commentsAutoFillSeriesLevel {
                seriesTable?.setPrimitiveValue(commentsAutoFill, forKey: commentField)
            }

            if settings.commentsAutoFillStudyLevel {
                if objcLength(commentsAutoFill) > objcLength(study?.value(forKey: commentField)) {
                    study?.setPrimitiveValue(commentsAutoFill, forKey: commentField)
                }
            }

            seriesTable?.didChangeValue(forKey: commentField)
            study?.didChangeValue(forKey: commentField)
        }

        if generatedByOsiriX == false && objcLength(curDict.object(forKey: "seriesComments")) > 0 {
            seriesTable?.willChangeValue(forKey: "comment")
            seriesTable?.setPrimitiveValue(curDict.object(forKey: "seriesComments"), forKey: "comment")
            seriesTable?.didChangeValue(forKey: "comment")
        }

        if generatedByOsiriX == false && objcLength(curDict.object(forKey: "studyComments")) > 0 {
            study?.willChangeValue(forKey: "comment")
            study?.setPrimitiveValue(curDict.object(forKey: "studyComments"), forKey: "comment")
            study?.didChangeValue(forKey: "comment")
        }

        if generatedByOsiriX == false && objcIntValue(study?.value(forKey: "stateText")) == 0 && objcIntValue(curDict.object(forKey: "stateText")) != 0 {
            study?.willChangeValue(forKey: "stateText")
            study?.setPrimitiveValue(curDict.object(forKey: "stateText"), forKey: "stateText")
            study?.didChangeValue(forKey: "stateText")
        }

        if generatedByOsiriX == false, let keyFrames = curDict.object(forKey: "keyFrames") {
            if let exception = HorosObjCException.caught({
                for k in (keyFrames as? NSArray) ?? [] {
                    if objcIntValue(k) == f { // corresponding frame
                        image?.willChangeValue(forKey: "storedIsKeyImage")
                        image?.setPrimitiveValue(NSNumber(value: true), forKey: "storedIsKeyImage")
                        image?.didChangeValue(forKey: "storedIsKeyImage")
                        break
                    }
                }
            }) {
                DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase addFilesDescribedInDictionaries:postNotifications:rereadExistingItems:generatedByOsiriX:importedFiles:returnArray:]")
            }
        }
    }

    /// Adds the study of an image to the album a described file names, or to
    /// "other", made when there is none.
    private func addToAlbum(_ albumName: Any?, image: DicomImage?) {
        let albumArray = (database.albums() as NSArray?) ?? NSArray()

        var album: NSManagedObject? = nil
        for case let candidate as NSManagedObject in albumArray where isEqualString(candidate.value(forKey: "name"), albumName as? String) {
            album = candidate
            break
        }

        if album == nil {
            for case let candidate as NSManagedObject in albumArray where isEqualString(candidate.value(forKey: "name"), "other") {
                album = candidate
                break
            }

            if album == nil {
                album = NSEntityDescription.insertNewObject(forEntityName: "Album", into: database.managedObjectContext)
                album?.setValue("other", forKey: "name")

                NotificationCenter.default.post(name: .O2DatabaseInvalidateAlbumsCache, object: database, userInfo: nil)
            }
        }

        // add the file to the album
        if let album, (album.value(forKey: "smartAlbum") as? NSNumber)?.boolValue != true {
            let studies = album.mutableSetValue(forKey: "studies")
            addObject(image?.value(forKeyPath: "series.study"), to: studies)
            (image?.value(forKeyPath: "series.study") as? DicomStudy)?.archiveAnnotationsAsDICOMSR()
        }
    }

    /// The notifications of what an import added, the auto-routing, and the
    /// notice of new images: publishImportChanges of the former method.
    private func publish(_ added: DicomDatabaseImportBatch, postNotifications: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool, returnArray: Bool) {
        let thread = Thread.current
        // What it added to be routed only is named to nobody else.
        let returned = returnArray ? added : nil
        let addedImageObjects = returned?.addedImageObjects
        added.copiedComments.record(in: database.dataBaseDirPath)
        if let exception = HorosObjCException.caught({
            thread.progress = -1

            var notificationString: String? = nil
            var notificationStringNewStudy: String? = nil

            if let exception = HorosObjCException.caught({
                autoreleasepool {
                    if let exception = HorosObjCException.caught({
                        let center = NotificationCenter.default
                        if returnArray {
                            center.post(name: ._O2AddToDBAnyway, object: database,
                                        userInfo: DicomDatabaseObjC.dictionary([(addedImageObjects, OsirixAddToDBNotificationImagesArray), (added.addedImagesPerCreatorUID, OsirixAddToDBNotificationImagesPerAETDictionary)]) as? [AnyHashable: Any])

                            center.post(name: ._O2AddToDBAnywayComplete, object: database,
                                        userInfo: DicomDatabaseObjC.dictionary([(added.completeAddedImageObjects, OsirixAddToDBNotificationImagesArray), (added.completeAddedImagesPerCreatorUID, OsirixAddToDBNotificationImagesPerAETDictionary)]) as? [AnyHashable: Any])
                        }

                        if postNotifications {
                            if added.newStudy {
                                center.postNotificationOnMainThread(name: NSNotification.Name.OsirixAddNewStudiesDB.rawValue as NSString, object: database, userInfo: [OsirixAddToDBNotificationImagesArray: added.newStudies] as NSDictionary)
                            }

                            center.postNotificationOnMainThread(name: NSNotification.Name.OsirixAddToDB.rawValue as NSString, object: database,
                                                                    userInfo: DicomDatabaseObjC.dictionary([(addedImageObjects, OsirixAddToDBNotificationImagesArray), (returned?.addedImagesPerCreatorUID, OsirixAddToDBNotificationImagesPerAETDictionary)]))

                            center.postNotificationOnMainThread(name: NSNotification.Name.OsirixAddToDBComplete.rawValue as NSString, object: database,
                                                                    userInfo: DicomDatabaseObjC.dictionary([(returned?.completeAddedImageObjects, OsirixAddToDBNotificationImagesArray), (returned?.completeAddedImagesPerCreatorUID, OsirixAddToDBNotificationImagesPerAETDictionary)]))
                        }
                    }) {
                        DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase addFilesDescribedInDictionaries:postNotifications:rereadExistingItems:generatedByOsiriX:importedFiles:returnArray:]_block_invoke")
                    }
                }

                if postNotifications {
                    if let addedImageObjects, addedImageObjects.count > 0 && generatedByOsiriX == false {
                        let first = addedImageObjects.object(at: 0) as AnyObject
                        notificationString = String(format: NSLocalizedString("Patient: %@\r%@ to the database", comment: ""), DicomDatabaseObjC.arg(first.value(forKeyPath: "series.study.name")),
                                                    DicomDatabaseObjC.localizedCount(addedImageObjects.count, NSLocalizedString("image added", comment: ""), NSLocalizedString("images added", comment: "")))
                        notificationStringNewStudy = String(format: NSLocalizedString("%@\r%@", comment: ""), DicomDatabaseObjC.arg(first.value(forKeyPath: "series.study.name")),
                                                            DicomDatabaseObjC.arg(first.value(forKeyPath: "series.study.studyName")))
                    }
                }
                // No auto-routing in Protected Mode; the rules stay as they are saved.
                if database.isLocal() && appliesRoutingRules ?? returnArray && preferences[NetworkPreferences.autoroutingActivated] && !ProtectedMode.isActive &&
                    database.allowAutorouting(withPostNotifications: postNotifications, rereadExistingItems: rereadExistingItems) {
                    // What set the routing going. Without it a send that repeats
                    // cannot be told from one the rules asked for.
                    NSLog(" Autorouting trigger: %d image(s) %@", Int32(truncatingIfNeeded: added.addedImageObjects?.count ?? 0),
                          rereadExistingItems ? "re-read from disk" : "added to the database")
                    database.alertToApplyRoutingRules(nil, toImages: added.addedImageObjects as? [Any])
                }
            }) {
                DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase addFilesDescribedInDictionaries:postNotifications:rereadExistingItems:generatedByOsiriX:importedFiles:returnArray:]_block_invoke")
            }

            // An import runs on an independent database of the one that is
            // shown and shared: the main one takes the time too, which it
            // alone is asked for.
            let modified = Date.timeIntervalSinceReferenceDate
            database.timeOfLastModification = modified
            if !database.isMainDatabase(), let main = database.mainDatabase as? DicomDatabase {
                main.timeOfLastModification = modified
            }
            if postNotifications {
                feedback.notifyImport(imagesAdded: notificationString, newStudy: added.newStudy ? notificationStringNewStudy : nil)
            }
        }) {
            DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase addFilesDescribedInDictionaries:postNotifications:rereadExistingItems:generatedByOsiriX:importedFiles:returnArray:]_block_invoke")
        }
        DatabaseReportConsistency(database: database).archiveEdited(added.editedReports)
        AnnotationsSRArrivals.archive(added.unitedAnnotations)
    }
}

/// What one -addFilesDescribedInDictionaries: added: the images, by the AE
/// title that made them, those it added or re-read (complete) and those it
/// filled; the new studies; the reports it could not read. The arrays exist
/// only when the caller wants them returned, as before.
final class DicomDatabaseImportBatch {
    var rejectedReports = 0
    let newStudies = NSMutableArray()
    /// The studies it filled for the first time: the new ones, and those that
    /// had only the marker an albums file leaves.
    var filledStudies: [DicomStudy] = []
    var newStudy = false
    /// The studies that kept a report edited after the SR that came: it is
    /// archived again once these are saved.
    var editedReports: [DicomStudy] = []
    /// The studies that took annotations of an SR earlier than their own: they
    /// are archived again once these are saved.
    var unitedAnnotations: [DicomStudy] = []
    let addedImageObjects: NSMutableArray?
    let completeAddedImageObjects: NSMutableArray?
    let addedImagesPerCreatorUID: NSMutableDictionary?
    let completeAddedImagesPerCreatorUID: NSMutableDictionary?
    /// The images it wrote, new or written again, whether or not the caller
    /// wants them returned: the key object selections are matched among them.
    var indexedImages: [DicomImage] = []
    /// The studies with images it read again, for their fields.
    var rereadStudies: Set<DicomStudy> = []
    /// The comments of studies and series that it took from the files.
    let copiedComments = CopiedComments()

    init(returnArray: Bool, capacity: Int) {
        addedImageObjects = returnArray ? NSMutableArray(capacity: capacity) : nil
        completeAddedImageObjects = returnArray ? NSMutableArray(capacity: capacity) : nil
        addedImagesPerCreatorUID = returnArray ? NSMutableDictionary() : nil
        completeAddedImagesPerCreatorUID = returnArray ? NSMutableDictionary() : nil
    }

    /// Publish only after all frames of this file survived indexing.
    func include(_ file: DicomDatabaseImportBatch) {
        newStudy = newStudy || file.newStudy
        rejectedReports += file.rejectedReports
        newStudies.addObjects(from: file.newStudies as [AnyObject])
        filledStudies.append(contentsOf: file.filledStudies)
        editedReports.append(contentsOf: file.editedReports)
        indexedImages.append(contentsOf: file.indexedImages)
        rereadStudies.formUnion(file.rereadStudies)
        copiedComments.include(file.copiedComments)
        for complete in [false, true] {
            let images = complete ? file.completeAddedImageObjects : file.addedImageObjects
            let target = complete ? completeAddedImageObjects : addedImageObjects
            if let images { target?.addObjects(from: images as [AnyObject]) }
            let groups = complete ? file.completeAddedImagesPerCreatorUID : file.addedImagesPerCreatorUID
            guard let groups else { continue }
            for (key, value) in groups {
                guard let images = value as? [Any] else { continue }
                for case let image as DicomImage in images {
                    addImage(image, forCreator: key as? String, complete: complete)
                }
            }
        }
    }

    /// Adds the image to the list of its creator, made on first use.
    func addImage(_ image: DicomImage?, forCreator creator: String?, complete: Bool) {
        let dictionary = complete ? completeAddedImagesPerCreatorUID : addedImagesPerCreatorUID
        var images = creator.flatMap { dictionary?.object(forKey: $0) } as? NSMutableArray
        if images == nil {
            let made = NSMutableArray()
            images = made
            if let dictionary {
                if let creator {
                    dictionary.setObject(made, forKey: creator as NSString)
                } else { // -setObject:forKey: raised on a nil key
                    _ = dictionary.perform(#selector(NSMutableDictionary.setObject(_:forKey:)), with: made, with: nil)
                }
            }
        }
        DicomDatabaseObjC.add(image, to: images)
    }
}

/// The cancellation of an import while it writes the rows of its files. A pass
/// that was cancelled before then still writes, whole, what it was given.
final class ImportInterruption {
    private var thread: Thread?
    private(set) var happened = false

    func watch(_ thread: Thread) {
        self.thread = thread.isCancelled ? nil : thread
        happened = false
    }

    /// Whether the rows of a file stop here, asked before each of its frames.
    func stops() -> Bool {
        if thread?.isCancelled == true { happened = true }
        return happened
    }
}

/// The study, the series and the identifiers of the file read last, which the
/// next file of the same study and series reuses.
final class DicomDatabaseImportCursor {
    /// The image rows of each series the batch has met, see imageRows(of:cursor:).
    var imageRows: [NSManagedObjectID: [DicomDatabaseImportImageKey: DicomImage]] = [:]
    /// Whether each series asked about has an image the database holds a copy
    /// of, see isLinkToStoredSeries(_:cursor:dataDirPath:).
    var storedSeries: [NSManagedObjectID: Bool] = [:]
    /// The studies without an identifier by the instances they have, see
    /// unnamedStudy(holding:among:cursor:).
    var unnamedStudies: [String: DicomStudy]?
    /// In a rebuild, the rows of the batch's files by what names each file, see readFiledRows(of:into:).
    var filedRows: [DeleteQueueRules.IndexName: [ImportMatching.FiledRow]] = [:]
    /// The fields of each study and series that the batch corrected, see takeCorrections.
    var correctedFields: [NSManagedObjectID: Set<String>] = [:]
    var study: DicomStudy?
    var series: NSManagedObject?
    var studyID: String?
    var patientUID: String?
    var seriesID: String?
    var newObject = false
    var newFile: String?
    /// Whether a row names it, and whether one that already had its image keeps another file.
    var newFileIsNamed = false, newFileIsRedundant = false
    /// It is imported from outside the data folder, and left there. A file the
    /// app itself changed where it is (Modify DICOM) is not: what it says now is
    /// the edit.
    var newFileIsLinked = false
    /// The file being read is an SR of the app and not an edit made just now: it
    /// can be a version older than the stored one.
    var comparesVersion = false
    /// What becomes of that SR over each stored file it was compared with, see
    /// ownReportArrival(over:seriesDescription:cursor:).
    var ownReportArrivals: [String: OwnReportArrival] = [:]
}

/// One row of a series: an instance, and the frame of a multi-frame file.
struct DicomDatabaseImportImageKey: Hashable {
    let sopInstanceUID: String
    let frame: Int32
}

/// The Study Instance UIDs of the studies a batch can meet, each with its place
/// in the array of those studies. A study without a UID has its place and no name.
final class DicomDatabaseImportStudyUIDs {
    private var places: [String: [Int]] = [:]
    private var count = 0
    /// Those of an empty UID when the batch began.
    private(set) var unnamed: [DicomStudy] = []

    init(_ studies: NSArray) {
        for case let study as DicomStudy in studies {
            append(study.studyInstanceUID)
            if study.studyInstanceUID?.isEmpty == true { unnamed.append(study) }
        }
    }

    func append(_ uid: Any?) {
        if let uid = uid as? String { places[uid, default: []].append(count) }
        count += 1
    }

    /// The first study of this UID, or NSNotFound.
    func first(_ uid: Any?) -> Int { all(uid).first ?? NSNotFound }

    func all(_ uid: Any?) -> [Int] {
        guard let uid = uid as? String else { return [] }
        return places[uid] ?? []
    }
}

/// The preferences an import reads once.
struct DicomDatabaseImportSettings {
    let combineProjectionSeries: Bool
    let combineProjectionSeriesMode: Int
    let commentsAutoFill: Bool
    let deleteFileListener: Bool
    let commentField: String?
    let commentsAutoFillSeriesLevel: Bool
    let commentsAutoFillStudyLevel: Bool
}

extension DicomFileIndexer {
    /// The indexer the selectors of DicomDatabase use, with the process graph:
    /// Objective-C code and plugins reach those selectors, and the graph does not.
    static func process(_ database: DicomDatabase) -> DicomFileIndexer {
        DicomFileIndexer(database: database, processGraph: ProcessGraph.process)
    }
}

// The selectors of the category, which Objective-C code, plugins and the
// override of RemoteDicomDatabase reach on the database. They are dynamic, and
// each variant with fewer arguments goes on to the next through the database,
// so that a subclass that overrides the last one sees every file once; the
// last ones forward to the indexer.
@objc(Import) @implementation extension DicomDatabase {

    func addFiles(atPaths paths: [Any]!) -> [Any]! {
        return self.addFiles(atPaths: paths, postNotifications: true)
    }

    func addFiles(atPaths paths: [Any]!, postNotifications: Bool) -> [Any]! {
        return self.addFiles(atPaths: paths, postNotifications: postNotifications, dicomOnly: DicomFileIndexer.process(self).preferences[DatabasePreferences.onlyDICOM], rereadExistingItems: false)
    }

    func addFiles(atPaths paths: [Any]!, postNotifications: Bool, dicomOnly: Bool, rereadExistingItems: Bool) -> [Any]! {
        return self.addFiles(atPaths: paths, postNotifications: postNotifications, dicomOnly: dicomOnly, rereadExistingItems: rereadExistingItems, generatedByOsiriX: false)
    }

    func addFiles(atPaths paths: [Any]!, postNotifications: Bool, dicomOnly: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool) -> [Any]! {
        return self.addFiles(atPaths: paths, postNotifications: postNotifications, dicomOnly: dicomOnly, rereadExistingItems: rereadExistingItems, generatedByOsiriX: generatedByOsiriX, returnArray: true)
    }

    func addFiles(atPaths paths: [Any]!, postNotifications: Bool, dicomOnly: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool, returnArray: Bool) -> [Any]! {
        return self.addFiles(atPaths: paths, postNotifications: postNotifications, dicomOnly: dicomOnly, rereadExistingItems: rereadExistingItems, generatedByOsiriX: generatedByOsiriX, importedFiles: false, returnArray: returnArray)
    }

    func addFiles(atPaths paths: [Any]!, postNotifications: Bool, dicomOnly: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool, importedFiles: Bool, returnArray: Bool) -> [Any]! {
        return DicomFileIndexer.process(self).addFiles(atPaths: paths as NSArray?, postNotifications: postNotifications, dicomOnly: dicomOnly, rereadExistingItems: rereadExistingItems,
                                                                                  generatedByOsiriX: generatedByOsiriX, importedFiles: importedFiles, returnArray: returnArray, unindexedPaths: nil) as? [Any]
    }

    func addFilesDescribed(inDictionaries dicomFilesArray: [Any]!, postNotifications: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool) -> [Any]! {
        return self.addFilesDescribed(inDictionaries: dicomFilesArray, postNotifications: postNotifications, rereadExistingItems: rereadExistingItems, generatedByOsiriX: generatedByOsiriX, returnArray: true)
    }

    func addFilesDescribed(inDictionaries dicomFilesArray: [Any]!, postNotifications: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool, returnArray: Bool) -> [Any]! {
        return self.addFilesDescribed(inDictionaries: dicomFilesArray, postNotifications: postNotifications, rereadExistingItems: rereadExistingItems, generatedByOsiriX: generatedByOsiriX, importedFiles: false, returnArray: returnArray)
    }

    func addFilesDescribed(inDictionaries dicomFilesArray: [Any]!, postNotifications: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool, importedFiles: Bool, returnArray: Bool) -> [Any]! {
        return DicomFileIndexer.process(self).addDescribedFiles(dicomFilesArray, postNotifications: postNotifications, rereadExistingItems: rereadExistingItems,
                                                                                           generatedByOsiriX: generatedByOsiriX, importedFiles: importedFiles, returnArray: returnArray)
    }
}
