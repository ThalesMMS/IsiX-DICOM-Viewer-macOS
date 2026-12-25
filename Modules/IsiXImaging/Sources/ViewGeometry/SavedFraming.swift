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

/// The zoom and the pan saved with a series, for a view of one size. A view's
/// scale and pan are in the pixels of its screen: both are saved relative to
/// the side of the square of the view's area in those pixels, so that a view
/// of another size, or on a screen of another density, shows the same region.
/// The display style saved with them says how they are to be read; the former
/// ones are read as they were.
public struct SavedFraming: Sendable, Equatable {
    /// The display style of what is saved now. Before it the pan was absolute,
    /// and the scale was relative to the view in points: to the side of its
    /// area (3) or to its width (2), or absolute (any other, or none).
    public static let displayStyle: Int32 = 4

    /// The size of the view in points, and in the pixels of its screen.
    public var points: CGSize
    public var pixels: CGSize

    public init(points: CGSize, pixels: CGSize) {
        self.points = points
        self.pixels = pixels
    }

    private static func side(_ size: CGSize) -> Double {
        Double(size.height * size.width).squareRoot()
    }

    /// A scale, or a coordinate of the pan, as it is saved; nil for a view
    /// without a size, which nothing is relative to.
    public func saved(_ value: Float) -> Float? {
        let side = Self.side(pixels)
        return side > 0 ? Float(Double(value) / side) : nil
    }

    /// The scale of this view for the one saved with `displayStyle`.
    public func scale(_ saved: Float, displayStyle: Int32?) -> Float {
        switch displayStyle {
        case Self.displayStyle: return Float(Double(saved) * Self.side(pixels))
        case 3: return Float(Double(saved) * Self.side(points))
        case 2: return Float(Double(saved) * points.width)
        default: return saved
        }
    }

    /// The coordinate of the pan of this view for the one saved with
    /// `displayStyle`.
    public func offset(_ saved: Float, displayStyle: Int32?) -> Float {
        displayStyle == Self.displayStyle ? Float(Double(saved) * Self.side(pixels)) : saved
    }
}
