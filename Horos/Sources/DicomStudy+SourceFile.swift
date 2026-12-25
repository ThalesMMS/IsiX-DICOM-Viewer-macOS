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
import IsiXDatabase
import IsiXDICOMFile

/// What a study is, read from its files and its series rather than from the
/// reports the application adds to it.
extension DicomStudy {

    /// The file of the study to read what the study is from: that of the first
    /// image of its image series that exists, else of any of its series. The
    /// structured reports the application writes for ROIs, annotations and
    /// reports have no study date, no institution and a modality of their own,
    /// so they are read only when the study has nothing else. `path` answers
    /// where the file of an image is.
    @nonobjc func sourceFile(at path: (DicomImage) -> String?) -> String? {
        let shown = (imageSeries() ?? []).compactMap { $0 as? DicomSeries }
        let others = (allSeries() ?? []).compactMap { $0 as? DicomSeries }.filter { !shown.contains($0) }
        for series in shown + others {
            for case let image as DicomImage in series.sortedImages() ?? [] {
                if let file = path(image), !file.isEmpty, FileManager.default.fileExists(atPath: file) { return file }
            }
        }
        return nil
    }

    /// The modalities of the image series of the study, as one value; nil when
    /// it has only documents. A PDF, or the dose report of a scanner, is not
    /// what the exam was made with.
    @nonobjc var imageModalities: String? {
        StudyMetadataCSV.modalities((imageSeries() ?? []).compactMap { $0 as? DicomSeries }
            .filter { !DICOMSOPClass.isPDF($0.seriesSOPClassUID) && !DICOMSOPClass.isStructuredReport($0.seriesSOPClassUID) }
            .map { $0.modality })
    }
}
