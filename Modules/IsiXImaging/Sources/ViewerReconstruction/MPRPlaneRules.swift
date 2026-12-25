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
import simd

// The 3D MPR's decisions about a plane it reconstructs with Metal: which
// planes Metal reslices, the slab's sample step from the volume's spacing,
// where the reslice samples pixel (0, 0), and when the cubic display plane is
// made. The MPR (MPRController+MetalHost.swift and MPRDCMView+MetalPlane.swift,
// in the app) reads its state and VTK's camera, and asks these. The arithmetic
// is the Objective-C one, including the fused multiply-adds clang made of its
// expressions (see PlaneGeometry).
public enum MPRPlaneRules {

    /// Whether the panes of the planes are laid out for a portrait screen: that
    /// of the window (`windowScreen`), which can be moved to another one and
    /// outlives the 2D viewer's series. A window that `isOpening` is not placed
    /// yet, and the 2D viewer tells the screen it opens on (`viewerScreen`).
    /// Each stands in for the other, and without a screen it is landscape.
    public static func laysOutForPortrait(windowScreen: CGSize?, viewerScreen: CGSize?, isOpening: Bool) -> Bool {
        guard let screen = isOpening ? viewerScreen ?? windowScreen : windowScreen ?? viewerScreen else { return false }
        return screen.height > screen.width
    }

    /// Whether a plane of this projection mode (the MPR's clippingRangeMode)
    /// is resliced: mean, maximum and minimum intensity (1 to 3). Volume
    /// rendering (0) and anything else is VTK's render, with the 3D window's
    /// Metal ray cast filling its image.
    public static func reslices(projectionMode: Int) -> Bool {
        return projectionMode >= 1 && projectionMode <= 3
    }

    /// The slab's sample step: the smallest of the pixel spacings (1 when
    /// not positive) and the slice interval's magnitude (the thickness's
    /// when the interval is 0); nil when that spacing is not usable. A
    /// reversed stack is placed by the volume's transform, so only the
    /// interval's magnitude counts here.
    public static func sampleStep(sliceInterval: Double, sliceThickness: Double, pixelSpacingX: Double,
                                  pixelSpacingY: Double) -> Double? {
        var dz = fabs(sliceInterval)
        if dz == 0 { dz = fabs(sliceThickness) }
        let sx = pixelSpacingX > 0 ? pixelSpacingX : 1
        let sy = pixelSpacingY > 0 ? pixelSpacingY : 1
        if dz <= 0 || !dz.isFinite || !sx.isFinite || !sy.isFinite { return nil }
        let inner = sy < dz ? sy : dz
        return sx < inner ? sx : inner
    }

    /// Whether a slab is a single plane, the one at its middle: no thicker
    /// than the step its volume is sampled by, as the thinnest slab of a
    /// window is, and a thousandth over for the Float a thickness is kept in.
    /// Read at both of its faces, the larger or the smaller of two values
    /// moved the mean of a uniform region with noise by several HU: a slab
    /// that thin has no projection to make.
    public static func isSinglePlane(thickness: Double, sampleStep: Double) -> Bool {
        return thickness <= sampleStep * 1.001
    }

    /// The projection VTK's ray caster draws a plane with, for the window's
    /// (`projectionMode`): the mean for a slab that is a single plane, in
    /// place of a maximum or a minimum. The caster has no ray of one sample: it
    /// takes a few through the slab, and of the three their mean is the one that
    /// keeps the level of the single plane the reslice gives. The rest, volume
    /// rendering and no slab (0) included, is drawn as asked. Without a usable
    /// step nothing changes.
    public static func rayCastMode(_ projectionMode: Int, thickness: Double, sampleStep: Double?) -> Int {
        guard projectionMode == 1 || projectionMode == 2, let sampleStep, thickness > 0,
              isSinglePlane(thickness: thickness, sampleStep: sampleStep) else { return projectionMode }
        return 3
    }

    /// The centre of pixel (0, 0), where the reslice samples it: VTK casts
    /// each ray through the centre of its ray-cast pixel, and the camera gives
    /// the image's upper-left corner, so half a pixel along the row and the
    /// column. `corner` has 3 values, `cosines` the plane's 9.
    public static func pixelCentre(corner: [Float], cosines: [Float], spacing: Double) -> [Double] {
        let half = 0.5 * spacing
        return (0..<3).map { i in Double(corner[i]).addingProduct(half, Double(cosines[i] + cosines[i + 3])) }
    }

    /// Whether a plane's origin is the centre of its first pixel, as the
    /// origin of an image read from a file is. It is not: the plane takes the
    /// upper-left corner of its picture from the camera, half a pixel before
    /// `pixelCentre` along the row and the column. A position in the picture
    /// is counted from that corner, as a view counts it, and is converted to
    /// the patient and back from the origin as it stands
    /// (ImagePlaneCoordinates' `pixelCenter`, which takes half a pixel off for
    /// an origin that is a centre). Converted as in an image read from a
    /// file, a point marked in a plane lay half a pixel of the plane before
    /// where it was marked, along both.
    public static let originIsFirstPixelCentre = false

    /// Where a point of the patient (mm) goes when its mark in a plane's
    /// picture is dragged by `pixels` (columns, rows): along the plane's rows
    /// and columns, and no way along its normal. A slab shows marks at any
    /// depth of it, projected on its middle: placed again from the picture, a
    /// mark went to the middle of the slab. `cosines` are the plane's 9.
    public static func dragged(_ patient: SIMD3<Double>, byPixels pixels: SIMD2<Double>, spacing: SIMD2<Double>,
                               cosines: [Float]) -> SIMD3<Double> {
        let row = SIMD3<Double>(SIMD3<Float>(cosines[0], cosines[1], cosines[2]))
        let column = SIMD3<Double>(SIMD3<Float>(cosines[3], cosines[4], cosines[5]))
        return patient + pixels.x * spacing.x * row + pixels.y * spacing.y * column
    }

    /// How far from the middle of a slab, in mm, it shows a point of the
    /// series: half its thickness. A point marked between two images goes to
    /// the nearest, up to half the interval away; a slab thinner than the
    /// interval shows the points of that image too, or a point just marked in
    /// it would be gone, but no further than its whole thickness. Only the
    /// part of the interval along the plane's normal counts: across the images
    /// a point stays where it was marked. The cosines are the 9 of each.
    public static func pointReach(slab: Double, cosines: [Float], sliceInterval: Double, seriesCosines: [Float]) -> Double {
        let across = simd_dot(SIMD3(cosines[6], cosines[7], cosines[8]), SIMD3(seriesCosines[6], seriesCosines[7], seriesCosines[8]))
        // A micrometre over, for a point marked halfway in single precision.
        let nearestImage = abs(sliceInterval * Double(across)) / 2 + 0.001
        return max(slab / 2, min(slab, nearestImage))
    }

    /// Where the camera of a slab goes when its thickness changes and its middle
    /// stays. A camera is at the start of its slab, the face it looks through,
    /// along `direction`, its direction of projection, whatever its length:
    /// left there, the slab grows to one side only and its middle goes half the
    /// change away. The thicknesses are in the units of the position. One with
    /// no direction stays.
    public static func slabStart(_ start: SIMD3<Double>, along direction: SIMD3<Double>, thickness: Double, becoming newThickness: Double) -> SIMD3<Double> {
        let length = simd_length(direction)
        guard length.isFinite, length > 0 else { return start }
        return start + (thickness - newThickness) / 2 / length * direction
    }

    /// The thickest slab the cubic display plane covers in a window whose
    /// thinnest slab is `thinEnd`: 1 mm, which a window opened with for
    /// slices 1 mm apart or more, or the thin end when that is thicker, and a
    /// thousandth over for the Float the thickness is kept in. A thicker slab
    /// is a projection the user asked for, costs many samples per pixel, and
    /// stays linear.
    public static func cubicDisplayMaximumSlab(thinEnd: Double) -> Float {
        return (thinEnd.isFinite ? max(1.0, Float(thinEnd)) : 1.0) + 1e-3
    }

    /// Whether a plane gets the cubic display plane besides its linear one:
    /// the preference on, no series fused over it, a single slice's slab.
    public static func drawsCubicDisplayPlane(preference: Bool, fused: Bool, thickness: Float, thinEnd: Double) -> Bool {
        return preference && !fused && thickness <= cubicDisplayMaximumSlab(thinEnd: thinEnd)
    }
}
