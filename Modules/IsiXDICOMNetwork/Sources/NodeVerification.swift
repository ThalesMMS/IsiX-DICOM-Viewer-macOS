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

/// What the row of a node shows of its verification (C-ECHO).
///
/// A row that shows none was not verified. A row is `verifying` from the
/// moment the verification is asked for until its own answer: it is never
/// shown as answered before the node answered. What a row shows is of the row
/// on screen, kept beside the list of the nodes and not in it: it is not a
/// setting of the node, and is never stored with it.
public enum NodeVerificationState: Int, Sendable, CaseIterable {
    case verifying = 1
    case answered = 0
    /// No answer, a refusal, or a node that is not asked.
    case failed = -1
    /// The second failure the window of the queries tells apart.
    case unreachable = -2

    /// The key under which the entry of a node used to keep the state of its
    /// verification, and the list of the nodes went to its preference, or to
    /// a file, with it.
    public static let rowKey = "test"
    /// The same, for the sentence that says why the verification failed.
    public static let reasonRowKey = "testReason"
    /// What a list of nodes written then may still hold of a verification:
    /// taken out of it when it is read.
    public static let rowKeys = [rowKey, reasonRowKey]

    /// `nodes`, a list of nodes as a preference or a file stores it, without
    /// what it holds of a verification; nil when it holds nothing of one, so
    /// that a list that needs no change is not written again.
    public static func removingStoredResults(from nodes: [Any]) -> [Any]? {
        var found = false
        let cleaned = nodes.map { node -> Any in
            guard var entry = node as? [String: Any], rowKeys.contains(where: { entry[$0] != nil }) else { return node }
            found = true
            for key in rowKeys { entry.removeValue(forKey: key) }
            return entry
        }
        return found ? cleaned : nil
    }

    /// Whether a verification still waits for the answer of one of the rows
    /// that show `states`: a second one is not started over it.
    public static func isVerifying(_ states: [NodeVerificationState?]) -> Bool {
        states.contains(.verifying)
    }

    /// How the row is drawn.
    public enum Tint: Sendable {
        /// As a row that was not verified: the colour the table gives its text.
        case plain
        case pending
        case warning
        case error
    }

    public var tint: Tint {
        switch self {
        case .verifying: return .pending
        case .answered: return .plain
        case .failed: return .warning
        case .unreachable: return .error
        }
    }

    /// The tint of a row from the number of its state; plain for none and for
    /// a number that names no state, so that a row never keeps the colour of
    /// the row drawn before it.
    public static func tint(ofRowValue value: Int?) -> Tint {
        value.flatMap(NodeVerificationState.init(rawValue:))?.tint ?? .plain
    }

    /// The sentence of a state that needs no reason, as the key of the
    /// catalogs; nil for a failure, which says its reason.
    public var textKey: String? {
        switch self {
        case .verifying: return "Verifying…"
        case .answered: return "The node answered the verification."
        case .failed, .unreachable: return nil
        }
    }
}

/// What a verification stopped on, as the association gives it.
public struct NodeVerificationEvidence: Equatable, Sendable {
    /// How far the verification went.
    public enum Step: Sendable {
        /// The row is not activated: the node was not asked.
        case inactive
        /// The address, the AE title or the port of the node cannot be used.
        case node
        /// TLS could not be set up on this side: a certificate or a key that does not load.
        case secureSetup
        /// The association was asked for and not obtained.
        case association
        /// The association was obtained and the peer accepted no presentation context.
        case presentationContexts
        /// The C-ECHO was sent on the association.
        case echo
        /// The node answered the C-ECHO, and the release of the association failed.
        case release
    }

    public var step: Step
    /// The condition the step ended on, "mmmm:cccc text", empty when it gave none.
    public var condition: String
    /// Source and reason of an A-ASSOCIATE-RJ, (source << 8) | reason; 0 when the peer rejected nothing.
    public var rejection: Int
    /// What a TCP connection to the node's port gave when it was tried after
    /// the failure: 0 connected, an errno, -1 no answer in time, -2 the name
    /// did not resolve; nil when it was not tried.
    public var connectError: Int32?
    /// The status of the C-ECHO response, when the node sent one.
    public var status: UInt16?

    public init(step: Step, condition: String = "", rejection: Int = 0, connectError: Int32? = nil, status: UInt16? = nil) {
        self.step = step
        self.condition = condition
        self.rejection = rejection
        self.connectError = connectError
        self.status = status
    }
}

/// Why the verification of a node failed, as the row says it.
public enum NodeVerificationFailure: Equatable, Sendable, CaseIterable {
    case inactive
    case incompleteNode
    case nameNotResolved
    case connectionRefused
    case noRoute
    case connectionTimedOut
    case notPermitted
    case secureConnection
    case certificate
    case calledTitleNotRecognized
    case callingTitleNotRecognized
    case tooManyAssociations
    case rejected
    case verificationNotAccepted
    case noAnswer
    case connectionClosed
    case status
    case other

    /// The value a TCP connection attempt gives for a name that does not resolve.
    public static let nameNotResolvedCode: Int32 = -2

    /// The reason the evidence gives. What the peer said comes first (a
    /// status, a rejection, a failed TLS exchange, a timeout of the
    /// exchange), then what a TCP connection to its port found, then how far
    /// the verification went.
    public init(_ evidence: NodeVerificationEvidence) {
        let text = evidence.condition.lowercased()
        switch evidence.step {
        case .inactive: self = .inactive; return
        case .node: self = .incompleteNode; return
        // A file of this side that does not load is no judgement of the peer's certificate.
        case .secureSetup: self = .secureConnection; return
        case .association, .presentationContexts, .echo, .release: break
        }
        if let status = evidence.status, status != 0 { self = .status; return }
        if evidence.rejection != 0 {
            switch evidence.rejection {
            case 0x0107: self = .calledTitleNotRecognized
            case 0x0103: self = .callingTitleNotRecognized
            // The presentation service of the peer: temporary congestion, local limit exceeded.
            case 0x0301, 0x0302: self = .tooManyAssociations
            default: self = .rejected
            }
            return
        }
        if text.contains("certificate verify failed") { self = .certificate; return }
        if text.contains("secure transport layer") || text.contains("tls handshake") || text.contains("tls error") {
            self = .secureConnection
            return
        }
        if evidence.step == .presentationContexts { self = .verificationNotAccepted; return }
        // The timer of the association request (state 5, event 17 of the
        // upper layer), and the waits of a read in non-blocking mode.
        if (text.contains("0006:0303") && text.contains("state 5 event 17")) || text.contains("network read timeout")
            || text.contains("timeout in non-blocking mode") || text.contains("no data available") {
            self = .noAnswer
            return
        }
        if text.contains("association rejected") { self = .rejected; return }
        if evidence.step == .association, let code = evidence.connectError, code != 0 {
            switch code {
            case Self.nameNotResolvedCode: self = .nameNotResolved
            case ECONNREFUSED: self = .connectionRefused
            case EHOSTUNREACH, ENETUNREACH, EHOSTDOWN, ENETDOWN: self = .noRoute
            case -1, ETIMEDOUT: self = .connectionTimedOut
            case EACCES, EPERM: self = .notPermitted
            default: self = .other
            }
            return
        }
        if text.contains("peer aborted") || text.contains("network closed") || text.contains("connection closed")
            || text.contains("broken pipe") || text.contains("connection reset") {
            self = .connectionClosed
            return
        }
        self = .other
    }

    /// The sentence of the reason, as the key of the catalogs. `status` takes
    /// one argument, the status as text.
    public var textKey: String {
        switch self {
        case .inactive: return "Not verified: the node is not activated."
        case .incompleteNode: return "The node has no usable address, AE title or port."
        case .nameNotResolved: return "The address of the node could not be resolved."
        case .connectionRefused: return "Connection refused: nothing is listening on this port of the node."
        case .noRoute: return "There is no route to the address of the node."
        case .connectionTimedOut: return "No answer from the address of the node within the time allowed."
        case .notPermitted: return "The system did not let the application connect to the node. Check Local Network in Privacy & Security."
        case .secureConnection: return "The TLS connection with the node failed."
        case .certificate: return "The TLS certificate was not accepted."
        case .calledTitleNotRecognized: return "The node does not recognize the AE title entered for it."
        case .callingTitleNotRecognized: return "The node does not recognize the AE title of this application."
        case .tooManyAssociations: return "The node is busy and refused one more association."
        case .rejected: return "The node rejected the association."
        case .verificationNotAccepted: return "The node did not accept the verification service."
        case .noAnswer: return "The node did not answer before the timeout."
        case .connectionClosed: return "The node closed the connection."
        case .status: return "The node answered the verification with the status %@."
        case .other: return "The verification failed."
        }
    }

    /// The errors of a connection that the sentence names itself.
    private var namedConnectErrors: [Int32] {
        switch self {
        case .connectionRefused: return [ECONNREFUSED]
        case .noRoute: return [EHOSTUNREACH, ENETUNREACH, EHOSTDOWN, ENETDOWN]
        case .connectionTimedOut: return [ETIMEDOUT]
        case .notPermitted: return [EACCES, EPERM]
        default: return []
        }
    }

    /// What of `condition` is said under the sentence: its lines, as DCMTK
    /// words them, without those that end on the text the system has for an
    /// error and add nothing to the sentence. One is the error a connection
    /// that does not block leaves while it is being made: DCMTK reads it
    /// where the connection failed, and it says a connection in progress
    /// under a sentence that says how it ended. The others are the errors the
    /// sentence names, and a connection DCMTK gave up waiting for under the
    /// sentence of no answer in time: the same thing twice.
    public func detail(ofCondition condition: String) -> String {
        var endings = ([EINPROGRESS] + namedConnectErrors).map { String(cString: strerror($0)).lowercased() }
        if self == .connectionTimedOut { endings.append("timeout") }
        return condition.split(whereSeparator: \.isNewline).filter { line in
            let said = line.trimmingCharacters(in: .whitespaces).lowercased()
            return !endings.contains { said == $0 || said.hasSuffix(": " + $0) }
        }.joined(separator: "\n")
    }
}

/// The result of the verification of one node, for its row.
public struct NodeVerificationOutcome: Equatable, Sendable {
    public let state: NodeVerificationState
    /// Nil when the node answered.
    public let failure: NodeVerificationFailure?
    /// The argument of the sentence of the failure, when it takes one.
    public let argument: String?
    /// What the condition the verification stopped on adds to the sentence,
    /// as DCMTK words it: said after the sentence, as it is, for whoever
    /// reports the failure.
    public let detail: String

    /// The node answered the C-ECHO with success.
    public static let answered = NodeVerificationOutcome(state: .answered, failure: nil, argument: nil, detail: "")

    private init(state: NodeVerificationState, failure: NodeVerificationFailure?, argument: String?, detail: String) {
        self.state = state
        self.failure = failure
        self.argument = argument
        self.detail = detail
    }

    /// The outcome of a verification that stopped on `evidence`; nil evidence is an answer.
    public init(evidence: NodeVerificationEvidence?) {
        guard let evidence else { self = .answered; return }
        let failure = NodeVerificationFailure(evidence)
        let argument = failure == .status ? evidence.status.map { String(format: "0x%04X", Int($0)) } : nil
        self.init(state: .failed, failure: failure, argument: argument, detail: failure.detail(ofCondition: evidence.condition))
    }

    /// What the row says: `localized` gives the sentence of a key in the
    /// user's language. The sentence of the reason, then what the condition
    /// adds to it, on lines of its own, when there is something.
    public func text(localized: (String) -> String) -> String {
        guard let failure else { return state.textKey.map(localized) ?? "" }
        var sentence = localized(failure.textKey)
        if failure == .status { sentence = sentence.replacingOccurrences(of: "%@", with: argument ?? "") }
        return detail.isEmpty ? sentence : sentence + "\n" + detail
    }
}
