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

/// The node table of the PACS On-Demand settings. The pane that shows it and
/// the match the application gives it are read by tests/test-ris-request-servers.py.
struct PACSOnDemandNodeTableTests {
    typealias Row = PACSOnDemandNodeTable.Row

    private func server(_ name: String, _ aeTitle: String, _ address: String) -> [String: Any] {
        ["Description": name, "AETitle": aeTitle, "Address": address, "Port": 104]
    }

    /// An entry as the pane saves it for `server`.
    private func entry(for server: [String: Any], activated: Bool = true) -> [String: Any] {
        ["activated": activated, "name": server["Description"] as Any, "AETitle": server["AETitle"] as Any,
         "AddressAndPort": "\(server["Address"] as? String ?? ""):104", "server": server]
    }

    /// A node is recognised by its AE title, name and address, as a DIMSE node is.
    private func matches(_ entry: [String: Any], _ server: [String: Any]) -> Bool {
        guard let aeTitle = entry["AETitle"] as? String, let name = entry["name"] as? String,
              let address = entry["AddressAndPort"] as? String else { return false }
        return aeTitle == server["AETitle"] as? String && name == server["Description"] as? String
            && address == "\(server["Address"] as? String ?? ""):104"
    }

    private func rows(_ saved: [[String: Any]], _ servers: [[String: Any]]) -> [Row] {
        PACSOnDemandNodeTable.rows(saved: saved, servers: servers, matches: matches)
    }

    @Test func theSavedNodesComeFirstInTheirOrderThenTheOthers() {
        let main = server("Main PACS", "MAIN", "10.0.0.5"), archive = server("Archive", "ARCH", "10.0.0.6")
        let other = server("Other", "OTHER", "10.0.0.7")
        #expect(rows([entry(for: archive), entry(for: main)], [main, archive, other])
                == [.listed(saved: 0, server: 1), .listed(saved: 1, server: 0), .offered(server: 2)])
        #expect(rows([], [main, archive]) == [.offered(server: 0), .offered(server: 1)])
        #expect(rows([], []).isEmpty)
    }

    /// The row says that the node is missing, and is saved as it was chosen.
    @Test func anUnlistedNodeIsNamedAsMissingAndSavedAsItWas() {
        let saved = entry(for: server("Main PACS", "MAIN", "10.0.0.5"))
        var row = PACSOnDemandNodeTable.unlistedRow(saved) { "Missing: " + $0 }
        #expect(row["name"] as? String == "Missing: Main PACS")
        #expect(row["AETitle"] as? String == "MAIN" && row["AddressAndPort"] as? String == "10.0.0.5:104" && row["activated"] as? Bool == true)
        #expect(PropertyListValue(PACSOnDemandNodeTable.saving(row)) == PropertyListValue(saved))
        // Unticked and ticked again in the table.
        row["activated"] = NSNumber(value: true)
        #expect(PropertyListValue(PACSOnDemandNodeTable.saving(row)) == PropertyListValue(saved))
        // The row of a listed node is what is saved; an entry of its node alone has a name too.
        #expect(PropertyListValue(PACSOnDemandNodeTable.saving(saved)) == PropertyListValue(saved))
        let bare = PACSOnDemandNodeTable.unlistedRow(["activated": true, "server": ["Description": "Cloud"]]) { "Missing: " + $0 }
        #expect(bare["name"] as? String == "Missing: Cloud")
    }

    /// A node turned off in Locations, renamed there, or found on the network
    /// and away is not listed. Showing the settings then must not forget it.
    @Test func aChosenNodeThatIsNotListedNowKeepsItsRow() {
        let main = server("Main PACS", "MAIN", "10.0.0.5"), archive = server("Archive", "ARCH", "10.0.0.6")
        let saved = [entry(for: main), entry(for: archive)]
        #expect(rows(saved, [archive]) == [.unlisted(saved: 0), .listed(saved: 1, server: 0)])
        // No node listed at all, as before the search of the network answers.
        #expect(rows(saved, []) == [.unlisted(saved: 0), .unlisted(saved: 1)])
        // Back in the list, the node is the chosen one again, in its place.
        #expect(rows(saved, [archive, main]) == [.listed(saved: 0, server: 1), .listed(saved: 1, server: 0)])
        // A node renamed in Locations is offered under its new name beside the row that was chosen.
        let renamed = server("Main PACS 2", "MAIN", "10.0.0.5")
        #expect(rows([entry(for: main)], [renamed]) == [.unlisted(saved: 0), .offered(server: 0)])
    }

    @Test func aNodeAnswersOneEntry() {
        let main = server("Main PACS", "MAIN", "10.0.0.5")
        // The same entry twice: the second finds its node taken and stays as saved.
        #expect(rows([entry(for: main), entry(for: main)], [main]) == [.listed(saved: 0, server: 0), .unlisted(saved: 1)])
        // Two listed nodes alike: each answers one entry.
        #expect(rows([entry(for: main), entry(for: main)], [main, main])
                == [.listed(saved: 0, server: 0), .listed(saved: 1, server: 1)])
    }

    /// What an earlier version saved for a node it did not find: the tick
    /// alone. It names no node, so it is not a row.
    @Test func anEntryThatNamesNoNodeIsLeftOut() {
        let main = server("Main PACS", "MAIN", "10.0.0.5")
        #expect(rows([["activated": true], entry(for: main), [:]], [main]) == [.listed(saved: 1, server: 0)])
        #expect(!PACSOnDemandNodeTable.namesNode(["activated": true]))
        #expect(!PACSOnDemandNodeTable.namesNode(["activated": true, "name": "Main PACS"]))
        #expect(!PACSOnDemandNodeTable.namesNode(["activated": true, "server": [String: Any]()]))
        // By the texts a node is recognised by, or by the node it was saved with.
        #expect(PACSOnDemandNodeTable.namesNode(["name": "Main PACS", "AETitle": "MAIN", "AddressAndPort": "10.0.0.5:104"]))
        #expect(PACSOnDemandNodeTable.namesNode(["activated": true, "server": ["DICOMwebNode": "7B1F0D7A"]]))
    }
}
