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

@MainActor @Suite struct StudyOpeningQueueTests {

    /// A window with one opening that waits, which the next one replaces, as
    /// ViewerOpener's. A study named with "…" waits; the others open at once.
    /// The windows of a study select in the list the studies they show, its
    /// prior one last.
    @MainActor private final class Window {
        var opened: [String] = [], selected: String?, waiting: String?
        var queue: StudyOpeningQueue<String>?

        func open(together studies: [String]) {
            queue = StudyOpeningQueue(studies, open: { study in
                self.selected = study
                self.open(study)
            }, waits: { self.waiting != nil }, stands: { self.selected == $0 })
            queue?.goOn()
        }

        func open(_ study: String) {
            queue = queue?.givingWay()
            waiting = nil
            if study.hasSuffix("…") { waiting = study } else { show(study) }
        }

        private func show(_ study: String) {
            opened.append(study)
            selected = "prior of " + study
        }

        /// The wait ends: the study opens if it is still selected.
        func endWait(gone: Bool = false) {
            guard let study = waiting else { return }
            let ending = {
                self.waiting = nil
                if !gone, self.selected == study { self.show(study) }
            }
            if let queue { queue.goOn(after: ending) } else { ending() }
        }
    }

    private func opened(_ studies: [String]) -> [String] {
        let window = Window()
        window.open(together: studies)
        for _ in studies { window.endWait() }
        #expect(window.queue?.isOver == true)
        return window.opened
    }

    @Test func everyStudyOpensInTheOrderOfTheList() {
        for studies in [["A…", "B…"], ["A…", "B"], ["A", "B…"], ["A", "B"], ["A…", "B", "C…", "D"]] {
            #expect(opened(studies) == studies)
        }
    }

    /// What the opening of several studies was: each replaced the one that waited.
    @Test func withoutTheQueueAStudyThatWaitsIsLost() {
        let window = Window()
        for study in ["A…", "B…"] {
            window.selected = study
            window.open(study)
        }
        window.endWait()
        #expect(window.opened == ["B…"])
    }

    @Test func aStudyGivenUpLetsTheNextOpen() {
        let window = Window()
        window.open(together: ["A…", "B"])
        window.endWait(gone: true)
        #expect(window.opened == ["B"])
        #expect(window.queue?.isOver == true)
    }

    @Test func theFirstTakesThePlaceOfAStudyThatWaited() {
        let window = Window()
        window.selected = "Z…"
        window.open("Z…")
        window.open(together: ["A…", "B"])
        window.endWait()
        #expect(window.opened == ["A…", "B"])
    }

    @Test func anotherStudyAskedForMeanwhileLeavesTheRestClosed() {
        let window = Window()
        window.open(together: ["A…", "B…", "C"])
        window.endWait()
        #expect(window.queue?.isOver == false)
        window.selected = "Z…"
        window.open("Z…")
        #expect(window.queue == nil)
        window.endWait()
        #expect(window.opened == ["A…", "Z…"])
    }

    @Test func anotherRowSelectedMeanwhileLeavesTheRestClosed() {
        let window = Window()
        window.open(together: ["A…", "B", "C…"])
        window.selected = "Z"
        window.endWait()
        #expect(window.opened.isEmpty)
        #expect(window.queue?.isOver == true)
    }
}
