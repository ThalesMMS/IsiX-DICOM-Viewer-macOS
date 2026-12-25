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
import IsiXDICOMFile

// The database a metadata edit gives its files back to. The window edits the
// files of the image it shows, a row of a viewer's study, and the browser may
// show another database: a viewer of a shared study stays open beside a
// browser on a local database, and the reverse. Indexed in the browser's
// database, the edited files of a shared study went into the local database
// and never reached their server, and those of a local study were sent to the
// server of the shared database the browser showed while the local index kept
// the values before the edit. A shared database sends what it indexes to its
// server.
extension XMLController {

    /// The main database of the rows edited, `rows`, or of `image` when there
    /// are none: the database their context was made for, the browser's for a
    /// row of no database.
    static func database(ofEdited rows: [Any]?, image: NSManagedObject?, source: BrowserDatabaseSource) -> DicomDatabase? {
        let row = (rows?.first as? NSManagedObject) ?? image
        guard let database = source.database(of: row) else { return nil }
        if database.isMainDatabase() { return database }
        return (database.mainDatabase as? DicomDatabase) ?? database
    }

    /// The files of the images edited, `rows`. The index of a shared database
    /// names the copy it keeps of a file whether or not it was downloaded, and
    /// the edits passed over those that were not: these are downloaded first.
    /// nil when one of them cannot be, which the person is told.
    @MainActor
    static func editedFiles(of rows: [Any]?, in database: DicomDatabase?) -> [String]? {
        let images = (rows ?? []).compactMap { $0 as? DicomImage }
        if let shared = database as? RemoteDicomDatabase, !shared.hasFiles(of: images) {
            let wait = WaitRendering(NSLocalizedString("Downloading files...", comment: ""))
            wait?.showWindow(nil)
            let downloaded = shared.downloadFiles(of: images)
            wait?.close()
            guard downloaded else {
                HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Editing", comment: ""),
                                            message: NSLocalizedString("Some of the images could not be downloaded from the shared database, so nothing was changed. Check the connection with the other computer and apply the changes again.", comment: "Metadata window, before the edits are written in the files"),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                return nil
            }
        }
        return images.compactMap { $0.completePath() }
    }

    /// The files the edits are to be written into, found before the first of them
    /// is: when the edits change the patient or the study a file is of, one file
    /// that takes no edit would stay behind with the former patient and divide the
    /// exam. Which these are, and whether to go on, is then the person's to say.
    /// nil when nothing is to be written.
    @MainActor static func filesTaking(_ tagAndValues: [Any]?, among files: [String]) -> [String]? {
        let edits = (tagAndValues ?? []).compactMap { entry -> (group: UInt16, element: UInt16, text: String?)? in
            guard let entry = entry as? [Any] else { return nil }
            let text = entry.count > 1 ? entry[1] as? String : nil
            switch entry.first {
            case let path as DICOMTagPath: return path.isNested ? nil : (path.group, path.element, text)
            case let tag as DICOMAttributeTag: return (UInt16(truncatingIfNeeded: tag.group), UInt16(truncatingIfNeeded: tag.element), text)
            default: return nil
            }
        }
        let identity = edits.filter { EditedStudyRule.identifiesStudy(group: $0.group, element: $0.element) }
        guard !identity.isEmpty else { return files }
        // Edits that write the character set too decide it themselves.
        let texts = edits.contains { ($0.group, $0.element) == (0x0008, 0x0005) } ? [] : identity.compactMap(\.text)
        return filesTakingAnotherPatient(among: files, title: NSLocalizedString("DICOM Editing", comment: ""), writing: texts)
    }

    /// `files` without those that take no edit, as they cannot be read or could
    /// not be written again without loss: the person is told which and why, and
    /// chooses between the other files alone and none, which is nil. nil too when
    /// no file is left. A file that is gone says no patient, and stops nothing.
    /// Nor does a file take `texts` its character set cannot write.
    @MainActor static func filesTakingAnotherPatient(among files: [String], title: String, writing texts: [String] = []) -> [String]? {
        let present = files.filter { FileManager.default.fileExists(atPath: $0) }
        var refusals = IsiXDCMTKTagEditor.refusals(ofFiles: present)
        // Every character set writes ASCII.
        if !texts.allSatisfy({ $0.utf8.allSatisfy { $0 < 0x80 } }) {
            for path in present where refusals[path] == nil {
                var refused: ObjCBool = false, reason: String?
                _ = characterSetToDeclare(forValues: texts, inDicomFile: path, refused: &refused, reason: &reason)
                if refused.boolValue { refusals[path] = (path as NSString).lastPathComponent + ": " + (reason ?? "") }
            }
        }
        guard !refusals.isEmpty else { return files }
        let reasons = present.compactMap { refusals[$0] }
        let listed = reasons.prefix(20).joined(separator: "\n") + (reasons.count > 20 ? "\n… (+\(reasons.count - 20))" : "")
        NSLog("---- patient edit: %d of %d file(s) take no edit", Int32(reasons.count), Int32(present.count))
        guard reasons.count < present.count else {
            let nothing = NSLocalizedString("These changes cannot be written to the files of the study, so nothing was changed.", comment: "Metadata window of a shared database, before anything is written; the reasons may follow")
            HorosAlertPanel.runCritical(title: title, message: nothing + "\n\n" + listed,
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return nil
        }
        let message = String(format: NSLocalizedString("Of the %d files to change, %d cannot take these changes:\n\n%@\n\nYou can cancel, or change the other files only. The files left out keep the values they have now, and a rebuild of the database may put them in another study.", comment: "Before a patient is corrected, or studies are merged, in the DICOM files: the number of files, how many cannot be changed, and one line for each of these with its name and the reason"),
                             Int32(present.count), Int32(reasons.count), listed as NSString)
        guard HorosAlertPanel.runInformational(title: title, message: message,
                                               defaultButton: NSLocalizedString("Change the Others", comment: "Button: correct the patient in the files that can be changed, without those the message lists"),
                                               alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil) == HorosAlertPanel.defaultResponse else { return nil }
        return files.filter { refusals[$0] == nil }
    }

    /// Takes out of `database` the rows of edited files that the edits moved
    /// to another series or study, without their files, which are the files
    /// indexed again. Through the browser when it shows that database, as it
    /// always did; else in the database's own context, where the browser's
    /// deletion cannot reach: the viewers of their series closed, then the
    /// images, and the series and studies left without anything, removed.
    @MainActor
    static func removeReplacedRows(_ rows: [Any], from database: DicomDatabase, browser: BrowserController?) {
        if let browser, browser.database === database {
            browser.deletion.proceedDelete(rows, tree: nil) { leftover(of: $0, in: database) }
            return
        }
        guard let context = database.managedObjectContext else { return }
        // The rows as the database's own context has them.
        let images = rows.compactMap { ($0 as? DicomImage).flatMap { try? context.existingObject(with: $0.objectID) as? DicomImage } }
        let series = Set(images.compactMap(\.series))
        for case let viewer as ViewerController in (ViewerController.getDisplayed2DViewers() as? [Any]) ?? [] {
            if let shown = (viewer.fileList()?.firstObject as? DicomImage)?.series, series.contains(where: { $0 === shown }) {
                viewer.window?.close()
            }
        }

        _ = delete(images, from: database)
    }

    /// Deletes `images` from the index of `database`, on the queue of its
    /// context, with the series and the studies they leave without anything,
    /// and saves it. False when it could not be saved.
    nonisolated static func delete(_ images: [DicomImage], from database: DicomDatabase) -> Bool {
        guard let context = database.managedObjectContext else { return false }
        var series: [DicomSeries] = []
        for image in images {
            if let owner = image.series, !series.contains(where: { $0 === owner }) { series.append(owner) }
        }
        var studies: [DicomStudy] = []
        for owner in series {
            if let study = owner.study, !studies.contains(where: { $0 === study }) { studies.append(study) }
        }

        images.forEach(context.delete)
        context.processPendingChanges()
        for owner in series where !owner.isDeleted {
            switch StudyDeletion.series(remainingImages: owner.images?.count ?? 0) {
            case .remove:
                context.delete(owner)
            case .recount:
                owner.numberOfImages = NSNumber(value: 0)
                owner.thumbnail = nil
            }
        }
        context.processPendingChanges()
        for study in studies where !study.isDeleted {
            switch leftover(of: study, in: database) {
            case .remove:
                // Its placeholders of series a node's rule left out go with it.
                if let uid = study.studyInstanceUID, !uid.isEmpty, let folder = database.dataBaseDirPath, !folder.isEmpty {
                    ExcludedSeries.forget(study: uid, database: folder)
                }
                context.delete(study)
            case .recount:
                study.numberOfImages = NSNumber(value: 0)
                study.modality = study.modalities()
            }
        }

        var error: NSError?
        if !database.save(&error) {
            NSLog("---- metadata edit: the rows replaced by the edited files could not be removed: %@",
                  error?.localizedDescription ?? "no reason given")
            context.rollback()
            return false
        }
        return true
    }

    /// What becomes of a study whose images an edit moved to another. What the
    /// list does not show did not move - its ROIs, its annotations, the archive
    /// of its report, presentation states, key objects - and would be deleted
    /// with it, files included. So it goes by the rule of a rebuild: when it
    /// has nothing left, no report, and is not locked.
    private nonisolated static func leftover(of study: DicomStudy, in database: DicomDatabase) -> StudyDeletion.Leftover {
        let series = (study.series?.allObjects ?? []).compactMap { $0 as? DicomSeries }
        // As the index stores it: reportURL reads the database of the browser.
        study.willAccessValue(forKey: "reportURL")
        let report = study.primitiveValue(forKey: "reportURL") as? String
        study.didAccessValue(forKey: "reportURL")
        let goes = KeptIndexCleanup.removesStudy(
            imagesLeft: series.reduce(0) { $0 + ($1.images?.count ?? 0) },
            hasNoAutodeletionSeries: series.contains { SelectionImages.isNoAutodeletionSeries(name: $0.name, id: $0.id?.int32Value ?? 0) },
            hasReport: ReportAttachment.isReachable(stored: report, inDatabaseAt: database.baseDirPath, fileExists: FileManager.default.fileExists(atPath:)),
            isLocked: study.lockedStudy?.boolValue ?? false)
        return goes ? .remove : .recount
    }
}
