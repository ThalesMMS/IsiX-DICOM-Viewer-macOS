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
import CoreGraphics
import Foundation

/// The float images DCMPix renders turned, scaled and flipped, merges and
/// copies into one another (-renderWithRotation:..., -mergeWithDCMPix:offset:,
/// -drawImage:inImage:offset:background:transparency:): the buffer work, with
/// vImage as the Objective-C did it.
public enum ImageRendering {
    /// Copies `source` into `destination` with its first pixel at `offset`
    /// (truncated to whole pixels), clipped to the destination. Opaque, the
    /// destination is first filled with `background`; transparent, only the
    /// source pixels more than 900 above the background are copied, each by
    /// `conversion` when there is one: what is background is told by the
    /// source's own values.
    public static func draw(_ source: vImage_Buffer, into destination: vImage_Buffer, offset: CGPoint, background: Float, transparency: Bool,
                            conversion: WindowConversion? = nil) {
        let dstData = destination.data.assumingMemoryBound(to: Float.self)
        let srcData = source.data.assumingMemoryBound(to: Float.self)
        if !transparency {
            var i = Int32(truncatingIfNeeded: destination.height * destination.width)
            var f = dstData
            while i > 0 {
                i -= 1
                f.pointee = background
                f += 1
            }
        }
        let ox = ImagePlaneCoordinates.cInt(Double(offset.x))
        let oy = ImagePlaneCoordinates.cInt(Double(offset.y))
        let dstRect = NSRect(x: 0, y: 0, width: Double(destination.width), height: Double(destination.height))
        let srcRect = NSRect(x: Double(ox), y: Double(oy), width: Double(source.width), height: Double(source.height))
        let union = NSIntersectionRect(dstRect, srcRect)
        let y1 = Int(ImagePlaneCoordinates.cInt(Double(union.origin.y)))
        let y2 = Int(ImagePlaneCoordinates.cInt(Double(union.origin.y + union.size.height)))
        let x1 = Int(ImagePlaneCoordinates.cInt(Double(union.origin.x)))
        let x2 = Int(ImagePlaneCoordinates.cInt(Double(union.origin.x + union.size.width)))
        let dstWidth = Int(destination.width), srcWidth = Int(source.width)
        let left = Int(ox), top = Int(oy)
        if !transparency {
            let lineBytes = (x2 - x1) * MemoryLayout<Float>.size
            var y = y1
            while y < y2 {
                memcpy(dstData + (y * dstWidth + x1), srcData + ((y - top) * srcWidth + (x1 - left)), lineBytes)
                y += 1
            }
        } else {
            var y = y1
            while y < y2 {
                var x = x1
                while x < x2 {
                    let s = srcData[(y - top) * srcWidth + (x - left)]
                    if ImagePlaneCoordinates.cInt(s - background) > 900 {
                        dstData[y * dstWidth + x] = conversion?.converted(s) ?? s
                    }
                    x += 1
                }
                y += 1
            }
        }
    }

    /// What gives a value seen through one window the value that has its shade
    /// in another.
    public struct WindowConversion: Sendable, Equatable {
        private let sourceLevel: Float, scale: Float, level: Float

        /// From the window `sourceLevel`/`sourceWidth` to `level`/`width`; nil
        /// when they are the same or one has no width: the values stay.
        public init?(fromLevel sourceLevel: Float, width sourceWidth: Float, toLevel level: Float, width: Float) {
            guard sourceWidth != 0, width != 0, sourceLevel != level || sourceWidth != width else { return nil }
            (self.sourceLevel, scale, self.level) = (sourceLevel, width / sourceWidth, level)
        }

        public func converted(_ value: Float) -> Float { (value - sourceLevel) * scale + level }
    }

    /// A shutter rectangle as the rendering uses it: each side rounded to a
    /// whole pixel (in single precision) and the rectangle kept in the image.
    public static func shutterRect(_ rect: CGRect, width: Int, height: Int) -> CGRect {
        var r = rect
        r.origin.y = Double(roundf(Float(r.origin.y)))
        r.origin.x = Double(roundf(Float(r.origin.x)))
        r.size.width = Double(roundf(Float(r.size.width)))
        r.size.height = Double(roundf(Float(r.size.height)))
        if r.origin.x < 0 { r.size.width += r.origin.x; r.origin.x = 0 }
        if r.origin.y < 0 { r.size.height += r.origin.y; r.origin.y = 0 }
        if r.origin.x + r.size.width > Double(width) { r.size.width = Double(width) - r.origin.x }
        if r.origin.y + r.size.height > Double(height) { r.size.height = Double(height) - r.origin.y }
        return r
    }

    /// What shows black beside an image, where a rendering has nothing of it
    /// to show (outside its shutter, in the corners a turn uncovers): the
    /// least value of its series and `offset`, zero or negative, further
    /// down. An image shown inverted keeps its values as stored and shows the
    /// greatest black: for it, the greatest value of the series and as far
    /// up. Only the end that counts is asked for.
    public static func blackBackground(inverted: Bool, minimum: @autoclosure () -> Float, maximum: @autoclosure () -> Float,
                                       offset: Float) -> (value: Float, offset: Float) {
        inverted ? (maximum(), -offset) : (minimum(), offset)
    }

    /// A copy of `image` that keeps only `rect` (a rectangle from
    /// `shutterRect`) and fills the rest with `fill`; nil when it cannot be
    /// allocated. With `shape` (ShutterMask.shapeMask, one byte a pixel), what
    /// the shutter's circle and polygon hide inside the rectangle is filled too.
    public static func shuttered(_ image: UnsafePointer<Float>, width: Int, height: Int, rect: CGRect, fill: Float,
                                 shape: [UInt8]? = nil) -> UnsafeMutablePointer<Float>? {
        guard let copy = malloc(width * height * MemoryLayout<Float>.size)?.assumingMemoryBound(to: Float.self) else { return nil }
        var i = width * height
        var d = copy
        while i > 0 {
            i -= 1
            d.pointee = fill
            d += 1
        }
        let first = ImagePlaneCoordinates.cLong(Double(rect.origin.x).addingProduct(Double(rect.origin.y), Double(width)))
        var s = image + first
        d = copy + first
        let rowBytes = Int(ImagePlaneCoordinates.cUnsignedLong(Double(rect.size.width) * 4))
        var rows = ImagePlaneCoordinates.cLong(Double(rect.size.height))
        while rows > 0 {
            rows -= 1
            memcpy(d, s, rowBytes)
            d += width
            s += width
        }
        if let shape, shape.count == width * height {
            for index in 0..<shape.count where shape[index] == 0 {
                copy[index] = fill
            }
        }
        return copy
    }

    /// An image flipped, then scaled to `scaledWidth` by `scaledHeight` and
    /// turned by `rotation` degrees (the turn reversed by each flip) into
    /// `outputWidth` by `outputHeight`, with vImage's high-quality resampling.
    /// A turn of a whole number of quarter turns into an output of the scaled
    /// image's size, turned, moves the samples without resampling them: an
    /// exported 16-bit image turned as the view shows it keeps the values of
    /// the source, where resampling at the same angle shifted and rang them
    /// (a block of 1s came back near 0.89). Any other whole number of quarter
    /// turns fills what the image does not cover with `background`; any
    /// other turn, with `background` plus `backgroundOffset`. `source` is freed when `ownsSource`; the result is
    /// allocated, or nil when an allocation failed.
    public static func rotatedImage(_ source: UnsafeMutableRawPointer?, ownsSource: Bool, width: Int, height: Int,
                                    xFlipped: Bool, yFlipped: Bool, scaledWidth: UInt, scaledHeight: UInt,
                                    rotation: Float, outputWidth: Int32, outputHeight: Int32,
                                    background: Float, backgroundOffset: Float) -> UnsafeMutableRawPointer? {
        rotated(source, ownsSource: ownsSource, width: width, height: height, xFlipped: xFlipped, yFlipped: yFlipped,
                scaledWidth: scaledWidth, scaledHeight: scaledHeight, rotation: rotation, outputWidth: outputWidth,
                outputHeight: outputHeight, with: .values(background: background, backgroundOffset: backgroundOffset))
    }

    /// The same of a colour picture, ARGB bytes: opaque black where the turned
    /// picture does not reach. The source stays the caller's.
    public static func rotatedPicture(_ source: UnsafeMutableRawPointer, width: Int, height: Int, xFlipped: Bool, yFlipped: Bool,
                                      scaledWidth: UInt, scaledHeight: UInt, rotation: Float,
                                      outputWidth: Int32, outputHeight: Int32) -> UnsafeMutableRawPointer? {
        rotated(source, ownsSource: false, width: width, height: height, xFlipped: xFlipped, yFlipped: yFlipped,
                scaledWidth: scaledWidth, scaledHeight: scaledHeight, rotation: rotation, outputWidth: outputWidth,
                outputHeight: outputHeight, with: .colours)
    }

    /// What moves and resamples the pixels of an image, four bytes each: grey
    /// values or ARGB bytes.
    private struct PixelOperations {
        typealias Step = (UnsafePointer<vImage_Buffer>, UnsafePointer<vImage_Buffer>) -> Void
        let mirror: Step, flip: Step, scale: Step
        /// By a vImageRotate90 constant; whether it could.
        let quarterTurn: (UnsafePointer<vImage_Buffer>, UnsafePointer<vImage_Buffer>, UInt8) -> Bool
        /// By an angle in radians, a whole number of quarter turns or not.
        let turn: (UnsafePointer<vImage_Buffer>, UnsafePointer<vImage_Buffer>, Float, Bool) -> Void

        static func values(background: Float, backgroundOffset: Float) -> PixelOperations {
            PixelOperations(
                mirror: { vImageHorizontalReflect_PlanarF($0, $1, 0) },
                flip: { vImageVerticalReflect_PlanarF($0, $1, 0) },
                scale: { vImageScale_PlanarF($0, $1, nil, vImage_Flags(kvImageHighQualityResampling)) },
                quarterTurn: { vImageRotate90_PlanarF($0, $1, $2, background, vImage_Flags(kvImageNoFlags)) == kvImageNoError },
                turn: { source, destination, angle, wholeQuarters in
                    if wholeQuarters {
                        vImageRotate_PlanarF(source, destination, nil, angle, background, vImage_Flags(kvImageHighQualityResampling))
                    } else {
                        vImageRotate_PlanarF(source, destination, nil, angle, background + backgroundOffset,
                                             vImage_Flags(kvImageHighQualityResampling + kvImageBackgroundColorFill))
                    }
                })
        }

        static var colours: PixelOperations {
            let black: [UInt8] = [255, 0, 0, 0]
            return PixelOperations(
                mirror: { vImageHorizontalReflect_ARGB8888($0, $1, 0) },
                flip: { vImageVerticalReflect_ARGB8888($0, $1, 0) },
                scale: { vImageScale_ARGB8888($0, $1, nil, vImage_Flags(kvImageHighQualityResampling)) },
                quarterTurn: { vImageRotate90_ARGB8888($0, $1, $2, black, vImage_Flags(kvImageNoFlags)) == kvImageNoError },
                turn: { source, destination, angle, _ in
                    vImageRotate_ARGB8888(source, destination, nil, angle, black,
                                          vImage_Flags(kvImageHighQualityResampling + kvImageBackgroundColorFill))
                })
        }
    }

    private static func rotated(_ source: UnsafeMutableRawPointer?, ownsSource: Bool, width: Int, height: Int,
                                xFlipped: Bool, yFlipped: Bool, scaledWidth: UInt, scaledHeight: UInt,
                                rotation: Float, outputWidth: Int32, outputHeight: Int32,
                                with pixels: PixelOperations) -> UnsafeMutableRawPointer? {
        var rot = rotation * ImagePlaneCoordinates.degreesToRadians
        // The turn after the flips, in degrees, as `rot` is reversed by each.
        var turn = rotation
        var src = vImage_Buffer(data: source, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
        var owned = ownsSource
        var dst = vImage_Buffer()

        // Flipping X-Y
        for (flip, horizontal) in [(xFlipped, true), (yFlipped, false)] where flip {
            dst = src
            dst.data = malloc(Int(dst.height) * dst.rowBytes)
            if dst.data != nil && src.data != nil {
                if horizontal {
                    pixels.mirror(&src, &dst)
                } else {
                    pixels.flip(&src, &dst)
                }
            }
            if owned { free(src.data) }
            if dst.data == nil { return nil }
            src = dst
            owned = true
            rot = Float(Double(rot) * -1.0)
            turn = -turn
        }

        // Scaling
        dst.height = scaledHeight
        dst.width = scaledWidth
        dst.rowBytes = Int(dst.width) * 4
        dst.data = malloc(Int(dst.height) * dst.rowBytes)
        if dst.data != nil && src.data != nil {
            if src.width == dst.width && src.height == dst.height {
                // Its own size: the pixels as they are. The resampling gives
                // them back only for some alignments of the buffers.
                vImageCopyBuffer(&src, &dst, 4, vImage_Flags(kvImageNoFlags))
            } else {
                pixels.scale(&src, &dst)
            }
        }

        // Rotation
        if owned { free(src.data) }
        if dst.data == nil { return nil }
        src = dst

        dst.height = vImagePixelCount(bitPattern: Int(outputHeight))
        dst.width = vImagePixelCount(bitPattern: Int(outputWidth))
        dst.rowBytes = Int(outputWidth) * 4
        dst.data = malloc(Int(dst.height) * dst.rowBytes)
        if dst.data != nil && src.data != nil {
            if let quarter = exactQuarterTurn(turn, from: src, into: dst),
               pixels.quarterTurn(&src, &dst, quarter) {
                // The samples moved as they are.
            } else {
                pixels.turn(&src, &dst, -rot, isWholeQuarterTurns(rotation))
            }
        }
        free(src.data)
        return dst.data
    }

    /// Whether a turn of `degrees` is a whole number of quarter turns. The
    /// angle is compared as it is: truncated to an integer first, 90.5° and
    /// 0.7° passed for 90° and 0°, and the corners they uncover were left
    /// without the background offset that every other turn gives its own (a
    /// fused image showed them, opaque, over the image beneath).
    static func isWholeQuarterTurns(_ degrees: Float) -> Bool {
        degrees.isFinite && abs(degrees) < 1_000_000 && degrees.truncatingRemainder(dividingBy: 90) == 0
    }

    /// The vImageRotate90 constant of a turn of `degrees` clockwise when it
    /// is a whole number of quarter turns and `destination` has the size of
    /// `source` so turned, or nil: another angle resamples, and another size
    /// is not filled by a turn alone.
    static func exactQuarterTurn(_ degrees: Float, from source: vImage_Buffer,
                                 into destination: vImage_Buffer) -> UInt8? {
        guard isWholeQuarterTurns(degrees) else { return nil }
        let quarters = ((Int(degrees / 90) % 4) + 4) % 4
        let sideways = quarters % 2 == 1
        guard destination.width == (sideways ? source.height : source.width),
              destination.height == (sideways ? source.width : source.height) else { return nil }
        let constants = [kRotate0DegreesClockwise, kRotate90DegreesClockwise, kRotate180DegreesClockwise,
                         kRotate270DegreesClockwise]
        return UInt8(constants[quarters])
    }
}
