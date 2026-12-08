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

/// Which of the studies open in 2D windows are previous exams of their
/// patient: older than the study the patient's exams are compared with.
///
/// Studies are compared by calendar day: two studies of one day are not
/// previous to each other. A study without a date, or without a patient to
/// compare, is never previous. Patients are compared without case, accents,
/// width or the blanks around their identifier. The modality is not looked at.
public enum PreviousStudyRule {

    /// The study a patient's exams are compared with.
    public enum Reference: Int, Sendable, Equatable, CaseIterable {
        /// The newest study of the patient in the database the study is in,
        /// open or not: an older exam opened alone is a previous one.
        case database = 0
        /// The newest study of the patient open in a 2D window: an exam is a
        /// previous one only beside a newer one.
        case openWindows = 1

        /// The reference a stored number names; the database for any other.
        public init(stored: Int) {
            self = Reference(rawValue: stored) ?? .database
        }
    }

    /// The study of a 2D window.
    public struct OpenStudy: Sendable, Equatable {
        /// The identifier of its patient, as the study has it.
        public var patient: String
        public var date: Date?
        /// The date of the newest study of the patient in the database the
        /// study is in; nil when the database was not asked, or has no dated
        /// study of the patient.
        public var newestInDatabase: Date?

        public init(patient: String, date: Date?, newestInDatabase: Date? = nil) {
            self.patient = patient
            self.date = date
            self.newestInDatabase = newestInDatabase
        }
    }

    /// What the studies of one patient have in common, from the identifier a
    /// study has; nil for no patient, and for "0", which stands for none.
    public static func patientKey(_ patient: String) -> String? {
        let value = patient.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, value != "0" else { return nil }
        return value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The newest of the dates of a patient's studies; nil when none has one.
    public static func newest(of dates: some Sequence<Date?>) -> Date? {
        var newest: Date?
        for case let date? in dates {
            if let known = newest, !(known < date) { continue }
            newest = date
        }
        return newest
    }

    /// The indices of the open studies that are previous exams.
    ///
    /// With `.openWindows`, a study is compared with the newest of `studies`
    /// of its patient. With `.database`, also with the newest study of the
    /// patient in its database: the open studies still count, so that of two
    /// studies of one patient read from two databases the older one is the
    /// previous exam, as it is when one database has both.
    public static func previousIndices(among studies: [OpenStudy], reference: Reference,
                                       calendar: Calendar = Calendar(identifier: .gregorian)) -> IndexSet {
        func day(_ date: Date?) -> Date? {
            date.map { calendar.startOfDay(for: $0) }
        }
        var newestOpen: [String: Date] = [:]
        for study in studies {
            guard let key = patientKey(study.patient), let date = day(study.date) else { continue }
            // Not `>=`: between two dates it is a Foundation symbol the oldest system the application runs on lacks.
            if let known = newestOpen[key], !(known < date) { continue }
            newestOpen[key] = date
        }
        var previous = IndexSet()
        for (index, study) in studies.enumerated() {
            guard let key = patientKey(study.patient), let date = day(study.date), var latest = newestOpen[key] else { continue }
            if reference == .database, let inDatabase = day(study.newestInDatabase), latest < inDatabase {
                latest = inDatabase
            }
            if date < latest { previous.insert(index) }
        }
        return previous
    }

    /// The date of the newest study of each patient in each database, kept
    /// from one asking to the next: marking the windows asks often, and a
    /// database is only read for a patient it was not yet asked about. What
    /// is kept is forgotten when a database changes.
    public struct NewestStudies<Database: Hashable & Sendable>: Sendable {
        private struct Patient: Hashable, Sendable {
            var database: Database
            var key: String
        }

        private var known: [Patient: Date?] = [:]

        public init() {}

        /// The date of the newest study of `patient` in `database`. `read`
        /// gives the dates of the patient's studies there, and is only asked
        /// the first time; it is never asked for no patient.
        public mutating func newest(of patient: String, in database: Database, read: () -> [Date?]) -> Date? {
            guard let key = PreviousStudyRule.patientKey(patient) else { return nil }
            let asked = Patient(database: database, key: key)
            if let kept = known[asked] { return kept }
            let found = PreviousStudyRule.newest(of: read())
            known[asked] = .some(found)
            return found
        }

        /// A database changed: every patient is read again when next asked.
        public mutating func forgetAll() {
            known.removeAll()
        }

        /// How many patients are kept.
        public var count: Int { known.count }
    }
}
