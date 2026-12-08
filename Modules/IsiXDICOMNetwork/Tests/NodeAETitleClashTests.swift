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
@testable import IsiXDICOMNetwork

/// What the rows of Locations warn of the AE titles of their nodes. Their use
/// by the table is tests/test-node-verification-rows.py.
struct NodeAETitleClashTests {

    @Test func activatedNodesThatShareATitleWarnAndTheOthersDoNot() {
        let rows: [[String: Any]] = [
            ["AETitle": "MAC", "Activated": true, "Address": "192.0.2.2"],
            ["AETitle": "PACS", "Activated": true],
            // Padding is not significant in an AE title; "1" is on, as a nib stores it.
            ["AETitle": " MAC ", "Activated": "1"],
            // A node turned off and a node of the former DICOMweb mode are never a C-MOVE destination.
            ["AETitle": "MAC", "Activated": false],
            ["AETitle": "PACS", "retrieveMode": 3],
            // Case is significant.
            ["AETitle": "mac"],
        ]
        let entries: [Any] = rows + ["not a node"]
        let clashes = NodeAETitleClash.clashes(ofEntries: entries, listenerAETitle: nil)
        #expect(clashes == [.sharedWithAnotherNode, [], .sharedWithAnotherNode, [], [], [], []])
    }

    @Test func aNodeWithTheListenersTitleWarns() {
        let entries: [[String: Any]] = [
            ["AETitle": "ISIX"],
            ["AETitle": "ISIX", "Activated": NSNumber(value: true)],
            ["AETitle": "OTHER"],
            ["AETitle": "ISIX", "Activated": "0"],
        ]
        #expect(NodeAETitleClash.clashes(ofEntries: entries, listenerAETitle: " ISIX ")
                == [[.sharedWithAnotherNode, .listenerAETitle], [.sharedWithAnotherNode, .listenerAETitle], [], []])
        #expect(NodeAETitleClash.clashes(ofEntries: [["AETitle": "ISIX"]], listenerAETitle: "ISIX") == [.listenerAETitle])
        // No listener title, or a blank one, is the title of no node.
        #expect(NodeAETitleClash.clashes(ofEntries: [["AETitle": "ISIX"]], listenerAETitle: "  ") == [[]])
        #expect(NodeAETitleClash.clashes(of: [nil, DICOMNode(entry: [:])], listenerAETitle: "") == [[], []])
    }

    @Test func aRowSaysEachWarningOnALineOfItsOwn() {
        let both: NodeAETitleClash = [.listenerAETitle, .sharedWithAnotherNode]
        #expect(both.textKeys.count == 2)
        #expect(both.textKeys == NodeAETitleClash.sharedWithAnotherNode.textKeys + NodeAETitleClash.listenerAETitle.textKeys)
        #expect(NodeAETitleClash.sharedWithAnotherNode.textKeys.first?.contains("same AE title") == true)
        #expect(NodeAETitleClash.listenerAETitle.textKeys.first?.contains("listener") == true)
        #expect(both.text { "<\($0.prefix(7))>" } == "<Another>\n<This no>")
        #expect(NodeAETitleClash().text { $0 }.isEmpty)
    }
}
