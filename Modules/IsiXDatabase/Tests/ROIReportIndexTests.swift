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
import Testing
@testable import IsiXDatabase

/// The reports of the image asked for come from the index as they came from a
/// predicate over all the reports of the study, asked once per image.
@Suite struct ROIReportIndexTests {

    /// A row of the reports' series.
    private final class Report: NSObject {
        @objc let comment: String?
        init(_ comment: String?) { self.comment = comment }
    }

    private func filtered(_ reports: [Report], _ name: String?) -> [Report] {
        let predicate = name.map { NSPredicate(format: "comment == %@", $0) } ?? NSPredicate(format: "comment == nil")
        return reports.filter { predicate.evaluate(with: $0) }
    }

    @Test func reportsAreThoseTheFilterFinds() {
        // Two frames of one instance, two reports of one image, one without a
        // comment, and one of an image that is not in the study.
        let reports = ["1.2.3-0", "1.2.3-1", nil, "1.2.4-0", "1.2.3-0", "9.9-0", "1.2.3-10"].map(Report.init)
        let index = ROIReportIndex(reports) { $0.comment }
        // One UID asked twice, frames without a report, an image without any and one without a UID.
        for name in ["1.2.3-0", "1.2.3-0", "1.2.3-1", "1.2.3-2", "1.2.3-10", "1.2.4-0", "1.2.4-1", "7.7-0", "", nil] {
            let found = index.reports(filedUnder: name), expected = filtered(reports, name)
            #expect(found.count == expected.count && zip(found, expected).allSatisfy { $0 === $1 }, "\(name ?? "nil")")
        }
        #expect(index.reports(filedUnder: "1.2.3-0").count == 2 && index.reports(filedUnder: nil).count == 1)
        #expect(ROIReportIndex([Report]()) { $0.comment }.reports(filedUnder: nil).isEmpty)
    }

    @Test func eachReportIsReadOnce() {
        let reports = (0..<1000).map { Report("1.2.840.113619.2.55.3.604688119.971.\($0)-0") }
        var reads = 0, found = 0
        let elapsed = ContinuousClock().measure {
            let index = ROIReportIndex(reports) { reads += 1; return $0.comment }
            for image in 0..<1000 { found += index.reports(filedUnder: "1.2.840.113619.2.55.3.604688119.971.\(image)-0").count }
        }
        #expect(reads == 1000 && found == 1000)
        // Without optimization, and with the Mac at work: the search itself takes about a millisecond.
        #expect(elapsed < .milliseconds(20))
    }
}
