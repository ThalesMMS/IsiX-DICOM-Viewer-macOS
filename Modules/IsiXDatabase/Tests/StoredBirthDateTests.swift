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

@Suite struct StoredBirthDateTests {
    private let saoPaulo = TimeZone(identifier: "America/Sao_Paulo")!
    private let manaus = TimeZone(identifier: "America/Manaus")!
    private let chicago = TimeZone(identifier: "America/Chicago")!
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private let kiritimati = TimeZone(identifier: "Pacific/Kiritimati")!

    private func stored(_ day: String, in zone: TimeZone) -> Date { StoredBirthDate.midnight(of: day, in: zone)! }

    @Test func aDateReadFurtherWestIsStoredAgainAsItsOwnDay() {
        let home = stored("19700101", in: saoPaulo)
        #expect(StoredBirthDate.text(of: home, in: manaus) == "19691231")
        let moved = StoredBirthDate.instant(replacing: home, identifierDay: "19700101", writtenIn: saoPaulo, current: manaus)
        #expect(moved == stored("19700101", in: manaus))
        #expect(StoredBirthDate.instant(replacing: home, identifierDay: nil, writtenIn: saoPaulo, current: chicago) == stored("19700101", in: chicago))
    }

    @Test func aDateThatReadsAsItsOwnDayIsKept() {
        let home = stored("19700101", in: saoPaulo)
        // Where it was written, and further east, where midnight is later the same day.
        #expect(StoredBirthDate.instant(replacing: home, identifierDay: "19700101", writtenIn: saoPaulo, current: saoPaulo) == nil)
        #expect(StoredBirthDate.instant(replacing: home, identifierDay: "19700101", writtenIn: saoPaulo, current: paris) == nil)
        // Back from the east, the instant kept there still reads as its day in the zone recorded.
        #expect(StoredBirthDate.instant(replacing: home, identifierDay: nil, writtenIn: paris, current: saoPaulo) == nil)
    }

    @Test func theJourneyBackLeavesEveryDateOnItsDay() {
        // Home, west, home, east, home: at each opening the dates read right where the last one left them.
        var instant = stored("19881016", in: saoPaulo)   // a day whose midnight daylight saving time skipped there
        var recorded = saoPaulo
        for zone in [manaus, chicago, saoPaulo, kiritimati, paris, saoPaulo] {
            if let replaced = StoredBirthDate.instant(replacing: instant, identifierDay: nil, writtenIn: recorded, current: zone) { instant = replaced }
            recorded = zone
            #expect(StoredBirthDate.text(of: instant, in: zone) == "19881016")
        }
    }

    @Test func aDatabaseWithoutARecordedZoneGoesByThePatientIdentifier() {
        let home = stored("19700101", in: saoPaulo)
        // Opened for the first time away from home: the identifier keeps the day.
        #expect(StoredBirthDate.instant(replacing: home, identifierDay: "19700101", writtenIn: nil, current: manaus) == stored("19700101", in: manaus))
        #expect(StoredBirthDate.instant(replacing: home, identifierDay: "19700101", writtenIn: nil, current: saoPaulo) == nil)
        // No day in the identifier, or one the instant is not midnight of anywhere: nothing is told.
        #expect(StoredBirthDate.instant(replacing: home, identifierDay: nil, writtenIn: nil, current: manaus) == nil)
        #expect(StoredBirthDate.instant(replacing: home, identifierDay: "19700103", writtenIn: nil, current: manaus) == nil)
        #expect(StoredBirthDate.instant(replacing: home, identifierDay: "19691229", writtenIn: nil, current: manaus) == nil)
        #expect(StoredBirthDate.instant(replacing: home, identifierDay: "1970010", writtenIn: nil, current: manaus) == nil)
        // Midnight fourteen hours ahead of Greenwich is still the identifier's day.
        let ahead = stored("19700101", in: kiritimati)
        #expect(StoredBirthDate.day(of: ahead, identifierDay: "19700101", writtenIn: nil) == "19700101")
    }

    @Test func theRecordedZoneComesBeforeTheIdentifier() {
        // An identifier made again away from home keeps the day read there; the instant, read where it was written, has its own.
        let home = stored("19700101", in: saoPaulo)
        #expect(StoredBirthDate.day(of: home, identifierDay: "19691231", writtenIn: saoPaulo) == "19700101")
    }

    @Test func oneDayIsOneWhereverTwoStudiesWereImported() {
        let auckland = TimeZone(identifier: "Pacific/Auckland")!
        for zone in [saoPaulo, paris, chicago, auckland] {
            for current in [saoPaulo, manaus, auckland] {
                #expect(StoredBirthDate.day(of: stored("19700101", in: zone), identifierDay: "19700101", readIn: current) == "19700101")
            }
        }
        // A day after, though in the east it is within a day of the identifier's; and the identifier of another patient.
        #expect(StoredBirthDate.day(of: stored("19700102", in: auckland), identifierDay: "19700101", readIn: auckland) == "19700102")
        #expect(StoredBirthDate.day(of: stored("19500101", in: saoPaulo), identifierDay: "19800101", readIn: saoPaulo) == "19500101")
        #expect(StoredBirthDate.day(of: stored("19500101", in: saoPaulo), identifierDay: nil, readIn: saoPaulo) == "19500101")
    }

    @Test func aTextThatIsNotADayHasNoMidnight() {
        #expect(StoredBirthDate.midnight(of: "19700231", in: saoPaulo) == nil)
        #expect(StoredBirthDate.midnight(of: "1970011", in: saoPaulo) == nil)
        #expect(StoredBirthDate.midnight(of: "1970.1.1", in: saoPaulo) == nil)
        #expect(StoredBirthDate.midnight(of: "00000000", in: saoPaulo) == nil)
    }
}
