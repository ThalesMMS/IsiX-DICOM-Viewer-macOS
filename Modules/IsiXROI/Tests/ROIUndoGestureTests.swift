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

@Suite struct ROIUndoGestureTests {

    private final class Contour {}
    private final class Step {
        let images: [[Int]]
        init(_ images: [[Int]]) { self.images = images }
    }

    /// The ROIs of a viewer, each by its signature, and its undo queue, which
    /// the gestures fill as the viewer's do.
    private struct Viewer {
        var images: [[Int]]
        var queue: [Step] = []
        let policy = ROIUndoQueuePolicy(size: 20, recordsROIs: true)
        private var gesture = ROIUndoGesture()
        private var step: Step?

        init(_ images: [[Int]]) { self.images = images }

        private var signature: Int { ROIUndoQueuePolicy.signature(ofImages: images) }

        mutating func press(on drawn: Contour? = nil, leaving: Contour? = nil, _ edit: (inout [[Int]]) -> Void = { _ in }) {
            let now = signature
            let last = step != nil && queue.last === step
            if gesture.begins(drawing: drawn.map(ObjectIdentifier.init), stepIsLast: last, signature: { now }) {
                let recorded = Step(images)
                queue.append(recorded)
                step = recorded
            }
            edit(&images)
            if gesture.ends(drawing: leaving.map(ObjectIdentifier.init), signature: signature) {
                while policy.dropsOldest(count: queue.count) { queue.removeFirst() }
            } else {
                queue.removeAll { $0 === step }
            }
        }

        mutating func undo() {
            if let last = queue.popLast() { images = last.images }
        }

        /// A contour of `count` points on the first image, a press for each and one to close it.
        mutating func draw(_ count: Int) {
            let contour = Contour()
            press(leaving: contour) { $0[0].insert(1000, at: 0) }
            for point in 1..<count { press(on: contour, leaving: contour) { $0[0][0] = 1000 + point } }
            press(on: contour)
        }
    }

    @Test func aPressThatChangesNothingLeavesNoStep() {
        var viewer = Viewer([[1, 2], [3]])
        viewer.press { $0[0] = [2] }
        for _ in 0..<30 { viewer.press() }
        #expect(viewer.queue.count == 1)
        viewer.undo()
        #expect(viewer.images == [[1, 2], [3]])
    }

    // The click that selects a ROI brings it to the front.
    @Test func aROIBroughtToTheFrontIsNoChange() {
        var viewer = Viewer([[1, 2, 3], []])
        viewer.press { $0[0] = [3, 1, 2] }
        #expect(viewer.queue.isEmpty)
        #expect(ROIUndoQueuePolicy.redoStillApplies(lastStep: ROIUndoQueuePolicy.signature(ofImages: [[1, 2, 3], []]),
                                                    now: ROIUndoQueuePolicy.signature(ofImages: viewer.images)))
    }

    @Test func theImageAndTheNumberOfTheROIsCount() {
        let signature = ROIUndoQueuePolicy.signature(ofImages: [[1, 2], []])
        #expect(signature != ROIUndoQueuePolicy.signature(ofImages: [[], [1, 2]]))
        #expect(signature != ROIUndoQueuePolicy.signature(ofImages: [[1], [2]]))
        #expect(signature != ROIUndoQueuePolicy.signature(ofImages: [[1, 2, 2], []]))
    }

    @Test func aContourOfAnyNumberOfPointsIsOneStep() {
        var viewer = Viewer([[7, 8]])
        viewer.press { $0[0] = [8] }
        viewer.draw(25)
        #expect(viewer.images == [[1024, 8]] && viewer.queue.count == 2)
        viewer.undo()
        #expect(viewer.images == [[8]])
        viewer.undo()
        #expect(viewer.images == [[7, 8]])
    }

    @Test func eachContourAndEachDragIsAStepOfItsOwn() {
        var viewer = Viewer([[]])
        viewer.draw(3)
        viewer.draw(4)
        viewer.press { $0[0][0] = 5 }
        viewer.press { $0[0][0] = 6 }
        #expect(viewer.queue.count == 4)
        for _ in 0..<30 { viewer.press { $0[0][0] += 1 } }
        #expect(viewer.queue.count == 20)
    }

    // A contour taken up again after another step, or after an undo took its own, has a new one.
    @Test func aContourSharesItsStepOnlyWhileItIsTheLast() {
        var viewer = Viewer([[]])
        let contour = Contour()
        viewer.press(leaving: contour) { $0[0] = [1] }
        viewer.queue.append(Step(viewer.images))
        viewer.press(on: contour, leaving: contour) { $0[0] = [2] }
        #expect(viewer.queue.count == 3)
        viewer.undo()
        #expect(viewer.images == [[1]])
        viewer.press(on: contour, leaving: contour) { $0[0] = [3] }
        #expect(viewer.queue.count == 3)
    }

    @Test func aContourDeletedWhileDrawnLeavesNoStep() {
        var viewer = Viewer([[4]])
        let contour = Contour()
        viewer.press(leaving: contour) { $0[0] = [1, 4] }
        viewer.press(on: contour, leaving: contour) { $0[0] = [2, 4] }
        #expect(viewer.queue.count == 1)
        viewer.press(on: contour) { $0[0] = [4] }
        #expect(viewer.queue.isEmpty)
    }
}
