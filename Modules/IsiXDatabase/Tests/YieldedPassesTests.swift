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

@Suite struct YieldedPassesTests {
    @Test func aPassThatGivesWayArrangesOneRetry() {
        var passes = YieldedPasses()
        let gaveWay1 = passes.yield("a.sql")
        #expect(gaveWay1)
        #expect(passes.isWaiting("a.sql"))
        // More requests give way before the retry: it is already arranged.
        let gaveWay2 = passes.yield("a.sql")
        #expect(!gaveWay2)
        let gaveWay3 = passes.yield("a.sql")
        #expect(!gaveWay3)
    }

    @Test func eachDatabaseWaitsOnItsOwn() {
        var passes = YieldedPasses()
        let gaveWay4 = passes.yield("a.sql")
        #expect(gaveWay4)
        let gaveWay5 = passes.yield("b.sql")
        #expect(gaveWay5)
        passes.askAgain("a.sql")
        #expect(!passes.isWaiting("a.sql"))
        #expect(passes.isWaiting("b.sql"))
    }

    @Test func aPassThatGivesWayAgainAfterTheRetryWaitsAnew() {
        var passes = YieldedPasses()
        let gaveWay6 = passes.yield("a.sql")
        #expect(gaveWay6)
        passes.askAgain("a.sql")
        // The viewer is still loading when the retry comes.
        let gaveWay7 = passes.yield("a.sql")
        #expect(gaveWay7)
        passes.askAgain("a.sql")
        passes.askAgain("a.sql")
        #expect(!passes.isWaiting("a.sql"))
    }

    @Test func aPassGivesWayForAMinuteAtMost() {
        var passes = YieldedPasses()
        var gaveWay: [Bool] = []
        for now in [1000.0, 1000.25, 1059.75, 1060, 1060.25, 1120, 1120.25] {
            gaveWay.append(passes.mayYield("a.sql", at: now))
        }
        // The one that runs ends the wait: the next begins another, and each
        // wait has one pass that runs.
        #expect(gaveWay == [true, true, true, false, true, true, false])
    }

    @Test func aPassThatRunsEndsTheWait() {
        var passes = YieldedPasses()
        let first = passes.mayYield("a.sql", at: 1000)
        passes.ran("a.sql")
        // Another load, long after: it counts from its own beginning.
        let second = passes.mayYield("a.sql", at: 5000)
        let third = passes.mayYield("a.sql", at: 5059)
        #expect(first && second && third)
    }

    @Test func eachDatabaseHasItsOwnMinute() {
        var passes = YieldedPasses()
        let a = passes.mayYield("a.sql", at: 1000), b = passes.mayYield("b.sql", at: 1050)
        let laterA = passes.mayYield("a.sql", at: 1061), laterB = passes.mayYield("b.sql", at: 1061)
        #expect(a && b && !laterA && laterB)
    }
}
