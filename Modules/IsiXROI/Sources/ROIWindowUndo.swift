//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The undo and redo steps of the ROIs a reconstruction window keeps for
/// itself, beside the queue of the 2D viewer whose ROIs it may edit too. A
/// gesture leaves a step only when these ROIs changed (ROIUndoGesture), and the
/// next step to undo is the last edit, whichever of the two has it: the times
/// they were recorded at tell. A gesture that changed both is undone in both.
public struct ROIWindowUndo<State> {
    public enum Direction: Sendable {
        case undo, redo
    }

    /// Who has the step to undo or redo next.
    public enum Next: Equatable, Sendable {
        case none, window, viewer, both
    }

    private struct Step {
        let id: Int
        let state: State
        let recorded: Double
        /// When the viewer's step of the same gesture was recorded.
        var viewerStep: Double?
    }

    private var undo: [Step] = [], redo: [Step] = []
    private var gesture = ROIUndoGesture()
    private var began = 0.0
    /// The step the last gesture recorded.
    private var gestureStep: Int?
    private var lastID = 0

    public init() {}

    private mutating func step(_ state: State, at time: Double) -> Step {
        lastID += 1
        return Step(id: lastID, state: state, recorded: time)
    }

    /// An edit may begin, with `roi` still being drawn since earlier clicks, if
    /// any. Without a `state` to come back to there is no step.
    public mutating func gestureBegan(drawing roi: ObjectIdentifier?, at time: Double, signature: () -> Int, state: () -> State?) {
        let isLast = gestureStep != nil && undo.last?.id == gestureStep
        guard gesture.begins(drawing: roi, stepIsLast: isLast, signature: signature) else { return }
        (began, gestureStep) = (time, nil)
        guard let state = state() else { return }
        undo.append(step(state, at: time))
        gestureStep = lastID
    }

    /// It ended: its step stays if the ROIs changed, and what was undone before
    /// it is given up. `viewerStep` is when the last step of the viewer was
    /// recorded: one of this gesture goes with it. Nothing without a gesture.
    public mutating func gestureEnded(drawing roi: ObjectIdentifier?, signature: () -> Int, viewerStep: Double?, policy: ROIUndoQueuePolicy) {
        guard gesture.isOpen else { return }
        let stays = gesture.ends(drawing: roi, signature: signature())
        guard let gestureStep, let index = undo.lastIndex(where: { $0.id == gestureStep }) else { return }
        guard stays else { undo.remove(at: index); return }
        if let viewerStep, viewerStep >= began, undo[index].recorded == began { undo[index].viewerStep = viewerStep }
        redo.removeAll()
        while !undo.isEmpty, policy.dropsOldest(count: undo.count) { undo.removeFirst() }
    }

    /// Whose step comes next, the last one of the viewer in this direction
    /// having been recorded at `viewerStep`, nil when it has none.
    public func next(_ direction: Direction, viewerStep: Double?) -> Next {
        guard let own = (direction == .undo ? undo : redo).last else { return viewerStep == nil ? .none : .viewer }
        guard let viewerStep else { return .window }
        if own.viewerStep == viewerStep { return .both }
        return own.recorded > viewerStep ? .window : .viewer
    }

    /// Takes the next step of the window, and `current`, the ROIs as they are,
    /// goes to the other side.
    public mutating func take(_ direction: Direction, current: State, at time: Double) -> State? {
        guard let taken = direction == .undo ? undo.popLast() : redo.popLast() else { return nil }
        let inverse = step(current, at: time)
        if direction == .undo { redo.append(inverse) } else { undo.append(inverse) }
        return taken.state
    }

    /// The step `take` left on the other side goes with the viewer's one
    /// recorded at `viewerStep`.
    public mutating func tieTaken(_ direction: Direction, to viewerStep: Double?) {
        if direction == .undo, !redo.isEmpty { redo[redo.count - 1].viewerStep = viewerStep }
        if direction == .redo, !undo.isEmpty { undo[undo.count - 1].viewerStep = viewerStep }
    }

    /// Forgets the steps whose state can no longer be put back.
    public mutating func discard(where matches: (State) -> Bool) {
        undo.removeAll { matches($0.state) }
        redo.removeAll { matches($0.state) }
    }
}
