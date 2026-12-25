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

/// Who a study says it is of, as a local study or the answer of a node has it.
///
/// A study acquired under the wrong patient and corrected on the PACS keeps
/// its UIDs. The copy received before the correction then has the Study
/// Instance UID of the corrected one and another patient, and the UID alone
/// takes one for the other. This tells the two apart.
public struct StudyPatientIdentity: Hashable, Sendable {
    public let patientID: String?
    public let name: String?
    /// The identifier the database tells patients apart by (the study's
    /// patientUID): a file of a study joins the local one that has the same.
    public let databaseKey: String?

    public init(patientID: String?, name: String?, databaseKey: String?) {
        self.patientID = patientID
        self.name = name
        self.databaseKey = databaseKey
    }

    /// Whether `other` is certainly another patient: both the Patient ID and
    /// the name are stated on the two sides, and both differ. A name that
    /// differs in case, accents, order, its component groups or a part that
    /// one side leaves out is the same name, and the birth date is not asked:
    /// what is not certain is the same patient, so that a node which writes a
    /// patient in its own way does not have a study retrieved again each time.
    /// So are two studies of one database key, which would be one study here.
    public func isAnother(than other: StudyPatientIdentity?) -> Bool {
        guard let other, !hasDatabaseKey(of: other), let id = Self.folded(patientID), let otherID = Self.folded(other.patientID),
              id != otherID else { return false }
        let names = Self.nameForms(name), others = Self.nameForms(other.name)
        guard !names.isEmpty, !others.isEmpty else { return false }
        return !Self.compatible(names, others)
    }

    /// Among `studies`, local copies of one study, the one of this patient:
    /// first one that says so, then one that is not certainly another's. Nil
    /// when every copy is of another patient.
    public func choose<Study>(among studies: [Study], patient: (Study) -> StudyPatientIdentity) -> Study? {
        studies.first { isSame(as: patient($0)) } ?? studies.first { !isAnother(than: patient($0)) }
    }

    /// Whether `other` certainly is this patient: the same database key, or the
    /// same Patient ID with a name that agrees.
    public func isSame(as other: StudyPatientIdentity) -> Bool {
        if hasDatabaseKey(of: other) { return true }
        guard let id = Self.folded(patientID), id == Self.folded(other.patientID) else { return false }
        return Self.compatible(Self.nameForms(name), Self.nameForms(other.name))
    }

    /// Whether the database keeps both under one patient; false when a side has no key.
    public func hasDatabaseKey(of other: StudyPatientIdentity) -> Bool {
        guard let key = Self.folded(databaseKey) else { return false }
        return key == Self.folded(other.databaseKey)
    }

    private static func compatible(_ names: [Set<String>], _ others: [Set<String>]) -> Bool {
        names.contains { name in others.contains { name.isSubset(of: $0) || $0.isSubset(of: name) } }
    }

    /// The words of each group (alphabetic, ideographic, phonetic) of a name.
    private static func nameForms(_ name: String?) -> [Set<String>] {
        (folded(name) ?? "").split(separator: "=").compactMap { group in
            let text = group.filter { $0 != "'" && $0 != "’" }
            let words = Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init))
            return words.isEmpty ? nil : words
        }
    }

    /// Without what a node may write differently; nil for an empty text.
    private static func folded(_ text: String?) -> String? {
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return text?.isEmpty == false ? text : nil
    }
}

/// What is here of a study for one patient: the series another reader finds,
/// without those of a copy under another patient. A retrieve that counted them
/// as received asked for nothing, and the corrected study never arrived.
/// Without a patient it reads what the other reader does.
public struct PatientSeriesReader: LocalSeriesReading {
    private let reader: any LocalSeriesReading
    private let patient: StudyPatientIdentity?

    public init(reader: any LocalSeriesReading, patient: StudyPatientIdentity?) {
        self.reader = reader
        self.patient = patient
    }

    public func series(ofStudyInstanceUID studyInstanceUID: String) throws -> [LocalSeriesSnapshot] {
        let series = try reader.series(ofStudyInstanceUID: studyInstanceUID)
        guard let patient else { return series }
        return series.filter { !patient.isAnother(than: $0.patient) }
    }

    public func fileCount(ofStudy study: LocalRecordIdentifier, seriesInstanceUID: String?) throws -> Int {
        try reader.fileCount(ofStudy: study, seriesInstanceUID: seriesInstanceUID)
    }
}
