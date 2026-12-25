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
import IsiXROI
import Testing

struct ProstateReportTests {
    typealias Draft = ProstateReport

    func image(_ sequence: String, frame: Int, roi: UUID, study: String = "one") -> Draft.Illustration {
        let source = Draft.Source(studyKey: study, seriesUID: sequence, instanceUID: "image-" + sequence, frame: frame, roi: roi)
        return .init(source: source, fingerprint: "original", caption: "slice", image: Data([1]))
    }

    @Test func twoLesionsKeepTheirImagesWithoutInferringACategory() throws {
        let first = UUID()
        var report = Draft(studyKey: "one")
        report.lesions = [.init(), .init()]
        report.lesions[0].images = [image("T2", frame: 2, roi: first), image("ADC", frame: 7, roi: UUID())]
        report.lesions[1].images = [image("T2", frame: 9, roi: UUID())]
        report.lesions[0].findings.fields[.location] = "PZ"
        report.lesions[0].findings.category = 3
        let saved = try JSONEncoder().encode(report)
        let copy = try JSONDecoder().decode(Draft.self, from: saved)
        #expect(copy == report)
        #expect(copy.findings.category == nil && copy.lesions[1].findings.fields.isEmpty)
        try copy.verify(for: "one") { _ in ["original"] }
        #expect(throws: Draft.Review.study) { try copy.validate(for: "two") }
        #expect(throws: Draft.Review.missing) {
            try copy.verify(for: "one") { $0.roi == first ? [] : ["original"] }
        }
        #expect(throws: Draft.Review.edited) {
            try copy.verify(for: "one") { $0.seriesUID == "ADC" ? ["edited"] : ["original"] }
        }
        #expect(throws: Draft.Review.duplicate) {
            try copy.verify(for: "one") { _ in ["original", "original"] }
        }
    }

    @Test func refuseAnotherStudyDuplicateLinksAndUnreviewedLesions() {
        var report = Draft(studyKey: "one")
        report.lesions = [.init()]
        #expect(throws: Draft.Review.missing) { try report.verify(for: "one") { _ in [] } }
        report.lesions[0].images = [image("DWI", frame: 1, roi: UUID(), study: "two")]
        #expect(throws: Draft.Review.study) { try report.validate(for: "one") }
        let reference = image("ADC", frame: 0, roi: UUID())
        report.lesions[0].images = [reference, reference]
        #expect(throws: Draft.Review.duplicate) { try report.validate(for: "one") }
        report.lesions[0].images = [reference]
        report.findings.category = 6
        #expect(throws: Draft.Review.invalid) { try report.validate(for: "one") }
    }

    @Test func anotherKeyKeepsTheTextsLesionsAndLinks() throws {
        var report = Draft(studyKey: "one")
        report.findings.fields[.impression] = "PZ lesion"
        report.lesions = [.init()]
        report.lesions[0].findings.category = 4
        report.lesions[0].images = [image("T2", frame: 2, roi: UUID()), image("ADC", frame: 7, roi: UUID())]
        // A draft saved before the owner was recorded has no such field.
        let former = try JSONDecoder().decode(Draft.self, from: JSONEncoder().encode(report))
        #expect(former.owner == nil)

        let owner = Draft.Owner(studyInstanceUID: "1.2", patientID: "7", patient: "DOE · 7")
        let moved = former.rekeyed(to: "two", owner: owner)
        try moved.verify(for: "two") { _ in ["original"] }
        #expect(throws: Draft.Review.study) { try moved.validate(for: "one") }
        #expect(moved.owner == owner && moved.findings == report.findings)
        #expect(moved.lesions[0].findings == report.lesions[0].findings)
        let sources = (moved.lesions[0].images + report.lesions[0].images).map(\.source)
        #expect(sources.map(\.roi)[..<2] == sources.map(\.roi)[2...] && sources.map(\.frame) == [2, 7, 2, 7])
        #expect(moved.lesions[0].images.map(\.image) == report.lesions[0].images.map(\.image))
        #expect(try JSONDecoder().decode(Draft.self, from: JSONEncoder().encode(moved)) == moved)
    }
}
