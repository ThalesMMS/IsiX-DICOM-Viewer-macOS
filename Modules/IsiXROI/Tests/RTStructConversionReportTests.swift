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
import IsiXROI

/// What the user is told after an RT structure set was converted.
struct RTStructConversionReportTests {
    private func report(_ change: (inout RTStructConversionReport) -> Void = { _ in }) -> RTStructConversionReport {
        var report = RTStructConversionReport()
        (report.contours, report.savedROIs) = (4, 4)
        change(&report)
        return report
    }

    @Test func aCompleteConversionSaysNothing() {
        #expect(report().isComplete)
        #expect(report().message == nil)
        // A scout of the series, on which no contour is.
        #expect(report { $0.imagesWithoutPlane = 1 }.message == nil)
    }

    @Test func aFailureSaysWhy() {
        #expect(RTStructConversionReport(failure: .missingSeries(["1.2.3", "1.2.4"])).message?.hasSuffix("1.2.3\n1.2.4") == true)
        let failures: [RTStructConversionReport.Failure] = [.incomplete("ROIContourSequence not found"), .missingSeries([]), .sharedDatabase, .failed]
        #expect(Set(failures.compactMap { RTStructConversionReport(failure: $0).message }).count == failures.count)
        // A structure set of no contours says what an incomplete one does.
        #expect(report { ($0.contours, $0.savedROIs) = (0, 0) }.message == RTStructConversionReport(failure: failures[0]).message)
    }

    @Test func whatIsLeftOutIsCounted() {
        let changes: [((inout RTStructConversionReport) -> Void, String)] = [
            ({ $0.contoursWithoutImage = 3 }, ": 3"),
            ({ $0.unsupportedContours = ["OPEN_PLANAR": 2] }, "(OPEN_PLANAR): 2"),
            ({ $0.damagedContours = 5 }, ": 5"),
            ({ $0.unreadableFiles = ["a", "b"] }, ": 2"),
            ({ $0.unreadableArchives = 6 }, ": 6"),
            ({ $0.unsavedImages = 1 }, ": 1")
        ]
        for (change, end) in changes {
            let part = report(change), nothing = report { change(&$0); $0.savedROIs = 0 }
            #expect(!part.isComplete)
            #expect(part.message?.hasSuffix(end) == true)
            #expect(part.message?.contains(": 4\n") == true)
            #expect(nothing.message?.hasSuffix(end) == true)
            #expect(nothing.message?.contains(": 4\n") == false)
        }
    }

    @Test func imagesWithoutAPlaneExplainTheContoursThatFoundNone() {
        let message = report { ($0.savedROIs, $0.contoursWithoutImage, $0.imagesWithoutPlane) = (0, 4, 12) }.message
        #expect(message?.hasSuffix("Enhanced CT: 12") == true)
    }
}
