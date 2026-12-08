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

/// A retrieve of several studies from a node that refuses the Storage
/// contexts of a C-GET in every form: how often the node is asked, and what
/// the batch has to tell.
struct GetBatchRefusalTests {
    private let archive = GetStorageRoleNode(host: "pacs.example.org", port: 104, calledAETitle: "ARCHIVE")
    private let other = GetStorageRoleNode(host: "other.example.org", port: 11112, calledAETitle: "OTHER")

    /// Runs the batch as the caller does: each study in turn, by one C-GET
    /// that proposes every form to a node that answers `answers[node]` (the
    /// Storage contexts accepted when it names none), with the notice of a
    /// refusal of every form given to the batch. Gives the associations each
    /// node was asked for and the notices given outside the batch.
    private func retrieve(_ studies: [GetStorageRoleNode], answers: [GetStorageRoleNode: GetStorageNegotiation],
                          batch: GetBatchRefusal) -> (associations: [GetStorageRoleNode: Int], notices: Int) {
        var associations: [GetStorageRoleNode: Int] = [:]
        var notices = 0
        for node in studies where batch.asksRetrieve(from: node) {
            let answer = answers[node] ?? .storageAccepted
            var attempts = GetStorageRoleAttempts()
            while true {
                associations[node, default: 0] += 1
                batch.record(answer, endOf: attempts, by: node)
                if !attempts.advance(after: answer) { break }
            }
            // What failed is told: by the batch when it was a refusal of every form.
            if answer != .storageAccepted && !batch.hold(notice: "refused by \(node.calledAETitle)", of: node) { notices += 1 }
        }
        return (associations, notices)
    }

    @Test func theStudiesThatFollowARefusalOfEveryFormAreNotAsked() {
        let batch = GetBatchRefusal()
        let (associations, notices) = retrieve([archive, archive, archive], answers: [archive: .storageRefused], batch: batch)
        // The three forms, once.
        #expect(associations == [archive: 3])
        #expect(notices == 0)
        #expect(batch.refusals == [GetBatchRefusal.Refusal(node: archive, notice: "refused by ARCHIVE", retrieves: 3)])
    }

    @Test func theMemoryIsOfTheBatch() {
        let first = GetBatchRefusal()
        #expect(retrieve([archive, archive], answers: [archive: .storageRefused], batch: first).associations == [archive: 3])
        // A new retrieve asks again: the node may have been set up otherwise.
        let second = GetBatchRefusal()
        #expect(second.refusals.isEmpty)
        #expect(second.asksRetrieve(from: archive))
        #expect(retrieve([archive, archive], answers: [archive: .storageRefused], batch: second).associations == [archive: 3])
        // Set up otherwise, it sends both.
        let third = GetBatchRefusal()
        #expect(retrieve([archive, archive], answers: [:], batch: third).associations == [archive: 2])
        #expect(third.refusals.isEmpty)
    }

    @Test func theRefusalIsOfTheNodeThatGaveIt() {
        let batch = GetBatchRefusal()
        let studies = [archive, other, archive, other]
        let (associations, notices) = retrieve(studies, answers: [archive: .storageRefused], batch: batch)
        #expect(associations == [archive: 3, other: 2])
        #expect(notices == 0)
        #expect(batch.refused(archive))
        #expect(!batch.refused(other))
        #expect(batch.refusals.map(\.retrieves) == [2])
        // Another title at the same address is another application.
        let sibling = GetStorageRoleNode(host: "pacs.example.org", port: 104, calledAETitle: "RESEARCH")
        #expect(batch.asksRetrieve(from: sibling))
        // The address is compared as the memory of the forms compares it.
        #expect(!batch.asksRetrieve(from: GetStorageRoleNode(host: "PACS.example.org ", port: 104, calledAETitle: "ARCHIVE ")))
    }

    @Test func anyOtherFailureLeavesTheBatchAsItWas() {
        for answer in [GetStorageNegotiation.notAssociated, .serviceRefused] {
            let batch = GetBatchRefusal()
            let (associations, notices) = retrieve([archive, archive, archive], answers: [archive: answer], batch: batch)
            // Each study is asked, and each failure told where it happened.
            #expect(associations == [archive: 3])
            #expect(notices == 3)
            #expect(batch.refusals.isEmpty)
            #expect(batch.asksRetrieve(from: archive))
        }
        // A form refused with others left is no refusal of every form.
        let batch = GetBatchRefusal()
        var attempts = GetStorageRoleAttempts()
        batch.record(.storageRefused, endOf: attempts, by: archive)
        _ = attempts.advance(after: .storageRefused)
        batch.record(.storageRefused, endOf: attempts, by: archive)
        #expect(!batch.refused(archive))
        #expect(batch.asksRetrieve(from: archive))
    }

    @Test func eachRefusingNodeIsToldOnceInTheOrderItRefused() {
        let batch = GetBatchRefusal()
        let studies = [other, archive, other, archive, archive]
        _ = retrieve(studies, answers: [archive: .storageRefused, other: .storageRefused], batch: batch)
        #expect(batch.refusals == [GetBatchRefusal.Refusal(node: other, notice: "refused by OTHER", retrieves: 2),
                                   GetBatchRefusal.Refusal(node: archive, notice: "refused by ARCHIVE", retrieves: 3)])
        // Every study of the batch is in one count or the other.
        #expect(batch.refusals.reduce(0) { $0 + $1.retrieves } == studies.count)
    }

    @Test func aRefusalThatIsNotToldKeepsItsCount() {
        // A retrieve that tells no failure gives no notice to hold.
        let batch = GetBatchRefusal()
        var attempts = GetStorageRoleAttempts()
        while attempts.advance(after: .storageRefused) {}
        batch.record(.storageRefused, endOf: attempts, by: archive)
        #expect(!batch.asksRetrieve(from: archive))
        #expect(batch.refusals == [GetBatchRefusal.Refusal(node: archive, notice: nil, retrieves: 2)])
        // The first notice held is the one given.
        #expect(batch.hold(notice: "first", of: archive))
        #expect(batch.hold(notice: "second", of: archive))
        #expect(batch.refusals.first?.notice == "first")
        // A node that refused nothing has no notice for the batch to give.
        #expect(!batch.hold(notice: "another failure", of: other))
    }

    /// One turn of a batch of the retrieve queue, as the caller runs it: the
    /// retrieves that have not ended, in order, until the turn yields before
    /// the retrieve at `yieldingAt`. A retrieve is named by its object.
    private func turn(_ studies: [(retrieve: AnyObject, node: GetStorageRoleNode)], ended: inout Set<ObjectIdentifier>,
                      batch: GetBatchRefusal, yieldingAt: Int? = nil) -> Int {
        var associations = 0
        for (index, study) in studies.enumerated() where !ended.contains(ObjectIdentifier(study.retrieve)) {
            if index == yieldingAt { break }
            let name = ObjectIdentifier(study.retrieve)
            if batch.asksRetrieve(name, from: study.node) {
                var attempts = GetStorageRoleAttempts()
                while true {
                    associations += 1
                    batch.record(.storageRefused, endOf: attempts, by: study.node)
                    if !attempts.advance(after: .storageRefused) { break }
                }
                _ = batch.hold(notice: "refused by \(study.node.calledAETitle)", of: study.node)
                if batch.refused(study.node) { batch.leave(name, to: study.node) }
            }
            ended.insert(name)
        }
        return associations
    }

    @Test func theMemorySurvivesATurnThatYields() {
        let studies: [(retrieve: AnyObject, node: GetStorageRoleNode)] = (0..<4).map { _ in (NSObject(), archive) }
        let batch = GetBatchRefusal()
        var ended: Set<ObjectIdentifier> = []
        // The first turn asks one, leaves the second unasked and yields.
        #expect(turn(studies, ended: &ended, batch: batch, yieldingAt: 2) == 3)
        #expect(batch.refusals == [GetBatchRefusal.Refusal(node: archive, notice: "refused by ARCHIVE", retrieves: 2)])
        // The turn that resumes asks the node for nothing, and the notice the
        // first one held is still the batch's to give, with every retrieve.
        #expect(turn(studies, ended: &ended, batch: batch) == 0)
        #expect(batch.refusals == [GetBatchRefusal.Refusal(node: archive, notice: "refused by ARCHIVE", retrieves: 4)])
        // Each of them is left to the refusal, the ones of the first turn too.
        #expect(studies.allSatisfy { batch.node(refusing: ObjectIdentifier($0.retrieve)) == archive })
        #expect(batch.node(refusing: ObjectIdentifier(NSObject())) == nil)
    }

    @Test func aRefusalMetWhileATurnYieldsIsHeldForTheEnd() {
        let refused = NSObject(), second = NSObject()
        let batch = GetBatchRefusal()
        // The turn is cancelled as the last form is refused: nothing is told
        // then, the batch holds the notice, and the retrieve has not ended.
        var attempts = GetStorageRoleAttempts()
        while attempts.advance(after: .storageRefused) {}
        batch.record(.storageRefused, endOf: attempts, by: archive)
        #expect(batch.hold(notice: "refused by ARCHIVE", of: archive))
        batch.leave(ObjectIdentifier(refused), to: archive)
        // The turn that resumes asks the node for neither, and the batch
        // ends with the notice and both retrieves left to it.
        #expect(!batch.asksRetrieve(ObjectIdentifier(refused), from: archive))
        #expect(!batch.asksRetrieve(ObjectIdentifier(second), from: archive))
        #expect(batch.refusals == [GetBatchRefusal.Refusal(node: archive, notice: "refused by ARCHIVE", retrieves: 2)])
        #expect([refused, second].allSatisfy { batch.node(refusing: ObjectIdentifier($0)) == archive })
    }

    @Test func aRetrieveATurnComesToAgainIsCountedOnce() {
        let refused = NSObject(), second = NSObject()
        let batch = GetBatchRefusal()
        var ended: Set<ObjectIdentifier> = []
        _ = turn([(refused, archive)], ended: &ended, batch: batch)
        // Cancelled as it ended, the refused retrieve is not marked ended:
        // the next turn comes to it again, and to one after it.
        #expect(!batch.asksRetrieve(ObjectIdentifier(refused), from: archive))
        #expect(!batch.asksRetrieve(ObjectIdentifier(second), from: archive))
        #expect(!batch.asksRetrieve(ObjectIdentifier(second), from: archive))
        #expect(batch.refusals.map(\.retrieves) == [2])
        // A node that refused nothing is asked, and nothing is left to it.
        #expect(batch.asksRetrieve(ObjectIdentifier(second), from: other))
        batch.leave(ObjectIdentifier(second), to: other)
        #expect(batch.node(refusing: ObjectIdentifier(second)) == archive)
        #expect(!batch.refused(other))
    }
}
