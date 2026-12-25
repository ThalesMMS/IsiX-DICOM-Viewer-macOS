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

/// The choice of the Send sheet follows its node through the changes of the list.
struct SendDestinationListTests {
    private func node(_ title: String, _ address: String = "10.0.0.1", port: Any = 104, _ more: [String: Any] = [:]) -> [String: Any] {
        ["AETitle": title, "Address": address, "Port": port, "Description": title].merging(more) { $1 }
    }
    private func web(_ identifier: String, _ address: String = "https://pacs.example") -> [String: Any] {
        ["DICOMwebNode": identifier, "AETitle": "DICOMweb", "Address": address]
    }

    @Test func theFirstIsChosenWhenThePlaceIsNotInTheList() {
        #expect(SendDestinationList([node("A"), node("B")], choosing: 1).index == 1)
        #expect(SendDestinationList([node("A"), node("B")], choosing: 7).index == 0)
        #expect(SendDestinationList([node("A")], choosing: -1).index == 0)
        #expect(SendDestinationList([], choosing: 0).chosen == nil)
    }

    @Test func theNodeStaysChosenWhereverItIsNow() {
        var list = SendDestinationList([node("A"), web("w1"), web("w2")], choosing: 1)
        list.replace(with: [node("A"), node("B", "10.0.0.2"), web("w1", "https://other.example"), web("w2")])
        #expect(list.index == 2 && list.chosen?["Address"] as? String == "https://other.example")
        list.replace(with: [web("w1"), web("w2")])
        #expect(list.index == 0)
    }

    @Test func aNodeThatLeavesTheListLeavesNothingChosen() {
        var list = SendDestinationList([node("A"), node("B"), node("C")], choosing: 1)
        list.replace(with: [node("A"), node("C")])
        #expect(list.index == nil && list.chosen == nil)
        // Not chosen again by itself.
        list.replace(with: [node("A"), node("B"), node("C")])
        #expect(list.index == nil)
        list.choose(2)
        #expect(list.chosen?["AETitle"] as? String == "C")
        list.choose(3)
        #expect(list.index == nil)
    }

    @Test func aNodeIsItsAddressPortAndTitle() {
        var list = SendDestinationList([node("A"), node("A", port: 11112), node("A", "10.0.0.2")], choosing: 0)
        list.replace(with: [node("A", "10.0.0.2"), node("A", port: 11112), node("A", port: "104", ["Description": "renamed", "TransferSyntax": 5])])
        #expect(list.index == 2 && list.chosen?["TransferSyntax"] as? Int == 5)
        // Two entries of one node: the very one, then the one with its name.
        let plain = node("A", more: "plain", syntax: 0), jpeg = node("A", more: "jpeg", syntax: 1)
        list = SendDestinationList([plain, jpeg], choosing: 1)
        list.replace(with: [node("B"), plain, jpeg])
        #expect(list.index == 2)
        list.replace(with: [plain, node("A", more: "jpeg", syntax: 5)])
        #expect(list.index == 1)
    }

    private func node(_ title: String, more description: String, syntax: Int) -> [String: Any] {
        node(title, "10.0.0.1", port: 104, ["Description": description, "TransferSyntax": syntax])
    }
}
