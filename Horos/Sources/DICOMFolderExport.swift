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

/// What an export of DICOM files to a folder is asked for.
struct DICOMFolderExportRequest: Sendable {
    /// The folder the patient folders go into.
    var location: String
    /// The files, in step with `objects`.
    var files: [String]
    /// The database images of the files.
    var objects: [NSManagedObjectID]
    /// A DICOMDIR tree per patient folder; the preference when nil.
    var addDICOMDIR: Bool?
    /// The output chosen before the export starts, including any protection.
    var packaging: DICOMExportPackage
    /// Only the export panel splits a selection. Other callers expect a single archive.
    var oneZIPPerPatient = false
    /// The fields the folders are named after, as the export sheet accepted them
    /// (patient, study, series); nil for the usual names.
    var folderNaming: [String: Int]?
    /// The folder tree of the export sheet: 0 for patient, study and series folders.
    var folderTreeTag: Int
    /// The compression of the export sheet: 1 compresses, 2 decompresses the DICOM files.
    var compressionTag: Int
    /// No alert for the errors the caller reports itself.
    var quietErrors = false
    /// The count of exported files and the destination shown at the end.
    var showCompletion = false
    var includePortableViewer = false
}

/// What an export to a folder did.
struct DICOMFolderExportResult: Sendable {
    /// The patient folder each exported file went to, once per file, in order.
    var patientFolderNames: [String] = []
    var error: NSError?
}

/// The export of DICOM files to a folder: patient, study and series folders
/// (or a DICOMDIR tree), named by IsiXDatabase's ExportNaming or the fields
/// the export sheet chose, compressed or decompressed by the database, indexed
/// in a DICOMDIR per patient folder, and optionally packed into ZIP archives.
/// It runs on the calling thread; on the main thread it shows its progress.
final class DICOMFolderExport: Sendable {
    private let preferences: any PreferenceStore
    private let archiver: ProtectedZipArchiver

    init(preferences: any PreferenceStore = PreferencesSource.process.preferences, archiver: ProtectedZipArchiver = ProtectedZipArchiver()) {
        self.preferences = preferences
        self.archiver = archiver
    }

    /// The export of `request` from the databases its images are of, the one
    /// the browser shows and those a search brought rows from: themselves on
    /// the main thread, private-queue ones elsewhere. The caller has already
    /// captured the password. A later panel may be editing a new one.
    func run(_ request: DICOMFolderExportRequest, for browser: BrowserController) -> DICOMFolderExportResult {
        var result = DICOMFolderExportResult()
        var databases = Self.databases(of: request.objects)
        if databases.isEmpty, let shown = browser.database { databases = [shown] }
        if !Thread.isMainThread { databases = databases.compactMap { $0.privateQueueIndependentDatabase() as? DicomDatabase } }
        if !databases.isEmpty {
            result = run(request, in: databases)
        }
        return result
    }

    /// The databases the images are of, each once.
    static func databases(of images: [NSManagedObjectID]) -> [DicomDatabase] {
        // One lookup for each store, not for each image.
        let stores = FederatedListOrigins.grouped(images) { $0.persistentStore }
        return FederatedListOrigins.kept(rows: stores) { $0.rows.first.flatMap(databaseOfRow) }
    }

    /// The export of `request`, on the queue of `database`.
    func run(_ request: DICOMFolderExportRequest, in database: DicomDatabase) -> DICOMFolderExportResult {
        run(request, in: [database])
    }

    /// The export of `request`, on the queues of `databases`, all at once: the
    /// images of all of them go to one destination, published whole or not.
    private func run(_ request: DICOMFolderExportRequest, in databases: [DicomDatabase]) -> DICOMFolderExportResult {
        let outcome = Outcome()
        Self.perform(on: databases[...]) {
            if let exception = HorosObjCException.caught({ self.export(request, databases: databases, into: outcome) }) {
                BrowserObjC.log(exception, stack: true, "-[BrowserController exportDICOMFileInt:]")
                let error = Self.incompleteExportError(reason: exception.reason)
                outcome.publication?.withdraw()
                outcome.result.patientFolderNames = []
                outcome.result.error = error
                if !request.quietErrors { Self.presentError(error) }
            }
        }
        return outcome.result
    }

    /// Runs `body` inside the queue of every database.
    static func perform(on databases: ArraySlice<DicomDatabase>, _ body: () -> Void) {
        guard let database = databases.first else { return body() }
        database.performBlockAndWait { perform(on: databases.dropFirst(), body) }
    }

    /// The result as the export fills it: an object, not a value passed inout,
    /// because an Objective-C exception may unwind through the export, and an
    /// unwound inout access would be left open.
    private final class Outcome {
        var result = DICOMFolderExportResult()
        /// Here, and not in the export alone, for `run` to withdraw it after an
        /// exception: unwound references are never released.
        var publication: ExportPublication?
    }

    // MARK: Export

    private func export(_ request: DICOMFolderExportRequest, databases: [DicomDatabase], into outcome: Outcome) {
        let location = request.location
        // Any of them compresses the copies, which are of no database.
        let database = databases.first
        // A file promise captured the DICOMDIR choice before the drop.
        let addDICOMDIR = request.includePortableViewer || (request.addDICOMDIR ?? preferences[ApplicationPreferences.addDICOMDIRForExport])
        let zipExport = request.packaging != .folders
        func fail(_ error: NSError) {
            // Before the message, which may stay on screen until the application quits.
            outcome.publication?.withdraw()
            outcome.result.patientFolderNames = []
            outcome.result.error = error
            if !request.quietErrors && error.code != NSUserCancelledError { Self.presentError(error) }
        }
        guard let selection = Self.resolve(request, in: databases) else {
            fail(Self.incompleteExportError(reason: CocoaError(.fileReadNoSuchFile).localizedDescription))
            return
        }
        let paths = selection.paths, images = selection.images
        if case .protectedZIP(let password, _) = request.packaging, password.isEmpty {
            fail(Self.incompleteExportError(reason: NSLocalizedString("Use Export to DICOM Files to set an encryption password before exporting encrypted files.", comment: "")))
            return
        }
        let publication: ExportPublication
        let cleartext: URL
        do {
            publication = try ExportPublication(directory: location)
            outcome.publication = publication
            if zipExport {
                cleartext = ExportWorkspace.cleartext.location()
                try FileManager.default.createDirectory(at: cleartext, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            } else { cleartext = publication.staging }
        } catch { fail(error as NSError); return }
        defer { if zipExport { try? FileManager.default.removeItem(at: cleartext) } }
        var replacements = Set<String>()
        let customFolderNaming = request.folderNaming.flatMap { addDICOMDIR ? nil : ExportFolderNaming(options: $0 as NSDictionary) }
        let componentLimit = addDICOMDIR ? 8 : 0
        let compresses = request.compressionTag == 1 || request.compressionTag == 2
        var previousSeries = -1, serieCount = 0

        let splash: ExportSplash? = Thread.isMainThread ? MainActor.assumeIsolated { ExportSplash(count: paths.count) } : nil

        var filesToCompress: [String] = []
        var exportAborted = false
        var exportError: NSError?
        var exportedPaths = Set<String>()
        var renames: [(oldName: String, newName: String)] = []
        var reviewedPatientFolders = Set<String>()
        // In the order they were first used: what is indexed and packaged afterwards.
        var patientFolders: [String] = []
        var archives = DICOMExportArchives(perPatient: request.oneZIPPerPatient)
        // Those merged with a folder that had the portable viewer.
        var viewerFolders = Set<String>()
        // Those merged with a folder that had a DICOMDIR, in an export that asks
        // for none: it is written again, or it would not list the new images.
        var indexedFolders: [String] = []
        let folderClaims = ExportFolderClaims()
        let files = FileManager.default

        if let exception = HorosObjCException.caught({
            var i = 0
            while i < paths.count {
                defer { i += 1 }
                let image = images[i]
                let source = paths[i]
                let series = image.series
                let study = series?.study
                var pathExtension = (source as NSString).pathExtension
                if image.fileType()?.hasPrefix("DICOM") ?? false {
                    pathExtension = "dcm"
                }
                if pathExtension.isEmpty { pathExtension = "dcm" }

                var tempPath = (cleartext.path as NSString).appendingPathComponent(ExportNaming.patientFolder(name: study?.name, addDICOMDIR: addDICOMDIR))
                if let customFolderNaming {
                    tempPath = (cleartext.path as NSString).appendingPathComponent(Self.configuredPatientFolder(of: study, naming: customFolderNaming))
                }

                // Two patients of this export may come to the same folder name:
                // the later one gets a numbered sibling, as studies and series do.
                let patientSource = Self.identity(study?.patientUID, study?.studyInstanceUID, of: study)
                tempPath = folderClaims.folder(source: patientSource, proposed: tempPath, componentLimit: componentLimit)

                outcome.result.patientFolderNames.append((tempPath as NSString).lastPathComponent)

                // Never edit an existing folder while the export is incomplete.
                // A ZIP must never absorb a pre-existing folder.
                if reviewedPatientFolders.insert(tempPath).inserted {
                    do {
                        let name = (tempPath as NSString).lastPathComponent
                        let previous = try publication.destinationForItem(named: name)
                        if !zipExport && files.fileExists(atPath: previous.path) {
                            let choice = Self.confirmExistingFolder(previous.path)
                            guard let merge = choice else { exportAborted = true; break }
                            guard (try files.attributesOfItem(atPath: previous.path)[.type] as? FileAttributeType) == .typeDirectory else {
                                throw CocoaError(.fileWriteFileExists)
                            }
                            if merge {
                                try PortableMedia.checkTree(previous)
                                try files.copyItem(atPath: previous.path, toPath: tempPath)
                                // A DICOMDIR refuses the files of the viewer: they leave the
                                // copy, and are installed again once it is written.
                                if addDICOMDIR, try PortableMedia.removeInstalled(from: URL(fileURLWithPath: tempPath)) {
                                    viewerFolders.insert(tempPath)
                                }
                                if !addDICOMDIR, files.fileExists(atPath: (tempPath as NSString).appendingPathComponent("DICOMDIR")) {
                                    indexedFolders.append(tempPath)
                                }
                            }
                            replacements.insert(name)
                        }
                    } catch { exportError = error as NSError; exportAborted = true; break }
                    patientFolders.append(tempPath)
                    if zipExport { archives.add(folder: tempPath, patient: patientSource) }
                }
                if !files.fileExists(atPath: tempPath) {
                    do {
                        try files.createDirectory(atPath: tempPath, withIntermediateDirectories: true, attributes: nil)
                    } catch let failure {
                        exportError = failure as NSError
                        exportAborted = true
                        break
                    }
                }
                // A DICOMDIR lists only files whose names, with those of their
                // folders, are file IDs.
                let fileIDs = addDICOMDIR || indexedFolders.contains(tempPath)
                if request.includePortableViewer {
                    tempPath = (tempPath as NSString).appendingPathComponent("DICOM")
                    do { try files.createDirectory(atPath: tempPath, withIntermediateDirectories: true) }
                    catch { exportError = error as NSError; exportAborted = true; break }
                }

                if request.folderTreeTag == 0 {
                    tempPath = (tempPath as NSString).appendingPathComponent(
                        ExportNaming.studyFolder(name: study?.studyName, id: study?.id, addDICOMDIR: fileIDs))
                    if !fileIDs, let customFolderNaming, let study {
                        let component = customFolderNaming.studyFolder(name: study.studyName, studyID: study.id, uid: study.studyInstanceUID,
                                                                       identity: study.objectID.uriRepresentation().absoluteString)
                        tempPath = ((tempPath as NSString).deletingLastPathComponent as NSString).appendingPathComponent(component)
                    }

                    // Two studies of this export never share a folder: the later
                    // one gets a numbered sibling. Older content was settled at
                    // the patient folder.
                    let studySource = Self.identity(study?.studyInstanceUID, of: study)
                    tempPath = folderClaims.folder(source: studySource, proposed: tempPath, componentLimit: fileIDs ? 8 : 0)

                    // Find the DICOM-STUDY folder
                    if !files.fileExists(atPath: tempPath) {
                        do {
                            try files.createDirectory(atPath: tempPath, withIntermediateDirectories: true, attributes: nil)
                        } catch let failure {
                            exportError = failure as NSError
                            exportAborted = true
                            break
                        }
                    }

                    let seriesNumber = series?.id ?? NSNumber(value: 0)
                    tempPath = (tempPath as NSString).appendingPathComponent(
                        ExportNaming.seriesFolder(name: series?.name, number: seriesNumber.stringValue, addDICOMDIR: fileIDs))
                    if !fileIDs, let customFolderNaming, let series {
                        let component = customFolderNaming.seriesFolder(name: series.name, number: series.id, uid: series.seriesInstanceUID,
                                                                        identity: series.objectID.uriRepresentation().absoluteString)
                        tempPath = ((tempPath as NSString).deletingLastPathComponent as NSString).appendingPathComponent(component)
                    }

                    // The database splits one DICOM series into several, one per
                    // multi-frame file for instance: those go back into one
                    // folder. Different DICOM series under one name get numbered
                    // siblings.
                    let seriesSource = Self.identity(series?.seriesDICOMUID, series?.seriesInstanceUID, of: series)
                    tempPath = folderClaims.folder(source: seriesSource, proposed: tempPath, componentLimit: fileIDs ? 8 : 0)

                    // Find the DICOM-SERIE folder
                    if !files.fileExists(atPath: tempPath) {
                        do {
                            try files.createDirectory(atPath: tempPath, withIntermediateDirectories: true, attributes: nil)
                        } catch let failure {
                            exportError = failure as NSError
                            exportAborted = true
                            break
                        }
                    }
                }

                let imageNo = image.instanceNumber?.int32Value ?? 0
                let seriesID = Int(series?.id?.int32Value ?? 0)
                if previousSeries != seriesID {
                    previousSeries = seriesID
                    serieCount += 1
                }
                let count32 = Int32(truncatingIfNeeded: serieCount)
                // What is not DICOM is in no DICOMDIR, and opens by its extension.
                let fileID = addDICOMDIR || (fileIDs && image.fileType()?.hasPrefix("DICOM") ?? false)
                var dest = ExportNaming.imageFile(folder: tempPath, seriesCount: count32, imageNumber: imageNo, pathExtension: pathExtension,
                                                  addDICOMDIR: fileID)
                var attempt: Int32 = 2
                while Self.nameIsTaken(dest) {
                    dest = ExportNaming.imageFile(folder: tempPath, seriesCount: count32, imageNumber: imageNo, pathExtension: pathExtension,
                                                  addDICOMDIR: fileID, attempt: attempt)
                    attempt += 1
                }

                do {
                    // No thread writes a mark in a file while it is copied. The lock
                    // is the whole process's: it is left between the files, and never
                    // held at a question, which the main thread has to be free for.
                    try HorosObjCException.lockedThrowing(DicomStudy.dbModifyLock()) {
                        try BrowserController.horos_copyFile(forPublication: source, toPath: dest)
                    }
                    guard Self.matchesRecord(image, copy: dest) else {
                        exportError = Self.incompleteExportError(reason: CocoaError(.fileReadCorruptFile).localizedDescription)
                        exportAborted = true
                        break
                    }
                } catch let failure {
                    let copyError = objcReportedError(failure)
                    NSLog("***** %@", copyError.map { String(describing: $0) } ?? "(null)")
                    NSLog("***** src = %@", source)
                    NSLog("***** dst = %@", dest)
                    exportError = copyError ?? NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                                                       userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("The destination for the DICOM export could not be determined.", comment: "")])
                    exportAborted = true
                    break
                }
                exportedPaths.insert(dest)

                // A DICOMDIR references the actual file IDs. Renaming the
                // first collision later could claim another series' file ID.
                let firstName = ExportNaming.imageFile(folder: tempPath, seriesCount: count32, imageNumber: imageNo, pathExtension: pathExtension,
                                                       addDICOMDIR: fileID)
                // Only the image of a pair may have the first name, left there
                // by an earlier export: it goes with a header of another name.
                if !fileID && attempt != 2 && files.fileExists(atPath: firstName) {
                    renames.append((oldName: firstName,
                                    newName: ExportNaming.imageFile(folder: tempPath, seriesCount: count32, imageNumber: imageNo, pathExtension: pathExtension,
                                                                    addDICOMDIR: fileID, attempt: 1)))
                }

                if compresses && (image.fileType()?.hasPrefix("DICOM") ?? false) {
                    filesToCompress.append(dest)
                }

                if pathExtension == "hdr" { // ANALYZE -> COPY IMG
                    do {
                        try HorosObjCException.lockedThrowing(DicomStudy.dbModifyLock()) {
                            try files.copyItem(at: URL(fileURLWithPath: source).deletingPathExtension().appendingPathExtension("img"),
                                               to: URL(fileURLWithPath: dest).deletingPathExtension().appendingPathExtension("img"))
                        }
                    } catch { exportError = error as NSError; exportAborted = true; break }
                }

                if let splash { MainActor.assumeIsolated { splash.step() } }
                Thread.current.progress = CGFloat(Float(i) / Float(paths.count))
                Thread.current.status = BrowserObjC.singularPlural(paths.count - i, NSLocalizedString("file", comment: ""), NSLocalizedString("files", comment: ""))

                let aborted = splash.map { splash in MainActor.assumeIsolated { splash.aborted } } ?? false
                if aborted || Thread.current.isCancelled {
                    i = paths.count
                    exportAborted = true
                }
            }
        }) {
            BrowserObjC.log(exception, stack: true, "-[BrowserController exportDICOMFileInt:]")
            exportAborted = true
            exportError = Self.incompleteExportError(reason: exception.reason)
        }

        // Once for each first file. Merged with an earlier export, the folder may
        // have the new name already: the file then keeps its own, as good.
        for rename in renames where !Self.nameIsTaken(rename.newName) {
            do {
                try files.moveItem(atPath: rename.oldName, toPath: rename.newName)
                if let image = Self.pairedImage(of: rename.oldName), let renamed = Self.pairedImage(of: rename.newName),
                   files.fileExists(atPath: image) {
                    try files.moveItem(atPath: image, toPath: renamed)
                }
            } catch let failure {
                if exportError == nil { exportError = failure as NSError }
                exportAborted = true
                break
            }
            if exportedPaths.remove(rename.oldName) != nil {
                exportedPaths.insert(rename.newName)
            }
            for index in filesToCompress.indices where BrowserObjC.literallyEqual(filesToCompress[index], rename.oldName) {
                filesToCompress[index] = rename.newName
            }
        }

        // Close the progress window.
        if let splash { MainActor.assumeIsolated { splash.close() } }

        if let exportError { fail(exportError); return }
        if exportAborted || Thread.current.isCancelled { fail(CocoaError(.userCancelled) as NSError); return }

        #if !OSIRIX_LIGHT
        if !filesToCompress.isEmpty && !exportAborted && compresses {
            do {
                try BrowserController.horos_processFiles(atPaths: filesToCompress, in: database,
                                                         mode: Int32(request.compressionTag == 1 ? Compress : Decompress))
            } catch let failure {
                fail(objcReportedError(failure) ?? Self.incompleteExportError(reason: nil))
                return
            }
        }

        // The files of this export that a DICOMDIR does not list, as DCMTK takes
        // no instance of a private class: exported all the same, and said once.
        var unlisted = Set<String>()
        // A DICOMDIR per patient folder, so that dcmkdir scans the exported
        // folders only, not the rest of the destination.
        if addDICOMDIR && !exportAborted {
            for tempPath in patientFolders {
                Thread.current.status = NSLocalizedString("Writing DICOMDIR...", comment: "")
                do {
                    unlisted.formUnion(try BrowserController.horos_createDicomDir(atDir: tempPath).keys.map { tempPath + "/" + $0 })
                } catch let failure {
                    fail(objcReportedError(failure) ?? Self.incompleteExportError(reason: nil))
                    return
                }
            }
        }
        // The images are exported even if a DICOMDIR that nobody asked for cannot
        // be written, as when the folder has other files: that is then said.
        var outdatedIndexes: [(folder: String, error: NSError)] = []
        for folder in indexedFolders {
            Thread.current.status = NSLocalizedString("Writing DICOMDIR...", comment: "")
            let name = (folder as NSString).lastPathComponent
            do {
                switch try Self.updateDicomDir(at: folder, previous: publication.destinationForItem(named: name)) {
                case .success(let refused): unlisted.formUnion(refused.keys.map { folder + "/" + $0 })
                case .failure(let error): outdatedIndexes.append((name, error as NSError))
                }
            } catch { fail(error as NSError); return }
        }
        unlisted.formIntersection(exportedPaths)
        #else
        let unlisted = Set<String>()
        #endif
        let exportedCount = exportedPaths.filter { files.fileExists(atPath: $0) }.count

        guard exportedCount > 0, exportedCount == exportedPaths.count else {
            fail(Self.incompleteExportError(reason: nil))
            return
        }
        do {
            for folder in patientFolders where request.includePortableViewer || viewerFolders.contains(folder) {
                let paths = exportedPaths.filter { $0.hasPrefix(folder + "/") && !unlisted.contains($0) }
                try Self.installPortableViewer(at: folder, expected: paths, cancelled: { Thread.current.isCancelled })
            }
            if zipExport && !exportAborted && !patientFolders.isEmpty {
                try archives.stage(in: publication, combinedPath: folderClaims.archivePath(forFolders:),
                                   cancelled: { Thread.current.isCancelled }) { folders, destination in
                    if case .protectedZIP(let password, let strongEncryption) = request.packaging {
                        try Self.archive(folders, to: destination, password: password,
                                         strongEncryption: strongEncryption, hidingNames: true, deletingSources: true,
                                         showGUI: !request.quietErrors, archiver: archiver)
                    } else {
                        try Self.archive(folders, to: destination, password: nil, deletingSources: true,
                                         showGUI: !request.quietErrors, archiver: archiver)
                    }
                }
            }
            try publication.publish(replacing: replacements, cancelled: { Thread.current.isCancelled })
        } catch let error as ExportPublication.PreviousContentsLeft {
            // The export itself is complete: its folders stay in the result.
            outcome.result.error = error as NSError
            NSLog("%@", error.localizedDescription)
            if !request.quietErrors { Self.presentError(error as NSError, guided: false) }
        } catch { fail(error as NSError); return }
        #if !OSIRIX_LIGHT
        if !request.quietErrors {
            for index in outdatedIndexes { Self.presentOutdatedIndex(of: index.folder, error: index.error) }
            if !unlisted.isEmpty { Self.presentUnlistedFiles(count: unlisted.count) }
        }
        #endif
        if !exportAborted && !Thread.current.isCancelled && exportedCount > 0 && request.showCompletion {
            Self.presentCompletion(count: exportedCount, location: location)
        }
    }

    /// The database drops IDs it cannot resolve. Verify each pairing before
    /// combining the records of a multiframe file into one copy.
    private static func resolve(_ request: DICOMFolderExportRequest, in databases: [DicomDatabase]) -> (paths: [String], images: [DicomImage])? {
        guard !request.files.isEmpty, request.files.count == request.objects.count,
              let images = images(withIDs: request.objects, in: databases),
              images.count == request.objects.count else { return nil }
        var selected: (paths: [String], images: [DicomImage]) = ([], [])
        var first: [[UInt16]: DicomImage] = [:]
        for (index, image) in images.enumerated() {
            let path = request.files[index]
            guard !path.isEmpty, !image.isDeleted, image.objectID == request.objects[index] else { return nil }
            let key = Array(path.utf16)
            if let previous = first[key] {
                if image.fileType()?.hasPrefix("DICOM") == true || previous.fileType()?.hasPrefix("DICOM") == true {
                    guard image.fileType() == previous.fileType(), image.sopInstanceUID() == previous.sopInstanceUID() else { return nil }
                }
                continue
            }
            first[key] = image
            selected.paths.append(path)
            selected.images.append(image)
        }
        return selected
    }

    /// The images `ids` name, in their order, each read in the database whose
    /// store holds it; without those no database has.
    private static func images(withIDs ids: [NSManagedObjectID], in databases: [DicomDatabase]) -> [DicomImage]? {
        if databases.count == 1 { return databases[0].objects(withIDs: ids) as? [DicomImage] }
        var found: [NSManagedObjectID: DicomImage] = [:]
        for database in databases {
            let coordinator = database.managedObjectContext?.persistentStoreCoordinator
            let own = ids.filter { $0.persistentStore?.persistentStoreCoordinator === coordinator }
            for case let image as DicomImage in database.objects(withIDs: own) ?? [] { found[image.objectID] = image }
        }
        return ids.compactMap { found[$0] }
    }

    /// An external path may have been reused after indexing. Check the
    /// staged bytes, before transcoding or packaging. Compare the same packed
    /// identity as the index, including for legacy UIDs and multiframe files.
    private static func matchesRecord(_ image: DicomImage, copy path: String) -> Bool {
        guard image.fileType()?.hasPrefix("DICOM") == true else { return true }
        return autoreleasepool {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let file = try? IsiXDCMTKFile.file(atPath: path) else { return false }
            let uid = dicomFileString(file.dataset.string(forTag: DicomFileTag.sopInstanceUID), .isoLatin1)
            let recorded = image.compressedSopInstanceUID
            guard let uid, uid.length > 0 else { return recorded?.isEmpty ?? true }
            guard let recorded else { return false }
            return (recorded as NSData).isEqual(toSopInstanceUID: DicomImage.sopInstanceUIDEncode(uid as String))
        }
    }

    /// The .img beside a .hdr: an Analyze or NIfTI volume in two files, which
    /// open only under one name. Nil for any other file.
    private static func pairedImage(of path: String) -> String? {
        let path = path as NSString
        return path.pathExtension == "hdr" ? (path.deletingPathExtension as NSString).appendingPathExtension("img") : nil
    }

    /// Whether a file, or the image that would go with it, has the name.
    private static func nameIsTaken(_ path: String) -> Bool {
        let files = FileManager.default
        return files.fileExists(atPath: path) || pairedImage(of: path).map { files.fileExists(atPath: $0) } ?? false
    }

    static func installPortableViewer(at folder: String, expected: Set<String>, cancelled: () -> Bool) throws {
        let indexed = NSMutableArray()
        DicomDirParser((folder as NSString).appendingPathComponent("DICOMDIR")).parseArray(indexed)
        try PortableMedia.install(from: Bundle.main.resourceURL, into: URL(fileURLWithPath: folder),
                                  indexed: indexed as? [String] ?? [], expected: expected, cancelled: cancelled)
    }

    /// Writes again the DICOMDIR of `folder`, the merged copy of `previous`,
    /// without the portable viewer, whose files a DICOMDIR refuses: they come
    /// back from `previous`. Answers the files the DICOMDIR does not list, or why
    /// it stays as it was; throws when the copy is not whole.
    private static func updateDicomDir(at folder: String, previous: URL) throws -> Result<[String: String], any Error> {
        let files = FileManager.default
        let copy = URL(fileURLWithPath: folder)
        let hadViewer = try PortableMedia.removeInstalled(from: copy)
        let written = Result { try BrowserController.horos_createDicomDir(atDir: folder) }
            .mapError { objcReportedError($0) ?? incompleteExportError(reason: nil) as any Error }
        if hadViewer {
            for name in try files.contentsOfDirectory(atPath: previous.path) {
                let item = copy.appendingPathComponent(name)
                if !files.fileExists(atPath: item.path) { try files.copyItem(at: previous.appendingPathComponent(name), to: item) }
            }
        }
        return written
    }

    // MARK: Names

    /// The first identifier that is not empty, else the object's URI: what
    /// tells the patients, studies and series of one export apart.
    private static func identity(_ identifiers: String?..., of object: NSManagedObject?) -> String {
        if let identifier = identifiers.lazy.compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            return identifier
        }
        return object?.objectID.uriRepresentation().absoluteString ?? ""
    }

    /// The patient folder the export's folder naming options give the study.
    static func configuredPatientFolder(of study: DicomStudy?, naming: ExportFolderNaming) -> String {
        naming.patientFolder(name: study?.name, patientID: study?.patientID,
                             identity: identity(study?.patientUID, study?.studyInstanceUID, of: study))
    }

    // MARK: Archive

    /// The items, which share one folder, in one ZIP archive (ProtectedZipArchiver),
    /// with the progress window when asked on the main thread. With `hidingNames`
    /// the archive lists a generic name alone, and needs a password.
    static func archive(_ items: [String], to destination: String, password: String?, strongEncryption: Bool = false,
                        hidingNames: Bool = false, deletingSources: Bool, showGUI: Bool,
                        archiver: ProtectedZipArchiver = ProtectedZipArchiver()) throws {
        if !AppController.hasMacOSXSnowLeopard() && Thread.isMainThread && !(password ?? "").isEmpty {
            MainActor.assumeIsolated { zipEncryptionUnsupportedAlert() }
            throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError, userInfo: nil)
        }
        let progress: ArchiveProgress? = Thread.isMainThread && showGUI ? MainActor.assumeIsolated { ArchiveProgress() } : nil
        defer {
            if let progress { MainActor.assumeIsolated { progress.close() } }
        }
        Thread.current.status = NSLocalizedString("Compressing the files...", comment: "")
        if hidingNames {
            try archiver.archiveHidingNames(items: items, to: destination, password: password, strongEncryption: strongEncryption,
                                            deletingSources: deletingSources)
        } else {
            try archiver.archive(items: items, to: destination, password: password, strongEncryption: strongEncryption,
                                 deletingSources: deletingSources)
        }
    }

    /// The files at the archive's root, with the progress window on the main
    /// thread. An archive that could not be made with all of them is not made,
    /// and an alert says so: the selector of the former SDK that asks for it
    /// answers nothing. Another thread does not wait for the alert, as the main
    /// one may be waiting for that thread.
    static func archiveFlat(_ files: [String], to destination: String, password: String?) {
        if !AppController.hasMacOSXSnowLeopard() && Thread.isMainThread && !(password ?? "").isEmpty {
            MainActor.assumeIsolated { zipEncryptionUnsupportedAlert() }
            return
        }
        let progress: ArchiveProgress? = Thread.isMainThread ? MainActor.assumeIsolated { ArchiveProgress() } : nil
        let result = ProtectedZipArchiver().archiveFlat(files: files, to: destination, password: password)
        if let progress { MainActor.assumeIsolated { progress.close() } }
        guard case .failure(let failure) = result else { return }
        let reason = failure.localizedDescription
        if Thread.isMainThread {
            presentError(incompleteExportError(reason: reason))
        } else {
            onMainRunLoop { presentError(incompleteExportError(reason: reason)) }
        }
    }

    /// Before MacOS 10.6 zip could not encrypt: the archive is not made.
    @MainActor private static func zipEncryptionUnsupportedAlert() {
        _ = HorosAlertPanel.runCritical(title: NSLocalizedString("ZIP Encryption", comment: ""),
                                        message: NSLocalizedString("ZIP encryption requires MacOS 10.6 or higher. The ZIP file will be generated, but NOT encrypted with a password.", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    // MARK: Messages

    static func incompleteExportError(reason: String?) -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("DICOM export could not be completed.", comment: ""),
                           NSLocalizedFailureReasonErrorKey: reason ?? ""])
    }

    /// The question about a folder that is already there. Return answers
    /// Merge, which keeps what the folder has, and Escape answers Cancel; only
    /// a click on Replace deletes, as the panel before is closed with Return.
    @MainActor static func existingFolderQuestion(_ name: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = NSLocalizedString("Export", comment: "")
        alert.informativeText = String(format: NSLocalizedString("A folder already exists. Should I replace it? It will delete the entire content of this folder (%@), or merge the existing content with the new files?", comment: ""), name)
        alert.addButton(withTitle: NSLocalizedString("Merge", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: NSLocalizedString("Replace", comment: "")).hasDestructiveAction = true
        return alert
    }

    /// The answer to `existingFolderQuestion`: true to merge, false to replace
    /// after success, nil to cancel.
    static func mergesExistingFolder(_ response: NSApplication.ModalResponse) -> Bool? {
        switch response {
        case .alertFirstButtonReturn: true
        case .alertThirdButtonReturn: false
        default: nil
        }
    }

    /// True to merge, false to replace after success, nil to cancel.
    static func confirmExistingFolder(_ path: String) -> Bool? {
        let name = (path as NSString).lastPathComponent
        return mergesExistingFolder(onMainRunLoopSync { existingFolderQuestion(name).runModal() })
    }

    /// The count of exported files and the destination, from the main run loop.
    static func presentCompletion(count: Int, location: String) {
        onMainRunLoopSync {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("DICOM export completed", comment: "")
            alert.informativeText = String(format: NSLocalizedString("Exported files: %@\nDestination: %@", comment: ""), String(describing: count), location)
            alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
            alert.runModal()
        }
    }

    /// An export that is complete, but for a folder whose DICOMDIR lists only
    /// the images it had before. From the main run loop.
    static func presentOutdatedIndex(of folder: String, error: NSError) {
        onMainRunLoopSync {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = NSLocalizedString("The DICOMDIR does not list the exported images", comment: "")
            alert.informativeText = [String(format: NSLocalizedString("The images were exported to “%@”, but the DICOMDIR of that folder could not be updated. A program that opens the folder by its DICOMDIR will not show them.", comment: "%@ is the name of the patient folder"), folder),
                                     error.localizedFailureReason ?? error.localizedDescription].joined(separator: "\n\n")
            alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
            alert.runModal()
        }
    }

    /// An export or a medium that is complete, with files that a program that
    /// goes by its DICOMDIR does not show. From the main run loop.
    static func presentUnlistedFiles(count: Int) {
        onMainRunLoopSync {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = NSLocalizedString("Some files are not in the DICOMDIR", comment: "DICOM export and media burning")
            alert.informativeText = String(format: NSLocalizedString("Files the DICOMDIR does not list: %ld. They are included with the others, but a program that opens the folder or the medium by its DICOMDIR will not show them.", comment: "%ld is the number of files"), count)
            alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
            alert.runModal()
        }
    }

    /// The error, with what to check: access to the sources, the destination
    /// folder, free space and cloud providers unless `guided` is false, for an
    /// error that says by itself what to do. From the main run loop.
    static func presentError(_ error: NSError, guided: Bool = true) {
        onMainRunLoopSync {
            let alert = NSAlert(error: error)
            let guidance = NSLocalizedString("Check that the source files are accessible and the destination is a folder you can write to with enough free space. For OneDrive or another cloud provider, make source files available offline and check that the destination provider is available.", comment: "")
            var details: [String] = []
            if !alert.informativeText.isEmpty {
                details.append(alert.informativeText)
            }
            if let reason = error.localizedFailureReason, !reason.isEmpty, (alert.informativeText as NSString).range(of: reason).location == NSNotFound {
                details.append(reason)
            }
            if guided { details.append(guidance) }
            alert.informativeText = details.joined(separator: "\n\n")
            alert.runModal()
        }
    }

    @MainActor static func presentEmptySelection() {
        _ = HorosAlertPanel.runInformational(title: NSLocalizedString("DICOM Export", comment: ""),
                                             message: NSLocalizedString("No exportable files were found in the selection. Select a study, series, or image and check the export options before trying again.", comment: ""),
                                             defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    // MARK: File > Export > DICOM Files

    /// The export sheet (folder naming, DICOMDIR, compression, encryption) for
    /// the thumbnails' or the list's selection, then the export on a thread of
    /// the Activity window. The private SR series are left out unless "Add
    /// ROIs" is on.
    @MainActor static func chooseFolderAndExport(from browser: BrowserController, thumbnails: Bool) {
        let hasSelection = thumbnails ? (browser.horos_oMatrix?.selectedCells.count ?? 0) > 0 : (browser.horos_databaseOutline?.selectedRowIndexes.count ?? 0) > 0
        guard hasSelection else {
            presentEmptySelection()
            return
        }
        let preferences = PreferencesSource.process.preferences

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = NSLocalizedString("Select the location where to export the DICOM files:", comment: "")
        panel.prompt = NSLocalizedString("Choose", comment: "")
        panel.title = NSLocalizedString("Export", comment: "")
        panel.canCreateDirectories = true
        let accessory = browser.horos_exportAccessoryView
        let legacyAccessoryFrame = accessory?.frame ?? .zero
        browser.passwordForExportEncryption = ""
        let folderOptionsView = accessory.map { ExportFolderOptions(legacyView: $0) }
        panel.accessoryView = folderOptionsView
        if preferences[ApplicationPreferences.encryptsExport] { panel.isAccessoryViewDisclosed = true }

        browser.horos_compressionMatrix?.selectCell(withTag: preferences[ApplicationPreferences.exportCompressionMode])

        let panelResult = panel.runModal()
        panel.makeFirstResponder(nil)
        let packaging = panelResult == .OK ? folderOptionsView?.packaging : nil
        browser.passwordForExportEncryption = ""
        let folderOptions = panelResult == .OK ? folderOptionsView?.acceptedOptions() : nil
        accessory?.removeFromSuperview()
        accessory?.frame = legacyAccessoryFrame
        panel.accessoryView = accessory
        guard panelResult == .OK else { return }
        guard let packaging else {
            presentError(incompleteExportError(reason: nil), guided: false)
            return
        }

        let wait = WaitRendering(NSLocalizedString("Preparing the files...", comment: ""))
        wait?.showWindow(browser)
        var selection = SelectedFiles(of: browser, thumbnails: thumbnails, onlyImages: false)
        if !preferences[ApplicationPreferences.addROIsForExport] {
            var kept = selection.objects
            if let exception = HorosObjCException.caught({
                for predicate in ExportSeriesFilter.predicates() {
                    kept = kept.filter { predicate.evaluate(with: $0) }
                }
            }) {
                BrowserObjC.log(exception, stack: true, "-[BrowserController exportDICOMFile:]")
            }
            selection = SelectedFiles(paths: kept.map { ($0 as? DicomImage)?.completePath() ?? "" }, objects: kept)
        }
        wait?.close()

        guard !selection.paths.isEmpty, !selection.objects.isEmpty else {
            presentEmptySelection()
            return
        }
        guard IncompleteStudyMarks.shared.confirmsLeaving(selection.objects, title: NSLocalizedString("Export", comment: "")) else { return }

        let request = DICOMFolderExportRequest(location: panel.url?.path ?? "", files: selection.paths, objects: selection.objects.map(\.objectID),
                                               packaging: packaging, oneZIPPerPatient: folderOptionsView?.oneZIPPerPatient ?? true,
                                               folderNaming: folderOptions?.compactMapValues { ($0 as? NSNumber)?.intValue },
                                               folderTreeTag: browser.horos_folderTree?.selectedTag() ?? 0,
                                               compressionTag: browser.horos_compressionMatrix?.selectedTag() ?? 0,
                                               showCompletion: true, includePortableViewer: folderOptionsView?.includesViewer ?? false)
        let export = DICOMFolderExport(preferences: preferences)
        let count = selection.paths.count
        // A database a search opened lives as long as the list shows its rows:
        // the export holds those it reads until it ends.
        let origins = HeldDatabases(FederatedListOrigins.kept(rows: selection.objects) { FederatedStudySearch.origin(of: $0, besides: browser.database) })
        ActivityThread.startListed(name: NSLocalizedString("Exporting...", comment: ""), configure: { thread in
            thread.status = BrowserObjC.singularPlural(count, NSLocalizedString("file", comment: ""), NSLocalizedString("files", comment: ""))
        }) {
            _ = withExtendedLifetime(origins) { export.run(request, for: browser) }
        }

        preferences.set(browser.horos_compressionMatrix?.selectedTag() ?? 0, for: ApplicationPreferences.exportCompressionMode)
    }
}

/// Databases kept open for a thread. `@unchecked Sendable`: only held, never
/// read through here.
private struct HeldDatabases: @unchecked Sendable {
    private let databases: [DicomDatabase]
    init(_ databases: [DicomDatabase]) { self.databases = databases }
}

/// The error an Objective-C call reported; nil when it failed without one
/// (Swift then throws a placeholder).
func objcReportedError(_ error: Error) -> NSError? {
    let error = error as NSError
    return error.domain == "Foundation._GenericObjCError" ? nil : error
}

/// The files of a browser selection and the database objects they belong to, in step.
struct SelectedFiles {
    var paths: [String]
    var objects: [NSManagedObject]

    init(paths: [String], objects: [NSManagedObject]) {
        self.paths = paths
        self.objects = objects
    }

    /// The thumbnails' selection, or the list's. All the files of one, not its
    /// images alone, are about to leave the database: the ROIs of the open
    /// viewers and the reports are archived first as they are now.
    @MainActor init(of browser: BrowserController, thumbnails: Bool, onlyImages: Bool) {
        if !onlyImages {
            ViewerROIAutosave.saveNow(studiesOf: (thumbnails ? browser.horos_matrixViewArray : browser.databaseSelection()) ?? [])
        }
        let objects = NSMutableArray()
        let paths = thumbnails ? browser.files(forDatabaseMatrixSelection: objects, onlyImages: onlyImages)
                               : browser.files(forDatabaseOutlineSelection: objects, onlyImages: onlyImages)
        self.init(paths: (paths as? [String]) ?? [], objects: objects.compactMap { $0 as? NSManagedObject })
        if !onlyImages {
            let images = self.objects.compactMap { $0 as? DicomImage }
            let inStep = self.paths.count == self.objects.count
            for made in browser.reports.archivingReports(of: images).dropFirst(images.count) where inStep {
                guard let path = made.completePathResolved() else { continue }
                self.paths.append(path)
                self.objects.append(made)
            }
        }
    }

    /// Without the later occurrences of a path (compared as Foundation strings
    /// are), and their objects with them.
    func removingDuplicatePaths() -> SelectedFiles {
        var seen = Set<[UInt16]>()
        var kept = SelectedFiles(paths: [], objects: [])
        for (index, path) in paths.enumerated() where seen.insert(Array(path.utf16)).inserted {
            kept.paths.append(path)
            if index < objects.count { kept.objects.append(objects[index]) }
        }
        // Objects without a path stay, as the arrays kept them.
        if objects.count > paths.count { kept.objects.append(contentsOf: objects[paths.count...]) }
        return kept
    }
}

/// The progress window of an export run on the main thread.
@MainActor private final class ExportSplash {
    private let wait: Wait?

    init(count: Int) {
        wait = Wait(string: NSLocalizedString("Exporting...", comment: ""), true)
        wait?.setCancel(true)
        wait?.showWindow(nil)
        wait?.progress()?.maxValue = Double(count)
    }

    func step() { wait?.increment(by: 1) }
    var aborted: Bool { wait?.aborted() ?? false }
    func close() { wait?.close() }
}

/// The window of an archive made on the main thread.
@MainActor private final class ArchiveProgress {
    private let wait: WaitRendering?

    init() {
        wait = WaitRendering(NSLocalizedString("Compressing the files...", comment: ""))
        wait?.showWindow(nil)
    }

    func close() { wait?.close() }
}
