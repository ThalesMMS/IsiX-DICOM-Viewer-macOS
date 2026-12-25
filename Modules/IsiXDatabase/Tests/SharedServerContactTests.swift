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
import IsiXDatabase

@Suite struct SharedServerContactTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    private let opened = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00 UTC

    private func notice(_ contact: SharedServerContact, after seconds: TimeInterval = 600) -> SharedServerContact.Notice? {
        contact.notice(now: opened.addingTimeInterval(seconds), calendar: calendar, locale: Locale(identifier: "en_GB"))
    }

    /// `updates` in turn, and after each whether the list changes.
    private func record(_ updates: [SharedServerContact.Update], in contact: inout SharedServerContact) -> [Bool] {
        updates.map { contact.record($0) }
    }

    @Test func theSecondFailureInARowTellsTheLastContactAndASuccessTakesItAway() {
        var contact = SharedServerContact()
        let refused = SharedServerContact.Update.failed(reason: "refused")
        #expect(record([.succeeded(opened), refused], in: &contact) == [false, false])
        #expect(notice(contact) == nil)
        #expect(record([refused], in: &contact) == [true])
        #expect(notice(contact)?.text.contains("08:00") == true)
        #expect(notice(contact)?.text.contains("15/01/2027") == false)
        #expect(notice(contact)?.reason == "refused")
        // The list is written again only for another reason.
        #expect(record([refused, .failed(reason: "no route")], in: &contact) == [false, true])
        #expect(notice(contact)?.reason == "no route")
        #expect(notice(contact, after: 86_400)?.text.contains("15/01/2027") == true)

        #expect(record([.succeeded(opened.addingTimeInterval(700))], in: &contact) == [true])
        #expect(notice(contact) == nil)
        #expect(record([refused], in: &contact) == [false])
        #expect(notice(contact) == nil)
    }

    @Test func anUpdateAViewerHoldsBackSaysNothingOfTheServer() {
        var contact = SharedServerContact()
        #expect(record([.succeeded(opened), .heldBack, .heldBack, .heldBack], in: &contact) == [false, false, false, false])
        #expect(notice(contact) == nil)
        #expect(record([.failed(reason: "refused"), .heldBack, .heldBack], in: &contact) == [false, false, false])
        #expect(notice(contact) == nil)
    }

    @Test func aServerEnteredByNameIsFollowedToItsNewAddress() {
        #expect(SharedServerContact.newAddress(current: "10.0.0.2", resolved: ["10.0.0.7", "fe80::1"]) == "10.0.0.7")
        // A name with several addresses keeps the one in use, in whatever order they come.
        #expect(SharedServerContact.newAddress(current: "10.0.0.2", resolved: ["fe80::1", "10.0.0.2"]) == nil)
        #expect(SharedServerContact.newAddress(current: "10.0.0.2", resolved: []) == nil)
    }
}
