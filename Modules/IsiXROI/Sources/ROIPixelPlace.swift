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

/// Where a ROI lies: the coordinates its type is placed by, in the pixels of
/// its image, and the origin of that image in its own plane, in mm.
public struct ROIPixelPlace: Equatable, Sendable {
    /// The points of an outline, a line, an angle or a layer.
    public var points: [CGPoint]
    /// The origin of the rectangle of a rectangle, an oval, a point or a text.
    public var rectOrigin: CGPoint?
    /// The upper left and the lower right corners of a brush, in whole pixels.
    public var brushCorners: SIMD4<Int32>?
    public var imageOrigin: CGPoint

    public init(points: [CGPoint] = [], rectOrigin: CGPoint? = nil, brushCorners: SIMD4<Int32>? = nil, imageOrigin: CGPoint) {
        self.points = points
        self.rectOrigin = rectOrigin
        self.brushCorners = brushCorners
        self.imageOrigin = imageOrigin
    }

    /// The place over the same point of the patient once the content of the
    /// image moved by `shift` pixels of `spacing` mm in its plane, and the
    /// origin of the image as much the other way. A ROI may leave the image,
    /// as what it is over did. A brush moves by whole pixels.
    public func moved(by shift: CGVector, spacing: CGSize) -> ROIPixelPlace {
        func moved(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + shift.dx, y: point.y + shift.dy) }
        var place = self
        place.points = points.map(moved)
        place.rectOrigin = rectOrigin.map(moved)
        if let brushCorners {
            let x = ROIBrushMask.int32(Double(shift.dx).rounded()), y = ROIBrushMask.int32(Double(shift.dy).rounded())
            place.brushCorners = brushCorners &+ SIMD4(x, y, x, y)
        }
        place.imageOrigin.x -= shift.dx * spacing.width
        place.imageOrigin.y -= shift.dy * spacing.height
        return place
    }
}
