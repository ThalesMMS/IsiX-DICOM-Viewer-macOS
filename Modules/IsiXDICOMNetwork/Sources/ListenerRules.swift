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

/// The listener's AE title: how it is checked before the listener starts, and
/// how the title an association calls is compared with it.
public enum ListenerAETitleRules {

    /// The title the listener uses: the stored one without its leading and
    /// trailing spaces, "" when there is none.
    public static func trimmed(_ title: String?) -> String {
        guard let title else { return "" }
        return (title as NSString).trimmingCharacters(in: CharacterSet(charactersIn: " "))
    }

    /// Why the trimmed title `title` cannot name the listener, nil when it can:
    /// it is empty, or longer than the 16 characters an AE title holds.
    public static func problem(with title: String) -> String? {
        let length = (title as NSString).length
        if length == 0 {
            return "The DICOM listener has no AE title: set one in Preferences > Listener."
        }
        if length > 16 {
            return "The DICOM listener's AE title, \(title), is longer than 16 characters: shorten it in Preferences > Listener."
        }
        return nil
    }

    /// What the listener says after a configuration it cannot start with.
    public static let turnOffAdvice = " If you do not use the DICOM listener, turn it off in Preferences > Listener."

    /// Whether a called AE title names the listener whose AE title is
    /// `configured`. Leading and trailing spaces are not significant in an AE
    /// title, while case and the spaces inside it are; the bytes are compared
    /// as they are. An empty configured title matches nothing.
    public static func matches(called: [UInt8], configured: [UInt8]) -> Bool {
        let ours = trimmedBytes(configured)
        return !ours.isEmpty && trimmedBytes(called) == ours
    }

    private static func trimmedBytes(_ bytes: [UInt8]) -> ArraySlice<UInt8> {
        let space = UInt8(ascii: " ")
        guard let first = bytes.firstIndex(where: { $0 != space }),
              let last = bytes.lastIndex(where: { $0 != space }) else { return [] }
        return bytes[first...last]
    }
}

/// How long the listener waits, and how many associations it serves at once.
public enum ListenerLimits {

    /// The ACSE and DIMSE timeout: the DICOMTimeout preference, at least 2 s.
    public static func timeout(configured: Int) -> Int {
        max(configured, 2)
    }

    /// The time a peer has to connect: DICOMConnectionTimeout when positive,
    /// the timeout otherwise.
    public static func connectionTimeout(configured: Int, timeout: Int) -> Int {
        configured > 0 ? configured : timeout
    }

    /// The associations served at once: the
    /// maximumNumberOfConcurrentDICOMAssociations preference when positive, 8
    /// otherwise. Past it an association is rejected as a transient local limit.
    public static func maximumAssociations(configured: Int) -> Int {
        configured > 0 ? configured : 8
    }

    /// Whether another association may start while `active` are served.
    public static func admits(active: Int, maximum: Int, stopping: Bool) -> Bool {
        !stopping && active < maximum
    }

    /// The connections that may wait for their association request at once,
    /// each on a thread of its own; past it a new connection is closed.
    public static let maximumUnreadConnections = 64

    /// The associations DCMTK's configuration allows.
    public static let configuredMaximumAssociations = 800
}

/// The DIMSE commands the listener receives.
public enum ListenerCommand: Int, Sendable {
    case echo, store, find, move, get

    /// The name its activity and its log give it.
    public var name: String {
        switch self {
        case .echo: return "C-ECHO"
        case .store: return "C-STORE"
        case .find: return "C-FIND"
        case .move: return "C-MOVE"
        case .get: return "C-GET"
        }
    }
}

/// What an association the listener served ended on, when it was neither
/// released nor cancelled here.
public enum ListenerEndCondition: Sendable {
    /// The peer aborted it, or closed the connection without releasing it.
    case peerAbort
    /// The peer began a message and then sent nothing more for the DIMSE
    /// timeout, with the connection open: the rest of a command, the
    /// identifier of a query or the data set of a C-STORE never came.
    case noDataAvailable
    /// Any other failure: a PDU that is not valid, a connection cut inside a
    /// PDU, a command that is not answered, a presentation context that does
    /// not fit, a release that could not be acknowledged.
    case other
}

/// Whether the end of an association is said in the notices panel of the Mac
/// that received it, or only in its log.
public enum ListenerAssociationEndRules {

    /// The commands whose message, cut by a peer that stopped sending, is
    /// shown as a notice. None: the user of the receiving Mac has nothing to
    /// do about a peer that goes quiet in the middle of a message, and a
    /// client that queries every few seconds piles such notices up; the
    /// association ends and its diagnostic stays in the log, as Horos kept it.
    public static let commandsWhoseCutIsShown: Set<ListenerCommand> = []

    /// Whether the end `condition` opens a notice. `command` is the command
    /// of the message that was being served, nil when none was or when it is
    /// not known; only the cut of a message is decided by it.
    public static func showsNotice(_ condition: ListenerEndCondition, command: ListenerCommand?) -> Bool {
        switch condition {
        case .peerAbort:
            return false
        case .noDataAvailable:
            guard let command else { return false }
            return commandsWhoseCutIsShown.contains(command)
        case .other:
            return true
        }
    }
}

/// What the listener accepts: the services it negotiates and the commands it
/// answers.
public enum ListenerAcceptance {

    /// The query/retrieve services offered, in this order: Verification, then
    /// the Study Root model's C-FIND, C-MOVE and C-GET. The Patient Root and
    /// Patient/Study Only models are not offered.
    public static let services: [String] = [
        QueryRetrieveService.verification.rawValue,
        QueryRetrieveService.findStudyRoot.rawValue,
        QueryRetrieveService.moveStudyRoot.rawValue,
        QueryRetrieveService.getStudyRoot.rawValue,
    ]

    /// Whether a command is answered: C-GET only when the "activateCGETSCP"
    /// preference is on and C-FIND only when "activateCFINDSCP" is; the
    /// others always. One that is not answered is refused with a DICOM failure.
    public static func answers(_ command: ListenerCommand, findEnabled: Bool, getEnabled: Bool) -> Bool {
        switch command {
        case .get: return getEnabled
        case .find: return findEnabled
        case .echo, .store, .move: return true
        }
    }

    /// Whether `command` is answered to the peer at the numeric address
    /// `peerAddress`. What reads the database, C-FIND, C-MOVE and C-GET, is
    /// answered to this Mac and to whom `scope` says; C-ECHO and C-STORE are
    /// answered to any peer, as a node that sends here what a C-MOVE asked it
    /// for may do so from any address. The AE title a peer calls itself by is
    /// not looked at: it is a text the peer chooses.
    ///
    /// `nodeAddresses` gives the addresses (host names or numeric) of the
    /// nodes of Locations, without those only found through Bonjour. The
    /// numeric ones are compared before a name is resolved, which may wait for
    /// the name service. A peer whose address is not known, or is not a
    /// numeric one, is a peer none of them says: a name would be the peer's
    /// own word.
    public static func answers(_ command: ListenerCommand, peerAddress: String?, scope: ListenerQueryScope,
                               isThisMac: (String) -> Bool = { HostAddresses.isThisMac($0) },
                               isOnLocalNetwork: (String) -> Bool, nodeAddresses: () -> [String],
                               resolve: (String) -> [String] = HostAddresses.resolve) -> Bool {
        switch command {
        case .echo, .store: return true
        case .find, .move, .get: break
        }
        if scope == .anyAddress { return true }
        guard let peerAddress, let peer = HostAddresses.numeric(peerAddress) else { return false }
        if isThisMac(peerAddress) { return true }
        if scope == .localNetwork { return isOnLocalNetwork(peerAddress) }
        let nodes = nodeAddresses()
        return nodes.contains { HostAddresses.numeric($0) == peer }
            || nodes.contains { HostAddresses.numeric($0) == nil && HostAddresses.numericAddresses(of: $0, resolve: resolve).contains(peer) }
    }

    /// What the log says of a command that is not answered because its switch
    /// is off.
    public static func turnedOffLogLine(_ command: ListenerCommand, peerAddress: String?) -> String {
        "DICOM listener: \(command.name) from \(peerText(peerAddress)) refused: it is turned off in Preferences > Listener"
    }

    /// What the log says of a command that `scope` does not answer to the peer
    /// at `peerAddress`: the address to register, or why it is not local.
    public static func unansweredLogLine(_ command: ListenerCommand, peerAddress: String?, scope: ListenerQueryScope) -> String {
        let reason = scope == .localNetwork ? "the address is not on the local network"
                                            : "no active DICOM node of Preferences > Locations has that address"
        return "DICOM listener: \(command.name) from \(peerText(peerAddress)) refused: \(reason) "
            + "(Preferences > Listener > Answer queries from)"
    }
}

/// How a line of the log names a peer.
private func peerText(_ address: String?) -> String {
    address.flatMap { $0.isEmpty ? nil : $0 } ?? "an unknown address"
}

/// Where the listener sends what a C-MOVE asks for.
public enum MoveDestinationRule {

    /// The node a move destination names, and what it was told apart by.
    public struct Choice: Equatable, Sendable {
        /// The index of the node in the list.
        public let index: Int
        /// How many nodes have the move destination as their AE title; 0 when
        /// none has and the node was found by its name.
        public let nodesWithTitle: Int
        /// The node is the one, among those with the title, at the address of
        /// the peer that asked for the C-MOVE.
        public let isAtPeerAddress: Bool

        public init(index: Int, nodesWithTitle: Int, isAtPeerAddress: Bool) {
            self.index = index
            self.nodesWithTitle = nodesWithTitle
            self.isAtPeerAddress = isAtPeerAddress
        }

        /// More than one node has the title: the AE title alone does not say
        /// which node the peer meant.
        public var isAmbiguous: Bool { nodesWithTitle > 1 }
    }

    /// The node the move destination `title` names, among the nodes of
    /// Locations: the caller leaves out those only found through Bonjour,
    /// whose title is their own word. The node whose AE title is
    /// `title`. When more than one has it, the first of them whose address
    /// (`addresses`, a host name or a numeric address) is an address of
    /// `peerAddress`, the peer that asked, or else the first of them: the
    /// title alone left the choice arbitrary, and a peer that asks for a
    /// C-MOVE to its own title is the usual case. When none has it, the first
    /// node whose name is `title`. Titles and names are compared as Foundation
    /// strings compare them (code unit by code unit). `resolve` gives the
    /// numeric addresses of a host name; it is asked only when the title is
    /// ambiguous.
    public static func choice(of title: String, aeTitles: [Any?], names: [Any?], addresses: [String?],
                              peerAddress: String?, resolve: (String) -> [String] = HostAddresses.resolve) -> Choice? {
        func equal(_ value: Any?) -> Bool { (value as? NSObject)?.isEqual(title as NSString) == true }
        let withTitle = aeTitles.indices.filter { equal(aeTitles[$0]) }
        guard let first = withTitle.first else {
            return names.firstIndex(where: equal).map { Choice(index: $0, nodesWithTitle: 0, isAtPeerAddress: false) }
        }
        guard withTitle.count > 1, let peerAddress else {
            return Choice(index: first, nodesWithTitle: withTitle.count, isAtPeerAddress: false)
        }
        let peer = HostAddresses.numericAddresses(of: peerAddress, resolve: resolve)
        let atPeer = peer.isEmpty ? nil : withTitle.first { index in
            guard index < addresses.count, let address = addresses[index] else { return false }
            return !HostAddresses.numericAddresses(of: address, resolve: resolve).isDisjoint(with: peer)
        }
        return Choice(index: atPeer ?? first, nodesWithTitle: withTitle.count, isAtPeerAddress: atPeer != nil)
    }

    /// What the log says of a move destination no node of Locations has: the
    /// C-MOVE ends with "Move Destination unknown", and nothing is sent. The
    /// title is the peer's text: it is quoted without control characters, at
    /// most 64 characters of it.
    public static func unknownLogLine(title: String, peerAddress: String?) -> String {
        let shown = String(String.UnicodeScalarView(title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(64)))
        return "DICOM listener: C-MOVE from \(peerText(peerAddress)) refused: no active DICOM node of Preferences > Locations "
            + "has the AE title or the name \"\(shown)\" (a node only found through Bonjour is not a destination)"
    }

    /// What the log says of a move destination that more than one node has
    /// as its AE title: how many have it, the address of the peer that asked,
    /// and the node the C-MOVE goes to (its name, host and port). Nil when the
    /// title is not ambiguous.
    public static func ambiguityLogLine(title: String, choice: Choice, peerAddress: String?,
                                        nodeName: String?, host: String, port: Int) -> String? {
        guard choice.isAmbiguous else { return nil }
        let used = choice.isAtPeerAddress ? "sent to the node at that address"
                                          : "no node with that title is at that address, sent to the first"
        return "DICOM listener: C-MOVE destination \"\(title)\" is the AE title of \(choice.nodesWithTitle) nodes; "
            + "the peer that asked is at \(peerText(peerAddress)); \(used): \"\(nodeName ?? "")\" \(host):\(port)"
    }
}

/// What the network log says of an association the listener served.
public enum ListenerLogRules {

    /// Who a retrieve is for: the caller, followed by the move destination when
    /// one is named and is not the caller ("CALLER / DESTINATION").
    public static func retrieveParties(callingAETitle: String?, moveDestination: [UInt8]) -> String {
        let caller = callingAETitle ?? "(null)"
        let callerBytes = Array((callingAETitle ?? "").utf8)
        if moveDestination.isEmpty || moveDestination == callerBytes { return caller }
        let destination = String(decoding: moveDestination, as: UTF8.self)
        return "\(caller) / \(destination)"
    }

    /// The character set a received instance's log entry reads its names in:
    /// its Specific Character Set, or ISO_IR 100 when it has none. Each value
    /// separated by a backslash is one character set; past nine, none is used.
    public static func receivedCharacterSets(_ specificCharacterSet: String?) -> [String] {
        let declared = specificCharacterSet ?? "ISO_IR 100"
        let parts = declared.components(separatedBy: "\\")
        return parts.count < 10 ? parts : []
    }

    /// The bytes of a sender's value the log keeps: at most 1023.
    public static func bounded(_ value: [UInt8]?) -> [UInt8] {
        Array((value ?? []).prefix(1023))
    }

    /// The study description of a received instance's log entry: the study's,
    /// followed by the series' after a space when it has one, at most 1023
    /// bytes in all.
    public static func receivedDescription(study: [UInt8]?, series: [UInt8]?) -> [UInt8] {
        var text = study ?? []
        if let series {
            text.append(UInt8(ascii: " "))
            text.append(contentsOf: series)
        }
        return bounded(text)
    }
}
