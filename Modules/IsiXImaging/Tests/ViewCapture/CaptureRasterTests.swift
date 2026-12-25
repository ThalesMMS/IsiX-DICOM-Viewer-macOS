//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Testing
@testable import IsiXImaging

@Suite struct CaptureRasterTests {

    @Test func sixteenBitEncodingFollowsTheSeriesMinimum() {
        #expect(CaptureRaster.SixteenBitEncoding(minimumOfSeries: -2048) == .init(minimumOfSeries: -1025))
        #expect(CaptureRaster.SixteenBitEncoding(minimumOfSeries: -2048).isSigned)
        #expect(CaptureRaster.SixteenBitEncoding(minimumOfSeries: -2048).offset == 0)
        #expect(!CaptureRaster.SixteenBitEncoding(minimumOfSeries: -1024).isSigned)
        #expect(CaptureRaster.SixteenBitEncoding(minimumOfSeries: -1024).offset == -1024)
        #expect(CaptureRaster.SixteenBitEncoding(minimumOfSeries: -0.5).offset == -1024)
        #expect(CaptureRaster.SixteenBitEncoding(minimumOfSeries: 0).offset == 0)
        #expect(!CaptureRaster.SixteenBitEncoding(minimumOfSeries: 0).isSigned)
    }

    /// The largest dose of a plane takes the largest sample, whatever the
    /// scaling of its source; a plane without dose has any.
    @Test func aDosePlaneIsScaledByItsLargestValue() {
        for (dose, minimum, largest) in [([0, 0.0375, 1.8, 60], 0, 65535), ([0, 4_294_967], 0, 65535), ([-2000, 60], -2000, 32768),
                                         ([-5, 70], -5, 65535)] as [([Float], Float, Double)] {
            let encoding = CaptureRaster.SixteenBitEncoding(minimumOfSeries: minimum)
            let slope = CaptureRaster.doseSlope(for: dose, count: dose.count, encoding: encoding)
            let samples = dose.map { (Double($0) - Double(encoding.offset)) / Double(slope) }
            #expect(abs(samples.map(abs).max()! - largest) < 0.01, "\(dose)")
        }
        let encoding = CaptureRaster.SixteenBitEncoding(minimumOfSeries: 0)
        #expect(CaptureRaster.doseSlope(for: [0, 0], count: 2, encoding: encoding) == 1)
        #expect(CaptureRaster.doseSlope(for: [0], count: 0, encoding: encoding) == 1)
    }

    /// The samples `pixels` are written as with `scale`, read back.
    private static func readBack(_ pixels: [Float], _ scale: CaptureRaster.SampleScale) -> [Float] {
        var values = pixels, samples = [UInt16](repeating: 0, count: pixels.count)
        samples.withUnsafeMutableBytes {
            CaptureRaster.convertFloatSamples(&values, width: pixels.count, height: 1, scale: scale, into: $0.baseAddress!)
        }
        return samples.map {
            let sample = scale.encoding.isSigned ? Double(Int16(bitPattern: $0)) : Double($0)
            return Float(sample * Double(scale.slope) + Double(scale.encoding.offset))
        }
    }

    private static func comesBack(_ pixels: [Float], _ scale: CaptureRaster.SampleScale) -> Bool {
        zip(readBack(pixels, scale), pixels).allSatisfy { abs($0 - $1) <= scale.slope * 0.501 + abs($1) * 1e-6 }
    }

    /// A PET picture keeps the scale of its slice, to the last bit, while it
    /// holds its values. A slab with a hotter neighbour takes a larger one, and
    /// a series with values below 0 signed samples without the offset of 1024,
    /// which no 16-bit sample has at the scale of an SUV.
    @Test func aPETPictureIsScaledToHoldItsValues() {
        let own = CaptureRaster.SampleScale.pet([0, 0.012, 5.9], count: 3, minimumOfSeries: 0, preferred: 9.156_3e-05)
        #expect(own.slope == 9.156_3e-05 && own.encoding == .init(minimumOfSeries: 0))
        // The largest sample of a scale whose product rounds up is still one of it.
        #expect(CaptureRaster.SampleScale.pet([65535 * 0.6], count: 1, minimumOfSeries: 0, preferred: 0.6).slope == 0.6)

        let slab: [Float] = [5000, 60_000, 131_068]
        let hot = CaptureRaster.SampleScale.pet(slab, count: 3, minimumOfSeries: 0, preferred: 0.6)
        #expect(Self.comesBack(slab, hot) && hot.slope < 2.001, "\(hot)")

        for suv in [[-0.01, 0, 1, 2.5, 8], [-30, -2.5, 0]] as [[Float]] {
            let scale = CaptureRaster.SampleScale.pet(suv, count: suv.count, minimumOfSeries: suv.min()!, preferred: 9e-05)
            #expect(scale.encoding.isSigned && scale.encoding.offset == 0 && scale.slope < 0.001 && Self.comesBack(suv, scale), "\(scale)")
        }
        // What a rendering fills beside the image neither widens the scale nor is written as a value.
        let beside: [Float] = [-1024.01, -0.01, 8]
        let rendered = CaptureRaster.SampleScale.pet(beside, count: 3, minimumOfSeries: -0.01, within: -0.01...(.infinity), preferred: 9e-05)
        #expect(rendered.slope < 0.001 && Self.comesBack([-0.01, 8], rendered))
        #expect(abs(Self.readBack(beside, rendered)[0] + 0.01) <= rendered.slope)
        #expect(CaptureRaster.SampleScale.pet([0, 0], count: 2, minimumOfSeries: 0, preferred: 0).slope == 1)
        #expect(CaptureRaster.SampleScale.pet([0], count: 0, minimumOfSeries: 0, preferred: 0.5).slope == 1)
    }

    /// A map with fractions is scaled by the extremes of its series, the same
    /// for every slice; whole values that fit keep their samples and offset.
    @Test func valuesWithFractionsAreScaledByTheirSeries() {
        typealias Scale = CaptureRaster.SampleScale
        let maps: [[Float]] = [[0.0003, 0.0011, 0.0025, 0.003], (0...800).map { Float($0) * 0.125 }, [-0.75, -0.001, 0, 0.4], [-1.5, 2.4, 11.2]]
        for map in maps {
            let series = map.min()!...map.max()!
            let scale = Scale.values(map, count: map.count, series: series, seriesIsWhole: false)
            #expect(scale.encoding.isSigned && scale.encoding.offset == 0 && Self.comesBack(map, scale), "\(scale)")
            #expect(Scale.values([map[0]], count: 1, series: series, seriesIsWhole: false) == scale)
        }
        // CT and MR, also a plane interpolated between their slices.
        for (pixels, series, offset) in [([-1024, -1000, 0, 3071], -1024...3071, -1024), ([0, 7, 4095], 0...4095, 0), ([0, 0.5, 65535], 0...65535, 0),
                                         ([-3000, 1, 32767], -3000...32767, 0)] as [([Float], ClosedRange<Float>, Int32)] {
            let scale = Scale.values(pixels, count: pixels.count, series: series, seriesIsWhole: true)
            #expect(scale.slope == 1 && scale.encoding == .init(minimumOfSeries: series.lowerBound) && scale.encoding.offset == offset)
        }
        // Whole values that 16 bits do not hold.
        for wide in [[-1024, 0, 70_000], [0, 300_000], [-40_000, 5]] as [[Float]] {
            let scale = Scale.values(wide, count: wide.count, series: wide.min()!...wide.max()!, seriesIsWhole: true)
            #expect(scale.slope > 1 && Self.comesBack(wide, scale))
        }
        #expect(Scale.values([0], count: 1, series: 0...0, seriesIsWhole: false).slope == 1)
        // A filter takes a picture beyond the extremes of its series, on the side that is no black of a rendering.
        let filtered: [Float] = [-0.2, 0.5, 3.6], beside: [Float] = [-1024, 0.5, 3.6]
        #expect(Self.comesBack(filtered, Scale.values(filtered, count: 3, series: 0...3, seriesIsWhole: false, within: -.infinity...(.infinity))))
        let rendered = Scale.values(beside, count: 3, series: 0...3, seriesIsWhole: false, within: 0...(.infinity))
        #expect(rendered.slope < 0.001 && Self.comesBack([0.5, 3.6], rendered) && Self.readBack(beside, rendered)[0] == 0)
    }

    @Test func theExtremesAreThoseOfTheNumbers() {
        #expect(CaptureRaster.extremes([0.003, 0, 0.001], count: 3) == 0...0.003)
        #expect(CaptureRaster.extremes([.nan, 2, -.infinity, -1, .infinity, .nan], count: 6) == -1...2)
        #expect(CaptureRaster.extremes([3e38, 3e38, -1], count: 3) == -1...3e38)
        #expect(CaptureRaster.extremes([.nan], count: 1) == nil && CaptureRaster.extremes([1], count: 0) == nil)
    }

    @Test func aFractionAnywhereIsFound() {
        var values = (0..<10_000).map { Float($0 % 5000 - 1024) }
        #expect(CaptureRaster.areWhole(values, count: values.count) && CaptureRaster.areWhole(values, count: 0))
        values[0] = .nan
        values[5000] = .infinity
        #expect(CaptureRaster.areWhole(values, count: values.count))
        values[9999] += 0.125
        #expect(!CaptureRaster.areWhole(values, count: values.count) && CaptureRaster.areWhole(values, count: 9999))
        #expect(CaptureRaster.span(1, .nan) == 0...0 && CaptureRaster.span(2, 1) == 0...0 && CaptureRaster.span(-1, .infinity).contains(8))
    }

    /// Pictures side by side in one file have the one scale it states.
    @Test func picturesSideBySideShareOneScale() throws {
        typealias Scale = CaptureRaster.SampleScale
        #expect(Scale.common([]) == nil)
        let cold: [Float] = [0, 5000, 39_000], hot: [Float] = [4, 60_000, 131_068]
        let frames = [Scale.pet(cold, count: 3, minimumOfSeries: 0, preferred: 0.6), .pet(hot, count: 3, minimumOfSeries: 0, preferred: 4)]
        let shared = try #require(Scale.common(frames))
        #expect(Self.comesBack(cold, shared) && Self.comesBack(hot, shared))
        // The same scale stays as it is.
        let same = try #require(Scale.common([frames[0], frames[0]]))
        #expect(same.slope == 0.6 && same.encoding == frames[0].encoding)
        // CT beside a PET in SUV, and beside whole values without its offset.
        let ct: [Float] = [-1024, 0, 3071], suv: [Float] = [0, 2.5, 8], mr: [Float] = [0, 4095]
        let whole = Scale.whole(ct, count: 3, minimumOfSeries: -1024)
        let mixed = try #require(Scale.common([whole, .pet(suv, count: 3, minimumOfSeries: 0, preferred: 9e-05)]))
        #expect(Self.comesBack(ct, mixed) && Self.comesBack(suv, mixed))
        let integers = try #require(Scale.common([whole, .whole(mr, count: 2, minimumOfSeries: 0)]))
        #expect(integers.slope == 1 && Self.readBack(ct, integers) == ct && Self.readBack(mr, integers) == mr)
        #expect(Scale.common([whole, whole])?.encoding.offset == -1024)
    }

    @Test func floatSamplesBecomeShiftedOrSignedIntegers() {
        var samples: [Float] = [-1024, -1000, 0, 2000.4, 70000]
        var unsigned = [UInt16](repeating: 0, count: 5)
        samples.withUnsafeMutableBytes { src in
            unsigned.withUnsafeMutableBytes { dst in
                CaptureRaster.convertFloatSamples(src.baseAddress!, width: 5, height: 1, slope: 1,
                                                  encoding: .init(minimumOfSeries: -1024), into: dst.baseAddress!)
            }
        }
        #expect(unsigned == [0, 24, 1024, 3024, 65535])

        var signed = [Int16](repeating: 0, count: 5)
        samples = [-3000, -2, 0, 1.6, 80000]
        samples.withUnsafeMutableBytes { src in
            signed.withUnsafeMutableBytes { dst in
                CaptureRaster.convertFloatSamples(src.baseAddress!, width: 5, height: 1, slope: 2,
                                                  encoding: .init(minimumOfSeries: -3000), into: dst.baseAddress!)
            }
        }
        // vImage divides by the scale it is given.
        #expect(signed == [-1500, -1, 0, 1, 32767])
    }

    @Test func screenFrameRowsBecomeRGBWithClearOutside() {
        // 2 × 2 BGRA frame: (b, g, r, a) = (1, 2, 3, 0), (4, 5, 6, 0), ...
        let frame: [UInt8] = [1, 2, 3, 0, 4, 5, 6, 0, 7, 8, 9, 0, 10, 11, 12, 0]
        var out = [UInt8](repeating: 0, count: 2 * 2 * 3)
        frame.withUnsafeBytes { bytes in
            CaptureRaster.rgbFromBGRAFrame(bytes, frameWidth: 2, frameHeight: 2, originX: 1, originY: 0,
                                           width: 2, height: 2, clear: 255, into: &out)
        }
        #expect(out == [6, 5, 4, 255, 255, 255, 12, 11, 10, 255, 255, 255])

        CaptureRaster.rgbFromBGRAFrame(nil, frameWidth: 2, frameHeight: 2, originX: 0, originY: 0,
                                       width: 2, height: 2, clear: 0, into: &out)
        #expect(out.allSatisfy { $0 == 0 })
    }

    @Test func argbBecomesRGB() {
        let argb: [UInt8] = [255, 1, 2, 3, 0, 4, 5, 6]
        var rgb = [UInt8](repeating: 0, count: 6)
        CaptureRaster.rgbFromARGB(argb, pixelCount: 2, into: &rgb)
        #expect(rgb == [1, 2, 3, 4, 5, 6])
    }

    @Test func squarePixelsAndThumbnailsKeepTheFormerSizes() {
        #expect(CaptureRaster.squarePixelHeight(height: 72, spacingX: 1.0, spacingY: 0.5) == 36)
        #expect(CaptureRaster.squarePixelHeight(height: 7, spacingX: 3, spacingY: 1) == 2)
        #expect(CaptureRaster.centredSquare(width: 905, height: 841) == (32, 0, 841))
        #expect(CaptureRaster.centredSquare(width: 10, height: 15) == (0, 2, 10))
    }

    @Test func resamplingToTheSameSizeKeepsThePixels() {
        var rgb = (0..<(4 * 3 * 3)).map { UInt8($0 * 7 % 256) }
        var out = [UInt8](repeating: 0, count: rgb.count)
        rgb.withUnsafeMutableBytes { src in
            out.withUnsafeMutableBytes { dst in
                CaptureRaster.scaleRGB(src.baseAddress!, width: 4, height: 3, sourceRowBytes: 12,
                                       into: dst.baseAddress!, destinationWidth: 4, destinationHeight: 3)
            }
        }
        #expect(out == rgb)

        var gray: [UInt8] = [0, 0, 255, 255]
        var half = [UInt8](repeating: 9, count: 2)
        gray.withUnsafeMutableBytes { src in
            half.withUnsafeMutableBytes { dst in
                CaptureRaster.scalePlanar8(src.baseAddress!, width: 1, height: 4,
                                           into: dst.baseAddress!, destinationWidth: 1, destinationHeight: 2)
            }
        }
        #expect(half[0] < 64 && half[1] > 192)
    }

    @Test func tilesGoToTheirCellOfTheGrid() {
        var grid = [UInt16](repeating: 0, count: 2 * 2 * 2)
        let a: [UInt16] = [1, 2, 3, 4], b: [UInt16] = [5, 6, 7, 8]
        grid.withUnsafeMutableBytes { g in
            a.withUnsafeBytes { CaptureRaster.copyTile($0.baseAddress!, into: g.baseAddress!, capacity: g.count, column: 0, row: 0, gridWidth: 4,
                                                       cell: (2, 2), width: 2, height: 2, samplesPerPixel: 1, bitsPerSample: 16) }
            b.withUnsafeBytes { CaptureRaster.copyTile($0.baseAddress!, into: g.baseAddress!, capacity: g.count, column: 1, row: 0, gridWidth: 4,
                                                       cell: (2, 2), width: 2, height: 2, samplesPerPixel: 1, bitsPerSample: 16) }
        }
        #expect(grid == [1, 2, 5, 6, 3, 4, 7, 8])
    }

    /// A tile of one value, 16-bit grey or 8-bit RGB. The caller frees its samples.
    private static func tile(_ width: Int, _ height: Int, _ value: UInt16, colour: Bool = false) -> CaptureRaster.CapturedTile {
        let bytes = width * height * (colour ? 3 : 2), data = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 8)
        if colour {
            data.initializeMemory(as: UInt8.self, repeating: UInt8(value), count: bytes)
        } else {
            data.initializeMemory(as: UInt16.self, repeating: value, count: width * height)
        }
        return .init(data: data, width: width, height: height, samplesPerPixel: colour ? 3 : 1, bitsPerSample: colour ? 8 : 16)
    }

    /// Two images of different matrices side by side, in both orders, in a
    /// buffer with no margin and marked bytes after it: both are whole, the
    /// rest of their cells is left as it was and nothing is written past the end.
    @Test func tilesOfDifferentSizesStayInTheirCells() {
        for sizes in [[(20, 25), (25, 30)], [(25, 30), (20, 25)], [(30, 10), (10, 30)]] {
            let tiles = [Self.tile(sizes[0].0, sizes[0].1, 1), Self.tile(sizes[1].0, sizes[1].1, 2)]
            defer { for tile in tiles { tile.data.deallocate() } }
            let cell = ViewCaptureRequest.TileGrid.cell(holding: tiles.map { ($0.width, $0.height) })
            let grid = ViewCaptureRequest.TileGrid(columns: 2, rows: 1)
            let size = grid.size(tileWidth: cell.width, tileHeight: cell.height), count = size.width * size.height
            var picture = [UInt16](repeating: 0, count: count) + [UInt16](repeating: 0xA5A5, count: 4096)
            picture.withUnsafeMutableBytes { buffer in
                for (column, tile) in tiles.enumerated() {
                    #expect(CaptureRaster.copyTile(tile.data, into: buffer.baseAddress!, capacity: count * 2, column: column, row: 0,
                                                   gridWidth: size.width, cell: cell, width: tile.width, height: tile.height,
                                                   samplesPerPixel: 1, bitsPerSample: 16))
                }
                // One that is larger than its cell, or whose cell is past the end, is refused.
                #expect(!CaptureRaster.copyTile(tiles[0].data, into: buffer.baseAddress!, capacity: count * 2, column: 0, row: 0,
                                                gridWidth: size.width, cell: (tiles[0].width - 1, cell.height), width: tiles[0].width,
                                                height: tiles[0].height, samplesPerPixel: 1, bitsPerSample: 16))
                #expect(!CaptureRaster.copyTile(tiles[0].data, into: buffer.baseAddress!, capacity: count * 2, column: 0, row: 1,
                                                gridWidth: size.width, cell: cell, width: tiles[0].width, height: tiles[0].height,
                                                samplesPerPixel: 1, bitsPerSample: 16))
                #expect(!CaptureRaster.copyTile(tiles[0].data, into: buffer.baseAddress!, capacity: 2 * tiles[0].width, column: 0, row: 0,
                                                gridWidth: size.width, cell: cell, width: tiles[0].width, height: tiles[0].height,
                                                samplesPerPixel: 1, bitsPerSample: 16))
            }
            for (column, tile) in tiles.enumerated() {
                for y in 0..<cell.height {
                    let row = (0..<cell.width).map { picture[y * size.width + column * cell.width + $0] }
                    #expect(row == (0..<cell.width).map { $0 < tile.width && y < tile.height ? UInt16(column + 1) : 0 })
                }
            }
            #expect(picture[count...].allSatisfy { $0 == 0xA5A5 })
        }
    }

    /// Around the tiles, and where a tile has no image, the picture is black:
    /// the least of signed samples, the greatest of an image shown inverted.
    @Test func whatNoTileCoversIsBlack() throws {
        let below = UInt16(bitPattern: -2000)
        for (values, signed, inverted, black) in [([40, 90], false, false, 0), ([40, 90], false, true, 90), ([below, 90], true, false, below),
                                                  ([below, 90], true, true, 90)] as [([UInt16], Bool, Bool, UInt16)] {
            let tiles: [CaptureRaster.CapturedTile?] = [Self.tile(3, 2, values[0]), nil, Self.tile(2, 4, values[1]), nil]
            defer { for tile in tiles { tile?.data.deallocate() } }
            let made = try #require(CaptureRaster.assembleTiles(tiles, in: .init(columns: 2, rows: 2), signed: signed, blackIsGreatest: inverted))
            defer { free(made.data) }
            #expect(made.width == 6 && made.height == 8)
            let samples = UnsafeBufferPointer(start: made.data.assumingMemoryBound(to: UInt16.self), count: 48)
            let expected = (0..<48).map { index -> UInt16 in
                let x = index % 6, y = index / 6
                if x < 3 && y < 2 { return values[0] }
                return x < 2 && y >= 4 ? values[1] : black
            }
            #expect(Array(samples) == expected, "\(values), signed \(signed), inverted \(inverted)")
        }
        #expect(CaptureRaster.assembleTiles([nil, nil], in: .init(columns: 2, rows: 1), signed: false, blackIsGreatest: false) == nil)
    }

    /// Grey beside colour: no picture holds both, so all are asked again in RGB.
    @Test func tilesOfTwoFormsAreNotAssembled() {
        let tiles: [CaptureRaster.CapturedTile?] = [Self.tile(4, 4, 7), nil, Self.tile(4, 4, 9, colour: true)]
        defer { for tile in tiles { tile?.data.deallocate() } }
        #expect(!CaptureRaster.haveOneForm(tiles) && CaptureRaster.haveOneForm(Array(tiles[..<2])) && CaptureRaster.haveOneForm([nil]))
        #expect(CaptureRaster.assembleTiles(tiles, in: .init(columns: 3, rows: 1), signed: false, blackIsGreatest: false) == nil)
        for memory in [true, false] {
            let request = ViewCaptureRequest(screenCapture: !memory, force8bits: false, removeGraphical: false, squarePixels: true,
                                             allTiles: true, allowSmartCropping: true).forTileInColour
            #expect(request.form(isRGB: false, fused: false, thickSlabVR: false, stackMode: 0) == .screenColour)
            #expect(request.removeGraphical == memory && !request.allowSmartCropping)
        }
    }

    /// Tiles of one size give the bytes they gave when the first one's size was
    /// taken for all.
    @Test func tilesOfOneSizeAreAssembledAsBefore() throws {
        for colour in [false, true] {
            let tiles = (0..<6).map { Self.tile(5, 3, UInt16($0 + 1), colour: colour) }
            defer { for tile in tiles { tile.data.deallocate() } }
            let grid = ViewCaptureRequest.TileGrid(columns: 3, rows: 2), pixel = colour ? 3 : 2
            var former = [UInt8](repeating: 0, count: 15 * 6 * pixel)
            for row in 0..<2 {
                for column in 0..<3 {
                    let tile = tiles[grid.index(column: column, row: row)].data.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<3 {
                        for byte in 0..<5 * pixel { former[((row * 3 + y) * 15 + column * 5) * pixel + byte] = tile[y * 5 * pixel + byte] }
                    }
                }
            }
            let made = try #require(CaptureRaster.assembleTiles(tiles, in: grid, signed: true, blackIsGreatest: false))
            defer { free(made.data) }
            #expect(made.width == 15 && made.height == 6)
            #expect(Array(UnsafeRawBufferPointer(start: made.data, count: former.count)) == former)
        }
    }

    @Test func viewersAreGatheredWithoutGaps() {
        let rects = [NSRect(x: 0, y: 0, width: 100, height: 50), NSRect(x: 130, y: 10, width: 40, height: 40)]
        let arranged = CaptureRaster.arrangeViewRects(rects)
        // The first steps one pixel past the left edge, where the picture then
        // starts; the second comes left until it overlaps the first, then steps
        // back out of it. The gap was 30 pixels and is 1.
        #expect(arranged.rects[0].origin.x == 0)
        #expect(arranged.rects[1].origin.x == 101)
        #expect(arranged.rects[0].origin.y == 0 && arranged.rects[1].origin.y == 10)
        #expect(arranged.size == NSSize(width: 141, height: 50))
        #expect(CaptureRaster.paddedWidth(arranged.size.width) == 144)
        #expect(CaptureRaster.paddedWidth(140.9) == 140)
        #expect(CaptureRaster.arrangeViewRects([]).rects.isEmpty)
    }

    /// Viewers on a Retina screen and on a common one, by the side of each
    /// other or one above the other, one or several on each: no view of the
    /// picture covers another, and each has the pixels it captures.
    @Test func viewersOnScreensOfTwoDensitiesDoNotCoverEachOther() {
        let retina = NSRect(x: 0, y: 0, width: 1512, height: 850)
        let places = [NSRect(x: 1512, y: -80, width: 1920, height: 1000), NSRect(x: -1920, y: 40, width: 1920, height: 1000),
                      NSRect(x: -210, y: 850, width: 1920, height: 1000), NSRect(x: 100, y: -1000, width: 1920, height: 1000)]
        /// `columns` × `rows` views that touch, in the order they are captured.
        func views(_ screen: NSRect, _ columns: Int, _ rows: Int, _ density: CGFloat) -> [ViewCaptureRequest.ScreenView] {
            let width = (screen.width / CGFloat(columns)).rounded(.down), height = (screen.height / CGFloat(rows)).rounded(.down)
            return (0..<rows).reversed().flatMap { row in
                (0..<columns).map { column in
                    ViewCaptureRequest.ScreenView(bounds: NSRect(x: 0, y: 0, width: width, height: height),
                                                  origin: NSPoint(x: screen.minX + CGFloat(column) * width, y: screen.minY + CGFloat(row) * height),
                                                  tiles: nil, backingScale: density)
                }
            }
        }
        for place in places {
            for (retinaGrid, commonGrid) in [((1, 1), (1, 1)), ((2, 1), (2, 1)), ((1, 2), (3, 1)), ((2, 2), (1, 2)), ((3, 1), (1, 1))] {
                for (first, second) in [(2, 1), (1, 2)] as [(CGFloat, CGFloat)] {
                    let all = views(retina, retinaGrid.0, retinaGrid.1, first) + views(place, commonGrid.0, commonGrid.1, second)
                    let (rects, size) = CaptureRaster.arrangeViewRects(ViewCaptureRequest.capturedRects(all))
                    for (index, rect) in rects.enumerated() {
                        #expect(rect.size == NSSize(width: all[index].bounds.width * all[index].backingScale,
                                                    height: all[index].bounds.height * all[index].backingScale))
                        #expect(NSContainsRect(NSRect(origin: .zero, size: size), rect))
                        #expect(!rects[..<index].contains { NSIntersectsRect($0, rect) },
                                "\(place), \(retinaGrid), \(commonGrid), densities \(first) and \(second): \(rects)")
                    }
                }
            }
        }
    }

    /// One density: the rectangles are those each view had by itself.
    @Test func viewersOfOneDensityKeepTheirPlaces() {
        for density in [1, 2] as [CGFloat] {
            let views = [ViewCaptureRequest.ScreenView(bounds: NSRect(x: 0, y: 0, width: 512.4, height: 400.6), origin: NSPoint(x: 100.5, y: 33.2),
                                                       tiles: .init(columns: 2, rows: 3), backingScale: density),
                         .init(bounds: NSRect(x: 0, y: 0, width: 300, height: 200), origin: NSPoint(x: -400, y: 7), tiles: nil, backingScale: density),
                         .init(bounds: .zero, origin: .zero, tiles: nil, backingScale: 0)]
            #expect(ViewCaptureRequest.capturedRects(views) == views.map {
                ViewCaptureRequest.capturedRect(viewBounds: $0.bounds, screenOrigin: $0.origin, tiles: $0.tiles, backingScale: $0.backingScale)
            })
        }
    }

    @Test func aViewIsPlacedRowsFromTheTopAndKeptInsideTheBuffer() {
        var canvas = [UInt8](repeating: 0, count: 4 * 3)
        let view: [UInt8] = [1, 2, 3, 4]
        let skipped = canvas.withUnsafeMutableBytes { c in
            view.withUnsafeBytes { v in
                CaptureRaster.placeView(v.baseAddress!, width: 2, height: 2, samplesPerPixel: 1,
                                        bounds: NSRect(x: 1, y: 0, width: 2, height: 2), into: c.baseAddress!,
                                        canvasWidth: 4, canvasHeight: 3, canvasSamplesPerPixel: 1,
                                        bitsPerSample: 8, canvasSize: c.count)
            }
        }
        // Bottom-aligned: y = 0 is the bottom, rows are from the top.
        #expect(skipped == 0)
        #expect(canvas == [0, 0, 0, 0, 0, 1, 2, 0, 0, 3, 4, 0])

        // A row that would end exactly at the end of the buffer is refused,
        // as the former bound check did.
        let refused = canvas.withUnsafeMutableBytes { c in
            view.withUnsafeBytes { v in
                CaptureRaster.placeView(v.baseAddress!, width: 2, height: 2, samplesPerPixel: 1,
                                        bounds: NSRect(x: 2, y: 0, width: 2, height: 2), into: c.baseAddress!,
                                        canvasWidth: 4, canvasHeight: 3, canvasSamplesPerPixel: 1,
                                        bitsPerSample: 8, canvasSize: c.count)
            }
        }
        #expect(refused == 1)
    }

    /// The crop is around the image where the view draws it, however it is
    /// mirrored and turned.
    @Test func theCropIsCentredWhereTheViewShowsTheImage() {
        let deg2rad = Double.pi / 180, frame = NSSize(width: 1000, height: 800), pan = CGPoint(x: 300, y: 80)
        for rotation: Float in [0, 30, 90, 180, 270] {
            for (xFlipped, yFlipped) in [(false, false), (true, false), (false, true), (true, true)] {
                let viewport = ViewportState(scale: 0.75, origin: pan, rotation: rotation, xFlipped: xFlipped, yFlipped: yFlipped)
                let shown = ViewTransform.imageToView(CGPoint(x: 256, y: 200), viewport: viewport, drawingSize: frame,
                                                      image: .init(width: 512, height: 400, pixelRatio: 1), deg2rad: deg2rad)
                let angle = Float(Double(rotation) * deg2rad)
                let centre = ViewTransform.imageCentre(pan: pan, angle: angle, xFlipped: xFlipped, yFlipped: yFlipped)
                // The view's drawing has y down.
                #expect(abs(centre.x - shown.x) < 0.001 && abs(centre.y + shown.y) < 0.001,
                        "\(rotation) degrees, \(xFlipped) \(yFlipped): \(centre), shown at \(shown)")

                let crop = CaptureRaster.smartCrop(usefulSize: NSSize(width: 260, height: 260), origin: centre, frameSize: frame)
                let whole = NSRect(x: 370 + shown.x, y: 270 + shown.y, width: 260, height: 260)
                let visible = NSIntersectionRect(whole, NSRect(origin: .zero, size: frame))
                #expect(abs(crop.rect.minX - visible.minX) <= 1 && abs(crop.rect.minY - visible.minY) <= 1
                        && abs(crop.rect.maxX - visible.maxX) <= 2 && abs(crop.rect.maxY - visible.maxY) <= 2)

                let back = ViewTransform.pan(imageCentre: centre, angle: angle, xFlipped: xFlipped, yFlipped: yFlipped)
                #expect(abs(back.x - pan.x) < 0.001 && abs(back.y - pan.y) < 0.001)

                // Mirrored neither way or both, or turned by no more than half turns: where it always was.
                if xFlipped == yFlipped || rotation == 0 || rotation == 180 {
                    let mirrored = CGPoint(x: xFlipped ? -pan.x : pan.x, y: yFlipped ? -pan.y : pan.y)
                    let former = ImagePlaneCoordinates.rotate(mirrored, around: .zero, angle: -angle)
                    #expect(abs(centre.x - former.x) < 1e-4 && abs(centre.y - former.y) < 1e-4)
                }
            }
        }
    }

    @Test func smartCropKeepsTheUsefulPartOfAtLeast256Pixels() {
        let centred = CaptureRaster.smartCrop(usefulSize: NSSize(width: 100, height: 300), origin: .zero,
                                              frameSize: NSSize(width: 800, height: 600))
        #expect(centred.rect == NSRect(x: 272, y: 150, width: 256, height: 300))
        #expect(centred.shift == .zero && !centred.cut)

        let cut = CaptureRaster.smartCrop(usefulSize: NSSize(width: 400, height: 400), origin: NSPoint(x: 300, y: 0),
                                          frameSize: NSSize(width: 800, height: 600))
        #expect(cut.rect == NSRect(x: 500, y: 100, width: 300, height: 400))
        #expect(cut.shift == NSPoint(x: 50, y: 0) && cut.cut)

        let fractional = CaptureRaster.smartCrop(usefulSize: NSSize(width: 300.6, height: 300.6), origin: .zero,
                                                 frameSize: NSSize(width: 500, height: 500))
        #expect(fractional.rect == NSRect(x: 99, y: 99, width: 300, height: 300))
    }
}
