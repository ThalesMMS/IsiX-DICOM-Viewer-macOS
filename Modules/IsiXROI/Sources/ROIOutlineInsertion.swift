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

/// Where a vertex clicked on the outline of a polygon or a pencil goes in.
///
/// The click is tested against the outline as it is drawn. Smoothed, the
/// outline is the samples of the spline, a closed one ending on its first
/// point again, and each sample comes from a segment between two vertices.
/// Not smoothed, the outline is the vertices themselves: the segment is the
/// one between the vertex tested and the next, and a closed outline has one
/// more, from the last vertex back to the first, which the points do not hold.
public enum ROIOutlineInsertion {
    /// How many segments of an outline of `count` points a click is tested against.
    public static func segmentsTested(outline count: Int, smoothed: Bool, closed: Bool) -> Int {
        guard count > 0 else { return 0 }
        return !smoothed && closed && count > 2 ? count : count - 1
    }

    /// The end of the segment `tested` of an outline of `count` points: the
    /// next point, the first after the last.
    public static func end(ofSegment tested: Int, outline count: Int) -> Int {
        tested + 1 < count ? tested + 1 : 0
    }

    /// The index the new vertex takes among `vertices`, clicked on the segment
    /// `tested` of the outline: after the first vertex of the segment the
    /// sample comes from (`segments`, one per sample of a smoothed outline),
    /// or of the segment tested itself when the outline is not smoothed.
    public static func index(tested: Int, segments: [Int]?, vertices: Int) -> Int {
        let segment: Int
        if let segments {
            segment = segments.indices.contains(tested) ? segments[tested] : 0
        } else {
            segment = tested
        }
        return min(max(segment, 0) + 1, max(vertices, 0))
    }
}
