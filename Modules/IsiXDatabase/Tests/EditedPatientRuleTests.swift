//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXDatabase
import Testing

@Suite struct EditedPatientRuleTests {
    private struct Study { var name: String, id: String?, uid: String? }

    /// The names of the studies edited and left out, for the first of `studies`.
    private func selected(_ studies: [Study]) -> [[String]] {
        let (edited, leftOut) = EditedPatientRule.studies(of: studies[0], among: Array(studies.dropFirst())) { .init(patientID: $0.id, patientUID: $0.uid) }
        return [edited.map(\.name), leftOut.map(\.name)]
    }

    @Test func aStudyWithoutAPatientIDIsEditedAlone() {
        #expect(selected([Study(name: "Maria", id: nil, uid: "MARIA-(null)-"), Study(name: "Ana", id: nil, uid: "ANA-(null)-"),
                          Study(name: "Maria too", id: nil, uid: "MARIA-(null)-")]) == [["Maria"], []])
        for blank in ["", "  "] {
            #expect(selected([Study(name: "Maria", id: blank, uid: "MARIA--"), Study(name: "Ana", id: blank, uid: "ANA--"),
                              Study(name: "Maria too", id: blank, uid: "MARIA--")]) == [["Maria"], []])
        }
    }

    @Test func aRepeatedPatientIDDoesNotReachOtherPatients() {
        #expect(selected([Study(name: "Maria", id: "0", uid: "MARIA-0-19700101"), Study(name: "Ana", id: "0", uid: "ANA-0-19700101"),
                          Study(name: "Maria, another birth date", id: "0", uid: "MARIA-0-19710101"),
                          Study(name: "Maria again", id: "0", uid: "MARIA-0-19700101")])
            == [["Maria", "Maria again"], ["Ana", "Maria, another birth date"]])
    }

    @Test func theStudiesOfOnePatientAreEditedTogether() {
        // The import does not tell these names apart.
        #expect(selected([Study(name: "Maria", id: "42", uid: "SILVA MARIA-42-"), Study(name: "Mária", id: "42", uid: "Silva Mária-42-")]) == [["Maria", "Mária"], []])
        #expect(selected([Study(name: "Maria", id: "42", uid: "SILVA MARIA-42-")]) == [["Maria"], []])
    }

    @Test func anotherPatientIDIsNotOfThePatient() {
        // Without the ID in the patient identifier, as the preferences allow.
        #expect(selected([Study(name: "Maria", id: "42", uid: "MARIA--"), Study(name: "Maria of another", id: "43", uid: "MARIA--"),
                          Study(name: "Maria without", id: nil, uid: "MARIA--")]) == [["Maria"], []])
    }

    @Test func aStudyWithoutAPatientIdentifierIsNotGuessed() {
        #expect(selected([Study(name: "Maria", id: "42", uid: nil), Study(name: "Ana", id: "42", uid: "ANA-42-"), Study(name: "nobody", id: "42", uid: nil)])
            == [["Maria"], ["Ana", "nobody"]])
        #expect(selected([Study(name: "Ana", id: "42", uid: "ANA-42-"), Study(name: "nobody", id: "42", uid: nil)]) == [["Ana"], ["nobody"]])
    }
}
