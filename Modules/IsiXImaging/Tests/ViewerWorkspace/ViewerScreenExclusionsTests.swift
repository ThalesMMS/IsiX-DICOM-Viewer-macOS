//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
@testable import IsiXImaging

/// Which screens stay excluded from the viewers when the system numbers them
/// again, when one goes away, and when the list of numbers was written by an
/// earlier version or by a plugin.
struct ViewerScreenExclusionsTests {
    /// What is stored after the screens `connected` were looked at.
    private func look(_ stored: [String: Int]?, _ numbers: [Int], _ connected: [String: Int]) -> ([String: Int], [Int]) {
        let record = ViewerScreenExclusions.record(from: stored, numbers: numbers, connected: connected)
        return (record, ViewerScreenExclusions.numbers(of: record))
    }

    @Test func theExclusionStaysWithItsScreenWhenTheNumbersAreExchanged() {
        let (record, numbers) = look(["work": 2], [2], ["work": 3, "reading": 2])
        #expect(record == ["work": 3])
        #expect(numbers == [3])
    }

    @Test func theExclusionOfAScreenThatWentAwayReturnsWithIt() {
        let away = look(["work": 2], [2], ["reading": 2])
        #expect(away.0 == ["work": 0])
        #expect(away.1.isEmpty)
        let back = look(away.0, away.1, ["reading": 2, "work": 5])
        #expect(back.0 == ["work": 5])
        #expect(back.1 == [5])
    }

    @Test func theNumbersOfAnEarlierVersionAreConvertedOnce() {
        // 9 is the number of no screen: it must not wait for one to receive it.
        let first = look(nil, [2, 9], ["work": 2, "reading": 1])
        #expect(first.0 == ["work": 2])
        #expect(first.1 == [2])
        let later = look(first.0, first.1, ["work": 1, "reading": 9])
        #expect(later.0 == ["work": 1])
        #expect(look(nil, [], ["work": 2]).0.isEmpty)
    }

    @Test func aListWrittenByAPluginDecidesForTheConnectedScreens() {
        let stored = ["work": 2, "home": 0]
        #expect(look(stored, [1], ["work": 2, "reading": 1]).0 == ["reading": 1, "home": 0])
        #expect(look(stored, [], ["work": 2, "reading": 1]).0 == ["home": 0])
    }

    @Test func valuesOfAnotherKindAreNoScreens() {
        #expect(ViewerScreenExclusions.record(from: ["work": "2"], numbers: ["2"], connected: ["work": 2]) == ["work": 2])
        #expect(ViewerScreenExclusions.record(from: nil, numbers: ["2"], connected: ["work": 2]).isEmpty)
    }
}
