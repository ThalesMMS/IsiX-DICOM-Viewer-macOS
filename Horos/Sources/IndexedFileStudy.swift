//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import IsiXDatabase

/// The study of an open database a file is in, for what is made from the file
/// to be of that study (IsiXDatabase's FiledStudy).
///
/// By the file and not by an image of the database, which many of the exports,
/// and the plugins, do not have: they name the file of a picture.
enum IndexedFileStudy {
    /// - Parameters:
    ///   - studyInstanceUID: the study the file says it is of.
    ///   - sopInstanceUID: the instance it is.
    ///   - last: the study of the file asked for before, looked in first.
    /// - Returns: nil for a file of no open database.
    static func study(ofFileAt path: String, studyInstanceUID: String?, sopInstanceUID: String?, last: FiledStudy?) -> FiledStudy? {
        let shown = BrowserDatabaseSource.process.browserDatabase
        let others = (DicomDatabase.allDatabases() ?? []).compactMap { $0 as? DicomDatabase }.filter { $0 !== shown && $0.isMainDatabase() }
        let databases = (shown.map { [$0] } ?? []) + others
        // The file of a shared database is a copy in a folder of its own.
        if let holding = databases.first(where: { FiledStudy.isFile(path, in: ($0.isLocal() ? $0.dataDirPath() : $0.tempDirPath()) ?? "") }) {
            return study(ofFileAt: path, studyInstanceUID: studyInstanceUID, sopInstanceUID: sopInstanceUID, last: last, in: holding)
        }
        // A file linked where it is.
        return databases.lazy.filter { $0.isLocal() }
            .compactMap { study(ofFileAt: path, studyInstanceUID: studyInstanceUID, sopInstanceUID: sopInstanceUID, last: last, in: $0) }.first
    }

    private static func study(ofFileAt path: String, studyInstanceUID: String?, sopInstanceUID: String?, last: FiledStudy?,
                              in database: DicomDatabase) -> FiledStudy? {
        let images: NSPredicate
        if database.isLocal() {
            images = FiledStudy.images(ofFileAt: path, dataFolder: database.dataDirPath() ?? "")
        } else {
            // The index of the server has the server's paths.
            guard let sopInstanceUID, let encoded = DicomImage.sopInstanceUIDEncode(sopInstanceUID) else { return nil }
            // It can have a zero byte after an identifier.
            let terminated: Data = encoded + [0]
            images = NSPredicate(format: "compressedSopInstanceUID IN %@", [encoded, terminated] as [Data])
        }
        // An export writes on any thread.
        guard let independent = privateQueueDatabase(database) else { return nil }
        let coordinator = database.managedObjectContext?.persistentStoreCoordinator
        let lastHere = last?.objectID.persistentStore?.persistentStoreCoordinator === coordinator ? last?.objectID : nil
        var found: FiledStudy?
        independent.performBlockAndWait {
            if let raised = HorosObjCException.caught({
                guard let context = independent.managedObjectContext else { return }
                do {
                    found = try FiledStudy.having(images: images, studyInstanceUID: studyInstanceUID, last: lastHere, in: context)
                } catch {
                    NSLog("The study of an exported image was not read: %@", (error as NSError).localizedDescription)
                }
            }) {
                _N2LogExceptionImpl(raised, true, "+[IndexedFileStudy study]")
            }
        }
        return found
    }
}

extension DICOMExport {
    /// The next writes are over the file of `image`, an image of a database.
    ///
    /// That of a shared database is a copy, which goes from its folder once the
    /// study is copied to this computer, while a viewer still shows it: it is
    /// fetched again. The study is told too: a file that is not DICOM does not
    /// say it, and the name of that copy is not one its index has.
    @nonobjc final func setSource(of image: DicomImage?) {
        var path = image?.completePath()
        if let image, let known = path, !FileManager.default.fileExists(atPath: known) {
            // Still the known one when it cannot be had: without a source, the write would name no patient.
            path = image.completePathResolved() ?? known
        }
        setSourceFile(path)
        indexedStudy = image?.series?.study.map { FiledStudy($0) }
    }
}
