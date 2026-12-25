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
@testable import IsiXImaging

/// Which of the presentation states that came with a study a viewer offers: those of the images it shows.
@Suite struct StudyPresentationStateTests {
    private typealias State = StudyPresentationState

    private func state(_ uid: String, created: String = "", _ references: [(String, [Int]?)]) -> State {
        State(path: "/\(uid).dcm", sopInstanceUID: uid, label: "", contentDescription: "", author: "", created: created,
              references: references.map { State.Reference(sopInstanceUID: $0.0, frames: $0.1) })
    }
    private let slices = (1...3).map { State.ShownImage(sopInstanceUID: "ct.\($0)", frame: 1) }

    @Test func onlyTheStatesOfTheImagesShownAreOffered() {
        let first = state("a", [("ct.1", nil)]), last = state("b", [("other.1", nil), ("ct.3", [1])]), elsewhere = state("c", [("other.1", nil)])
        #expect(State.offered([], for: slices).isEmpty)
        #expect(State.offered([elsewhere], for: slices).isEmpty)
        #expect(State.offered([state("d", [])], for: slices).isEmpty)
        #expect(State.offered([elsewhere, first], for: slices) == [first])
        #expect(State.offered([first, elsewhere, last], for: slices) == [first, last])
        #expect(State.offered([first], for: []).isEmpty)
    }

    @Test func aStateOfSomeFramesIsOfferedWithOneOfThem() {
        let frames = (4...6).map { State.ShownImage(sopInstanceUID: "multi", frame: $0) }
        #expect(State.offered([state("a", [("multi", [1, 6])])], for: frames).count == 1)
        #expect(State.offered([state("a", [("multi", [1, 7])])], for: frames).isEmpty)
        // A reference whose frame number is not one is to no frame.
        #expect(State.offered([state("a", [("multi", [])])], for: frames).isEmpty)
        #expect(state("a", [("multi", [5])]).refers(to: frames[1]) && !state("a", [("multi", [5])]).refers(to: frames[0]))
    }

    @Test func theMostRecentComesFirstAndACopyOnce() {
        let old = state("old", created: "20260101100000", [("ct.1", nil)]), new = state("new", created: "20260102", [("ct.2", nil)])
        let undated = state("undated", [("ct.1", nil)]), same = state("same", created: "20260102", [("ct.1", nil)])
        #expect(State.offered([undated, old, new, same, new], for: slices).map(\.sopInstanceUID) == ["new", "same", "old", "undated"])
    }

    @Test func theTitleSaysWhatTheAuthorWrote() {
        func title(_ label: String, _ description: String, _ author: String, _ created: String) -> String {
            State(path: "", sopInstanceUID: "2.25.1", label: label, contentDescription: description, author: author, created: created, references: []).title
        }
        #expect(title("LUNG", " Nodule ", "Silva^Maria^^Dr", "20260131094500") == "LUNG \u{2013} Nodule \u{2013} Silva Maria Dr (2026-01-31 09:45:00)")
        #expect(title("", "Nodule", "", "") == "Nodule")
        #expect(title("", "", "", "20260131") == "2.25.1 (2026-01-31)")
    }
}
