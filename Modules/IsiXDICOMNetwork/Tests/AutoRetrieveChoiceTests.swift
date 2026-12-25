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
import IsiXContracts
@testable import IsiXDICOMNetwork

/// What the automatic query retrieves of what an instance found: the rules of
/// the former -autoRetrieve:instance: and -addStudyIfNotAvailable:toArray:,
/// run through the scheduler with stand-ins of the ports.
@Suite(.serialized) struct AutoRetrieveChoiceTests {

    /// Runs `instance` once and returns what the retrieve was asked for.
    private func retrieved(_ instance: AutoQueryInstance, found: [AutoQueryStudy], local: [String: Int] = [:], copies: [LocalStudySnapshot] = [],
                           rules: AutoRetrieveRules = AutoRetrieveRules(maximumStudies: 10),
                           patients: [String: [AutoQueryStudy]] = [:], retrieve: StandInRetrieve = StandInRetrieve(),
                           queries: StandInQueries = StandInQueries()) async -> [[String]] {
        await queries.set(answers: [instance.name ?? "": found], patients: patients)
        let s = scheduler(queries, retrieve, local: local, copies: copies, rules: rules)
        await s.setInstances([instance])
        await s.refreshNow()
        await s.tick()
        await settle(s)
        return await retrieve.startedUIDs
    }

    @Test func onlyAnInstanceThatRetrievesStartsARetrieveAndOnlyWhenOneMayStart() async {
        let found = [study("1.1"), study("1.2")]
        #expect(await retrieved(instance("A", refresh: -1), found: found).isEmpty)
        #expect(await retrieved(instance("A", refresh: -1, retrieving: true), found: found) == [["1.1", "1.2"]])
        let busy = StandInRetrieve()
        await busy.set(allowed: false)
        #expect(await retrieved(instance("A", refresh: -1, retrieving: true), found: found, retrieve: busy).isEmpty)
        #expect(await retrieved(instance("A", refresh: -1, retrieving: true), found: []).isEmpty)
    }

    @Test func whatIsHereOrInTransferIsNotRetrievedAgain() async {
        let found = [study("1.1", images: 10), study("1.2", images: 10), study("1.3", images: nil), study("1.4", images: nil),
                     study("1.5", images: 0), study("1.6", images: 8)]
        let retrieve = StandInRetrieve()
        await retrieve.set(inTransfer: ["1.6": 8])
        let uids = await retrieved(instance("A", refresh: -1, retrieving: true), found: found,
                                   local: ["1.1": 10, "1.2": 4, "1.4": 3], retrieve: retrieve)
        // 1.1 is here; 1.2 is partly here; 1.3 reports no number and nothing
        // is here; 1.4 reports none and something is; 1.5 reports 0; 1.6 is
        // being retrieved for the same number.
        #expect(uids == [["1.2", "1.3"]])
        #expect(await retrieve.inTransfer == ["1.2": 10, "1.3": 1, "1.6": 8])

        let zero = await retrieved(instance("A", refresh: -1, retrieving: true), found: [study("1.5", images: 0)],
                                   rules: AutoRetrieveRules(maximumStudies: 10, countsZeroImagesAsUnknown: true))
        #expect(zero == [["1.5"]])
    }

    @Test func anEarlierRetrieveThatStillMatchesDecides() async {
        let retrieve = StandInRetrieve()
        await retrieve.set(inventories: ["1.1": AutoQueryRetrieveInventory(expected: 10, imported: 10, isSatisfied: false),
                                         "1.2": AutoQueryRetrieveInventory(expected: 10, imported: 7, isSatisfied: true),
                                         "1.3": AutoQueryRetrieveInventory(expected: 10, imported: 7, isSatisfied: false)])
        let uids = await retrieved(instance("A", refresh: -1, retrieving: true),
                                   found: [study("1.1"), study("1.2"), study("1.3")], local: [:], retrieve: retrieve)
        #expect(uids == [["1.3"]])
    }

    // The node corrected the patient of a study received before: the copy here
    // is of another patient, and what the retrieve of it recorded with it.
    @Test func aStudyCorrectedToAnotherPatientIsRetrievedOnceMore() async {
        func copy(_ id: String, _ name: String, files: Int) -> LocalStudySnapshot {
            LocalStudySnapshot(identifier: LocalRecordIdentifier(uri: URL(string: "x-coredata://S/Study/\(id)")!), studyInstanceUID: "1.1",
                               fileCount: files, state: nil, comment: nil, patient: StudyPatientIdentity(patientID: id, name: name, databaseKey: nil))
        }
        func answer(_ patient: StudyPatientIdentity?) -> AutoQueryStudy {
            AutoQueryStudy(handle: 1, studyInstanceUID: "1.1", patientID: "ID2", patient: patient, numberOfImages: 10)
        }
        let retrieving = instance("A", refresh: -1, retrieving: true)
        let joana = StudyPatientIdentity(patientID: "ID2", name: "SILVA^JOANA", databaseKey: nil)
        let former = copy("ID1", "SILVA JOAO", files: 10), corrected = copy("ID2", "Silva Joana", files: 10)
        for earlier in [[:], ["1.1": AutoQueryRetrieveInventory(expected: 10, imported: 10, isSatisfied: true)]] {
            func chosen(_ patient: StudyPatientIdentity?, _ copies: [LocalStudySnapshot]) async -> [[String]] {
                let retrieve = StandInRetrieve()
                await retrieve.set(inventories: earlier)
                return await retrieved(retrieving, found: [answer(patient)], copies: copies, retrieve: retrieve)
            }
            #expect(await chosen(joana, [former]) == [["1.1"]])
            // With both here there is nothing left to ask for.
            #expect(await chosen(joana, [former, corrected]).isEmpty)
            #expect(await chosen(joana, [corrected]).isEmpty)
            // A node seen to send the former patient's files all the same: any copy counts.
            #expect(await chosen(nil, [former]).isEmpty)
        }
    }

    // A node that lists no series or instances, and counts seven instances in
    // a study it sends five of: with five files here, the count alone asks
    // for the study on every cycle. The retrieve its counters judged complete
    // says it is here, while the node reports that count.
    @Test func aStudyTheNodesCountersJudgedCompleteIsNotRetrievedOnEveryCycle() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("isix-auto-retrieve-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let found = [study("1.1", images: 7)]
        #expect(await retrieved(instance("A", refresh: -1, retrieving: true), found: found, local: ["1.1": 5]) == [["1.1"]])

        let store = RetrieveInventoryStore()
        let inventory = store.begin(study: "1.1", series: "", endpoint: "PACS", database: folder, instances: [], confirmed: false,
                                    reported: 7, listing: .empty)
        let arrived = (1...5).map { "1.1.\($0)" }
        for uid in arrived { store.storeCompleted(uid: uid, status: 0, study: "1.1", series: "1.9") }
        inventory.record(operation: "C-MOVE", status: 0, completed: 5, failed: 0, warnings: 0, remaining: 0)
        inventory.updateImportedUIDs(arrived)
        #expect(inventory.judgeByPeerCounters())
        inventory.finish()

        let retrieve = StandInRetrieve()
        await retrieve.set(inventories: ["1.1": try #require(AutoQueryRetrieveInventory.judgedByPeerCounters(inventory, reported: 7))])
        #expect(await retrieved(instance("A", refresh: -1, retrieving: true), found: found, local: ["1.1": 5], retrieve: retrieve).isEmpty)
        // The node reports another count: the verdict no longer answers, and the count decides again.
        #expect(AutoQueryRetrieveInventory.judgedByPeerCounters(inventory, reported: 9) == nil)
    }

    // Studies whose node leaves series out by a rule: with the rest of each
    // here, the last retrieves left nothing to ask for. Chosen again, they took
    // every place of the cycle, and the new studies after them never came.
    @Test func studiesThatLackOnlyExcludedSeriesLeaveTheirPlacesToNewOnes() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("isix-auto-retrieve-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let store = RetrieveInventoryStore()
        let old = (1...20).map { "1.\($0)" }, new = (1...5).map { "2.\($0)" }
        let retrieve = StandInRetrieve()
        /// What the port answers with `series` still left out by the node's rules.
        func inventories(leavingOut series: Set<String>) -> [String: AutoQueryRetrieveInventory] {
            Dictionary(uniqueKeysWithValues: old.map { uid in
                let rows = (1...10).map { RetrieveListedInstance(sopInstanceUID: "\(uid).1.\($0)", seriesInstanceUID: "axial") }
                    + (1...3).map { RetrieveListedInstance(sopInstanceUID: "\(uid).2.\($0)", seriesInstanceUID: "scout") }
                let inventory = store.begin(study: uid, series: "", endpoint: "WEB", database: folder, instances: rows, confirmed: true, reported: 13)
                inventory.exclude(series: ["scout": ["Scout", "scout"]])
                inventory.updateImportedUIDs(rows.prefix(10).map(\.sopInstanceUID))
                inventory.finish()
                return (uid, AutoQueryRetrieveInventory(expected: inventory.expectedCount, imported: inventory.importedCount,
                                                        isSatisfied: inventory.isSatisfied(leavingOut: series)))
            })
        }
        let found = old.map { study($0, images: 13) } + new.map { study($0) }
        let here = Dictionary(uniqueKeysWithValues: old.map { ($0, 10) })
        await retrieve.set(inventories: inventories(leavingOut: ["scout"]))
        #expect(await retrieved(instance("A", refresh: -1, retrieving: true), found: found, local: here,
                                rules: AutoRetrieveRules(maximumStudies: 20), retrieve: retrieve) == [new])

        // The rule is gone from the node: the studies are asked for again.
        let again = StandInRetrieve()
        await again.set(inventories: inventories(leavingOut: []))
        #expect(await retrieved(instance("A", refresh: -1, retrieving: true), found: found, local: here,
                                rules: AutoRetrieveRules(maximumStudies: 20), retrieve: again) == [old])
    }

    @Test func theMostStudiesAndTheDuplicateAccessionNumbers() async {
        let found = [study("1.1", accession: "A1"), study("1.2", accession: "A1"), study("1.3", accession: nil),
                     study("1.4", accession: nil), study("1.5", accession: "A2")]
        #expect(await retrieved(instance("A", refresh: -1, retrieving: true), found: found,
                                rules: AutoRetrieveRules(maximumStudies: 3)) == [["1.1", "1.2", "1.3"]])
        #expect(await retrieved(instance("A", refresh: -1, retrieving: true), found: found,
                                rules: AutoRetrieveRules(skipsDuplicateAccessionNumbers: true, maximumStudies: 3))
                == [["1.1", "1.3", "1.4"]])
        // A maximum of 0 still lets the first study through, as before.
        #expect(await retrieved(instance("A", refresh: -1, retrieving: true), found: found,
                                rules: AutoRetrieveRules(maximumStudies: 0)) == [["1.1"]])
    }

    @Test func aStudyRetrievedInTheLastHourIsSkipped() {
        var recent = RecentAutoRetrieves()
        func skips(_ study: AutoQueryStudy, _ mammography: Bool, _ now: Date) -> Bool {
            recent.skips(study, skipsMammography: mammography, now: now)
        }
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let ct = study("1.1", images: 10, accession: "A1", description: "CT HEAD")
        #expect(!skips(ct, true, start))
        recent.remember(ct, now: start)
        recent.remember(study("1.9", images: 3, accession: nil), now: start)
        #expect(recent.entries.last?.numberOfImages == nil)

        let soon = start.addingTimeInterval(30 * 60)
        #expect(skips(ct, false, soon))
        #expect(!skips(study("1.1", images: 11, accession: "A1"), false, soon))
        #expect(!skips(study("1.2", images: 10, accession: "A2", description: "MG BILATERAL"), false, soon))
        #expect(skips(study("1.2", images: 10, accession: "A2", description: "MG bilateral"), true, soon))
        #expect(skips(study("1.3", accession: "A3", description: "US seins droit"), true, soon))

        let later = start.addingTimeInterval(61 * 60)
        #expect(!skips(ct, true, later))
        #expect(recent.entries.isEmpty)
    }

    @Test func theRecentRetrievesAreRememberedAcrossRuns() async {
        let queries = StandInQueries(), retrieve = StandInRetrieve()
        let found = [study("1.1", images: 10, accession: "A1")]
        await queries.set(answers: ["A": found])
        let s = scheduler(queries, retrieve, rules: AutoRetrieveRules(skipsRecentRetrieves: true, maximumStudies: 10))
        await s.setInstances([instance("A", refresh: -1, retrieving: true)])
        await s.tick(); await settle(s)
        // The study is no longer in transfer, yet it was retrieved this hour.
        await retrieve.set(inTransfer: [:])
        await s.tick(); await settle(s)
        #expect(await retrieve.startedUIDs == [["1.1"]])
    }

    @Test func theEarlierStudiesOfThePatientComeAfterNewestFirst() async {
        let current = study("2.0", accession: "C", patient: "P1", modality: "CT\\SR", description: "CT HEAD", date: 500)
        let history = [study("2.1", patient: "P1", modality: "MR", description: "MR KNEE", date: 100),
                       study("2.2", patient: "P1", modality: "SR", description: "x", date: 400),
                       study("2.3", patient: "P1", modality: "CT", description: "y", date: 300),
                       study("2.4", patient: "P1", modality: "CT", description: "y", date: nil),
                       study("2.5", patient: "P1", modality: "MR", description: "CT HEAD WITHOUT", date: 300, time: 50),
                       study("2.0", patient: "P1", modality: "CT", description: "CT HEAD", date: 500)]
        let both = instance("A", refresh: -1, retrieving: true, previous: 2, sameModality: true, sameDescription: true)
        #expect(await retrieved(both, found: [current], local: ["2.3": 0], patients: ["P1": history])
                == [["2.0", "2.5", "2.3"]])

        let modality = instance("A", refresh: -1, retrieving: true, previous: 5, sameModality: true)
        #expect(await retrieved(modality, found: [current], local: ["2.3": 10], patients: ["P1": history])
                == [["2.0", "2.4"]])

        let description = instance("A", refresh: -1, retrieving: true, previous: 1, sameDescription: true)
        let queries = StandInQueries()
        #expect(await retrieved(description, found: [current], patients: ["P1": history], queries: queries) == [["2.0", "2.5"]])
        #expect(await queries.patientQueries == ["P1"])

        let none = instance("A", refresh: -1, retrieving: true, previous: 0, sameModality: true)
        let noQueries = StandInQueries()
        #expect(await retrieved(none, found: [current], patients: ["P1": history], queries: noQueries) == [["2.0"]])
        #expect(await noQueries.patientQueries.isEmpty)
    }

    // The two boxes of the settings, both unchecked as they come, narrow
    // nothing: any other study of the patient counts.
    @Test func withNeitherModalityNorDescriptionAskedForTheNewestStudiesOfThePatientCome() async {
        let current = study("2.0", modality: "CT", description: "CT HEAD", date: 500)
        let history = [study("2.1", modality: "MR", description: "MR KNEE", date: 100), study("2.2", modality: nil, date: 300),
                       study("2.0", modality: "CT", description: "CT HEAD", date: 500), study("2.3", modality: "CT", date: 400)]
        #expect(await retrieved(instance("A", refresh: -1, retrieving: true, previous: 2), found: [current], patients: ["P1": history])
                == [["2.0", "2.3", "2.2"]])
    }

    @Test func newestFirstPutsStudiesWithoutADateLastAndKeepsTies() {
        let sorted = AutoRetrieveChoice.newestFirst([study("a", date: 1), study("b", date: nil), study("c", date: 2, time: 1),
                                                     study("d", date: 2, time: 5), study("e", date: 2), study("f", date: 1)])
        #expect(sorted.map(\.studyInstanceUID) == ["d", "c", "e", "a", "f", "b"])
    }

    // Each instance may ask another node, and the window shows only one of
    // them: the earlier studies are asked of the nodes of the one that found the study.
    @Test func theEarlierStudiesAreAskedOfTheNodesOfTheInstanceThatFoundTheStudy() async {
        let queries = StandInQueries(), retrieve = StandInRetrieve()
        await queries.set(answers: ["A": [study("1.0", patient: "P1")], "B": [study("2.0", patient: "P2")]])
        let s = scheduler(queries, retrieve)
        func asking(_ node: String, _ name: String) -> AutoQueryInstance {
            instance(name, refresh: -1, retrieving: true, previous: 1).adding(["DICOMNodes": [node], "DICOMNodesAETitle": ["PACS"]])
        }
        await s.setInstances([asking("one:104", "A"), asking("two:104", "B")])
        await s.tick()
        await settle(s)
        #expect(await queries.patientQueries == ["P1", "P2"])
        #expect(await queries.patientNodes == [["one:104"], ["two:104"]])
    }
}
