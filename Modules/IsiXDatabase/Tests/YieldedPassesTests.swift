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
}
