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

// Which two 2D points of the viewers a measure between slices joins. The
// app lists the points (each with its ROI, its viewer, its slice, whether it is
// selected and the Frame of Reference of its slice) and measures them; the
// choice of the pair is this rule.

import Foundation

/// A 2D point a measure between slices can start or end on.
public struct ROIIntersliceCandidate: Equatable, Sendable {
    /// The ROI of the point: one ROI shown on several slices is one candidate per slice.
    public var roi: ObjectIdentifier
    /// The viewer whose series holds the slice.
    public var viewer: ObjectIdentifier
    /// The index of the slice in that viewer.
    public var slice: Int
    /// Whether the point is selected (selected, being modified or being drawn).
    public var isSelected: Bool
    /// The Frame of Reference the millimetres of its slice are in, nil when
    /// the slice has none (ROIIntersliceSelection.frameOfReference(_:on:hasPosition:)).
    public var frameOfReference: String?

    public init(roi: ObjectIdentifier, viewer: ObjectIdentifier, slice: Int, isSelected: Bool, frameOfReference: String?) {
        self.roi = roi
        self.viewer = viewer
        self.slice = slice
        self.isSelected = isSelected
        self.frameOfReference = frameOfReference
    }
}

public enum ROIIntersliceSelection {

    /// The Frame of Reference the millimetres of an image are in: nil on an
    /// image without a pixel spacing, an orientation, a position or a Frame of
    /// Reference, where a distance to another image has no meaning. A position
    /// alone does not tell: a stack without any is given one by its spacing
    /// when it is shown in 3D.
    public static func frameOfReference(_ uid: String?, on plane: ROIImagePlane?, hasPosition: Bool) -> String? {
        guard hasPosition, let plane, plane.isValid,
              let uid = uid?.trimmingCharacters(in: .whitespacesAndNewlines), !uid.isEmpty else { return nil }
        return uid
    }

    /// Whether the positions of another window can be measured against those
    /// of the viewer: the window shows the same study, or one of the two is the
    /// other's resampled by a registration, whose images have the positions of
    /// the reference. A series of another study fused with the viewer's is
    /// only drawn over it: its positions include how the patient lay then.
    public static func sharesPositions(study: String?, withStudy other: String?, isRegistered: Bool) -> Bool {
        if isRegistered { return true }
        guard let study, !study.isEmpty else { return false }
        return study == other
    }

    /// Whether a distance can be measured between two candidates: on
    /// different slices, whose positions are in one Frame of Reference.
    public static func canMeasure(_ first: ROIIntersliceCandidate, _ second: ROIIntersliceCandidate) -> Bool {
        guard let frame = first.frameOfReference, frame == second.frameOfReference else { return false }
        return onDistinctSlices(first, second)
    }

    /// Whether two candidates are two points on different slices: not the
    /// same ROI, and in other viewers or on other slices of one viewer.
    public static func onDistinctSlices(_ first: ROIIntersliceCandidate, _ second: ROIIntersliceCandidate) -> Bool {
        if first.roi == second.roi { return false }
        if first.viewer != second.viewer { return true }
        return first.slice != second.slice
    }

    /// The indices of the two candidates to measure between, nil when no two
    /// can be measured (canMeasure).
    ///
    /// The pool is the selected candidates when there are at least two, all
    /// of them otherwise. The `preferred` ROI (the one a contextual menu was
    /// opened on; its last candidate first when it is on several slices) goes
    /// with the first of the pool it can be measured with, and with none there
    /// is no pair: two other points are not what was asked for. Without it,
    /// the first pair of the pool, in order; otherwise, with one selected
    /// candidate, that one with the first candidate it can be measured with.
    public static func pair(of candidates: [ROIIntersliceCandidate], preferred: ObjectIdentifier?) -> (first: Int, second: Int)? {
        let selected = candidates.indices.filter { candidates[$0].isSelected }
        let pool = selected.count >= 2 ? selected : Array(candidates.indices)

        let asked = candidates.indices.filter { candidates[$0].roi == preferred }
        if !asked.isEmpty {
            for index in asked.reversed() {
                if let other = pool.first(where: { canMeasure(candidates[index], candidates[$0]) }) { return (index, other) }
            }
            return nil
        }

        for i in pool.indices {
            for j in pool.indices where j > i {
                if canMeasure(candidates[pool[i]], candidates[pool[j]]) {
                    return (pool[i], pool[j])
                }
            }
        }

        if selected.count == 1 {
            let chosen = selected[0]
            for other in candidates.indices where canMeasure(candidates[chosen], candidates[other]) {
                return (chosen, other)
            }
        }
        return nil
    }
}
