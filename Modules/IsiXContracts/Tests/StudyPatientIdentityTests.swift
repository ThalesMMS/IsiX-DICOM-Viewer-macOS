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

/// Whether two studies with one Study Instance UID are of different patients:
/// only when the Patient ID and the name both say so.
struct StudyPatientIdentityTests {
    private func patient(_ id: String?, _ name: String?, key: String? = nil) -> StudyPatientIdentity {
        StudyPatientIdentity(patientID: id, name: name, databaseKey: key)
    }

    @Test func anotherPatientHasAnotherIDAndAnotherName() {
        let joao = patient("ID1", "SILVA^JOAO"), joana = patient("ID2", "SILVA^JOANA")
        #expect(joana.isAnother(than: joao) && joao.isAnother(than: joana))
        // The name alone, a correction of its spelling, or the ID alone, a new register.
        #expect(!patient("ID1", "SILVA^JOANA").isAnother(than: joao))
        #expect(!patient("ID2", "SILVA^JOAO").isAnother(than: joao))
        // Both would be one study here: a retrieve could not tell them apart.
        #expect(!patient("ID2", "SILVA^JOANA", key: "X").isAnother(than: patient("ID1", "SILVA^JOAO", key: "x")))
    }

    @Test(arguments: ["silva^joao", "Silva^João", "JOAO SILVA", "SILVA^JOAO^^DR", "SILVA^JOAO=シルバ^ジョアン", "ＳＩＬＶＡ^ＪＯＡＯ",
                      "SILVA", " SILVA , JOAO "])
    func aNameWrittenAnotherWayIsTheSame(name: String) {
        #expect(!patient("ID2", name).isAnother(than: patient("ID1", "SILVA^JOAO")))
    }

    @Test func whatIsNotStatedLeavesTheDoubt() {
        let known = patient("ID1", "SILVA^JOAO")
        for unknown in [patient(nil, "SOUZA^ANA"), patient("ID2", nil), patient(" ", "SOUZA^ANA"), patient("ID2", "^^"), patient(nil, nil)] {
            #expect(!unknown.isAnother(than: known) && !known.isAnother(than: unknown))
        }
        #expect(!known.isAnother(than: nil))
        // Case and spaces of an ID.
        #expect(!patient(" id1 ", "SOUZA^ANA").isAnother(than: known))
    }

    @Test func theCopyOfThePatientIsChosenWhicheverCameFirst() {
        let joao = patient("ID1", "SILVA^JOAO"), joana = patient("ID2", "SILVA^JOANA"), doubt = patient(nil, "SILVA^JOANA")
        for copies in [[joao, joana], [joana, joao], [joao, doubt, joana], [doubt, joana]] {
            #expect(joana.choose(among: copies) { $0 } == joana)
        }
        #expect(joana.choose(among: [joao, doubt]) { $0 } == doubt)
        #expect(joana.choose(among: [joao]) { $0 } == nil)
        #expect(joana.choose(among: [StudyPatientIdentity]()) { $0 } == nil)
    }

    @Test func aRetrieveFindsHereOnlyWhatIsNotOfAnotherPatient() throws {
        struct Here: LocalSeriesReading {
            let series: [LocalSeriesSnapshot]
            func series(ofStudyInstanceUID studyInstanceUID: String) throws -> [LocalSeriesSnapshot] { series }
            func fileCount(ofStudy study: LocalRecordIdentifier, seriesInstanceUID: String?) throws -> Int { 7 }
        }
        func series(_ uid: String, _ patient: StudyPatientIdentity?) -> LocalSeriesSnapshot {
            LocalSeriesSnapshot(studyInstanceUID: "1", seriesInstanceUID: "1.1", sopInstanceUIDs: [uid], patient: patient)
        }
        let here = Here(series: [series("a", patient("ID1", "SILVA^JOAO")), series("b", patient("ID2", "SILVA^JOANA")), series("c", nil)])
        func uids(_ patient: StudyPatientIdentity?) throws -> [String] {
            try PatientSeriesReader(reader: here, patient: patient).sopInstanceUIDs(ofStudyInstanceUID: "1", seriesInstanceUID: nil)
        }
        #expect(try uids(patient("ID2", "SILVA^JOANA")) == ["b", "c"])
        #expect(try uids(patient("ID1", "SILVA^JOAO")) == ["a", "c"])
        #expect(try uids(nil) == ["a", "b", "c"])
        let record = LocalRecordIdentifier(uri: URL(string: "x-coredata://STORE/Study/p1")!)
        #expect(try PatientSeriesReader(reader: here, patient: nil).fileCount(ofStudy: record, seriesInstanceUID: nil) == 7)
    }
}
