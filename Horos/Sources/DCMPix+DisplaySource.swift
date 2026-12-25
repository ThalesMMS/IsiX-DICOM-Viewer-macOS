/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, �version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. �See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. �If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: � OsiriX
 �Copyright (c) OsiriX Team
 �All rights reserved.
 �Distributed under GNU - LGPL
 �
 �See http://www.osirix-viewer.com/copyright.html for details.
 � � This software is distributed WITHOUT ANY WARRANTY; without even
 � � the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 � � PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation
import IsiXImaging
import ObjectiveC

/// What the 8-bit picture is made from: the image, or its thick slab with the
/// neighbours (mean, maximum, minimum, or the volume rendering of a
/// ThickSlabController), the MPR's display plane in place of the image, and the
/// presentation convolution; and the value read at a pixel through the slab.
/// The reductions are IsiXImaging's (ThickSlabReduction, ImageConvolution).
extension DCMPix {
    /// The key of the MPR's display plane, kept beside the image.
    nonisolated(unsafe) private static var mprDisplayPixelsKey: UInt8 = 0
    private static let hasItsColoursKey = IdentityToken()

    // MARK: - What is drawn

    /// The same pixels without the presentation convolution: what a measurement
    /// reads. A thick slab is the image the ROI was drawn on, so a measurement
    /// follows it; a convolution filter is presentation, so a measurement must
    /// not read through it.
    @objc(computefImageForMeasurement)
    public dynamic func computefImageForMeasurement() -> UnsafeMutablePointer<Float>! {
        horos_thickSlabVRActivated = false
        // = STACK IMAGES thickslab
        if stackMode > 0 && horos_stack >= 1 && (horos_pixArray?.count ?? 0) > 1 {
            return horos_isRGB ? computeThickSlabRGB() : computeThickSlab()
        }
        return horos_fImage
    }

    /// The pixels shown: the slab, through the convolution.
    @objc(computefImage)
    public dynamic func computefImage() -> UnsafeMutablePointer<Float>! {
        var result = computefImageForMeasurement()
        if horos_convolution { result = applyConvolution(onImage: result, rgb: horos_isRGB) }
        return result
    }

    /// The MPR's cubic display plane: `pwidth * pheight` floats, or nil. Only drawn.
    @objc public var horosMPRDisplayPixels: NSData? {
        get { objc_getAssociatedObject(self, &DCMPix.mprDisplayPixelsKey) as? NSData }
        set {
            objc_setAssociatedObject(self, &DCMPix.mprDisplayPixelsKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            needToCompute8bitRepresentation = true
            horos_updateToBeApplied = true
        }
    }

    /// Whether this is a colour picture the ray caster made of a grey series,
    /// with that series' colour table: fused over a plane, it is not looked up
    /// in the table again. A series that is in colour itself is not one.
    @nonobjc final var hasItsColours: Bool {
        get { objc_getAssociatedObject(self, Self.hasItsColoursKey.key) != nil }
        set { objc_setAssociatedObject(self, Self.hasItsColoursKey.key, newValue ? true : nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// What is drawn: computefImage, with the MPR's display plane in place of
    /// the image when this one has it. The plane is handed over as a copy:
    /// callers and the convolution free any buffer that is not fImage.
    @objc(computefImageForDisplay)
    public dynamic func computefImageForDisplay() -> UnsafeMutablePointer<Float>! {
        var result = computefImageForMeasurement()
        // The MPR's cubic plane stands in for fImage only: a stack slab is its own reduction.
        if result == horos_fImage, let display = horosMPRDisplayPixels,
           display.length == horos_width * horos_height * MemoryLayout<Float>.size,
           let copy = malloc(display.length) {
            memcpy(copy, display.bytes, display.length)
            result = copy.assumingMemoryBound(to: Float.self)
        }
        if horos_convolution { result = applyConvolution(onImage: result, rgb: horos_isRGB) }
        return result
    }

    // MARK: - DICOM overlays

    /// The overlays to lay over a picture of this image: those of its file,
    /// when the preference shows them.
    final var shownOverlay: OverlayLayer? {
        guard DCMPixSettings.displayDICOMOverlays, let overlayLayer,
              overlayLayer.width == horos_width, overlayLayer.height == horos_height else { return nil }
        return overlayLayer
    }

    /// The 8-bit picture, RGB or grey, with the overlays shown over it, for a
    /// copy that leaves the app; the picture kept does not hold them.
    final func writePicture(into buffer: UnsafeMutableRawPointer, colour: Bool) {
        guard let picture = baseAddr else { return }
        let count = horos_width * horos_height, bytes = buffer.assumingMemoryBound(to: UInt8.self)
        if colour {
            CaptureRaster.rgbFromARGB(UnsafeRawPointer(picture).assumingMemoryBound(to: UInt8.self), pixelCount: count, into: bytes)
        } else {
            memcpy(bytes, picture, count)
        }
        shownOverlay?.paint(bytes, samplesPerPixel: colour ? 3 : 1)
    }

    /// computefImage with the overlays shown drawn in, for a grey copy that
    /// leaves the app: a buffer to free unless it is `fImage`, which never
    /// holds them.
    final func imageWithOverlays() -> UnsafeMutablePointer<Float>? {
        guard let source = computefImage() else { return nil }
        guard !horos_isRGB, let overlay = shownOverlay else { return source }
        var drawn = source
        if source == horos_fImage {
            let size = horos_width * horos_height * MemoryLayout<Float>.size
            guard let copy = malloc(size) else { return source }
            memcpy(copy, source, size)
            drawn = copy.assumingMemoryBound(to: Float.self)
        }
        overlay.write(into: drawn, level: horos_wl, window: horos_ww, inverted: displayInverted)
        return drawn
    }

    // MARK: - Thick slab

    /// Whether the slab is the volume rendering of the ThickSlabController.
    @objc(thickSlabVRActivated)
    public dynamic func thickSlabVRActivated() -> Bool { horos_thickSlabVRActivated }

    @objc(setThickSlabController:)
    public dynamic func setThickSlabController(_ ts: ThickSlabController!) { horos_thickSlab = ts }

    /// Whether the picture is drawn through a fixed 8-bit window (127/256).
    @objc(setFixed8bitsWLWW:)
    public dynamic func setFixed8bitsWLWW(_ f: Bool) { horos_fixed8bitsWLWW = f }

    // What the planar renderer asks of the presentation (DCMView+PlanarSnapshot.swift).

    /// Whether a convolution filters the picture.
    @objc(horosPlanarHasPresentationFilter)
    public dynamic func horosPlanarHasPresentationFilter() -> Bool { horos_convolution }

    /// Whether the window is the centre and the width of a sigmoid
    /// (SigmoidWindow) and not of a straight line: the file says so of these
    /// values, and no opacity table was given to the image, which is the
    /// user's own curve in place of it.
    @nonobjc final var drawsSigmoidWindow: Bool {
        windowIsSigmoid && horos_transferFunctionPtr == nil && !horos_isRGB && !horos_fixed8bitsWLWW && !hasOtherValues
    }

    /// Whether the picture is drawn through the fixed 8-bit window.
    @objc(horosPlanarUsesFixedWindow)
    public dynamic func horosPlanarUsesFixedWindow() -> Bool { horos_fixed8bitsWLWW }

    /// The controller of a volume-rendered slab, or nil.
    @objc(horosPlanarThickSlab)
    public dynamic func horosPlanarThickSlab() -> ThickSlabController? { horos_thickSlab }

    /// The slab this image is shown through: `stack` images of its series,
    /// centred on it and kept inside the series (ThickSlabSpan), going
    /// towards the start of the series with `stackDirection`.
    private func slabSpan(stack: Int) -> ThickSlabSpan {
        ThickSlabSpan(images: stack, at: Int(pixPos), of: horos_pixArray?.count ?? 0, towardsStart: stackDirection != 0)
    }

    /// The pixels of the images of the slab that have them, this image's
    /// among them, in the order the slab reduces them: the same for every
    /// image that shows the same slab.
    private func slabSlices(stack: Int) -> [UnsafePointer<Float>] {
        let list = horos_pixArray ?? []
        let position = Int(pixPos)
        return slabSpan(stack: stack).ordered.compactMap { index in
            if index == position { return horos_fImage.map { UnsafePointer($0) } }
            guard index >= 0 && index < list.count, let pixels = (list[index] as? DCMPix)?.fImage else { return nil }
            return UnsafePointer(pixels)
        }
    }

    /// The thick slab of a grey image: a new buffer with the mean, maximum or
    /// minimum of the slab; for the volume rendering modes the
    /// ThickSlabController's picture becomes the 8-bit one and nil is returned.
    @objc(computeThickSlab)
    public dynamic func computeThickSlab() -> UnsafeMutablePointer<Float>! {
        let fixed = horos_fixed8bitsWLWW
        let iww: Float = fixed ? 256 : horos_ww
        let iwl: Float = fixed ? 127 : horos_wl
        let width = horos_width, height = horos_height
        let stack = Int(horos_stack), position = Int(pixPos)

        switch stackMode {
        case 4, 5:    // Volume Rendering
            guard horos_thickSlab != nil else { return nil }
            // The images of the slab lie one after the other in the volume,
            // in the order of the series: the slab starts at the first of
            // them, which is before this one unless the slab was pulled back
            // to the start of the series.
            let span = slabSpan(stack: stack)
            let source = horos_fImage.map { $0 - (position - span.first) * height * width }
            let rgba = HorosDCMPixRenderThickSlab(horos_thickSlab, source, span.count, iwl, displayInverted ? -iww : iww)
            horos_thickSlabVRActivated = true
            baseAddr = rgba.map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: CChar.self) }
            return nil

        case 1, 2, 3:    // Mean, Maximum IP, Minimum IP
            countstackMean = 1
            let count = height * width
            guard let result = malloc(count * MemoryLayout<Float>.size)?.assumingMemoryBound(to: Float.self) else { return nil }
            // The first image of the slab that has pixels, then the others folded into it.
            let slices = slabSlices(stack: stack)
            // With no pixels in any image of the slab, a slab of zeros and not what the memory held.
            if let first = slices.first {
                memcpy(result, first, count * MemoryLayout<Float>.size)
            } else {
                memset(result, 0, count * MemoryLayout<Float>.size)
            }
            ThickSlabReduction.fold(into: result, count: count, slices: Array(slices.dropFirst()), mode: Int(stackMode),
                                    workers: Int(DCMPix.maxProcessors()))
            if stackMode == Int16(ThickSlabReduction.mean) { countstackMean = Float(max(1, slices.count)) }
            ThickSlabReduction.divide(result, count: count, by: countstackMean)
            return result

        default:
            return nil
        }
    }

    /// Borrow the planes only for the duration of a read or a render.
    func slabSamples() -> ThickSlabReduction.Samples? {
        let mode = Int(stackMode)
        if (1...3).contains(mode), horos_stack > 1 {
            let slices = slabSlices(stack: Int(horos_stack))
            guard let first = slices.first else { return nil }
            return .init(first: first, rest: slices.dropFirst(), mode: mode)
        }
        guard let pixels = horos_fImage else { return nil }
        return .init(first: UnsafePointer(pixels), rest: [], mode: mode)
    }

    /// The ARGB image through the slab, before the window or display filters.
    @objc(computeThickSlabRGB)
    public dynamic func computeThickSlabRGB() -> UnsafeMutablePointer<Float>! {
        let count = horos_height * horos_width
        guard let samples = slabSamples(), let result = malloc(count * MemoryLayout<Float>.size) else { return nil }
        samples.renderColour(into: result, pixels: count)
        return result.assumingMemoryBound(to: Float.self)
    }

    func colourAtPixel(x: Int, y: Int) -> (red: Int, green: Int, blue: Int) {
        guard x >= 0, x < horos_width, y >= 0, y < horos_height else { return (0, 0, 0) }
        return slabSamples()?.rgb(at: x + y * horos_width) ?? (0, 0, 0)
    }

    /// The value at a pixel, through the slab (the mean of a colour pixel's
    /// red, green and blue); 0 outside the image.
    @objc(getPixelValueX:Y:)
    public dynamic func getPixelValueX(_ x: Int, y: Int) -> Float {
        let width = horos_width
        if x < 0 || x >= width || y < 0 || y >= horos_height { return 0 }
        return slabSamples()?.value(at: x + y * width, isRGB: horos_isRGB) ?? 0
    }

    // MARK: - Convolution

    @objc(normalization)
    public dynamic func normalization() -> Float { horos_normalization }

    @objc(kernelsize)
    public dynamic func kernelsize() -> Int16 { horos_kernelsize }

    /// The convolution's weights (25 floats, `kernelsize` × `kernelsize` used).
    @objc(kernel)
    public dynamic func kernel() -> UnsafeMutablePointer<Float>! { horos_kernel }

    /// Sets the presentation convolution, or turns it off with no weights.
    @objc(setConvolutionKernel:::)
    public dynamic func setConvolutionKernel(_ val: UnsafeMutablePointer<Float>!, _ size: Int16, _ norm: Float) {
        if let val {
            horos_kernelsize = size
            horos_convolution = true
            horos_normalization = norm
            // The weights have room for 5 × 5.
            for i in 0..<min(Int(size) * Int(size), 25) { horos_kernel[i] = val[i] }
        } else {
            horos_convolution = false
        }
        horos_updateToBeApplied = true
    }

    /// `src` through the convolution, in a new buffer; `src` is freed unless
    /// it is fImage. Nil for no pixels.
    @objc(applyConvolutionOnImage:RGB:)
    public dynamic func applyConvolution(onImage src: UnsafeMutablePointer<Float>!, rgb color: Bool) -> UnsafeMutablePointer<Float>! {
        checkLoad()
        guard let src else { return nil }
        let convolution = ImageConvolution(weights: horos_kernel, size: Int(horos_kernelsize), normalization: horos_normalization)
        let result: UnsafeMutablePointer<Float>?
        if color {
            result = convolution.filtered(argb: UnsafeRawPointer(src), width: horos_width, height: horos_height)?
                .assumingMemoryBound(to: Float.self)
        } else {
            result = convolution.filtered(src, width: horos_width, height: horos_height)
        }
        if result != nil && src != horos_fImage { free(src) }
        return result
    }

    /// The convolution applied to the pixels themselves.
    @objc(applyConvolutionOnSourceImage)
    public dynamic func applyConvolutionOnSourceImage() {
        checkLoad()
        let result = applyConvolution(onImage: horos_fImage, rgb: horos_isRGB)
        if result != horos_fImage, let result, let pixels = horos_fImage {
            memcpy(pixels, result, horos_height * horos_width * MemoryLayout<Float>.size)
            free(result)
            pixelsWereEdited()
        }
    }
}
