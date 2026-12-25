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
import IsiXImaging

/// Which series the tiling menu opens into the places left.
@Suite struct ViewerNextSeriesTests {

    let study = [1, 2, 3, 4, 5, 6]

    /// The series opened, by number, for a viewer that shows `shown`.
    func opened(after shown: Int?, displayed: Set<Int>, count: Int) -> [Int] {
        ViewerNextSeries.indexes(after: shown, in: study, displayed: displayed, count: count).map { study[$0] }
    }

    @Test func theSeriesAfterTheShownOneOpenInOrder() {
        #expect(opened(after: 1, displayed: [1], count: 1) == [2])
        #expect(opened(after: 1, displayed: [1], count: 3) == [2, 3, 4])
        #expect(opened(after: 3, displayed: [3], count: 1) == [4])
    }

    @Test func theLastSeriesIsFollowedByTheFirst() {
        #expect(opened(after: 6, displayed: [6], count: 1) == [1])
        #expect(opened(after: 5, displayed: [5], count: 3) == [6, 1, 2])
    }

    @Test func aSeriesInAnotherViewerIsLeftOut() {
        #expect(opened(after: 1, displayed: [1, 2, 4], count: 2) == [3, 5])
        #expect(opened(after: 4, displayed: [1, 4, 6], count: 3) == [5, 2, 3])
    }

    @Test func noMoreThanTheSeriesLeftAreGiven() {
        #expect(opened(after: 5, displayed: [1, 2, 3, 5], count: 4) == [6, 4])
        #expect(opened(after: 1, displayed: Set(study), count: 3).isEmpty)
        #expect(opened(after: 1, displayed: [1], count: 0).isEmpty)
        #expect(ViewerNextSeries.indexes(after: 1, in: [Int](), displayed: [1], count: 2).isEmpty)
    }

    @Test func aSeriesOutsideTheListIsFollowedByTheFirst() {
        #expect(opened(after: nil, displayed: [], count: 2) == [1, 2])
        #expect(opened(after: 9, displayed: [9, 1], count: 2) == [2, 3])
    }
}
