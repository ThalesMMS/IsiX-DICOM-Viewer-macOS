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
@testable import IsiXDICOMFile

/// A series written in several requests that give no Series Number.
@Suite struct DerivedSeriesNumberTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private func number(_ requested: Int? = nil, uid: String? = nil, stored: [Int] = [], at seconds: Double = 0) -> Int {
        DerivedSeriesNumber.number(requested: requested, seriesUID: uid, stored: stored, now: Date(timeIntervalSinceReferenceDate: seconds),
                                   calendar: Self.calendar)
    }

    /// What the import groups a file with this number and UID under.
    private func identity(_ number: Int, _ uid: String) -> String? {
        var grouping = DICOMImportRules.SeriesGrouping()
        grouping.seriesInstanceUID = uid
        grouping.seriesNumber = String(number)
        return grouping.identifier
    }

    @Test func requestsOfOneSeriesHaveOneNumber() {
        let uid = "2.25.329800735698586629295641978511506172918"
        let first = number(uid: uid)
        #expect((90000...99999).contains(first))
        #expect(Set((0..<40).map { identity(number(uid: uid, at: Double($0)), uid) }).count == 1)
        // Of the UID alone, in every launch.
        #expect(number(uid: "1.2.3") == 93583)
        #expect(number(uid: "1.2.3") != first)
    }

    @Test func imagesAddedToAStoredSeriesHaveItsNumber() {
        #expect(number(uid: "1.2.3", stored: [7], at: 5) == 7)
        #expect(number(uid: "1.2.3", stored: [0]) == 0)
        // One an earlier version split by the clock.
        #expect(number(uid: "1.2.3", stored: [86584, 86582, 86583]) == 86582)
        #expect(number(uid: "1.2.3", stored: [86583, 86582, 86584]) == 86582)
    }

    @Test func aNumberGivenAndANewSeriesAreAsBefore() {
        #expect(number(12, uid: "1.2.3", stored: [7]) == 12)
        #expect(number(12) == 12)
        #expect(number(at: 3 * 60 + 4) == 86532 + 7)
        #expect(number(at: 59 * 60 + 59) == 86532 + 118)
    }
}
