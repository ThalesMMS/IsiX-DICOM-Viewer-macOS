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

/// What becomes of a study in the index when its files are edited.
///
/// The import files by Study Instance UID and patient (ImportMatching), so a
/// file edited to another patient goes to another study. When that is all the
/// images of a study, the study is the same and its patient was corrected: made
/// again, it would be without its report, ROIs, annotations, albums and lock,
/// which are of the study and not of the images.
public enum EditedStudyRule {
    /// What the import files by: the study and the patient of a file, or of a
    /// study of the index.
    public struct Identity: Equatable, Sendable {
        public var studyInstanceUID: String?
        public var patientUID: String?

        public init(studyInstanceUID: String?, patientUID: String?) {
            self.studyInstanceUID = studyInstanceUID
            self.patientUID = patientUID
        }

        func isSame(as study: Identity) -> Bool {
            studyInstanceUID == study.studyInstanceUID && ImportMatching.isSamePatient(file: patientUID, study: study.patientUID)
        }
    }

    public enum Outcome: Equatable, Sendable {
        /// The study keeps the edited images, and is of this patient.
        case keepsImages(patientUID: String?)
        /// Edited images go to another study.
        case divides
    }

    /// Whether an element at the top of a file is of the patient or of the study,
    /// and so the same in all the files of the study: the patient's (group 0010),
    /// Accession Number, Referring Physician's Name, Study Description and Study ID.
    public static func isOfStudy(group: UInt16, element: UInt16) -> Bool {
        group == 0x0010 || [(0x0008, 0x0050), (0x0008, 0x0090), (0x0008, 0x1030), (0x0020, 0x0010)].contains { $0 == (group, element) }
    }

    /// Those that say who the patient is: Patient's Name, Patient ID and Patient's Birth Date.
    public static func identifiesPatient(group: UInt16, element: UInt16) -> Bool {
        group == 0x0010 && [0x0010, 0x0020, 0x0030].contains(element)
    }

    /// Those that say which patient and which study a file is of. Changed in some
    /// of the files of a study alone, they make two of it.
    public static func identifiesStudy(group: UInt16, element: UInt16) -> Bool {
        identifiesPatient(group: group, element: element) || (group, element) == (0x0020, 0x000D)
    }

    /// The outcome for `study` once its edited files say `files`. The study
    /// takes the patient of its files only when no image it shows stays behind
    /// (`editsEveryImage`), and when no other study of the index is that one
    /// already (`isTaken`, asked with the patient): the import would file by
    /// either. Files of another Study Instance UID, which a merge of the index
    /// alone brought, leave whatever the study does.
    public static func outcome(of study: Identity, files: [Identity], editsEveryImage: Bool, isTaken: (String) -> Bool) -> Outcome {
        if files.allSatisfy({ $0.isSame(as: study) }) { return .keepsImages(patientUID: study.patientUID) }
        let own = files.filter { $0.studyInstanceUID == study.studyInstanceUID }
        guard editsEveryImage, let first = own.first, let patientUID = first.patientUID, own.allSatisfy({ $0.isSame(as: first) }),
              !isTaken(patientUID) else { return .divides }
        return .keepsImages(patientUID: patientUID)
    }

    /// The rows the edited files had before, `edited`, that those the import made
    /// of these files, `read`, took the place of. Every frame of a file has a
    /// row, and an edit is of the file: all of them count, whichever frame it was
    /// asked for. A row that was read again is the same one, and a file that
    /// could not be read again keeps the rows it had.
    public static func replacedRows<Row: Hashable>(of edited: [(row: Row, path: String)], by read: [(row: Row, path: String)]) -> [Row] {
        let rows = Set(read.map(\.row)), paths = Set(read.map(\.path))
        return edited.filter { !rows.contains($0.row) && paths.contains($0.path) }.map(\.row)
    }
}
