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
import IsiXPreferences
import IsiXStorage

/// What a launch does when the default database does not open: its folder is on
/// a disk that came back read-only, on a server that refuses new files, or its
/// images are on a disk that is not there. Without that database there is
/// nothing to show studies from nor to receive them into, so the user is told
/// which folder it is and why, and chooses another one, tries again, or quits.
/// Another folder is never taken unasked: it would look like an emptied database.
@MainActor enum DefaultDatabaseQuestion {
    /// Opens the default database, asking for as long as it does not open.
    /// Not before first use is answered: there is no location yet.
    static func openOrAsk() {
        guard !DatabaseFirstUse.hasPendingChoice else { return }
        var asked = false
        while true {
            // What was kept is of an attempt before this one.
            _ = DatabaseNotice.takeLaunchReason()
            if DicomDatabase.default() != nil { break }
            asked = true
            ask(reason: DatabaseNotice.takeLaunchReason())
        }
        DatabaseNotice.launchHasAsked()
        if asked { DatabaseFirstUse.databaseDidOpen() }
    }

    private static func ask(reason: String?) {
        let preferences = PreferencesSource.process.preferences
        let folder = DatabaseLocation.defaultPath(in: preferences) ?? preferences[DatabasePreferences.defaultLocation].folder ?? ""
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = NSLocalizedString("Cannot Open Database", comment: "")
        alert.informativeText = String(format: NSLocalizedString("The database in %@ was not opened: %@\n\nCorrect the problem and try again, or choose another folder for the database. Choosing another folder does not move or change this one.", comment: "The default database did not open at launch; its folder, then the reason"),
                                       folder, reason ?? CocoaError(.fileReadUnknown).localizedDescription)
        alert.addButton(withTitle: NSLocalizedString("Try Again", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Choose Folder…", comment: "First use"))
        alert.addButton(withTitle: NSLocalizedString("Quit", comment: "First use"))
        switch alert.runModal() {
        case .alertSecondButtonReturn: chooseFolder(startingAt: URL(fileURLWithPath: (folder as NSString).deletingLastPathComponent))
        case .alertThirdButtonReturn: ApplicationLifecycle.abandonLaunch()
        // Its disk may be there by now.
        default: if let volume = DatabaseVolume.dataVolume(dataFolderLocation: folder) { SandboxFileAccess.restore(onVolume: volume) }
        }
    }

    /// Makes another folder the default location, for good, as the settings do.
    private static func chooseFolder(startingAt folder: URL) {
        guard let location = DatabaseFirstUse.pickFolder(startingAt: folder, defaults: .standard, remembers: { SandboxFileAccess.remember($0) }),
              DatabaseFirstUse.acceptsCloudFolder(location) else { return }
        // The erasing of the database at each startup was accepted for the one
        // that did not open: it is suspended for this launch, as when Documents
        // stands in, and the location that lends is taken back at once.
        ApplicationPreferencesSetup.fallBackToDocumentsDatabase()
        ApplicationPreferencesSetup.endDocumentsStandIn()
        PreferencesSource.process.preferences.set(.folder(location.path), for: DatabasePreferences.defaultLocation)
        ApplicationPreferencesSetup.useDefaultDatabaseLocation()
        PreferencesSource.process.preferences.synchronize()
    }
}
