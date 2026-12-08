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

struct GetStorageRolesTests {
    private let node = GetStorageRoleNode(host: "pacs.example.org", port: 104, calledAETitle: "ARCHIVE")

    /// Runs one C-GET against a node that accepts the Storage contexts only in
    /// `accepting`, as the caller does: one association per form, each answer
    /// recorded. Gives the forms asked, in order, and whether one was accepted.
    private func retrieve(from node: GetStorageRoleNode, accepting: Set<GetStorageRoles>,
                          memory: GetStorageRoleMemory) -> (asked: [GetStorageRoles], arrived: Bool) {
        var attempts = memory.attempts(for: node)
        var asked: [GetStorageRoles] = []
        while true {
            asked.append(attempts.current)
            let negotiation = GetStorageNegotiation(associated: true, serviceAccepted: true,
                                                    acceptedStorageContexts: accepting.contains(attempts.current) ? 49 : 0)
            memory.record(negotiation, proposing: attempts.current, to: node)
            if !attempts.advance(after: negotiation) { return (asked, negotiation == .storageAccepted) }
        }
    }

    // MARK: The forms

    @Test func theStandardFormComesFirstThenBothRolesThenNone() {
        #expect(GetStorageRoles.standardOrder == [.storageSCP, .bothRoles, .unstated])
        #expect(Set(GetStorageRoles.standardOrder) == Set(GetStorageRoles.allCases))
        #expect(GetStorageRoleAttempts().order == GetStorageRoles.standardOrder)
        #expect(GetStorageRoleAttempts().current == .storageSCP)
    }

    @Test func theRawValuesAreTheAdaptersCodes() {
        #expect(GetStorageRoles.storageSCP.rawValue == 0)
        #expect(GetStorageRoles.bothRoles.rawValue == 1)
        #expect(GetStorageRoles.unstated.rawValue == 2)
    }

    @Test func eachFormHasItsOwnNameInTheLog() {
        #expect(Set(GetStorageRoles.allCases.map(\.logName)).count == 3)
    }

    @Test func theFailureNamesTheThreeForms() {
        let reason = GetStorageRoles.refusedInEveryFormReason
        for name in GetStorageRoles.allCases.map(\.logName) { #expect(reason.contains(name)) }
        #expect(reason.contains("Storage presentation context"))
        #expect(reason.contains("C-GET"))
    }

    // MARK: What the node answered

    @Test func anAssociationThatDidNotComeIsNotAMatterOfRoles() {
        #expect(GetStorageNegotiation(associated: false, serviceAccepted: false, acceptedStorageContexts: 0) == .notAssociated)
        // Whatever else is said of it.
        #expect(GetStorageNegotiation(associated: false, serviceAccepted: true, acceptedStorageContexts: 3) == .notAssociated)
    }

    @Test func aRefusedServiceIsNotAMatterOfRoles() {
        #expect(GetStorageNegotiation(associated: true, serviceAccepted: false, acceptedStorageContexts: 0) == .serviceRefused)
        #expect(GetStorageNegotiation(associated: true, serviceAccepted: false, acceptedStorageContexts: 5) == .serviceRefused)
    }

    @Test func noStorageContextIsARefusalAndOneIsEnough() {
        #expect(GetStorageNegotiation(associated: true, serviceAccepted: true, acceptedStorageContexts: 0) == .storageRefused)
        #expect(GetStorageNegotiation(associated: true, serviceAccepted: true, acceptedStorageContexts: 1) == .storageAccepted)
        #expect(GetStorageNegotiation(associated: true, serviceAccepted: true, acceptedStorageContexts: 49) == .storageAccepted)
    }

    // MARK: When the next form is tried

    @Test func theNextFormFollowsOnlyARefusalOfEveryStorageContext() {
        for negotiation in [GetStorageNegotiation.notAssociated, .serviceRefused, .storageAccepted] {
            var attempts = GetStorageRoleAttempts()
            let another = attempts.advance(after: negotiation)
            #expect(!another)
            #expect(attempts.current == .storageSCP)
        }
        var attempts = GetStorageRoleAttempts()
        let another = attempts.advance(after: .storageRefused)
        #expect(another)
        #expect(attempts.current == .bothRoles)
    }

    @Test func theFormsEndAfterTheThird() {
        var attempts = GetStorageRoleAttempts()
        #expect(attempts.anotherFollows)
        let second = attempts.advance(after: .storageRefused)
        #expect(second && attempts.anotherFollows)
        let third = attempts.advance(after: .storageRefused)
        #expect(third)
        #expect(attempts.current == .unstated)
        #expect(!attempts.anotherFollows)
        let fourth = attempts.advance(after: .storageRefused)
        #expect(!fourth)
        #expect(attempts.current == .unstated)
    }

    @Test func aRememberedFormComesFirstAndTheStandardOrderFollows() {
        #expect(GetStorageRoleAttempts(remembered: .unstated).order == [.unstated, .storageSCP, .bothRoles])
        #expect(GetStorageRoleAttempts(remembered: .bothRoles).order == [.bothRoles, .storageSCP, .unstated])
        #expect(GetStorageRoleAttempts(remembered: .storageSCP).order == GetStorageRoles.standardOrder)
    }

    // MARK: A whole C-GET

    @Test func aConformingNodeIsAskedOnce() {
        let memory = GetStorageRoleMemory()
        let first = retrieve(from: node, accepting: [.storageSCP, .bothRoles, .unstated], memory: memory)
        #expect(first.asked == [.storageSCP])
        #expect(first.arrived)
        #expect(retrieve(from: node, accepting: [.storageSCP], memory: memory).asked == [.storageSCP])
    }

    @Test func aNodeThatRefusesTheSCPRoleIsAskedWithBothRolesAndRemembered() {
        let memory = GetStorageRoleMemory()
        let first = retrieve(from: node, accepting: [.bothRoles, .unstated], memory: memory)
        #expect(first.asked == [.storageSCP, .bothRoles])
        #expect(first.arrived)
        #expect(memory.roles(for: node) == .bothRoles)
        // The next C-GET starts with what worked: no refused association.
        #expect(retrieve(from: node, accepting: [.bothRoles, .unstated], memory: memory).asked == [.bothRoles])
    }

    @Test func aNodeThatAcceptsOnlyNoRoleSelectionIsReachedByTheThirdForm() {
        let memory = GetStorageRoleMemory()
        let first = retrieve(from: node, accepting: [.unstated], memory: memory)
        #expect(first.asked == [.storageSCP, .bothRoles, .unstated])
        #expect(first.arrived)
        #expect(retrieve(from: node, accepting: [.unstated], memory: memory).asked == [.unstated])
    }

    @Test func aNodeThatRefusesEveryFormIsAskedThreeTimesAndNothingIsRemembered() {
        let memory = GetStorageRoleMemory()
        let first = retrieve(from: node, accepting: [], memory: memory)
        #expect(first.asked == [.storageSCP, .bothRoles, .unstated])
        #expect(!first.arrived)
        #expect(memory.roles(for: node) == nil)
        #expect(retrieve(from: node, accepting: [], memory: memory).asked == [.storageSCP, .bothRoles, .unstated])
    }

    @Test func aRememberedFormThatStopsWorkingGivesWayToTheStandardOrder() {
        let memory = GetStorageRoleMemory()
        _ = retrieve(from: node, accepting: [.unstated], memory: memory)
        #expect(memory.roles(for: node) == .unstated)
        // The node was replaced by one that follows the standard and refuses the rest.
        let after = retrieve(from: node, accepting: [.storageSCP], memory: memory)
        #expect(after.asked == [.unstated, .storageSCP])
        #expect(after.arrived)
        #expect(memory.roles(for: node) == .storageSCP)
        #expect(retrieve(from: node, accepting: [.storageSCP], memory: memory).asked == [.storageSCP])
    }

    @Test func aRememberedFormRefusedWithTheOthersIsForgotten() {
        let memory = GetStorageRoleMemory()
        _ = retrieve(from: node, accepting: [.bothRoles], memory: memory)
        let after = retrieve(from: node, accepting: [], memory: memory)
        #expect(after.asked == [.bothRoles, .storageSCP, .unstated])
        #expect(memory.roles(for: node) == nil)
    }

    // MARK: The C-GETs of one retrieve

    /// Runs the C-GETs a retrieve asks one after the other (the STUDY level,
    /// then again for what is missing) against a node that answers every
    /// association with `answer`, as the caller does. Gives the number of
    /// associations asked for.
    private func associations(ofRetrieveWith gets: Int, answered answer: GetStorageNegotiation, refusal: GetRetrieveRefusal) -> Int {
        var asked = 0
        for _ in 0..<gets where refusal.asksAgain {
            var attempts = GetStorageRoleAttempts()
            while true {
                asked += 1
                refusal.record(answer, endOf: attempts)
                if !attempts.advance(after: answer) { break }
            }
        }
        return asked
    }

    @Test func onlyTheRefusalOfTheLastFormIsARefusalOfEveryForm() {
        var attempts = GetStorageRoleAttempts()
        #expect(!attempts.refusedInEveryForm(after: .storageRefused))
        _ = attempts.advance(after: .storageRefused)
        #expect(!attempts.refusedInEveryForm(after: .storageRefused))
        _ = attempts.advance(after: .storageRefused)
        #expect(!attempts.anotherFollows)
        #expect(attempts.refusedInEveryForm(after: .storageRefused))
        // What the last form was answered otherwise is not of the forms.
        #expect(!attempts.refusedInEveryForm(after: .storageAccepted))
        #expect(!attempts.refusedInEveryForm(after: .notAssociated))
        #expect(!attempts.refusedInEveryForm(after: .serviceRefused))
    }

    @Test func aNodeThatRefusesEveryFormIsAskedByOneCGETOfTheRetrieve() {
        let refusal = GetRetrieveRefusal()
        #expect(refusal.asksAgain)
        #expect(associations(ofRetrieveWith: 3, answered: .storageRefused, refusal: refusal) == 3)
        #expect(refusal.refusedInEveryForm)
        #expect(!refusal.asksAgain)
        // Another retrieve asks again: the node may have been set up otherwise.
        #expect(associations(ofRetrieveWith: 3, answered: .storageRefused, refusal: GetRetrieveRefusal()) == 3)
    }

    @Test func anyOtherFailureIsAskedAgainAsBefore() {
        for answer in [GetStorageNegotiation.notAssociated, .serviceRefused, .storageAccepted] {
            let refusal = GetRetrieveRefusal()
            #expect(associations(ofRetrieveWith: 3, answered: answer, refusal: refusal) == 3)
            #expect(!refusal.refusedInEveryForm)
            #expect(refusal.asksAgain)
            #expect(refusal.tellsIncompleteRetrieve)
        }
        // A form refused with others left is no refusal of every form.
        let refusal = GetRetrieveRefusal()
        var attempts = GetStorageRoleAttempts()
        refusal.record(.storageRefused, endOf: attempts)
        _ = attempts.advance(after: .storageRefused)
        refusal.record(.storageRefused, endOf: attempts)
        #expect(refusal.asksAgain)
    }

    @Test func theRefusalOfEveryFormIsToldInOneNotice() {
        let refusal = GetRetrieveRefusal()
        #expect(refusal.tellsIncompleteRetrieve)
        _ = associations(ofRetrieveWith: 1, answered: .storageRefused, refusal: refusal)
        // Refused and not told (no notices asked for, or given up): the retrieve still says how it ended.
        #expect(refusal.tellsIncompleteRetrieve)
        refusal.markTold()
        #expect(!refusal.tellsIncompleteRetrieve)
        // Nothing was refused in every form: nothing was told of it.
        let other = GetRetrieveRefusal()
        other.markTold()
        #expect(other.tellsIncompleteRetrieve)
    }

    // MARK: The memory

    @Test func aFailureThatIsNotOfTheRolesLeavesTheMemoryAsItWas() {
        let memory = GetStorageRoleMemory()
        memory.record(.storageAccepted, proposing: .unstated, to: node)
        memory.record(.notAssociated, proposing: .unstated, to: node)
        memory.record(.serviceRefused, proposing: .unstated, to: node)
        #expect(memory.roles(for: node) == .unstated)
        // Nor does it make one.
        let other = GetStorageRoleNode(host: "other.example.org", port: 104, calledAETitle: "ARCHIVE")
        memory.record(.notAssociated, proposing: .storageSCP, to: other)
        memory.record(.serviceRefused, proposing: .storageSCP, to: other)
        #expect(memory.roles(for: other) == nil)
    }

    @Test func theRefusalOfAnotherFormDoesNotForgetTheRememberedOne() {
        let memory = GetStorageRoleMemory()
        memory.record(.storageAccepted, proposing: .bothRoles, to: node)
        memory.record(.storageRefused, proposing: .storageSCP, to: node)
        #expect(memory.roles(for: node) == .bothRoles)
    }

    @Test func eachNodeHasItsOwnMemory() {
        let memory = GetStorageRoleMemory()
        memory.record(.storageAccepted, proposing: .unstated, to: node)
        #expect(memory.roles(for: GetStorageRoleNode(host: "pacs.example.org", port: 11112, calledAETitle: "ARCHIVE")) == nil)
        #expect(memory.roles(for: GetStorageRoleNode(host: "pacs.example.org", port: 104, calledAETitle: "OTHER")) == nil)
        #expect(memory.roles(for: GetStorageRoleNode(host: "10.0.0.7", port: 104, calledAETitle: "ARCHIVE")) == nil)
        #expect(memory.attempts(for: GetStorageRoleNode(host: "10.0.0.7", port: 104, calledAETitle: "ARCHIVE")).current == .storageSCP)
        #expect(memory.attempts(for: node).current == .unstated)
    }

    @Test func aNodeIsTheSameWhateverTheCaseOfItsHostAndThePaddingOfItsTitle() {
        #expect(GetStorageRoleNode(host: "PACS.Example.ORG ", port: 104, calledAETitle: "ARCHIVE  ") == node)
        // An AE title is case sensitive.
        #expect(GetStorageRoleNode(host: "pacs.example.org", port: 104, calledAETitle: "archive") != node)
    }

    @Test func aNewMemoryKnowsNothing() {
        #expect(GetStorageRoleMemory().roles(for: node) == nil)
        #expect(GetStorageRoleMemory().attempts(for: node).order == GetStorageRoles.standardOrder)
    }
}
