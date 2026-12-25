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
@testable import IsiXDatabase

@Suite struct StudyMarksTests {
    @Test func onlyANoteALockOrAReportIsKept() {
        #expect(StudyMarks(studyInstanceUID: "1.2", patientUID: "A", note: nil, isLocked: false) == nil)
        #expect(StudyMarks(studyInstanceUID: "1.2", patientUID: "A", note: "", isLocked: false) == nil)
        #expect(StudyMarks(studyInstanceUID: "", patientUID: "A", note: "x", isLocked: true) == nil)
        #expect(StudyMarks(studyInstanceUID: "1.2", patientUID: "A", note: "", isLocked: true)?.note == nil)
        #expect(StudyMarks(studyInstanceUID: "1.2", patientUID: "A", note: "x", isLocked: false)?.isLocked == false)
        let report = StudyMarks.Report(stored: "REPORTS/a.rtf", isOfTheOnlyStudy: true)
        #expect(StudyMarks(studyInstanceUID: "1.2", patientUID: "A", note: nil, isLocked: false, report: report)?.report?.stored == "REPORTS/a.rtf")
        #expect(StudyMarks.Report(stored: "", isOfTheOnlyStudy: true) == nil && StudyMarks.Report(stored: nil, isOfTheOnlyStudy: true) == nil)
    }

    @Test func aReportGoesBackToItsStudyAndToNoOtherPatient() {
        func marks(_ patient: String, _ stored: String?, only: Bool, uid: String = "1.2") -> StudyMarks {
            StudyMarks(studyInstanceUID: uid, patientUID: patient, note: "x", isLocked: false, report: .init(stored: stored, isOfTheOnlyStudy: only))!
        }
        func report(_ patient: String?, only: Bool, in marks: [StudyMarks]) -> String? {
            StudyMarks.report(ofStudy: "1.2", patientUID: patient, isTheOnlyStudy: only, in: marks)
        }
        let two = [marks("DOE-1", "REPORTS/doe.rtf", only: false), marks("ROE-2", "REPORTS/roe.rtf", only: false)]
        #expect(report("roe-2", only: false, in: two) == "REPORTS/roe.rtf")
        #expect(report("OTHER-3", only: true, in: two) == nil)
        // The other study of the UID had no report, or is not there any more.
        #expect(report("ROE-2", only: true, in: [marks("DOE-1", "REPORTS/doe.rtf", only: false)]) == nil)
        #expect(report("ROE-2", only: true, in: [marks("DOE-1", "REPORTS/doe.rtf", only: false), marks("ROE-2", nil, only: false)]) == nil)
        // The patient of the files is not the one a unification wrote in the index alone.
        #expect(report("ROE-2", only: true, in: [marks("DOE-1", "REPORTS/doe.rtf", only: true)]) == "REPORTS/doe.rtf")
        #expect(report("ROE-2", only: false, in: [marks("DOE-1", "REPORTS/doe.rtf", only: true)]) == nil)
        #expect(report("DOE-1", only: true, in: [marks("DOE-1", "REPORTS/doe.rtf", only: true, uid: "1.3")]) == nil)
    }

    @Test func aFileWrittenBeforeTheReportsWereKeptIsRead() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).plist").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(([["studyInstanceUID": "1.2", "note": "x", "isLocked": true]] as NSArray).write(toFile: path, atomically: true))
        #expect(try StudyMarks.read(fromFile: path) == [StudyMarks(studyInstanceUID: "1.2", patientUID: nil, note: "x", isLocked: true)!])
    }

    @Test func theFileGivesBackWhatWasWritten() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).plist").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let marks = [StudyMarks(studyInstanceUID: "1.2", patientUID: "A", note: "line 1\nlinha 2 é", isLocked: true),
                     StudyMarks(studyInstanceUID: "1.3", patientUID: nil, note: nil, isLocked: true,
                                report: .init(stored: "REPORTS/a.rtf", isOfTheOnlyStudy: false))].compactMap { $0 }
        try StudyMarks.write(marks, toFile: path)
        #expect(try StudyMarks.read(fromFile: path) == marks)
        #expect(throws: (any Error).self) { try StudyMarks.read(fromFile: path + ".missing") }
    }

    @Test func aStudyIsNamedByItsUIDAndItsPatient() throws {
        let marks = try #require(StudyMarks(studyInstanceUID: "1.2", patientUID: "DOE^JANE-1", note: "x", isLocked: false))
        #expect(marks.areOf(studyInstanceUID: "1.2", patientUID: "doe^jane-1"))
        #expect(!marks.areOf(studyInstanceUID: "1.2", patientUID: "ROE^RICHARD-2"))
        #expect(!marks.areOf(studyInstanceUID: "1.2", patientUID: nil))
        #expect(!marks.areOf(studyInstanceUID: "1.3", patientUID: "DOE^JANE-1"))
        // A volume listed by its number then, and by the name it arrived with now.
        let volume = try #require(StudyMarks(studyInstanceUID: "3.nii-00112233aabbccdd", patientUID: "3.NII-3.NII-", note: "x", isLocked: true))
        #expect(volume.areOf(studyInstanceUID: "3.nii-00112233aabbccdd", patientUID: "BALL.NII-3.NII-"))
        #expect(!volume.areOf(studyInstanceUID: "3.nii-ddccbbaa33221100", patientUID: "3.NII-3.NII-"))
    }
}
