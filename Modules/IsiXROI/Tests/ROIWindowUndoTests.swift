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

@Suite struct ROIWindowUndoTests {

    /// The ROIs of a window, told by a number, and the steps of its edits.
    private final class Window {
        var rois = 0, steps = ROIWindowUndo<Int>()
        var policy = ROIUndoQueuePolicy(size: 3, recordsROIs: true)

        /// A gesture at `time`, which leaves `rois`; `viewerStep` is the viewer's last step by its end.
        func edit(at time: Double, to rois: Int, viewerStep: Double? = nil) {
            let before = self.rois
            steps.gestureBegan(drawing: nil, at: time, signature: { before }, state: { before })
            self.rois = rois
            steps.gestureEnded(drawing: nil, signature: { rois }, viewerStep: viewerStep, policy: policy)
        }

        func take(_ direction: ROIWindowUndo<Int>.Direction, at time: Double) -> Bool {
            guard let taken = steps.take(direction, current: rois, at: time) else { return false }
            rois = taken
            return true
        }
    }

    @Test func aGestureThatChangesNothingTakesNoStepAndKeepsWhatCanBeDoneAgain() {
        let window = Window()
        window.edit(at: 1, to: 0)
        #expect(window.steps.next(.undo, viewerStep: nil) == .none)
        #expect(window.steps.next(.undo, viewerStep: 0.5) == .viewer)
        window.edit(at: 2, to: 5)
        #expect(window.take(.undo, at: 3) && window.rois == 0)
        window.edit(at: 4, to: 0)
        #expect(window.take(.redo, at: 5) && window.rois == 5)
        #expect(window.take(.undo, at: 6) && window.rois == 0)
        window.edit(at: 7, to: 9)
        #expect(window.steps.next(.redo, viewerStep: nil) == .none)
    }

    @Test func theLastEditIsUndoneFirstWhoeverHasIt() {
        let window = Window()
        window.edit(at: 10, to: 1, viewerStep: 9)
        #expect(window.steps.next(.undo, viewerStep: 9) == .window)
        #expect(window.steps.next(.undo, viewerStep: 11) == .viewer)
        #expect(window.steps.next(.undo, viewerStep: nil) == .window)
    }

    @Test func aGestureThatChangesBothIsOneStepOfBoth() {
        let window = Window()
        window.edit(at: 10, to: 1, viewerStep: 10.001)
        #expect(window.steps.next(.undo, viewerStep: 10.001) == .both)
        #expect(window.steps.next(.undo, viewerStep: 12) == .viewer)
        // The viewer undid its own part, and shows an older step.
        #expect(window.steps.next(.undo, viewerStep: 4) == .window)
        #expect(window.take(.undo, at: 20))
        window.steps.tieTaken(.undo, to: 19.9)
        #expect( window.steps.next(.redo, viewerStep: 19.9) == .both)
        #expect(window.take(.redo, at: 30))
        window.steps.tieTaken(.redo, to: 29.9)
        #expect( window.rois == 1 && window.steps.next(.undo, viewerStep: 29.9) == .both)
    }

    @Test func theOldestStepsGoAndSoDoThoseThatCannotBePutBack() {
        let window = Window()
        for edit in 1...5 { window.edit(at: Double(edit), to: edit) }
        window.steps.discard { $0 == 3 }
        #expect(window.take(.undo, at: 6) && window.rois == 4)
        #expect(window.take(.undo, at: 7) && window.rois == 2)
        #expect(!window.take(.undo, at: 8))
    }

    @Test func thePointsOfAContourAreOneStep() {
        final class Contour {}
        let contour = ObjectIdentifier(Contour.self)
        var steps = ROIWindowUndo<Int>(), points = 0
        let policy = ROIUndoQueuePolicy(size: 3, recordsROIs: true)
        for click in 0..<6 {
            let before = points
            steps.gestureBegan(drawing: click == 0 ? nil : contour, at: Double(click), signature: { before }, state: { before })
            points += 1
            let now = points
            steps.gestureEnded(drawing: contour, signature: { now }, viewerStep: nil, policy: policy)
        }
        let undone = steps.take(.undo, current: points, at: 10)
        #expect(undone == 0)
        #expect(steps.next(.undo, viewerStep: nil) == .none)
    }
}
