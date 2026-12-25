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

/// A study of the SQLite store of these tests.
@objc(SamePatientStudiesTestStudy)
private final class StoredStudy: NSManagedObject {
    @NSManaged var name: String?
    @NSManaged var patientUID: String?
}

/// The other studies of the patients an album lists, and the second try of a
/// refresh of the list that failed.
@Suite struct SamePatientStudiesTests {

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

    /// Studies in an SQLite store, which `body` gets the context of and a way
    /// to add to.
    @MainActor private func withStore(_ body: (NSManagedObjectContext, (String, String?) -> StoredStudy) throws -> Void) throws {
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
        let patientUID = attribute("patientUID")
        entity.properties = [attribute("name"), patientUID]
        entity.indexes = [NSFetchIndexDescription(name: "patientUID", elements: [NSFetchIndexElementDescription(property: patientUID, collationType: .binary)])]
        let model = NSManagedObjectModel()
        model.entities = [entity]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: folder.appendingPathComponent("studies.sql"))
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        defer {
            for store in coordinator.persistentStores { try? coordinator.remove(store) }
        }
        try body(context) { name, patientUID in
            let made = StoredStudy(entity: entity, insertInto: context)
            made.name = name
            made.patientUID = patientUID
            return made
        }
    }

    private func names(_ studies: [NSManagedObject]) -> [String] {
        studies.compactMap { ($0 as? StoredStudy)?.name }.sorted()
    }

    /// What the store finds when it compares each study with each beginning.
    @MainActor private func comparedByTheStore(_ patientUIDs: [String?], in context: NSManagedObjectContext) throws -> Set<NSManagedObjectID> {
        let request = NSFetchRequest<StoredStudy>(entityName: "Study")
        request.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: patientUIDs.compactMap { uid in
            guard let uid, !uid.isEmpty else { return nil }
            return NSPredicate(format: "patientUID BEGINSWITH[cd] %@", uid)
        })
        return Set(try context.fetch(request).map(\.objectID))
    }

    @Test @MainActor func theStudiesOfAPatientAreThoseWhosePatientUIDBeginsAsTheOneListed() throws {
        try withStore { context, add in
            let uids: [String?] = ["DOE JOHN-1-19700101", "dóe john-1-19700101-B", "Do\u{301}e John-1-19700101", "DOE JOHN-1-1970010", "DOE JOHN-1-",
                                   "DOE JOHNNY-1-19700101", "ÁGUA-2-", "agua-2-19800202", "海-3-19900303", "海-3", "STRASSE-4-", "ROE-5-20000101", "", nil]
            for (index, uid) in uids.enumerated() { _ = add("\(index)", uid) }
            try context.save()

            func found(_ listed: [String?]) throws -> Set<NSManagedObjectID> {
                Set(try SamePatientStudies.studies(ofPatients: listed, in: context).map(\.objectID))
            }
            // Each alone, then lists where one begins as another does.
            for uid in uids.compactMap({ $0 }) where !uid.isEmpty {
                let compared = try comparedByTheStore([uid], in: context)
                #expect(try found([uid]) == compared && !compared.isEmpty, "\(uid)")
            }
            for listed in [["DOE JOHN-1-", "DOE JOHN-1-19700101", "DOE", nil, "", "ROE-5-20000101"], ["agua", "AGUA-2-1", "DOE JOHNNY", "Z", "0"], uids] {
                let compared = try comparedByTheStore(listed, in: context)
                #expect(try found(listed) == compared && !compared.isEmpty, "\(listed)")
            }
            // A row without a patient UID asks for nothing.
            #expect(try found([nil, ""]).isEmpty)
            #expect(try found([]).isEmpty)
        }
    }

    @Test @MainActor func theStudiesNotYetSavedAreOfThePatientTheyHaveNow() throws {
        try withStore { context, add in
            let corrected = add("corrected", "DOE-1-"), came = add("came", "ROE-2-"), gone = add("gone", "DOE-1-")
            _ = add("saved", "DOE-1-")
            try context.save()
            corrected.patientUID = "ROE-2-"
            came.patientUID = "DOE-1-"
            context.delete(gone)
            _ = add("new", "Doe-1-")
            let found = try SamePatientStudies.studies(ofPatients: ["DOE-1-"], in: context)
            #expect(names(found) == ["came", "new", "saved"])
        }
    }

    /// The fetch as the list makes it: the album lists a study of a patient
    /// with two studies and a study without a patient UID.
    @Test @MainActor func theListOfAnAlbumWithAStudyWithoutPatientUID() throws {
        try withStore { context, add in
            let first = add("first", "DOE-1-19700101"), unidentified = add("unidentified", nil)
            _ = add("second", "Doe-1-19700101")
            _ = add("other patient", "ROE-2-19800202")
            try context.save()

            let listed: [NSManagedObject] = [first, unidentified]
            func study(_ row: NSManagedObject) -> StoredStudy? { row as? StoredStudy }
            let fetched = try SamePatientStudies.studies(ofPatients: listed.map { study($0)?.patientUID }, in: context)
            let rows = SamePatientStudies.rows(listed: listed, fetched: fetched, patientUID: { study($0)?.patientUID },
                                               distant: { _ in false }, federated: { _ in false }, studyUID: { study($0)?.name })
            #expect(names(rows) == ["first", "second", "unidentified"])
        }
    }

    /// The rows of a list grouped by patient, as the list makes them, on an
    /// SQLite store: the studies are given by name, patient ID and patient UID,
    /// and the list has those named.
    @MainActor private func grouped(_ studies: [(name: String, patientID: String?, patientUID: String?)], listed: [String], limit: Int = 200) throws -> [String] {
        var shown: [String] = []
        try withStore { context, add in
            for study in studies { _ = add(study.name, study.patientUID) }
            try context.save()
            let patients = listed.map { name in
                studies.first { $0.name == name }.flatMap { SamePatientStudies.groupedPatientUID($0.patientUID, patientID: $0.patientID) }
            }
            // The names are in the order of the dates, the latest first.
            let others = try SamePatientStudies.studies(ofPatients: patients, in: context).compactMap { $0 as? StoredStudy }
                .sorted { ($0.name ?? "") > ($1.name ?? "") }
            let related = SamePatientStudies.related(to: patients, among: others.map(\.patientUID))
            shown = StudyListOrder.groupedByPatient(uids: listed, limit: limit) { row in related[row].map { others[$0].name } }.compactMap { row in
                switch row {
                case .study(let index): listed[index]
                case .related(let index, let other): others[related[index][other]].name
                }
            }
        }
        return shown
    }

    @Test @MainActor func aStudyWithoutAPatientIDBringsNoOtherIntoTheGroupedList() throws {
        for missing in [nil, "", " \t "] as [String?] {
            #expect(try grouped([("a", missing, "ALVES--19700101"), ("b", missing, "BRAGA--19800202"), ("c", missing, "ALVES--19700101")],
                                listed: ["a"]) == ["a"])
        }
        // Nor does one without a patient UID.
        #expect(try grouped([("a", "1", nil), ("b", "1", nil), ("c", "1", "")], listed: ["a", "c"]) == ["a", "c"])
    }

    @Test @MainActor func twoPatientsOfOneIDAreNotGrouped() throws {
        let studies: [(name: String, patientID: String?, patientUID: String?)] = [
            ("a1", "1", "ALVES-1-19700101"), ("a2", "1", "Alves-1-19700101"), ("b1", "1", "BRAGA-1-19700101"), ("c1", "1", "ALVES-1-19800202"),
        ]
        #expect(try grouped(studies, listed: ["a1"]) == ["a1", "a2"])
        #expect(try grouped(studies, listed: ["b1"]) == ["b1"])
        #expect(try grouped(studies, listed: ["c1", "a1"]) == ["c1", "a1", "a2"])
    }

    @Test @MainActor func theOtherStudiesOfThePatientFollowTheLatestFirstWithinTheLimit() throws {
        let studies = [1, 2, 3, 4].map { (name: "a\($0)", patientID: "1" as String?, patientUID: "ALVES-1-19700101" as String?) }
            + [(name: "b1", patientID: "2", patientUID: "BRAGA-2-")]
        #expect(try grouped(studies, listed: ["b1", "a2"]) == ["b1", "a2", "a4", "a3", "a1"])
        #expect(try grouped(studies, listed: ["a3", "a2"]) == ["a3", "a4", "a1", "a2"])
        #expect(try grouped(studies, listed: ["b1", "a2"], limit: 2) == ["b1", "a2", "a4", "a3"])
    }

    @Test func eachRowHasTheStudiesItsOwnPatientUIDBegins() {
        // One patient UID begins as another does.
        let related = SamePatientStudies.related(to: ["DOE-1-", "doe-1-1970", nil, "", "ROE"], among: ["DOE-1-1970", "Döe-1-", nil, "POE", "roe-2"])
        #expect(related == [[0, 1], [0], [], [], [4]])
    }

    @Test @MainActor func aListOfFourHundredPatientsIsQuickInALargeDatabase() throws {
        try withStore { context, add in
            func uid(_ study: Int) -> String { "PATIENT NAME \(study / 2)-\(study / 2)-19700101" }
            for study in 0..<50_000 { _ = add("\(study)", uid(study)) }
            try context.save()
            context.reset()

            let listed = (0..<400).map { uid($0 * 120) }
            var found: [NSManagedObject] = []
            let taken = try ContinuousClock().measure { found = try SamePatientStudies.studies(ofPatients: listed, in: context) }
            #expect(found.count == 800)
            // About a tenth of a second, on a Mac that may be busy. The store,
            // asked to compare them, takes several.
            #expect(taken < .seconds(1))
        }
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
