//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import Testing
@testable import IsiXDatabase

/// A study as the predicate reads it: by its patient UID.
private final class ListedStudy: NSObject {
    @objc let patientUID: String?

    init(_ patientUID: String?) {
        self.patientUID = patientUID
    }
}

/// A study of the SQLite store of these tests.
@objc(SamePatientStudiesTestStudy)
private final class StoredStudy: NSManagedObject {
    @NSManaged var name: String?
    @NSManaged var patientUID: String?
}

/// The other studies of the patients an album lists, and the second try of a
/// refresh of the list that failed.
@Suite struct SamePatientStudiesTests {

    private func study(_ patientUID: String?) -> ListedStudy {
        ListedStudy(patientUID)
    }

    /// The rows of a list of named studies: their patient UIDs, which of
    /// them a node found, which a search found in another database, and
    /// their study UIDs, their names without any given.
    private func rows(listed: [String], fetched: [String]?, patientUIDs: [String: String?],
                      distant: Set<String> = [], federated: Set<String> = [],
                      studyUIDs: [String: String?]? = nil) -> [String] {
        SamePatientStudies.rows(listed: listed, fetched: fetched, patientUID: { patientUIDs[$0] ?? nil },
                                distant: { distant.contains($0) }, federated: { federated.contains($0) },
                                studyUID: { name in
                                    guard let studyUIDs else { return name }
                                    return studyUIDs[name] ?? nil
                                })
    }

    @Test func thePredicateFindsTheStudiesOfEachPatientListed() throws {
        let predicate = try #require(SamePatientStudies.predicate(patientUIDs: ["DOE-1-19700101", "ROE-2-19800202"]))
        #expect(predicate.evaluate(with: study("DOE-1-19700101")))
        // The beginning is enough, whatever the case and the diacritics.
        #expect(predicate.evaluate(with: study("dóe-1-19700101-b")))
        #expect(predicate.evaluate(with: study("ROE-2-19800202")))
        #expect(!predicate.evaluate(with: study("POE-3-19900303")))
    }

    @Test func aRowWithoutAPatientUIDAsksForNothing() throws {
        let predicate = try #require(SamePatientStudies.predicate(patientUIDs: [nil, "DOE-1-19700101", ""]))
        // One comparison, of the row that has a patient UID: none with nil,
        // which the store refuses, nor with an empty beginning.
        #expect(predicate.predicateFormat == #"patientUID BEGINSWITH[cd] "DOE-1-19700101""#)
        #expect((predicate as? NSCompoundPredicate)?.subpredicates.count == 1)
        #expect(!predicate.evaluate(with: study("")))
        #expect(!predicate.evaluate(with: study(nil)))

        #expect(SamePatientStudies.predicate(patientUIDs: [nil, ""]) == nil)
        #expect(SamePatientStudies.predicate(patientUIDs: []) == nil)
    }

    @Test func aFetchThatFailedLeavesTheAlbumItsContent() {
        let uids: [String: String?] = ["a": "DOE-1", "b": nil, "c": "ROE-2"]
        let listed = ["a", "b", "c"]
        #expect(rows(listed: listed, fetched: nil, patientUIDs: uids) == listed)
        // Nor does it take the studies of a node out of it, or those of
        // another database.
        #expect(rows(listed: listed, fetched: nil, patientUIDs: uids, distant: ["c"]) == listed)
        #expect(rows(listed: listed, fetched: nil, patientUIDs: uids, federated: ["a", "c"]) == listed)
    }

    @Test func theRowsWithoutAPatientUIDFollowTheFetchedStudies() {
        let uids: [String: String?] = ["a": "DOE-1", "a2": "DOE-1", "b": nil, "c": ""]
        #expect(rows(listed: ["a", "b", "c"], fetched: ["a2", "a"], patientUIDs: uids) == ["a2", "a", "b", "c"])
        // Nothing fetched for a list where no row has a patient UID: the list itself.
        #expect(rows(listed: ["b", "c"], fetched: [], patientUIDs: uids) == ["b", "c"])
    }

    @Test func theStudiesOfANodeStayInTheList() {
        // The album lists a study of the database and two a node found: one
        // of the same patient, one of a patient the database does not know.
        let uids: [String: String?] = ["a": "DOE-1", "a2": "DOE-1", "node a3": "DOE-1", "node r": "ROE-2"]
        let shown = rows(listed: ["a", "node a3", "node r"], fetched: ["a2", "a"], patientUIDs: uids, distant: ["node a3", "node r"])
        // The fetch answers the database's studies; those of the node follow
        // them, in the order they had, and the list's order sorts them all.
        #expect(shown == ["a2", "a", "node a3", "node r"])

        // Only studies of a node, of patients without a study in the database.
        #expect(rows(listed: ["node r"], fetched: [], patientUIDs: uids, distant: ["node r"]) == ["node r"])
        // One without a patient UID is kept once.
        #expect(rows(listed: ["a", "node"], fetched: ["a"], patientUIDs: uids, distant: ["node"]) == ["a", "node"])
    }

    @Test func aStudyOfANodeStandsForTheStudyOfTheDatabaseOfTheSameUID() {
        // The node's study took the row of the database's study of the same
        // UID, which has fewer images: the fetch of the patient's studies
        // does not bring the latter back beside it.
        let uids: [String: String?] = ["a": "DOE-1", "a2": "DOE-1", "node a": "DOE-1", "b": "ROE-2", "node": "POE-3", "c": "POE-3"]
        let studyUIDs: [String: String?] = ["a": "1.2.3", "a2": "1.2.4", "node a": "1.2.3", "b": "", "node": "", "c": nil]
        let shown = rows(listed: ["node a", "b"], fetched: ["a", "a2", "b"], patientUIDs: uids, distant: ["node a"], studyUIDs: studyUIDs)
        #expect(shown == ["a2", "b", "node a"])

        // A study of a node without a study UID stands for no study of the
        // database, whether theirs is empty or missing.
        let unidentified = rows(listed: ["b", "node"], fetched: ["b", "c"], patientUIDs: uids, distant: ["node"], studyUIDs: studyUIDs)
        #expect(unidentified == ["b", "c", "node"])
    }

    @Test func theStudiesOfAnotherDatabaseStayInTheList() {
        // A search lists a study of the database shown and two it found in
        // another database: one of the same patient, one of a patient the
        // database shown does not know. The fetch on the database shown
        // answers neither of the two.
        let uids: [String: String?] = ["a": "DOE-1", "a2": "DOE-1", "archive a3": "DOE-1", "archive r": "ROE-2", "archive": nil]
        let elsewhere: Set<String> = ["archive a3", "archive r", "archive"]
        let shown = rows(listed: ["a", "archive a3", "archive r"], fetched: ["a2", "a"], patientUIDs: uids, federated: elsewhere)
        #expect(shown == ["a2", "a", "archive a3", "archive r"])

        // Only studies of another database: the patients have no study in
        // the database shown, and the list keeps its rows.
        #expect(rows(listed: ["archive a3", "archive r"], fetched: [], patientUIDs: uids, federated: elsewhere)
                == ["archive a3", "archive r"])
        // One without a patient UID is kept once.
        #expect(rows(listed: ["a", "archive"], fetched: ["a"], patientUIDs: uids, federated: elsewhere) == ["a", "archive"])
        // With the studies of a node and a row without a patient UID, the
        // rows the fetch does not answer keep the order they had.
        let mixed: [String: String?] = ["a": "DOE-1", "archive r": "ROE-2", "node p": "POE-3", "b": nil, "archive a3": "DOE-1"]
        #expect(rows(listed: ["archive r", "a", "node p", "b", "archive a3"], fetched: ["a"], patientUIDs: mixed,
                     distant: ["node p"], federated: elsewhere) == ["a", "archive r", "node p", "b", "archive a3"])
    }

    @Test func aStudyOfAnotherDatabaseStandsForNoStudyOfTheDatabaseShown() {
        // The same study is in the database shown and in another one: the
        // search lists both, the database being part of what a row is, and
        // so does the list with the patient's other studies.
        let uids: [String: String?] = ["a": "DOE-1", "a2": "DOE-1", "archive a": "DOE-1", "other archive a": "DOE-1", "node a": "DOE-1"]
        let studyUIDs: [String: String?] = ["a": "1.2.3", "a2": "1.2.4", "archive a": "1.2.3", "other archive a": "1.2.3", "node a": "1.2.3"]
        let elsewhere: Set<String> = ["archive a", "other archive a"]
        let shown = rows(listed: ["a", "archive a", "other archive a"], fetched: ["a", "a2"], patientUIDs: uids,
                         federated: elsewhere, studyUIDs: studyUIDs)
        #expect(shown == ["a", "a2", "archive a", "other archive a"])

        // The study of the database shown is not in the search's list (an
        // album leaves it out): the fetch of the patient's studies brings it
        // beside the other database's.
        let brought = rows(listed: ["archive a"], fetched: ["a", "a2"], patientUIDs: uids, federated: elsewhere, studyUIDs: studyUIDs)
        #expect(brought == ["a", "a2", "archive a"])

        // A node's study of that UID stands for the study of the database
        // shown, as before, and not for the other database's.
        let withNode = rows(listed: ["node a", "archive a"], fetched: ["a", "a2"], patientUIDs: uids,
                            distant: ["node a"], federated: elsewhere, studyUIDs: studyUIDs)
        #expect(withNode == ["a2", "node a", "archive a"])
    }

    /// The fetch as the list makes it, on an SQLite store, which is where a
    /// comparison with nil is refused: the album lists a study of a patient
    /// with two studies and a study without a patient UID.
    @Test @MainActor func theStoreAnswersTheListOfAnAlbumWithAStudyWithoutPatientUID() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SamePatientStudiesTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func attribute(_ name: String) -> NSAttributeDescription {
            let made = NSAttributeDescription()
            made.name = name
            made.attributeType = .stringAttributeType
            made.isOptional = true
            return made
        }
        let entity = NSEntityDescription()
        entity.name = "Study"
        entity.managedObjectClassName = NSStringFromClass(StoredStudy.self)
        entity.properties = [attribute("name"), attribute("patientUID")]
        let model = NSManagedObjectModel()
        model.entities = [entity]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: folder.appendingPathComponent("studies.sql"))
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        defer {
            for store in coordinator.persistentStores { try? coordinator.remove(store) }
        }

        func add(_ name: String, _ patientUID: String?) -> StoredStudy {
            let made = StoredStudy(entity: entity, insertInto: context)
            made.name = name
            made.patientUID = patientUID
            return made
        }
        let first = add("first", "DOE-1-19700101"), unidentified = add("unidentified", nil)
        _ = add("second", "Doe-1-19700101")
        _ = add("other patient", "ROE-2-19800202")
        try context.save()

        let listed = [first, unidentified]
        let request = NSFetchRequest<StoredStudy>(entityName: "Study")
        request.predicate = try #require(SamePatientStudies.predicate(patientUIDs: listed.map(\.patientUID)))
        let rows = SamePatientStudies.rows(listed: listed, fetched: try context.fetch(request), patientUID: \.patientUID,
                                           distant: { _ in false }, federated: { _ in false }, studyUID: \.name)
        #expect(rows.compactMap(\.name).sorted() == ["first", "second", "unidentified"])
    }

    @Test func aRefreshThatFailedIsTriedAgainOnce() {
        var retry = FailedRefreshRetry()
        let afterSuccess = retry.triesAgain(afterFailure: false)
        #expect(!afterSuccess && !retry.isAwaited)

        let afterFirstFailure = retry.triesAgain(afterFailure: true)
        #expect(afterFirstFailure && retry.isAwaited)
        // Another refresh fails before the second try: one try is awaited, not two.
        let whileAwaited = retry.triesAgain(afterFailure: true)
        #expect(!whileAwaited && retry.isAwaited)

        // The second try fails too: there is no third.
        retry.secondTryStarts()
        #expect(!retry.isAwaited)
        let afterSecondTry = retry.triesAgain(afterFailure: true)
        #expect(!afterSecondTry && !retry.isAwaited)

        // A refresh that succeeds makes the next failure a first one.
        let afterRecovery = retry.triesAgain(afterFailure: false)
        let afterNextFailure = retry.triesAgain(afterFailure: true)
        #expect(!afterRecovery && afterNextFailure)
    }
}
