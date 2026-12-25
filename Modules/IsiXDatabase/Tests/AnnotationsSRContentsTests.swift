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

/// The annotations of a study as its SR holds them, short to write.
enum StudyAnnotations {
    typealias Contents = AnnotationsSRContents.Contents

    static func study(_ fields: Contents = [:], _ series: [Contents] = []) -> Contents {
        fields.merging(["studyInstanceUID": "1.2"].merging(series.isEmpty ? [:] : ["series": series] as Contents) { $1 }) { $1 }
    }
    static func series(_ uid: String, _ fields: Contents = [:], _ images: [Contents] = []) -> Contents {
        fields.merging(["seriesInstanceUID": uid, "seriesDICOMUID": uid] as Contents) { $1 }.merging(images.isEmpty ? [:] : ["images": images]) { $1 }
    }
    static func image(_ uid: String, _ marked: Bool = true, frame: Int? = nil) -> Contents {
        ["sopInstanceUID": uid, "isKeyImage": NSNumber(value: marked)].merging(frame.map { ["frameID": NSNumber(value: $0)] } ?? [:]) { $1 }
    }
}

@Suite struct AnnotationsSRContentsTests {
    private typealias A = StudyAnnotations

    private func expect(_ former: A.Contents, _ current: A.Contents, _ changes: A.Contents, _ comment: Comment, _ location: SourceLocation = #_sourceLocation) {
        let found = AnnotationsSRContents.changes(from: former, to: current)
        #expect(found as NSDictionary == changes as NSDictionary, comment, sourceLocation: location)
        #expect(AnnotationsSRContents.isEmpty(found) == (changes.count == 1), comment, sourceLocation: location)
    }

    @Test func aMarkIsTheOnlyChangeOfTheEditThatMadeIt() {
        let fields: A.Contents = ["comment": "old", "stateText": 2, "albums": ["Teaching"], "patientID": "7"]
        let former = A.study(fields, [A.series("1", ["comment": "axial"], [A.image("a")]), A.series("2", ["stateText": 1])])
        let current = A.study(fields, [A.series("1", ["comment": "axial"], [A.image("a"), A.image("b")]), A.series("2", ["stateText": 1]), A.series("3", [:], [A.image("c", frame: 4)])])
        expect(former, current, A.study([:], [A.series("1", [:], [A.image("b")]), A.series("3", [:], [A.image("c", frame: 4)])]), "two marks")
        expect(current, current, A.study(), "nothing")
        expect([:], former, former.filter { $0.key != "patientID" }, "a study the index did not have")
    }

    @Test func whatIsTakenOutIsSaid() {
        let former = A.study(["comment": "old", "stateText": 2, "albums": ["A", "B"]],
                             [A.series("1", ["comment2": "x"], [A.image("a"), A.image("m", frame: 0), A.image("m", frame: 1)]), A.series("2", [:], [A.image("z")])])
        let current = A.study(["stateText": 0, "albums": ["B", "C"]], [A.series("1", [:], [A.image("m", frame: 1)])])
        expect(former, current,
               A.study(["comment": "", "stateText": 0, "albums": ["C"]],
                       [A.series("1", ["comment2": ""], [A.image("a", false), A.image("m", false, frame: 0)]), A.series("2", [:], [A.image("z", false)])]), "removals")
        expect(A.study(["comment": ""]), A.study(), A.study(), "an empty comment is none")
    }

    @Test func anImageThatChangedSeriesIsNoChange() {
        expect(A.study([:], [A.series("1", [:], [A.image("a")])]), A.study([:], [A.series("2", [:], [A.image("a")])]), A.study(), "a split series")
    }

    @Test func whatTheEditChangedIsNoPartOfWhatAnSRSays() {
        let contents = A.study(["comment": "x"], [A.series("1", [:], [A.image("a"), A.image("b")]), A.series("2", ["stateText": 1])])
        var other = A.study(["comment": "x"], [A.series("2", ["stateText": 1]), A.series("1", [:], [A.image("b"), A.image("a")])])
        other[AnnotationsSRContents.changesKey] = A.study()
        #expect(AnnotationsSRContents.isSame(contents, as: other))
        #expect(!AnnotationsSRContents.isSame(contents, as: A.study(["comment": "y"], [])))
    }
}
