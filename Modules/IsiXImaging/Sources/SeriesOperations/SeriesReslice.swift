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

import Foundation

// The reslice of a 2D viewer's stack along its rows (X) or its columns (Y):
// the dimensions and spacings of the new slices, their orientation and the
// place of their rows, and the pixel loops that gather them from the stack.
// The viewer reads its DCMPix, allocates the new volume and applies the
// answers; nothing here knows DCMPix or the viewer.

/// What a reslice of a stack makes.
public struct SeriesReslicePlan: Equatable, Sendable {
    /// How many slices the reslice makes: the height of the stack's slices
    /// for an X reslice, their width for a Y reslice.
    public let sliceCount: Int
    /// The width of the new slices (even).
    public let width: Int
    /// The height of the new slices (even): one row per slice of the stack,
    /// or more when the rows are resampled to square pixels.
    public let height: Int
    public let spacingX: Double
    public let spacingY: Double
    /// The rows gathered from the stack are resampled to `height` rows,
    /// `spacingY` apart.
    public let square: Bool
    /// A small stack would have been squared, but the scaled slices would
    /// not have had more rows than the stack has slices.
    public let squareAbandoned: Bool
    /// The stack's interval between slices, with its sign: positive when the
    /// slices follow their normal.
    public let sliceInterval: Double

    /// The reslice of `count` slices of `width`×`height` pixels along their
    /// rows (direction 0) or their columns (any other direction). A stack of
    /// fewer than 100 slices of at most 256×256 is squared: its rows are
    /// resampled to the slice interval, unless that would not add rows.
    public init(direction: Int, sliceCount count: Int, width: Int, height: Int,
                spacingX: Double, spacingY: Double, sliceInterval: Double) {
        var square = count < 100 && height <= 256 && width <= 256
        var abandoned = false
        let rows = direction == 0
        let spacing = rows ? spacingX : spacingY
        var newY = 0
        var xSpace = 0.0, ySpace = 0.0

        if square {
            xSpace = spacing
            ySpace = spacing
            newY = SeriesReslicePlan.cLong((Double(count) * abs(sliceInterval)) / spacing)
            // In C: int even = newY / 2; even *= 2; compared with the unsigned count.
            let even = Int32(truncatingIfNeeded: newY / 2) &* 2
            if UInt(bitPattern: Int(even)) <= UInt(bitPattern: count) {
                abandoned = true
                square = false
            }
        }
        if !square {
            xSpace = spacing
            ySpace = abs(sliceInterval)
            newY = count
        }

        sliceCount = rows ? height : width
        self.width = ((rows ? width : height) / 2) * 2
        self.height = (newY / 2) * 2
        self.spacingX = xSpace
        self.spacingY = ySpace
        self.square = square
        squareAbandoned = abandoned
        self.sliceInterval = sliceInterval
    }

    /// The ratio of the new slices' pixels.
    public var pixelRatio: Double { spacingY / spacingX }

    /// The slice of the stack the new slices take their geometry from: the
    /// last of an even number of slices.
    public static func referenceSliceIndex(sliceCount count: Int) -> Int {
        return (count / 2) * 2 - 1
    }

    // MARK: Where the new rows lie

    // The rows gathered from a stack run from its last slice gathered to its
    // first: gathered row g is slice count - 1 - g. Without squaring, each new
    // row is a gathered row, |sliceInterval| apart. Squared, the new rows are
    // `spacingY` apart and centred on the stack: their middle is the middle of
    // the slices, and the first and last rows lie less than half a slice past
    // the first and last slices, within them. Each new row is sampled where it
    // lies, between the two slices around it, and its slice declares that
    // place: its first row lies `firstRowOffset` from the reference slice.

    /// The sign the new slices' columns take along the stack's normal
    /// (`SeriesReslice.orientation`): they run from the last slice gathered to
    /// the first, against the normal when the slices follow it (a positive
    /// interval), along it when they go the other way.
    public var orientationSign: Double { sliceInterval < 0 ? -1 : 1 }

    /// How many of a stack's `count` slices the reslice gathers: all of them
    /// when its rows are squared, as the squared rows span the whole stack;
    /// an even number otherwise, one row each.
    public func gatheredSliceCount(of count: Int) -> Int {
        square ? count : count / 2 * 2
    }

    /// Where the squared rows are sampled, for `count` gathered slices: new
    /// row r at gathered row `first + r × step`. Nil when the rows are not
    /// squared: new row r is then gathered row r.
    public func rowSampling(gathered count: Int) -> SeriesResliceRowSampling? {
        guard square, count > 0 else { return nil }
        let step = spacingY / abs(sliceInterval)
        // The middle of the new rows, first + (height - 1) × step / 2, on the
        // middle of the gathered rows, (count - 1) / 2.
        let first = Double(count - 1).addingProduct(-Double(height - 1), step) / 2
        return SeriesResliceRowSampling(first: first, step: step)
    }

    /// How far the first row of the new slices lies from slice `reference` of
    /// the stack, in mm along the new slices' columns, for `count` gathered
    /// slices: where `convertPix…` of the reference's row or column puts the
    /// new slice's origin, this distance further.
    public func firstRowOffset(gathered count: Int, referenceSlice reference: Int) -> Double {
        let first = rowSampling(gathered: count)?.first ?? 0
        return (first - Double(count - 1 - reference)) * abs(sliceInterval)
    }

    /// A double converted to a C long as arm64 does: saturated, NaN to 0.
    static func cLong(_ value: Double) -> Int {
        if value.isNaN { return 0 }
        if value >= 9223372036854775807.0 { return Int.max }
        if value <= -9223372036854775808.0 { return Int.min }
        return Int(value)
    }
}

/// Where the squared rows of a reslice are sampled among the rows gathered
/// from the stack: new row r at gathered row `first + r × step`.
public struct SeriesResliceRowSampling: Equatable, Sendable {
    /// The gathered row (with its fraction) new row 0 is sampled at.
    public let first: Double
    /// Gathered rows from one new row to the next: the new rows' spacing over
    /// the slices'.
    public let step: Double
}

public enum SeriesReslice {

    /// The orientation of the new slices, from the nine values of the stack's
    /// reference slice: a Y reslice takes the stack's columns as its rows;
    /// both take the stack's normal, times -sign, as their columns. The normal
    /// (6…8) is left as it was: the slice recomputes it.
    public static func orientation(direction: Int, reference o: [Double], sign: Double) -> [Double] {
        var result = o
        if direction != 0 {
            result[0] = o[3]
            result[1] = o[4]
            result[2] = o[5]
        }
        result[3] = o[6] * -sign
        result[4] = o[7] * -sign
        result[5] = o[8] * -sign
        return result
    }

    /// X reslice: row `row` (of `sourceWidth` floats) of each of the `count`
    /// slices gives `width` floats of a row of `destination`; with a positive
    /// sign the first slice gives the last row.
    public static func gatherRows(_ slices: [UnsafePointer<Float>], row: Int, sourceWidth: Int, width: Int,
                                  into destination: UnsafeMutablePointer<Float>, sign: Double) {
        let count = slices.count
        for y in 0..<count {
            let target = sign > 0 ? destination + (count - y - 1) * width : destination + y * width
            target.update(from: slices[y] + row * sourceWidth, count: width)
        }
    }

    /// Y reslice: column `column` of `count` slices stored one after the other
    /// (`sliceFloatCount` floats each, rows of `rowFloats`) gives `width`
    /// floats of a row of `destination`. `source` is the last slice with a
    /// positive sign, read backwards, else the first.
    public static func gatherColumns(_ source: UnsafePointer<Float>, column: Int, count: Int,
                                     sliceFloatCount: Int, rowFloats: Int, width: Int,
                                     into destination: UnsafeMutablePointer<Float>, sign: Double) {
        let start = source + column
        var x = count
        while x > 0 {
            x -= 1
            var from = sign > 0 ? start - x * sliceFloatCount : start + x * sliceFloatCount
            var target = destination + x * width
            var y = width
            while y > 0 {
                y -= 1
                target.pointee = from.pointee
                target += 1
                from += rowFloats
            }
        }
    }

    /// The `newRows` rows of `destination` (`width` floats each) sampled from
    /// the `rows` rows of `source`: new row r at row `first + r × step` of the
    /// source, linearly between the two rows around it; a new row past the
    /// first or last row takes that row. A row sampled exactly on a source row
    /// is a copy of it.
    public static func resampleRows(_ source: UnsafePointer<Float>, rows: Int, into destination: UnsafeMutablePointer<Float>,
                                    newRows: Int, width: Int, first: Double, step: Double) {
        eachResampledRow(source, rows: rows, into: destination, newRows: newRows, width: width, first: first, step: step) { below, above, fraction, target in
            for x in 0..<width { target[x] = below[x].addingProduct(fraction, above[x] - below[x]) }
        }
    }

    /// `resampleRows` for the rows of colour slices, whose pixels are four
    /// bytes, ARGB, kept in the place of a float: each channel is sampled on
    /// its own, rounded to the nearest level.
    public static func resampleColorRows(_ source: UnsafePointer<Float>, rows: Int, into destination: UnsafeMutablePointer<Float>,
                                         newRows: Int, width: Int, first: Double, step: Double) {
        eachResampledRow(source, rows: rows, into: destination, newRows: newRows, width: width, first: first, step: step) { below, above, fraction, target in
            let below = UnsafeRawPointer(below), above = UnsafeRawPointer(above), target = UnsafeMutableRawPointer(target)
            for offset in stride(from: 0, to: width * 4, by: 4) {
                let low = SIMD4<Float>(below.load(fromByteOffset: offset, as: SIMD4<UInt8>.self))
                let high = SIMD4<Float>(above.load(fromByteOffset: offset, as: SIMD4<UInt8>.self))
                let value = low.addingProduct(fraction, high - low).clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 255))
                target.storeBytes(of: SIMD4<UInt8>(value, rounding: .toNearestOrAwayFromZero), toByteOffset: offset, as: SIMD4<UInt8>.self)
            }
        }
    }

    /// Where every resampled row lies, whatever its pixels are: a new row on
    /// a source row, or past the first or last one, is copied from it;
    /// `interpolate` makes the others from the rows below and above them and
    /// the fraction of the way from one to the other.
    private static func eachResampledRow(
        _ source: UnsafePointer<Float>, rows: Int, into destination: UnsafeMutablePointer<Float>, newRows: Int, width: Int,
        first: Double, step: Double,
        interpolate: (_ below: UnsafePointer<Float>, _ above: UnsafePointer<Float>, _ fraction: Float, _ target: UnsafeMutablePointer<Float>) -> Void
    ) {
        guard rows > 0, width > 0 else { return }
        let last = Double(rows - 1)
        for r in 0..<max(newRows, 0) {
            var position = first.addingProduct(Double(r), step)
            if !(position >= 0) { position = 0 }
            if position > last { position = last }
            var row = Int(position)
            var fraction = Float(position - Double(row))
            if row >= rows - 1 {
                row = rows - 1
                fraction = 0
            }
            let below = source + row * width
            let target = destination + r * width
            if fraction == 0 {
                target.update(from: below, count: width)
            } else {
                interpolate(below, below + width, fraction, target)
            }
        }
    }

    /// `origin` (three values) moved `distance` mm along the columns of
    /// `orientation` (nine cosines).
    public static func origin(_ origin: [Double], movedBy distance: Double, alongColumnsOf orientation: [Double]) -> [Double] {
        (0..<3).map { origin[$0].addingProduct(distance, orientation[3 + $0]) }
    }
}
