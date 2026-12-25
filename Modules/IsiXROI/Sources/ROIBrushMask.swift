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
import CoreGraphics
import Foundation

/// The mask of a brush ROI: a byte per pixel, nonzero where it is painted,
/// over a rectangle of the image whose corners it keeps.
///
/// The bytes are allocated with malloc and freed with free, by the ROI that
/// holds the mask: a mask is a value that names them, not their owner. The
/// arithmetic is the one the Objective-C ROI always did, `int` and `float`
/// conversions included, so that a stroke paints the same pixels.
public struct ROIBrushMask {
    public var buffer: UnsafeMutablePointer<UInt8>?
    public var width: Int32 = 0
    public var height: Int32 = 0
    public var upLeftX: Int32 = 0
    public var upLeftY: Int32 = 0
    public var downRightX: Int32 = 0
    public var downRightY: Int32 = 0

    public init() {}

    /// A painted pixel this close to an edge is close enough: a mask is cut
    /// down only when more than this is empty on one side.
    static let cutoff: Int32 = 8

    /// Whether the pixel of the image `point` is in is painted: any pixel of
    /// the mask, its last column and row included. The size tells where the
    /// mask ends, as in `merge(with:)`.
    public func isPainted(at point: CGPoint) -> Bool {
        guard let buffer else { return false }
        let x = point.x.rounded(.down) - CGFloat(upLeftX), y = point.y.rounded(.down) - CGFloat(upLeftY)
        guard x >= 0, y >= 0, x < CGFloat(width), y < CGFloat(height) else { return false }
        return buffer[Int(x) + Int(width) * Int(y)] > 1
    }

    // MARK: Painting

    /// What a stroke from `previous` to `point` with a round brush of
    /// `thickness` pixels does: the mask grows to hold the brush at both ends,
    /// keeping what it had where it was in the image, and the pixels the brush
    /// covers along the line are set to `value`. The old bytes are freed and
    /// replaced; `released` is called once they are, as the ROI forgets what
    /// it derived from them. Without memory for the new ones, nothing changes.
    public mutating func paint(from previous: CGPoint, to point: CGPoint, thickness: Float, value: UInt8, released: () -> Void) {
        let t = Double(thickness)
        // The start is held already in the course of a stroke, but not at the
        // first drag of a new ROI, whose mask is the pixel clicked.
        let near = CGPoint(x: min(previous.x, point.x) - t, y: min(previous.y, point.y) - t)
        let far = CGPoint(x: max(previous.x, point.x) + t, y: max(previous.y, point.y) + t)
        let left = Double(upLeftX) > near.x ? ROIBrushMask.int32(near.x - 4) : upLeftX
        let top = Double(upLeftY) > near.y ? ROIBrushMask.int32(near.y - 4) : upLeftY
        let right = Double(downRightX) < far.x ? ROIBrushMask.int32(far.x + 4) : downRightX
        let bottom = Double(downRightY) < far.y ? ROIBrushMask.int32(far.y + 4) : downRightY

        // The old bytes go where the old corner is in the new mask, whichever
        // sides grew. The mask holds them all, even when its lower right
        // corner, which a file or a plugin sets by itself, left some out.
        let dx = Int(upLeftX) - Int(left), dy = Int(upLeftY) - Int(top)
        let oldWidth = Int(width), oldHeight = Int(height)
        let w = max(Int(right) - Int(left) + 1, dx + oldWidth)
        let h = max(Int(bottom) - Int(top) + 1, dy + oldHeight)
        guard w <= Int(Int32.max), h <= Int(Int32.max),
              let grown = calloc(w * h, 1)?.assumingMemoryBound(to: UInt8.self) else { return }
        if let old = buffer {
            for j in 0..<oldHeight { memcpy(grown + (j + dy) * w + dx, old + j * oldWidth, oldWidth) }
            free(old)
            released()
        }
        buffer = grown
        upLeftX = left
        upLeftY = top
        width = Int32(w)
        height = Int32(h)
        downRightX = left &+ width &- 1
        downRightY = top &+ height &- 1

        let radius = Int(ROIBrushMask.int32(Double(thickness)))
        let side = radius * 2
        var brush = [UInt8](repeating: 0, count: max(side * side, 0))
        if side > 0 { brush.withUnsafeMutableBufferPointer { ROIBrushMask.fillCircle($0.baseAddress!, width: Int32(side), value: 0xFF) } }
        let line = ROIBrushMask.line(from: (ROIBrushMask.int32(previous.x), ROIBrushMask.int32(previous.y)),
                                     to: (ROIBrushMask.int32(point.x), ROIBrushMask.int32(point.y)))
        for (xx, yy) in line {
            let column = xx - Int(left), row = yy - Int(top)
            for j in -radius..<radius {
                for i in -radius..<radius {
                    if column + i > 0 && column + i < w - 1 && row + j > 0 && row + j < h - 1
                        && brush[(j + radius) + (i + radius) * side] != 0 {
                        grown[column + i + w * (row + j)] = value
                    }
                }
            }
        }
    }

    /// The pixels of the line from `a` to `b`, both included, by Bresenham's
    /// algorithm, in the order the brush paints them.
    public static func line(from a: (Int32, Int32), to b: (Int32, Int32)) -> [(Int, Int)] {
        var (ax, ay) = (Int(a.0), Int(a.1))
        let (bx, by) = (Int(b.0), Int(b.1))
        var dX = abs(bx - ax), dY = abs(by - ay)
        let xIncrement = ax > bx ? -1 : 1, yIncrement = ay > by ? -1 : 1
        var points: [(Int, Int)] = []
        points.reserveCapacity(max(dX, dY) + 1)
        if dX >= dY {
            let right = dY << 1, up = right - (dX << 1)
            var decision = right - dX
            while dX >= 0 {
                points.append((ax, ay))
                if decision > 0 { ax += xIncrement; ay += yIncrement; decision += up } else { ax += xIncrement; decision += right }
                dX -= 1
            }
        } else {
            let right = dX << 1, up = right - (dY << 1)
            var decision = right - dY
            while dY >= 0 {
                points.append((ax, ay))
                if decision > 0 { ax += xIncrement; ay += yIncrement; decision += up } else { ay += yIncrement; decision += right }
                dY -= 1
            }
        }
        return points
    }

    /// Sets to `value` the disc of diameter `width` centred in the square `buffer`.
    public static func fillCircle(_ buffer: UnsafeMutablePointer<UInt8>, width: Int32, value: UInt8) {
        let w = Int(width)
        let radiusSquared = (w * w) / 4
        let radius = w / 2
        for x in 0..<max(radius, 0) {
            let xSquared = x * x
            for y in 0..<radius {
                guard xSquared + y * y < radiusSquared else { break }
                buffer[radius + x + (radius + y) * w] = value
                buffer[radius - x + (radius + y) * w] = value
                buffer[radius + x + (radius - y) * w] = value
                buffer[radius - x + (radius - y) * w] = value
            }
        }
    }

    // MARK: Size

    /// Cuts the mask down to its painted pixels and a margin of two, when
    /// more than `cutoff` pixels are empty on a side. Answers true when
    /// nothing is painted (or there are no bytes), false otherwise, as
    /// -reduceTextureIfPossible did; `replaced` tells whether the bytes were.
    public mutating func reduceIfPossible() -> (empty: Bool, replaced: Bool) {
        guard let old = buffer else { return (false, false) }
        var minX = width, maxX: Int32 = 0, minY = height, maxY: Int32 = 0
        var p = old
        for y in 0..<max(height, 0) {
            for x in 0..<max(width, 0) {
                if p.pointee != 0 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
                p += 1
            }
        }
        if minX > maxX || minY > maxY { return (true, false) }

        let cutoff = ROIBrushMask.cutoff
        guard minX > cutoff || maxX < width - cutoff || minY > cutoff || maxY < height - cutoff else { return (false, false) }
        minX -= 2; minY -= 2; maxX += 2; maxY += 2
        if minX < 0 { minX = 0 }
        if minY < 0 { minY = 0 }
        if maxX - minX > width { maxX = width + 1 + minX }
        if maxY - minY > height { maxY = height + 1 + minY }

        var offsetY = minY, offsetX = minX
        let oldWidth = width, oldHeight = height
        width = maxX - minX + 1
        height = maxY - minY + 1
        if width > oldWidth { width = oldWidth; offsetX = 0 }
        if oldWidth < width + offsetX { width = oldWidth; offsetX = 0 }
        if height > oldHeight { height = oldHeight; offsetY = 0 }

        guard let reduced = calloc((1 + Int(width)) * (1 + Int(height)), 1)?.assumingMemoryBound(to: UInt8.self) else {
            width = oldWidth
            height = oldHeight
            return (false, false)
        }
        for y in 0..<Int(height) where y + Int(offsetY) < Int(oldHeight) {
            memcpy(reduced + y * Int(width), old + Int(offsetX) + (y + Int(offsetY)) * Int(oldWidth), Int(width))
        }
        free(old)
        buffer = reduced
        upLeftX += offsetX
        upLeftY += offsetY
        downRightX = upLeftX + width - 1
        downRightY = upLeftY + height - 1
        return (false, true)
    }

    /// A copy of `width` × `height` bytes with `margin` empty pixels around
    /// them, allocated with calloc; nil when it cannot be.
    public static func addingMargin(_ margin: Int32, to buffer: UnsafePointer<UInt8>?, width: Int32, height: Int32) -> UnsafeMutablePointer<UInt8>? {
        let m = Int(margin), w = Int(width), h = Int(height)
        let newWidth = w + 2 * m, newHeight = h + 2 * m
        guard let result = calloc(newWidth * newHeight, 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var target = result + max(m, 0) * newWidth
        var source = buffer
        for _ in 0..<max(h, 0) {
            target += m
            if let s = source { memcpy(target, s, w) }
            target += w + m
            source = source.map { $0 + w }
        }
        return result
    }

    /// The outline drawn around a selected brush: with a pixel of margin all
    /// around, the mask's pixels dilated by one less the mask itself;
    /// allocated with calloc, nil when it cannot be.
    public static func selectionOutline(of buffer: UnsafePointer<UInt8>?, width: Int32, height: Int32) -> UnsafeMutablePointer<UInt8>? {
        let margin: Int32 = 1
        guard let outline = addingMargin(margin, to: buffer, width: width, height: height) else { return nil }
        let w = Int(width + 2 * margin), h = Int(height + 2 * margin)
        let count = w * h
        guard let painted = malloc(count)?.assumingMemoryBound(to: UInt8.self) else { return outline }
        memcpy(painted, outline, count)

        let side = Int(2 * margin + 1)
        if let kernel = calloc(side * side, 1)?.assumingMemoryBound(to: UInt8.self) {
            if let dilated = malloc(count) {
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(outline), height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                var destination = vImage_Buffer(data: dilated, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                _ = vImageDilate_Planar8(&source, &destination, 0, 0, kernel, vImagePixelCount(side), vImagePixelCount(side),
                                         vImage_Flags(kvImageDoNotTile))
                memcpy(outline, dilated, count)
                free(dilated)
            }
            free(kernel)
        }
        for i in 0..<count where painted[i] != 0 { outline[i] = 0 }
        free(painted)
        return outline
    }

    /// The mask with `margin` empty pixels around it.
    public mutating func addMargin(_ margin: Int32) {
        let wider = ROIBrushMask.addingMargin(margin, to: buffer, width: width, height: height)
        width += 2 * margin
        height += 2 * margin
        free(buffer)
        buffer = wider
        downRightX += margin
        downRightY += margin
        upLeftX -= margin
        upLeftY -= margin
    }

    /// The union of this mask and `other`, over the rectangle that holds both,
    /// then cut down as `reduceIfPossible()` does.
    public mutating func merge(with other: ROIBrushMask) {
        // The last column and row come from the sizes: the lower right corner is
        // the last painted pixel in most masks, but one past it in those placed
        // by ROI.setOriginAndSpacing.
        let left = min(upLeftX, other.upLeftX), right = max(upLeftX &+ width, other.upLeftX &+ other.width) &- 1
        let top = min(upLeftY, other.upLeftY), bottom = max(upLeftY &+ height, other.upLeftY &+ other.height) &- 1
        let newWidth = Int(right) - Int(left) + 1, newHeight = Int(bottom) - Int(top) + 1
        let merged = calloc(max(newWidth * newHeight, 0), 1)?.assumingMemoryBound(to: UInt8.self)
        func contains(_ mask: ROIBrushMask, _ x: Double, _ y: Double) -> Bool {
            x >= Double(mask.upLeftX) && y >= Double(mask.upLeftY)
                && x < Double(mask.upLeftX) + Double(mask.width) && y < Double(mask.upLeftY) + Double(mask.height)
        }
        if let merged {
            for y in 0..<max(newHeight, 0) {
                for x in 0..<max(newWidth, 0) {
                    let px = Double(x + Int(left)), py = Double(y + Int(top))
                    for mask in [self, other] where contains(mask, px, py) {
                        let v = mask.buffer![x + Int(left) - Int(mask.upLeftX) + Int(mask.width) * (y + Int(top) - Int(mask.upLeftY))]
                        if v != 0 { merged[x + y * newWidth] = v }
                    }
                }
            }
        }
        upLeftX = left
        downRightX = right
        upLeftY = top
        downRightY = bottom
        width = Int32(truncatingIfNeeded: newWidth)
        height = Int32(truncatingIfNeeded: newHeight)
        free(buffer)
        buffer = merged
        _ = reduceIfPossible()
    }

    /// `width` × `height` bytes resampled to `newWidth` × `newHeight` with
    /// vImage's high-quality filter, then made a mask again (0 or 255 at
    /// 127); allocated with malloc.
    public static func rescaled(_ buffer: UnsafeMutablePointer<UInt8>?, width: Int32, height: Int32,
                                to newWidth: Int32, _ newHeight: Int32) -> UnsafeMutablePointer<UInt8>? {
        let count = Int(newWidth) &* Int(newHeight)
        let scaled = malloc(count)?.assumingMemoryBound(to: UInt8.self)
        var source = vImage_Buffer(data: UnsafeMutableRawPointer(buffer), height: vImagePixelCount(UInt32(bitPattern: height)),
                                   width: vImagePixelCount(UInt32(bitPattern: width)), rowBytes: Int(width))
        var destination = vImage_Buffer(data: UnsafeMutableRawPointer(scaled), height: vImagePixelCount(UInt32(bitPattern: newHeight)),
                                        width: vImagePixelCount(UInt32(bitPattern: newWidth)), rowBytes: Int(newWidth))
        _ = vImageScale_Planar8(&source, &destination, nil, vImage_Flags(kvImageHighQualityResampling))
        if let scaled {
            for x in 0..<Int(max(newWidth, 0)) {
                for y in 0..<Int(max(newHeight, 0)) {
                    scaled[y * Int(newWidth) + x] = scaled[y * Int(newWidth) + x] < 127 ? 0 : 0xFF
                }
            }
        }
        return scaled
    }

    // MARK: Conversions

    /// `(int) value` as the Objective-C ROI converted a coordinate: toward
    /// zero, saturating, and 0 for NaN, as arm64 converts.
    public static func int32(_ value: Double) -> Int32 {
        if value.isNaN { return 0 }
        if value >= 2147483647 { return .max }
        if value <= -2147483648 { return .min }
        return Int32(value.rounded(.towardZero))
    }
}

/// The pixels a layer ROI draws: its image's samples as ARGB bytes, the alpha
/// first, coloured when the layer is.
public enum ROILayerPixels {
    /// ARGB bytes, `width` × 4 a row, allocated with malloc, from the samples
    /// of a bitmap: `height` rows of `bytesPerRow` bytes, `bitsPerPixel` from
    /// one pixel to the next, which may be more than its samples take (a bitmap
    /// often keeps opaque RGB in four bytes). Grey and RGB get an opaque alpha;
    /// grey with alpha and RGBA have theirs moved first. The samples are 8 bits
    /// or 16, in the byte order of the Mac unless `bigEndian`, of which the
    /// nearest 8 are kept; nil for any other depth. A layer whose opacity is not
    /// constant gets the mean of its pixel's components, times `opacity`, for
    /// alpha instead.
    public static func argb(from samples: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int, bitsPerPixel: Int,
                            samplesPerPixel: Int, bitsPerSample: Int, bigEndian: Bool = false,
                            opacity: Float, constantOpacity: Bool) -> UnsafeMutablePointer<UInt8>? {
        let step = bitsPerPixel / 8
        guard width > 0, height > 0, bitsPerSample == 8 || bitsPerSample == 16, 1...4 ~= samplesPerPixel,
              step >= samplesPerPixel * bitsPerSample / 8, bytesPerRow >= width * step,
              let bytes = malloc(width * height * 4)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let wide = bitsPerSample == 16, grey = samplesPerPixel < 3, hasAlpha = samplesPerPixel == 2 || samplesPerPixel == 4
        var target = bytes
        for y in 0..<height {
            var pixel = samples + y * bytesPerRow
            func sample(_ index: Int) -> UInt8 {
                guard wide else { return pixel[index] }
                let value = UnsafeRawPointer(pixel).loadUnaligned(fromByteOffset: index * 2, as: UInt16.self)
                return UInt8((Int(bigEndian ? UInt16(bigEndian: value) : value) + 128) / 257)
            }
            for _ in 0..<width {
                let r = sample(0), g = grey ? r : sample(1), b = grey ? r : sample(2)
                if constantOpacity {
                    target[0] = hasAlpha ? sample(samplesPerPixel - 1) : 255
                } else {
                    target[0] = byte(Float((Int32(r) + Int32(g) + Int32(b)) / 3) * opacity)
                }
                target[1] = r; target[2] = g; target[3] = b
                target += 4
                pixel += step
            }
        }
        return bytes
    }

    /// Multiplies the ARGB bytes by a colour, and their alpha by `opacity`.
    public static func colorize(_ bytes: UnsafeMutablePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int,
                                red: Double, green: Double, blue: Double, opacity: Float) {
        var redTable = [UInt8](repeating: 0, count: 256), greenTable = redTable, blueTable = redTable, alphaTable = redTable
        for i in 0..<256 {
            redTable[i] = byte(Double(Float(i)) * red)
            greenTable[i] = byte(Double(Float(i)) * green)
            blueTable[i] = byte(Double(Float(i)) * blue)
            alphaTable[i] = byte(Float(i) * opacity)
        }
        var buffer = vImage_Buffer(data: UnsafeMutableRawPointer(bytes), height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: bytesPerRow)
        var source = buffer
        _ = vImageTableLookUp_ARGB8888(&source, &buffer, alphaTable, redTable, greenTable, blueTable, vImage_Flags(0))
    }

    /// `(unsigned char) value`: the low byte of the value converted to int.
    static func byte(_ value: Float) -> UInt8 { UInt8(truncatingIfNeeded: ROIBrushMask.int32(Double(value))) }
    static func byte(_ value: Double) -> UInt8 { UInt8(truncatingIfNeeded: ROIBrushMask.int32(value)) }
}
