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
import Synchronization
import Testing
@testable import IsiXMail

/// The notices of the portal that did not leave, with a delivery that fails a
/// number of times for an account and then accepts.
@Suite struct PortalNoticeOutboxTests {
    private final class Delivery {
        var failures: [String: [PortalMailFailure]]
        var accepted: [String] = []
        var attempts = 0

        init(_ failures: [String: [PortalMailFailure]]) { self.failures = failures }

        func send(_ notice: PortalNotice, from outbox: PortalNoticeOutbox) -> Bool {
            outbox.begin(notice)
            attempts += 1
            var failure: PortalMailFailure?
            if var waiting = failures[notice.account], !waiting.isEmpty {
                failure = waiting.removeFirst()
                failures[notice.account] = waiting
            } else {
                accepted.append(notice.account)
            }
            return outbox.end(notice, failure: failure)
        }

        func pass(at date: Date, _ outbox: PortalNoticeOutbox) {
            for notice in outbox.due(at: date) { _ = send(notice, from: outbox) }
        }
    }

    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let busy = PortalMailFailure.smtp(.unexpectedReply(status: .mail, code: 451))

    private func file() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("notices-\(UUID().uuidString).json")
    }

    private func notice(_ account: String, _ studies: [String] = ["1.2", "1.1"], at date: Date? = nil) -> PortalNotice {
        PortalNotice(account: account, studies: studies, firstAttempt: date ?? start, listing: "browse=newAddedStudies")
    }

    @Test func aNoticeIsSentAgainUntilItIsAcceptedAndOnlyToWhoLacksIt() {
        let outbox = PortalNoticeOutbox(file: nil)
        let delivery = Delivery(["ana": [.connection("Connection refused"), busy]])
        #expect(delivery.send(notice("ana"), from: outbox))
        #expect(!delivery.send(notice("rui"), from: outbox))
        #expect(delivery.accepted == ["rui"])
        delivery.pass(at: start + 60, outbox)
        #expect(delivery.accepted == ["rui"] && delivery.attempts == 3)
        delivery.pass(at: start + 120, outbox)
        #expect(delivery.accepted == ["rui", "ana"])
        delivery.pass(at: start + 180, outbox)
        #expect(delivery.accepted == ["rui", "ana"] && delivery.attempts == 4)
    }

    @Test func oneNoticePerAccountAndSetOfStudies() {
        let outbox = PortalNoticeOutbox(file: nil)
        let delivery = Delivery(["ana": Array(repeating: .connection(nil), count: 3)])
        _ = delivery.send(notice("ana", ["1.1", "1.2"]), from: outbox)
        _ = delivery.send(notice("ana", ["1.2", "1.1", "1.1"]), from: outbox)
        _ = delivery.send(notice("ana", ["1.3"], at: start - 1), from: outbox)
        #expect(outbox.due(at: start).map(\.studies) == [["1.3"], ["1.1", "1.2"]])
        // One still on its way is not sent by the next pass.
        outbox.begin(notice("ana", ["1.3"]))
        #expect(outbox.due(at: start).map(\.studies) == [["1.1", "1.2"]])
        #expect(outbox.end(notice("ana", ["1.3"]), failure: nil) == false)
        // Without an identity there is nothing to look for later.
        #expect(!Delivery(["ana": [.connection(nil)]]).send(notice("ana", []), from: outbox))
    }

    @Test func noticesOutliveTheApplicationAndExpire() throws {
        let file = file()
        defer { try? FileManager.default.removeItem(at: file) }
        let delivery = Delivery(["ana": [busy]])
        let sent = PortalNotice(account: "ana", studies: ["1.1"], firstAttempt: start, listing: nil, text: "Please look", sender: "rui")
        #expect(delivery.send(sent, from: PortalNoticeOutbox(file: file)))
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(PortalNoticeOutbox(file: file).due(at: start + PortalNoticeOutbox.ageLimit - 1) == [sent])
        // One that was on its way when the application quit.
        PortalNoticeOutbox(file: file).begin(notice("rui"))
        #expect(PortalNoticeOutbox(file: file).due(at: start + 60).map(\.account).sorted() == ["ana", "rui"])
        #expect(PortalNoticeOutbox(file: file).due(at: start + PortalNoticeOutbox.ageLimit).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(PortalNoticeOutbox(file: file).due(at: start).isEmpty)
        // A damaged file is no notice, and is replaced by the next.
        try Data("{".utf8).write(to: file)
        let outbox = PortalNoticeOutbox(file: file)
        #expect(outbox.due(at: start).isEmpty)
        outbox.begin(notice("ana"))
        #expect(PortalNoticeOutbox(file: file).due(at: start) == [notice("ana")])
    }

    @Test func aRefusalForGoodIsNotSentAgain() {
        let final: [PortalMailFailure] = [.smtp(.serverError(code: 550, message: "no such user")), .smtp(.serverError(code: 535, message: nil)),
                                          .smtp(.invalidAddress), .smtp(.emptyDestination), .smtp(.emptySender), .noServer, .noPassword]
        for failure in final {
            let outbox = PortalNoticeOutbox(file: nil)
            #expect(!Delivery(["ana": [failure]]).send(notice("ana"), from: outbox), "\(failure)")
            #expect(outbox.due(at: start).isEmpty, "\(failure)")
        }
        for failure in [busy, .connection(nil), .smtp(.stalledWithoutTLS), .mailApplication] {
            #expect(!failure.isFinal, "\(failure)")
        }
    }

    @Test func theLogTellsANoticeSentFromOneThatFailed() {
        func line(_ route: PortalMailRoute, _ failure: PortalMailFailure?, _ isKept: Bool) -> String {
            PortalMailReport(date: start, recipients: "a@example.test", route: route, failure: failure).noticeLogMessage(isKept: isKept)
        }
        let server = PortalMailRoute.server(PortalMailServer(host: "smtp.example.test"))
        #expect(line(server, nil, false) == "notification email sent")
        #expect(line(.mailApplication, nil, false) == "notification email handed to the Mail application")
        #expect(line(server, .connection("Connection refused"), true) == "notification email not sent: Connection refused; it will be sent again")
        #expect(line(server, .smtp(.invalidAddress), false) == "notification email not sent: Invalid sender email address")
    }
}
