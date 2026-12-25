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
import IsiXDICOMNetwork

@Suite struct MoveArrivalsTests {
    @Test func anAssociationOfTheNodeGoesWhereItsRetrieveBegan() {
        let arrivals = MoveArrivals()
        #expect(arrivals.database(forAssociationFrom: "PACS") == nil)
        let move = arrivals.begin(node: "PACS ", database: "/A")
        #expect(arrivals.database(forAssociationFrom: " PACS") == "/A")
        // A modality that sends meanwhile is not part of the retrieve.
        #expect(arrivals.database(forAssociationFrom: "CT1") == nil)
        arrivals.end(move)
        #expect(arrivals.database(forAssociationFrom: "PACS") == nil)
    }

    @Test func retrievesOfOneNodeIntoTwoDatabasesAreNotToldApart() {
        let arrivals = MoveArrivals()
        let first = arrivals.begin(node: "PACS", database: "/A")
        let same = arrivals.begin(node: "PACS", database: "/A")
        #expect(arrivals.database(forAssociationFrom: "PACS") == "/A")
        let other = arrivals.begin(node: "PACS", database: "/B")
        #expect(arrivals.database(forAssociationFrom: "PACS") == nil)
        arrivals.end(first)
        arrivals.end(same)
        #expect(arrivals.database(forAssociationFrom: "PACS") == "/B")
        arrivals.end(other)
    }

    @Test func aNodeWithoutAnAETitleHasNoRetrieve() {
        let arrivals = MoveArrivals()
        _ = arrivals.begin(node: "  ", database: "/A")
        #expect(arrivals.database(forAssociationFrom: "") == nil)
    }
}
