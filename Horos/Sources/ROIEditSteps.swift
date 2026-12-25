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

/// The undo steps of a window that changes the properties of ROIs, not their
/// shape: the ROI Manager and ROI Info. Each edit records the ROIs before it.
/// A slider or a colour panel dragged sends a change at every movement, and a
/// name a change at every key: those of one drag, or of one editing of the
/// name, are one step.
@MainActor final class ROIEditSteps {
    enum Property { case name, color, opacity, thickness }

    /// What the changes of one step have in common.
    private struct Gesture: Equatable {
        let property: Property
        let rois: Set<ObjectIdentifier>
        let presses: UInt32
    }

    private var gesture: Gesture?
    /// The state the gesture recorded. Under another one, or once an undo
    /// took it, the next change is a step of its own.
    private weak var recorded: AnyObject?

    /// Tells a drag from the next: the presses of the mouse button and the
    /// releases of a key so far, which neither a movement nor a key held down
    /// changes. The colour panel gives its changes no event of their own.
    var presses: () -> UInt32 = {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
            &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp)
    }

    /// Records the step of an edit made at once.
    func record(_ rois: [ROI], in viewer: ViewerController?) {
        gesture = nil
        guard let viewer, !Self.listed(rois, in: viewer).isEmpty else { return }
        viewer.add(toUndoQueue: "roi")
    }

    /// Records the step of a change of `property`, unless it goes on with the one before.
    func record(_ property: Property, of rois: [ROI], in viewer: ViewerController?) {
        let now = Gesture(property: property, rois: Set(rois.map(ObjectIdentifier.init)), presses: property == .name ? 0 : presses())
        if now == gesture, let recorded, recorded === viewer?.horos_undoQueue?.lastObject as AnyObject? { return }
        record(rois, in: viewer)
        gesture = now
        recorded = viewer?.horos_undoQueue?.lastObject as AnyObject?
    }

    /// The name being edited is complete.
    func endEditing() { gesture = nil }

    /// Whether two colours are one, but for the last unit the conversion of a
    /// colour well loses.
    static func sameColor(_ a: RGBColor, _ b: RGBColor) -> Bool {
        [(a.red, b.red), (a.green, b.green), (a.blue, b.blue)].allSatisfy { abs(Int($0) - Int($1)) <= 1 }
    }

    /// Those of `rois` the viewer has, on any image and time point: its
    /// states hold no others, such as one an undo replaced or one of a
    /// reconstructed plane.
    static func listed(_ rois: [ROI], in viewer: ViewerController) -> [ROI] {
        let all = Set((0..<Int(viewer.horos_maxMovieIndex)).flatMap { ViewerROISlices(viewer, movie: $0)?.all.joined().map(ObjectIdentifier.init) ?? [] })
        return rois.filter { all.contains(ObjectIdentifier($0)) }
    }
}
