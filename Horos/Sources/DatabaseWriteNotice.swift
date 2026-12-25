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
import IsiXPreferences
import Synchronization

/// Says that what is changed in a database is not kept: once when it opens
/// read-only, and once for each run of saves that fail afterwards, whose
/// callers mostly do not look at the answer.
extension DatabaseNotice {
    private static let failingSaves = Mutex(SaveFailureRuns())

    /// Marks a database whose index takes no writes as read-only, which keeps
    /// what edits it away. Asked as soon as the index is open, before the
    /// opening works on it.
    static func noteWriteAccess(of database: DicomDatabase) -> IndexWriteAccess {
        let access = IndexWriteAccess(ofIndexAt: database.sqlFilePath ?? "",
                                      store: database.managedObjectContext?.persistentStoreCoordinator?.persistentStores.first)
        database.isReadOnly = access != .writable
        return access
    }

    /// The user asked for a database that opened without taking changes. From
    /// the main run loop on any thread: a database is not finished while it opens.
    static func openedReadOnly(_ access: IndexWriteAccess, path: String) {
        let format: String
        switch access {
        case .writable: return
        case .fileRefusesWrites:
            format = NSLocalizedString("The database at %@ was opened read-only: its index, Database.sql, cannot be written with the permissions this account has. Its studies can be viewed, but states, comments, albums and key images cannot be changed.", comment: "a database opened read-only")
        case .folderRefusesWrites:
            format = NSLocalizedString("The database at %@ was opened read-only: its folder cannot be written, because of its permissions or because the disk is read-only. Its studies can be viewed, but states, comments, albums and key images cannot be changed.", comment: "a database opened read-only")
        }
        NSLog("---- database opened read-only: %@", String(describing: access))
        guard Thread.isMainThread || isAskedOnScreen else { return }
        let message = String(format: format, path)
        onMainRunLoop {
            HorosAlertPanel.run(title: NSLocalizedString("Read-Only Database", comment: "title: a database opened read-only"), message: message,
                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    /// How a save of `database` ended, on any thread. The first failure of a
    /// run is said from the main run loop: the caller may be in the middle of a
    /// change. Not while the database opens, nor for the work in the background
    /// of one that opened read-only, which was said then; with listener errors
    /// hidden, no work in the background is; a failure that is not said begins
    /// no run, so that the next one of the user's own changes is.
    static func saved(_ saved: Bool, by database: DicomDatabase, hadChanges: Bool, reason: String?) {
        guard database.hasFinishedOpening, database.isMainDatabase() || !database.isReadOnly, let indexPath = database.sqlFilePath,
              saved || Thread.isMainThread || !PreferencesSource.process.preferences[NetworkPreferences.hidesListenerErrors],
              failingSaves.withLock({ $0.beginsRun(at: indexPath, saved: saved, hadChanges: hadChanges) }) else { return }
        let message = String(format: NSLocalizedString("The last changes to the database at %@ could not be saved: %@\n\nThey are lost if IsiX DICOM Viewer closes the database before a save succeeds.", comment: "a save of the database failed; the path, then the reason"),
                             (indexPath as NSString).deletingLastPathComponent, reason ?? "")
        onMainRunLoop {
            HorosAlertPanel.run(title: NSLocalizedString("Changes Not Saved", comment: "title: a save of the database failed"), message: message,
                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }
}
