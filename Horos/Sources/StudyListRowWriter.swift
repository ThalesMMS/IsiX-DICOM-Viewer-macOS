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

/// Writes a value the user gave to rows of the study list, from a column or
/// from the menu: each row of a shared database is also changed on the computer
/// that shares it, whose next index would otherwise undo the change, and every
/// database a row is of is saved at once. Automatic cleanup reads the lock of a
/// study in the store: a lock kept in the context only does not hold it back.
@MainActor enum StudyListRowWriter {
    struct Change {
        let row: Any
        let key: String
        let value: Any?
    }

    private static let lockKey = "lockedStudy"

    /// Makes `changes`, collected before the first is written, and says once
    /// how many could not be made.
    static func write(_ changes: [Change], shown: DicomDatabase?) {
        var failures = 0
        var written: [(object: NSManagedObject, change: Change, former: Any?)] = []
        // A shared database sends the change on its own, and says itself what its
        // computer did not take. One that refuses it here is not asked again for
        // each of the other rows.
        var serverFailed = false

        for change in changes {
            guard let object = change.row as? NSManagedObject else { continue }
            let server = FederatedStudySearch.server(of: object, shown: shown)
            if server != nil, serverFailed {
                failures += 1
                continue
            }
            var sent = server == nil
            if let raised = HorosObjCException.caught({
                server?.object(object, setValue: change.value, forKey: change.key)
                sent = true
                let former = object.value(forKey: change.key)
                object.setValue(change.value, forKey: change.key)
                written.append((object, change, former))
            }) {
                BrowserObjC.log(raised, stack: true, "StudyListRowWriter.write")
                serverFailed = serverFailed || !sent
                failures += 1
            }
        }

        let unsaved = FederatedStudySearch.save(shown, andOriginsOf: changes.map(\.row))

        // A lock that is not in the store does not protect the study: its row
        // must not show it. Any other value stays in the context for the next
        // save, and the database says that it is not saved. The server of a
        // shared database has the lock whether or not its index is saved here.
        for (object, change, former) in written where change.key == lockKey {
            guard FederatedStudySearch.server(of: object, shown: shown) == nil,
                  let database = FederatedStudySearch.database(of: object, shown: shown),
                  unsaved.contains(where: { $0 === database }) else { continue }
            object.setValue(former, forKey: change.key)
            failures += 1
        }

        if failures > 0 { report(failures) }
    }

    /// Not at once: AppKit may still be ending the edit of a cell.
    private static func report(_ failures: Int) {
        let message = String(format: NSLocalizedString("The change could not be saved for %ld of the selected rows, which stay as they were. Check the disk, or the connection to the computer that shares the database, and try again.", comment: "a value given to rows of the study list, such as the lock; followed by their number"), failures)
        onMainRunLoop {
            HorosAlertPanel.run(title: NSLocalizedString("Changes Not Saved", comment: "title: a save of the database failed"), message: message,
                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }
}
