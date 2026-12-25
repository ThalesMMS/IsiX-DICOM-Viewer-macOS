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

@Suite struct AnnotationsSRUnionTests {
    private typealias A = StudyAnnotations

    @Test func anImageNoLongerMarkedAndACommentTakenOutStayInTheSR() {
        let former = A.study(["comment": "old", "comment2": ""], [A.series("1", ["comment": "axial"], [A.image("a"), A.image("m", frame: 2)]), A.series("2", [:], [A.image("z")])])
        let current = A.study(["comment3": "", "stateText": 1], [A.series("1", [:], [A.image("m", frame: 3)])])
        let kept = AnnotationsSRContents.keepingRemovals(of: former, in: current)
        let expected = A.study(["comment": "", "comment2": "", "stateText": 1],
                               [A.series("2", [:], [A.image("z", false)]), A.series("1", ["comment": ""], [A.image("a", false), A.image("m", false, frame: 2), A.image("m", frame: 3)])])
        #expect(AnnotationsSRContents.isSame(kept, as: expected))
        // Written, it is the study's: the next time nothing changed, whether or not the study took the removals.
        #expect(AnnotationsSRContents.isSame(AnnotationsSRContents.keepingRemovals(of: kept, in: current), as: kept))
        #expect(AnnotationsSRContents.isSame(AnnotationsSRContents.keepingRemovals(of: kept, in: kept), as: kept))
        // Marked again.
        let again = AnnotationsSRContents.keepingRemovals(of: kept, in: A.study(["stateText": 1], [A.series("2", [:], [A.image("z")])]))
        #expect(AnnotationsSRContents.marks(in: again)[.init(A.image("z"))!] == true)
        // The first SR of a study says no more than what the study has.
        #expect(AnnotationsSRContents.isSame(AnnotationsSRContents.keepingRemovals(of: nil, in: current), as: A.study(["stateText": 1], [A.series("1", [:], [A.image("m", frame: 3)])])))
    }

    @Test func anEarlierSRAddsWhatTheStudyDoesNotSpeakOf() {
        let current = A.study(["comment": "mine", "comment2": "", "stateText": 3], [A.series("1", ["comment": "axial"], [A.image("a", false), A.image("b")])])
        let received = A.study(["comment": "theirs", "comment2": "taken out here", "comment3": "added", "stateText": 1, "albums": ["Theirs"]],
                               [A.series("1", ["comment": "other", "comment2": "note"], [A.image("a"), A.image("b"), A.image("c"), A.image("d", false)]), A.series("9", ["stateText": 2])])
        let missing = AnnotationsSRContents.missing(from: received, in: current)
        #expect(missing.map { $0 as NSDictionary } == A.study(["comment3": "added"], [A.series("1", ["comment2": "note"], [A.image("c")])]) as NSDictionary)
        #expect(AnnotationsSRContents.missing(from: current, in: current) == nil)
        #expect(AnnotationsSRContents.missing(from: A.study(["stateText": 1]), in: A.study()) == nil)
    }

    @Test func anEntryWithoutItsFrameSaysNothingOfTheFramesListed() {
        let frames = A.study([:], [A.series("1", [:], [A.image("m", frame: 3)])]), object = A.study([:], [A.series("1", [:], [A.image("m")])])
        #expect(AnnotationsSRContents.missing(from: object, in: frames) == nil)
        #expect(AnnotationsSRContents.isSame(AnnotationsSRContents.keepingRemovals(of: object, in: frames), as: frames))
    }
}
