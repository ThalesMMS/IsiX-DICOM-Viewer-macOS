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
import IsiXPreferences
import Testing
@testable import IsiXDICOMNetwork

/// The nodes chosen for PACS On-Demand, as the Locations pane makes them follow
/// an edit of its list. The pane and the searches are read by
/// tests/test-ris-request-servers.py; the searches find a node by its name and
/// address (DistantSearch.comparativeNodes), the settings by all four fields.
struct PACSOnDemandNodeFollowerTests {
    private func node(_ name: String, _ aeTitle: String, _ address: String, _ port: Any = "104") -> [String: Any] {
        ["Description": name, "AETitle": aeTitle, "Address": address, "Port": port, "QR": true, "Activated": true]
    }

    /// An entry as the settings save it for `node`.
    private func entry(_ node: [String: Any]) -> [String: Any] {
        ["activated": true, "name": node["Description"]!, "AETitle": node["AETitle"]!,
         "AddressAndPort": "\(node["Address"]!):\(node["Port"]!)", "server": node]
    }

    private func preferences(nodes: [[String: Any]], chosen: [[String: Any]]) -> MemoryPreferences {
        MemoryPreferences([NetworkPreferences.dicomNodes.name: nodes, NetworkPreferences.pacsOnDemandNodes.name: chosen])
    }

    private func write(_ nodes: [[String: Any]], in preferences: MemoryPreferences) {
        preferences.set(nodes, forKey: NetworkPreferences.dicomNodes.name)
    }

    private func isChosen(_ entries: [[String: Any]], in preferences: MemoryPreferences) -> Bool {
        PropertyListValue(preferences.object(forKey: NetworkPreferences.pacsOnDemandNodes.name) as Any) == PropertyListValue(entries)
    }

    @Test func aChosenNodeFollowsItsNameAddressPortAndAETitle() {
        let main = node("Main", "MAIN", "10.0.0.5"), archive = node("Archive", "ARCH", "10.0.0.6")
        for (field, value) in [("Description", "Hospital"), ("Address", "10.1.0.5"), ("Port", "11112"), ("AETitle", "HOSP")] {
            let preferences = preferences(nodes: [archive, main], chosen: [entry(main), entry(archive)])
            let follower = PACSOnDemandNodeFollower(preferences: preferences)
            var edited = main
            edited[field] = value
            write([archive, edited], in: preferences)
            #expect(follower.nodesChanged())
            // As the settings would save it for the node now, so they show it ticked.
            #expect(isChosen([entry(edited), entry(archive)], in: preferences), "the \(field)")
        }
    }

    @Test func oneEditAfterAnotherIsFollowed() {
        var main = node("Main", "MAIN", "10.0.0.5", 104)
        let preferences = preferences(nodes: [main], chosen: [entry(main)])
        let follower = PACSOnDemandNodeFollower(preferences: preferences)
        for (field, value) in [("Address", "10.1.0.5"), ("Description", ""), ("Description", "Hospital"), ("Port", "11112"), ("AETitle", "HOSP")] {
            main[field] = value
            write([main], in: preferences)
            follower.nodesChanged()
        }
        #expect(isChosen([entry(main)], in: preferences))
        // An empty cell takes its value out of the node; the next edit gives it one.
        var nameless = main
        nameless["Description"] = nil
        write([nameless], in: preferences)
        follower.nodesChanged()
        write([main], in: preferences)
        follower.nodesChanged()
        #expect(isChosen([entry(main)], in: preferences))
    }

    @Test func whatIsNotAnEditOfAChosenNodeChangesNothing() {
        let main = node("Main", "MAIN", "10.0.0.5"), archive = node("Archive", "ARCH", "10.0.0.6")
        var off = main, renamed = archive
        off["Activated"] = false
        renamed["Description"] = "Archive 2"
        let lists: [(String, [[String: Any]])] = [
            ("the same list", [main, archive]), ("the node turned off", [off, archive]), ("another node renamed", [main, renamed]),
            ("the node deleted", [archive]), ("a node added", [main, archive, node("New", "NEW", "10.0.0.7")]),
            ("the order", [archive, main]), ("no list", []),
            ("another node in its place, as an import leaves", [node("Other", "OTHER", "10.0.0.9"), archive]),
        ]
        for (what, list) in lists {
            let preferences = preferences(nodes: [main, archive], chosen: [entry(main)])
            let follower = PACSOnDemandNodeFollower(preferences: preferences)
            write(list, in: preferences)
            #expect(!follower.nodesChanged(), "\(what)")
            #expect(isChosen([entry(main)], in: preferences), "\(what)")
        }
        // No choice yet: none is made.
        let empty = MemoryPreferences([NetworkPreferences.dicomNodes.name: [main]])
        let follower = PACSOnDemandNodeFollower(preferences: empty)
        write([renamed], in: empty)
        #expect(!follower.nodesChanged())
        #expect(empty.object(forKey: NetworkPreferences.pacsOnDemandNodes.name) == nil)
    }

    /// The port was changed before the choice followed the list: the searches
    /// still find the node, and go on finding it when its name changes too.
    @Test func anEntryWithAnEarlierPortIsOfItsNode() {
        let saved = node("Main", "MAIN", "10.0.0.5", "104"), main = node("Main", "MAIN", "10.0.0.5", "11112")
        var renamed = main
        renamed["Description"] = "Hospital"
        let alone = preferences(nodes: [main], chosen: [entry(saved)])
        let follower = PACSOnDemandNodeFollower(preferences: alone)
        write([renamed], in: alone)
        #expect(follower.nodesChanged())
        #expect(isChosen([entry(renamed)], in: alone))
        // Two nodes of that name and address: it cannot tell which.
        let other = node("Main", "MAIN2", "10.0.0.5", "105")
        let two = preferences(nodes: [main, other], chosen: [entry(saved)])
        let unsure = PACSOnDemandNodeFollower(preferences: two)
        write([renamed, other], in: two)
        #expect(!unsure.nodesChanged())
        // Corrected back to what was saved: the entry is right as it is.
        let back = preferences(nodes: [main], chosen: [entry(saved)])
        let returning = PACSOnDemandNodeFollower(preferences: back)
        write([saved], in: back)
        #expect(!returning.nodesChanged())
        #expect(isChosen([entry(saved)], in: back))
    }

    @Test func anEditNeverLeavesTheSameNodeTwice() {
        let main = node("Main", "MAIN", "10.0.0.5", "104"), second = node("Main", "MAIN", "10.0.0.5", "105")
        let preferences = preferences(nodes: [main, second], chosen: [entry(main), entry(second)])
        let follower = PACSOnDemandNodeFollower(preferences: preferences)
        write([main, main], in: preferences)
        #expect(follower.nodesChanged())
        #expect(isChosen([entry(main)], in: preferences))
        // One of two equal nodes is edited: the other is still the chosen one.
        write([main, second], in: preferences)
        #expect(!follower.nodesChanged())
    }

    @Test func theChangesAreFollowedFromTheListOfTheRestart() {
        let main = node("Main", "MAIN", "10.0.0.5")
        var renamed = main, moved = main
        renamed["Description"] = "Hospital"
        moved["Description"] = "Hospital"
        moved["Address"] = "10.1.0.5"
        let preferences = preferences(nodes: [main], chosen: [entry(renamed)])
        let follower = PACSOnDemandNodeFollower(preferences: preferences)
        write([renamed], in: preferences)
        follower.restart()
        write([moved], in: preferences)
        #expect(follower.nodesChanged())
        #expect(isChosen([entry(moved)], in: preferences))
    }

    @Test func missingNodesAreSaidOnce() {
        /// What the searches say, each with the seconds it comes at.
        func said(_ searches: [(chosen: Int, available: Int, at: TimeInterval)], mayStillAppear: Bool) -> [Bool] {
            var missing = PACSOnDemandMissingNodes()
            return searches.map {
                missing.says(chosen: $0.chosen, available: $0.available, mayStillAppear: mayStillAppear, now: Date(timeIntervalSinceReferenceDate: $0.at))
            }
        }
        #expect(said([(0, 0, 0), (2, 1, 1), (2, 0, 2), (2, 0, 3), (2, 0, 3600)], mayStillAppear: false) == [false, false, true, false, false])
        // A node of the network may take a moment to be found.
        #expect(said([(1, 0, 0), (1, 0, 59), (1, 0, 60), (1, 0, 120)], mayStillAppear: true) == [false, false, true, false])
    }
}
