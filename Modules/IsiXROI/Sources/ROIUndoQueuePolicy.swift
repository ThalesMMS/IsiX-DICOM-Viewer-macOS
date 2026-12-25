/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

// The size rule of the 2D viewer's ROI undo queue, from the preferences
// UndoQueueSize and DontUseUndoQueueForROIs, and which gestures leave a step.

public struct ROIUndoQueuePolicy: Equatable, Sendable {
    /// UndoQueueSize: the most states the queue keeps; none at 0 or below.
    public var size: Int
    /// Not DontUseUndoQueueForROIs: whether a ROI change records a state.
    public var recordsROIs: Bool

    public init(size: Int, recordsROIs: Bool) {
        self.size = size
        self.recordsROIs = recordsROIs
    }

    /// Whether the queue is used at all.
    public var isEnabled: Bool { size > 0 }

    /// Whether a queue of `count` states, after a new one, drops its oldest.
    public func dropsOldest(count: Int) -> Bool { count > size }

    /// Whether what was undone can still be done again: only while the ROIs
    /// are as the last undo or redo left them, each state told by a
    /// signature of its ROIs. Before any step there is nothing to compare,
    /// and nothing to redo either.
    public static func redoStillApplies(lastStep: Int?, now: Int) -> Bool {
        lastStep == nil || lastStep == now
    }

    /// The signature of a state from those of the ROIs of each image. The
    /// order of the ROIs of an image does not count: a click that selects
    /// one brings it to the front.
    public static func signature(ofImages images: [[Int]]) -> Int {
        var hasher = Hasher()
        for (index, rois) in images.enumerated() where !rois.isEmpty {
            hasher.combine(index)
            hasher.combine(rois.sorted())
        }
        return hasher.finalize()
    }
}

/// Which gestures that may edit ROIs, a press of the mouse with a ROI tool or
/// the Delete key, have an undo step of their own. The step is recorded when
/// the gesture begins and stays only if the ROIs changed: a click that selects
/// a ROI has nothing to undo. The presses that place the points of one contour
/// share the step of the first: a contour of more points than the queue has
/// steps took the place of everything done before it.
public struct ROIUndoGesture: Sendable {
    /// Between its beginning and its end.
    public private(set) var isOpen = false
    /// The signature of the ROIs before the step.
    private var before = 0
    /// The ROI the last gesture left to be drawn further.
    private var contour: ObjectIdentifier?

    public init() {}

    /// A gesture begins, with the ROI being drawn since earlier clicks, if any.
    /// Whether to record a step for it: not when it goes on with the contour of
    /// the step before, which must still be the last one, `stepIsLast`.
    public mutating func begins(drawing roi: ObjectIdentifier?, stepIsLast: Bool, signature: () -> Int) -> Bool {
        isOpen = true
        if let roi, roi == contour, stepIsLast { return false }
        contour = nil
        before = signature()
        return true
    }

    /// The gesture ends, with the ROI that goes on being drawn, if any. Whether
    /// its step stays: not when the ROIs are as before it, which is also so
    /// once a contour being drawn was deleted.
    public mutating func ends(drawing roi: ObjectIdentifier?, signature: Int) -> Bool {
        isOpen = false
        contour = roi
        return signature != before
    }
}

/// The changes plugins make to the ROIs of a viewer, one call at a time, share
/// undo steps: all those of one command are one step, and outside a command -
/// in a task, or in answer to an event - those of one turn of the run loop. A
/// step for each call would fill the queue with the ROIs of one loop and push
/// the user's own steps out of it.
public struct ROIUndoPluginEdits: Sendable {
    /// What the changes made now belong to: another number for each command
    /// and for each turn.
    public private(set) var unit = 0
    /// A command that shows a modal window may have another run inside it.
    private var commands = 0

    public init() {}

    public var isInCommand: Bool { commands > 0 }

    public mutating func commandBegan() {
        if commands == 0 { unit += 1 }
        commands += 1
    }

    public mutating func commandEnded() {
        commands -= 1
        if commands == 0 { unit += 1 }
    }

    /// A turn of the run loop ended. Nothing in a command, which may take several.
    public mutating func turnEnded() {
        if commands == 0 { unit += 1 }
    }

    /// Whether the first change of a viewer's ROIs since `recorded`, the unit
    /// its last step was recorded in, needs a step of its own: not while that
    /// step is of this unit and still the last of the queue, `stepIsLast`. An
    /// edit of the user's in between, or an undo, has the next change record.
    public func needsStep(recorded: Int?, stepIsLast: Bool) -> Bool {
        recorded != unit || !stepIsLast
    }
}
