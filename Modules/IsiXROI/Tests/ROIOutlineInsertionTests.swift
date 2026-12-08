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
@testable import IsiXROI

struct ROIOutlineInsertionTests {

    @Test func anOutlineThatIsNotSmoothedTakesTheVertexAfterTheSegmentClicked() {
        // Five vertices, a click on the third segment: the new vertex is the fourth.
        #expect(ROIOutlineInsertion.index(tested: 2, segments: nil, vertices: 5) == 3)
        #expect(ROIOutlineInsertion.index(tested: 0, segments: nil, vertices: 5) == 1)
        #expect(ROIOutlineInsertion.index(tested: 3, segments: nil, vertices: 5) == 4)
    }

    @Test func theClosingSegmentOfAClosedOutlineAddsTheVertexLast() {
        #expect(ROIOutlineInsertion.segmentsTested(outline: 5, smoothed: false, closed: true) == 5)
        #expect(ROIOutlineInsertion.end(ofSegment: 4, outline: 5) == 0)
        #expect(ROIOutlineInsertion.index(tested: 4, segments: nil, vertices: 5) == 5)
    }

    @Test func anOpenOutlineHasNoClosingSegment() {
        #expect(ROIOutlineInsertion.segmentsTested(outline: 5, smoothed: false, closed: false) == 4)
        #expect(ROIOutlineInsertion.end(ofSegment: 3, outline: 5) == 4)
    }

    @Test func aSmoothedOutlineIsTestedSampleToSampleAndGivesTheSegmentOfTheSample() {
        // A closed spline ends on its first point again: no segment is added.
        #expect(ROIOutlineInsertion.segmentsTested(outline: 40, smoothed: true, closed: true) == 39)
        #expect(ROIOutlineInsertion.segmentsTested(outline: 40, smoothed: true, closed: false) == 39)
        let segments = [0, 0, 0, 1, 1, 1, 2, 2, 2, 3]
        #expect(ROIOutlineInsertion.index(tested: 4, segments: segments, vertices: 4) == 2)
        #expect(ROIOutlineInsertion.index(tested: 9, segments: segments, vertices: 4) == 4)
    }

    @Test func aSampleWithoutASegmentGoesSecondAndTheIndexStaysAmongTheVertices() {
        #expect(ROIOutlineInsertion.index(tested: 12, segments: [0, 1], vertices: 4) == 1)
        #expect(ROIOutlineInsertion.index(tested: 0, segments: [-3], vertices: 4) == 1)
        #expect(ROIOutlineInsertion.index(tested: 0, segments: [9], vertices: 4) == 4)
        #expect(ROIOutlineInsertion.index(tested: 7, segments: nil, vertices: 3) == 3)
    }

    @Test func outlinesOfTwoPointsOrFewerHaveNoClosingSegment() {
        #expect(ROIOutlineInsertion.segmentsTested(outline: 0, smoothed: false, closed: true) == 0)
        #expect(ROIOutlineInsertion.segmentsTested(outline: 1, smoothed: false, closed: true) == 0)
        #expect(ROIOutlineInsertion.segmentsTested(outline: 2, smoothed: false, closed: true) == 1)
    }
}
