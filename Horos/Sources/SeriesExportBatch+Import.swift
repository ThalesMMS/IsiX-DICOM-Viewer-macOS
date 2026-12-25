//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXDICOMFile

extension SeriesExportBatch {
    /// The files to import: all those written when none failed. After a failure
    /// the user is told once, with how many were written, and chooses whether
    /// the incomplete series is imported; the files of one that is not are deleted.
    @MainActor func filesToImport() -> [String] {
        guard failed else { return files }
        let told = String(format: NSLocalizedString("A DICOM file could not be created, and the export stopped: %d of %d images were written.", comment: "Alert when the export of a DICOM series stops at an image that cannot be written; how many were, and how many the series was to have"),
                          files.count, total)
        if files.isEmpty {
            HorosAlertPanel.runCritical(title: NSLocalizedString("Error", comment: ""), message: told,
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        } else if HorosAlertPanel.runCritical(title: NSLocalizedString("Error", comment: ""),
                                              message: told + "\n\n" + NSLocalizedString("Do you want to import the incomplete series, or delete it?", comment: "After how many images of a DICOM series were written; the buttons are Import and Delete"),
                                              defaultButton: NSLocalizedString("Import", comment: ""),
                                              alternateButton: NSLocalizedString("Delete", comment: ""), otherButton: nil) != HorosAlertDefaultResponse {
            discard()
        }
        return files
    }
}
