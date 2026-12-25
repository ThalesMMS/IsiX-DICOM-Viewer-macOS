//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXROI

/// The undo steps of the changes plugins make to the ROIs of a viewer through
/// the plugin API: the ROIs as they were before a command, or before a turn of
/// the run loop that changed them outside one, are one state of the viewer's
/// undo queue, which keeps few (ROIUndoPluginEdits). The plugin asks for
/// nothing: without a step, Undo took back the user's last edit in place of
/// the plugin's, and what the plugin had removed did not come back.
@MainActor enum PluginROIUndo {
    private static var edits = ROIUndoPluginEdits()
    private static var turnEndIsDue = false

    /// The last step recorded for a viewer, and the unit it is of.
    private final class Recorded {
        var unit: Int?
        weak var step: AnyObject?
    }
    private static let recorded = NSMapTable<ViewerController, Recorded>.weakToStrongObjects()

    /// Runs a command of a plugin: its changes are one step in each viewer.
    static func duringCommand<Outcome>(_ command: @MainActor () -> Outcome) -> Outcome {
        edits.commandBegan()
        defer { edits.commandEnded() }
        return command()
    }

    /// A plugin's call was accepted and is about to change the ROIs of
    /// `viewer`: they are recorded as they are, unless the step of an earlier
    /// change of the same command or turn already gives them back.
    static func willChange(_ viewer: ViewerController) {
        // The answer of a plugin to an undo goes with the undo, whose state is
        // still in the queue: a step recorded now would be taken out in its place.
        guard ViewerUndoQueue.restoring !== viewer else { return }
        // The answer of a plugin to the user's own gesture goes with it.
        guard !ViewerUndoQueue.gestureHoldsLastStep(in: viewer) else { return }
        let last = recorded.object(forKey: viewer) ?? Recorded()
        recorded.setObject(last, forKey: viewer)
        let isLast = last.step.map { viewer.horos_undoQueue?.lastObject as AnyObject? === $0 } ?? false
        guard edits.needsStep(recorded: last.unit, stepIsLast: isLast) else { return }
        viewer.add(toUndoQueue: "roi")
        last.step = viewer.horos_undoQueue?.lastObject as AnyObject?
        last.unit = edits.unit
        guard !edits.isInCommand, !turnEndIsDue else { return }
        turnEndIsDue = true
        onMainRunLoop {
            turnEndIsDue = false
            edits.turnEnded()
        }
    }
}
