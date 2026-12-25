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

/// What the opening of a database does with a complete rebuild that did not
/// reach its end (IsiXDatabase's InterruptedRebuild): the person is asked before
/// the index opens, since putting the former one back changes the file.
enum InterruptedRebuildOpening {
    /// Asks what to do with the index at `path`, and puts the former one back
    /// when that is the answer. True when the rebuild goes on once the index is
    /// open. Only the main thread can ask: elsewhere the index opens as it is, and
    /// the next opening asks.
    static func continuesRebuild(ofIndexAt path: String?, versionFile: String?) -> Bool {
        guard let path, let rebuild = InterruptedRebuild.read(besideIndexAt: path), !IndexRebuildsUnderWay.shared.contains(path) else { return false }
        NSLog("--- the rebuild of %@ did not reach its end: its index has part of the studies", path as NSString)
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated {
            switch ask(about: rebuild, indexPath: path) {
            case .goOn: return true
            case .later: return false
            case .restore:
                do {
                    try rebuild.restoreIndex(at: path, versionFile: versionFile)
                } catch {
                    _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Database", comment: ""),
                                                    message: String(format: NSLocalizedString("The previous index could not be restored: %@", comment: ""), error.localizedDescription),
                                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                }
                return false
            }
        }
    }

    @MainActor private static func ask(about rebuild: InterruptedRebuild, indexPath: String) -> InterruptedRebuild.Choice {
        let choices = rebuild.choices(besideIndexAt: indexPath)
        var message = String(format: NSLocalizedString("The application closed while the database in %@ was being rebuilt. Its index has only part of the studies, and your albums, notes and locks are not back yet. The image files were not changed.\n\nContinuing indexes the files that are missing and brings the albums, notes and locks back.", comment: ""),
                             (indexPath as NSString).deletingLastPathComponent)
        if choices.contains(.restore) {
            message += "\n\n" + NSLocalizedString("Restoring puts back the index from before the rebuild. Files added after it are not in that index.", comment: "")
        }
        let answer = HorosAlertPanel.run(title: NSLocalizedString("The database rebuild did not finish", comment: ""), message: message,
                                         defaultButton: NSLocalizedString("Continue Rebuild", comment: ""),
                                         alternateButton: choices.contains(.restore) ? NSLocalizedString("Restore Previous Index", comment: "") : nil,
                                         otherButton: choices.contains(.later) ? NSLocalizedString("Decide Later", comment: "") : nil)
        switch answer {
        case HorosAlertPanel.alternateResponse: return .restore
        case HorosAlertPanel.otherResponse: return .later
        default: return .goOn
        }
    }

    /// The rest of the rebuild, once the incomplete index is open, on the main
    /// thread, with its progress shown as that of the rebuild an opening starts.
    static func goOn(in database: DicomDatabase) {
        let thread = Thread.current
        thread.enterOperation()
        thread.name = NSLocalizedString("Rebuilding database...", comment: "")
        let window = MainActor.assumeIsolated { ThreadModalForWindowController(thread: Thread.main, window: nil) }
        let service = DatabaseRebuildService(database: database)
        service.resuming = true
        service.rebuild(complete: true)
        window.invalidate()
        thread.exitOperation()
    }
}
