/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Accelerate
import Cocoa
import IsiXROI

// A layer ROI: an image laid over the view (a scale, a ruler, a picture),
// drawn from its ARGB pixels (ROILayerPixels in IsiXROI) on the four corners
// it is dragged, rotated and resized by, and archived as PNG.
extension ROI {

    /// Forgets the layer's pixels: they are made again when it is drawn.
    public func forgetLayerPixels() {
        ctxArray?.removeAllObjects()
        textArray?.removeAllObjects()
    }

    /// Takes `image` as the layer, at its size in the image's pixels.
    func setLayerImageValue(_ image: NSImage?) {
        _layerImage = image
        _isLayerOpacityConstant = true
        _canColorizeLayer = false

        let imageSize = image?.size ?? .zero
        let imageWidth = Float(imageSize.width), imageHeight = Float(imageSize.height)
        var scaleFactorX: Float = 1.0, scaleFactorY: Float = 1.0
        if _pixelSpacingX != 0 && _pixelSpacingY != 0 {
            scaleFactorX = Float(Double(_layerPixelSpacingX) / _pixelSpacingX)
            scaleFactorY = Float(Double(_layerPixelSpacingY) / _pixelSpacingY)
        }
        let corners = [NSPoint(x: 0, y: 0),
                       NSPoint(x: CGFloat(imageWidth * scaleFactorX), y: 0),
                       NSPoint(x: CGFloat(imageWidth * scaleFactorX), y: CGFloat(imageHeight * scaleFactorY)),
                       NSPoint(x: 0, y: CGFloat(imageHeight * scaleFactorY))]
        _points.setArray(corners.map { MyPoint(point: $0) as Any })

        generateEncodedLayerImage()
        computeLayerPixels()
    }

    /// The bitmap of a layer's image, in samples ROILayerPixels reads: grey or
    /// RGB, integers of 8 or 16 bits, not multiplied by their alpha. Any other
    /// is converted to 8 bits. Integers of grey and RGB keep their colour space,
    /// so that a TIFF multiplied by its alpha gives what the PNG of the same
    /// picture gives; the others (CMYK, and floating point, which is often
    /// linear) become the sRGB colours they stand for.
    private static func layerBitmap(of image: NSImage?) -> NSBitmapImageRep? {
        guard let tiff = image?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        let format = bitmap.bitmapFormat, model = bitmap.colorSpace.colorSpaceModel
        let coloursAreRead = (model == .rgb || model == .gray) && !format.contains(.floatingPointSamples)
        if coloursAreRead, [8, 16].contains(bitmap.bitsPerSample), !bitmap.isPlanar, !format.contains(.alphaFirst),
           !bitmap.hasAlpha || format.contains(.alphaNonpremultiplied) { return bitmap }

        let colorSpace = coloursAreRead ? bitmap.colorSpace : NSColorSpace.sRGB
        let samples = colorSpace.colorSpaceModel == .gray ? 2 : 4
        guard let picture = bitmap.cgImage, let space = colorSpace.cgColorSpace,
              let converted = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: bitmap.pixelsWide, pixelsHigh: bitmap.pixelsHigh,
                                               bitsPerSample: 8, samplesPerPixel: samples, hasAlpha: true, isPlanar: false,
                                               colorSpaceName: samples == 2 ? .deviceWhite : .deviceRGB, bitmapFormat: .alphaNonpremultiplied,
                                               bytesPerRow: 0, bitsPerPixel: 8 * samples),
              var layout = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 8 * samples, colorSpace: space,
                                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)) else { return bitmap }
        var buffer = vImage_Buffer(data: converted.bitmapData, height: vImagePixelCount(converted.pixelsHigh),
                                   width: vImagePixelCount(converted.pixelsWide), rowBytes: converted.bytesPerRow)
        guard vImageBuffer_InitWithCGImage(&buffer, &layout, nil, picture, vImage_Flags(kvImageNoAllocate)) == kvImageNoError else { return bitmap }
        let result = converted.retagging(with: colorSpace) ?? converted
        result.size = bitmap.size  // its resolution, which the PNG keeps
        return result
    }

    /// The layer's ARGB pixels, kept in the texture buffer, from its image.
    public func computeLayerPixels() {
        guard let bitmap = Self.layerBitmap(of: _layerImage) else {
            // No image: no pixels, as an empty bitmap gave none.
            if let old = mask.buffer { free(old) }
            mask.buffer = nil
            textureBufferHasChanged()
            setLayerPixelsMarker(width: 0, height: 0, bytesPerRow: 0)
            return
        }
        let height = bitmap.pixelsHigh, width = bitmap.pixelsWide

        if let old = mask.buffer { free(old) }
        mask.buffer = nil
        textureBufferHasChanged()

        let bytesPerRow = width * 4
        if let samples = bitmap.bitmapData {
            mask.buffer = ROILayerPixels.argb(from: samples, width: width, height: height, bytesPerRow: bitmap.bytesPerRow,
                                              bitsPerPixel: bitmap.bitsPerPixel, samplesPerPixel: bitmap.samplesPerPixel, bitsPerSample: bitmap.bitsPerSample,
                                              bigEndian: bitmap.bitmapFormat.contains(.sixteenBitBigEndian),
                                              opacity: _opacity, constantOpacity: _isLayerOpacityConstant)
        }

        if _canColorizeLayer, let layerColor, let bytes = mask.buffer {
            ROILayerPixels.colorize(bytes, width: width, height: height, bytesPerRow: bytesPerRow,
                                    red: Double(layerColor.redComponent), green: Double(layerColor.greenComponent), blue: Double(layerColor.blueComponent),
                                    opacity: _opacity)
        }
        setLayerPixelsMarker(width: Int32(truncatingIfNeeded: width), height: Int32(truncatingIfNeeded: height),
                             bytesPerRow: Int32(truncatingIfNeeded: bytesPerRow))
    }

    /// The canvas draws the pixels; nothing is uploaded. The marker keeps
    /// them until something invalidates the layer.
    private func setLayerPixelsMarker(width: Int32, height: Int32, bytesPerRow: Int32) {
        layerPixelsWidth = width
        layerPixelsHeight = height
        layerPixelsRowBytes = bytesPerRow
        ctxArray?.removeAllObjects()
        textArray?.removeAllObjects()
        ctxArray?.add(NSNull())
        textArray?.add(NSNumber(value: 0))
    }

    /// The layer's image as PNG, as it is archived: compressed when large.
    @objc public func generateEncodedLayerImage() {
        guard let layerImage = _layerImage, let imageRep = Self.layerBitmap(of: layerImage) else {
            layerImageJPEG = nil
            return
        }
        let size = layerImage.size
        let factor: Float = size.height > 512 && size.width > 512 ? 0.3 : 1.0
        layerImageJPEG = imageRep.representation(using: .png, properties: [.compressionFactor: NSNumber(value: factor)]) as NSData?
    }

    /// Whether `point` is inside the quadrilateral of the four points.
    @objc(isPoint:inRectDefinedByPointA:pointB:pointC:pointD:)
    @discardableResult
    public func isPoint(_ point: NSPoint, inRectDefinedByPointA pointA: NSPoint, pointB: NSPoint, pointC: NSPoint, pointD: NSPoint) -> Bool {
        let path = NSBezierPath()
        path.move(to: pointA)
        path.line(to: pointB)
        path.line(to: pointC)
        path.line(to: pointD)
        path.close()
        return path.contains(point)
    }

    /// `point` turned by `alpha` degrees around `center`.
    @objc(rotatePoint:withAngle:aroundCenter:)
    @discardableResult
    public func rotatePoint(_ point: NSPoint, withAngle alpha: Float, aroundCenter center: NSPoint) -> NSPoint {
        let alphaRad = Double(alpha * ROI.deg2rad)
        let dx = Double(point.x - center.x), dy = Double(point.y - center.y)
        let x = Float((-(sin(alphaRad) * dy)).addingProduct(cos(alphaRad), dx))
        let y = Float((cos(alphaRad) * dy).addingProduct(sin(alphaRad), dx))
        return NSPoint(x: CGFloat(x) + center.x, y: CGFloat(y) + center.y)
    }
}
