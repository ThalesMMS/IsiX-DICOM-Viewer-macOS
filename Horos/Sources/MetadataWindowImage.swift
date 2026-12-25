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

/// The image a metadata window shows, by what it is and not by its object.
///
/// The window stays open while its database replaces its index: an update of a
/// shared one, every two minutes as it comes, a rebuild of a local one. The
/// object it held then had no context, no file and no study: a level listed no
/// image to edit, and the edits, written nowhere, were taken for applied. The
/// image is found again in the new index by its identifiers.
@MainActor struct MetadataWindowImage {
    /// The database of the image, which may be let go while the window is open:
    /// another one may have a study with the same identifiers, which is not this.
    private(set) weak var database: DicomDatabase?
    private let studyInstanceUID: String?
    private let patientUID: String?
    private let seriesInstanceUID: String?
    private let sopInstanceUID: Data
    private let frame: Int
    private let path: String?

    /// Nil for an image without identifiers, which nothing could find again.
    init?(_ image: DicomImage?, in database: DicomDatabase?) {
        guard let image, let sopInstanceUID = image.compressedSopInstanceUID else { return nil }
        self.database = database
        let series = image.series, study = series?.study
        studyInstanceUID = study?.studyInstanceUID
        patientUID = study?.patientUID
        seriesInstanceUID = series?.seriesInstanceUID
        self.sopInstanceUID = sopInstanceUID as Data
        frame = image.frameID?.intValue ?? 0
        path = image.completePath()
    }

    /// The image in the index its database has now; nil when it has it no more,
    /// or is no longer open. An exam and its copy with the same identifiers are
    /// told apart by the file, then by the patient: one that is neither is not
    /// edited in the place of the other.
    func find() -> DicomImage? {
        guard let context = database?.managedObjectContext else { return nil }
        var found: DicomImage?
        N2ManagedObjectContextPerformAndWait(context) {
            let request = NSFetchRequest<DicomImage>(entityName: "Image")
            request.predicate = NSPredicate(format: "compressedSopInstanceUID == %@", sopInstanceUID as NSData)
            let images = ((try? context.fetch(request)) ?? []).filter {
                ($0.frameID?.intValue ?? 0) == frame && $0.series?.seriesInstanceUID == seriesInstanceUID
                    && $0.series?.study?.studyInstanceUID == studyInstanceUID
            }
            found = images.first { $0.completePath() == path } ?? images.first { $0.series?.study?.patientUID == patientUID }
        }
        return found
    }

    /// Tells that there is nothing to edit: the image, or every image of the
    /// level chosen, is not in the database.
    static func tellGone() {
        HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Editing", comment: ""),
                                    message: NSLocalizedString("The images of this window are no longer in the database, so nothing was changed. The study may have been deleted, or its database closed.", comment: "Metadata window, when editing is turned on or the edits are applied after the database changed"),
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }
}
