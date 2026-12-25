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

@Suite struct IndexRebuildsUnderWayTests {
    @Test func quittingWaitsUntilTheLastRebuildEnds() {
        let rebuilds = IndexRebuildsUnderWay()
        #expect(rebuilds.isEmpty)
        rebuilds.begin("/a/Database.sql")
        rebuilds.begin("/a/Database.sql")
        #expect(!rebuilds.isEmpty)
        rebuilds.end("/a/Database.sql")
        #expect(!rebuilds.isEmpty)
        rebuilds.end("/a/Database.sql")
        #expect(rebuilds.isEmpty)
    }

    @Test func anEndWithoutABeginLeavesNothingUnderWay() {
        let rebuilds = IndexRebuildsUnderWay()
        rebuilds.end("/a/Database.sql")
        rebuilds.begin("/a/Database.sql")
        #expect(!rebuilds.isEmpty)
        rebuilds.end("/a/Database.sql")
        #expect(rebuilds.isEmpty)
    }

    @Test func aRebuildIsOfItsIndexAlone() {
        let rebuilds = IndexRebuildsUnderWay()
        rebuilds.begin("/a/Database.sql")
        #expect(rebuilds.contains("/a/Database.sql"))
        #expect(!rebuilds.contains("/b/Database.sql"))
        rebuilds.end("/b/Database.sql")
        #expect(rebuilds.contains("/a/Database.sql"))
        rebuilds.end("/a/Database.sql")
        #expect(!rebuilds.contains("/a/Database.sql"))
    }
}
