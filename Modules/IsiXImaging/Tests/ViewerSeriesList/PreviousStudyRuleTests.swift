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
@testable import IsiXImaging

@Suite struct PreviousStudyRuleTests {
    typealias OpenStudy = PreviousStudyRule.OpenStudy

    private func day(_ text: String, hour: Int = 10) -> Date {
        let parts = text.split(separator: "-").map { Int($0)! }
        var components = DateComponents()
        (components.year, components.month, components.day, components.hour) = (parts[0], parts[1], parts[2], hour)
        return Calendar(identifier: .gregorian).date(from: components)!
    }

    private func previous(_ studies: [OpenStudy], _ reference: PreviousStudyRule.Reference) -> [Int] {
        Array(PreviousStudyRule.previousIndices(among: studies, reference: reference))
    }

    // MARK: The reference

    @Test func theDatabaseIsTheReferenceUnlessTheOpenWindowsAreChosen() {
        #expect(PreviousStudyRule.Reference(stored: 0) == .database)
        #expect(PreviousStudyRule.Reference(stored: 1) == .openWindows)
        // Anything else a preference may hold reads as installed.
        #expect(PreviousStudyRule.Reference(stored: 7) == .database)
        #expect(PreviousStudyRule.Reference(stored: -1) == .database)
        #expect(PreviousStudyRule.Reference.allCases.map(\.rawValue) == [0, 1])
    }

    // MARK: Among the open windows

    @Test func amongTheOpenWindowsEveryStudyOlderThanTheNewestOfItsPatientIsPrevious() {
        #expect(previous([OpenStudy(patient: "P1", date: day("2026-10-19"))], .openWindows) == [])
        #expect(previous([OpenStudy(patient: "P1", date: day("2026-10-19")), OpenStudy(patient: "P1", date: day("2025-03-01"))],
                         .openWindows) == [1])
        #expect(previous([OpenStudy(patient: "P1", date: day("2024-01-01")), OpenStudy(patient: "P1", date: day("2026-10-19")),
                          OpenStudy(patient: "P1", date: day("2025-03-01"))], .openWindows) == [0, 2])
        // Each patient has a newest study of its own.
        #expect(previous([OpenStudy(patient: "P1", date: day("2026-10-19")), OpenStudy(patient: "P1", date: day("2025-03-01")),
                          OpenStudy(patient: "P2", date: day("2020-01-01")), OpenStudy(patient: "P2", date: day("2021-01-01"))],
                         .openWindows) == [1, 2])
        #expect(previous([OpenStudy(patient: "P1", date: day("2026-10-19")), OpenStudy(patient: "P2", date: day("2025-03-01"))],
                         .openWindows) == [])
    }

    @Test func theOpenWindowsDoNotAskTheDatabase() {
        // A newer study in the database, not open: nothing is previous to it.
        let alone = OpenStudy(patient: "P1", date: day("2025-03-01"), newestInDatabase: day("2026-10-19"))
        #expect(previous([alone], .openWindows) == [])
        let beside = OpenStudy(patient: "P1", date: day("2025-06-01"), newestInDatabase: day("2026-10-19"))
        #expect(previous([alone, beside], .openWindows) == [0])
    }

    // MARK: In the database

    @Test func anOlderStudyThanTheNewestOfTheDatabaseIsPreviousOpenedAlone() {
        let older = OpenStudy(patient: "P1", date: day("2025-03-01"), newestInDatabase: day("2026-10-19"))
        #expect(previous([older], .database) == [0])
        // The newest one of the database is not, alone or beside the older one.
        let newest = OpenStudy(patient: "P1", date: day("2026-10-19"), newestInDatabase: day("2026-10-19"))
        #expect(previous([newest], .database) == [])
        #expect(previous([newest, older], .database) == [1])
        // Two older studies compared: both are previous exams.
        let oldest = OpenStudy(patient: "P1", date: day("2024-01-01"), newestInDatabase: day("2026-10-19"))
        #expect(previous([older, oldest], .database) == [0, 1])
    }

    @Test func theDatabaseComparesByDayToo() {
        let morning = OpenStudy(patient: "P1", date: day("2026-10-19", hour: 8), newestInDatabase: day("2026-10-19", hour: 20))
        #expect(previous([morning], .database) == [])
        let dayBefore = OpenStudy(patient: "P1", date: day("2026-10-18", hour: 23), newestInDatabase: day("2026-10-19", hour: 1))
        #expect(previous([dayBefore], .database) == [0])
    }

    @Test func aDatabaseThatWasNotAskedLeavesTheOpenWindowsToSay() {
        // No answer from the database: as among the open windows.
        #expect(previous([OpenStudy(patient: "P1", date: day("2025-03-01"))], .database) == [])
        #expect(previous([OpenStudy(patient: "P1", date: day("2026-10-19")), OpenStudy(patient: "P1", date: day("2025-03-01"))],
                         .database) == [1])
    }

    @Test func studiesOfOnePatientReadFromTwoDatabasesAreComparedWithEachOtherToo() {
        // Each is the newest of its own database; side by side the older one is the previous exam.
        let here = OpenStudy(patient: "P1", date: day("2025-03-01"), newestInDatabase: day("2025-03-01"))
        let there = OpenStudy(patient: "P1", date: day("2026-10-19"), newestInDatabase: day("2026-10-19"))
        #expect(previous([here, there], .database) == [0])
        // Each one compared with its own database: the open one of the other is its newest, and older than this database's.
        let behind = OpenStudy(patient: "P1", date: day("2026-01-01"), newestInDatabase: day("2026-12-01"))
        #expect(previous([here, behind], .database) == [0, 1])
    }

    // MARK: Who is compared

    @Test func aStudyWithoutADateOrWithoutAPatientIsNeverPrevious() {
        for reference in PreviousStudyRule.Reference.allCases {
            #expect(previous([OpenStudy(patient: "P1", date: day("2026-10-19")), OpenStudy(patient: "P1", date: nil, newestInDatabase: day("2026-10-19"))],
                             reference) == [])
            #expect(previous([OpenStudy(patient: "", date: day("2026-10-19"), newestInDatabase: day("2026-12-01")),
                              OpenStudy(patient: "", date: day("2025-03-01"), newestInDatabase: day("2026-12-01"))], reference) == [])
            #expect(previous([OpenStudy(patient: "0", date: day("2026-10-19"), newestInDatabase: day("2026-12-01")),
                              OpenStudy(patient: " 0 ", date: day("2025-03-01"), newestInDatabase: day("2026-12-01"))], reference) == [])
        }
    }

    @Test func patientsAreComparedWithoutCaseAccentsWidthOrBlanks() {
        #expect(PreviousStudyRule.patientKey("ROSSI^MARIO") == PreviousStudyRule.patientKey(" rossi^mário "))
        #expect(PreviousStudyRule.patientKey("ＡＢ１２") == PreviousStudyRule.patientKey("ab12"))
        #expect(PreviousStudyRule.patientKey("P1") != PreviousStudyRule.patientKey("P2"))
        #expect(PreviousStudyRule.patientKey("") == nil && PreviousStudyRule.patientKey("  ") == nil && PreviousStudyRule.patientKey("0") == nil)
        for reference in PreviousStudyRule.Reference.allCases {
            #expect(previous([OpenStudy(patient: "ROSSI^MARIO", date: day("2026-10-19")), OpenStudy(patient: "rossi^mário", date: day("2025-03-01"))],
                             reference) == [1])
        }
    }

    // MARK: The newest study of a database

    @Test func theNewestOfTheDatesOfAPatientsStudies() {
        #expect(PreviousStudyRule.newest(of: [day("2025-03-01"), day("2026-10-19"), day("2024-01-01")]) == day("2026-10-19"))
        #expect(PreviousStudyRule.newest(of: [nil, day("2025-03-01"), nil]) == day("2025-03-01"))
        #expect(PreviousStudyRule.newest(of: [Date?]()) == nil)
        #expect(PreviousStudyRule.newest(of: [nil, nil] as [Date?]) == nil)
    }

    @Test func aDatabaseIsReadOncePerPatientUntilItChanges() {
        var kept = PreviousStudyRule.NewestStudies<String>()
        var reads = 0
        func read() -> [Date?] {
            reads += 1
            return [day("2025-03-01"), day("2026-10-19")]
        }
        #expect(kept.newest(of: "P1", in: "/a", read: read) == day("2026-10-19"))
        #expect(kept.newest(of: " p1 ", in: "/a", read: read) == day("2026-10-19"))
        #expect(reads == 1 && kept.count == 1)
        // Another patient, and the same patient of another database, are read apart.
        #expect(kept.newest(of: "P2", in: "/a", read: { reads += 1; return [day("2020-01-01")] }) == day("2020-01-01"))
        #expect(kept.newest(of: "P1", in: "/b", read: { reads += 1; return [day("2021-01-01")] }) == day("2021-01-01"))
        #expect(kept.newest(of: "P1", in: "/a", read: read) == day("2026-10-19"))
        #expect(reads == 3 && kept.count == 3)
        // A patient the database has no dated study of is kept as such, not read at every asking.
        #expect(kept.newest(of: "P3", in: "/a", read: { reads += 1; return [nil] }) == nil)
        #expect(kept.newest(of: "P3", in: "/a", read: { reads += 1; return [day("2026-01-01")] }) == nil)
        #expect(reads == 4)
        // No patient: nothing to read.
        #expect(kept.newest(of: "0", in: "/a", read: read) == nil && kept.newest(of: "", in: "/a", read: read) == nil)
        #expect(reads == 4)
        // The database changed: read again.
        kept.forgetAll()
        #expect(kept.count == 0)
        #expect(kept.newest(of: "P1", in: "/a", read: { reads += 1; return [day("2026-12-01")] }) == day("2026-12-01"))
        #expect(reads == 5)
    }
}
