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

/// CaseAnon numbering and grouping adapted for a transient preview. The source
/// identifiers never enter the result and cannot be recovered from it.
public struct TeachingCasePlan: Sendable, Equatable {
    public struct Subject: Hashable, Sendable {
        fileprivate let id: String
        fileprivate let uid: String
        fileprivate let name: String
        fileprivate let birth: Date?

        public init(patientID: String?, patientUID: String?, name: String?, birth: Date?) {
            id = (patientID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            uid = (patientUID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            self.name = TeachingCasePlan.normalized(name ?? "")
            self.birth = birth
        }

        fileprivate var ambiguous: Bool {
            // The DICOM importer substitutes "No name" for an empty Patient Name.
            if name.split(whereSeparator: \.isWhitespace) == ["NO", "NAME"] { return true }
            let missing = ["", "--", "0", "UNKNOWN", "ANONYMOUS", "ANON", "N/A", "NONE", "NO ID"]
            return missing.contains(uid.uppercased()) || missing.contains(id.uppercased()) || missing.contains(name)
        }
    }

    public enum Failure: Error { case invalidPrefix, invalidNumber, collision }

    public let labels: [String]
    /// Local keys for summary counts, including studies that do not get a label.
    public let patients: [Int]
    /// Study ordinals whose identity was missing or conflicted. These are
    /// deliberately assigned separate cases pending user review.
    public let needsReview: Set<Int>

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    /// Accept decimal digits from the user's keyboard. Use an integer so
    /// labels written to the database always contain the same ASCII digits.
    public static func firstNumber(_ text: String) -> Int? {
        let digits = text.unicodeScalars
        guard (1...9).contains(digits.count) else { return nil }
        var number = 0
        for digit in digits {
            guard digit.properties.numericType == .decimal, let value = digit.properties.numericValue else { return nil }
            number = number * 10 + Int(value)
        }
        return number == 0 ? nil : number
    }

    /// Match both Patient Name and Patient ID. Keep this index only while
    /// the preview is open so prefix edits need no further database fetch.
    public struct Reservations: Sendable {
        private let values: Set<String>

        public init(_ values: [String]) {
            self.values = Set(values.map(TeachingCasePlan.normalized))
        }

        public func next(prefix: String) -> Int {
            let key = TeachingCasePlan.normalized(prefix)
            guard !key.isEmpty else { return 1 }
            var highest = 0
            for value in values where value.hasPrefix(key) {
                let suffix = value.dropFirst(key.count)
                if suffix.count <= 9, suffix.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(suffix) {
                    highest = max(highest, n)
                }
            }
            guard highest == 999_999_999 else { return highest + 1 }
            // A case at the upper limit cannot make every lower number unusable.
            var candidate = 1
            while contains(prefix + (candidate < 10 ? "0" : "") + String(candidate)) {
                candidate += 1
            }
            return candidate
        }

        public func contains(_ label: String) -> Bool {
            values.contains(TeachingCasePlan.normalized(label))
        }
    }

    public init(subjects: [Subject], prefix: String, start: Int, reservations: Reservations,
                includedStudies: Set<Int>? = nil) throws {
        guard !prefix.isEmpty, prefix.utf8.count <= 48, prefix.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }) else { throw Failure.invalidPrefix }
        guard (1...999_999_999).contains(start) else { throw Failure.invalidNumber }

        func conflicts(_ key: KeyPath<Subject, String>) -> Set<String> {
            var first = [String: Subject]()
            var result = Set<String>()
            for subject in subjects {
                let value = subject[keyPath: key]
                if let prior = first.updateValue(subject, forKey: value), prior != subject { result.insert(value) }
            }
            return result
        }

        let conflictingIDs = conflicts(\.id)
        let conflictingUIDs = conflicts(\.uid)
        var numbers = [Subject: Int]()
        var assigned = [Int: Int]()
        var groups = [Int]()
        var next = start
        var review = Set<Int>()
        for (i, subject) in subjects.enumerated() {
            let uncertain = subject.ambiguous || conflictingIDs.contains(subject.id) || conflictingUIDs.contains(subject.uid)
            let group = uncertain ? i : numbers[subject] ?? i
            groups.append(group)
            if !uncertain { numbers[subject] = group }
            guard includedStudies?.contains(i) ?? true else { continue }
            if uncertain { review.insert(i) }
            guard assigned[group] == nil else { continue }
            guard next <= 999_999_999 else { throw Failure.invalidNumber }
            assigned[group] = next
            next += 1
        }

        let width = max(2, String(next - 1).count)
        labels = groups.enumerated().map { index, group in
            guard includedStudies?.contains(index) ?? true, let number = assigned[group] else { return "" }
            let digits = String(number)
            return prefix + String(repeating: "0", count: width - digits.count) + digits
        }
        guard !labels.contains(where: { !$0.isEmpty && reservations.contains($0) }) else { throw Failure.collision }
        patients = groups
        needsReview = review
    }
}

/// The same DICOM UID may occur on two distinct database objects. Require a
/// one-to-one mapping between preview rows and retained objects. Apply the
/// pending state to the batch only once its series transaction commits.
public struct TeachingCaseLinks<Study: AnyObject, Series: AnyObject> {
    private var patients = [String: String]()
    private var cases = [String: String]()
    private var studies = [Int: Study]()
    private var studyNumbers = [ObjectIdentifier: Int]()
    private var series = [Int: Series]()
    private var seriesNumbers = [ObjectIdentifier: Int]()

    public init() {}

    public mutating func accept(caseID: String, patientUID: String, studyNumber: Int, study: Study,
                                seriesNumber: Int, series item: Series) -> Bool {
        let studyID = ObjectIdentifier(study)
        let seriesID = ObjectIdentifier(item)
        guard !patientUID.isEmpty, patientUID != "--",
              patients[caseID] ?? patientUID == patientUID,
              cases[patientUID] ?? caseID == caseID,
              studies[studyNumber] ?? study === study,
              studyNumbers[studyID] ?? studyNumber == studyNumber,
              series[seriesNumber] ?? item === item,
              seriesNumbers[seriesID] ?? seriesNumber == seriesNumber else { return false }
        if series[seriesNumber] == nil {
            patients[caseID] = patientUID
            cases[patientUID] = caseID
            studies[studyNumber] = study
            studyNumbers[studyID] = studyNumber
            series[seriesNumber] = item
            seriesNumbers[seriesID] = seriesNumber
        }
        return true
    }
}

/// Every nonempty source series receives exactly one outcome, including
/// exclusions, refusals and the unstarted tail of a cancelled batch.
public struct TeachingCaseSummary: Sendable {
    public enum Outcome: CaseIterable, Sendable { case imported, skipped, failed, cancelled }
    public enum Reason: Sendable { case document, excluded, verification, orientation, joined, database }
    public struct Note: Sendable {
        public let row: Int
        public let reason: Reason
    }
    public private(set) var notes: [Note] = []
    public struct Counts: Sendable, Equatable {
        public fileprivate(set) var cases = Set<Int>()
        public fileprivate(set) var studies = Set<Int>()
        public fileprivate(set) var series = 0
        public fileprivate(set) var files = 0
    }
    private var totals: [Outcome: Counts] = [:]
    public init() {}
    public mutating func record(_ outcome: Outcome, patient: Int, study: Int, files: Int, note: Reason? = nil) {
        if let note {
            let ordinal = totals.values.reduce(1) { $0 + $1.series }
            notes.append(Note(row: ordinal, reason: note))
        }
        totals[outcome, default: Counts()].cases.insert(patient)
        totals[outcome, default: Counts()].studies.insert(study)
        totals[outcome, default: Counts()].series += 1
        totals[outcome, default: Counts()].files += files
    }
    public subscript(outcome: Outcome) -> Counts { totals[outcome] ?? Counts() }
}
