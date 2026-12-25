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

struct StudyFillingTests {
    @Test func anOwnReportOnlyCompletesAStudyWithImages() {
        // It is always read for its fields.
        #expect(StudyFilling.of(isNew: false, rereads: true, empties: false, isOwnReport: true, known: .images) == .completes)
        #expect(StudyFilling.of(isNew: false, rereads: true, empties: true, isOwnReport: true, known: .images) == .completes)
        #expect(StudyFilling.completes.takes("OLD", over: "NEW") == false)
        #expect(StudyFilling.completes.takes("OLD", over: nil) && StudyFilling.completes.takes("OLD", over: ""))
        #expect(StudyFilling.completes.takes(nil, over: nil) == false)
        #expect(StudyFilling.completes.takes("Chest", over: "unnamed", .description) && StudyFilling.completes.takes("7", over: "0", .studyID))
        #expect(StudyFilling.completes.takes(Date(timeIntervalSince1970: 0), over: Date(timeIntervalSince1970: 9)) == false)
    }

    @Test func aStudyOfReportsAloneTakesTheirFieldsAndThenThoseOfItsImages() {
        #expect(StudyFilling.of(isNew: true, rereads: true, empties: false, isOwnReport: true, known: .nothing) == .replaces)
        #expect(StudyFilling.of(isNew: false, rereads: true, empties: false, isOwnReport: true, known: .ownReports) == .corrects)
        let first = StudyFilling.of(isNew: false, rereads: false, empties: false, isOwnReport: false, known: .ownReports)
        #expect(first == .corrects)
        #expect(first.takes("NEW", over: "OLD") && !first.takes(nil, over: "OLD"))
        #expect(StudyFilling.of(isNew: false, rereads: false, empties: false, isOwnReport: false, known: .nothing) == .leaves)
        #expect(StudyFilling.Known(seriesKeys: ["OsiriX ROI SR", "OsiriX Report SR"]) == .ownReports)
        #expect(StudyFilling.Known(seriesKeys: ["OsiriX ROI SR", "1.2.3"]) == .images && StudyFilling.Known(seriesKeys: [nil]) == .images)
        #expect(StudyFilling.Known(seriesKeys: []) == .nothing)
    }

    @Test func otherFilesFillAsBefore() {
        #expect(StudyFilling.of(isNew: false, rereads: false, empties: false, isOwnReport: false, known: .images) == .leaves)
        #expect(StudyFilling.of(isNew: false, rereads: true, empties: false, isOwnReport: false, known: .images) == .corrects)
        #expect(StudyFilling.of(isNew: false, rereads: true, empties: true, isOwnReport: false, known: .images) == .replaces)
        #expect(StudyFilling.replaces.takes(nil, over: "OLD") && !StudyFilling.leaves.takes("NEW", over: nil))
    }

    @Test func theAppsReportsAreToldByTheirNames() {
        #expect(["OsiriX ROI SR", "OsiriX Annotations SR", "OsiriX Report SR", "OsiriX WindowsState SR"].allSatisfy(StudyFilling.isOwnReport))
        #expect(!StudyFilling.isOwnReport("Dose report") && !StudyFilling.isOwnReport(nil))
    }

    @Test func theDateReadAgainIsTheEarliestOfTheImagesNow() {
        let undefined = Date(timeIntervalSince1970: -1), old = Date(timeIntervalSince1970: 1_452_384_000), new = Date(timeIntervalSince1970: 1_768_003_200)
        #expect(StudyFilling.date(ofImages: [new, new], undefined: undefined) == new)
        #expect(StudyFilling.date(ofImages: [new, nil, old, undefined], undefined: undefined) == old)
        #expect(StudyFilling.date(ofImages: [nil, undefined], undefined: undefined) == nil)
        #expect(StudyFilling.date(ofImages: [], undefined: undefined) == nil)
    }
}
