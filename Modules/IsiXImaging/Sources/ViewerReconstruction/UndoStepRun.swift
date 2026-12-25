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

/// What a gesture made of steps changes of the path of the curved MPR.
public enum CurvedPathAdjustment: Sendable {
    /// The turn about the curve, by the wheel and by the slider of the angle.
    case turn, angle
    case sectionPosition, sectionSpacing
    /// The curve pushed in or out in the stretched view.
    case push
}

/// The steps of a gesture that leave one undo entry, the state before the
/// first of them: a scroll over a view, or a drag of a slider, is one edit
/// for the user, and an entry for each event filled the undo queue with
/// states a fraction of a millimeter apart.
///
/// A step goes on with the run when it changes the same thing from the same
/// place, soon after the step before it, with nothing else put on the queue
/// or taken off it since: the run's entry is still the last one.
public struct UndoStepRun<Adjustment: Equatable> {
    /// The seconds without a step that end a run.
    public static var pause: TimeInterval { 0.2 }

    private struct Step {
        let source: ObjectIdentifier
        let adjustment: Adjustment
        let time: TimeInterval?
    }

    /// The step whose edit is under way.
    private var step: Step?
    private var last: (step: Step, entry: AnyObject?)?

    public init() {}

    /// The edit of a step begins. `time` is its event's; without one the run
    /// lasts until `end()`, as a drag does however long the mouse stays still.
    public mutating func beginStep(from source: AnyObject, _ adjustment: Adjustment, at time: TimeInterval? = nil) {
        step = Step(source: ObjectIdentifier(source), adjustment: adjustment, time: time)
    }

    public mutating func endStep() {
        step = nil
    }

    /// Whether the edit under way needs no entry of its own, the last one of
    /// the queue being `entry`. An edit that is not a step always needs one.
    public mutating func goesOn(after entry: AnyObject?) -> Bool {
        guard let step, let last, last.entry === entry, last.step.source == step.source, last.step.adjustment == step.adjustment,
              (last.step.time == nil) == (step.time == nil),
              (step.time ?? 0) - (last.step.time ?? 0) <= Self.pause else { return false }
        self.last = (step, entry)
        return true
    }

    /// The edit under way put `entry` on the queue: a step begins a run with it.
    public mutating func began(with entry: AnyObject?) {
        last = step.map { ($0, entry) }
    }

    /// The gesture is over: the next step begins another run.
    public mutating func end() {
        last = nil
    }
}
