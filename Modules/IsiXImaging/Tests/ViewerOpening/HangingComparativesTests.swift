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

@Suite struct HangingComparativesTests {
    typealias Comparatives = HangingComparatives

    static func date(_ day: String, _ hour: Int = 0) -> Date {
        ISO8601DateFormatter().date(from: "\(day)T\(hour < 10 ? "0" : "")\(hour):00:00Z")!
    }

    /// The latest first, as the history gives them.
    static let history = [date("2025-03-01"), date("2023-03-01"), date("2022-03-01"), date("2020-03-01")]

    @Test func theExamJustBeforeTheOneOpenedComesFirst() {
        let opened = Self.date("2023-06-01")
        #expect(Comparatives.choose(from: Self.history, beside: opened, limit: 1) == [1])
        #expect(Comparatives.choose(from: Self.history, beside: opened, limit: 3) == [1, 2, 3])
        // The latest study: all the others, as the history has them.
        #expect(Comparatives.choose(from: Self.history, beside: Self.date("2026-01-01"), limit: 9) == [0, 1, 2, 3])
    }

    @Test func aLaterExamComesAfterTheEarlierOnesAndIsNotPrior() {
        let opened = Self.date("2021-01-01")
        #expect(Comparatives.choose(from: Self.history, beside: opened, limit: 2) == [3, 2])
        #expect(Comparatives.moment(of: Self.history[2], beside: opened) == .later)
        // The first exam of the sequence: the next one.
        #expect(Comparatives.choose(from: Self.history, beside: Self.date("2019-01-01"), limit: 1) == [3])
    }

    @Test func examsOfOneDayGoByTheirTime() {
        let morning = Self.date("2024-05-02", 8), afternoon = Self.date("2024-05-02", 14), evening = Self.date("2024-05-02", 20)
        #expect(Comparatives.choose(from: [evening, morning], beside: afternoon, limit: 1) == [1])
        #expect(Comparatives.moment(of: morning, beside: afternoon) == .earlier)
        #expect(Comparatives.moment(of: afternoon, beside: morning) == .later)
    }

    @Test func equalAndMissingDatesDecideNothing() {
        let opened = Self.date("2023-06-01")
        #expect(Comparatives.moment(of: opened, beside: opened) == .undetermined)
        #expect(Comparatives.moment(of: nil, beside: opened) == .undetermined && Comparatives.moment(of: opened, beside: nil) == .undetermined)
        // Without a date last, whatever its place; of the same moment before the later ones.
        let dates = [nil, Self.date("2024-01-01"), opened, nil, Self.date("2022-01-01")]
        #expect(Comparatives.choose(from: dates, beside: opened, limit: 9) == [4, 2, 1, 0, 3])
        // Beside a study without a date, the order given.
        #expect(Comparatives.choose(from: dates, beside: nil, limit: 9) == [0, 1, 2, 3, 4])
    }

    @Test func theLimitTakesAtLeastOne() {
        #expect(Comparatives.choose(from: Self.history, beside: nil, limit: 0) == [0])
        #expect(Comparatives.choose(from: Self.history, beside: nil, limit: .max) == [0, 1, 2, 3])
        #expect(Comparatives.choose(from: [], beside: nil, limit: 2) == [])
    }
}
