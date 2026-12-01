//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation

/// The length of an open polygon whose vertices were clicked on several
/// slices of a series: the path a tortuous structure takes through the volume.
///
/// The polygon is drawn on one image, so its outline is the projection of that
/// path. The length shown for the outline alone leaves out the distance between
/// the slices; this one adds it.
public enum ROIPathAcrossSlices {
    /// The length in millimetres of the path through `points` (image pixels),
    /// each on the slice of the same index in `slices`; nil when there are fewer
    /// than two points or all lie on one slice.
    ///
    /// When `smoothed`, the path is the spline the outline is drawn with,
    /// sampled as `ROISpline.smooth(_:scale:)` samples it, and each sample's
    /// slice goes linearly from the slice of its segment's first vertex to the
    /// next one's. Otherwise, or when the outline cannot be smoothed, it is the
    /// straight segments between the vertices.
    public static func length(of points: [CGPoint], slices: [Int32], smoothed: Bool, scale: Double,
                              spacingX: Double, spacingY: Double, sliceInterval: Double) -> Double? {
        let count = min(points.count, slices.count)
        guard count > 1, let first = slices.first, slices.prefix(count).contains(where: { $0 != first }) else { return nil }
        let vertices = Array(points.prefix(count))
        let vertexSlices = slices.prefix(count).map(Double.init)
        if smoothed, count >= 3, let samples = smoothedSamples(vertices, slices: vertexSlices, scale: scale) {
            return pathLength(samples.points, slices: samples.slices, spacingX: spacingX, spacingY: spacingY, sliceInterval: sliceInterval)
        }
        return pathLength(vertices, slices: vertexSlices, spacingX: spacingX, spacingY: spacingY, sliceInterval: sliceInterval)
    }

    /// The tool whose path is measured across slices: the open polygon.
    public static let tool = 10

    /// True when a click that falls on the last vertex of a ROI of `type` being
    /// drawn adds a vertex instead of ending the drawing: the click is on
    /// another slice, so it is the next point of a path that runs through the
    /// slices there, not a second click on the same point.
    public static func addsVertexOverLast(type: Int, lastVertexSlice: Int32?, clickSlice: Int32) -> Bool {
        guard type == tool, let lastVertexSlice else { return false }
        return lastVertexSlice != clickSlice
    }

    /// The points `ROISpline.smooth(_:scale:)` gives for an open outline, with
    /// the slice of each; nil when the outline cannot be smoothed.
    static func smoothedSamples(_ points: [CGPoint], slices: [Double], scale: Double) -> (points: [CGPoint], slices: [Double])? {
        guard let pieces = ROISpline.pieces(points, scale: scale), !pieces.isEmpty else { return nil }
        let smoothed = ROISpline.smooth(points, scale: scale).points
        var sampleSlices: [Double] = []
        sampleSlices.reserveCapacity(smoothed.count)
        for piece in pieces {
            let from = slices[piece.segment], to = slices[piece.segment + 1]
            // The same samples as the smoothing: the piece's start, then every
            // whole distance along it.
            sampleSlices.append(from)
            var j = 1.0
            while j <= piece.length {
                sampleSlices.append(from + (to - from) * j / piece.length)
                j += 1
            }
        }
        sampleSlices.append(slices[slices.count - 1])
        guard sampleSlices.count == smoothed.count else { return nil }
        return (smoothed, sampleSlices)
    }

    /// The sum of the distances between consecutive points, in millimetres.
    static func pathLength(_ points: [CGPoint], slices: [Double], spacingX: Double, spacingY: Double, sliceInterval: Double) -> Double {
        var total = 0.0
        var i = 1
        while i < points.count {
            let dx = Double(points[i].x - points[i - 1].x) * spacingX
            let dy = Double(points[i].y - points[i - 1].y) * spacingY
            let dz = (slices[i] - slices[i - 1]) * sliceInterval
            total += (dx * dx + dy * dy + dz * dz).squareRoot()
            i += 1
        }
        return total
    }
}
