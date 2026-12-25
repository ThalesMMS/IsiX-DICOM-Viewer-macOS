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
@testable import IsiXDatabase

/// Which files a rebuild that keeps the index leaves where the user put them.
@Suite struct RebuildFilingTests {
    private func row(_ instance: String = "1.1.1", frame: Int = 0, study: String? = "1", patient: String? = "DOE-1", series: String? = "1.1") -> ImportMatching.FiledRow {
        .init(sopInstanceUID: instance, frame: frame, studyUID: study, patientUID: patient, seriesKey: series)
    }
    private func isElsewhere(_ rows: [ImportMatching.FiledRow], frames: Int = 1, instances: [ImportMatching.FiledInstance]? = nil, patient: String? = "DOE-1") -> Bool {
        ImportMatching.isFiledElsewhere(rows, instances: instances ?? [.init(sopInstanceUID: "1.1.1", seriesKeys: ["1.1", "1.1-former"])],
                                        frames: frames, studyUID: "1", patientUID: patient)
    }

    @Test func aFileMovedInTheIndexAloneStaysWhereItIs() {
        #expect(isElsewhere([row(series: "1.2")]))                   // merged series
        #expect(isElsewhere([row(series: "1.1RP-2")]))               // split in 4D
        #expect(isElsewhere([row(study: "2")]))                      // merged studies
        #expect(isElsewhere([row(patient: "ROE-2")]))                // another patient
        #expect(isElsewhere([row(series: nil)]))
    }

    @Test func aFileWhereItSaysIsReadAsBefore() {
        #expect(!isElsewhere([row()]))
        #expect(!isElsewhere([row(series: "1.1-former")]))
        #expect(!isElsewhere([row(patient: "doe-1")]))
        #expect(!isElsewhere([row(patient: nil)]))
        #expect(!isElsewhere([row()], patient: nil))
        // Also with the second row an earlier rebuild gave it.
        #expect(!isElsewhere([row(), row(series: "1.2")]))
    }

    @Test func aFileWithoutARowIsIndexed() {
        #expect(!isElsewhere([]))
        #expect(!isElsewhere([row("9.9.9", series: "1.2")]))         // the row of another image
        #expect(!isElsewhere([row(series: "1.2")], instances: []))
    }

    @Test func everyFrameAndEverySeriesOfTheFileCounts() {
        let split = [row(frame: 0, series: "1.1RP-1"), row(frame: 1, series: "1.1RP-2"), row(frame: 2, series: "1.1RP-1")]
        #expect(isElsewhere(split, frames: 3))
        #expect(!isElsewhere(split, frames: 4))
        #expect(isElsewhere([row(frame: 0), row(frame: 1, series: "1.2")], frames: 2))
        let two: [ImportMatching.FiledInstance] = [.init(sopInstanceUID: "1.1.1", seriesKeys: ["1.1"]), .init(sopInstanceUID: "1.1.2", seriesKeys: ["1.3"])]
        #expect(isElsewhere([row(), row("1.1.2", series: "1.1")], instances: two))
        #expect(!isElsewhere([row(series: "1.9")], instances: two))
        #expect(!isElsewhere([row(), row("1.1.2", series: "1.3")], instances: two))
    }
}
