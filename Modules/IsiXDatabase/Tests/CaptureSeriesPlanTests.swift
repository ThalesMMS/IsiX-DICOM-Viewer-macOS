//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXDatabase
import Testing

/// The series the captures of a selection are written in.
struct CaptureSeriesPlanTests {
    /// The images "a1", "b1"…, of the study their letter names; "-1" is of none.
    private func series(_ images: String...) -> [[String]] {
        CaptureSeriesPlan.series(of: images) { $0.first == "-" ? nil : $0.first }
    }

    @Test func eachStudyHasASeriesOfItsOwn() {
        #expect(series("a1", "a2", "b1") == [["a1", "a2"], ["b1"]])
    }

    @Test func alternatingImagesGoToTheSeriesOfTheirStudy() {
        #expect(series("b1", "a1", "b2", "a2", "b3") == [["b1", "b2", "b3"], ["a1", "a2"]])
    }

    @Test func oneStudyIsOneSeries() {
        #expect(series("a2", "a1", "a3") == [["a2", "a1", "a3"]])
        #expect(series().isEmpty)
    }

    @Test func imagesOfNoStudyAreApartFromTheOthers() {
        #expect(series("a1", "-1", "a2", "-2") == [["a1", "a2"], ["-1", "-2"]])
    }
}
