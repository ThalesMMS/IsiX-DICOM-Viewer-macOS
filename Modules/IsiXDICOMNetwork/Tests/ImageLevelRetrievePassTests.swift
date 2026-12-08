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

/// The requests of the IMAGE level of a retrieve, one for each series: which
/// are asked after one failed, and how the level is reported.
struct ImageLevelRetrievePassTests {
    private typealias Answer = ImageLevelRetrievePass.Answer

    /// Runs the worker's loop over the answers the series would get, as the
    /// caller does. Gives the series asked, in order, and the pass at the end.
    private func run(_ answers: [Answer], givenUpAfter: Int? = nil,
                     refusedInEveryFormAt: Int? = nil) -> (asked: [Int], pass: ImageLevelRetrievePass) {
        var pass = ImageLevelRetrievePass()
        var asked: [Int] = []
        for (series, answer) in answers.enumerated() {
            asked.append(series)
            pass.record(answer, retrieveGivenUp: givenUpAfter == series, refusedInEveryForm: refusedInEveryFormAt == series)
            if !pass.asksNext { break }
        }
        return (asked, pass)
    }

    @Test func everySeriesIsAskedWhenNoneFails() {
        let (asked, pass) = run([.delivered, .delivered, .delivered])
        #expect(asked == [0, 1, 2])
        #expect(!pass.failed)
        #expect(pass.asksNext)
    }

    @Test func aSeriesTheNodeAnsweredWithAFailureLeavesTheOthersAsked() {
        // Wherever the failing series stands in the order.
        for failing in 0..<4 {
            var answers = [Answer](repeating: .delivered, count: 4)
            answers[failing] = .failed
            let (asked, pass) = run(answers)
            #expect(asked == [0, 1, 2, 3])
            #expect(pass.failed)
        }
        // A node that fails each request it answers is asked each: none says anything of the next.
        let (asked, pass) = run([.failed, .failed, .failed])
        #expect(asked == [0, 1, 2])
        #expect(pass.failed)
    }

    @Test func aRequestNoAssociationCarriedStopsThePass() {
        let (asked, pass) = run([.delivered, .notCarried, .delivered, .delivered])
        #expect(asked == [0, 1])
        #expect(pass.failed)
        #expect(!pass.asksNext)
        // From the first request too: the following would each wait for the same answer.
        #expect(run([.notCarried, .delivered]).asked == [0])
        // And the retrieve learns that the node left a request without an answer.
        #expect(pass.unanswered)
    }

    @Test func onlyARequestWithoutAnAnswerMarksThePassUnanswered() {
        #expect(!run([.delivered, .failed, .delivered]).pass.unanswered)
        #expect(!run([.delivered, .delivered], givenUpAfter: 0).pass.unanswered)
        #expect(!run([.failed, .delivered], refusedInEveryFormAt: 0).pass.unanswered)
        #expect(run([.failed, .notCarried, .delivered]).pass.unanswered)
    }

    @Test func theLevelIsReportedFailedOnceWhateverFollowedTheFailure() {
        var pass = ImageLevelRetrievePass()
        pass.record(.failed)
        #expect(pass.failed && pass.asksNext)
        pass.record(.delivered)
        pass.record(.delivered)
        // What arrived afterwards does not undo the failure: the retrieve still judges the level.
        #expect(pass.failed)
        #expect(pass.asksNext)
    }

    @Test func aRetrieveGivenUpAsksNothingElse() {
        let (asked, pass) = run([.delivered, .delivered, .delivered], givenUpAfter: 0)
        #expect(asked == [0])
        // A cancellation is no failure of the level by itself.
        #expect(!pass.failed)
        #expect(run([.failed, .delivered], givenUpAfter: 0).asked == [0])
    }

    @Test func aNodeThatRefusedEveryFormIsAskedNothingElse() {
        // The refusal is an answer of the node, and yet of all the requests.
        let (asked, pass) = run([.delivered, .failed, .delivered], refusedInEveryFormAt: 1)
        #expect(asked == [0, 1])
        #expect(pass.failed)
    }

    @Test func theAnswerIsReadFromWhatTheRequestReturnedAndWhatWasRecorded() {
        #expect(Answer(succeeded: true, answered: true) == .delivered)
        // A request that is repaired otherwise ends well without an answer of its own.
        #expect(Answer(succeeded: true, answered: false) == .delivered)
        #expect(Answer(succeeded: false, answered: true) == .failed)
        #expect(Answer(succeeded: false, answered: false) == .notCarried)
    }

    @Test func theInventoryCountsTheRequestsThePeerAnswered() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("isix-image-level-pass-\(UUID().uuidString)", isDirectory: true).path
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let inventory = RetrieveInventoryStore().begin(
            study: "1.1", series: "", endpoint: "PACS@localhost:104", database: folder,
            instances: [RetrieveListedInstance(sopInstanceUID: "1.2.1", seriesInstanceUID: "1.3")], confirmed: true)
        #expect(inventory.answeredOperationCount == 0)
        // An answer that refuses the request is an answer.
        inventory.record(operation: "C-GET", status: 0xc000, completed: 0, failed: 1, warnings: 0, remaining: 0)
        #expect(inventory.answeredOperationCount == 1)
        inventory.record(operation: "C-GET", status: 0, completed: 1, failed: 0, warnings: 0, remaining: 0)
        #expect(inventory.answeredOperationCount == 2)
        inventory.finish()
    }
}
