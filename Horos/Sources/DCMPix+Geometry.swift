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

import Accelerate
import AppKit
import Foundation
import IsiXImaging

/// Where an image lies and how it is drawn turned: its orientation, the
/// conversions between its pixels, the patient and its slice, the origins of
/// two images compared, and the images it renders rotated, scaled, flipped,
/// merged and copied. The arithmetic is IsiXImaging's
/// (ImagePlaneCoordinates, ImageRendering); this reads and writes the image.
extension DCMPix {
    private var orientationPointer: UnsafePointer<Double> { UnsafePointer(horos_orientation) }

    // MARK: - Orientation

    /// The nine values of the orientation: rows, columns, normal.
    @objc(orientationDouble:)
    public dynamic func orientationDouble(_ c: UnsafeMutablePointer<Double>!) {
        checkLoad()
        for i in 0..<9 { c[i] = horos_orientation[i] }
    }

    /// The nine values of the orientation, in single precision.
    @objc(orientation:)
    public dynamic func orientation(_ c: UnsafeMutablePointer<Float>!) {
        checkLoad()
        for i in 0..<9 { c[i] = Float(horos_orientation[i]) }
    }

    /// Takes the row and column cosines (six values), made unit, and their unit normal.
    @objc(setOrientationDouble:)
    public dynamic func setOrientationDouble(_ c: UnsafeMutablePointer<Double>!) {
        ImagePlaneGeometryFunctions.setOrientation(horos_orientation, fromCosines: c)
        // The file's letters name the sides of its own rows and columns.
        patientOrientation = nil
    }

    /// Takes the row and column cosines (six values) in single precision.
    @objc(setOrientation:)
    public dynamic func setOrientation(_ c: UnsafeMutablePointer<Float>!) {
        var d = [Double](repeating: 0, count: 6)
        for i in 0..<6 { d[i] = Double(c[i]) }
        setOrientationDouble(&d)
    }

    /// Whether `c` has this image's orientation, within 0.001 for each value.
    @objc(identicalOrientationTo:)
    public dynamic func identicalOrientation(to c: DCMPix!) -> Bool {
        var o = [Double](repeating: 0, count: 9)
        c?.orientationDouble(&o)
        for i in 0..<9 where abs(o[i] - horos_orientation[i]) > 0.001 {
            return false
        }
        return true
    }

    /// Whether the orientation has a normal: a plane placed by its cosines.
    @objc(is3DPlane)
    public dynamic func is3DPlane() -> Bool {
        horos_orientation[6] != 0 || horos_orientation[7] != 0 || horos_orientation[8] != 0
    }

    /// The orientation of this image flipped and turned by `rotation` degrees
    /// in a view, into nine floats.
    @objc(orientationCorrected:rotation:xFlipped:yFlipped:)
    public dynamic func orientationCorrected(_ correctedOrientation: UnsafeMutablePointer<Float>!, rotation: Float,
                                             xFlipped: Bool, yFlipped: Bool) {
        var o = [Float](repeating: 0, count: 9)
        orientation(&o)
        let corrected = ImagePlaneCoordinates.correctedOrientation(o, rotation: rotation, xFlipped: xFlipped, yFlipped: yFlipped)
        for i in 0..<9 { correctedOrientation[i] = corrected[i] }
    }

    // MARK: - Pixel, patient and slice coordinates

    /// The patient coordinates (mm) of pixel (x, y); with `pixelCenter`, of its centre.
    @objc(convertPixX:pixY:toDICOMCoords:pixelCenter:)
    public dynamic func convertX(_ x: Float, pixY y: Float, toDICOMCoords d: UnsafeMutablePointer<Float>!, pixelCenter: Bool) {
        let p = ImagePlaneCoordinates.patientPoint(x: x, y: y, pixelCenter: pixelCenter,
                                                   originX: horos_originX, originY: horos_originY, originZ: horos_originZ,
                                                   orientation: orientationPointer, spacingX: horos_pixelSpacingX, spacingY: horos_pixelSpacingY)
        d[0] = p.x; d[1] = p.y; d[2] = p.z
    }

    @objc(convertPixX:pixY:toDICOMCoords:)
    public dynamic func convertX(_ x: Float, pixY y: Float, toDICOMCoords d: UnsafeMutablePointer<Float>!) {
        convertX(x, pixY: y, toDICOMCoords: d, pixelCenter: true)
    }

    @objc(convertPixDoubleX:pixY:toDICOMCoords:pixelCenter:)
    public dynamic func convertDoubleX(_ x: Double, pixY y: Double, toDICOMCoords d: UnsafeMutablePointer<Double>!, pixelCenter: Bool) {
        let p = ImagePlaneCoordinates.patientPoint(x: x, y: y, pixelCenter: pixelCenter,
                                                   originX: horos_originX, originY: horos_originY, originZ: horos_originZ,
                                                   orientation: orientationPointer, spacingX: horos_pixelSpacingX, spacingY: horos_pixelSpacingY)
        d[0] = p.x; d[1] = p.y; d[2] = p.z
    }

    @objc(convertPixDoubleX:pixY:toDICOMCoords:)
    public dynamic func convertDoubleX(_ x: Double, pixY y: Double, toDICOMCoords d: UnsafeMutablePointer<Double>!) {
        convertDoubleX(x, pixY: y, toDICOMCoords: d, pixelCenter: true)
    }

    /// A patient point (mm) in this slice's axes; with `pixelCenter`, from the
    /// first pixel's corner.
    @objc(convertDICOMCoords:toSliceCoords:pixelCenter:)
    public dynamic func convertDICOMCoords(_ dc: UnsafeMutablePointer<Float>!, toSliceCoords sc: UnsafeMutablePointer<Float>!, pixelCenter: Bool) {
        let s = ImagePlaneCoordinates.slicePoint(SIMD3(dc[0], dc[1], dc[2]), pixelCenter: pixelCenter,
                                                 originX: horos_originX, originY: horos_originY, originZ: horos_originZ,
                                                 orientation: orientationPointer, spacingX: horos_pixelSpacingX, spacingY: horos_pixelSpacingY)
        sc[0] = s.x; sc[1] = s.y; sc[2] = s.z
    }

    @objc(convertDICOMCoords:toSliceCoords:)
    public dynamic func convertDICOMCoords(_ dc: UnsafeMutablePointer<Float>!, toSliceCoords sc: UnsafeMutablePointer<Float>!) {
        convertDICOMCoords(dc, toSliceCoords: sc, pixelCenter: true)
    }

    @objc(convertDICOMCoordsDouble:toSliceCoords:pixelCenter:)
    public dynamic func convertDICOMCoordsDouble(_ dc: UnsafeMutablePointer<Double>!, toSliceCoords sc: UnsafeMutablePointer<Double>!,
                                                 pixelCenter: Bool) {
        let s = ImagePlaneCoordinates.slicePoint(SIMD3(dc[0], dc[1], dc[2]), pixelCenter: pixelCenter,
                                                 originX: horos_originX, originY: horos_originY, originZ: horos_originZ,
                                                 orientation: orientationPointer, spacingX: horos_pixelSpacingX, spacingY: horos_pixelSpacingY)
        sc[0] = s.x; sc[1] = s.y; sc[2] = s.z
    }

    @objc(convertDICOMCoordsDouble:toSliceCoords:)
    public dynamic func convertDICOMCoordsDouble(_ dc: UnsafeMutablePointer<Double>!, toSliceCoords sc: UnsafeMutablePointer<Double>!) {
        convertDICOMCoordsDouble(dc, toSliceCoords: sc, pixelCenter: true)
    }

    /// The patient coordinates of the image's centre pixel.
    @objc(getSliceCenter3DCoords:)
    public dynamic func getSliceCenter3DCoords(_ center: UnsafeMutablePointer<Float>!) {
        guard let center else { return }
        convertX(Float(pwidth / 2), pixY: Float(pheight / 2), toDICOMCoords: center)
    }

    /// The index of the image of `pixList` whose plane is nearest to a patient
    /// point, and that point in its slice coordinates.
    @objc(nearestSliceInPixelList:withDICOMCoords:sliceCoords:)
    public static dynamic func nearestSlice(inPixelList pixList: [Any]!, withDICOMCoords dicomCoords: UnsafeMutablePointer<Float>!,
                                            sliceCoords nearestSliceCoords: UnsafeMutablePointer<Float>!) -> Int32 {
        let list = (pixList ?? []) as NSArray
        var nearest: UInt32 = 0
        var minDist = Float.greatestFiniteMagnitude
        for i in 0..<UInt32(truncatingIfNeeded: list.count) {
            var sliceCoords = [Float](repeating: 0, count: 3)
            guard let pix = list.object(at: Int(i)) as? DCMPix else { continue }
            pix.convertDICOMCoords(dicomCoords, toSliceCoords: &sliceCoords)
            if abs(sliceCoords[2]) < minDist {
                minDist = abs(sliceCoords[2])
                for k in 0..<3 { nearestSliceCoords[k] = sliceCoords[k] }
                nearest = i
            }
        }
        return Int32(bitPattern: nearest)
    }

    // MARK: - Origins

    /// The shift, in pixels of `pix2`, from the centre of `pix2` to the centre of `pix1`.
    @objc(originDeltaBetween:And:)
    public static dynamic func originDeltaBetween(_ pix1: DCMPix!, and pix2: DCMPix!) -> NSPoint {
        guard let pix1, let pix2 else { return .zero }
        let destSpacingX = pix1.pixelSpacingX, destSpacingY = pix1.pixelSpacingY
        let senderSpacingX = pix2.pixelSpacingX, senderSpacingY = pix2.pixelSpacingY
        let destOrigin = (pix1.originX, pix1.originY, pix1.originZ)
        let senderOrigin = (pix2.originX, pix2.originY, pix2.originZ)
        if destSpacingX == 0 || destSpacingY == 0 || senderSpacingX == 0 || senderSpacingY == 0 {
            return .zero
        }
        let destWidth = pix1.pwidth, destHeight = pix1.pheight
        var destOrientation = [Double](repeating: 0, count: 9), senderOrientation = [Double](repeating: 0, count: 9)
        pix1.orientationDouble(&destOrientation)
        pix2.orientationDouble(&senderOrientation)
        return destOrientation.withUnsafeBufferPointer { d in
            senderOrientation.withUnsafeBufferPointer { s in
                let destination = ImagePlaneCoordinates.Plane(originX: destOrigin.0, originY: destOrigin.1, originZ: destOrigin.2,
                                                              spacingX: destSpacingX, spacingY: destSpacingY,
                                                              width: destWidth, height: destHeight, orientation: d.baseAddress!)
                let sender = ImagePlaneCoordinates.Plane(originX: senderOrigin.0, originY: senderOrigin.1, originZ: senderOrigin.2,
                                                         spacingX: senderSpacingX, spacingY: senderSpacingY,
                                                         width: pix2.pwidth, height: pix2.pheight, orientation: s.baseAddress!)
                return ImagePlaneCoordinates.originDelta(destination: destination, sender: sender, senderRatio: pix2.pixelRatio)
            }
        }
    }

    /// The image's origin projected on its own row and column cosines.
    @objc(originCorrectedAccordingToOrientation:)
    public static dynamic func originCorrected(accordingToOrientation pix1: DCMPix!) -> NSPoint {
        guard let pix1 else { return .zero }
        var o = [Double](repeating: 0, count: 9)
        pix1.orientationDouble(&o)
        let origin = (pix1.originX, pix1.originY, pix1.originZ)
        return o.withUnsafeBufferPointer {
            ImagePlaneCoordinates.correctedOrigin(originX: origin.0, originY: origin.1, originZ: origin.2, orientation: $0.baseAddress!)
        }
    }

    /// The image's extent in its own plane: its origin and its size in mm
    /// (in pixels when it has no pixel size).
    @objc(rectCoordinates)
    public dynamic func rectCoordinates() -> NSRect {
        if pixelSpacingX != 0 && pixelSpacingY != 0 {
            return NSRect(x: originX, y: originY, width: pixelSpacingX * Double(pwidth), height: pixelSpacingY * Double(pheight))
        }
        return NSRect(x: originX, y: originY, width: Double(pwidth), height: Double(pheight))
    }

    /// `pt` turned by `a` radians around `c`.
    @objc(rotatePoint:aroundPoint:angle:)
    public static dynamic func rotatePoint(_ pt: NSPoint, aroundPoint c: NSPoint, angle a: Float) -> NSPoint {
        ImagePlaneCoordinates.rotate(pt, around: c, angle: a)
    }

    // MARK: - Rendering

    /// The bounds of this image scaled and turned by `r` degrees.
    @objc(usefulRectWithRotation:scale:xFlipped:yFlipped:)
    public dynamic func usefulRect(withRotation r: Float, scale: Float, xFlipped xF: Bool, yFlipped yF: Bool) -> NSRect {
        ImagePlaneCoordinates.usefulRect(width: pwidth, height: pheight, scale: scale, pixelRatio: horos_pixelRatio, rotation: r)
    }

    /// The image a fusion is merged from: -mergeWithDCMPix:offset: draws
    /// nothing of what lies 1024 below the series' minimum, so that is what
    /// the corners and the outside of the shutter get here, whatever the
    /// polarity the image is shown in.
    @objc(renderWithRotation:scale:xFlipped:yFlipped:)
    public dynamic func render(withRotation r: Float, scale: Float, xFlipped xF: Bool, yFlipped yF: Bool) -> DCMPix! {
        rendered(rotation: r, scale: scale, xFlipped: xF, yFlipped: yF, backgroundOffset: -1024, inverted: false)
    }

    /// A new image of this one flipped, scaled and turned by `r` degrees, with
    /// its pixel size, orientation and origin; the corners a turn uncovers get
    /// the series' minimum plus `bgO`, and what its shutter hides (outside its
    /// rectangle, its circle and its polygon, as on the screen) 1024 below
    /// that minimum: what shows black. For an image shown inverted, whose
    /// values stay as stored, both are at the other end: the series' maximum
    /// less `bgO`, and 1024 above it. Nil for a colour image.
    @objc(renderWithRotation:scale:xFlipped:yFlipped:backgroundOffset:)
    public dynamic func render(withRotation r: Float, scale: Float, xFlipped xF: Bool, yFlipped yF: Bool, backgroundOffset bgO: Float) -> DCMPix! {
        rendered(rotation: r, scale: scale, xFlipped: xF, yFlipped: yF, backgroundOffset: bgO, inverted: displayInverted)
    }

    /// The same, black around, with the DICOM overlays shown drawn in the new
    /// image's samples: for a picture or an export of this one, when grey.
    final func renderedWithOverlays(rotation r: Float, scale: Float, xFlipped xF: Bool, yFlipped yF: Bool) -> DCMPix? {
        rendered(rotation: r, scale: scale, xFlipped: xF, yFlipped: yF, backgroundOffset: 0, inverted: displayInverted, overlays: true)
    }

    /// The greatest value of the series, and no less than this image's own:
    /// an image that is in no series knows no maximum of one.
    private var greatestValue: Float {
        max(maxValueOfSeries, fullwl + fullww / 2)
    }

    /// The rendering of both: `inverted` says at which end of the series'
    /// values black lies, `overlays` whether the DICOM overlays are drawn; when
    /// they are not, the new image has them beside its samples, as this one.
    private func rendered(rotation r: Float, scale: Float, xFlipped xF: Bool, yFlipped yF: Bool, backgroundOffset bgO: Float,
                          inverted: Bool, overlays: Bool = false) -> DCMPix? {
        if isRGB { return nil }
        let dstRect = usefulRect(withRotation: r, scale: scale, xFlipped: xF, yFlipped: yF)
        let newW = ImagePlaneCoordinates.cInt(Double(dstRect.size.width))
        let newH = ImagePlaneCoordinates.cInt(Double(dstRect.size.height))

        var source = UnsafeMutableRawPointer(overlays ? imageWithOverlays() : computefImage())
        var owned = source != nil && source != UnsafeMutableRawPointer(fImage)
        let uncovered = ImageRendering.blackBackground(inverted: inverted, minimum: minValueOfSeries,
                                                       maximum: greatestValue, offset: bgO)
        if shutterEnabled && shutterRect.size.width > 0 && shutterRect.size.height > 0 {
            let hidden = ImageRendering.blackBackground(inverted: inverted, minimum: minValueOfSeries,
                                                        maximum: greatestValue, offset: -1024)
            // Stored as it is: the property's setter is the user's new rectangle, which discards the polygon.
            horos_shutterRect = ImageRendering.shutterRect(horos_shutterRect, width: pwidth, height: pheight)
            // The circle and the polygon hide what they hide on the screen.
            let shape = ShutterMask.shapeMask(width: pwidth, height: pheight, circleCentre: horos_shutterCircular,
                                              circleRadius: horos_shutterCircular_radius,
                                              polygon: shutterPolygonal.map { UnsafePointer($0) }, polygonCount: horos_shutterPolygonalSize)
            if let image = source,
               let masked = ImageRendering.shuttered(image.assumingMemoryBound(to: Float.self), width: pwidth, height: pheight,
                                                     rect: shutterRect, fill: hidden.value + hidden.offset, shape: shape) {
                if owned { free(image) }
                source = UnsafeMutableRawPointer(masked)
                owned = true
            }
        }
        let height = Double(Float(pheight) * scale) * horos_pixelRatio
        guard let data = ImageRendering.rotatedImage(source, ownsSource: owned, width: pwidth, height: pheight,
                                                     xFlipped: xF, yFlipped: yF,
                                                     scaledWidth: ImagePlaneCoordinates.cUnsignedLong(Double(Float(pwidth) * scale)),
                                                     scaledHeight: ImagePlaneCoordinates.cUnsignedLong(height),
                                                     rotation: r, outputWidth: newW, outputHeight: newH,
                                                     background: uncovered.value, backgroundOffset: uncovered.offset) else { return nil }
        return rendering(data, bounds: dstRect, rotation: r, scale: scale, xFlipped: xF, yFlipped: yF, overlays: overlays ? nil : overlayLayer)
    }

    /// A colour image flipped and turned by `r` degrees at its own scale, with
    /// square pixels, as `renderedWithOverlays` makes a grey one: its 8-bit
    /// picture, which has its window, tables and shutter in it, with the DICOM
    /// overlays shown, and black in the corners the turn uncovers. For a
    /// picture or an export of this one; a merge takes grey images only.
    final func renderedPicture(rotation r: Float, xFlipped xF: Bool, yFlipped yF: Bool) -> DCMPix? {
        guard isRGB, let picture = baseAddr, let source = malloc(pwidth * pheight * 4) else { return nil }
        defer { free(source) }
        memcpy(source, picture, pwidth * pheight * 4)
        shownOverlay?.paint(source.assumingMemoryBound(to: UInt8.self), samplesPerPixel: 4)
        let bounds = usefulRect(withRotation: r, scale: 1, xFlipped: xF, yFlipped: yF)
        guard let data = ImageRendering.rotatedPicture(
            source, width: pwidth, height: pheight, xFlipped: xF, yFlipped: yF,
            scaledWidth: ImagePlaneCoordinates.cUnsignedLong(Double(pwidth)),
            scaledHeight: ImagePlaneCoordinates.cUnsignedLong(Double(pheight) * horos_pixelRatio), rotation: r,
            outputWidth: ImagePlaneCoordinates.cInt(Double(bounds.size.width)),
            outputHeight: ImagePlaneCoordinates.cInt(Double(bounds.size.height))) else { return nil }
        let newPix = rendering(data, bounds: bounds, rotation: r, scale: 1, xFlipped: xF, yFlipped: yF)
        newPix?.setFixed8bitsWLWW(true)
        newPix?.shutterEnabled = false
        return newPix
    }

    /// A copy of this image that holds `data`, its pixels flipped, scaled and
    /// turned by `r` degrees into `dstRect`, with their size, spacing,
    /// orientation and origin, and `overlays`, those of this image, turned with them.
    private func rendering(_ data: UnsafeMutableRawPointer, bounds dstRect: NSRect, rotation r: Float, scale: Float,
                           xFlipped xF: Bool, yFlipped yF: Bool, overlays: OverlayLayer? = nil) -> DCMPix? {
        var rot = r * ImagePlaneCoordinates.degreesToRadians
        let scaled = ImagePlaneCoordinates.scaledSize(width: pwidth, height: pheight, scale: scale, pixelRatio: horos_pixelRatio)
        let newW = ImagePlaneCoordinates.cInt(Double(dstRect.size.width))
        let newH = ImagePlaneCoordinates.cInt(Double(dstRect.size.height))
        if xF { rot = Float(Double(rot) * -1.0) }
        if yF { rot = Float(Double(rot) * -1.0) }

        guard let newPix = copy() as? DCMPix else { free(data); return nil }
        newPix.freefImage(whenDone: false)
        newPix.fImage = data.assumingMemoryBound(to: Float.self)
        newPix.freefImage(whenDone: true)
        newPix.pheight = Int(newH)
        newPix.pwidth = Int(newW)
        newPix.pixelSpacingX = horos_pixelSpacingX / Double(scale)
        newPix.pixelSpacingY = horos_pixelSpacingX / Double(scale)

        // New orientation
        var v = [Float](repeating: 0, count: 9)
        newPix.orientationCorrected(&v, rotation: r, xFlipped: xF, yFlipped: yF)
        newPix.setOrientation(&v)

        // New origin: the centre of the first pixel of the turned image.
        let a = ImagePlaneCoordinates.sourceIndexOfFirstRenderedPixel(
            bounds: dstRect, outputWidth: newW, outputHeight: newH, width: pwidth, height: pheight,
            scaledWidth: scaled.width, scaledHeight: scaled.height, angle: rot, xFlipped: xF, yFlipped: yF)
        var o = [Float](repeating: 0, count: 3)
        // The inverse transform gives an index relative to the first centre.
        let inset: Float = originIsFirstPixelCentre ? 0 : 0.5
        convertX(Float(a.x) + inset, pixY: Float(a.y) + inset, toDICOMCoords: &o, pixelCenter: false)
        newPix.setOrigin(&o)
        newPix.originIsFirstPixelCentre = true

        if let overlays, overlays.width == pwidth, overlays.height == pheight {
            newPix.overlayLayer = OverlayLayer(placing: [(overlays, ImagePlaneCoordinates.renderingTransform(
                width: pwidth, height: pheight, scaledWidth: scaled.width, scaledHeight: scaled.height, angle: rot,
                xFlipped: xF, yFlipped: yF, outputWidth: newW, outputHeight: newH))], width: Int(newW), height: Int(newH))
        }
        return newPix
    }

    @objc(renderInRectSize:atPosition:rotation:scale:xFlipped:yFlipped:)
    public dynamic func render(inRectSize rectSize: NSSize, atPosition oo: NSPoint, rotation r: Float, scale: Float,
                               xFlipped xF: Bool, yFlipped yF: Bool) -> DCMPix! {
        render(inRectSize: rectSize, atPosition: oo, rotation: r, scale: scale, xFlipped: xF, yFlipped: yF, smartCrop: true)
    }

    /// This image rendered turned and scaled into a view of `rectSize` panned
    /// by `oo`; with `smartCrop`, cut to what of it the view shows.
    @objc(renderInRectSize:atPosition:rotation:scale:xFlipped:yFlipped:smartCrop:)
    public dynamic func render(inRectSize rectSize: NSSize, atPosition oo: NSPoint, rotation r: Float, scale: Float,
                               xFlipped xF: Bool, yFlipped yF: Bool, smartCrop: Bool) -> DCMPix! {
        if isRGB { return nil }
        return cut(render(withRotation: r, scale: scale, xFlipped: xF, yFlipped: yF, backgroundOffset: 0),
                   toRectSize: rectSize, atPosition: oo, rotation: r, xFlipped: xF, yFlipped: yF, smartCrop: smartCrop)
    }

    /// The same, with the DICOM overlays shown drawn in the new image's samples.
    final func renderedWithOverlays(inRectSize rectSize: NSSize, atPosition oo: NSPoint, rotation r: Float, scale: Float,
                                    xFlipped xF: Bool, yFlipped yF: Bool, smartCrop: Bool) -> DCMPix? {
        cut(renderedWithOverlays(rotation: r, scale: scale, xFlipped: xF, yFlipped: yF),
            toRectSize: rectSize, atPosition: oo, rotation: r, xFlipped: xF, yFlipped: yF, smartCrop: smartCrop)
    }

    /// `newPix`, a rendering of this image, as a view of `rectSize` shows it.
    private func cut(_ newPix: DCMPix?, toRectSize rectSize: NSSize, atPosition oo: NSPoint, rotation r: Float,
                     xFlipped xF: Bool, yFlipped yF: Bool, smartCrop: Bool) -> DCMPix? {
        guard let newPix else { return nil }
        let src = vImage_Buffer(data: UnsafeMutableRawPointer(newPix.fImage), height: vImagePixelCount(bitPattern: newPix.pheight),
                                width: vImagePixelCount(bitPattern: newPix.pwidth), rowBytes: newPix.pwidth * 4)
        var size = rectSize
        let position = ViewTransform.imageCentre(pan: oo, angle: r * ImagePlaneCoordinates.degreesToRadians, xFlipped: xF, yFlipped: yF)

        // zero coordinate is in the center of the view
        var cov = NSPoint(x: ImagePlaneCoordinates.wholePixels(size.width / 2 + position.x - Double(newPix.pwidth / 2)),
                          y: ImagePlaneCoordinates.wholePixels(size.height / 2 - position.y - Double(newPix.pheight / 2)))
        if smartCrop {    // remove the black part of the image
            let usefulRect = NSRect(origin: cov, size: NSSize(width: Double(newPix.pwidth), height: Double(newPix.pheight)))
            let smartRect = NSIntersectionRect(NSRect(origin: .zero, size: size), usefulRect)
            size.height = smartRect.size.height
            size.width = smartRect.size.width
            cov.x -= smartRect.origin.x
            cov.y -= smartRect.origin.y
        }
        cov.x = Double(ImagePlaneCoordinates.cInt(Double(cov.x)))
        cov.y = Double(ImagePlaneCoordinates.cInt(Double(cov.y)))

        var dst = vImage_Buffer()
        dst.height = ImagePlaneCoordinates.cUnsignedLong(Double(size.height).rounded(.toNearestOrAwayFromZero))
        dst.width = ImagePlaneCoordinates.cUnsignedLong(Double(size.width).rounded(.toNearestOrAwayFromZero))
        dst.rowBytes = Int(dst.width) * 4
        dst.data = malloc(Int(dst.height) * dst.rowBytes)
        guard dst.data != nil else { return nil }
        var source = src
        // Where the view shows nothing of the image: black, as outside the shutter.
        let beside = ImageRendering.blackBackground(inverted: displayInverted, minimum: minValueOfSeries,
                                                    maximum: greatestValue, offset: -1024)
        drawImage(&source, inImage: &dst, offset: cov, background: beside.value + beside.offset)

        guard let rPix = newPix.copy() as? DCMPix else { free(dst.data); return nil }
        rPix.freefImage(whenDone: false)
        rPix.fImage = dst.data.assumingMemoryBound(to: Float.self)
        rPix.freefImage(whenDone: true)
        rPix.pheight = Int(bitPattern: dst.height)
        rPix.pwidth = Int(bitPattern: dst.width)

        // New origin
        var o = [Float](repeating: 0, count: 3)
        rPix.convertX(Float(-cov.x), pixY: Float(-cov.y), toDICOMCoords: &o, pixelCenter: false)
        rPix.setOrigin(&o)
        if let overlays = newPix.overlayLayer {
            rPix.overlayLayer = OverlayLayer(placing: [(overlays, CGAffineTransform(translationX: cov.x, y: cov.y))],
                                             width: rPix.pwidth, height: rPix.pheight)
        }
        return rPix
    }

    /// renderInRectSize:... as an image, in the rendered image's own window.
    @objc(renderNSImageInRectSize:atPosition:rotation:scale:xFlipped:yFlipped:)
    public dynamic func renderNSImage(inRectSize rectSize: NSSize, atPosition oo: NSPoint, rotation r: Float, scale: Float,
                                      xFlipped xF: Bool, yFlipped yF: Bool) -> NSImage! {
        if isRGB { return nil }
        let newPix = renderedWithOverlays(inRectSize: rectSize, atPosition: oo, rotation: r, scale: scale, xFlipped: xF, yFlipped: yF, smartCrop: true)
        newPix?.changeWLWW(newPix?.wl ?? 0, newPix?.ww ?? 0)
        return newPix?.image()
    }

    /// This image and `o` in one, `o` centred on this one and moved by `oo`
    /// pixels, drawn over it but for its background, what lies 124 or more
    /// below the minimum of its own series. The image has this one's values
    /// and window; those of `o` are brought to them when its window is
    /// another. It has the DICOM overlays of both, each at its place. Nil when
    /// either is colour or `o` is nil.
    @objc(mergeWithDCMPix:offset:)
    public dynamic func merge(with o: DCMPix!, offset oo: NSPoint) -> DCMPix! {
        guard let o else { return nil }
        if o.isRGB { return nil }
        if isRGB { return nil }
        return merged(with: o, offset: oo)
    }

    /// Leaves this rendering with nothing that a merge over an image draws. For
    /// a fused series whose layer is not drawn: its view is still there, on the
    /// last slice it had, of another place. The image merged with it comes out
    /// alone, in the size and the window it has with the layer.
    final func empty() {
        guard let pixels = fImage else { return }
        pixels.update(repeating: minValueOfSeries - 1024, count: pwidth * pheight)
        overlayLayer = nil
    }

    /// A colour image of `area`, whole pixels of this one or beside it, at its
    /// place: `bgra`, the picture a view drew of it, rows from the top. Its
    /// window, tables and shutter are in the colours, so none applies to them.
    final func picture(ofBGRA bgra: Data, area: NSRect) -> DCMPix? {
        let width = Int(area.width), height = Int(area.height), count = width * height
        guard count > 0, bgra.count == count * 4, let pixels = malloc(count * 4) else { return nil }
        bgra.withUnsafeBytes { bytes in
            var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes.baseAddress), height: vImagePixelCount(height),
                                       width: vImagePixelCount(width), rowBytes: width * 4)
            var argb = vImage_Buffer(data: pixels, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
            _ = vImagePermuteChannels_ARGB8888(&source, &argb, [3, 2, 1, 0], vImage_Flags(0))
        }
        ColourChannels.fillAlpha(pixels.assumingMemoryBound(to: UInt8.self), count: count)
        guard let newPix = copy() as? DCMPix else { free(pixels); return nil }
        newPix.freefImage(whenDone: false)
        newPix.fImage = pixels.assumingMemoryBound(to: Float.self)
        newPix.freefImage(whenDone: true)
        newPix.pheight = height
        newPix.pwidth = width
        newPix.isRGB = true
        newPix.setFixed8bitsWLWW(true)
        newPix.shutterEnabled = false

        // New origin
        var origin = [Float](repeating: 0, count: 3)
        newPix.convertX(Float(area.origin.x), pixY: Float(area.origin.y), toDICOMCoords: &origin, pixelCenter: false)
        newPix.setOrigin(&origin)
        return newPix
    }

    private func merged(with o: DCMPix, offset oo: NSPoint) -> DCMPix? {
        let ox = Double(ImagePlaneCoordinates.cInt(Double(oo.x)))
        let oy = Double(ImagePlaneCoordinates.cInt(Double(oo.y)))
        let dstRect = NSRect(x: 0, y: 0, width: Double(pwidth), height: Double(pheight))
        let center = NSPoint(x: Double(pwidth / 2 - o.pwidth / 2), y: Double(pheight / 2 - o.pheight / 2))
        let srcRect = NSRect(x: ox + center.x, y: oy + center.y, width: Double(o.pwidth), height: Double(o.pheight))
        let unionRect = NSUnionRect(dstRect, srcRect)

        var dst = vImage_Buffer()
        dst.height = ImagePlaneCoordinates.cUnsignedLong(Double(unionRect.size.height))
        dst.width = ImagePlaneCoordinates.cUnsignedLong(Double(unionRect.size.width))
        dst.rowBytes = Int(dst.width) * 4
        dst.data = malloc(Int(dst.height) * dst.rowBytes)
        guard dst.data != nil else { return nil }

        // Draw first image
        var src = vImage_Buffer(data: UnsafeMutableRawPointer(fImage), height: vImagePixelCount(bitPattern: pheight),
                                width: vImagePixelCount(bitPattern: pwidth), rowBytes: pwidth * 4)
        drawImage(&src, inImage: &dst, offset: NSPoint(x: -unionRect.origin.x, y: -unionRect.origin.y),
                  background: minValueOfSeries - 1024, transparency: false)

        // The second one over it, each value at the shade it has in its own window.
        src = vImage_Buffer(data: UnsafeMutableRawPointer(o.fImage), height: vImagePixelCount(bitPattern: o.pheight),
                            width: vImagePixelCount(bitPattern: o.pwidth), rowBytes: o.pwidth * 4)
        let place = NSPoint(x: ox + center.x - unionRect.origin.x, y: oy + center.y - unionRect.origin.y)
        ImageRendering.draw(src, into: dst, offset: place,
                            background: o.minValueOfSeries - 1024, transparency: true,
                            conversion: ImageRendering.WindowConversion(fromLevel: o.wl, width: o.ww, toLevel: wl, width: ww))

        // Create final DCMPix
        guard let newPix = copy() as? DCMPix else { free(dst.data); return nil }
        newPix.freefImage(whenDone: false)
        newPix.fImage = dst.data.assumingMemoryBound(to: Float.self)
        newPix.freefImage(whenDone: true)
        newPix.pheight = Int(bitPattern: dst.height)
        newPix.pwidth = Int(bitPattern: dst.width)

        // New origin
        var origin = [Float](repeating: 0, count: 3)
        newPix.convertX(Float(unionRect.origin.x), pixY: Float(unionRect.origin.y), toDICOMCoords: &origin, pixelCenter: false)
        newPix.setOrigin(&origin)

        newPix.overlayLayer = OverlayLayer(placing: [
            (overlayLayer, CGAffineTransform(translationX: -unionRect.origin.x, y: -unionRect.origin.y)),
            (o.overlayLayer, CGAffineTransform(translationX: place.x, y: place.y))], width: newPix.pwidth, height: newPix.pheight)
        return newPix
    }

    /// Copies `src` into `dst` at `oo`, over `b` (opaque) or over what is there
    /// where `src` is more than 900 above `b` (transparent).
    @objc(drawImage:inImage:offset:background:transparency:)
    public dynamic func drawImage(_ src: UnsafeMutablePointer<vImage_Buffer>!, inImage dst: UnsafeMutablePointer<vImage_Buffer>!,
                                  offset oo: NSPoint, background b: Float, transparency t: Bool) {
        ImageRendering.draw(src.pointee, into: dst.pointee, offset: oo, background: b, transparency: t)
    }

    @objc(drawImage:inImage:offset:background:)
    public dynamic func drawImage(_ src: UnsafeMutablePointer<vImage_Buffer>!, inImage dst: UnsafeMutablePointer<vImage_Buffer>!,
                                  offset oo: NSPoint, background b: Float) {
        drawImage(src, inImage: dst, offset: oo, background: b, transparency: false)
    }
}
