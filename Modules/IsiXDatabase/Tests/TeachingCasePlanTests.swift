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
import Testing
@testable import IsiXDatabase

struct TeachingCasePlanTests {
    typealias Plan = TeachingCasePlan
    let subjects = [Plan.Subject(patientID: "P1", patientUID: "U1", name: "Name 1", birth: nil),
                    Plan.Subject(patientID: "P1", patientUID: "U1", name: "NAME 1", birth: nil),
                    Plan.Subject(patientID: "P2", patientUID: "U2", name: "Name 2", birth: nil)]

    @Test func reservesBothIdentityFieldsAndKeepsFollowUpsTogether() throws {
        let reservations = Plan.Reservations(["Case-02", " case-04 ", "Case-1a", "case-0.7", "Unrelated"])
        #expect(reservations.next(prefix: "Case-") == 5)
        let plan = try Plan(subjects: subjects, prefix: "Case-", start: 5, reservations: reservations)
        #expect(plan.labels == ["Case-05", "Case-05", "Case-06"])
        #expect(plan.needsReview.isEmpty)
        #expect(throws: Plan.Failure.collision) {
            try Plan(subjects: subjects, prefix: "Case-", start: 3, reservations: reservations)
        }
        #expect(try Plan(subjects: subjects, prefix: "A", start: 99, reservations: reservations).labels == ["A099", "A099", "A100"])
    }

    @Test func uncertainIdentitiesDoNotMerge() throws {
        let missing = Plan.Subject(patientID: nil, patientUID: "U1", name: nil, birth: nil)
        let conflict = Plan.Subject(patientID: "P1", patientUID: "U1", name: "Name 1", birth: .distantPast)
        let plan = try Plan(subjects: subjects + [missing, missing, conflict], prefix: "E_", start: 1, reservations: .init([]))
        #expect(plan.needsReview == [0, 1, 3, 4, 5])
        #expect(Set(plan.labels).count == 6)
    }

    @Test func conflictingDatabaseIdentitiesAndMissingUIDRequireReview() throws {
        let other = Plan.Subject(patientID: "P3", patientUID: "U1", name: "Name 1", birth: nil)
        let placeholder = Plan.Subject(patientID: "P4", patientUID: "--", name: "Name 4", birth: nil)
        let plan = try Plan(subjects: subjects + [other, placeholder, placeholder], prefix: "C", start: 1,
                            reservations: .init([]))
        #expect(plan.needsReview == [0, 1, 3, 4, 5])
        #expect(Set(plan.labels).count == 6)
    }

    @Test func exclusionsOnlyReserveNumbersForIncludedStudies() throws {
        let unknown = Plan.Subject(patientID: nil, patientUID: nil, name: nil, birth: nil)
        let reserved = Plan.Reservations(["Case-02", ""])
        let list = [unknown] + subjects
        let plan = try Plan(subjects: list, prefix: "Case-", start: 1, reservations: reserved, includedStudies: [1, 2])
        #expect(plan.labels == ["", "Case-01", "Case-01", ""])
        #expect(plan.needsReview.isEmpty)
        #expect(plan.patients == [0, 1, 1, 3])
        #expect(throws: Plan.Failure.collision) {
            try Plan(subjects: list, prefix: "Case-", start: 1, reservations: reserved, includedStudies: [1, 2, 3])
        }
        let upper = Plan.Reservations(["Case-999999999", "Case-01"])
        #expect(upper.next(prefix: "Case-") == 2)
        let last = try Plan(subjects: subjects, prefix: "C", start: 999_999_999,
                            reservations: reserved, includedStudies: [2])
        #expect(last.labels == ["", "", "C999999999"])
    }

    @Test func localDecimalEntryAlwaysProducesASCIILabels() throws {
        for text in ["005", "٥", "۰۵", "०५", "０５"] {
            let start = try #require(Plan.firstNumber(text))
            let result = try Plan(subjects: subjects, prefix: "Case-", start: start, reservations: .init([]))
            #expect(result.labels == ["Case-05", "Case-05", "Case-06"])
        }
        #expect(Plan.firstNumber("٩٩٩٩٩٩٩٩٩") == 999_999_999)
        for text in ["", "٠", "0000000001", "1.2", "١٫٢", "-1", "3 ", "1e2", "Ⅲ", "½", "²"] {
            #expect(Plan.firstNumber(text) == nil)
        }
    }

    @Test func labelBounds() {
        for prefix in ["", "../", "bad^name", String(repeating: "a", count: 49)] {
            #expect(throws: Plan.Failure.invalidPrefix) {
                try Plan(subjects: subjects, prefix: prefix, start: 1, reservations: .init([]))
            }
        }
        for start in [Int.max, -1, 0, 999_999_999] {
            #expect(throws: Plan.Failure.invalidNumber) {
                try Plan(subjects: subjects, prefix: "Case-", start: start, reservations: .init([]))
            }
        }
    }

    @Test func placeholderNamesAndIDsRequireReview() throws {
        let unknown = Plan.Subject(patientID: "P", patientUID: "U1", name: "UNKNOWN", birth: nil)
        let noID = Plan.Subject(patientID: "0", patientUID: "U2", name: "Name", birth: nil)
        let plan = try Plan(subjects: [unknown, unknown, noID, noID], prefix: "C", start: 1, reservations: .init([]))
        #expect(plan.needsReview == [0, 1, 2, 3])
        #expect(Set(plan.labels).count == 4)
    }

    @Test(arguments: ["No name", "  nO NaME  ", "NO   NAME", "no\tname"])
    func importedMissingNameSeparatesStudiesAndReviewsOnlyIncludedOnes(name: String) throws {
        let subject = Plan.Subject(patientID: "P42", patientUID: "NO NAME-P42-", name: name, birth: nil)
        let plan = try Plan(subjects: [subject, subject], prefix: "Case-", start: 1, reservations: .init([]))
        #expect(plan.patients == [0, 1])
        #expect(plan.labels == ["Case-01", "Case-02"])
        #expect(plan.needsReview == [0, 1])

        let filtered = try Plan(subjects: [subject, subject] + subjects, prefix: "Case-", start: 1,
                                reservations: .init([]), includedStudies: [1, 2, 3])
        #expect(filtered.labels == ["", "Case-01", "Case-02", "Case-02", ""])
        #expect(filtered.needsReview == [1])
    }

    @Test func incompleteSeriesDoesNotCountAsImported() {
        var totals = TeachingCaseSummary()
        totals.record(.imported, patient: 0, study: 0, files: 1)
        totals.record(.imported, patient: 0, study: 0, files: 2)
        totals.record(.imported, patient: 0, study: 1, files: 1)
        totals.record(.failed, patient: 0, study: 1, files: 2, note: .database)
        totals.record(.skipped, patient: 2, study: 2, files: 1, note: .document)
        totals.record(.cancelled, patient: 2, study: 2, files: 5)
        #expect(totals[.imported].cases.count == 1)
        #expect(totals[.imported].studies.count == 2)
        #expect(totals[.imported].series == 3)
        #expect(totals[.imported].files == 4)
        #expect(totals[.failed].files == 2)
        #expect(totals[.skipped].files == 1)
        #expect(totals[.cancelled].files == 5)
        #expect(totals.notes.map(\.row) == [4, 5])
        #expect(totals.notes.map(\.reason) == [.database, .document])
    }

    @Test func rejectsSplitOrMergedDatabaseRecordsBeforeCommit() {
        final class Record {}
        let study = Record(), first = Record(), second = Record(), otherStudy = Record()
        var committed = TeachingCaseLinks<Record, Record>()
        #expect(committed.accept(caseID: "A", patientUID: "U", studyNumber: 0, study: study, seriesNumber: 1, series: first) == true)
        var pending = committed
        #expect(pending.accept(caseID: "A", patientUID: "U", studyNumber: 0, study: study, seriesNumber: 2, series: second) == true)
        #expect(pending.accept(caseID: "A", patientUID: "U", studyNumber: 0, study: study, seriesNumber: 2, series: second) == true)
        #expect(pending.accept(caseID: "A", patientUID: "U", studyNumber: 0, study: otherStudy, seriesNumber: 2, series: second) == false)
        #expect(pending.accept(caseID: "A", patientUID: "U", studyNumber: 0, study: study, seriesNumber: 2, series: Record()) == false)
        #expect(pending.accept(caseID: "A", patientUID: "U", studyNumber: 0, study: study, seriesNumber: 3, series: first) == false)
        #expect(pending.accept(caseID: "A", patientUID: "U", studyNumber: 1, study: study, seriesNumber: 3, series: Record()) == false)
        #expect(pending.accept(caseID: "A", patientUID: "V", studyNumber: 1, study: otherStudy, seriesNumber: 3, series: Record()) == false)
        #expect(pending.accept(caseID: "B", patientUID: "U", studyNumber: 1, study: otherStudy, seriesNumber: 3, series: Record()) == false)
        #expect(pending.accept(caseID: "B", patientUID: "--", studyNumber: 1, study: otherStudy, seriesNumber: 3, series: Record()) == false)
        #expect(committed.accept(caseID: "A", patientUID: "U", studyNumber: 0, study: study, seriesNumber: 2, series: Record()) == true)
        #expect(committed.accept(caseID: "A", patientUID: "U", studyNumber: 1, study: otherStudy, seriesNumber: 3, series: Record()) == true)
    }
}
