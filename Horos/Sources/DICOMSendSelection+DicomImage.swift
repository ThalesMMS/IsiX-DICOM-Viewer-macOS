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
import IsiXDICOMNetwork

extension DICOMSendSelection {
    /// The images chosen for a send, as values the send reads, on the thread
    /// of their context. The series the app keeps as DICOM SR for itself are
    /// told by the predicates the send has always filtered them with.
    static func items(of images: [DicomImage]) -> [Item] {
        let appSeries = ExportSeriesFilter.predicates(), keyImage = NSPredicate(format: "isKeyImage == YES")
        return images.map { image in
            let study = image.series?.study
            return Item(patientUID: study?.patientUID, patientName: study?.name, path: image.completePathResolved(),
                        isAppSeries: !appSeries.allSatisfy { $0.evaluate(with: image) }, isKeyImage: keyImage.evaluate(with: image),
                        isSecondaryCapture: image.modality?.range(of: "SC", options: .caseInsensitive) != nil,
                        study: study.map { "\($0.patientUID ?? "") \($0.studyInstanceUID ?? "")" }, sopInstanceUID: image.sopInstanceUID())
        }
    }

    /// What the app keeps as DICOM SR for the studies of `images`: the ROIs of
    /// those images, the annotations as last written and the report.
    static func companions(of images: [DicomImage]) -> [Companion] {
        let annotated = Set(images.compactMap { $0.sopInstanceUID() })
        var seen = Set<ObjectIdentifier>(), companions: [Companion] = []
        for study in images.compactMap({ $0.series?.study }) where seen.insert(ObjectIdentifier(study)).inserted {
            let rois = (study.roiSRSeries()?.images ?? []).compactMap { $0 as? DicomImage }
                .compactMap { sr in annotatedImage(ofComment: sr.comment).map { (sr: sr, image: $0) } }
                .filter { annotated.contains($0.image) }.sorted { ($0.sr.comment ?? "") < ($1.sr.comment ?? "") }
            companions += zip(items(of: rois.map(\.sr)), rois).map { Companion(item: $0, annotates: $1.image) }
            let whole = [study.annotationsSRImage(), study.reportImage()].compactMap { $0 }
            companions += items(of: whole).map { Companion(item: $0, annotates: nil) }
        }
        return companions
    }
}
