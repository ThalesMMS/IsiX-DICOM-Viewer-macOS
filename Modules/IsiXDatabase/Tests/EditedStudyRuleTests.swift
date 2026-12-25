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

@Suite struct EditedStudyRuleTests {
    private typealias Identity = EditedStudyRule.Identity
    private let study = Identity(studyInstanceUID: "1.2", patientUID: "SILVA MARIA-42-19700101")

    private func outcome(_ files: [Identity], every: Bool = true, taken: String? = nil) -> EditedStudyRule.Outcome {
        EditedStudyRule.outcome(of: study, files: files, editsEveryImage: every, isTaken: { $0 == taken })
    }
    private func file(_ patientUID: String?, study uid: String = "1.2") -> Identity { Identity(studyInstanceUID: uid, patientUID: patientUID) }

    @Test func aStudyFollowsThePatientOfAllItsImages() {
        #expect(outcome([file("SOUZA MARIA-42-19700101"), file("souza maria-42-19700101")]) == .keepsImages(patientUID: "SOUZA MARIA-42-19700101"))
    }

    @Test func anEditOfAnythingElseLeavesTheStudyAsItIs() {
        let same = EditedStudyRule.Outcome.keepsImages(patientUID: study.patientUID)
        #expect(outcome([file("SILVA MARIA-42-19700101")], every: false) == same)
        // The import does not tell these apart.
        #expect(outcome([file("Silva Mária-42-19700101")], every: false) == same)
        #expect(outcome([file(nil)]) == same)
        // No edited file could be read.
        #expect(outcome([]) == same)
    }

    @Test func aStudyWithImagesLeftBehindDoesNotFollow() {
        #expect(outcome([file("SOUZA MARIA-42-19700101")], every: false) == .divides)
        // Part of the files refused the edit.
        #expect(outcome([file("SOUZA MARIA-42-19700101"), file("SILVA MARIA-42-19700101")]) == .divides)
        #expect(outcome([file("SOUZA MARIA-42-19700101"), file("SOUZA ANA-42-19700101")]) == .divides)
    }

    @Test func aStudyDoesNotBecomeOneTheIndexAlreadyHas() {
        #expect(outcome([file("SOUZA MARIA-42-19700101")], taken: "SOUZA MARIA-42-19700101") == .divides)
        #expect(outcome([file("SOUZA MARIA-42-19700101")], taken: "ROE JOHN-7-") == .keepsImages(patientUID: "SOUZA MARIA-42-19700101"))
    }

    @Test func imagesOfAnotherStudyUIDLeave() {
        #expect(outcome([file("SILVA MARIA-42-19700101", study: "1.3")]) == .divides)
        // A merge of the index alone put them here: the study's own decide.
        #expect(outcome([file("ROE JOHN-7-", study: "1.3"), file("SOUZA MARIA-42-19700101")]) == .keepsImages(patientUID: "SOUZA MARIA-42-19700101"))
    }

    /// The rows of the index as the edits leave them: those of before and those
    /// read again, without the replaced ones.
    private func rows(before: [(row: Int, path: String)], read: [(row: Int, path: String)]) -> [Int] {
        let replaced = EditedStudyRule.replacedRows(of: before, by: read)
        return Set(before.map(\.row) + read.map(\.row)).subtracting(replaced).sorted()
    }
    private let clip = [(row: 1, path: "clip"), (row: 2, path: "clip"), (row: 3, path: "clip")]

    @Test func aClipGivenAnotherPatientLeavesNoFrameBehind() {
        // The import made three rows in the other study, whichever frame the edit was asked for.
        let read = [(row: 11, path: "clip"), (row: 12, path: "clip"), (row: 13, path: "clip")]
        #expect(EditedStudyRule.replacedRows(of: clip, by: read) == [1, 2, 3])
        #expect(rows(before: clip, read: read) == [11, 12, 13])
        // The study took the patient first: the rows were found again in it.
        #expect(rows(before: clip, read: clip) == [1, 2, 3])
    }

    @Test func aClipGivenAnotherInstanceNumberIsOneSeries() {
        // The number is in the key of a clip's series, so all its rows are new, in the same study as another image.
        let read = [(row: 21, path: "clip"), (row: 22, path: "clip"), (row: 23, path: "clip")]
        #expect(rows(before: clip + [(row: 4, path: "other")], read: read) == [4, 21, 22, 23])
    }

    @Test func anImageGivenAnotherSOPInstanceUIDIsOneRow() {
        // In the same series: the number of series says nothing of it.
        #expect(rows(before: [(row: 5, path: "image")], read: [(row: 31, path: "image")]) == [31])
    }

    @Test func aFileThatCouldNotBeReadAgainKeepsItsRows() {
        #expect(EditedStudyRule.replacedRows(of: clip, by: []).isEmpty)
        #expect(rows(before: clip + [(row: 5, path: "image")], read: [(row: 31, path: "image")]) == [1, 2, 3, 31])
    }

    @Test func editsOfThePatientAndTheStudyAreOfAllItsFiles() {
        let ofStudy: [(UInt16, UInt16)] = [(0x0010, 0x0010), (0x0010, 0x0040), (0x0008, 0x0050), (0x0008, 0x0090), (0x0008, 0x1030), (0x0020, 0x0010)]
        #expect(ofStudy.allSatisfy { EditedStudyRule.isOfStudy(group: $0.0, element: $0.1) })
        // Series Description, Series Number, Content Date, Instance Number, Study Instance UID, Window Center.
        let others: [(UInt16, UInt16)] = [(0x0008, 0x103E), (0x0020, 0x0011), (0x0008, 0x0023), (0x0020, 0x0013), (0x0020, 0x000D), (0x0028, 0x1050)]
        #expect(!others.contains { EditedStudyRule.isOfStudy(group: $0.0, element: $0.1) })
        #expect(EditedStudyRule.identifiesPatient(group: 0x0010, element: 0x0030) && !EditedStudyRule.identifiesPatient(group: 0x0010, element: 0x0040))
        // The patient and Study Instance UID; not Study ID, Series Instance UID or the sex.
        let identity: [(UInt16, UInt16)] = [(0x0010, 0x0010), (0x0010, 0x0020), (0x0010, 0x0030), (0x0020, 0x000D)]
        #expect(identity.allSatisfy { EditedStudyRule.identifiesStudy(group: $0.0, element: $0.1) })
        let notIdentity: [(UInt16, UInt16)] = [(0x0020, 0x0010), (0x0020, 0x000E), (0x0010, 0x0040), (0x0008, 0x1030)]
        #expect(!notIdentity.contains { EditedStudyRule.identifiesStudy(group: $0.0, element: $0.1) })
    }
}
