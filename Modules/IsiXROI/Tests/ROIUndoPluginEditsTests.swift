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

@Suite struct ROIUndoPluginEditsTests {

    /// The steps the changes of a viewer record, the last one being theirs
    /// unless `userEdits` put another after it.
    private struct Viewer {
        var steps = 0
        private var recorded: Int?
        private var isLast = false

        mutating func change(_ edits: ROIUndoPluginEdits) {
            guard edits.needsStep(recorded: recorded, stepIsLast: isLast) else { return }
            (steps, recorded, isLast) = (steps + 1, edits.unit, true)
        }

        mutating func userEdits() { isLast = false }
    }

    @Test func `the changes of a command are one step in each viewer`() {
        var edits = ROIUndoPluginEdits(), first = Viewer(), second = Viewer()
        edits.commandBegan()
        for _ in 0..<30 { first.change(edits) }
        // A modal window of the command turns the run loop, and may run another command.
        edits.turnEnded()
        edits.commandBegan()
        first.change(edits)
        edits.commandEnded()
        #expect(edits.isInCommand)
        first.change(edits)
        second.change(edits)
        edits.commandEnded()
        #expect(first.steps == 1 && second.steps == 1)

        edits.commandBegan()
        first.change(edits)
        edits.commandEnded()
        #expect(first.steps == 2)
        #expect(!edits.isInCommand)
    }

    @Test func `outside a command the changes of a turn are one step`() {
        var edits = ROIUndoPluginEdits(), viewer = Viewer()
        for _ in 0..<3 { viewer.change(edits) }
        #expect(viewer.steps == 1)
        edits.turnEnded()
        viewer.change(edits)
        #expect(viewer.steps == 2)
        // The command that follows in the same turn is another thing to undo.
        edits.commandBegan()
        viewer.change(edits)
        #expect(viewer.steps == 3)
        edits.commandEnded()
        viewer.change(edits)
        #expect(viewer.steps == 4)
    }

    @Test func `an edit of the user in between has the next change record`() {
        var edits = ROIUndoPluginEdits(), viewer = Viewer()
        edits.commandBegan()
        viewer.change(edits)
        viewer.userEdits()
        viewer.change(edits)
        viewer.change(edits)
        #expect(viewer.steps == 2)
    }
}
