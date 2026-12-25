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

@Suite struct UndoStepRunTests {
    private enum Adjustment { case turn, position }
    private final class Object {}

    /// An undo queue, and the steps of the views over it.
    private struct Queue {
        var entries: [Object] = [], run = UndoStepRun<Adjustment>()
        mutating func edit() {
            if run.goesOn(after: entries.last) { return }
            entries.append(Object())
            run.began(with: entries.last)
        }
        mutating func step(_ source: Object, _ adjustment: Adjustment = .turn, at time: TimeInterval?) {
            run.beginStep(from: source, adjustment, at: time)
            edit()
            run.endStep()
        }
    }

    private let view = Object(), other = Object()

    @Test func aScrollLeavesOneEntry() {
        var queue = Queue()
        for i in 0..<100 { queue.step(view, at: 10 + Double(i) * 0.016) }
        #expect(queue.entries.count == 1)
        // The pause is counted from the last step, not from the first.
        queue.step(view, at: 11.7)
        #expect(queue.entries.count == 1)
        queue.step(view, at: 12)
        #expect(queue.entries.count == 2)
    }

    @Test func anotherViewAnotherAdjustmentOrAClickBeginsARun() {
        var queue = Queue()
        queue.step(view, at: 1)
        queue.step(other, at: 1.05)
        queue.step(other, .position, at: 1.1)
        queue.step(other, .position, at: 1.15)
        #expect(queue.entries.count == 3)
        queue.run.end()
        queue.step(other, .position, at: 1.2)
        #expect(queue.entries.count == 4)
    }

    @Test func anEditOrAnUndoInBetweenBeginsARun() {
        var queue = Queue()
        queue.step(view, at: 1)
        queue.edit()
        queue.edit()
        queue.step(view, at: 1.1)
        queue.step(view, at: 1.15)
        #expect(queue.entries.count == 4)
        queue.entries.removeLast()
        queue.step(view, at: 1.2)
        queue.step(view, at: 1.25)
        #expect(queue.entries.count == 4)
    }

    @Test func aDragLastsUntilItEnds() {
        var queue = Queue()
        for _ in 0..<5 { queue.step(view, at: nil) }
        #expect(queue.entries.count == 1)
        queue.run.end()
        queue.step(view, at: nil)
        #expect(queue.entries.count == 2)
        // A scroll is not the drag's.
        queue.step(view, at: 5)
        #expect(queue.entries.count == 3)
    }
}
