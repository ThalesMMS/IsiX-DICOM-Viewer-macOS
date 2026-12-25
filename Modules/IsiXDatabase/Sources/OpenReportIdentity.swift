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

/// The study of a report opened in the session, told by what stays the same
/// when its database reads another index.
///
/// The index of a shared database is a copy of the other computer's, and each
/// update brings a new one: the objects of the former stop answering, while
/// the document stays open in the editor. The copies keep the rows of the
/// index they are made from, so the row tells the study, also once its patient
/// was corrected there. An index that was rebuilt numbers its rows again: then
/// the Study Instance UID and the patient tell it. Two patients can have
/// studies with one UID, and a report never goes to the other's.
public struct OpenReportIdentity: Sendable, Equatable {
    /// The study's row, as Core Data names it in every copy of the index.
    public let row: URL
    public let studyInstanceUID: String?
    public let patientUID: String?

    public init(row: URL, studyInstanceUID: String?, patientUID: String?) {
        self.row = row
        self.studyInstanceUID = studyInstanceUID
        self.patientUID = patientUID
    }

    public func isSameStudy(as other: OpenReportIdentity) -> Bool {
        guard studyInstanceUID == other.studyInstanceUID else { return false }
        if row == other.row { return true }
        guard studyInstanceUID != nil, let patientUID, let otherPatientUID = other.patientUID else { return false }
        return ImportMatching.isSamePatient(file: patientUID, study: otherPatientUID)
    }

    /// Which of `studies`, those of an index with this Study Instance UID, is
    /// this one: the one of its row, else the only one of its patient; nil when
    /// none is, or when nothing tells which.
    public func index(among studies: [OpenReportIdentity]) -> Int? {
        let same = studies.indices.filter { isSameStudy(as: studies[$0]) }
        return same.first { studies[$0].row == row } ?? (same.count == 1 ? same[0] : nil)
    }
}
