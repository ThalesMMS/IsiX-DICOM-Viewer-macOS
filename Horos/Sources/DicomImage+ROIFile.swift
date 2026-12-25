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
import IsiXDatabase

/// The ROIs of an image whose file is not DICOM (a NIfTI file, a photograph, a
/// page of a PDF, a frame of a movie), which no report can hold: a file of the
/// ROIs folder of its database, with the archive of their array (ImageROIFile).
extension DicomImage {
    /// The name of that file; nil for a DICOM image, whose ROIs are in a report.
    @nonobjc var roiFileName: String? {
        guard fileType()?.hasPrefix("DICOM") == false else { return nil }
        // Of its own attributes alone: one that is being deleted is of no series any more.
        let number = (numberOfSeries()?.intValue ?? 1) > 1 ? instanceNumber?.intValue ?? 0 : 0
        return ImageROIFile.name(instanceUID: sopInstanceUID(), path: path(), number: number, frame: frameID?.intValue ?? 0)
    }

    /// Where that file is or goes. Nil in a shared database: a client has no way
    /// to put it on the server, and in the folder of its copies it would be lost.
    @nonobjc var roiFilePath: String? {
        guard let name = roiFileName, let database = DicomDatabase(for: managedObjectContext), database.isLocal(),
              let folder = database.roisDirPath() else { return nil }
        return (folder as NSString).appendingPathComponent(name)
    }

    /// Has the ROIs go with the image when `change` makes it open another file,
    /// whose path can be in the name of theirs (ImageROIFile). The former file
    /// goes once the index has the new path.
    @nonobjc func keepROIFile(as change: () -> Void) {
        let former = roiFilePath
        change()
        guard let former, let path = roiFilePath, path != former,
              (try? FileManager.default.copyItem(atPath: former, toPath: path)) != nil,
              let context = managedObjectContext as? N2ManagedObjectContext else { return }
        context.perform(afterSuccessfulSave: { try? FileManager.default.removeItem(atPath: former) })
    }

    /// Has that file go once the image has left the database.
    @nonobjc func removeROIFileAfterDeletion() {
        guard let path = roiFilePath, let context = managedObjectContext as? N2ManagedObjectContext else { return }
        context.perform(afterSuccessfulSave: { try? FileManager.default.removeItem(atPath: path) })
    }
}
