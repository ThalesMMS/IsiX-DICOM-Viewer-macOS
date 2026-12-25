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
@testable import IsiXDICOMNetwork

/// The rules of the Query window. Their comparison with the Objective-C++ they
/// replaced is tests/test-query-window-rules-equivalence.py.
struct QueryWindowRulesTests {
    @Test func filterReturnedStudiesWithoutDroppingUnknownModalities() {
        let first = StudyResultModalities([" CT ", "MR\\CT\\MR", nil, "PT\\ct", "", "OCT", "MR"])
        #expect(first.choices == ["CT", "MR", "OCT", "PT"])
        #expect(first.indices(for: "CT") == [0, 1, 3])
        #expect(first.indices(for: "MR") == [1, 6])
        #expect(first.indices(for: nil) == Array(0...6))
        let next = StudyResultModalities([nil, "US"])
        #expect(next.choices == ["US"])
        #expect(next.indices(for: nil) == [0, 1])
    }

    private let utc = TimeZone(identifier: "UTC")!
    // 2026-10-28 14:05:09.75 UTC
    private var now: Date { Date(timeIntervalSince1970: 1_793_196_309.75) }

    private func criteria(_ tag: Int32, from: Date? = nil, to: Date? = nil, future: Bool = false) -> QueryDateFilter.Criteria {
        QueryDateFilter.criteria(tag: tag, from: from ?? now, to: to ?? now, now: now, allowFutureQuery: future, timeZone: utc)
    }

    @Test func aRangeIsWrittenEarlierFirst() {
        let later = now.addingTimeInterval(3 * 86_400)
        let range = criteria(QueryDateFilter.between, from: later, to: now)
        #expect(range.date == .init(value: .text("20261028-20261031"), match: .exactMatch) && range.time == nil)
        #expect(criteria(QueryDateFilter.on, from: later).date == .init(value: .date(later), match: .exactDate))
        #expect(criteria(QueryDateFilter.anyDate).date == .init(value: .none, match: .after))
    }

    @Test func daysAreCalendarDaysAndPeriodsAreSeconds() {
        #expect(criteria(QueryDateFilter.today).date == .init(value: .date(now), match: .exactDate))
        #expect(criteria(QueryDateFilter.yesterday).date.value == .date(now.addingTimeInterval(-86_400)))
        #expect(criteria(QueryDateFilter.dayBeforeYesterday).date.value == .date(now.addingTimeInterval(-2 * 86_400)))
        #expect(criteria(QueryDateFilter.last7Days).date == .init(value: .date(now.addingTimeInterval(-604_801)), match: .after))
        #expect(criteria(QueryDateFilter.lastYear).date.value == .date(now.addingTimeInterval(-31_536_001)))
    }

    @Test func halfDaysAndRecentHoursAddATime() {
        #expect(criteria(QueryDateFilter.todayAM).time == "000000.000-120000.000")
        #expect(criteria(QueryDateFilter.todayPM).time == "120000.000-235959.000")
        #expect(criteria(102).time == "120509.000-140509.000")
        #expect(criteria(102, future: true).time == "120509.000-")
        #expect(criteria(230).time == "133509.000-140509.000")
        #expect(criteria(102).days.isEmpty && criteria(QueryDateFilter.last7Days).days.isEmpty)
        // 200 is still read as hours.
        #expect(criteria(200).date.value == .date(now.addingTimeInterval(-100 * 3_600)))
        let unknown = criteria(50)
        #expect(unknown.unknownTag && unknown.date == .init(value: .none, match: .after) && unknown.time == nil)
    }

    private func instant(_ day: Int, _ hour: Int, _ minute: Int, _ second: Double = 0) -> Date {
        // 2026-12-01 00:00 UTC
        Date(timeIntervalSince1970: 1_796_083_200 + Double(((day - 1) * 24 + hour) * 3_600 + minute * 60) + second)
    }

    private func recent(_ hours: Int32, at now: Date, future: Bool, zone: TimeZone? = nil) -> QueryDateFilter.Criteria {
        QueryDateFilter.criteria(tag: QueryDateFilter.hoursBase + hours, from: now, to: now, now: now, allowFutureQuery: future,
                                 timeZone: zone ?? utc)
    }

    private func sent(_ criteria: QueryDateFilter.Criteria) -> [String] {
        criteria.days.map { $0.date + " " + ($0.time ?? "whole days") }
    }

    @Test func hoursThatBeganAnEarlierDayAreAskedByDay() {
        let afternoon = instant(23, 14, 0)
        #expect(sent(recent(24, at: afternoon, future: true)) == ["20261222-20261222 140000.000-", "20261223- whole days"])
        #expect(sent(recent(24, at: afternoon, future: false))
                == ["20261222-20261222 140000.000-", "20261223-20261223 000000.000-140000.999"])
        #expect(sent(recent(12, at: instant(23, 8, 0), future: true)) == ["20261222-20261222 200000.000-", "20261223- whole days"])
        #expect(sent(recent(1, at: instant(23, 0, 30), future: false))
                == ["20261222-20261222 233000.000-", "20261223-20261223 000000.000-003000.999"])
        // The days between the first and the current one are whole.
        #expect(sent(recent(72, at: afternoon, future: false))
                == ["20261220-20261220 140000.000-", "20261221-20261222 whole days", "20261223-20261223 000000.000-140000.999"])
        // Who asks only once gets the days, without a time that would leave studies out.
        let whole = recent(24, at: afternoon, future: true)
        #expect(whole.time == nil && whole.date == .init(value: .date(instant(22, 14, 0)), match: .after))
        // From midnight on, the period is of one day again.
        let sameDay = recent(1, at: instant(23, 1, 0), future: true)
        #expect(sameDay.days.isEmpty && sameDay.time == "000000.000-")
    }

    /// Whether a node that applies the time range to each day of the date
    /// range, as the standard asks, answers with a study made at `date`.
    private func node(_ query: QueryDateFilter.DayQuery, answersWith date: Date, in zone: TimeZone) -> Bool {
        func inside(_ value: String, _ range: String) -> Bool {
            let bounds = range.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            return bounds[0] <= value && (bounds[1].isEmpty || value <= bounds[1])
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyyMMdd"
        guard inside(formatter.string(from: date), query.date) else { return false }
        formatter.dateFormat = "HHmmss.SSS"
        return query.time.map { inside(formatter.string(from: date), $0) } ?? true
    }

    @Test(arguments: [true, false]) func noStudyOfThePeriodIsLeftOut(future: Bool) throws {
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        // 2026-11-01 01:10 EST, ten minutes after 01:59 EDT became 01:00 EST.
        let repeated = Date(timeIntervalSince1970: 1_793_513_400)
        let nows: [(Date, TimeZone)] = [(instant(23, 14, 0), utc), (instant(23, 14, 5), utc), (instant(23, 8, 0), utc), (instant(23, 0, 30), utc),
                                        (instant(23, 2, 0), utc), (instant(23, 0, 0, 0.25), utc), (instant(23, 23, 59, 59), utc),
                                        (repeated, newYork), (repeated.addingTimeInterval(12 * 3_600), newYork)]
        for (now, zone) in nows {
            for tag in [101, 102, 103, 106, 108, 112, 124, 172, 230] as [Int32] {
                let criteria = QueryDateFilter.criteria(tag: tag, from: now, to: now, now: now, allowFutureQuery: future, timeZone: zone)
                var queries = criteria.days
                if queries.isEmpty {
                    let date = try #require(QueryDateFilter.studyDateValue(criteria.date, now: now, allowFutureQuery: future, timeZone: zone))
                    queries = [.init(date: date, time: criteria.time)]
                }
                for query in queries {
                    let bounds = (query.time ?? "0-1").split(separator: "-", omittingEmptySubsequences: false)
                    #expect(bounds[1].isEmpty || bounds[0] < bounds[1], "\(tag) at \(now): \(query)")
                }
                let length: TimeInterval = tag == 230 ? 1_800 : TimeInterval(tag - 100) * 3_600
                for made in stride(from: 0, through: length, by: 300) {
                    let study = now.addingTimeInterval(-made)
                    #expect(queries.contains { node($0, answersWith: study, in: zone) }, "\(tag) at \(now): \(made) s ago, \(queries)")
                }
                // Nor is one of the day before it brought, where the clock was not set back.
                if zone == utc {
                    let before = now.addingTimeInterval(-length - 60)
                    #expect(!queries.contains { node($0, answersWith: before, in: zone) }, "\(tag) at \(now): \(queries)")
                }
            }
        }
    }

    @Test func theAnswersOfTheDaysAreJoinedUntilOneFails() {
        struct Study: Equatable { var uid: String?, images: Int32? }
        let days = ["1", "2", "3"].map { QueryDateFilter.DayQuery(date: $0) }
        var asked: [String] = []
        func ask(failing: String? = nil, stopsAfter: Int = .max) -> (studies: [Study], answered: Bool) {
            asked = []
            return QueryResultMerge.answers(of: days, stops: { asked.count >= stopsAfter }, ask: { day in
                asked.append(day.date)
                // Every day answers with the study all of them hold, and with its own.
                return ([Study(uid: "all", images: Int32(day.date)), Study(uid: day.date, images: nil)], day.date != failing)
            }, uid: { $0.uid }, images: { $0.images })
        }
        let whole = ask()
        #expect(whole.answered && whole.studies.map(\.uid) == ["all", "1", "2", "3"] && whole.studies[0].images == 3)
        let failed = ask(failing: "2")
        #expect(!failed.answered && asked == ["1", "2"] && failed.studies.map(\.uid) == ["all", "1", "2"])
        let stopped = ask(stopsAfter: 1)
        #expect(!stopped.answered && asked == ["1"] && stopped.studies.count == 2)
    }

    @Test func eachFieldSendsItsFilter() {
        #expect(QueryWindowField.patientName.filterValue("  doe ") == "doe*")
        #expect(QueryWindowField.studyDescription.filterValue("  ct ") == "  ct *")
        #expect(QueryWindowField.patientID.filterValue(" 12 ") == "12")
        #expect(QueryWindowField.accessionNumber.filterValue(" \n") == nil)
        #expect(QueryWindowField.customField.key == nil && QueryWindowField.customField.filterValue("x") == "x")
        #expect(QueryWindowField.patientBirthDate.filterValue("x") == nil)
        #expect(QueryWindowField.allCases.filter { !$0.checksEncoding } == [.patientBirthDate])
        #expect(QueryDateFilter.birthDateFormat(forTag: -1) == "-%Y%m%d" && QueryDateFilter.birthDateFormat(forTag: 2) == nil)
    }

    @Test func modalitiesGoInOneValue() {
        #expect(QueryModalityFilter.key(supportsModalitiesInStudy: true) == "ModalitiesinStudy")
        #expect(QueryModalityFilter.key(supportsModalitiesInStudy: false) == "Modality")
        #expect(QueryModalityFilter.value(["CT", "MR"]) == "CT\\MR" && QueryModalityFilter.value([]) == nil)
    }

    @Test func studyQueriesKeepWhatThePreferencesAllow() {
        let filters: [String: Any] = ["patientName": "DOE*", "PatientID": "**", "accessionNumber": "A1",
                                      "modality": ["CT", "MR"], "date": NSNumber(value: 1), "Comments": "x"]
        let none = QueryStudyFilters.build(filters, permissions: .init(), birthDate: { $0 },
                                           studyDateAndTime: { _, _, _ in ("D", "T") })
        #expect(none.filters.isEmpty && none.removed.isEmpty)
        let all = QueryStudyFilters.build(filters, permissions: .init(accessionNumber: true, comments: true, identifiers: true,
                                                                      name: true, studyDate: true, modalitiesInStudy: true),
                                          birthDate: { $0 }, studyDateAndTime: { code, _, _ in ("D\(code)", nil) })
        #expect(all.filters["PatientsName"] as? String == "DOE*" && all.filters["AccessionNumber"] as? String == "A1")
        #expect(all.filters["StudyComments"] as? String == "x" && all.filters["StudyDate"] as? String == "D1")
        #expect(all.filters["ModalitiesinStudy"] as? String == "CT\\MR" && all.filters["StudyTime"] == nil)
        #expect(all.filters["PatientID"] == nil)
        #expect(all.removed == [.tooShort(key: "PatientID", value: "**"), .empty(key: "PatientID")])
        let short = QueryStudyFilters.build(["PatientsName": "ab*"], permissions: .init(name: true), birthDate: { $0 },
                                            studyDateAndTime: { _, _, _ in (nil, nil) })
        #expect(short.filters.isEmpty && short.removed == [.tooShort(key: "PatientsName", value: "ab*")])
        // Two ideographs, kana or Hangul syllables are a name or a family name; one is not.
        for name in ["张伟*", "佐藤*", "김민*"] {
            let asked = QueryStudyFilters.build(["PatientsName": name], permissions: .init(name: true), birthDate: { $0 },
                                                studyDateAndTime: { _, _, _ in (nil, nil) })
            #expect(asked.filters["PatientsName"] as? String == name && asked.removed.isEmpty)
        }
        let single = QueryStudyFilters.build(["PatientsName": "王*"], permissions: .init(name: true), birthDate: { $0 },
                                             studyDateAndTime: { _, _, _ in (nil, nil) })
        #expect(single.filters.isEmpty && single.removed == [.tooShort(key: "PatientsName", value: "王*")])
        // Blanks, as a fixed-width column gives them, ask for every study too.
        let blank = QueryStudyFilters.build(["accessionNumber": "        ", "patientID": " \n", "studyID": " 7 "],
                                            permissions: .init(accessionNumber: true, identifiers: true),
                                            birthDate: { $0 }, studyDateAndTime: { _, _, _ in (nil, nil) })
        #expect(blank.filters.count == 1 && blank.filters["StudyID"] as? String == " 7 ")
        #expect(blank.removed == [.empty(key: "AccessionNumber"), .empty(key: "PatientID")])
        // Modalities alone need their own permission.
        let alone = QueryStudyFilters.build(["modality": ["CT"]], permissions: .init(), birthDate: { $0 },
                                            studyDateAndTime: { _, _, _ in (nil, nil) })
        #expect(alone.filters.isEmpty)
    }

    @Test func whatIsTypedInThePortalReachesTheNodeAsOneValue() {
        #expect(QueryStudyFilters.beginning(with: "D'Angelo", isName: true) == "D'Angelo*")
        #expect(QueryStudyFilters.beginning(with: " O'Brien  Mary", isName: true) == "O'Brien Mary*")
        #expect(QueryStudyFilters.separatingGivenName("O'Brien Mary*") == "O'Brien^Mary*")
        #expect(QueryStudyFilters.separatingGivenName("Fan Siu Hung*") == "Fan Siu^Hung*")
        #expect(QueryStudyFilters.separatingGivenName("D'Angelo*") == nil)
        for name in ["Rossi, Mario", "Rossi,Mario", "Rossi , Mario"] {
            #expect(QueryStudyFilters.beginning(with: name, isName: true) == "Rossi Mario*")
        }
        // The backslash would make two values of one.
        #expect(QueryStudyFilters.beginning(with: #"D\'Angelo"#, isName: true) == "D'Angelo*")
        #expect(QueryStudyFilters.beginning(with: #"12\34"#) == "1234*")
        #expect(QueryStudyFilters.beginning(with: " AB,1  2 ") == "AB,1 2*")
        for short in ["", " ", "1", #"1\"#, "'"] { #expect(QueryStudyFilters.beginning(with: short) == nil) }
    }

    @Test func theCopyWithMoreImagesWins() {
        struct Study: Equatable { var uid: String?; var images: Int32?; var tag: String }
        var studies = [Study(uid: "1", images: 3, tag: "a"), Study(uid: nil, images: 1, tag: "b")]
        let found = [Study(uid: "1", images: 5, tag: "c"), Study(uid: "2", images: 1, tag: "d"),
                     Study(uid: "2", images: 9, tag: "e"), Study(uid: nil, images: 1, tag: "f")]
        var indexed = studies
        QueryResultMerge.merge(found, into: &indexed, indexingAdditions: true, uid: { $0.uid }, images: { $0.images })
        #expect(indexed.map(\.tag) == ["c", "b", "e", "f"])
        QueryResultMerge.merge(found, into: &studies, indexingAdditions: false, uid: { $0.uid }, images: { $0.images })
        #expect(studies.map(\.tag) == ["c", "b", "d", "e", "f"])
        var unknownCount = [Study(uid: "1", images: nil, tag: "a")]
        QueryResultMerge.merge([Study(uid: "1", images: 4, tag: "b")], into: &unknownCount, indexingAdditions: true,
                               uid: { $0.uid }, images: { $0.images })
        #expect(unknownCount.map(\.tag) == ["a"])
    }

    /// A UID repeated in the list keeps answering with its first study, a study
    /// without one matches nothing, and an addition is matched only when asked.
    @Test func theFirstStudyOfARepeatedUIDIsTheOneCompared() {
        struct Study { var uid: String?; var images: Int32; var tag: String }
        let studies = [Study(uid: "1", images: 3, tag: "a"), Study(uid: "1", images: 9, tag: "b"),
                       Study(uid: nil, images: 1, tag: "c"), Study(uid: "2", images: 2, tag: "d")]
        let found = [Study(uid: "1", images: 5, tag: "e"), Study(uid: nil, images: 7, tag: "f"),
                     Study(uid: "3", images: 1, tag: "g"), Study(uid: nil, images: 7, tag: "h"),
                     Study(uid: "3", images: 4, tag: "i"), Study(uid: "2", images: 2, tag: "j"),
                     Study(uid: "1", images: 4, tag: "k")]
        for (indexing, expected) in [(true, ["e", "b", "c", "d", "f", "i", "h"]),
                                     (false, ["e", "b", "c", "d", "f", "g", "h", "i"])] {
            var merged = studies
            QueryResultMerge.merge(found, into: &merged, indexingAdditions: indexing, uid: { $0.uid }, images: { $0.images })
            #expect(merged.map(\.tag) == expected)
        }
    }

    /// The UIDs of the list are read once and those found once, not compared
    /// one with another: thousands of studies of two nodes took seconds.
    @Test func theTimeOfAMergeFollowsTheLengthOfTheLists() {
        final class Comparisons { var count = 0 }
        struct UID: Hashable {
            let number: Int, comparisons: Comparisons
            static func == (first: UID, second: UID) -> Bool {
                first.comparisons.count += 1
                return first.number == second.number
            }
            func hash(into hasher: inout Hasher) { hasher.combine(number) }
        }
        let comparisons = Comparisons()
        for indexing in [true, false] {
            var studies = Array(0..<1000)
            QueryResultMerge.merge(Array(1000..<2000), into: &studies, indexingAdditions: indexing,
                                   uid: { UID(number: $0, comparisons: comparisons) }, images: { _ in 1 })
            #expect(studies.count == 2000)
        }
        // A search of the list for each study makes at least a million.
        #expect(comparisons.count < 100_000)
    }
}
