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

/// The studies of a patient in a database, newest first: the order the colour
/// and the number of the study of each 2D window go by.
public enum PatientStudyOrder {

    /// What the studies of one patient are found by in a database.
    public enum Patient: Hashable, Sendable {
        /// The identifier the patient's studies begin with.
        case identifier(String)
        /// The name, for a study that has no identifier of its patient.
        case name(String?)

        /// The patient of a study with this identifier and this name: found by
        /// the identifier unless it is empty or "0", which stands for none.
        public init(identifier: String?, name: String?) {
            if let identifier, !identifier.isEmpty, identifier != "0" {
                self = .identifier(identifier)
            } else {
                self = .name(name)
            }
        }

        /// What finds the studies of this patient among those of a database:
        /// the studies whose patient identifier is this one, compared whole,
        /// without regard to case or diacritics, as the newest study of a
        /// patient is looked up. Compared by its beginning, the identifier
        /// "P1" took the studies of "P10" into its order. A patient without
        /// an identifier is found by the name, as it is written.
        public var studiesPredicate: NSPredicate {
            switch self {
            case .identifier(let identifier): return NSPredicate(format: "patientUID ==[cd] %@", identifier)
            case .name(let name?): return NSPredicate(format: "name == %@", name)
            case .name(nil): return NSPredicate(format: "name == nil")
            }
        }
    }

    /// A study as a database has it.
    public struct Study: Sendable, Equatable {
        /// Its instance UID; nil for a study without one.
        public var uid: String?
        public var date: Date?

        public init(uid: String?, date: Date?) {
            self.uid = uid
            self.date = date
        }
    }

    /// The UIDs of `studies` from the newest to the oldest, those without a
    /// date last.
    public static func newestFirst(_ studies: [Study]) -> [String?] {
        studies.sorted { ($1.date ?? .distantPast) < ($0.date ?? .distantPast) }.map(\.uid)
    }

    /// A displayed 2D window, as its mark is made from.
    public struct Window: Sendable, Equatable {
        /// The instance UID of the study it shows.
        public var study: String?
        /// The patient of that study; nil for a window without a study.
        public var patient: Patient?
        /// Whether it shows a series: only the study of such a window takes a colour.
        public var showsSeries: Bool

        public init(study: String?, patient: Patient?, showsSeries: Bool) {
            self.study = study
            self.patient = patient
            self.showsSeries = showsSeries
        }
    }

    /// The mark of each of `windows`, in their order: the colour and the
    /// number of its study among the studies of its own patient, which
    /// `order` gives newest first.
    ///
    /// The windows on screen may be of more than one patient. Ranked among
    /// the studies of the patient of the window that asked, the windows of
    /// another patient had no place there and lost their colour and number,
    /// until one of them asked and took them from the first: the last to ask
    /// decided for all. Each patient's windows are ranked among that
    /// patient's studies, whoever asks.
    ///
    /// nil for a window that shows no colour and no number: one without a
    /// study, one whose patient has one study at most, and every window of a
    /// patient none of whose windows shows a series.
    public static func marks(of windows: [Window], colourCount: Int, order: (Patient) -> [String?]) -> [StudyColour.Mark?] {
        var marks = [StudyColour.Mark?](repeating: nil, count: windows.count)
        var places: [Patient: [Int]] = [:]
        var patients: [Patient] = []
        for (index, window) in windows.enumerated() {
            guard let patient = window.patient else { continue }
            if places[patient] == nil { patients.append(patient) }
            places[patient, default: []].append(index)
        }
        for patient in patients {
            let own = places[patient] ?? []
            let coloured = own.filter { windows[$0].showsSeries }.map { windows[$0].study }
            guard !coloured.isEmpty,
                  let found = StudyColour.marks(viewerStudies: own.map { windows[$0].study }, colouredStudies: coloured,
                                                patientStudies: order(patient), colourCount: colourCount) else { continue }
            for (index, mark) in zip(own, found) { marks[index] = mark }
        }
        return marks
    }

    /// The order of the studies of each patient in each database, kept from
    /// one asking to the next: the windows are coloured at every opening,
    /// change of series and window that comes forward, and a database is only
    /// read for a patient it was not yet asked about. What is kept is
    /// forgotten when a database changes.
    public struct Kept<Database: Hashable & Sendable>: Sendable {
        private struct Asked: Hashable, Sendable {
            var database: Database
            var patient: Patient
        }

        private var known: [Asked: [String?]] = [:]

        public init() {}

        /// The UIDs of the studies of `patient` in `database`, newest first.
        /// `read` gives the patient's studies there, and is only asked the
        /// first time.
        public mutating func order(of patient: Patient, in database: Database, read: () -> [Study]) -> [String?] {
            let asked = Asked(database: database, patient: patient)
            if let kept = known[asked] { return kept }
            let found = PatientStudyOrder.newestFirst(read())
            known[asked] = found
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
