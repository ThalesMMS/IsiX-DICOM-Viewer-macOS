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

import CoreGraphics
import Foundation

/// The shutter of an image's 8-bit picture (-[DCMPix applyShutter]): what is
/// outside the rectangle, the circle and the polygon becomes the black index
/// (a grey picture) or zero (a colour one).
///
/// The rectangle is rounded and held inside the picture first
/// (`heldRect`); whatever rectangle it is given, a mask reads and writes only
/// the rows and columns the picture has.
public enum ShutterMask {
    /// `rect` rounded and held inside a picture of `width` × `height`, as
    /// -applyShutter keeps it: the rectangle a rendering of the image uses.
    /// Rounded after it is held, an origin and a size that both end in a half
    /// would both go up and leave the picture by a pixel.
    public static func heldRect(_ rect: CGRect, width: Int, height: Int) -> CGRect {
        ImageRendering.shutterRect(rect, width: width, height: height)
    }

    /// The whole pixels of a side of `limit` pixels that `length` from
    /// `origin` covers: none outside the side, whatever the two values are.
    private static func covered(from origin: CGFloat, length: CGFloat, limit: Int) -> Range<Int> {
        let start = origin.rounded(.towardZero), end = start + length.rounded(.towardZero)
        // Also false for a value that is not a number.
        guard limit > 0, start < CGFloat(limit), end > max(start, 0) else { return 0..<0 }
        return Int(max(start, 0))..<Int(min(end, CGFloat(limit)))
    }

    /// A grey picture shuttered: `black` outside `rect` (held), outside the
    /// circle when `circleRadius` is not zero, and outside the polygon when
    /// there is one.
    public static func maskGrey(_ picture: UnsafeMutablePointer<UInt8>, width: Int, height: Int, rect: CGRect, black: UInt8,
                                circleCentre: CGPoint, circleRadius: Int, polygon: UnsafePointer<CGPoint>?, polygonCount: Int) {
        let count = height &* width
        guard let temp = malloc(count)?.assumingMemoryBound(to: UInt8.self) else { return }
        defer { free(temp) }
        memset(temp, Int32(black), count)

        let columns = covered(from: rect.origin.x, length: rect.size.width, limit: width)
        for y in covered(from: rect.origin.y, length: rect.size.height, limit: height) {
            let first = y * width + columns.lowerBound
            memcpy(temp + first, picture + first, columns.count)
        }

        if circleRadius != 0 {
            eraseOutsideCircle(temp, width: Int32(truncatingIfNeeded: width), height: Int32(truncatingIfNeeded: height),
                               cx: ImagePlaneCoordinates.cInt(Double(circleCentre.x)), cy: ImagePlaneCoordinates.cInt(Double(circleCentre.y)),
                               radius: Int32(truncatingIfNeeded: circleRadius), black: black)
        }

        if let polygon {
            eraseOutsidePolygon(temp, width: width, height: height, polygon: polygon, count: polygonCount, black: black)
        }

        memcpy(picture, temp, count)
    }

    /// What the circle and the polygon of a shutter keep of a `width` ×
    /// `height` picture: 1 for a pixel that stays, 0 for one they hide; nil
    /// when the shutter has neither. They are the pixels `maskGrey` blackens
    /// for them, found by it: an image rendered from the stored values hides
    /// what the screen hides. The rectangle is not looked at here.
    public static func shapeMask(width: Int, height: Int, circleCentre: CGPoint, circleRadius: Int,
                                 polygon: UnsafePointer<CGPoint>?, polygonCount: Int) -> [UInt8]? {
        guard circleRadius != 0 || polygon != nil, width > 0, height > 0 else { return nil }
        var mask = [UInt8](repeating: 1, count: width * height)
        mask.withUnsafeMutableBufferPointer { kept in
            guard let picture = kept.baseAddress else { return }
            maskGrey(picture, width: width, height: height, rect: CGRect(x: 0, y: 0, width: width, height: height), black: 0,
                     circleCentre: circleCentre, circleRadius: circleRadius, polygon: polygon, polygonCount: polygonCount)
        }
        return mask
    }

    /// A colour picture (four bytes a pixel) shuttered: zero outside `rect` (held).
    public static func maskColour(_ picture: UnsafeMutableRawPointer, width: Int, height: Int, rect: CGRect) {
        let count = height &* width &* 4
        guard let temp = calloc(1, count) else { return }
        defer { free(temp) }

        let columns = covered(from: rect.origin.x, length: rect.size.width, limit: width)
        for y in covered(from: rect.origin.y, length: rect.size.height, limit: height) {
            let first = (y * width + columns.lowerBound) * 4
            memcpy(temp + first, picture + first, columns.count * 4)
        }

        memcpy(picture, temp, count)
    }

    /// Whether (x, y) is inside the polygon of `count` points (even-odd rule;
    /// a point on a left or bottom edge is inside, on a right or top one outside).
    public static func contains(_ p: UnsafePointer<CGPoint>, count: Int, x: Float, y: Float) -> Bool {
        var inside = false
        let px = CGFloat(x), py = CGFloat(y)
        var i = 0, j = Int(Int32(truncatingIfNeeded: count) &- 1)
        while i < count {
            if let edge = crossing(p[i], p[j], y: py), px < edge { inside.toggle() }
            j = i
            i += 1
        }
        return inside
    }

    /// Where the edge between `a` and `b` crosses the line `y`; nil when it
    /// does not (an edge has its upper point, not its lower one).
    @inline(__always)
    private static func crossing(_ a: CGPoint, _ b: CGPoint, y: CGFloat) -> CGFloat? {
        guard (a.y <= y && y < b.y) || (b.y <= y && y < a.y) else { return nil }
        return (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x
    }

    /// `black` in the pixels `contains` finds outside the polygon. The edges
    /// are crossed once a row, not once a pixel: the window's every step draws
    /// the picture again, and a radiograph has millions of pixels.
    private static func eraseOutsidePolygon(_ buffer: UnsafeMutablePointer<UInt8>, width: Int, height: Int,
                                            polygon: UnsafePointer<CGPoint>, count: Int, black: UInt8) {
        guard width > 0, height > 0 else { return }
        let points = UnsafeBufferPointer(start: polygon, count: max(count, 0))
        // For each crossing of the row, the first pixel that is not left of it.
        var crossings: [Int] = []
        crossings.reserveCapacity(points.count)
        for y in 0..<height {
            crossings.removeAll(keepingCapacity: true)
            if var previous = points.last {
                for point in points {
                    // No pixel is left of a crossing that is not a number.
                    if let x = crossing(point, previous, y: CGFloat(y)), !x.isNaN {
                        crossings.append(Int(min(max(x.rounded(.up), 0), CGFloat(width))))
                    }
                    previous = point
                }
            }
            crossings.sort()
            // A pixel is inside with an odd number of crossings to its right:
            // from the right edge, where it has none, each one changes sides.
            let row = buffer + y * width
            var end = width, outside = true
            for start in crossings.reversed() {
                if outside { memset(row + start, Int32(black), end - start) }
                outside.toggle()
                end = start
            }
            if outside { memset(row, Int32(black), end) }
        }
    }

    /// `black` outside the circle of `radius` around the zero-based pixel
    /// (cx, cy). A centre outside the picture leaves it untouched.
    public static func eraseOutsideCircle(_ buffer: UnsafeMutablePointer<UInt8>, width: Int32, height: Int32, cx: Int32, cy: Int32,
                                          radius rad: Int32, black: UInt8) {
        let inw = rad &* 2
        let radsqr = (inw &* inw) / 4
        if cx < 0 || cx >= width { return }
        if cy < 0 || cy >= height { return }
        let left = cx &- rad, top = cy &- rad

        func set(_ x: Int32, _ y: Int32) { buffer[Int(x &+ y &* width)] = black }

        // top
        var y: Int32 = 0
        while y <= top {
            var x: Int32 = 0
            while x < width {
                if y >= 0 && y < height { set(x, y) }
                x &+= 1
            }
            y &+= 1
        }
        // bottom
        y = top &+ inw
        while y < height {
            var x: Int32 = 0
            while x < width {
                if y >= 0 && y < height { set(x, y) }
                x &+= 1
            }
            y &+= 1
        }
        // left and right
        y = top
        while y < top &+ inw {
            var x: Int32 = 0
            while x <= left {
                if x < width && y >= 0 && y < height { set(x, y) }
                x &+= 1
            }
            x = left &+ inw
            while x < width {
                if x >= 0 && y >= 0 && y < height { set(x, y) }
                x &+= 1
            }
            y &+= 1
        }
        // the corners of the square around the circle
        var x: Int32 = 0
        while x < rad {
            let xsqr = x &* x
            var dy: Int32 = 0
            while dy < rad {
                if xsqr &+ dy &* dy >= radsqr {
                    for (xx, yy) in [(rad &+ x &+ left, rad &+ dy &+ top), (rad &- x &+ left, rad &+ dy &+ top),
                                     (rad &+ x &+ left, rad &- dy &+ top), (rad &- x &+ left, rad &- dy &+ top)]
                    where xx >= 0 && xx < width && yy >= 0 && yy < height {
                        set(xx, yy)
                    }
                }
                dy &+= 1
            }
            x &+= 1
        }
    }
}
