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
import IsiXDatabase

@Suite struct BrowserStudySelectionTests {
    private final class Store {}
    private final class Database {}

    private func decision(requested: Bool, studyStore: Store?, shownStore: Store?,
                          studyDatabase: Database?, shownDatabase: Database?) -> BrowserStudySelection.Decision {
        BrowserStudySelection.decision(requested: requested, studyStore: studyStore, shownStore: shownStore,
                                       studyDatabase: { studyDatabase }, shownDatabase: shownDatabase)
    }

    @Test func aStudyOfTheStoreShownIsSelectedWhoeverAsks() {
        let store = Store(), database = Database()
        for requested in [true, false] {
            #expect(decision(requested: requested, studyStore: store, shownStore: store,
                             studyDatabase: database, shownDatabase: database) == .select)
            // A private-queue copy of the database shown reads the same store.
            #expect(decision(requested: requested, studyStore: store, shownStore: store,
                             studyDatabase: Database(), shownDatabase: database) == .select)
        }
    }

    @Test func theDatabaseIsNotAskedForWhenTheStoreIsTheOneShown() {
        let store = Store()
        var asked = false
        let found = BrowserStudySelection.decision(requested: false, studyStore: store, shownStore: store,
                                                   studyDatabase: { asked = true; return nil }, shownDatabase: Database())
        #expect(found == .select)
        #expect(!asked)
    }

    @Test func aRequestedStudyOfAnotherDatabaseShowsThatDatabase() {
        // A click in the history, XML-RPC, a link, a plugin's -selectThisStudy:.
        #expect(decision(requested: true, studyStore: Store(), shownStore: Store(),
                         studyDatabase: Database(), shownDatabase: Database()) == .switchDatabase)
        // No database shown yet.
        #expect(decision(requested: true, studyStore: Store(), shownStore: nil,
                         studyDatabase: Database(), shownDatabase: nil) == .switchDatabase)
    }

    @Test func aSelectionNobodyAskedForKeepsTheDatabaseShown() {
        // A viewer's series list, for the remote study of a shared database
        // the window does not show: showing it would close every viewer.
        #expect(decision(requested: false, studyStore: Store(), shownStore: Store(),
                         studyDatabase: Database(), shownDatabase: Database()) == .refuseNotShown)
        #expect(decision(requested: false, studyStore: Store(), shownStore: nil,
                         studyDatabase: Database(), shownDatabase: nil) == .refuseNotShown)
    }

    @Test func aSharedDatabaseThatReplacedItsStoreIsStillTheOneShown() {
        // The remote database read a new index since the viewer opened: the
        // study is in the former store, of the same database.
        let remote = Database()
        for requested in [true, false] {
            #expect(decision(requested: requested, studyStore: Store(), shownStore: Store(),
                             studyDatabase: remote, shownDatabase: remote) == .select)
        }
    }

    @Test func aStudyOutsideAnyStoreOrOfAnUnknownDatabaseIsRefused() {
        for requested in [true, false] {
            #expect(decision(requested: requested, studyStore: nil, shownStore: Store(),
                             studyDatabase: Database(), shownDatabase: Database()) == .refuseOutsideAnyDatabase)
            #expect(decision(requested: requested, studyStore: Store(), shownStore: Store(),
                             studyDatabase: nil, shownDatabase: Database()) == .refuseUnknownDatabase)
        }
    }

    @Test func theModalityHidesAStudySomebodyAskedFor() {
        func lists(requested: Bool, album: Bool = false, search: Bool = false, timeInterval: Bool = false, modality: Bool = false) -> Bool {
            BrowserStudySelection.listsEntireDatabase(requested: requested, album: album, search: search, timeInterval: timeInterval, modality: modality)
        }
        // A link, XML-RPC or the worklist, with CT chosen and an MR asked for.
        #expect(lists(requested: true, modality: true))
        // The series list of an MR viewer leaves the CT chosen.
        #expect(!lists(requested: false, modality: true))
        for requested in [true, false] {
            #expect(!lists(requested: requested))
            #expect(lists(requested: requested, album: true))
            #expect(lists(requested: requested, search: true))
            #expect(lists(requested: requested, timeInterval: true))
        }
    }

    /// A node corrected the patient of a study received before: two studies of
    /// one UID, or the former copy alone.
    @Test func theStudyOfAnotherPatientIsNotTheOneAskedForThoughItsUIDIs() {
        struct Listed { let uid: String?, patient: StudyPatientIdentity }
        func patient(_ id: String?, _ name: String?, key: String? = nil) -> StudyPatientIdentity {
            StudyPatientIdentity(patientID: id, name: name, databaseKey: key)
        }
        func row(_ uid: String?, _ patient: StudyPatientIdentity, in rows: [Listed]) -> Int? {
            BrowserStudySelection.row(ofStudy: uid, patient: patient, in: rows, studyUID: \.uid, patientOf: \.patient)
        }
        let joao = patient("ID1", "SILVA^JOAO", key: "JOAO-ID1"), joana = patient("ID2", "SILVA^JOANA", key: "JOANA-ID2")
        let other = Listed(uid: "1.9", patient: joana), former = Listed(uid: "1.2", patient: joao), corrected = Listed(uid: "1.2", patient: joana)

        #expect(row("1.2", joana, in: [other, former]) == nil)
        #expect(row("1.2", joao, in: [other, former]) == 1)
        for rows in [[former, corrected, other], [corrected, former, other]] {
            #expect(row("1.2", joana, in: rows).map { rows[$0].patient } == joana)
            #expect(row("1.2", joao, in: rows).map { rows[$0].patient } == joao)
        }
        // Written in another way by the node, or not said: the study of the UID.
        #expect(row("1.2", patient("ID2", "Silva^Joana"), in: [former, corrected]) == 1)
        #expect(row("1.2", patient(nil, nil), in: [other, former]) == 1)
        #expect(row("1.3", joana, in: [other, former]) == nil)
        #expect(row(nil, joana, in: [Listed(uid: nil, patient: joana)]) == nil)
    }

    /// Two local studies of one UID that differ in the Patient ID, or in the
    /// birth date, alone: the database tells them apart.
    @Test func ofTwoLocalStudiesOfOneUIDTheOneAskedForIsSelected() {
        func local(_ id: String, _ key: String) -> StudyPatientIdentity { StudyPatientIdentity(patientID: id, name: "SILVA^JOAO", databaseKey: key) }
        func row(_ asked: StudyPatientIdentity, in rows: [StudyPatientIdentity]) -> Int? {
            BrowserStudySelection.row(ofStudy: "1.2", patient: asked, in: rows, isStudy: { asked.hasDatabaseKey(of: $0) }, studyUID: { _ in "1.2" }, patientOf: { $0 })
        }
        let former = local("ID1", "JOAO-ID1-1950"), otherID = local("ID2", "JOAO-ID2-1950"), otherBirth = local("ID1", "JOAO-ID1-1960")
        for corrected in [otherID, otherBirth] {
            #expect(row(corrected, in: [former]) == nil)
            #expect(row(corrected, in: [former, corrected]) == 1)
            #expect(row(former, in: [corrected, former]) == 1)
        }
    }
}
