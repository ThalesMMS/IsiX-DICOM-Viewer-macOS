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

// How a 2D view blends the series fused over it: the mode of the alpha ramp,
// the blending factor the Fusion slider shows and the factor a drag started
// from. The view keeps the fused view and the alpha table it fills from here.

/// The blend of a view's fused series.
public struct FusionBlend: Sendable, Equatable {
    /// The factor's bound on either side: -setBlendingFactor: keeps it within ±256.
    public static let factorLimit: Float = 256

    /// The shape of the alpha ramp (ViewTransform.alphaTable): 0 the linear
    /// ramp, 1 and 2 the V shapes, 3 and 4 the logarithmic ones, 5 flat.
    public var mode: Int
    /// The blending factor. Written as it is by the drags and the scroll,
    /// which then hand it to -setBlendingFactor:, which bounds it.
    public var factor: Float
    /// The factor when the drag that changes it started.
    public var factorAtDragStart: Float

    public init(mode: Int = 0, factor: Float = 0.5, factorAtDragStart: Float = 0) {
        self.mode = mode
        self.factor = factor
        self.factorAtDragStart = factorAtDragStart
    }

    /// `factor` within ±256; a value that is not a number stays as it is.
    public static func bounded(_ factor: Float) -> Float {
        var bounded = factor
        if bounded < -factorLimit { bounded = -factorLimit }
        if bounded > factorLimit { bounded = factorLimit }
        return bounded
    }

    /// Sets the factor within ±256, as -setBlendingFactor: does, and returns it.
    @discardableResult
    public mutating func setBoundedFactor(_ value: Float) -> Float {
        factor = Self.bounded(value)
        return factor
    }

    /// Marks where a drag of the factor starts.
    public mutating func beginDrag() {
        factorAtDragStart = factor
    }

    /// The alpha table of the fused series for the factor `alpha`, in this mode.
    public func alphaTable(alpha: Float) -> [UInt8] {
        ViewTransform.alphaTable(mode: mode, alpha: alpha)
    }

    /// Where a view shows its image: its pan, its rotation in degrees and its flips.
    public struct Placement: Sendable, Equatable {
        public var origin: CGPoint
        public var rotation: Float
        public var xFlipped: Bool
        public var yFlipped: Bool

        public init(origin: CGPoint, rotation: Float, xFlipped: Bool, yFlipped: Bool) {
            self.origin = origin
            self.rotation = rotation
            self.xFlipped = xFlipped
            self.yFlipped = yFlipped
        }

        /// Where the view shows the centre of its image, in pixels of the image
        /// at full resolution (`scaleRatio` the inverse of the view's scale).
        func imageCentre(scaleRatio: Float, deg2rad: Double) -> CGPoint {
            var point = origin
            point.x *= CGFloat(scaleRatio)
            point.y *= CGFloat(scaleRatio)
            return ViewTransform.imageCentre(pan: point, angle: Float(Double(rotation) * deg2rad), xFlipped: xFlipped, yFlipped: yFlipped)
        }
    }

    /// The offset of the fused image over the image when -mergeFused renders
    /// both at the image's full resolution: the way between their centres as
    /// the views show them, with y pointing down.
    public static func mergeOffset(image: Placement, fused: Placement, scaleRatio: Float, deg2rad: Double) -> CGPoint {
        var offset = fused.imageCentre(scaleRatio: scaleRatio, deg2rad: deg2rad)
        let imageOrigin = image.imageCentre(scaleRatio: scaleRatio, deg2rad: deg2rad)
        offset.x -= imageOrigin.x
        offset.y -= imageOrigin.y
        offset.y = -offset.y
        return offset
    }

    /// Whether an image and the one fused over it hold values of one scale, as
    /// two parts of a long radiograph do: only those are merged by their
    /// values. A PET over a CT is not, nor counts over SUV. What is not known
    /// of either one tells nothing.
    public static func sharesScale(modality: String?, unit: String?, fusedModality: String?, fusedUnit: String?) -> Bool {
        func differ(_ a: String?, _ b: String?) -> Bool {
            guard let a, let b, !a.isEmpty, !b.isEmpty else { return false }
            return a != b
        }
        return !differ(modality, fusedModality) && !differ(unit, fusedUnit)
    }

    /// From the pixels of an image to those of the one of size `image` it is
    /// drawn over: `topLeft`, `topRight` and `bottomLeft` are its pixels under
    /// those corners of the image. Nil when it has no extent there.
    public static func fusedPlacement(image: CGSize, topLeft: CGPoint, topRight: CGPoint, bottomLeft: CGPoint) -> CGAffineTransform? {
        let forth = CGAffineTransform(a: (topRight.x - topLeft.x) / image.width, b: (topRight.y - topLeft.y) / image.width,
                                      c: (bottomLeft.x - topLeft.x) / image.height, d: (bottomLeft.y - topLeft.y) / image.height,
                                      tx: topLeft.x, ty: topLeft.y)
        let determinant = forth.a * forth.d - forth.b * forth.c
        guard determinant.isFinite, determinant != 0 else { return nil }
        return forth.inverted()
    }

    /// The rectangle, in whole pixels of an image of size `image`, that holds
    /// it and all of the image of size `fused` drawn over it. `topLeft`,
    /// `topRight` and `bottomLeft` are the pixels of the fused image under
    /// those corners of the image. The image alone when the fused one has no
    /// extent there.
    public static func pictureArea(image: CGSize, fused: CGSize, topLeft: CGPoint, topRight: CGPoint, bottomLeft: CGPoint) -> CGRect {
        let whole = CGRect(origin: .zero, size: image)
        guard let place = fusedPlacement(image: image, topLeft: topLeft, topRight: topRight, bottomLeft: bottomLeft) else { return whole }
        let union = whole.union(CGRect(origin: .zero, size: fused).applying(place))
        guard union.minX.isFinite, union.minY.isFinite, union.maxX.isFinite, union.maxY.isFinite else { return whole }
        let x = union.minX.rounded(), y = union.minY.rounded()
        return CGRect(x: x, y: y, width: union.maxX.rounded() - x, height: union.maxY.rounded() - y)
    }
}
