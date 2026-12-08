//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// Whether a study counts as opened: for the dot the study list can show
/// before its name, for the commands of the list that set it by hand, and for
/// the automatic cleanup, which keeps a study by the last time it was opened.
///
/// A study is opened when a 2D viewer loads one of its series: the load writes
/// the moment in the study's `dateOpened` and in the series'. The 3D and MPR
/// windows, the links and XML-RPC open their images through that load, so
/// they write it too; the preview of the database window does not. A series
/// that comes in later moves the study's `dateAdded`, which the import writes
/// together with the series', and the study reads as not opened again until
/// it is opened.
///
/// The counting starts when the application first ran with the mark: a study
/// a database already held then, never opened, counts as opened, so that an
/// older database does not show every study as new. No study is written for
/// that; the moment is kept in the preferences.
public enum StudyOpening {
    /// The counting start the preferences keep, in seconds since the reference
    /// date; none while nothing was kept (0).
    public static func countingStart(stored: Double) -> Date? {
        stored > 0 ? Date(timeIntervalSinceReferenceDate: stored) : nil
    }

    /// Whether the study is not opened: never opened and added since the
    /// counting started, or opened before its last series came in. A study
    /// without a date added counts as opened, as does any study never opened
    /// while there is no counting start.
    public static func isNotOpened(dateOpened: Date?, dateAdded: Date?, countingStart: Date?) -> Bool {
        guard let dateAdded else { return false }
        if let dateOpened { return dateOpened < dateAdded }
        guard let countingStart else { return false }
        // Date's >= operator can link a Foundation symbol unavailable on older systems.
        return !(dateAdded < countingStart)
    }

    /// What the list's contextual menu does to the selected studies.
    public enum Mark: Equatable, Sendable {
        /// "Mark as Opened".
        case opened
        /// "Mark as Not Opened".
        case notOpened
    }

    /// The one command the menu offers, named after the selection: "Mark as
    /// Opened" when a selected study is not opened, otherwise "Mark as Not
    /// Opened"; none without a study.
    public static func mark(forSelection notOpened: [Bool]) -> Mark? {
        guard !notOpened.isEmpty else { return nil }
        return notOpened.contains(true) ? .opened : .notOpened
    }

    /// The `dateOpened` the command writes in a study.
    ///
    /// Opened: now, or the date the study was added when that is later (a
    /// clock set back), so that it reads as opened.
    ///
    /// Not opened: none, for a study that then reads as not opened. A study
    /// added before the counting started would read as opened without one:
    /// it gets the second before its last series came in, which reads as
    /// opened before that series. A study without a date added cannot read as
    /// not opened, and gets none.
    ///
    /// The series keep the moments they were opened: the automatic cleanup
    /// still finds them (`lastOpened`).
    public static func dateOpened(after mark: Mark, now: Date, dateAdded: Date?, countingStart: Date?) -> Date? {
        switch mark {
        case .opened:
            guard let dateAdded, dateAdded > now else { return now }
            return dateAdded
        case .notOpened:
            guard let dateAdded, !isNotOpened(dateOpened: nil, dateAdded: dateAdded, countingStart: countingStart) else { return nil }
            return dateAdded.addingTimeInterval(-1)
        }
    }

    /// The last time the study was opened, as the automatic cleanup judges it:
    /// the later of the study's `dateOpened` and the latest of its series'.
    /// Marking a study as not opened by hand changes only the study's date,
    /// and its series keep the moments they were opened, so the cleanup keeps
    /// it as long as it did before; marking it as opened only moves the date
    /// later. Never earlier than the study's own date: the cleanup keeps no
    /// study for a shorter time than before.
    ///
    /// None, for the date added, when only the study has a date and it is
    /// earlier than its date added: a study never opened that a database held
    /// before the counting started and that was marked as not opened by hand,
    /// whose date is the second before its date added. Any other study with
    /// only such a date is then judged by its date added, which keeps it longer.
    public static func lastOpened(study: Date?, series: Date?, dateAdded: Date?) -> Date? {
        guard let latest = [study, series].compactMap({ $0 }).max() else { return nil }
        if series == nil, let dateAdded, latest < dateAdded { return nil }
        return latest
    }
}

// Here rather than beside the other row rules: StudyListRowRules.swift is
// compiled on its own by checks that take only that file.
extension StudyListRowStyle {
    /// Whether the name of a study shows the dot of a study not opened, and
    /// its tool tip says so: only in that mode, for a study StudyOpening reads
    /// as not opened. The dates are read only in that mode.
    public static func showsNotOpenedDot(mode: IconMode, dateOpened: () -> Date?, dateAdded: () -> Date?, countingStart: () -> Date?) -> Bool {
        guard mode == .notOpened else { return false }
        return StudyOpening.isNotOpened(dateOpened: dateOpened(), dateAdded: dateAdded(), countingStart: countingStart())
    }
}
