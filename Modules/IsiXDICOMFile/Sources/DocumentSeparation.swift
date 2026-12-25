//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The files of a selection told apart before they are anonymized: the
/// documents (PDF, CDA, structured reports), whose text an anonymization that
/// replaces fields of the header leaves as it is, and the others.
public struct DocumentSeparation<Series: Hashable> {
    /// The positions of the files in the selection.
    public private(set) var others: [Int] = []
    public private(set) var documents: [Int] = []
    /// The series of the documents, each once, in the order of the selection.
    public private(set) var series: [Series] = []

    /// From the series of each file. One without a series is not known to be a document.
    public init(seriesOfFiles: [Series?], modality: (Series) -> String?, sopClass: (Series) -> String?) {
        var isDocument: [Series: Bool] = [:]
        for (position, item) in seriesOfFiles.enumerated() {
            guard let item else {
                others.append(position)
                continue
            }
            if isDocument[item] == nil {
                let known = TeachingCasePolicy.isDocument(modality: modality(item), sopClass: sopClass(item) ?? "")
                isDocument[item] = known
                if known { series.append(item) }
            }
            if isDocument[item] == true { documents.append(position) } else { others.append(position) }
        }
    }
}
