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
import IsiXDICOMFile
import IsiXDICOMNetwork
import IsiXDatabase
import IsiXPreferences

/// %@ of a value: "(null)" for nil.
private func described(_ value: Any?) -> String {
    guard let value else { return "(null)" }
    return (value as AnyObject).description ?? "(null)"
}

/// [value boolValue] of a number or a string; NO for nil and the rest.
private func objcBoolValue(_ value: Any?) -> Bool {
    if let number = value as? NSNumber { return number.boolValue }
    if let string = value as? NSString { return string.boolValue }
    return false
}

/// The objects a predicate keeps, in their order, as -filteredArrayUsingPredicate:
/// evaluated them.
private func kept(_ objects: [Any], by predicate: NSPredicate) -> [Any] {
    objects.filter { predicate.evaluate(with: $0) }
}

/// Deleting from the study list, and the queue of the files it removed from
/// the database: what the user is asked, the images of locked studies and of
/// albums, the links of files outside the database folder, the series and
/// studies left empty, and the files waiting to be deleted from the disk. What
/// decides without the app's classes is IsiXDatabase's StudyDeletion; the queue
/// itself is DatabaseDeleteQueue, which the browser keeps so that any thread
/// reaches it.
///
/// The study list, its alerts and the viewers live on the main thread, so this
/// does too. The browser keeps the selectors its menus, its toolbar, its
/// keyboard, its timer, the scripts and the plugins send, and forwards them
/// here; the query window hands its studies over itself. An Objective-C
/// exception raised by a row is caught as the former @try did.
@MainActor final class StudyDeletionJob {
    private unowned let browser: BrowserController
    private let preferences: any PreferenceStore

    init(browser: BrowserController, preferences: any PreferenceStore) {
        self.browser = browser
        self.preferences = preferences
    }

    // MARK: Deleting the selection

    /// "Delete": the selected rows, or the selected thumbnails, after asking.
    /// In an album that is not smart, the rows can also only leave the album.
    /// The rows a search brought from other databases are deleted there, and
    /// the question names the databases. What goes is what was selected when
    /// the question was asked: the list is made again while it is up, and may
    /// have other rows selected by the time it is answered.
    func deleteSelection(sender: Any?) {
        let outline = browser.horos_databaseOutline
        let matrixThumbnails = StudyDeletion.deletesThumbnails(hasSender: sender != nil, thumbnailsAsked: { browser.isThumbnailMenuItem(sender) }, listAsked: {
            (sender is NSMenuItem && (sender as? NSMenuItem)?.menu === outline?.menu)
                || self.browser.window?.firstResponder === outline || self.browser.window?.firstResponder === self.browser.horos_comparativeTable
        })

        // The thumbnails are of the first row selected.
        let selected = (outline?.selectedRowIndexes ?? IndexSet()).prefix(matrixThumbnails ? 1 : .max).compactMap { outline?.item(atRow: $0) }
        let groups = grouped(selected)
        let asked = groups.map { (database: $0.database, ids: $0.rows.compactMap { ($0 as? NSManagedObject)?.objectID }) }
        let origins = groups.map(\.database), databases = origins.filter { !$0.isReadOnly }
        if databases.isEmpty, browser.database?.isReadOnly ?? false || !selected.isEmpty { return }

        if !matrixThumbnails && (outline?.selectedRow ?? 0) == -1 { return }

        var result = 0
        let context = browser.database?.managedObjectContext
        let animationCheck = browser.horos_animationCheck
        let animState = animationCheck?.state ?? .off

        let level = matrixThumbnails ? NSLocalizedString("Selected Thumbnails", comment: "") : NSLocalizedString("Selected Lines", comment: "")

        if !matrixThumbnails {
            let rows = outline?.selectedRowIndexes ?? IndexSet()
            if StudyDeletion.onlyDistant(rows.lazy.map { isDistantRow(outline?.item(atRow: $0)) }) {
                HorosAlertPanel.runInformational(title: NSLocalizedString("Delete images", comment: ""),
                                                 message: String(format: NSLocalizedString("These studies are not stored locally, you cannot delete them", comment: "")),
                                                 defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                return
            }
        }

        animationCheck?.state = .off

        // The browser's selection method fills the array it is handed. The
        // files of a shared database, which is not deleted from, are not asked for.
        let thumbnailImages = NSMutableArray()
        if matrixThumbnails, databases.contains(where: { $0.isLocal() }) {
            _ = browser.files(forDatabaseMatrixSelection: thumbnailImages, onlyImages: false)
        }
        let thumbnailsAsked = grouped(thumbnailImages as? [Any] ?? []).map { (database: $0.database, ids: $0.rows.compactMap { ($0 as? NSManagedObject)?.objectID }) }
        let subject = naming(StudyMerge.distinctStudies(selected.map(study(ofRow:))))

        let albums = browser.albumArray() ?? []
        let albumRow = browser.horos_albumTable?.selectedRow ?? 0

        switch StudyDeletion.question(albumRow: albumRow, thumbnails: matrixThumbnails,
                                      smartAlbum: { objcBoolValue(rowValue(albums[albumRow], "smartAlbum")) }) {
        case .deleteOrRemove:
            result = HorosAlertPanel.runInformational(
                title: NSLocalizedString("Delete/Remove images", comment: ""),
                message: String(format: NSLocalizedString("Do you want to only remove the selected images from the current album or delete them from the database? (%@)", comment: ""), level) + subject + naming(origins),
                defaultButton: NSLocalizedString("Delete", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""),
                otherButton: NSLocalizedString("Remove from current album", comment: ""))
        case .delete:
            result = HorosAlertPanel.runInformational(
                title: NSLocalizedString("Delete images", comment: ""),
                message: String(format: NSLocalizedString("Are you sure you want to delete the selected images? (%@)", comment: ""), level) + subject + naming(origins),
                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil)
        }

        N2ManagedObjectContextPerformAndWait(context) {
            let database = self.browser.horos_databaseIvar

            if result == HorosAlertOtherResponse { // REMOVE FROM CURRENT ALBUMS, BUT DONT DELETE IT FROM THE DATABASE
                self.removeFromAlbum(albums[albumRow] as? DicomAlbum, rows: self.present(asked), in: database)
            } else if !(databases.isEmpty ? database?.isLocal() ?? false : databases.contains { $0.isLocal() }) {
                HorosAlertPanel.run(title: NSLocalizedString("Distant Database", comment: ""),
                                    message: String(format: NSLocalizedString("You cannot modify a Distant Database.", comment: "")),
                                    defaultButton: nil, alternateButton: nil, otherButton: nil)

                animationCheck?.state = animState

                return
            }

            if result == HorosAlertDefaultResponse { // REMOVE AND DELETE IT FROM THE DATABASE
                let rows = self.present(asked)
                let objectsToDelete = NSMutableArray(array: self.present(thumbnailsAsked)), objectsToDeleteTree = NSMutableSet()
                if !matrixThumbnails {
                    if let raised = HorosObjCException.caught({
                        SelectedRowImages.gather(rows, images: objectsToDelete, tree: objectsToDeleteTree, onlyImages: false, browser: self.browser)
                    }) {
                        BrowserObjC.log(raised, stack: true, "-[BrowserController delItem:]")
                    }
                    objectsToDelete.removeDuplicatedObjects()
                    try? context?.save()
                }

                let firstRow = self.firstRow(of: rows)
                let images = self.grouped(objectsToDelete as? [Any] ?? []), tree = self.grouped(objectsToDeleteTree.allObjects)
                for database in databases where database.isLocal() {
                    // A question answered with Cancel ends the command, for the databases after this one too.
                    guard self.delete(NSMutableArray(array: images.first { $0.database === database }?.rows ?? []),
                                      tree: NSMutableSet(array: tree.first { $0.database === database }?.rows ?? []), in: database) else { break }
                }
                self.selectRow(firstRow)
            }
        }

        animationCheck?.state = animState
    }

    /// The objects a question was asked about, each in its database, without
    /// those that went while it was up.
    private func present(_ asked: [(database: DicomDatabase, ids: [NSManagedObjectID])]) -> [NSManagedObject] {
        asked.flatMap { each in
            each.ids.compactMap { try? each.database.managedObjectContext?.existingObject(with: $0) }.filter { !$0.isDeleted }
        }
    }

    /// The first of these rows in the list as it is now; nil when it has none.
    private func firstRow(of rows: [NSManagedObject]) -> Int? {
        rows.compactMap { browser.horos_databaseOutline?.row(forItem: $0) }.filter { $0 >= 0 }.min()
    }

    /// Selects this row, where one that the user took out was: the next one, or
    /// the last when there is none after it.
    private func selectRow(_ row: Int?) {
        guard let row, let outline = browser.horos_databaseOutline, outline.numberOfRows > 0 else { return }
        outline.selectRowIndexes(IndexSet(integer: min(row, outline.numberOfRows - 1)), byExtendingSelection: false)
    }

    /// What the question adds about the studies of the rows: the only one by
    /// its patient and its date, or how many there are.
    private func naming(_ studies: [DicomStudy]) -> String {
        switch subject(of: studies) {
        case .study(let name): return name.isEmpty ? "" : "\r\r" + name
        case .studies(let count):
            return count == 0 ? "" : "\r\r" + BrowserObjC.singularPlural(count, NSLocalizedString("study", comment: ""), NSLocalizedString("studies", comment: ""))
        }
    }

    private func subject(of studies: [DicomStudy]) -> StudyDeletion.Subject {
        StudyDeletion.subject(studies.map { ($0.name, $0.date.flatMap { UserDefaults.dateFormatter()?.string(from: $0) }) })
    }

    /// Rows, or images, by the database each is of.
    private func grouped(_ rows: [Any]) -> [(database: DicomDatabase, rows: [Any])] {
        let shown = browser.database
        return FederatedListOrigins.grouped(rows) { FederatedStudySearch.database(of: $0, shown: shown) }
    }

    /// What the question adds when the rows, of `databases`, are not all of the
    /// database shown: those that lose images, without one that is read-only.
    private func naming(_ databases: [DicomDatabase]) -> String {
        let deleting = databases.filter { $0.isLocal() && !$0.isReadOnly }
        guard !deleting.isEmpty, databases.contains(where: { $0 !== browser.database }) else { return "" }
        let names = deleting.map { FederatedSearch.displayOrigin(name: $0.name, path: $0.baseDirPath) }
        return "\r\r" + String(format: NSLocalizedString("The images are deleted from these databases: %@", comment: "in the question before deleting rows a search brought from other databases; the names of the databases"),
                               names.joined(separator: ", "))
    }

    /// Takes the studies of these rows out of the album, without deleting them,
    /// and tells a shared database's server.
    private func removeFromAlbum(_ album: DicomAlbum?, rows: [NSManagedObject], in database: DicomDatabase?) {
        let firstRow = self.firstRow(of: rows)
        let studiesToRemove = StudyMerge.distinctStudies(rows.map { $0 as? DicomStudy }).filter { album?.studies?.contains($0) ?? false }

        for study in studiesToRemove {
            album?.removeStudiesObject(study)
            study.archiveAnnotationsAsDICOMSR()
        }

        if !studiesToRemove.isEmpty, !(database?.isLocal() ?? false) { // notify the remote database about the removal of the studies from the album
            (database as? RemoteDicomDatabase)?.removeStudies(studiesToRemove, fromAlbum: album)
        }

        let wait = WaitRendering(NSLocalizedString("Updating database...", comment: ""))
        wait?.showWindow(browser)

        if let raised = HorosObjCException.caught({
            _ = database?.save(nil)

            self.browser.outlineViewRefresh()
            self.selectRow(firstRow)
            self.browser.refreshAlbums()
        }) {
            BrowserObjC.log(raised, stack: true, "-[BrowserController delItem:]")
        }

        wait?.close()

        browser.refreshMatrix(browser)

        QueryController.current()?.executeRefresh(browser)
        QueryController.currentAuto()?.executeRefresh(browser)
    }

    // MARK: Deleting the studies another window asks for

    /// Deletes these studies of the database shown, after asking. They are the
    /// ones handed over, whatever the study list lists or has selected: the
    /// user asks in another window and does not see its rows, so the question
    /// says which study goes, or how many.
    func deleteStudies(_ requested: [DicomStudy]) {
        let studies = StudyMerge.distinctStudies(requested)
        guard !studies.isEmpty, let database = browser.database, !database.isReadOnly, database.isLocal() else { return }

        let animationCheck = browser.horos_animationCheck
        let animState = animationCheck?.state ?? .off
        animationCheck?.state = .off
        defer { animationCheck?.state = animState }

        let studyIDs = studies.map(\.objectID)
        guard HorosAlertPanel.runInformational(
            title: NSLocalizedString("Delete images", comment: ""), message: question(naming: studies),
            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""),
            otherButton: nil) == HorosAlertDefaultResponse else { return }

        let context = browser.database?.managedObjectContext
        N2ManagedObjectContextPerformAndWait(context) {
            // The main thread worked on while the question was up: a study may
            // have gone meanwhile, or the context been replaced.
            let present = studyIDs.compactMap { (try? context?.existingObject(with: $0)) as? DicomStudy }
            guard !present.isEmpty else { return }

            var images: [Any] = []
            // A study goes with its last image. One known to have none is handed
            // over as its row: it goes after the questions, which can still end
            // the deletion, or stays if it is locked.
            let emptyStudies = NSMutableSet()
            for study in present {
                // By series; nil where the store could not be read.
                let imagesOfSeries = DatabaseItemChildren.children(of: study, onlyImages: false)?
                    .map { DatabaseItemChildren.children(of: $0, onlyImages: false) }
                images += (imagesOfSeries ?? []).flatMap { $0 ?? [] }
                if imagesOfSeries?.allSatisfy({ $0?.isEmpty ?? false }) ?? false { emptyStudies.add(study) }
            }

            self.delete(NSMutableArray(array: images), tree: emptyStudies)
        }
    }

    /// The question about these studies: the only one by its patient and its
    /// date, or how many there are.
    private func question(naming studies: [DicomStudy]) -> String {
        switch subject(of: studies) {
        case .study(let name):
            return NSLocalizedString("Are you sure you want to delete the local images of this study?", comment: "The patient's name and the date of the study follow on their own line") + "\r\r" + name
        case .studies(let count):
            return String(format: NSLocalizedString("Are you sure you want to delete the local images of %d studies?", comment: "Two studies or more"), Int32(count))
        }
    }

    // MARK: Deleting images

    /// The study of a selected row: the row itself, or that of its series.
    private func study(ofRow row: Any) -> DicomStudy? {
        row as? DicomStudy ?? (row as? DicomSeries)?.study
    }

    /// Whether the series of a selected row, or no series of its study, hidden
    /// ones included, has an image; not when the images of one could not be read.
    private func isWithoutImages(_ row: Any) -> Bool {
        if let series = row as? DicomSeries { return series.images?.count == 0 }
        guard let study = row as? DicomStudy else { return false }
        return (study.series?.allObjects ?? []).allSatisfy { ($0 as? DicomSeries)?.images?.count == 0 }
    }

    /// Deletes these images, after the questions: the images of locked studies
    /// stay, the images of albums stay when the user says so, and the files
    /// outside the database folder are only unlinked unless the user deletes
    /// them too. The array loses the images that stay, as it always did, and
    /// the tree, the rows selected, those of the studies that stay: a study
    /// or a series without images is known by its row alone. All are of
    /// `target`, or of the database shown. False when the user cancelled at a
    /// question.
    @discardableResult
    func delete(_ objectsToDelete: NSMutableArray?, tree treeObjs: NSMutableSet?, in target: DicomDatabase? = nil) -> Bool {
        let context = (target ?? browser.database)?.managedObjectContext
        var cancelled = false

        N2ManagedObjectContextPerformAndWait(context) {
            // Are some images locked?
            let lockedImages = (objectsToDelete as? [Any]).map { kept($0, by: NSPredicate(format: "series.study.lockedStudy == YES")) }

            // A selected study or series without images counts for the lock as an image does.
            let emptyRows = (treeObjs?.allObjects ?? []).filter(self.isWithoutImages)
            let locked = (lockedImages?.count ?? 0) + emptyRows.filter { self.study(ofRow: $0)?.lockedStudy?.boolValue ?? false }.count

            switch StudyDeletion.locked(locked, of: (objectsToDelete?.count ?? 0) + emptyRows.count) {
            case .all:
                HorosAlertPanel.run(title: NSLocalizedString("Locked Studies", comment: ""),
                                    message: String(format: NSLocalizedString("These images are stored in locked studies. First, unlock these studies to delete them.", comment: "")),
                                    defaultButton: nil, alternateButton: nil, otherButton: nil)
            case .some, .none:
                for row in treeObjs?.allObjects ?? [] where self.study(ofRow: row)?.lockedStudy?.boolValue ?? false {
                    treeObjs?.remove(row)
                }

                if locked > 0 {
                    objectsToDelete?.removeObjects(in: lockedImages ?? [])

                    HorosAlertPanel.runInformational(title: NSLocalizedString("Locked Studies", comment: ""),
                                                     message: String(format: NSLocalizedString("Some images are stored in locked studies. Only unlocked images will be deleted.", comment: "")),
                                                     defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                }

                // Are some images in albums?
                if (self.browser.horos_albumTable?.selectedRow ?? 0) == 0 {
                    if let raised = HorosObjCException.caught({
                        let albumedImages = (objectsToDelete as? [Any]).map { kept($0, by: NSPredicate(format: "series.study.albums.@count > 0")) }

                        if let albumedImages, !albumedImages.isEmpty {
                            let result = HorosAlertPanel.runInformational(
                                title: NSLocalizedString("Images in Albums", comment: ""),
                                message: String(format: NSLocalizedString("Some or all of these images are stored in albums. Do you really want to delete these images, stored in albums?\r\rDelete all images or only those not stored in an album?", comment: "")),
                                defaultButton: NSLocalizedString("All", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""),
                                otherButton: NSLocalizedString("Only if not stored in an album", comment: ""))

                            if result == HorosAlertOtherResponse {
                                objectsToDelete?.removeObjects(in: albumedImages)
                                for row in treeObjs?.allObjects ?? [] where (self.study(ofRow: row)?.albums?.count ?? 0) > 0 {
                                    treeObjs?.remove(row)
                                }
                            }

                            if result == HorosAlertAlternateResponse {
                                cancelled = true
                            }
                        }
                    }) {
                        NSLog("series.study.albums.@count exception: %@", raised)
                        _ = raised.printStackTrace()
                    }
                }

                if !cancelled {
                    cancelled = !self.deleteAfterAsking(objectsToDelete as? [Any], tree: treeObjs, in: target, locked: locked)
                }
            }
        }

        browser.refreshMatrix(browser)

        QueryController.current()?.executeRefresh(browser)
        QueryController.currentAuto()?.executeRefresh(browser)
        return !cancelled
    }

    /// Whether these images may go although a send, queued, running or waiting
    /// for another try, has some of them yet to read: the user says so.
    private func deletesImagesBeingSent(_ images: [Any]?) -> Bool {
        let sends = PreferencesSource.process.processGraph.dicomSendQueue.unfinishedSends
        guard !sends.isEmpty else { return true }
        let files = Set((images ?? []).compactMap { ($0 as? DicomImage)?.completePath() as String? })
        let missing = DICOMUnfinishedSend.missing(of: files, in: sends)
        guard !missing.isEmpty else { return true }
        let destinations = missing.map {
            $0.destination + ": " + BrowserObjC.singularPlural($0.count, NSLocalizedString("image", comment: ""), NSLocalizedString("images", comment: ""))
        }
        return HorosAlertPanel.runInformational(
            title: NSLocalizedString("DICOM Sending - STORE", comment: ""),
            message: String(format: NSLocalizedString("These images are part of a DICOM send that has not ended yet:\n\n%@\n\nIf you delete them now, their files stay on the disk until it ends. If it fails, the images cannot be sent again.", comment: "Before deleting images; followed by a line with each destination and the number of images"), destinations.joined(separator: "\n") as NSString),
            defaultButton: NSLocalizedString("Cancel", comment: ""), alternateButton: NSLocalizedString("Delete", comment: ""),
            otherButton: nil) == HorosAlertAlternateResponse
    }

    /// Asks about the images still being sent and those outside the database
    /// folder, if any, then deletes: their links only, or their files too.
    /// False when the user cancelled.
    private func deleteAfterAsking(_ objectsToDelete: [Any]?, tree treeObjs: NSSet?, in target: DicomDatabase?, locked: Int) -> Bool {
        NSLog("locked images: %d", Int32(truncatingIfNeeded: locked))
        guard deletesImagesBeingSent(objectsToDelete) else { return false }

        // Try to find images that aren't stored in the local database
        let wait = WaitRendering(NSLocalizedString("Deleting...", comment: ""))
        wait?.showWindow(browser)

        // The path of each, nil where an image has none, as -valueForKey: listed them.
        let nonLocalImagesPath = objectsToDelete.map {
            kept($0, by: NSPredicate(format: "inDatabaseFolder == NO")).map { ($0 as? DicomImage)?.completePath() as String? }
        }

        let result: Int
        if (nonLocalImagesPath?.count ?? 0) > 0 {
            wait?.window?.orderOut(browser)

            NSLog("non-local images : %d", Int32(truncatingIfNeeded: nonLocalImagesPath?.count ?? 0))

            result = HorosAlertPanel.runInformational(
                title: NSLocalizedString("Delete/Remove images", comment: ""),
                message: String(format: NSLocalizedString("Some of the selected images are not stored in the Database folder. Do you want to only remove the links of these images from the database or also delete the original files?", comment: "")),
                defaultButton: NSLocalizedString("Remove the links", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""),
                otherButton: NSLocalizedString("Delete the files", comment: ""))

            wait?.window?.makeKeyAndOrderFront(browser)
        } else {
            result = HorosAlertDefaultResponse
        }

        var left = StudyDeletion.OriginalsLeft()
        if let raised = HorosObjCException.caught({
            if result == HorosAlertAlternateResponse {
                NSLog("Cancel")
            } else if result == HorosAlertDefaultResponse || result == HorosAlertOtherResponse {
                let saved = self.proceedDelete(objectsToDelete, tree: treeObjs, in: target)
                if result == HorosAlertOtherResponse {
                    // Those a send has yet to read wait for it in the queue.
                    let sending = self.queue.filesBeingSent()
                    let paths = nonLocalImagesPath ?? [], folder = target?.baseDirPath ?? self.browser.horos_databaseBaseDirPath
                    left = StudyDeletion.removeLinkedFiles(paths.filter { path in !(path.map(sending.contains) ?? false) }, deletionSaved: saved) {
                        IndexedDataFiles.stillNamed(among: $0, inDatabaseAt: folder)
                    }
                    if saved {
                        for case let path? in paths where sending.contains(path) { self.queue.add(path, in: folder) }
                    }
                    // So do those the index could not be asked about: the queue asks again.
                    for path in left.unanswered { self.queue.add(path, in: folder) }
                }
            }
        }) {
            NSLog("***** exception in %@: %@", "-[BrowserController delObjects:tree:]", raised)
        }
        wait?.close()
        tell(of: left)
        return result != HorosAlertAlternateResponse
    }

    /// Says which of the originals the user asked to delete are still on the
    /// disk: those other images of the database use, and those that could not
    /// be deleted.
    private func tell(of left: StudyDeletion.OriginalsLeft) {
        if !left.inUse.isEmpty {
            let why = left.inUse.count == 1
                ? NSLocalizedString("1 original file was not deleted, because other images in the database use it:", comment: "After deleting images; the path of the file follows")
                : String(format: NSLocalizedString("%d original files were not deleted, because other images in the database use them:", comment: "After deleting images; the paths of the files follow"), Int32(left.inUse.count))
            HorosAlertPanel.runInformational(
                title: NSLocalizedString("Some original files were kept", comment: "After deleting images whose files other images use"),
                message: why + "\n\n" + left.inUse.prefix(5).joined(separator: "\n") + (left.inUse.count > 5 ? "\n…" : ""),
                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
        showFailures(left.failed.map { DeleteQueueRules.Failure(path: $0.path, code: $0.code) })
    }

    /// What a deletion leaves of a study: it goes with the last image of the
    /// series the list shows. Pictures of a class the app does not know keep
    /// it: the list has never shown them, so nobody asked to delete them. An
    /// object without a picture, whose row says 1 x 1, does not.
    nonisolated static func leftover(of study: DicomStudy) -> StudyDeletion.Leftover {
        let shown = StudyDeletion.study(imagesOfImageSeries: (study.imageSeries() as? [DicomSeries] ?? []).lazy.map { $0.images?.count })
        guard shown == .remove else { return shown }
        let unseen = (study.series?.allObjects ?? []).lazy.compactMap { $0 as? DicomSeries }.filter { DICOMSOPClass.isUnrecognized($0.seriesSOPClassUID) }
        return StudyDeletion.study(imagesOfImageSeries: unseen.map { series in
            (series.images as NSSet?)?.allObjects.filter { image in
                guard let image = image as? DicomImage else { return false }
                return (image.width()?.intValue ?? 0) > 1 && (image.height()?.intValue ?? 0) > 1
            }.count
        })
    }

    /// Deletes these objects from the database, without asking: the viewers
    /// holding their series, in any phase, close, the series and studies left empty go, the
    /// others count their images again. `leftover` says which studies are left
    /// empty: as `leftover(of:)` says, unless the caller knows better. A deletion the database cannot record is rolled back and
    /// reported. The objects are of `target`, or of the database shown.
    @discardableResult
    func proceedDelete(_ objectsToDelete: [Any]?, tree treeObjs: NSSet?,
                       in target: DicomDatabase? = nil, leftover: (DicomStudy) -> StudyDeletion.Leftover = { StudyDeletionJob.leftover(of: $0) }) -> Bool {
        if !Thread.isMainThread {
            BrowserObjC.logStackTrace("************ This is a MAIN thread only function")
        }

        let database = target ?? browser.horos_databaseIvar
        let context = database?.managedObjectContext
        var refreshComparative = false
        var saveError: NSError?
        var deletionSaved = false
        var deletionInterrupted = false

        let seriesSet = NSMutableSet(), studiesSet = NSMutableSet()
        var viewersListingAgain: [ViewerController] = []

        N2ManagedObjectContextPerformAndWait(context) {
            if let raised = HorosObjCException.caught({
                NSLog("objects to delete : %d", Int32(truncatingIfNeeded: objectsToDelete?.count ?? 0))

                var last: NSObject?
                for obj in objectsToDelete ?? [] {
                    autoreleasepool {
                        guard let series = rowValue(obj, "series") as? NSObject, series !== last else { return }
                        last = series
                        seriesSet.add(series)
                        if let study = rowValue(series, "study") { studiesSet.add(study) }
                    }
                }

                // Before the images go: one deleted no longer says its series.
                let losingSeries = seriesSet as? Set<NSObject> ?? [], losingStudies = studiesSet as? Set<NSObject> ?? []
                for case let viewer as ViewerController in (ViewerController.getDisplayed2DViewers() as? [Any]) ?? [] {
                    var series = Set<NSObject>(), studies = Set<NSObject>()
                    // The images of the phases that are not on screen too.
                    for phase in 0..<Int(viewer.maxMovieIndex()) {
                        for image in (viewer.fileList(phase) as? [Any]) ?? [] {
                            guard let its = rowValue(image, "series") as? NSObject, series.insert(its).inserted else { continue }
                            if let study = rowValue(its, "study") as? NSObject { studies.insert(study) }
                        }
                    }
                    switch StudyDeletion.openViewer(series: series, studies: studies, losingSeries: losingSeries, losingStudies: losingStudies) {
                    case .closes: viewer.window?.close()
                    case .listsSeriesAgain: viewersListingAgain.append(viewer)
                    case .stays: break
                    }
                }

                for obj in objectsToDelete ?? [] {
                    context?.perform(NSSelectorFromString("deleteObject:"), with: obj)
                }
            }) {
                BrowserObjC.log(raised, stack: true, "-[BrowserController proceedDeleteObjects:tree:]")
                deletionInterrupted = true
            }

            for o in treeObjs ?? NSSet() {
                if let series = o as? DicomSeries {
                    // One without images is known by its row alone.
                    if series.images?.count == 0 { seriesSet.add(series) }
                    if let study = series.study { studiesSet.add(study) }
                } else if o is DicomStudy {
                    studiesSet.add(o)
                }
            }

            if let raised = HorosObjCException.caught({
                // Remove series without images !
                for case let series as DicomSeries in seriesSet {
                    autoreleasepool {
                        if let raised = HorosObjCException.caught({
                            if !series.isDeleted {
                                switch StudyDeletion.series(remainingImages: series.images?.count ?? 0) {
                                case .remove:
                                    context?.delete(series)
                                case .recount:
                                    series.numberOfImages = NSNumber(value: 0)
                                    series.thumbnail = nil
                                }
                            }
                        }) {
                            BrowserObjC.log(raised, stack: true, "-[BrowserController proceedDeleteObjects:tree:]")
                            deletionInterrupted = true
                        }
                    }
                }

                // Remove studies without series !
                for case let study as DicomStudy in studiesSet {
                    autoreleasepool {
                        if let raised = HorosObjCException.caught({
                            if ComparativeHistory.isShownPatient(shown: self.browser.comparativePatientUID, patientUID: study.patientUID) {
                                refreshComparative = true
                            }

                            if !study.isDeleted {
                                switch leftover(study) {
                                case .remove:
                                    NSLog("Delete Study: %@ - %@", described(study.patientID), described(study.studyInstanceUID))

                                    // Its placeholders of series a node's rule left out go with it.
                                    if let uid = study.studyInstanceUID, !uid.isEmpty, let folder = database?.dataBaseDirPath, !folder.isEmpty {
                                        ExcludedSeries.forget(study: uid, database: folder)
                                    }
                                    context?.delete(study)
                                case .recount:
                                    study.numberOfImages = NSNumber(value: 0)
                                    study.modality = study.modalities()
                                }
                            }
                        }) {
                            BrowserObjC.log(raised, stack: true, "-[BrowserController proceedDeleteObjects:tree:]")
                            deletionInterrupted = true
                        }
                    }
                }

                self.browser.horos_previousItem = nil
            }) {
                BrowserObjC.log(raised, stack: true, "-[BrowserController proceedDeleteObjects:tree:]")
                deletionInterrupted = true
            }

            // The result of this save used to be dropped. On a volume that is full, or
            // read-only, or gone, the rows stayed in the store while the outline was
            // reloaded without them - so the deletion looked done, and the studies were
            // back at the next launch. Put them back in view and say what happened
            // instead of showing a success that did not happen.
            // The studies that go, those the caller deleted included: their open
            // reports are forgotten once the database has recorded it, and no other.
            let deletedStudies = Set((context?.deletedObjects ?? []).lazy.filter { $0 is DicomStudy }.map(\.objectID))
            if !deletionInterrupted, let database {
                deletionSaved = database.save(&saveError)
            }
            if deletionSaved { self.browser.horos_reportFilesToCheck?.forget(rows: deletedStudies) }
            if !deletionSaved {
                NSLog("---- delete: %d object(s) could not be deleted: %@", Int32(truncatingIfNeeded: objectsToDelete?.count ?? 0),
                      described(saveError?.localizedDescription))
                context?.rollback()
            } else if let database {
                // The albums read the count of a study without asking. It is taken
                // after the save: until then every look at a study's series goes
                // through all that was deleted, which in a large deletion takes
                // longer than the deletion. A study that went has no context.
                for case let study as DicomStudy in studiesSet where study.managedObjectContext != nil {
                    _ = study.noFiles()
                }
                var countError: NSError?
                if !database.save(&countError) {
                    NSLog("---- delete: the image counts could not be stored: %@", described(countError?.localizedDescription))
                }
            }
        }

        if !deletionSaved && !preferences[NetworkPreferences.hidesListenerErrors] {
            HorosAlertPanel.runCritical(title: NSLocalizedString("Delete Failed", comment: ""),
                                        message: String(format: "%@\r\r%@",
                                                        NSLocalizedString("The database could not record this deletion, so nothing was deleted.", comment: ""),
                                                        saveError?.localizedDescription ?? NSLocalizedString("No reason was given.", comment: "")),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }

        // Now that the database no longer has what was deleted.
        for viewer in viewersListingAgain {
            if let raised = HorosObjCException.caught({ viewer.buildMatrixPreview() }) {
                BrowserObjC.log(raised, stack: true, "-[BrowserController proceedDeleteObjects:tree:]")
            }
        }

        browser.outlineViewRefresh()
        browser.refreshAlbums()

        // The history of the patient shown lost a study: it is searched again.
        if refreshComparative && browser.database != nil {
            browser.patientHistory.search(browser.comparativeSearchObject(browser.studyOfRow(browser.selectedOutlineItem())))
        }
        return deletionSaved
    }

    // MARK: The delete queue

    private var queue: DatabaseDeleteQueue { browser.transferState.deleteQueue }

    /// Saves the files still queued, with those of a former saved queue.
    func saveQueue() {
        queue.save(in: browser.horos_databaseBaseDirPath)
    }

    /// Empties the queue now, after a deletion in progress.
    func deleteQueueNow() {
        queue.deleteNow(in: browser.horos_databaseBaseDirPath, report: Self.failureReport(to: browser))
    }

    /// The timer's turn: reads a Q&R listener error, takes back a saved queue,
    /// starts the deletion thread and saves the deletions of the database.
    func timerTurn() {
        // The errors of the Q&R DICOM functions, written by dcmqrsrv.mm. The
        // former code made an alert of the message and never ran it, so the
        // message is only logged when the listener's errors are hidden: that
        // there was one and how long it is, since nothing says what it holds.
        let errorFile = (FileManager.default.tmpDirPath() as NSString).appendingPathComponent("error_message")
        var encoding = String.Encoding.utf8
        if let message = try? String(contentsOfFile: errorFile, usedEncoding: &encoding) {
            try? FileManager.default.removeItem(atPath: errorFile)
            if preferences[NetworkPreferences.hidesListenerErrors] {
                NSLog("*** DICOM Network Error (not displayed - hideListenerError): %@", LogText.shape(of: message))
            }
        }

        queue.takeBackSavedQueue(in: browser.horos_databaseBaseDirPath)
        let browser = self.browser
        queue.startDeletion(in: { browser.horos_databaseBaseDirPath }, report: Self.failureReport(to: browser))

        if let context = browser.database?.managedObjectContext, !context.deletedObjects.isEmpty {
            NSLog("---- self.database.managedObjectContext.deletedObjects.count (%d) > 0 -> save db", Int32(context.deletedObjects.count))
            _ = browser.database?.save()
        }
    }

    /// Deletes the queued files of the browser's database on the calling thread.
    nonisolated static func deleteQueued(of browser: BrowserController) {
        browser.transferState.deleteQueue.deleteQueued(in: browser.horos_databaseBaseDirPath, report: failureReport(to: browser))
    }

    /// Ends the deletions of the database in `folder`, on the calling thread, for
    /// a rebuild about to index what is in it. The database has to be open: the
    /// files its records still name stay.
    nonisolated static func finishDeletions(in folder: String?, for browser: BrowserController) {
        browser.transferState.deleteQueue.deleteNow(in: folder, report: failureReport(to: browser))
    }

    /// Tells the browser of the files that could not be deleted, from the deleting thread.
    private nonisolated static func failureReport(to browser: BrowserController) -> @Sendable ([DeleteQueueRules.Failure]) -> Void {
        { failures in onMainActor { browser.deletion.showFailures(failures) } }
    }

    /// Tells the user, in a sheet on the browser window, that files removed
    /// from the database are still on the disk: the first of them and why.
    func showFailures(_ failures: [DeleteQueueRules.Failure]) {
        guard !failures.isEmpty, let window = browser.window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("Some files could not be deleted", comment: "")
        let count = failures.count == 1
            ? NSLocalizedString("1 file removed from the database could not be deleted from the disk:", comment: "")
            : String(format: NSLocalizedString("%d files removed from the database could not be deleted from the disk:", comment: ""), Int32(failures.count))
        alert.informativeText = count + "\n\n" + DeleteQueueRules.failureList(failures)
        alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
        alert.beginSheetModal(for: window, completionHandler: nil)
    }
}
