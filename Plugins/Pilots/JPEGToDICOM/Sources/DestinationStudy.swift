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
import IsiXPluginKit

/// The study the images are written into, and how the open panel names it.
enum DestinationStudy {
    struct Failure: Error, LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// The one study selected in the database window. The images take the
    /// identity of its patient, so none is chosen among several.
    @MainActor static func selected(in database: IsiXDatabase) throws -> IsiXStudy {
        let selected = try database.selectedStudies()
        guard let study = selected.first else {
            throw Failure(reason: "First select, in the database window, the study the images go to.")
        }
        guard selected.count == 1 else {
            throw Failure(reason: "\(selected.count) studies are selected in the database window. Select only the one the images go to.")
        }
        // The application finds the study to write to by its UID, which an exam
        // and its anonymized copy can share: it could be the other patient's.
        let sameUID = try database.studies(matching: IsiXStudyQuery(studyInstanceUID: study.studyInstanceUID))
        guard sameUID.count < 2 else {
            throw Failure(reason: "The database has \(sameUID.count) studies with the Study Instance UID of the selected one, "
                          + "and the images could go to another of them.")
        }
        // The window can show a shared database, whose studies are not written
        // to: one of this computer with the same UID would get the images.
        guard sameUID == [study] else {
            throw Failure(reason: "The selected study is not in the database of this computer. Select one that is.")
        }
        return study
    }

    /// What the open panel says: the patient, the date and the description of
    /// the study, those it has.
    static func message(for study: IsiXStudy) -> String {
        func text(_ value: String?) -> String? {
            value.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let patient = (text(study.patientName) ?? "a patient without a name") + (text(study.patientID).map { " (ID \($0))" } ?? "")
        let parts = [patient, study.studyDate?.formatted(date: .abbreviated, time: .omitted), text(study.studyDescription)]
        return "Select images or folders of images to convert to DICOM in the study of " + parts.compactMap(\.self).joined(separator: ", ")
    }
}
