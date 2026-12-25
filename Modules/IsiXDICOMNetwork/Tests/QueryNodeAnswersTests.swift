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

/// The studies a repeated query shows when a node does not answer one cycle.
struct QueryNodeAnswersTests {
    private typealias Answers = QueryNodeAnswers<String>
    private let pacs = QueryNodeReference(address: "pacs:104", aeTitle: "PACS", name: "PACS")
    private let clinic = QueryNodeReference(address: "clinic:104", aeTitle: "CLINIC", name: "Clinic")
    private let first = Date(timeIntervalSinceReferenceDate: 1_000)
    private let second = Date(timeIntervalSinceReferenceDate: 2_000)

    private func reply(_ node: QueryNodeReference, _ studies: [String]?) -> Answers.Reply {
        Answers.Reply(node: node, studies: studies ?? [], answered: studies != nil)
    }

    @Test func aSilentNodeKeepsItsStudiesAndSaysSinceWhen() {
        var answers = Answers()
        let filters = QueryWindowFilters()
        #expect(answers.take([reply(pacs, ["a", "b"]), reply(clinic, ["c"])], to: filters, at: first) == [["a", "b"], ["c"]])
        #expect(answers.silent.isEmpty)
        #expect(answers.take([reply(pacs, nil), reply(clinic, ["d"])], to: filters, at: second) == [[], ["a", "b"], ["d"]])
        #expect(answers.silent == [Answers.Silent(name: "PACS", lastAnswer: first)])
        // The other falls silent too: each with its own time.
        #expect(answers.take([reply(pacs, nil), reply(clinic, nil)], to: filters, at: second).flatMap(\.self) == ["a", "b", "d"])
        #expect(answers.silent.map(\.lastAnswer) == [first, second])
        // Back again.
        #expect(answers.take([reply(pacs, ["e"]), reply(clinic, ["d"])], to: filters, at: second) == [["e"], ["d"]])
        #expect(answers.silent.isEmpty)
    }

    @Test func aNodeThatAnswersWithNothingOrIsNoLongerAskedLeavesTheList() {
        var answers = Answers()
        let filters = QueryWindowFilters()
        _ = answers.take([reply(pacs, ["a"]), reply(clinic, ["c"])], to: filters, at: first)
        #expect(answers.take([reply(pacs, [])], to: filters, at: second) == [[]])
        #expect(answers.take([reply(pacs, nil), reply(clinic, nil)], to: filters, at: second).flatMap(\.self).isEmpty)
        #expect(answers.silent == [Answers.Silent(name: "PACS", lastAnswer: second), Answers.Silent(name: "Clinic", lastAnswer: nil)])
    }

    @Test func aNodeWithMoreStudiesThanTheListTakesIsNamed() {
        var answers = Answers()
        let filters = QueryWindowFilters()
        _ = answers.take([.init(node: pacs, studies: ["a", "b"], answered: true, cutAt: 2), reply(clinic, ["c", "d"])], to: filters, at: first)
        #expect(answers.cut == [Answers.Cut(name: "PACS", limit: 2)])
        // Silent, its list is still the one that was cut.
        #expect(answers.take([reply(pacs, nil), reply(clinic, ["c"])], to: filters, at: second).flatMap(\.self) == ["a", "b", "c"])
        #expect(answers.cut == [Answers.Cut(name: "PACS", limit: 2)] && answers.silent.map(\.name) == ["PACS"])
        // It failed on a later day of its period, after one that was cut.
        _ = answers.take([.init(node: pacs, studies: ["a", "b"], answered: false, cutAt: 2)], to: filters, at: second)
        #expect(answers.cut == [Answers.Cut(name: "PACS", limit: 2)])
        _ = answers.take([reply(pacs, ["a", "b"])], to: filters, at: second)
        #expect(answers.cut.isEmpty)
    }

    @Test func whatAnsweredOtherFiltersIsNotKept() {
        var answers = Answers()
        var filters = QueryWindowFilters()
        filters.patientName = "doe"
        _ = answers.take([reply(pacs, ["doe 1"])], to: filters, at: first)
        // How often it is asked, and what is retrieved, are not the question.
        filters.refreshSetting = 5
        filters.nodeReferences = [pacs]
        #expect(answers.take([reply(pacs, nil)], to: filters, at: second).flatMap(\.self) == ["doe 1"])
        filters.patientName = "roe"
        #expect(answers.take([reply(pacs, nil)], to: filters, at: second).flatMap(\.self).isEmpty)
        #expect(answers.silent.map(\.lastAnswer) == [nil])
    }
}
