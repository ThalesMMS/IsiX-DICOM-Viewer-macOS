//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
@testable import IsiXDICOMFile

struct DocumentSeparationTests {
    private struct Series: Hashable {
        let modality: String?
        let sopClass: String?
    }

    private static let ct = Series(modality: "CT", sopClass: "1.2.840.10008.5.1.4.1.1.2")
    private static let pdf = Series(modality: "OT", sopClass: "1.2.840.10008.5.1.4.1.1.104.1")
    private static let cda = Series(modality: nil, sopClass: "1.2.840.10008.5.1.4.1.1.104.2")
    private static let report = Series(modality: "SR", sopClass: "1.2.840.10008.5.1.4.1.1.88.33")

    private func separation(_ files: [Series?]) -> DocumentSeparation<Series> {
        DocumentSeparation(seriesOfFiles: files, modality: \.modality, sopClass: \.sopClass)
    }

    @Test func documentsAreToldFromImages() {
        let found = separation([Self.ct, Self.pdf, Self.ct, Self.cda, Self.report, Self.report, Self.ct])
        #expect(found.others == [0, 2, 6])
        #expect(found.documents == [1, 3, 4, 5])
        #expect(found.series == [Self.pdf, Self.cda, Self.report])
    }

    @Test func imagesAloneHaveNoDocuments() {
        let unknown = Series(modality: nil, sopClass: nil)
        let found = separation([Self.ct, nil, unknown])
        #expect(found.others == [0, 1, 2])
        #expect(found.documents.isEmpty && found.series.isEmpty)
    }
}
