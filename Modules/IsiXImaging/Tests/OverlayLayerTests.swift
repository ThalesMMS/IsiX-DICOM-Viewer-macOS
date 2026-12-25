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

@Suite struct OverlayLayerTests {

    /// A layer with a bitmap of `columns` x `rows`, all of it set, at a place of the image.
    private func layer(_ columns: Int32, _ rows: Int32, x: Int32, y: Int32, width: Int, height: Int) -> OverlayLayer? {
        [UInt8](repeating: 0xFF, count: Int(columns * rows)).withUnsafeBufferPointer {
            OverlayLayer([OverlayBitmap(pixels: $0.baseAddress!, rows: rows, columns: columns, originX: x, originY: y)], width: width, height: height)
        }
    }

    @Test func thePlanesLieWhereTheirOriginSaysAndStopAtTheEdge() throws {
        let one: [UInt8] = [0xFF, 0, 0, 0xFF]
        let both = one.withUnsafeBufferPointer { pixels in
            OverlayLayer([OverlayBitmap(pixels: pixels.baseAddress!, rows: 2, columns: 2, originX: 2, originY: 0),
                          OverlayBitmap(pixels: pixels.baseAddress!, rows: 2, columns: 2, originX: -1, originY: 0)], width: 3, height: 2)
        }
        #expect(both.map { Array($0.labels) } == [0, 0, 1, 1, 0, 0])
        #expect(layer(2, 2, x: 3, y: 0, width: 3, height: 2) == nil)
        #expect(OverlayLayer([], width: 3, height: 2) == nil)
        let a = try #require(layer(1, 1, x: 0, y: 0, width: 3, height: 2)), b = try #require(layer(1, 1, x: 0, y: 0, width: 3, height: 2))
        #expect(a.key != b.key)
    }

    @Test func aPictureOfTheImageHasItInWhite() throws {
        let layer = try #require(layer(1, 2, x: 1, y: 0, width: 2, height: 2))
        var grey: [UInt8] = [1, 2, 3, 4], colour = [UInt8](1...12)
        layer.paint(&grey, samplesPerPixel: 1)
        layer.paint(&colour, samplesPerPixel: 3)
        #expect(grey == [1, 255, 3, 255])
        #expect(colour == [1, 2, 3, 255, 255, 255, 7, 8, 9, 255, 255, 255])
        let palette = OverlayLayer.palette(red: 10, green: 20, blue: 30)
        #expect(palette.count == 1024 && Array(palette[0..<8]) == [0, 0, 0, 0, 10, 20, 30, 255])
    }

    /// In a grey copy the overlay is white in the window of the image, whatever
    /// the scale of its samples: rescaled values, or the output of a VOI LUT
    /// that is wider than Bits Stored, where the top of the stored range of a
    /// 12-bit image (4096) was nearly black.
    @Test(arguments: [false, true]) func aGreyCopyShowsItWhiteInItsWindow(inverted: Bool) throws {
        let layer = try #require(layer(1, 1, x: 1, y: 1, width: 2, height: 2))
        for (name, samples, level, window) in [
            ("a table of 16 bits", [0, 20_000, 65_535, 300], 32_767.5, 65_536),
            ("a frame that does not reach the top of its table", [100, 200, 300, 400], 32_767.5, 65_536),
            ("a table of 12 bits over an intercept of -1024", [0, 4095, 1000, 2000], 2047.5, 4096),
            ("no table, a CT window", [-1024, 3000, 40, 50], 40, 400),
            ("SUV", [0, 4.5, 2, 1], 5, 10)] as [(String, [Float], Float, Float)] {
            var copy = samples, picture = [UInt8](repeating: 0, count: 4), plain = picture
            layer.write(into: &copy, level: level, window: window, inverted: inverted)
            #expect(Array(copy.prefix(3)) == Array(samples.prefix(3)), "\(name)")
            WindowRendering.linear(copy, into: &picture, width: 2, height: 2, level: level, window: window)
            WindowRendering.linear(samples, into: &plain, width: 2, height: 2, level: level, window: window)
            if inverted {
                WindowRendering.invert(&picture, count: 4)
                WindowRendering.invert(&plain, count: 4)
            }
            #expect(picture[3] == 255, "\(name): \(picture[3])")
            #expect(Array(picture.prefix(3)) == Array(plain.prefix(3)), "\(name)")
        }
    }

    @Test func itIsTurnedAsTheImageIs() throws {
        let source = try #require(layer(2, 1, x: 0, y: 1, width: 4, height: 3))
        for operation in [SeriesTransforms.Operation.flipVertically, .flipHorizontally, .rotate(.clockwise90), .rotate(.clockwise180), .rotate(.clockwise270)] {
            var image = source.labels.map { Float($0) }
            let turned = source.turned(by: operation)
            try image.withUnsafeMutableBufferPointer { pixels in
                let buffer = try #require(SeriesTransforms.Buffer(pixels: pixels.baseAddress!, width: 4, height: 3, volume: UnsafeRawBufferPointer(pixels)))
                #expect(operation.apply(to: [buffer]))
            }
            #expect(turned.labels.map { Float($0) } == image, "\(operation)")
            #expect(turned.width == (operation.swapsAxes ? 3 : 4) && turned.height == (operation.swapsAxes ? 4 : 3))
            #expect(turned.key != source.key)
        }
    }

    /// An overlay lies where the rendering of its image, flipped, scaled and
    /// turned, has the pixels under it.
    @Test(arguments: [(false, false, 0, 1), (true, false, 0, 1), (false, true, 90, 1), (true, true, 180, 1), (true, false, 270, 1),
                      (false, false, 30, 1), (true, false, 30, 2), (false, true, 200, 0.5)] as [(Bool, Bool, Float, Float)])
    func itIsPlacedWhereTheRenderingHasTheImage(xFlipped: Bool, yFlipped: Bool, rotation: Float, scale: Float) throws {
        let source = try #require(layer(8, 6, x: 24, y: 6, width: 40, height: 30))
        let image = source.labels.map { Float($0) * 100 }
        let bounds = ImagePlaneCoordinates.usefulRect(width: 40, height: 30, scale: scale, pixelRatio: 1, rotation: rotation)
        let scaled = ImagePlaneCoordinates.scaledSize(width: 40, height: 30, scale: scale, pixelRatio: 1)
        let width = ImagePlaneCoordinates.cInt(Double(bounds.width)), height = ImagePlaneCoordinates.cInt(Double(bounds.height))
        let rendered = image.withUnsafeBytes { bytes in
            ImageRendering.rotatedImage(UnsafeMutableRawPointer(mutating: bytes.baseAddress), ownsSource: false, width: 40, height: 30,
                                        xFlipped: xFlipped, yFlipped: yFlipped, scaledWidth: UInt(scaled.width), scaledHeight: UInt(scaled.height),
                                        rotation: rotation, outputWidth: width, outputHeight: height, background: 0, backgroundOffset: 0)
        }
        let samples = try #require(rendered).assumingMemoryBound(to: Float.self)
        defer { free(samples) }
        let angle = (xFlipped != yFlipped ? -rotation : rotation) * ImagePlaneCoordinates.degreesToRadians
        let placement = ImagePlaneCoordinates.renderingTransform(width: 40, height: 30, scaledWidth: scaled.width, scaledHeight: scaled.height,
                                                                 angle: angle, xFlipped: xFlipped, yFlipped: yFlipped,
                                                                 outputWidth: width, outputHeight: height)
        let placed = try #require(OverlayLayer(placing: [(source, placement)], width: Int(width), height: Int(height)))
        // Nothing but the edge of the block, which the resampling blurs, may differ.
        for pixel in 0..<Int(width * height) {
            if samples[pixel] > 90 { #expect(placed.labels[pixel] == 1, "pixel \(pixel) of the block has no overlay") }
            if samples[pixel] < 5 { #expect(placed.labels[pixel] == 0, "pixel \(pixel) beside the block has the overlay") }
        }
    }

    @Test func theLayersOfSeveralImagesArePlacedInOne() throws {
        // A line of one pixel drawn a quarter as large is still a line; one drawn three times as large has no gap.
        let line = try #require(layer(12, 1, x: 0, y: 6, width: 12, height: 12)), dot = try #require(layer(1, 1, x: 1, y: 0, width: 2, height: 2))
        let both = try #require(OverlayLayer(placing: [(line, CGAffineTransform(scaleX: 0.25, y: 0.25)), (nil, .identity),
                                                       (dot, CGAffineTransform(a: 3, b: 0, c: 0, d: 3, tx: 0, ty: 2))], width: 6, height: 5))
        #expect(Array(both.labels) == [0, 0, 0, 0, 0, 0,
                                       1, 1, 1, 0, 0, 0,
                                       0, 0, 0, 1, 1, 1,
                                       0, 0, 0, 1, 1, 1,
                                       0, 0, 0, 1, 1, 1])
        #expect(OverlayLayer(placing: [(dot, CGAffineTransform(translationX: -5, y: 0)), (dot, CGAffineTransform(scaleX: 0, y: 1))], width: 6, height: 5) == nil)
    }

    @Test func itMovesWithTheContentOfTheImage() throws {
        let source = try #require(layer(2, 1, x: 1, y: 1, width: 4, height: 3))
        #expect(Array(source.moved(x: 1, y: -1).labels) == [0, 0, 1, 1] + [UInt8](repeating: 0, count: 8))
        #expect(Array(source.moved(x: 2, y: 0).labels) == [0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0])
        #expect(source.moved(x: 0, y: 0).key == source.key)
    }
}
