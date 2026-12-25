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

/// Which studies an edit made for a patient is written in.
///
/// The Patient ID alone does not say whose a study is: exams without one are of
/// anyone, and "0", "ANON" or the number of another institution are of several
/// people. The patient is the one the import files by (ImportMatching).
public enum EditedPatientRule {
    /// The patient of a study of the index.
    public struct Patient: Equatable, Sendable {
        public var patientID: String?
        public var patientUID: String?

        public init(patientID: String?, patientUID: String?) {
            self.patientID = patientID
            self.patientUID = patientUID
        }
    }

    /// The studies to edit, `study` first, and those left out: they have its
    /// Patient ID and are of another patient. Without an ID, `study` alone. A
    /// study without a patient identifier is not known to be of the same one.
    public static func studies<Study>(of study: Study, among others: [Study], patient: (Study) -> Patient) -> (edited: [Study], leftOut: [Study]) {
        let own = patient(study)
        guard let id = own.patientID, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return ([study], []) }
        var edited = [study], leftOut: [Study] = []
        for other in others {
            let its = patient(other)
            guard its.patientID == id else { continue }
            if let uid = own.patientUID, ImportMatching.isSamePatient(file: uid, study: its.patientUID) {
                edited.append(other)
            } else {
                leftOut.append(other)
            }
        }
        return (edited, leftOut)
    }
}
