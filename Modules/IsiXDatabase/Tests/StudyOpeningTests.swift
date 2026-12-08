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

/// The studies the list marks as not opened, the commands that mark them by
/// hand, and the date the automatic cleanup keeps a study by.
@Suite struct StudyOpeningTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func dot(_ mode: StudyListRowStyle.IconMode, opened: Date?, added: Date?, start: Date?) -> Bool {
        StudyListRowStyle.showsNotOpenedDot(mode: mode, dateOpened: { opened }, dateAdded: { added }, countingStart: { start })
    }

    @Test func theModesThePreferenceKeeps() {
        #expect(StudyListRowStyle.IconMode(stored: 0) == .recency)
        #expect(StudyListRowStyle.IconMode(stored: 1) == .notOpened)
        #expect(StudyListRowStyle.IconMode(stored: 2) == .none)
        // An unknown number is the default, the recency.
        #expect(StudyListRowStyle.IconMode(stored: 7) == .recency)
        #expect(StudyListRowStyle.IconMode(stored: -1) == .recency)
        // Only the mode of the studies not opened draws the dot, and reads the dates only then.
        #expect(dot(.notOpened, opened: nil, added: at(60), start: start))
        #expect(!dot(.recency, opened: nil, added: at(60), start: start))
        #expect(!dot(.none, opened: nil, added: at(60), start: start))
        #expect(!StudyListRowStyle.showsNotOpenedDot(mode: .recency, dateOpened: { Issue.record("read"); return nil },
                                                     dateAdded: { Issue.record("read"); return nil },
                                                     countingStart: { Issue.record("read"); return nil }))
    }

    @Test func aStudyNeverOpened() {
        // Added after the counting started: not opened.
        #expect(StudyOpening.isNotOpened(dateOpened: nil, dateAdded: at(60), countingStart: start))
        #expect(StudyOpening.isNotOpened(dateOpened: nil, dateAdded: start, countingStart: start))
        // Already in the database when the counting started: opened.
        #expect(!StudyOpening.isNotOpened(dateOpened: nil, dateAdded: at(-60), countingStart: start))
        // No counting start kept yet, or no date added to compare: opened.
        #expect(!StudyOpening.isNotOpened(dateOpened: nil, dateAdded: at(60), countingStart: nil))
        #expect(!StudyOpening.isNotOpened(dateOpened: nil, dateAdded: nil, countingStart: start))
    }

    @Test func aStudyOpenedAndThenGivenANewSeries() {
        // Opened after its last series came in: opened, whenever it was added.
        #expect(!StudyOpening.isNotOpened(dateOpened: at(120), dateAdded: at(60), countingStart: start))
        #expect(!StudyOpening.isNotOpened(dateOpened: at(-30), dateAdded: at(-60), countingStart: start))
        #expect(!StudyOpening.isNotOpened(dateOpened: at(60), dateAdded: at(60), countingStart: start))
        // A series came in after it was opened: not opened again, old study or not.
        #expect(StudyOpening.isNotOpened(dateOpened: at(120), dateAdded: at(180), countingStart: start))
        #expect(StudyOpening.isNotOpened(dateOpened: at(-120), dateAdded: at(-60), countingStart: start))
        #expect(StudyOpening.isNotOpened(dateOpened: at(-120), dateAdded: at(-60), countingStart: nil))
        // Opened again: opened.
        #expect(!StudyOpening.isNotOpened(dateOpened: at(240), dateAdded: at(180), countingStart: start))
    }

    @Test func theStoredCountingStart() {
        #expect(StudyOpening.countingStart(stored: 0) == nil)
        #expect(StudyOpening.countingStart(stored: -5) == nil)
        #expect(StudyOpening.countingStart(stored: 800_000_000) == start)
    }

    @Test func theCommandIsNamedAfterTheSelection() {
        #expect(StudyOpening.mark(forSelection: []) == nil)
        #expect(StudyOpening.mark(forSelection: [true]) == .opened)
        #expect(StudyOpening.mark(forSelection: [false, true, false]) == .opened)
        #expect(StudyOpening.mark(forSelection: [false]) == .notOpened)
        #expect(StudyOpening.mark(forSelection: [false, false]) == .notOpened)
    }

    @Test func markedByHand() {
        let now = at(3_600)
        // Opened: now, which reads as opened.
        let opened = StudyOpening.dateOpened(after: .opened, now: now, dateAdded: at(60), countingStart: start)
        #expect(opened == now)
        #expect(!StudyOpening.isNotOpened(dateOpened: opened, dateAdded: at(60), countingStart: start))
        // A date added later than now (a clock set back) still reads as opened.
        let ahead = StudyOpening.dateOpened(after: .opened, now: now, dateAdded: at(7_200), countingStart: start)
        #expect(ahead == at(7_200))
        #expect(!StudyOpening.isNotOpened(dateOpened: ahead, dateAdded: at(7_200), countingStart: start))
        #expect(StudyOpening.dateOpened(after: .opened, now: now, dateAdded: nil, countingStart: start) == now)

        // Not opened, added after the counting started: no date, which reads as not opened.
        let cleared = StudyOpening.dateOpened(after: .notOpened, now: now, dateAdded: at(60), countingStart: start)
        #expect(cleared == nil)
        #expect(StudyOpening.isNotOpened(dateOpened: cleared, dateAdded: at(60), countingStart: start))
        // Not opened, already there before the counting started: the second before its last series.
        let older = StudyOpening.dateOpened(after: .notOpened, now: now, dateAdded: at(-86_400), countingStart: start)
        #expect(older == at(-86_401))
        #expect(StudyOpening.isNotOpened(dateOpened: older, dateAdded: at(-86_400), countingStart: start))
        let noStart = StudyOpening.dateOpened(after: .notOpened, now: now, dateAdded: at(60), countingStart: nil)
        #expect(noStart == at(59))
        #expect(StudyOpening.isNotOpened(dateOpened: noStart, dateAdded: at(60), countingStart: nil))
        // Without a date added nothing reads as not opened.
        #expect(StudyOpening.dateOpened(after: .notOpened, now: now, dateAdded: nil, countingStart: start) == nil)

        // Opened in a viewer after the mark: opened.
        #expect(!StudyOpening.isNotOpened(dateOpened: at(7_200), dateAdded: at(-86_400), countingStart: start))
    }

    @Test func theCleanupKeepsAStudyMarkedByHandAsLongAsBefore() {
        // Opened at +10 days, added at +1 day: the cleanup judged it by +10 days.
        let added = at(86_400), opened = at(864_000)
        #expect(StudyOpening.lastOpened(study: opened, series: opened, dateAdded: added) == opened)
        // Marked as not opened: the study has no date, its series keep theirs.
        #expect(StudyOpening.lastOpened(study: nil, series: opened, dateAdded: added) == opened)
        // An older study marked by hand: its date is the second before it was added,
        // which the cleanup leaves out for the series' or, without one, for the date added.
        #expect(StudyOpening.lastOpened(study: at(-86_401), series: at(-3_600), dateAdded: at(-86_400)) == at(-3_600))
        #expect(StudyOpening.lastOpened(study: at(-86_401), series: nil, dateAdded: at(-86_400)) == nil)
        // Opened and then given a series: its opened series keep the same moment.
        #expect(StudyOpening.lastOpened(study: at(100), series: at(100), dateAdded: at(200)) == at(100))
        // The series opened last was deleted since: the study's own date, as before.
        #expect(StudyOpening.lastOpened(study: at(100), series: at(50), dateAdded: at(200)) == at(100))
        // Never opened: nothing, the cleanup reads the date added as it always did.
        #expect(StudyOpening.lastOpened(study: nil, series: nil, dateAdded: added) == nil)
        // Marked as opened later than any series: the study's date.
        #expect(StudyOpening.lastOpened(study: at(900_000), series: opened, dateAdded: added) == at(900_000))
        #expect(StudyOpening.lastOpened(study: opened, series: nil, dateAdded: nil) == opened)
    }
}
