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
@testable import IsiXDatabase

@Suite struct StudyArrivalsTests {
    @Test func theQuietPeriodIsTwoScansAndNeverUnderHalfAMinute() {
        #expect(StudyArrivals.quietPeriod(checkInterval: 0) == 30)
        #expect(StudyArrivals.quietPeriod(checkInterval: 5) == 30)
        #expect(StudyArrivals.quietPeriod(checkInterval: 15) == 30)
        #expect(StudyArrivals.quietPeriod(checkInterval: 60) == 120)
    }

    @Test func aStudyInThreeBatchesEndsOnceAfterTheLast() {
        var arrivals = StudyArrivals()
        var ends: [(time: Double, study: String)] = []
        for second in stride(from: 0.0, through: 200, by: 1) {
            if [0, 15, 40].contains(second) { arrivals.arrived(["A"], at: second) }
            ends += arrivals.ended(at: second, quietPeriod: 30, importing: false).map { (second, $0) }
        }
        #expect(ends.map(\.study) == ["A"] && ends.map(\.time) == [70])
        #expect(arrivals.nextEnd(quietPeriod: 30) == nil)
    }

    @Test func aBatchAfterTheEndGivesAnotherEnd() {
        var arrivals = StudyArrivals()
        arrivals.arrived(["A"], at: 0)
        #expect(arrivals.ended(at: 30, quietPeriod: 30, importing: false) == ["A"])
        #expect(arrivals.ended(at: 60, quietPeriod: 30, importing: false).isEmpty)
        arrivals.arrived(["A"], at: 90)
        #expect(arrivals.ended(at: 119, quietPeriod: 30, importing: false).isEmpty)
        #expect(arrivals.ended(at: 120, quietPeriod: 30, importing: false) == ["A"])
    }

    @Test func eachStudyHasItsOwnEnd() {
        var arrivals = StudyArrivals()
        arrivals.arrived(["A", "B"], at: 0)
        arrivals.arrived(["B"], at: 20)
        #expect(arrivals.nextEnd(quietPeriod: 30) == 30)
        #expect(arrivals.ended(at: 30, quietPeriod: 30, importing: false) == ["A"])
        #expect(arrivals.nextEnd(quietPeriod: 30) == 50)
        #expect(arrivals.ended(at: 50, quietPeriod: 30, importing: false) == ["B"])
    }

    @Test func anImportUnderWayPutsTheEndOff() {
        var arrivals = StudyArrivals()
        arrivals.arrived(["A"], at: 0)
        #expect(arrivals.ended(at: 45, quietPeriod: 30, importing: true).isEmpty)
        // It added images of the study.
        arrivals.arrived(["A"], at: 50)
        #expect(arrivals.ended(at: 55, quietPeriod: 30, importing: false).isEmpty)
        #expect(arrivals.ended(at: 80, quietPeriod: 30, importing: false) == ["A"])
    }
}
