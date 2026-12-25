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

/// Where the endoscopy's camera and the handle of its focal point stand, from
/// the positions its windows hold: a point of the fly path, the cross of the
/// resliced views, the focal shift of a view.
public enum EndoscopyNavigation {

    /// The two slices a position along the stack lies between, and how far
    /// from the first towards the second. A point of the fly path stands at
    /// the centre of a resampled voxel, half a slice from the slices beside
    /// it: the camera took the nearer slice's place, half a slice off the path
    /// drawn. A position outside the stack is held to its ends.
    public static func slices(around position: Double, count: Int) -> (lower: Int, upper: Int, fraction: Double) {
        guard count > 0, position.isFinite else { return (0, 0, 0) }
        let held = min(max(position, 0), Double(count - 1))
        let lower = Int(held.rounded(.down)), upper = min(lower + 1, count - 1)
        return (lower, upper, upper == lower ? 0 : held - Double(lower))
    }

    /// How far along its direction the camera's other point stands: `maximum`,
    /// or what is left of the stack that way when it is less, but never less
    /// than one slice. `slice` is where the point of the path stands along the
    /// stack of `count` slices and `direction` the component along the stack of
    /// the way to the other point. The way down was measured to the second
    /// slice: from the first interval the length came out negative, and the
    /// camera looked away from where it was sent; from the second slice, and
    /// from the last one up, it was 0, and the camera had no direction. A point
    /// a slice past the stack's end is taken by `focalSlice` and
    /// `slices(towards:count:)`.
    public static func focalLength(from slice: Float, along direction: Float, count: Int, maximum: Float) -> Float {
        let left = direction > 0 ? (Float(count - 1) - slice) / direction : direction < 0 ? slice / -direction : maximum
        return max(1, min(left.isFinite ? left : maximum, maximum))
    }

    /// Where the focal point stands along the stack once the camera, at
    /// `position`, is held to it (`slices(around:count:)`): at `focal`, unless
    /// that is no longer on the side of the camera it was on. Then it moves as
    /// the camera did, so that the camera looks the way it was given.
    public static func focalSlice(_ focal: Double, from position: Double, count: Int) -> Double {
        guard count > 0, focal.isFinite, position.isFinite else { return focal }
        let held = min(max(position, 0), Double(count - 1))
        func side(_ way: Double) -> Int { way > 0 ? 1 : way < 0 ? -1 : 0 }
        return side(focal - held) == side(focal - position) ? focal : held + (focal - position)
    }

    /// `slices(around:count:)` for a point looked at: one outside the stack is
    /// not held to its end, where a camera on the first or the last slice
    /// would stand itself, but goes on by the last interval, with a fraction
    /// below 0 or above 1.
    public static func slices(towards position: Double, count: Int) -> (lower: Int, upper: Int, fraction: Double) {
        guard count > 1, position.isFinite else { return slices(around: position, count: count) }
        if position < 0 { return (0, 1, position) }
        if position > Double(count - 1) { return (count - 2, count - 1, position - Double(count - 2)) }
        return slices(around: position, count: count)
    }

    /// `first` and `second` blended at `fraction` from the first to the second.
    public static func blend(_ first: [Float], _ second: [Float], at fraction: Double) -> [Float] {
        zip(first, second).map { Float(Double($0) + (Double($1) - Double($0)) * fraction) }
    }

    /// The slice a row of a resliced view shows, from the cross's place along
    /// its rows. The stack's `sign` says how the rows run: with a positive
    /// sign the row of slice s is count - s - 1, otherwise it is s; the cross
    /// stands at the centre of its row.
    public static func slice(atCrossRow row: Float, sliceCount: Int, sign: Float) -> Float {
        sign > 0 ? Float(sliceCount) - 0.5 - row : row - 0.5
    }

    /// The component along the stack of a direction given as a shift along a
    /// resliced view's rows, for the same `sign`.
    public static func sliceDirection(ofRowShift shift: Float, sign: Float) -> Float {
        sign > 0 ? -shift : shift
    }

    /// Where the focal point stands along one axis of the image, from the cross
    /// and the focal shift. The cross, the shift and the focal point are all in
    /// pixels of the image, whichever way the view is mirrored: the mirror
    /// belongs to the drawing. The views kept the shift with its sign turned
    /// while mirrored, and the focal point came out on the other side of the
    /// cross from the one the shift was given for.
    public static func focalPoint(cross: Float, shift: Int) -> Int {
        pixel(cross + Float(shift))
    }

    /// The focal shift that puts the focal point at `focalPoint`, the inverse
    /// of `focalPoint(cross:shift:)` to within the pixel both are cut to.
    public static func focalShift(cross: Float, focalPoint: Int) -> Int {
        pixel(Float(focalPoint) - cross)
    }

    /// Cut toward zero; 0 for what is not a number, the ends for what an integer does not hold.
    private static func pixel(_ value: Float) -> Int {
        Int(exactly: value.rounded(.towardZero)) ?? (value.isNaN ? 0 : value > 0 ? .max : .min)
    }

    /// Where the handle of the focal point is drawn and caught, from the
    /// cross, in pixels of the image. `shift` is the focal shift in pixels of
    /// the image, the unit the camera gives it in and the one the navigation
    /// reads; a drag of the handle used to store screen points, so at a zoom
    /// other than 1 the handle stood away from where the camera looked. The
    /// vector is drawn no longer than `maximumLength` screen points.
    /// `pixelAspect` is the pixel's height over its width.
    public static func focalHandle(shift: (x: Float, y: Float), scale: Float, pixelAspect: Float,
                                   maximumLength: Float) -> (x: Float, y: Float) {
        guard scale > 0, scale.isFinite else { return (0, 0) }
        let aspect = pixelAspect > 0 && pixelAspect.isFinite ? pixelAspect : 1
        let onScreen = ((shift.x * scale) * (shift.x * scale) + (shift.y * scale * aspect) * (shift.y * scale * aspect)).squareRoot()
        guard onScreen > 0, onScreen.isFinite else { return (0, 0) }
        let factor = min(onScreen, maximumLength) / onScreen
        return (shift.x * factor, shift.y * factor)
    }
}
