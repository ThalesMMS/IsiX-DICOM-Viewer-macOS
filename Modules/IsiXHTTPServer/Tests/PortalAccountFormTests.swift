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
@testable import IsiXHTTPServer

/// What the page that edits an account asks for, with its fields there,
/// missing and wrong.
struct PortalAccountFormTests {
    private let zone = TimeZone(identifier: "America/Sao_Paulo")!
    private let now = Date(timeIntervalSince1970: 1_766_577_600) // 24 December 2025, 09:00 there

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func term(_ year: String?, _ month: String?, _ day: String?, current: Date? = nil) -> PortalAccountForm.Term {
        var fields: [String: String] = [:]
        fields["deletionDate_year"] = year
        fields["deletionDate_month"] = month
        fields["deletionDate_day"] = day
        return PortalAccountForm(fields).term(current: current, now: now, in: zone)
    }

    @Test func studiesAreOnlyRemovedByAPageThatListedThem() {
        #expect(PortalAccountForm([:]).removedStudies == [])
        #expect(PortalAccountForm(["removedStudies": ""]).removedStudies == [])
        #expect(PortalAccountForm(["remainingStudies": "", "studiesListed": "1"]).removedStudies == [])
        #expect(PortalAccountForm(["removedStudies": "a/p1, b%2Fp2,,"]).removedStudies == ["a/p1", "b/p2"])
    }

    @Test func aTermIsAFutureDateOrNone() {
        #expect(term("2026", "0", "31") == .date(date(2026, 1, 31)))
        #expect(term("2025", "11", "25") == .date(date(2025, 12, 25)))
        for (year, month, day) in [(nil, nil, nil), ("2026", "0", nil), ("2026", nil, "1"), ("", "", ""), (nil, "0", "1")] as [(String?, String?, String?)] {
            #expect(term(year, month, day) == .unsaid)
        }
        for (year, month, day) in [("2025", "11", "24"), ("2020", "0", "1"), ("0", "0", "0"), ("2026", "1", "30"),
                                   ("2026", "-1", "5"), ("2026", "12", "5"), ("2026", "0", "x")] {
            #expect(term(year, month, day) == .refused)
        }
    }

    @Test func theDayTheAccountEndsOnKeepsItsTime() {
        let today = date(2025, 12, 24, 18), later = date(2026, 2, 3, 15)
        #expect(term("2025", "11", "24", current: today) == .date(today))
        #expect(term("2026", "1", "3", current: later) == .date(later))
        #expect(term("2026", "1", "4", current: later) == .date(date(2026, 2, 4)))
        #expect(term("2025", "11", "24", current: date(2025, 12, 24, 8)) == .refused)
    }

    @Test func aFieldWithoutOneTextIsNotSent() {
        let form = PortalAccountForm(["name": ["a", "b"], "email": NSNull(), "phone": "1", "canSeeAlbums": "on"])
        #expect(form.fields == ["phone": "1", "canSeeAlbums": "on"])
        #expect(form.isChecked("canSeeAlbums") && !form.isChecked("downloadZIP"))
    }
}
