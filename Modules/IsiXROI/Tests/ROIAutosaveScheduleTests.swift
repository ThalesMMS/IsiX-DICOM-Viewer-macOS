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
import IsiXROI

/// When the ROIs of an open series are saved, over a clock of the test's own.
struct ROIAutosaveScheduleTests {
    private func decide(_ schedule: inout ROIAutosaveSchedule, _ now: Double, dragging: Bool = false, away: Bool = false,
                        onlyAway: Bool = false) -> ROIAutosaveSchedule.Decision {
        schedule.decide(at: now, isDragging: dragging, isAway: away, onlyWhenAway: onlyAway)
    }

    @Test func nothingIsSavedWithoutAnEdit() {
        var schedule = ROIAutosaveSchedule()
        #expect(decide(&schedule, 1000) == .nothing && decide(&schedule, 1000, away: true) == .nothing)
        schedule.edited(at: 0)
        #expect(decide(&schedule, 5) == .save)
        #expect(!schedule.hasEdits && decide(&schedule, 1000) == .nothing && decide(&schedule, 1000, away: true) == .nothing)
    }

    @Test func aSaveWaitsForAPauseAndForTheSaveBefore() {
        var schedule = ROIAutosaveSchedule()
        schedule.edited(at: 100)
        #expect(decide(&schedule, 102) == .wait(3))
        schedule.edited(at: 104)
        #expect(decide(&schedule, 105) == .wait(4))
        #expect(decide(&schedule, 109) == .save)
        schedule.edited(at: 110)
        #expect(decide(&schedule, 115) == .wait(24), "thirty seconds from one save to the next")
        #expect(decide(&schedule, 139) == .save)
    }

    @Test func editsWithoutAPauseAreSavedAllTheSame() {
        var schedule = ROIAutosaveSchedule()
        for second in 0..<120 { schedule.edited(at: Double(second)) }
        #expect(decide(&schedule, 119) == .wait(1))
        #expect(decide(&schedule, 120) == .save)
    }

    @Test func aDragIsNeverInterrupted() {
        var schedule = ROIAutosaveSchedule()
        schedule.edited(at: 0)
        #expect(decide(&schedule, 500, dragging: true) == .wait(1))
        #expect(decide(&schedule, 500, dragging: true, away: true) == .wait(1))
        #expect(schedule.hasEdits && decide(&schedule, 501) == .save)
    }

    @Test func leavingTheApplicationSavesAtOnce() {
        var schedule = ROIAutosaveSchedule()
        schedule.edited(at: 0)
        #expect(decide(&schedule, 5) == .save)
        schedule.edited(at: 6)
        #expect(decide(&schedule, 6, away: true) == .save)
    }

    @Test func aSeriesWrittenAtOnceIsSavedOnlyWhenTheApplicationIsLeft() {
        var schedule = ROIAutosaveSchedule()
        schedule.edited(at: 0)
        #expect(decide(&schedule, 500, onlyAway: true) == .nothing)
        #expect(schedule.hasEdits && decide(&schedule, 501, away: true, onlyAway: true) == .save)
    }
}
