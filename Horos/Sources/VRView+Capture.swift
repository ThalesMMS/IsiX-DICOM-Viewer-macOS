/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Accelerate
import AppKit
import IsiXImaging

private extension IsiXVTKRayCastImageGeometry {
    /// An allocated ray buffer can still have an empty viewport during
    /// layout. Its sampling distance cannot calibrate a reconstructed plane.
    var hasReadablePlane: Bool {
        sampleDistance.isFinite && sampleDistance > 0 &&
        inUseSize.0 > 0 && inUseSize.1 > 0 &&
        inUseSize.0 <= memorySize.0 && inUseSize.1 <= memorySize.1
    }
}

// The pictures VRView hands out: the full-depth capture of the ray caster's
// image (values in the volume's units, for the DICOM exports), the raw pixels
// of the frame (RGB with the 2D layer and the logo, or full depth), the
// NSImage and the copy to the pasteboard. A Swift extension of the class,
// with the same selectors.
//
// The buffers are malloc'ed as before: the callers free them. The @try of
// the raw pixels' capture is HorosObjCException, with the same log.

extension VRView {

    // MARK: - Full depth

    @objc(prepareFullDepthCapture)
    func prepareFullDepthCapture() {
        horos_fullDepthEngineCopy = engine

        if engine != 0 {
            engine = 0 // Switch to CPU !
        }

        captureFullDepthInMappers()
    }

    /// The ray casters of the volume and of the fused series write the 16 bits
    /// of each voxel, on the present scale, instead of its opacity. It is a
    /// state of the ray caster: one made while the capture is on, for a volume
    /// that changed, takes it here too. Its picture would hold opacities, 32767
    /// for the largest value, read back as 16 bits of the volume.
    /// A volume in colour has colours and no value: its ray caster stays as it
    /// is. The series fused over it is captured as over any other. A fused
    /// series in colour gives its own colours, each channel projected by itself.
    @nonobjc func captureFullDepthInMappers() {
        let controller = horos_controller
        let range = IsiXVTKScalarRange(start: horos_valueFactor * (horos_OFFSET16 + (controller?.minimumValue() ?? 0)),
                                       end: horos_valueFactor * (horos_OFFSET16 + (controller?.maximumValue() ?? 0)))
        let blendingRange = IsiXVTKScalarRange(start: horosBlendingValueFactor * (horosBlendingOffset + (controller?.blendingMinimumValue() ?? 0)),
                                               end: horosBlendingValueFactor * (horosBlendingOffset + (controller?.blendingMaximumValue() ?? 0)))

        if horos_firstObject?.isRGB ?? false {
            guard horos_blendingController != nil else { return }
            horos_vtk.prepareFusedFullDepth(with: blendingRange, preparingVolume: !horosIsHiddenRenderer)
            horos_fusedFullDepth = true
            return
        }

        // The render that reads the capture prepares the volume, from the
        // 16 bits of the time shown. Prepared here, a hidden view's would be of
        // the former time, thrown away by that render.
        var volumeDone: ObjCBool = false
        horos_vtk.prepareFullDepth(with: range, blendingRange: blendingRange, preparingVolume: !horosIsHiddenRenderer, volume: &volumeDone)

        if volumeDone.boolValue {
            horos_fullDepthMode = 1
        }
    }

    @objc(restoreFullDepthCapture)
    func restoreFullDepthCapture() {
        horosProjectedValues = nil
        var volumeDone: ObjCBool = false
        horos_vtk.restoreFullDepth(preparingVolume: !horosIsHiddenRenderer, volume: &volumeDone)

        if volumeDone.boolValue {
            horos_fullDepthMode = 0
            horos_fusedFullDepth = false
        }

        if engine != horos_fullDepthEngineCopy {
            engine = horos_fullDepthEngineCopy // Restore !
        }

        minimumStep = 0

        needsDisplay = true
    }

    @objc(imageInFullDepthWidth:height:isRGB:)
    func imageInFullDepthWidth(_ w: UnsafeMutablePointer<Int>!, height h: UnsafeMutablePointer<Int>!,
                               isRGB rgb: UnsafeMutablePointer<ObjCBool>!) -> UnsafeMutablePointer<Float>! {
        return imageInFullDepthWidth(w, height: h, isRGB: rgb, blendingView: false)
    }

    @objc(imageInFullDepthWidth:height:isRGB:blendingView:)
    func imageInFullDepthWidth(_ w: UnsafeMutablePointer<Int>!, height h: UnsafeMutablePointer<Int>!,
                               isRGB rgb: UnsafeMutablePointer<ObjCBool>!, blendingView: Bool) -> UnsafeMutablePointer<Float>! {
        return fullDepthImage(w, h, rgb, blendingView: blendingView)
    }

    /// Whether the ray caster has a picture to read: it has one once it has
    /// rendered. A plane of the 3D MPR that the Metal reslice refuses is read
    /// from that picture, and the opening of the window skips the render,
    /// which the window does once it is shown: a ray caster that has rendered
    /// nothing yet is the one case where the view renders during the opening,
    /// or it would open on nothing.
    @objc(hasFullDepthPicture) func hasFullDepthPicture() -> Bool {
        let vtk = horos_vtk
        return !horos_volumeAwaitsCast && vtk.hasVolumeMapper && vtk.rayCastImageFused(false) != nil &&
            vtk.rayCastImageInfoFused(false).hasReadablePlane
    }

    /// The picture of -imageInFullDepthWidth:height:isRGB:blendingView:, read
    /// from the ray caster through the VTK adapter, which reports a failure
    /// rather than raising. The ray caster has a picture once it has
    /// rendered: before that, or when the adapter caught a failure, there is
    /// none to read and the answer is nil, which every caller takes for "no
    /// picture".
    private func fullDepthImage(_ w: UnsafeMutablePointer<Int>, _ h: UnsafeMutablePointer<Int>,
                                _ rgb: UnsafeMutablePointer<ObjCBool>, blendingView: Bool) -> UnsafeMutablePointer<Float>? {
        let vtk = horos_vtk
        guard blendingView ? vtk.hasBlendingMapper : vtk.hasVolumeMapper else { return nil }

        // Of a volume replaced since, a hidden view has no picture: it is cast
        // now, of the time shown.
        if blendingView ? horos_fusedAwaitsCast : horos_volumeAwaitsCast {
            if blendingView { renderBlendedVolume() } else { render() }
            guard !(blendingView ? horos_fusedAwaitsCast : horos_volumeAwaitsCast) else { return nil }
        }

        let rayCastImage = vtk.rayCastImageInfoFused(blendingView)
        guard rayCastImage.hasReadablePlane else { return nil }

        if !blendingView { horosWriteDirectPictureIntoImage() }
        guard let im = vtk.rayCastImageFused(blendingView) else { return nil }

        let fullSize0 = Int(rayCastImage.memorySize.0)

        w.pointee = Int(rayCastImage.inUseSize.0)
        h.pointee = Int(rayCastImage.inUseSize.1)

        let renderingMode = self.renderingMode
        // The layer read decides what its picture is, never the one under it: a
        // projection of a series of values is of values, all the rest of colours.
        let inColour = blendingView ? horos_isBlendingRGB : horos_firstObject?.isRGB ?? false
        if !inColour && (renderingMode == 1 || renderingMode == 3 || renderingMode == 2) { // MIP
            // Fractions do not go through the 16 bits of the image, whose step
            // is 1 for most ranges.
            if !blendingView, let projected = horosProjectedValues, projected.width == w.pointee, projected.height == h.pointee,
               horos_firstObject?.seriesValuesAreWhole == false {
                rgb.pointee = false
                return VRFullDepthReadback.projection(projected.values, width: w.pointee, height: h.pointee, missing: -horos_OFFSET16)
            }
            let picture = blendingView
                ? VRFullDepthReadback.projection(im, memoryWidth: fullSize0, width: w.pointee, height: h.pointee,
                                                 valueFactor: horosBlendingValueFactor, offset: horosBlendingOffset)
                : VRFullDepthReadback.projection(im, memoryWidth: fullSize0, width: w.pointee, height: h.pointee,
                                                 valueFactor: horos_valueFactor, offset: horos_OFFSET16)
            guard let picture else { return nil }
            rgb.pointee = false
            return picture
        } else {
            // The fused series is drawn over the image by the plane's own view:
            // with the opacity its rays met, or it would cover the image, black
            // included where they met nothing.
            guard let picture = VRFullDepthReadback.colour(im, memoryWidth: fullSize0, width: w.pointee, height: h.pointee,
                                                           ownOpacity: blendingView,
                                                           ofColours: blendingView && inColour) else {
                return nil
            }
            rgb.pointee = true
            return UnsafeMutableRawPointer(picture).assumingMemoryBound(to: Float.self)
        }
    }

    // MARK: - Raw pixels

    @objc(getRawPixels::::::)
    dynamic func getRawPixels(_ width: UnsafeMutablePointer<Int>!, _ height: UnsafeMutablePointer<Int>!, _ spp: UnsafeMutablePointer<Int>!,
                      _ bpp: UnsafeMutablePointer<Int>!, _ screenCapture: Bool, _ force8bits: Bool) -> UnsafeMutablePointer<UInt8>! {
        return getRawPixels(width, height, spp, bpp, screenCapture, force8bits, offset: nil, isSigned: nil)
    }

    @objc(getRawPixels::::::offset:isSigned:)
    dynamic func getRawPixels(_ width: UnsafeMutablePointer<Int>!, _ height: UnsafeMutablePointer<Int>!, _ spp: UnsafeMutablePointer<Int>!,
                              _ bpp: UnsafeMutablePointer<Int>!, _ screenCapture: Bool, _ force8bits: Bool,
                              offset: UnsafeMutablePointer<Int32>!, isSigned: UnsafeMutablePointer<ObjCBool>!) -> UnsafeMutablePointer<UInt8>! {
        // The planes Metal makes leave the ray caster's picture behind.
        if !force8bits, horosIsHiddenRenderer, horosCanDrawFrame { render() }
        return capturePixels(width, height, spp, bpp, force8bits, offset: offset, isSigned: isSigned, sampleSlope: nil)
    }

    @nonobjc func capturePixels(_ width: UnsafeMutablePointer<Int>, _ height: UnsafeMutablePointer<Int>,
                                _ spp: UnsafeMutablePointer<Int>, _ bpp: UnsafeMutablePointer<Int>, _ force8bits: Bool,
                                offset: UnsafeMutablePointer<Int32>?, isSigned: UnsafeMutablePointer<ObjCBool>?,
                                sampleSlope: UnsafeMutablePointer<Float>?) -> UnsafeMutablePointer<UInt8>? {
        sampleSlope?.pointee = 1
        if force8bits, horosIsHiddenRenderer { drawHiddenFrame() }
        if force8bits, let cinematic {
            cinematic.capturing = true
            defer { cinematic.capturing = false }
            guard horosRenderFrame() else { return nil }
        } else if force8bits, !volumeShadows.prepareCapture(in: self) {
            return nil
        }
        var buf: UnsafeMutablePointer<UInt8>? = nil

        let drawLock = VRView.horos_drawLock
        drawLock?.lock()

        if let e = HorosObjCException.caught({
            buf = self.rawPixels(width, height, spp, bpp, force8bits, offset, isSigned, sampleSlope)
        }) {
            _N2LogExceptionImpl(e, true, "-[VRView getRawPixels::::::offset:isSigned:]")
        }

        drawLock?.unlock()

        return buf
    }

    /// The body of the @try of -getRawPixels::::::offset:isSigned:.
    private func rawPixels(_ width: UnsafeMutablePointer<Int>, _ height: UnsafeMutablePointer<Int>, _ spp: UnsafeMutablePointer<Int>,
                           _ bpp: UnsafeMutablePointer<Int>, _ force8bits: Bool,
                           _ offset: UnsafeMutablePointer<Int32>?, _ isSigned: UnsafeMutablePointer<ObjCBool>?,
                           _ sampleSlope: UnsafeMutablePointer<Float>?) -> UnsafeMutablePointer<UInt8>? {
        var buf: UnsafeMutablePointer<UInt8>? = nil
        let fullDepthCapture = !force8bits

        if fullDepthCapture {
            var rgb: ObjCBool = false

            guard let sfData = imageInFullDepthWidth(width, height: height, isRGB: &rgb) else { return nil }

            if rgb.boolValue {
                spp.pointee = 3
                bpp.pointee = 8

                let bytes = UnsafeMutableRawPointer(sfData).assumingMemoryBound(to: UInt8.self)
                buf = bytes

                CaptureRaster.rgbFromARGB(bytes, pixelCount: width.pointee * height.pointee, into: bytes)
            } else {
                spp.pointee = 1
                bpp.pointee = 16

                let controller = horos_controller
                let firstObject = (controller?.curPixList()?.firstObject as? DCMPix) ?? horos_firstObject
                let modality = firstObject?.modalityString ?? controller?.viewer2D()?.modality()
                let minimum = controller?.minimumValue() ?? 0
                let slope = ViewCaptureRequest.sampleSlope(modality: modality, suvFactor: firstObject?.appliedFactorPET2SUV() ?? 0,
                                                           slope: firstObject?.slope ?? 0)
                var scale = CaptureRaster.SampleScale(encoding: .init(minimumOfSeries: minimum), slope: slope)
                if let sampleSlope {
                    let count = width.pointee * height.pointee
                    if ViewCaptureRequest.sampleScaleRule(modality: modality, calculated: firstObject?.calculatedUnit != nil) == .source {
                        scale = .pet(sfData, count: count, minimumOfSeries: minimum, preferred: slope)
                    } else if let firstObject {
                        // The extremes of the window are at least 1 apart, too far for a map in mm2/s.
                        let isWhole = firstObject.seriesValuesAreWhole
                        scale = .values(sfData, count: count, series: isWhole ? CaptureRaster.span(minimum, controller?.maximumValue() ?? 0)
                                            : firstObject.seriesValueRange, seriesIsWhole: isWhole)
                    }
                    sampleSlope.pointee = scale.slope
                }

                buf = malloc(width.pointee * height.pointee * spp.pointee * bpp.pointee / 8)?.assumingMemoryBound(to: UInt8.self)
                if let buf {
                    isSigned?.pointee = ObjCBool(scale.encoding.isSigned)
                    offset?.pointee = scale.encoding.offset
                    CaptureRaster.convertFloatSamples(sfData, width: width.pointee, height: height.pointee, scale: scale, into: buf)
                }

                free(sfData)
            }
        } else {
            spp.pointee = 3
            bpp.pointee = 8
            // Two pictures, one an eye, side by side as the original stereo exported them.
            let bothEyes = horosStereoMode() == StereoMode.oneScreen.rawValue || horosStereoMode() == StereoMode.twoScreens.rawValue
            buf = horos_vtk.copyFrameRGBWidth(width, height: height, stereo: bothEyes)
            if let buf {
                let rowBytes = width.pointee * 3
                // The text and 2D actors are over the volume, not in it.
                for overlay in subviews {
                    if let overlay = overlay as? AnnotationOverlay {
                        overlay.composite(onto: buf, width: width.pointee, height: height.pointee, originX: 0, originY: 0)
                    }
                }
                // Add the small logo at the lower-left corner of the image.
                let logo = NSImage(named: "SmallLogo.tif")

                if let tiff = logo?.tiffRepresentation, let TIFFRep = NSBitmapImageRep(data: tiff) {
                    let rows = min(TIFFRep.pixelsHigh, height.pointee)
                    let columns = max(0, min(TIFFRep.pixelsWide, width.pointee - 2))
                    var y = 0
                    while y < rows && columns > 0 {
                        var destination = buf + (height.pointee - rows + y) * rowBytes + 2 * 3
                        for x in 0..<columns {
                            if let color = TIFFRep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                               color.redComponent != 0 || color.greenComponent != 0 || color.blueComponent != 0 {
                                destination[0] = UInt8(truncatingIfNeeded: lround(Double(color.redComponent * 255)))
                                destination[1] = UInt8(truncatingIfNeeded: lround(Double(color.greenComponent * 255)))
                                destination[2] = UInt8(truncatingIfNeeded: lround(Double(color.blueComponent * 255)))
                            }
                            destination += 3
                        }
                        y += 1
                    }
                }
            }
        }

        return buf
    }

    // MARK: - The picture

    @objc(nsimage:)
    func nsimage(_ originalSize: Bool) -> NSImage! {
        var width = 0, height = 0, spp = 0, bpp = 0

        resetAutorotate(self)

        guard let dataPtr = getRawPixels(&width, &height, &spp, &bpp, !originalSize, true) else { return nil }

        let colorSpace: NSColorSpaceName = spp == 3 ? .calibratedRGB : .calibratedWhite

        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: bpp,
                                   samplesPerPixel: spp, hasAlpha: false, isPlanar: false, colorSpaceName: colorSpace,
                                   bytesPerRow: width * bpp * spp / 8, bitsPerPixel: bpp * spp)!

        memcpy(rep.bitmapData, dataPtr, height * width * bpp * spp / 8)

        let image = NSImage()
        image.addRepresentation(rep)

        free(dataPtr)

        return image
    }

    @objc(copy:)
    func copy(_ sender: Any?) {
        let pb = NSPasteboard.general

        pb.declareTypes([.tiff], owner: self)

        let im = nsimage(false)

        pb.setData(im?.tiffRepresentation, forType: .tiff)
    }
}

/// The two readbacks of the ray caster's image (four 16-bit words a sample,
/// R first, rows from the bottom, `memoryWidth` samples a row in memory), rows
/// top first, in buffers the caller frees.
enum VRFullDepthReadback {

    /// A projection: the fourth word of each sample, the projected value
    /// (`-prepareFullDepthCapture`), in the volume's units: divided by
    /// `valueFactor` (unless 1) less `offset`. Nil when the first buffer cannot
    /// be had; nil inside when the second cannot.
    static func projection(_ im: UnsafeMutablePointer<UInt16>, memoryWidth fullSize0: Int, width w: Int, height h: Int,
                           valueFactor: Float, offset: Float) -> UnsafeMutablePointer<Float>?? {
        guard let destFixedPtr = malloc((w + 1) * (h + 1) * MemoryLayout<UInt16>.size)?
            .assumingMemoryBound(to: UInt16.self) else { return nil }
        var destPtr = destFixedPtr

        var iptr = im + 3 + 4 * (h - 1) * fullSize0

        var j = h
        let rowBytes = 4 * fullSize0
        while j > 0 {
            j -= 1
            var iptrTemp = iptr
            var i = w
            while i > 0 {
                i -= 1
                destPtr.pointee = iptrTemp.pointee
                destPtr += 1
                iptrTemp += 4
            }

            iptr -= rowBytes
        }

        var mul = Float(1.0 / Double(valueFactor))
        let add = -offset

        if valueFactor == 1 {
            mul = 1
        }

        var src = vImage_Buffer(data: destFixedPtr, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 2)

        var dst = vImage_Buffer()
        dst.data = malloc((w + 1) * (h + 1) * MemoryLayout<Float>.size)
        if dst.data != nil {
            dst.height = vImagePixelCount(h)
            dst.width = vImagePixelCount(w)
            dst.rowBytes = w * 4

            vImageConvert_16UToF(&src, &dst, add, mul, 0)
        }

        free(destFixedPtr)

        return .some(dst.data?.assumingMemoryBound(to: Float.self))
    }

    /// The same from the values Metal projected, a float a pixel, rows top
    /// first: those of the volume, `missing` where there is none.
    static func projection(_ values: Data, width w: Int, height h: Int, missing: Float) -> UnsafeMutablePointer<Float>? {
        guard values.count == w * h * MemoryLayout<Float>.size,
              let picture = malloc((w + 1) * (h + 1) * MemoryLayout<Float>.size)?.assumingMemoryBound(to: Float.self) else { return nil }
        _ = values.copyBytes(to: UnsafeMutableBufferPointer(start: picture, count: w * h))
        for i in 0..<w * h where !picture[i].isFinite { picture[i] = missing }
        return picture
    }

    /// A colour picture: each sample's own R, G and B, as ARGB bytes, opaque or,
    /// with `ownOpacity`, of the opacity of the sample. The ray caster's colours
    /// are already times that opacity; the view that blends the bytes over an
    /// image multiplies them by it, so they are divided by it here. The fusion's
    /// slider acts on that opacity, which for a series in colour (`ofColours`) is
    /// also times the mean of its red, green and blue, the alpha a colour image
    /// is loaded with (ColourChannels.fillAlpha): it mixes as in a 2D viewer.
    static func colour(_ im: UnsafeMutablePointer<UInt16>, memoryWidth fullSize0: Int, width w: Int, height h: Int,
                       ownOpacity: Bool = false, ofColours: Bool = false) -> UnsafeMutablePointer<UInt8>? {
        /// 32767 is 1.
        func byte(_ colour: UInt16, over opacity: Int) -> UInt8 { UInt8(min(255, (Int(colour) * 255 + opacity / 2) / opacity)) }
        guard let destFixedPtr = malloc((w + 1) * (h + 1) * 4)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var destPtr = destFixedPtr

        // The ray-cast image is RGBA, four components per pixel, R first:
        // each pixel's own R, G and B, as ARGB bytes. The loop used to start
        // on the alpha and skip it, reading the next pixel's colour.
        var iptr = im + 4 * (h - 1) * fullSize0

        var j = h
        let rowBytes = 4 * fullSize0
        while j > 0 {
            j -= 1
            var iptrTemp = iptr
            var i = w
            while i > 0 {
                i -= 1
                if ownOpacity {
                    let opacity = Int(iptrTemp[3])
                    destPtr[0] = byte(iptrTemp[3], over: 32767)
                    for c in 0..<3 { destPtr[c + 1] = opacity > 0 ? byte(iptrTemp[c], over: opacity) : 0 }
                    if ofColours { destPtr[0] = UInt8(Int(destPtr[0]) * ((Int(destPtr[1]) + Int(destPtr[2]) + Int(destPtr[3])) / 3) / 255) }
                } else {
                    destPtr[0] = 255
                    destPtr[1] = UInt8(truncatingIfNeeded: iptrTemp[0] >> 7)
                    destPtr[2] = UInt8(truncatingIfNeeded: iptrTemp[1] >> 7)
                    destPtr[3] = UInt8(truncatingIfNeeded: iptrTemp[2] >> 7)
                }
                destPtr += 4
                iptrTemp += 4
            }

            iptr -= rowBytes
        }

        return destFixedPtr
    }
}
