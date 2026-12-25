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
import Foundation

// The arithmetic of a viewer's capture: what a raw buffer of the image as
// shown, or as kept in memory, is made of, independent of the view that asks
// for it. The view (DCMView+Capture.swift, in the app) gathers the pixels and
// the geometry; these functions encode, convert, crop, resample and assemble
// them exactly as the former Objective-C code of the view did, byte for byte:
// the buffers are the ones -getRawPixelsWidth:... has always returned, which
// the callers free() and which the DICOM, JPEG/TIFF and print exports write.
public enum CaptureRaster {
    /// The scale of a plane of a dose grid: its largest dose takes the largest
    /// 16-bit sample. The scaling of its source, whose samples may have 32
    /// bits, would not always hold it, and whole samples of dose in Gy lose
    /// its fraction. 1 for a plane without dose.
    public static func doseSlope(for values: UnsafePointer<Float>, count: Int, encoding: SixteenBitEncoding) -> Float {
        let needed = count > 0 ? Float(neededSlope(for: values, count: count, encoding: encoding)) : 0
        return needed > 0 && needed.isFinite ? needed : 1
    }

    /// The smallest scale that keeps `values` within the samples of `encoding`.
    private static func neededSlope(for values: UnsafePointer<Float>, count: Int, encoding: SixteenBitEncoding) -> Double {
        let (minimum, maximum) = range(of: values, count: count)
        return neededSlope(minimum: minimum, maximum: maximum, encoding: encoding)
    }

    private static func neededSlope(minimum: Float, maximum: Float, encoding: SixteenBitEncoding) -> Double {
        encoding.isSigned
            ? max(Double(maximum) / 32767, -Double(minimum) / 32768)
            : (Double(maximum) - Double(encoding.offset)) / 65535
    }

    private static func range(of values: UnsafePointer<Float>, count: Int) -> (minimum: Float, maximum: Float) {
        var minimum: Float = 0, maximum: Float = 0
        vDSP_minv(values, 1, &minimum, vDSP_Length(count))
        vDSP_maxv(values, 1, &maximum, vDSP_Length(count))
        return (minimum, maximum)
    }

    /// A curved projection may contain fractional values or values outside
    /// the traditional CT range. Preserve whole values exactly when possible.
    public static func unsignedProjectionScale(for values: UnsafePointer<Float>, count: Int,
                                                keepCTScale: Bool) -> (offset: Int32, slope: Float)? {
        guard count > 0 else { return nil }
        var minimum = Float.infinity, maximum = -Float.infinity
        var integral = true
        for value in UnsafeBufferPointer(start: values, count: count) where value.isFinite {
            minimum = min(minimum, value)
            maximum = max(maximum, value)
            integral = integral && value.rounded() == value
        }
        guard let low = Int32(exactly: minimum.rounded(.down)) else { return nil }
        if low >= -1024, maximum <= 64511, keepCTScale || integral { return (-1024, 1) }
        let offset = min(0, low)
        let needed = (Double(maximum) - Double(offset)) / 65535
        let slope = integral && needed <= 1 ? 1 : max(1, (needed * 1_000_000).rounded(.up)) / 1_000_000
        return (offset, Float(slope))
    }

    // MARK: - 16-bit samples

    /// How float samples become 16-bit integers. A series whose minimum is
    /// below -1024 is stored signed; one that never goes below 0 unsigned; the
    /// rest (CT above -1024) unsigned, shifted by 1024, and the caller is told
    /// the offset so that the values can be read back.
    public struct SixteenBitEncoding: Equatable, Sendable {
        public let isSigned: Bool
        /// What the caller adds back to a stored value: 0 or -1024.
        public let offset: Int32

        public init(minimumOfSeries: Float) {
            if minimumOfSeries < -1024 {
                isSigned = true
                offset = 0
            } else if minimumOfSeries >= 0 {
                isSigned = false
                offset = 0
            } else {
                isSigned = false
                offset = -1024
            }
        }

        private init(isSigned: Bool, offset: Int32) {
            self.isSigned = isSigned
            self.offset = offset
        }

        /// Signed samples without an offset, and unsigned ones: those of
        /// values that a scale other than 1 brings within 16 bits. The offset
        /// of 1024 is one of whole values: at the scale of an SUV it takes
        /// millions of samples.
        static let signed = SixteenBitEncoding(isSigned: true, offset: 0)
        static let unsigned = SixteenBitEncoding(isSigned: false, offset: 0)
    }

    /// What the 16-bit samples of a picture stand for: `sample * slope`, plus
    /// the offset of `encoding`.
    public struct SampleScale: Equatable, Sendable {
        public let encoding: SixteenBitEncoding
        public let slope: Float
        /// The least and the greatest value of the picture, when the scale was
        /// chosen by them.
        let values: ClosedRange<Float>?

        /// Samples of `slope`, whether or not they hold the values.
        public init(encoding: SixteenBitEncoding, slope: Float, holding values: ClosedRange<Float>? = nil) {
            self.encoding = encoding
            self.slope = slope
            self.values = values
        }

        /// The scale of a PET picture: `preferred`, that of its source, while
        /// it holds the values, and otherwise the smallest one that does. A
        /// thick slab, and a plane that crosses several slices, hold values of
        /// slices whose own scale is larger. A series with values below 0 has
        /// signed samples.
        ///
        /// A rendering fills what is beside the image and outside its shutter
        /// with a number far from its values, which is none to hold: `limits`
        /// is what the values lie in.
        public static func pet(_ values: UnsafePointer<Float>, count: Int, minimumOfSeries: Float,
                               within limits: ClosedRange<Float>? = nil, preferred: Float) -> SampleScale {
            let encoding: SixteenBitEncoding = minimumOfSeries < 0 ? .signed : .unsigned
            guard count > 0 else { return SampleScale(encoding: encoding, slope: 1) }
            var held = CaptureRaster.held(values, count: count)
            if let limits { held = held.clamped(to: limits) }
            return SampleScale(encoding: encoding, slope: CaptureRaster.slope(holding: held, encoding: encoding, atLeast: preferred),
                               holding: held)
        }

        /// Whole values, each its own sample, shifted as `minimumOfSeries` asks.
        public static func whole(_ values: UnsafePointer<Float>, count: Int, minimumOfSeries: Float) -> SampleScale {
            SampleScale(encoding: SixteenBitEncoding(minimumOfSeries: minimumOfSeries), slope: 1,
                        holding: count > 0 ? CaptureRaster.held(values, count: count) : nil)
        }

        /// The scale of a picture of a series that is neither PET nor a dose,
        /// whose values lie in `series`. Whole ones that 16 bits hold stay as
        /// they are, also in a plane interpolated between them. Fractions (a
        /// map of diffusion or perfusion, a ratio of series, a fractional
        /// rescale) and greater numbers are scaled, by the extremes of the
        /// series, so that all its slices have one scale; signed, as the maps
        /// this app derives are.
        ///
        /// A filter of the presentation, or the interpolation of a turned
        /// image, takes a picture beyond the extremes of its series: with
        /// `limits`, what it holds there within them has a sample too.
        public static func values(_ values: UnsafePointer<Float>, count: Int, series: ClosedRange<Float>,
                                  seriesIsWhole: Bool, within limits: ClosedRange<Float>? = nil) -> SampleScale {
            let encoding = SixteenBitEncoding(minimumOfSeries: series.lowerBound)
            let greatest: Float = encoding.isSigned ? 32767 : Float(65535 + encoding.offset)
            if seriesIsWhole && series.lowerBound >= -32768 && series.upperBound <= greatest {
                return whole(values, count: count, minimumOfSeries: series.lowerBound)
            }
            var held = series
            if let limits, let own = CaptureRaster.extremes(values, count: count)?.clamped(to: limits) {
                held = min(series.lowerBound, own.lowerBound)...max(series.upperBound, own.upperBound)
            }
            return SampleScale(encoding: .signed, slope: CaptureRaster.slope(holding: held, encoding: .signed, atLeast: 0), holding: held)
        }

        /// The scale of a plane of a dose grid (`doseSlope(for:count:encoding:)`).
        public static func dose(_ values: UnsafePointer<Float>, count: Int, minimumOfSeries: Float) -> SampleScale {
            let encoding = SixteenBitEncoding(minimumOfSeries: minimumOfSeries)
            guard count > 0 else { return SampleScale(encoding: encoding, slope: 1) }
            return SampleScale(encoding: encoding, slope: CaptureRaster.doseSlope(for: values, count: count, encoding: encoding),
                               holding: CaptureRaster.held(values, count: count))
        }

        /// The one scale of several pictures side by side in one file, which
        /// states one: theirs when it is the same, and otherwise one that
        /// holds the values of them all.
        public static func common(_ scales: [SampleScale]) -> SampleScale? {
            guard let first = scales.first else { return nil }
            let values = scales.compactMap(\.values)
            var held: ClosedRange<Float>?
            if values.count == scales.count, let least = values.map(\.lowerBound).min(), let greatest = values.map(\.upperBound).max() {
                held = least...greatest
            }
            let sameSamples = scales.allSatisfy { $0.encoding == first.encoding }
            guard let held, !sameSamples || scales.contains(where: { $0.slope != first.slope }) else {
                return SampleScale(encoding: first.encoding, slope: first.slope, holding: held)
            }
            let encoding: SixteenBitEncoding = sameSamples ? first.encoding : (held.lowerBound < 0 ? .signed : .unsigned)
            return SampleScale(encoding: encoding,
                               slope: CaptureRaster.slope(holding: held, encoding: encoding, atLeast: scales.map(\.slope).min() ?? 1),
                               holding: held)
        }
    }

    /// Whether every one of `values` that is a number is a whole one.
    public static func areWhole(_ values: UnsafePointer<Float>, count: Int) -> Bool {
        // Accelerate a few pages at a time: a series has hundreds of millions
        // of values, and a map shows a fraction in the first.
        let chunk = 4096
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: chunk) { rounded in
            guard let rounded = rounded.baseAddress else { return true }
            for start in stride(from: 0, to: count, by: chunk) {
                let source = values + start
                var length = Int32(min(chunk, count - start)), difference: Float = 0
                vvnintf(rounded, source, &length)
                vDSP_vsub(source, 1, rounded, 1, rounded, 1, vDSP_Length(length))
                vDSP_maxmgv(rounded, 1, &difference, vDSP_Length(length))
                // Not 0 also for what is not a number, which says nothing of the others.
                if difference != 0, (0..<Int(length)).contains(where: { source[$0].isFinite && source[$0].rounded() != source[$0] }) { return false }
            }
            return true
        }
    }

    /// The least and the greatest of `values` that are numbers, nil when none is.
    public static func extremes(_ values: UnsafePointer<Float>, count: Int) -> ClosedRange<Float>? {
        guard count > 0 else { return nil }
        let (least, greatest) = range(of: values, count: count)
        var sum: Float = 0
        vDSP_sve(values, 1, &sum, vDSP_Length(count))
        // The sum of numbers and of one that is not is none, wherever that is.
        if sum.isFinite && least <= greatest { return least...greatest }
        var held: ClosedRange<Float>?
        for index in 0..<count where values[index].isFinite {
            let value = values[index]
            held = min(held?.lowerBound ?? value, value)...max(held?.upperBound ?? value, value)
        }
        return held
    }

    /// What lies from `least` to `greatest`, 0 when they are no numbers in order.
    public static func span(_ least: Float, _ greatest: Float) -> ClosedRange<Float> {
        least <= greatest ? least...greatest : 0...0
    }

    /// The least and the greatest of `values`, 0 for none that is a number.
    private static func held(_ values: UnsafePointer<Float>, count: Int) -> ClosedRange<Float> {
        let (minimum, maximum) = range(of: values, count: count)
        return span(minimum, maximum)
    }

    /// `preferred` while the samples of `encoding` hold `values` with it, to
    /// the rounding of a single precision number, and otherwise the smallest
    /// slope that does; 1 when neither is a scale.
    private static func slope(holding values: ClosedRange<Float>, encoding: SixteenBitEncoding, atLeast preferred: Float) -> Float {
        let needed = Float(neededSlope(minimum: values.lowerBound, maximum: values.upperBound, encoding: encoding))
        if preferred.isFinite, preferred > 0, needed <= preferred * 1.000_001 { return preferred }
        return needed.isFinite && needed > 0 ? needed : 1
    }

    /// Writes `width` × `height` float samples into `destination` as 16-bit
    /// integers of `scale`. Signed samples would write what a rendering fills
    /// beside the image, far below its values, as the most negative number they
    /// have: it takes the least value held.
    public static func convertFloatSamples(_ source: UnsafeMutablePointer<Float>?, width: Int, height: Int,
                                           scale: SampleScale, into destination: UnsafeMutableRawPointer) {
        guard let source, let values = scale.values, scale.encoding.isSigned, width > 0 else {
            convertFloatSamples(source.map { UnsafeMutableRawPointer($0) }, width: width, height: height, slope: scale.slope,
                                encoding: scale.encoding, into: destination)
            return
        }
        var least = values.lowerBound, greatest = values.upperBound
        withUnsafeTemporaryAllocation(of: Float.self, capacity: width) { row in
            guard let held = row.baseAddress else { return }
            for y in 0..<max(height, 0) {
                vDSP_vclip(source + y * width, 1, &least, &greatest, held, 1, vDSP_Length(width))
                convertFloatSamples(UnsafeMutableRawPointer(held), width: width, height: 1, slope: scale.slope,
                                    encoding: scale.encoding, into: destination + y * width * MemoryLayout<Int16>.size)
            }
        }
    }

    /// Writes `width` × `height` float samples into `destination` as 16-bit
    /// integers, `value * slope` after the offset of `encoding`, with vImage's
    /// rounding and saturation.
    public static func convertFloatSamples(_ source: UnsafeMutableRawPointer?, width: Int, height: Int,
                                           slope: Float, encoding: SixteenBitEncoding,
                                           into destination: UnsafeMutableRawPointer) {
        var src = vImage_Buffer(data: source, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                rowBytes: width * MemoryLayout<Float>.size)
        var dst = vImage_Buffer(data: destination, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                rowBytes: width * MemoryLayout<Int16>.size)
        if encoding.isSigned {
            vImageConvert_FTo16S(&src, &dst, 0, slope, vImage_Flags(0))
        } else {
            vImageConvert_FTo16U(&src, &dst, Float(encoding.offset), slope, vImage_Flags(0))
        }
    }

    // MARK: - 8-bit colour

    /// The RGB rows of a `width` × `height` rectangle at (`originX`, `originY`)
    /// of a BGRA frame read back from the screen, rows from the top. Pixels
    /// outside the frame, or every pixel when there is no frame, take `clear`.
    public static func rgbFromBGRAFrame(_ frame: UnsafeRawBufferPointer?, frameWidth: Int, frameHeight: Int,
                                        originX: Int, originY: Int, width: Int, height: Int,
                                        clear: UInt8, into destination: UnsafeMutablePointer<UInt8>) {
        for y in 0..<max(height, 0) {
            let row = destination + y * width * 3
            for x in 0..<max(width, 0) {
                let fx = originX + x, fy = originY + y
                if let frame, fx >= 0, fy >= 0, fx < frameWidth, fy < frameHeight {
                    let bgra = (fy * frameWidth + fx) * 4
                    row[3 * x] = frame[bgra + 2]
                    row[3 * x + 1] = frame[bgra + 1]
                    row[3 * x + 2] = frame[bgra]
                } else {
                    row[3 * x] = clear
                    row[3 * x + 1] = clear
                    row[3 * x + 2] = clear
                }
            }
        }
    }

    /// `pixelCount` ARGB pixels, as a colour DCMPix keeps them, to RGB.
    public static func rgbFromARGB(_ source: UnsafePointer<UInt8>, pixelCount: Int,
                                   into destination: UnsafeMutablePointer<UInt8>) {
        var src = source, dst = destination
        for _ in 0..<max(pixelCount, 0) {
            dst[0] = src[1]
            dst[1] = src[2]
            dst[2] = src[3]
            src += 4
            dst += 3
        }
    }

    // MARK: - Resampling

    /// The height of a picture with square pixels made from one `height` rows
    /// high whose pixels are `spacingX` wide and `spacingY` high, truncated as
    /// before.
    public static func squarePixelHeight(height: Int, spacingX: Double, spacingY: Double) -> Int {
        Int(Double(Float(height)) * spacingY / spacingX)
    }

    /// Resamples an RGB picture into `destination` (`destinationWidth` ×
    /// `destinationHeight`, tightly packed) with vImage's high quality
    /// resampling, through ARGB, which vImage scales. `sourceRowBytes` lets the
    /// source be a crop of a larger picture.
    public static func scaleRGB(_ source: UnsafeMutableRawPointer, width: Int, height: Int, sourceRowBytes: Int,
                                into destination: UnsafeMutableRawPointer,
                                destinationWidth: Int, destinationHeight: Int) {
        var src = vImage_Buffer(data: source, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                rowBytes: sourceRowBytes)
        var dst = vImage_Buffer(data: destination, height: vImagePixelCount(destinationHeight),
                                width: vImagePixelCount(destinationWidth), rowBytes: destinationWidth * 3)
        var argbSource = src
        argbSource.rowBytes = width * 4
        argbSource.data = calloc(argbSource.rowBytes * height, 1)
        var argbDestination = dst
        argbDestination.rowBytes = destinationWidth * 4
        argbDestination.data = calloc(argbDestination.rowBytes * destinationHeight, 1)
        defer {
            free(argbSource.data)
            free(argbDestination.data)
        }
        guard argbSource.data != nil, argbDestination.data != nil else { return }
        vImageConvert_RGB888toARGB8888(&src, nil, 0, &argbSource, false, vImage_Flags(0))
        vImageScale_ARGB8888(&argbSource, &argbDestination, nil, vImage_Flags(kvImageHighQualityResampling))
        vImageConvert_ARGB8888toRGB888(&argbDestination, &dst, vImage_Flags(0))
    }

    /// Resamples one 8-bit channel with vImage's high quality resampling.
    public static func scalePlanar8(_ source: UnsafeMutableRawPointer, width: Int, height: Int,
                                    into destination: UnsafeMutableRawPointer,
                                    destinationWidth: Int, destinationHeight: Int) {
        var src = vImage_Buffer(data: source, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                rowBytes: width)
        var dst = vImage_Buffer(data: destination, height: vImagePixelCount(destinationHeight),
                                width: vImagePixelCount(destinationWidth), rowBytes: destinationWidth)
        vImageScale_Planar8(&src, &dst, nil, vImage_Flags(kvImageHighQualityResampling))
    }

    /// The square at the centre of a `width` × `height` picture that a thumbnail
    /// of the capture is made from: its side, the smaller dimension, and its
    /// offset, in pixels.
    public static func centredSquare(width: Int, height: Int) -> (x: Int, y: Int, side: Int) {
        let side = width > height ? height : width
        return ((width - side) / 2, (height - side) / 2, side)
    }

    // MARK: - Assembling several views

    /// One tile of a viewer's grid as captured: its samples, which the caller
    /// frees, and what they are.
    public struct CapturedTile {
        public let data: UnsafeMutableRawPointer
        public let width: Int, height: Int
        public let samplesPerPixel: Int, bitsPerSample: Int

        public init(data: UnsafeMutableRawPointer, width: Int, height: Int, samplesPerPixel: Int, bitsPerSample: Int) {
            self.data = data
            self.width = width
            self.height = height
            self.samplesPerPixel = samplesPerPixel
            self.bitsPerSample = bitsPerSample
        }

        func hasSamples(of other: CapturedTile) -> Bool {
            samplesPerPixel == other.samplesPerPixel && bitsPerSample == other.bitsPerSample
        }
    }

    /// Whether the samples of all the tiles are of one form, so that one
    /// picture can hold them. A nil tile shows no image.
    public static func haveOneForm(_ tiles: [CapturedTile?]) -> Bool {
        let captured = tiles.compactMap { $0 }
        return captured.allSatisfy { $0.hasSamples(of: captured[0]) }
    }

    /// The tiles of `grid`, in its order, side by side in one new buffer: each
    /// at the upper left of its cell, which has the size of the largest one.
    /// What no tile covers is black: 0, but for 16-bit samples that are
    /// `signed`, whose least is, or of an image shown inverted
    /// (`blackIsGreatest`), whose greatest is. Nil when there is no tile, when
    /// their samples are not of one form, or without memory.
    public static func assembleTiles(_ tiles: [CapturedTile?], in grid: ViewCaptureRequest.TileGrid, signed: Bool,
                                     blackIsGreatest: Bool) -> (data: UnsafeMutableRawPointer, width: Int, height: Int)? {
        let captured = tiles.compactMap { $0 }
        guard let first = captured.first, haveOneForm(tiles) else { return nil }
        let cell = ViewCaptureRequest.TileGrid.cell(holding: captured.map { ($0.width, $0.height) })
        let size = grid.size(tileWidth: cell.width, tileHeight: cell.height)
        let capacity = grid.byteCount(tileWidth: cell.width, tileHeight: cell.height, samplesPerPixel: first.samplesPerPixel,
                                      bitsPerSample: first.bitsPerSample)
        guard let picture = calloc(1, capacity) else { return nil }

        let covered = tiles.allSatisfy { $0?.width == cell.width && $0?.height == cell.height }
        if !covered, first.bitsPerSample == 16, signed || blackIsGreatest {
            let black = signed ? extreme(Int16.self, of: captured, greatest: blackIsGreatest).map { UInt16(bitPattern: $0) }
                : extreme(UInt16.self, of: captured, greatest: blackIsGreatest)
            picture.initializeMemory(as: UInt16.self, repeating: black ?? 0, count: capacity / MemoryLayout<UInt16>.size)
        }
        for row in 0..<grid.rows {
            for column in 0..<grid.columns {
                let index = grid.index(column: column, row: row)
                guard tiles.indices.contains(index), let tile = tiles[index] else { continue }
                copyTile(tile.data, into: picture, capacity: capacity, column: column, row: row, gridWidth: size.width, cell: cell,
                         width: tile.width, height: tile.height, samplesPerPixel: tile.samplesPerPixel, bitsPerSample: tile.bitsPerSample)
            }
        }
        return (picture, size.width, size.height)
    }

    /// The least or the greatest of the 16-bit samples of `tiles`.
    private static func extreme<Sample: FixedWidthInteger>(_: Sample.Type, of tiles: [CapturedTile], greatest: Bool) -> Sample? {
        let extremes = tiles.compactMap { tile in
            let count = tile.width * tile.height * tile.samplesPerPixel
            let samples = UnsafeBufferPointer(start: tile.data.assumingMemoryBound(to: Sample.self), count: count)
            return greatest ? samples.max() : samples.min()
        }
        return greatest ? extremes.max() : extremes.min()
    }

    /// Copies one tile of a viewer's grid, `width` × `height` pixels, to the
    /// upper left of the cell at column `column` and row `row` of the buffer of
    /// the whole grid, which is `gridWidth` pixels wide and `capacity` bytes
    /// long. A tile larger than its cell, or whose cell is not in the buffer,
    /// is not copied: returns whether it was.
    @discardableResult
    public static func copyTile(_ tile: UnsafeRawPointer, into grid: UnsafeMutableRawPointer, capacity: Int,
                                column: Int, row: Int, gridWidth: Int, cell: (width: Int, height: Int),
                                width: Int, height: Int, samplesPerPixel: Int, bitsPerSample: Int) -> Bool {
        guard width > 0, height > 0 else { return true }
        let pixelBytes = samplesPerPixel * bitsPerSample / 8
        let x = column * cell.width, y = row * cell.height
        guard column >= 0, row >= 0, width <= cell.width, height <= cell.height, x + width <= gridWidth,
              ((y + height - 1) * gridWidth + x + width) * pixelBytes <= capacity else { return false }
        for line in 0..<height {
            memcpy(grid + ((y + line) * gridWidth + x) * pixelBytes, tile + line * width * pixelBytes, width * pixelBytes)
        }
        return true
    }

    /// Where the views of several viewers, given by their rectangles on
    /// screen, go in one picture: each is pushed left until it touches another
    /// or the left edge of them all, then up the same way, so that the gaps
    /// between windows close. Returns the size of the picture that encloses
    /// them and the new rectangles, from its lower left corner.
    public static func arrangeViewRects(_ rects: [NSRect]) -> (rects: [NSRect], size: NSSize) {
        var rects = rects
        guard let first = rects.first else { return (rects, .zero) }
        var unionRect = first
        for rect in rects { unionRect = NSUnionRect(rect, unionRect) }

        for i in rects.indices {
            var current = rects[i]
            var intersect: Bool
            repeat {
                intersect = false
                for x in rects.indices where x != i {
                    if NSIntersectsRect(current, rects[x]) {
                        current.origin.x += 2
                        intersect = true
                    }
                }
                if !intersect {
                    current.origin.x -= 1
                    if current.origin.x <= unionRect.origin.x { intersect = true }
                }
            } while !intersect
            rects[i] = current
        }

        for i in rects.indices {
            var current = rects[i]
            var intersect: Bool
            repeat {
                intersect = false
                for x in rects.indices where x != i {
                    if NSIntersectsRect(current, rects[x]) {
                        current.origin.y -= 2
                        intersect = true
                    }
                }
                if !intersect {
                    current.origin.y += 1
                    if current.origin.y + current.size.height > unionRect.origin.y + unionRect.size.height {
                        intersect = true
                    }
                }
            } while !intersect
            rects[i] = current
        }

        unionRect = rects[0]
        for rect in rects { unionRect = NSUnionRect(rect, unionRect) }
        for i in rects.indices {
            rects[i].origin.x -= unionRect.origin.x
            rects[i].origin.y -= unionRect.origin.y
        }
        return (rects, unionRect.size)
    }

    /// The width, in pixels, of the picture of several views: the enclosing
    /// width, truncated, rounded up to a multiple of 4.
    public static func paddedWidth(_ width: CGFloat) -> Int {
        var padded = Int(width)
        if padded % 4 != 0 { padded += 4 }
        return padded / 4 * 4
    }

    /// Copies the picture of one view, `width` × `height` pixels, to its place
    /// `bounds` (relative to the enclosing rectangle, y up) in the picture of
    /// several views, `canvasWidth` × `canvasHeight` (rows from the top) and
    /// `canvasSize` bytes. A view that would start before the buffer is left
    /// out; rows that would end past it are not written. Returns the number of
    /// rows not written for that reason.
    @discardableResult
    public static func placeView(_ view: UnsafeRawPointer, width: Int, height: Int, samplesPerPixel: Int,
                                 bounds: NSRect, into canvas: UnsafeMutableRawPointer,
                                 canvasWidth: Int, canvasHeight: Int, canvasSamplesPerPixel: Int,
                                 bitsPerSample: Int, canvasSize: Int) -> Int {
        let bytesPerSample = bitsPerSample / 8
        let rowsFromTop = Int(Double(canvasHeight) - bounds.origin.y - Double(height))
        let start = bytesPerSample * canvasSamplesPerPixel * canvasWidth * rowsFromTop
            + Int(bounds.origin.x) * canvasSamplesPerPixel * bytesPerSample
        guard start >= 0 else { return 0 }
        var skipped = 0
        for y in 0..<max(height, 0) {
            let size = bytesPerSample * samplesPerPixel * width
            let rowOffset = bytesPerSample * y * canvasSamplesPerPixel * canvasWidth
            if start + rowOffset + size < canvasSize {
                memcpy(canvas + start + rowOffset, view + bytesPerSample * y * samplesPerPixel * width, size)
            } else {
                skipped += 1
            }
        }
        return skipped
    }

    // MARK: - Smart cropping

    /// The part of the view worth capturing: the image's useful rectangle
    /// (`usefulSize`, as rendered), centred where the view shows it, at least
    /// 256 pixels each way, inside the view's frame (`frameSize`). `origin` is
    /// the centre of the image in the view (`ViewTransform.imageCentre`).
    /// Returns the rectangle with its fields truncated, whether the frame cut
    /// the useful part off, and the shift of the image's centre in the view
    /// that the cut causes (zero when nothing was cut off): the caller makes it
    /// a pan (`ViewTransform.pan(imageCentre:…)`).
    public static func smartCrop(usefulSize: NSSize, origin: NSPoint, frameSize: NSSize)
        -> (rect: NSRect, cut: Bool, shift: NSPoint) {
        var usefulRect = NSRect(origin: NSPoint(x: frameSize.width / 2 + origin.x - usefulSize.width / 2,
                                                y: frameSize.height / 2 - origin.y - usefulSize.height / 2),
                                size: usefulSize)
        let frameRect = NSRect(origin: .zero, size: frameSize)

        if usefulRect.size.width < 256 {
            usefulRect.origin.x -= CGFloat(Int32((256 - usefulRect.size.width) / 2))
            usefulRect.size.width = 256
        }
        if usefulRect.size.height < 256 {
            usefulRect.origin.y -= CGFloat(Int32((256 - usefulRect.size.height) / 2))
            usefulRect.size.height = 256
        }

        var smartRect = NSIntersectionRect(frameRect, usefulRect)

        var shift = NSPoint.zero
        let cut = !NSEqualRects(usefulRect, smartRect)
        if cut {
            shift.x = (usefulRect.origin.x - smartRect.origin.x) / 2
                + (usefulRect.origin.x + usefulRect.size.width - (smartRect.origin.x + smartRect.size.width)) / 2
            shift.y = -((usefulRect.origin.y - smartRect.origin.y) / 2
                + (usefulRect.origin.y + usefulRect.size.height - (smartRect.origin.y + smartRect.size.height)) / 2)
        }

        smartRect.origin.x = CGFloat(Int32(smartRect.origin.x))
        smartRect.origin.y = CGFloat(Int32(smartRect.origin.y))
        smartRect.size.width = CGFloat(Int32(smartRect.size.width))
        smartRect.size.height = CGFloat(Int32(smartRect.size.height))
        return (smartRect, cut, shift)
    }
}
