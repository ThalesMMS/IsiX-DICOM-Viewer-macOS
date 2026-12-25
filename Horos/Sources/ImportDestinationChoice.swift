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

/// Which database takes what is opened from the Finder, the Dock, a script or
/// a plugin, chosen once as the import begins: the database shown or, while a
/// disc is browsed, the active local one (IsiXDatabase's ImportDestination).
/// The window stays on the disc, whose viewers a switch would close, so the
/// user is told where the studies went.
@MainActor enum ImportDestinationChoice {
    static func database(shown: DicomDatabase?) -> DicomDatabase? {
        guard let shown, ImportDestination(shownIsLocal: shown.isLocal(), shownIsReadOnly: shown.isReadOnly) == .activeLocal else { return shown }
        return DicomDatabase.activeLocal()
    }

    /// Whether an import into `database` goes past the read-only one shown.
    static func passes(_ shown: DicomDatabase?, into database: DicomDatabase?) -> Bool {
        guard let shown, let database, shown !== database else { return false }
        return Self.database(shown: shown) === database
    }

    /// The options of such an import: the list shows other studies, and its
    /// albums are of another database.
    static let optionsPastTheShown: [AnyHashable: Any] = ["selectStudy": NSNumber(value: false), "addToAlbum": NSNumber(value: false)]

    /// Says, in a sheet of the database window, where the studies go. The
    /// import does not wait for it.
    static func tell(_ destination: DicomDatabase?, in browser: BrowserController) {
        guard let destination, let shown = browser.database, let window = browser.window else { return }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("The studies are being imported into the local database", comment: "Files opened while a disc is browsed: title")
        alert.informativeText = String(format: NSLocalizedString("The database shown, %@, is read-only and takes no new studies. What you opened goes to %@.", comment: "Files opened while a disc is browsed; the name of the database shown, then that of the local one"),
                                       shown.name ?? "", destination.name ?? "")
        alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Show Local Database", comment: "Files opened while a disc is browsed: button"))
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { browser.database = destination }
        }
    }
}
