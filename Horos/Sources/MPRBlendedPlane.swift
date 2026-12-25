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
import IsiXImaging

/// The fused picture can fail independently of the base plane. Both MPR
/// controllers get a malloc-owned image, except when moving the centre,
/// which borrows the existing pixels and moves only their origin.
@MainActor
enum MPRBlendedPlane {
    static func install(_ pixels: UnsafeMutablePointer<Float>?, width: Int, height: Int, isRGB: Bool,
                        movingCentre: Bool, in view: DCMView, renderer: (NSView & HorosMPRVRViewMessages)?,
                        level: Float, windowWidth: Float) -> Bool {
        guard let pixels else { return false }
        let destination = view.curDCM?.fImage
        var releaseSource = !movingCentre && pixels != destination
        defer { if releaseSource { free(pixels) } }

        let bytes = VolumeAllocation.byteCount(width: width, height: height, slices: 1, bytesPerVoxel: 4)
        guard let pix = view.curDCM, let renderer,
              PlanarPresentation.accepts(width: width, height: height, planeBytes: bytes) else { return false }

        var origin = [Float](repeating: 0, count: 3)
        renderer.getOrigin(&origin, windowCentered: true, sliceMiddle: true, blendedView: true)
        var orientation = [Float](repeating: 0, count: 9)
        renderer.getOrientation(&orientation)
        let thickness = renderer.getClippingRangeThicknessInMm()
        guard origin.allSatisfy(\.isFinite), orientation.allSatisfy(\.isFinite), thickness.isFinite else { return false }

        if !movingCentre {
            let sample = renderer.blendingImageSampleDistance()
            let spacing = Float(renderer.getResolution() * Double(sample))
            guard sample.isFinite, sample > 0, spacing.isFinite,
                  (0.00001...1000).contains(Double(spacing)) else { return false }
            if let destination, pix.pwidth == width, pix.pheight == height, pix.isRGB == isRGB {
                if pixels != destination { memcpy(destination, pixels, bytes) }
            } else {
                pix.isRGB = isRGB
                pix.fImage = pixels
                pix.freefImage(whenDone: true)
                releaseSource = false
                pix.pwidth = width
                pix.pheight = height
                view.setIndex(0)
            }
            pix.hasItsColours = isRGB && renderer.horosMPRFusedPictureHasItsColours()
            pix.pixelSpacingX = Double(spacing)
            pix.pixelSpacingY = Double(spacing)
            view.scaleValue = sample
        }
        pix.setOrigin(&origin)
        pix.setOrientation(&orientation)
        pix.sliceThickness = thickness
        view.setWLWW(level, windowWidth)
        return true
    }
}
