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
import IsiXPreferences
@testable import IsiXDICOMNetwork

/// The listener's rules: its AE title, its limits, what it answers, where a
/// C-MOVE goes and what the network log says. Their use by the DCMTK adapter
/// is tests/test-listener-configuration.py and tests/test-dcmtk-scp-adapter.py.
struct ListenerRulesTests {

    @Test func theAETitleIsTrimmedAndBounded() {
        #expect(ListenerAETitleRules.trimmed("  ISIX VIEWER  ") == "ISIX VIEWER")
        #expect(ListenerAETitleRules.trimmed(nil) == "")
        #expect(ListenerAETitleRules.problem(with: "ABCDEFGHIJKLMNOP") == nil)
        let empty = ListenerAETitleRules.problem(with: "")
        #expect(empty?.contains("Preferences > Listener") == true)
        let long = ListenerAETitleRules.problem(with: "ABCDEFGHIJKLMNOPQ")
        #expect(long?.contains("ABCDEFGHIJKLMNOPQ") == true && long?.contains("16 characters") == true)
        #expect(ListenerAETitleRules.turnOffAdvice.contains("turn it off"))
    }

    @Test func aCalledTitleMatchesWithoutItsPadding() {
        func matches(_ called: String, _ configured: String) -> Bool {
            ListenerAETitleRules.matches(called: Array(called.utf8), configured: Array(configured.utf8))
        }
        #expect(matches("ISIX", "ISIX"))
        #expect(matches("  ISIX  ", "ISIX"))
        #expect(matches("ISIX", " ISIX "))
        #expect(!matches("isix", "ISIX"))
        #expect(!matches("ISI", "ISIX"))
        #expect(!matches("IS IX", "ISIX"))
        #expect(!matches("", ""))
        #expect(!matches("   ", "  "))
    }

    @Test func theLimitsFollowThePreferences() {
        #expect(ListenerLimits.timeout(configured: 0) == 2 && ListenerLimits.timeout(configured: 30) == 30)
        #expect(ListenerLimits.connectionTimeout(configured: 0, timeout: 30) == 30)
        #expect(ListenerLimits.connectionTimeout(configured: 5, timeout: 30) == 5)
        #expect(ListenerLimits.maximumAssociations(configured: 0) == 8)
        #expect(ListenerLimits.maximumAssociations(configured: 3) == 3)
        #expect(ListenerLimits.admits(active: 2, maximum: 3, stopping: false))
        #expect(!ListenerLimits.admits(active: 3, maximum: 3, stopping: false))
        #expect(!ListenerLimits.admits(active: 0, maximum: 3, stopping: true))
    }

    @Test func findAndGetAreAnsweredOnlyWhenTurnedOn() {
        #expect(ListenerAcceptance.services == ["1.2.840.10008.1.1", "1.2.840.10008.5.1.4.1.2.2.1",
                                                "1.2.840.10008.5.1.4.1.2.2.2", "1.2.840.10008.5.1.4.1.2.2.3"])
        for command in [ListenerCommand.echo, .store, .move] {
            #expect(ListenerAcceptance.answers(command, findEnabled: false, getEnabled: false))
        }
        #expect(!ListenerAcceptance.answers(.find, findEnabled: false, getEnabled: true))
        #expect(ListenerAcceptance.answers(.find, findEnabled: true, getEnabled: false))
        #expect(!ListenerAcceptance.answers(.get, findEnabled: true, getEnabled: false))
        #expect(ListenerAcceptance.answers(.get, findEnabled: false, getEnabled: true))
        #expect(ListenerCommand.get.name == "C-GET" && ListenerCommand.store.name == "C-STORE")
    }

    /// Whether each command that reads the database is answered to `peer`, all alike; nil when they differ.
    private func answersQueries(_ peer: String?, _ scope: ListenerQueryScope, nodes: [String] = [], thisMac: [String] = [],
                                resolve: (String) -> [String] = { _ in [] }) -> Bool? {
        let answers = Set([ListenerCommand.find, .move, .get].map { command in
            ListenerAcceptance.answers(command, peerAddress: peer, scope: scope, isThisMac: thisMac.contains,
                                       isOnLocalNetwork: { $0.hasPrefix("192.168.") }, nodeAddresses: { nodes }, resolve: resolve)
        })
        return answers.count == 1 ? answers.first : nil
    }

    @Test func queriesAreAnsweredToTheNodesOfLocations() {
        let nodes = ["192.0.2.10", "2001:db8::10", "pacs.example"]
        let resolved = ["pacs.example": ["192.0.2.30", "2001:db8::30"]]
        // By address, however either side writes it, and by host name.
        for peer in ["192.0.2.10", "::ffff:192.0.2.10", "2001:db8:0::10", "192.0.2.30", "2001:db8::30"] {
            #expect(answersQueries(peer, .registeredNodes, nodes: nodes, resolve: { resolved[$0] ?? [] }) == true, "\(peer)")
        }
        // Any other computer, of the local network too, and no node at all. A node only announced through
        // Bonjour is one of these: it is not among the nodes the rule is given.
        for peer in ["192.0.2.11", "192.168.1.20", "2001:db8::11", "fe80::1%en0"] {
            #expect(answersQueries(peer, .registeredNodes, nodes: nodes, resolve: { resolved[$0] ?? [] }) == false, "\(peer)")
            #expect(answersQueries(peer, .registeredNodes) == false, "\(peer)")
        }
    }

    @Test func aPeerWithoutANumericAddressIsNotAnswered() {
        // A name would be the peer's own word: it is neither compared nor resolved.
        for peer in [nil, "", "unknown address", "pacs.example"] {
            let asked = answersQueries(peer, .registeredNodes, nodes: ["pacs.example", ""], thisMac: ["pacs.example"]) { _ in ["192.0.2.30"] }
            #expect(asked == false)
            #expect(answersQueries(peer, .localNetwork) == false)
            #expect(answersQueries(peer, .anyAddress) == true)
        }
    }

    @Test func aNameIsResolvedOnlyWhenNoAddressIsThePeers() {
        let nodes = ["pacs.example", "192.0.2.10"]
        #expect(answersQueries("192.0.2.10", .registeredNodes, nodes: nodes) { name in
            Issue.record("\(name) was resolved for a node listed by its address")
            return []
        } == true)
    }

    @Test func thisMacIsAnsweredWhateverTheScope() {
        for scope in ListenerQueryScope.allCases {
            #expect(answersQueries("198.51.100.7", scope, thisMac: ["198.51.100.7"]) == true)
        }
    }

    @Test func aWiderScopeAnswersWithoutTheNodes() {
        #expect(answersQueries("192.168.1.20", .localNetwork) == true)
        #expect(answersQueries("198.51.100.7", .localNetwork, nodes: ["198.51.100.7"]) == false)
        #expect(answersQueries("198.51.100.7", .anyAddress) == true)
    }

    @Test func whatIsSentHereIsTakenFromAnyAddress() {
        for scope in ListenerQueryScope.allCases {
            for command in [ListenerCommand.echo, .store] {
                for peer in ["198.51.100.7", nil] {
                    #expect(ListenerAcceptance.answers(command, peerAddress: peer, scope: scope, isThisMac: { _ in false },
                                                       isOnLocalNetwork: { _ in false }, nodeAddresses: { [] }))
                }
            }
        }
    }

    @Test func thisMacIsToldByTheAddressesOfItsInterfaces() {
        let interfaces = ["127.0.0.1", "::1", "fe80::1%lo0", "192.168.1.20", "fe80::aa%en0", "2001:db8::20"]
        for peer in ["127.0.0.1", "127.1.2.3", "::1", "::ffff:127.0.0.1", "192.168.1.20", "::ffff:192.168.1.20",
                     "2001:db8:0::20", "fe80::aa%en0", "fe80::1%lo0"] {
            #expect(HostAddresses.isThisMac(peer, interfaces: { interfaces }), "\(peer)")
        }
        // A link-local address of this Mac on another interface is another computer's: any may take fe80::1.
        for peer in ["192.168.1.21", "fe80::1%en0", "fe80::1", "fe80::aa%en1", "2001:db8::21", "::", "localhost", ""] {
            #expect(!HostAddresses.isThisMac(peer, interfaces: { interfaces }), "\(peer)")
        }
        // The interfaces of the Mac that runs this: the loopback ones are there, the link-local one with its zone.
        let current = HostAddresses.interfaceAddresses()
        #expect(current.contains("127.0.0.1") && current.contains("::1"))
        #expect(current.allSatisfy { HostAddresses.numeric($0) != nil && ($0.hasPrefix("fe80:") ? $0.contains("%") : true) })
        #expect(current.allSatisfy { HostAddresses.isThisMac($0) })
    }

    @Test func onlyAFailureTheUserCanActOnOpensANotice() {
        let commands: [ListenerCommand?] = [nil, .echo, .store, .find, .move, .get]
        // A peer that aborts, and one that stops sending in the middle of a
        // message, end their association in the log alone, whatever was served.
        for command in commands {
            #expect(!ListenerAssociationEndRules.showsNotice(.peerAbort, command: command))
            #expect(!ListenerAssociationEndRules.showsNotice(.noDataAvailable, command: command))
            #expect(ListenerAssociationEndRules.showsNotice(.other, command: command))
        }
        #expect(ListenerAssociationEndRules.commandsWhoseCutIsShown.isEmpty)
    }

    @Test func theCutOfAMessageFollowsTheTableOfCommands() {
        // The table is the whole decision for a cut message: a command in it
        // is shown, any other is not, and no command at all never is.
        for command in [ListenerCommand.echo, .store, .find, .move, .get] {
            #expect(ListenerAssociationEndRules.showsNotice(.noDataAvailable, command: command)
                    == ListenerAssociationEndRules.commandsWhoseCutIsShown.contains(command))
        }
        #expect(!ListenerAssociationEndRules.showsNotice(.noDataAvailable, command: nil))
    }

    @Test func aMoveDestinationIsAnAETitleThenAName() {
        let titles: [Any?] = ["PACS", NSNull(), "WORKSTATION"]
        let names: [Any?] = ["Main", "WORKSTATION", "Other"]
        let addresses: [String?] = ["192.0.2.1", "192.0.2.2", "192.0.2.3"]
        // A title one node has, and a node found by its name: the address of
        // the peer that asked changes nothing, and no name is resolved.
        func choice(_ title: String) -> MoveDestinationRule.Choice? {
            MoveDestinationRule.choice(of: title, aeTitles: titles, names: names, addresses: addresses, peerAddress: "192.0.2.1") { name in
                Issue.record("\(name) was resolved for a title that is not ambiguous")
                return []
            }
        }
        #expect(choice("WORKSTATION") == MoveDestinationRule.Choice(index: 2, nodesWithTitle: 1, isAtPeerAddress: false))
        #expect(choice("Other") == MoveDestinationRule.Choice(index: 2, nodesWithTitle: 0, isAtPeerAddress: false))
        #expect(choice("pacs") == nil)
        #expect(choice("NOWHERE") == nil)
        #expect(choice("WORKSTATION")?.isAmbiguous == false)
        #expect(MoveDestinationRule.ambiguityLogLine(title: "WORKSTATION", choice: MoveDestinationRule.Choice(index: 2, nodesWithTitle: 1, isAtPeerAddress: false),
                                                     peerAddress: "192.0.2.1", nodeName: "Other", host: "192.0.2.3", port: 104) == nil)
    }

    @Test func aTitleSeveralNodesHaveGoesToTheNodeAtThePeersAddress() {
        let titles: [Any?] = ["MAC", "PACS", "MAC", "MAC"]
        let names: [Any?] = ["Mac B", "Archive", "Mac D", "Mac E"]
        let addresses: [String?] = ["192.0.2.2", "192.0.2.9", "mac-d.local", "2001:db8::4"]
        let resolved = ["mac-d.local": ["fe80::1%en0", "192.0.2.3"]]
        var asked: [String] = []
        func choice(_ peer: String?) -> MoveDestinationRule.Choice? {
            MoveDestinationRule.choice(of: "MAC", aeTitles: titles, names: names, addresses: addresses, peerAddress: peer) { name in
                asked.append(name)
                return resolved[name] ?? []
            }
        }
        // An IPv4 peer as a listener on IPv6 and IPv4 reads it, and a node
        // written as a host name that resolves to it.
        #expect(choice("::ffff:192.0.2.3") == MoveDestinationRule.Choice(index: 2, nodesWithTitle: 3, isAtPeerAddress: true))
        #expect(asked == ["mac-d.local"])
        // A node written as a numeric address, IPv4 and IPv6.
        #expect(choice("192.0.2.2") == MoveDestinationRule.Choice(index: 0, nodesWithTitle: 3, isAtPeerAddress: true))
        #expect(choice("2001:DB8:0:0:0:0:0:4") == MoveDestinationRule.Choice(index: 3, nodesWithTitle: 3, isAtPeerAddress: true))
        // No node with the title at the peer's address, or no address of the
        // peer: the first of them, as before. The node with another title at
        // the peer's address is not a candidate.
        let first = MoveDestinationRule.Choice(index: 0, nodesWithTitle: 3, isAtPeerAddress: false)
        #expect(choice("198.51.100.7") == first)
        #expect(choice("192.0.2.9") == first)
        #expect(choice(nil) == first)
        #expect(choice("") == first)
        #expect(first.isAmbiguous)
    }

    @Test func theLogSaysWhichMoveDestinationNoNodeHas() {
        let line = MoveDestinationRule.unknownLogLine(title: "NOWHERE", peerAddress: "192.0.2.3")
        #expect(line.contains("C-MOVE from 192.0.2.3 refused") && line.contains("\"NOWHERE\""), "\(line)")
        for peer in [nil, ""] {
            #expect(MoveDestinationRule.unknownLogLine(title: "X", peerAddress: peer).contains("from an unknown address refused"))
        }
        // The title is what the peer wrote: it adds no line to the log and does not fill it.
        let hostile = MoveDestinationRule.unknownLogLine(title: "A\nB\r" + String(repeating: "C", count: 500), peerAddress: nil)
        #expect(!hostile.contains("\n") && !hostile.contains("\r"))
        #expect(hostile.contains("\"AB" + String(repeating: "C", count: 62) + "\""))
    }

    @Test func anAddressIsComparedByItsNumbers() {
        #expect(HostAddresses.numeric("192.0.2.3") == [192, 0, 2, 3])
        #expect(HostAddresses.numeric("::ffff:192.0.2.3") == [192, 0, 2, 3])
        #expect(HostAddresses.numeric("::FFFF:C000:203") == [192, 0, 2, 3])
        #expect(HostAddresses.numeric(" [fe80::1%en0] ") == HostAddresses.numeric("FE80:0:0:0:0:0:0:1"))
        #expect(HostAddresses.numeric("fe80::1")?.count == 16)
        #expect(HostAddresses.numeric("::1") != HostAddresses.numeric("127.0.0.1"))
        #expect(HostAddresses.numeric("mac-d.local") == nil)
        #expect(HostAddresses.numeric("") == nil)
        let loopback = HostAddresses.numericAddresses(of: "localhost") { _ in ["127.0.0.1", "::1", "not an address"] }
        #expect(loopback == [[127, 0, 0, 1], [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]])
        #expect(HostAddresses.numericAddresses(of: "::ffff:127.0.0.1") { _ in [] } == [[127, 0, 0, 1]])
        let blank = HostAddresses.numericAddresses(of: "  ") { name in
            Issue.record("a blank host was resolved: \(name)")
            return []
        }
        #expect(blank.isEmpty)
        // The system gives a numeric host back as it is, without a name service.
        #expect(HostAddresses.resolve("127.0.0.1").contains("127.0.0.1"))
    }

    @Test func theLogSaysWhichNodeAnAmbiguousTitleWentTo() {
        let atPeer = MoveDestinationRule.Choice(index: 2, nodesWithTitle: 3, isAtPeerAddress: true)
        #expect(MoveDestinationRule.ambiguityLogLine(title: "MAC", choice: atPeer, peerAddress: "::ffff:192.0.2.3",
                                                     nodeName: "Mac D", host: "mac-d.local", port: 11112)
                == "DICOM listener: C-MOVE destination \"MAC\" is the AE title of 3 nodes; the peer that asked is at ::ffff:192.0.2.3; "
                + "sent to the node at that address: \"Mac D\" mac-d.local:11112")
        let first = MoveDestinationRule.Choice(index: 0, nodesWithTitle: 2, isAtPeerAddress: false)
        #expect(MoveDestinationRule.ambiguityLogLine(title: "MAC", choice: first, peerAddress: nil, nodeName: nil, host: "192.0.2.2", port: 104)
                == "DICOM listener: C-MOVE destination \"MAC\" is the AE title of 2 nodes; the peer that asked is at an unknown address; "
                + "no node with that title is at that address, sent to the first: \"\" 192.0.2.2:104")
    }

    @Test func theNetworkLogNamesThePartiesAndBoundsTheValues() {
        #expect(ListenerLogRules.retrieveParties(callingAETitle: "CALLER", moveDestination: []) == "CALLER")
        #expect(ListenerLogRules.retrieveParties(callingAETitle: "CALLER", moveDestination: Array("CALLER".utf8)) == "CALLER")
        #expect(ListenerLogRules.retrieveParties(callingAETitle: "CALLER", moveDestination: Array("DEST".utf8)) == "CALLER / DEST")
        #expect(ListenerLogRules.retrieveParties(callingAETitle: nil, moveDestination: []) == "(null)")
        #expect(ListenerLogRules.receivedCharacterSets(nil) == ["ISO_IR 100"])
        #expect(ListenerLogRules.receivedCharacterSets("\\ISO 2022 IR 87") == ["", "ISO 2022 IR 87"])
        #expect(ListenerLogRules.receivedCharacterSets(Array(repeating: "ISO_IR 100", count: 10).joined(separator: "\\")).isEmpty)
        #expect(ListenerLogRules.bounded(Array(repeating: 65, count: 5000)).count == 1023)
        #expect(ListenerLogRules.bounded(nil).isEmpty)
        #expect(ListenerLogRules.receivedDescription(study: Array("BRAIN".utf8), series: Array("AXIAL".utf8)) == Array("BRAIN AXIAL".utf8))
        #expect(ListenerLogRules.receivedDescription(study: Array("BRAIN".utf8), series: nil) == Array("BRAIN".utf8))
        #expect(ListenerLogRules.receivedDescription(study: Array(repeating: 66, count: 2000), series: Array("S".utf8)).count == 1023)
    }
}
