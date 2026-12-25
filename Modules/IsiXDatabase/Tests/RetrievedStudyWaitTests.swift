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

@Suite struct RetrievedStudyWaitTests {
    /// Whether the wait was over at each of these seconds, with the retrieve under way or not.
    private func over(_ wait: inout RetrievedStudyWait, _ seconds: Range<Int>, retrieving: Bool) -> [Bool] {
        seconds.map { wait.isOver(now: TimeInterval($0), retrieving: retrieving) }
    }

    @Test func lastsAsLongAsTheRetrieveAndTenSecondsMore() {
        var wait = RetrievedStudyWait(study: "1.2", selected: "1.1", shown: nil)
        let during = over(&wait, 0..<120, retrieving: true)
        #expect(!during.contains(true))
        // Seen to have ended late, after an alert held the timer: the ten seconds count from there.
        let after = over(&wait, 200..<211, retrieving: false)
        #expect(after.firstIndex(of: true) == 10)
        // Asked for again.
        let again = over(&wait, 211..<212, retrieving: true) + over(&wait, 212..<214, retrieving: false)
        #expect(!again.contains(true))
    }

    @Test func aRetrieveNeverSeenIsWaitedForTenSeconds() {
        var wait = RetrievedStudyWait(study: nil, selected: nil, shown: nil)
        let seconds = over(&wait, 5..<16, retrieving: false)
        #expect(seconds.firstIndex(of: true) == 10)
    }

    @Test func anotherStudyChosenEndsIt() {
        let wait = RetrievedStudyWait(study: "1.2", selected: "1.1", shown: "1.5")
        #expect(!wait.choseAnother(selected: "1.1", shown: "1.5"))
        // The study itself, once it is listed, and the viewer's, which the list follows.
        #expect(!wait.choseAnother(selected: "1.2", shown: "1.5") && !wait.choseAnother(selected: "1.5", shown: "1.5"))
        #expect(!wait.choseAnother(selected: nil, shown: nil))
        #expect(wait.choseAnother(selected: "1.3", shown: "1.5"))
        #expect(wait.choseAnother(selected: "1.1", shown: "1.3"))
        // What the list had selected is another choice in the viewer.
        #expect(wait.choseAnother(selected: "1.1", shown: "1.1"))
    }

    @Test func workInTheOtherViewersIsNoOtherChoice() {
        let wait = RetrievedStudyWait(study: "1.2", selected: "1.1", shown: "1.5", open: ["1.5", "1.6", nil])
        #expect(!wait.choseAnother(selected: "1.6", shown: "1.5"))
        #expect(wait.choseAnother(selected: "1.3", shown: "1.5"))
        #expect(wait.choseAnother(selected: "1.6", shown: "1.6"))
    }
}
