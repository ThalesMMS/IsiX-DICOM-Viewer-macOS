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

/// The note, the lock and the report of a study, as the index holds them. The
/// note and the lock are only there: neither is in the files of the study nor in
/// its annotations SR, as the comments and the state are. The document of the
/// report is in an SR only while reports are archived, and its name says the
/// patient the study had when it was made. A complete rebuild writes those of
/// every study beside the copy of the former index, and gives them back to the
/// studies it finds.
///
/// A study is named by its Study Instance UID and its patient, since two
/// patients can have studies of one UID.
public struct StudyMarks: Codable, Equatable, Sendable {
    /// The name of the file, beside `Albums.plist`.
    public static let fileName = "StudyMarks.plist"

    public let studyInstanceUID: String
    public let patientUID: String?
    public let note: String?
    public let isLocked: Bool
    /// Nil too in a file written before the reports were kept.
    public let report: Report?

    public struct Report: Codable, Equatable, Sendable {
        /// The document, as the index stores it.
        public let stored: String
        /// Whether no other study of the index had the same Study Instance UID.
        public let isOfTheOnlyStudy: Bool

        public init?(stored: String?, isOfTheOnlyStudy: Bool) {
            guard let stored, !stored.isEmpty else { return nil }
            self.stored = stored
            self.isOfTheOnlyStudy = isOfTheOnlyStudy
        }
    }

    /// Nil for a study with none of them, and for one nothing names.
    public init?(studyInstanceUID: String?, patientUID: String?, note: String?, isLocked: Bool, report: Report? = nil) {
        guard let studyInstanceUID, !studyInstanceUID.isEmpty else { return nil }
        let note = note.flatMap { $0.isEmpty ? nil : $0 }
        guard note != nil || isLocked || report != nil else { return nil }
        self.studyInstanceUID = studyInstanceUID
        self.patientUID = patientUID
        self.note = note
        self.isLocked = isLocked
        self.report = report
    }

    public static func write(_ marks: [StudyMarks], toFile path: String) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        try encoder.encode(marks).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    public static func read(fromFile path: String) throws -> [StudyMarks] {
        try PropertyListDecoder().decode([StudyMarks].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }

    /// Whether these are the marks of a study of the new index. The patient is
    /// not asked of a study named by a key, whose names may have changed.
    public func areOf(studyInstanceUID: String?, patientUID: String?) -> Bool {
        studyInstanceUID == self.studyInstanceUID
            && (ImportMatching.namesStudyByKey(studyInstanceUID) || ImportMatching.isSamePatient(file: self.patientUID, study: patientUID))
    }

    /// The report `marks` have for a study of the new index, as the former one
    /// stored it. The patient a unification wrote in the index alone is not the
    /// one of the files, so the UID is enough where each index has one study of
    /// it: `isTheOnlyStudy` says so of the new one.
    public static func report(ofStudy studyInstanceUID: String, patientUID: String?, isTheOnlyStudy: Bool, in marks: [StudyMarks]) -> String? {
        let withReport = marks.filter { $0.studyInstanceUID == studyInstanceUID && $0.report != nil }
        if let own = withReport.first(where: { $0.areOf(studyInstanceUID: studyInstanceUID, patientUID: patientUID) }) { return own.report?.stored }
        guard isTheOnlyStudy, withReport.count == 1, let report = withReport[0].report, report.isOfTheOnlyStudy else { return nil }
        return report.stored
    }
}
