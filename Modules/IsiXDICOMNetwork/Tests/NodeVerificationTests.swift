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

struct NodeVerificationTests {
    typealias Evidence = NodeVerificationEvidence
    typealias Failure = NodeVerificationFailure

    // MARK: The row

    @Test func aRowKeepsTheNumbersTheTablesAlreadyRead() {
        #expect(NodeVerificationState.rowKey == "test")
        #expect(NodeVerificationState.answered.rawValue == 0)
        #expect(NodeVerificationState.failed.rawValue == -1)
        #expect(NodeVerificationState.unreachable.rawValue == -2)
        // Verifying is none of the numbers a result has.
        #expect(NodeVerificationState.verifying.rawValue == 1)
    }

    @Test func aRowIsNotDrawnAsAnsweredWhileItIsVerified() {
        #expect(NodeVerificationState.verifying.tint == .pending)
        #expect(NodeVerificationState.answered.tint == .plain)
        #expect(NodeVerificationState.verifying.tint != NodeVerificationState.answered.tint)
        #expect(NodeVerificationState.failed.tint == .warning)
        #expect(NodeVerificationState.unreachable.tint == .error)
    }

    @Test func aRowWithNoStateTakesThePlainColourNotTheOneOfTheRowBefore() {
        #expect(NodeVerificationState.tint(ofRowValue: nil) == .plain)
        #expect(NodeVerificationState.tint(ofRowValue: 7) == .plain)
        #expect(NodeVerificationState.tint(ofRowValue: 1) == .pending)
        #expect(NodeVerificationState.tint(ofRowValue: -1) == .warning)
        #expect(NodeVerificationState.tint(ofRowValue: -2) == .error)
    }

    @Test func onlyTheStatesWithoutAReasonHaveASentenceOfTheirOwn() {
        #expect(NodeVerificationState.verifying.textKey == "Verifying…")
        #expect(NodeVerificationState.answered.textKey == "The node answered the verification.")
        #expect(NodeVerificationState.failed.textKey == nil)
        #expect(NodeVerificationState.unreachable.textKey == nil)
    }

    // MARK: The reason

    @Test func aNodeThatIsNotAskedSaysSo() {
        #expect(Failure(Evidence(step: .inactive)) == .inactive)
        #expect(Failure(Evidence(step: .node)) == .incompleteNode)
        // Whatever else the evidence holds.
        #expect(Failure(Evidence(step: .inactive, rejection: 0x0107, connectError: ECONNREFUSED)) == .inactive)
    }

    @Test func aRejectionSaysWhichTitleThePeerDoesNotKnow() {
        let rejected = "0006:0301 DUL Association Rejected"
        #expect(Failure(Evidence(step: .association, condition: rejected, rejection: 0x0107)) == .calledTitleNotRecognized)
        #expect(Failure(Evidence(step: .association, condition: rejected, rejection: 0x0103)) == .callingTitleNotRecognized)
        #expect(Failure(Evidence(step: .association, condition: rejected, rejection: 0x0301)) == .tooManyAssociations)
        #expect(Failure(Evidence(step: .association, condition: rejected, rejection: 0x0302)) == .tooManyAssociations)
        #expect(Failure(Evidence(step: .association, condition: rejected, rejection: 0x0101)) == .rejected)
        #expect(Failure(Evidence(step: .association, condition: rejected, rejection: 0x0202)) == .rejected)
        // A rejection whose source and reason did not arrive is still one.
        #expect(Failure(Evidence(step: .association, condition: rejected)) == .rejected)
        // The peer answered: what a later TCP connection finds does not replace it.
        #expect(Failure(Evidence(step: .association, condition: rejected, rejection: 0x0107, connectError: ECONNREFUSED))
                == .calledTitleNotRecognized)
    }

    @Test func aConnectionThatWasNotMadeSaysWhatTheSocketFound() {
        let failed = "0006:031b Failed to establish association"
        #expect(Failure(Evidence(step: .association, condition: failed, connectError: ECONNREFUSED)) == .connectionRefused)
        #expect(Failure(Evidence(step: .association, condition: failed, connectError: EHOSTUNREACH)) == .noRoute)
        #expect(Failure(Evidence(step: .association, condition: failed, connectError: ENETUNREACH)) == .noRoute)
        #expect(Failure(Evidence(step: .association, condition: failed, connectError: ETIMEDOUT)) == .connectionTimedOut)
        #expect(Failure(Evidence(step: .association, condition: failed, connectError: -1)) == .connectionTimedOut)
        #expect(Failure(Evidence(step: .association, condition: failed, connectError: EPERM)) == .notPermitted)
        #expect(Failure(Evidence(step: .association, condition: failed, connectError: EACCES)) == .notPermitted)
        #expect(Failure(Evidence(step: .association, condition: failed, connectError: Failure.nameNotResolvedCode)) == .nameNotResolved)
        // The port takes a connection, and nothing says why the association failed.
        #expect(Failure(Evidence(step: .association, condition: failed, connectError: 0)) == .other)
        #expect(Failure(Evidence(step: .association, condition: failed)) == .other)
    }

    @Test func theSecureConnectionAndItsCertificateAreToldApart() {
        #expect(Failure(Evidence(step: .association, condition: "0006:031e DUL secure transport layer: certificate verify failed"))
                == .certificate)
        #expect(Failure(Evidence(step: .association, condition: "0006:031e DUL secure transport layer: handshake failure"))
                == .secureConnection)
        #expect(Failure(Evidence(step: .association, condition: "0006:031e TLS handshake failed")) == .secureConnection)
        // A file of this side that does not load judges no certificate of the peer.
        #expect(Failure(Evidence(step: .secureSetup, condition: "Unable to load certificate from /tmp/c.pem")) == .secureConnection)
    }

    @Test func aPeerThatDoesNotAnswerInTimeIsATimeout() {
        #expect(Failure(Evidence(step: .association,
                                 condition: "0006:0303 DUL Finite State Machine Error: No action defined, state 5 event 17")) == .noAnswer)
        #expect(Failure(Evidence(step: .echo, condition: "0006:020d DIMSE No data available (timeout in non-blocking mode)")) == .noAnswer)
        #expect(Failure(Evidence(step: .echo, condition: "0006:0317 DUL network read timeout")) == .noAnswer)
        // The peer was reached: the timeout is its own, whatever the socket says.
        #expect(Failure(Evidence(step: .association, condition: "0006:0317 DUL network read timeout", connectError: 0)) == .noAnswer)
    }

    @Test func aPeerThatAcceptsNoContextDoesNotOfferVerification() {
        #expect(Failure(Evidence(step: .presentationContexts)) == .verificationNotAccepted)
    }

    @Test func anEchoThatEndsOnAStatusOrAClosedConnectionSaysIt() {
        #expect(Failure(Evidence(step: .echo, status: 0x0110)) == .status)
        #expect(Failure(Evidence(step: .echo, condition: "0006:0310 DUL Peer aborted Association (or never connected)")) == .connectionClosed)
        #expect(Failure(Evidence(step: .association, condition: "0006:0316 DUL network closed", connectError: 0)) == .connectionClosed)
        #expect(Failure(Evidence(step: .release, condition: "0006:0316 DUL network closed")) == .connectionClosed)
        #expect(Failure(Evidence(step: .echo, condition: "0006:0208 DIMSE Unexpected Response")) == .other)
    }

    @Test func everyReasonHasASentenceOfItsOwn() {
        let keys = Failure.allCases.map(\.textKey)
        #expect(Set(keys).count == keys.count)
        #expect(keys.allSatisfy { !$0.isEmpty && $0.hasSuffix(".") })
        // Only the status takes an argument.
        #expect(Failure.allCases.filter { $0.textKey.contains("%") } == [.status])
        #expect(Failure.status.textKey.components(separatedBy: "%@").count == 2)
    }

    // MARK: The outcome

    @Test func anAnswerIsAnOutcomeWithoutAReason() {
        let outcome = NodeVerificationOutcome(evidence: nil)
        #expect(outcome == .answered)
        #expect(outcome.state == .answered)
        #expect(outcome.failure == nil)
        #expect(outcome.text { "[" + $0 + "]" } == "[The node answered the verification.]")
    }

    @Test func aFailureSaysItsSentenceAndThenTheCondition() {
        let outcome = NodeVerificationOutcome(evidence: Evidence(step: .association, condition: "0006:0301 DUL Association Rejected",
                                                                 rejection: 0x0107))
        #expect(outcome.state == .failed)
        #expect(outcome.failure == .calledTitleNotRecognized)
        #expect(outcome.text { $0.uppercased() }
                == "THE NODE DOES NOT RECOGNIZE THE AE TITLE ENTERED FOR IT.\n0006:0301 DUL Association Rejected")
        // Without a condition, the sentence alone.
        #expect(NodeVerificationOutcome(evidence: Evidence(step: .inactive)).text { $0 } == "Not verified: the node is not activated.")
    }

    @Test func theErrorOfAConnectionInProgressIsNotSaidUnderTheSentence() {
        // What DCMTK reads where a connection that does not block failed.
        let inProgress = "0006:031c TCP Initialization Error: Operation now in progress"
        let refused = NodeVerificationOutcome(evidence: Evidence(step: .association, condition: inProgress, connectError: ECONNREFUSED))
        #expect(refused.failure == .connectionRefused)
        #expect(refused.detail == "")
        #expect(refused.text { $0 } == "Connection refused: nothing is listening on this port of the node.")
        // Whatever the sentence: it is the end of no connection.
        for failure in Failure.allCases {
            #expect(failure.detail(ofCondition: inProgress) == "")
            #expect(failure.detail(ofCondition: "Operation now in progress") == "")
        }
        // The other lines of the condition stay, as they are and in their order.
        let chain = "0006:031b Failed to establish association\n0006:0317 Peer aborted Association (or never connected)\n" + inProgress
        #expect(Failure.connectionRefused.detail(ofCondition: chain)
                == "0006:031b Failed to establish association\n0006:0317 Peer aborted Association (or never connected)")
        #expect(NodeVerificationOutcome(evidence: Evidence(step: .association, condition: chain, connectError: -1)).text { _ in "No answer." }
                == "No answer.\n0006:031b Failed to establish association\n0006:0317 Peer aborted Association (or never connected)")
    }

    @Test func aLineThatRepeatsTheSentenceIsNotSaidUnderIt() {
        let prefix = "0006:031c TCP Initialization Error: "
        #expect(Failure.connectionRefused.detail(ofCondition: prefix + "Connection refused") == "")
        #expect(Failure.noRoute.detail(ofCondition: prefix + "No route to host") == "")
        #expect(Failure.noRoute.detail(ofCondition: prefix + "Network is unreachable") == "")
        #expect(Failure.connectionTimedOut.detail(ofCondition: prefix + "Operation timed out") == "")
        #expect(Failure.connectionTimedOut.detail(ofCondition: prefix + "Timeout") == "")
        #expect(Failure.notPermitted.detail(ofCondition: prefix + "Operation not permitted") == "")
        #expect(Failure.notPermitted.detail(ofCondition: prefix + "Permission denied") == "")
        // An error the sentence does not name is said: it is what DCMTK found.
        #expect(Failure.connectionRefused.detail(ofCondition: prefix + "No route to host") == prefix + "No route to host")
        #expect(Failure.noRoute.detail(ofCondition: prefix + "Connection refused") == prefix + "Connection refused")
        #expect(Failure.other.detail(ofCondition: prefix + "Connection refused") == prefix + "Connection refused")
        // A timeout of the exchange with a peer that was reached is not the one of the connection.
        let read = "0006:0317 DUL network read timeout"
        #expect(Failure.noAnswer.detail(ofCondition: read) == read)
        #expect(Failure.connectionTimedOut.detail(ofCondition: read) == read)
    }

    @Test func aConditionThatSaysMoreThanTheSentenceIsSaidAsItIs() {
        for condition in ["0006:0301 DUL Association Rejected", "0006:031e DUL secure transport layer: certificate verify failed",
                          "0006:0208 DIMSE Unexpected Response", "Unable to load certificate from /tmp/c.pem", ""] {
            for failure in Failure.allCases { #expect(failure.detail(ofCondition: condition) == condition) }
        }
    }

    @Test func aStoredListOfNodesLosesWhatItHeldOfAVerification() throws {
        let clean: [String: Any] = ["AETitle": "PACS", "Address": "127.0.0.1", "Port": 11112]
        var verified = clean
        verified[NodeVerificationState.rowKey] = -1
        verified[NodeVerificationState.reasonRowKey] = "The verification failed."
        var marked = clean
        marked["test"] = 0

        let cleaned = try #require(NodeVerificationState.removingStoredResults(from: [clean, verified, marked, "not a node"]))
        #expect(cleaned.count == 4)
        for entry in cleaned.prefix(3) {
            let node = try #require(entry as? [String: Any])
            #expect(Set(node.keys) == ["AETitle", "Address", "Port"])
            #expect(node["AETitle"] as? String == "PACS")
            #expect(node["Port"] as? Int == 11112)
        }
        #expect(cleaned[3] as? String == "not a node")
        #expect(Set(NodeVerificationState.rowKeys) == ["test", "testReason"])
    }

    @Test func aListThatHoldsNothingOfAVerificationIsNotWrittenAgain() {
        #expect(NodeVerificationState.removingStoredResults(from: [["AETitle": "PACS"], ["AETitle": "OTHER", "Activated": true]]) == nil)
        #expect(NodeVerificationState.removingStoredResults(from: []) == nil)
    }

    @Test func aVerificationIsRunningWhileARowWaitsForItsAnswer() {
        #expect(NodeVerificationState.isVerifying([.answered, .verifying, nil]))
        #expect(!NodeVerificationState.isVerifying([.answered, .failed, .unreachable, nil]))
        #expect(!NodeVerificationState.isVerifying([]))
    }

    @Test func aVerificationThatCouldNotBeMadeIsAFailureWithAReason() {
        // What stands for a verification before its answer, and for one that
        // raised or had nothing to ask with: never an answer.
        let outcome = NodeVerificationOutcome(evidence: Evidence(step: .association))
        #expect(outcome.state == .failed)
        #expect(outcome.failure == .other)
        #expect(outcome.text { $0 } == "The verification failed.")
    }

    @Test func theStatusIsWrittenInTheSentenceInTheUsersLanguage() {
        let outcome = NodeVerificationOutcome(evidence: Evidence(step: .echo, status: 0x0110))
        #expect(outcome.failure == .status)
        #expect(outcome.argument == "0x0110")
        #expect(outcome.text { _ in "Le nœud a répondu avec l’état %@." } == "Le nœud a répondu avec l’état 0x0110.")
    }
}
