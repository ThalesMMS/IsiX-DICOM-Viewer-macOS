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
import Synchronization

/// Says what a database met while it opened: an index that was damaged and set
/// aside, one that cannot be read, a folder that cannot be made. A database
/// that opens empty without a word looks like one that was erased.
///
/// Databases open on any thread: the default one on the main thread, a source
/// chosen in the Sources list on a thread of its own, and those the web portal
/// or an XML-RPC call reaches on the thread that answers it.
enum DatabaseNotice {
    /// Whether the user asked, on screen, for the database this thread opens.
    /// Set around an opening on another thread; the main thread needs none.
    @TaskLocal static var isAskedOnScreen = false

    /// On the main thread, in an alert, now. For an opening the user asked for
    /// on another thread, in the same alert, from the main run loop and without
    /// waiting for it: the thread may hold what the main one needs. For any
    /// other, whose requests may come again and again with nobody there, in the
    /// notices panel, unless hideListenerError asks for silence. The caller logs.
    static func openingTrouble(title: String, message: String, critical: Bool = false) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { alert(title: title, message: message, critical: critical) }
        } else if isAskedOnScreen {
            onMainRunLoop { alert(title: title, message: message, critical: critical) }
        } else if !PreferencesSource.process.preferences[NetworkPreferences.hidesListenerErrors] {
            NetworkNotices.post(title: title, message: message.replacingOccurrences(of: "\r", with: "\n"))
        }
    }

    /// Why the default database did not open, kept while the launch has still to
    /// ask what to do without it (DefaultDatabaseQuestion): the question says it.
    /// Something asks for that database again and again before then, as the main
    /// nib loads, and each time would have an alert of its own.
    private static let launch = Mutex<(hasAsked: Bool, reason: String?)>((false, nil))

    /// Whether `reason` waits for the question of the launch. The first of an
    /// attempt is the cause; those after it come of it.
    @discardableResult
    static func keepsForLaunch(_ reason: String) -> Bool {
        launch.withLock { launch in
            guard !launch.hasAsked else { return false }
            launch.reason = launch.reason ?? reason
            return true
        }
    }

    /// The reason kept, which is kept no longer.
    static func takeLaunchReason() -> String? {
        launch.withLock { launch in
            defer { launch.reason = nil }
            return launch.reason
        }
    }

    /// The default database is open: from here on each trouble is said as it comes.
    static func launchHasAsked() {
        launch.withLock { $0 = (true, nil) }
    }

    /// A database did not open: said now, or by the question of the launch.
    static func notOpened(title: String, message: String) {
        if !keepsForLaunch(message) { openingTrouble(title: title, message: message) }
    }

    @MainActor private static func alert(title: String, message: String, critical: Bool) {
        if critical {
            HorosAlertPanel.runCritical(title: title, message: message, defaultButton: NSLocalizedString("Continue", comment: ""),
                                        alternateButton: nil, otherButton: nil)
        } else {
            HorosAlertPanel.run(title: title, message: message, defaultButton: NSLocalizedString("OK", comment: ""),
                                alternateButton: nil, otherButton: nil)
        }
    }
}
