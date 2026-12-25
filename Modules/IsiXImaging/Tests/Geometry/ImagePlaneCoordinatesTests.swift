//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Accelerate
import CoreGraphics
import Foundation
import Testing
@testable import IsiXImaging

/// The plane coordinates and the rendering buffers on their own. The comparison
/// with the Objective-C they replaced, bit for bit, is tests/test-dcmpix-geometry.py.
struct ImagePlaneCoordinatesTests {
    private let axial: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    private let flat = [Double](repeating: 0, count: 9)

    @Test func aPixelIsPlacedInThePatient() {
        axial.withUnsafeBufferPointer { o in
            let corner = ImagePlaneCoordinates.patientPoint(x: Float(2), y: 4, pixelCenter: false, originX: 10, originY: 20, originZ: 30,
                                                            orientation: o.baseAddress!, spacingX: 0.5, spacingY: 0.25)
            #expect(corner == SIMD3(11, 21, 30))
            let centre = ImagePlaneCoordinates.patientPoint(x: 2.5, y: 4.5, pixelCenter: true, originX: 10, originY: 20, originZ: 30,
                                                            orientation: o.baseAddress!, spacingX: 0.5, spacingY: 0.25)
            #expect(centre == SIMD3<Double>(11, 21, 30))
        }
        flat.withUnsafeBufferPointer { o in
            let p = ImagePlaneCoordinates.patientPoint(x: Float(2), y: 4, pixelCenter: false, originX: 10, originY: 20, originZ: 30,
                                                       orientation: o.baseAddress!, spacingX: 0.5, spacingY: 0.25)
            #expect(p == SIMD3(11, 21, 30))
        }
    }

    @Test func aPatientPointIsMeasuredInTheSlice() {
        axial.withUnsafeBufferPointer { o in
            let s = ImagePlaneCoordinates.slicePoint(SIMD3<Float>(11, 21, 32), pixelCenter: false, originX: 10, originY: 20, originZ: 30,
                                                     orientation: o.baseAddress!, spacingX: 0.5, spacingY: 0.25)
            #expect(s == SIMD3(1, 1, 2))
            let centred = ImagePlaneCoordinates.slicePoint(SIMD3<Double>(11, 21, 32), pixelCenter: true, originX: 10, originY: 20, originZ: 30,
                                                           orientation: o.baseAddress!, spacingX: 0.5, spacingY: 0.25)
            #expect(centred == SIMD3(1.25, 1.125, 2))
        }
    }

    @Test func originsAreComparedAtTheImageCentres() {
        axial.withUnsafeBufferPointer { o in
            let a = ImagePlaneCoordinates.Plane(originX: 0, originY: 0, originZ: 0, spacingX: 0.5, spacingY: 0.5, width: 10, height: 10,
                                                orientation: o.baseAddress!)
            var b = a
            #expect(ImagePlaneCoordinates.originDelta(destination: a, sender: b, senderRatio: 1) == .zero)
            b.originX = -1
            #expect(ImagePlaneCoordinates.originDelta(destination: a, sender: b, senderRatio: 2) == CGPoint(x: 2, y: 0))
            #expect(ImagePlaneCoordinates.correctedOrigin(originX: 3, originY: 4, originZ: 5, orientation: o.baseAddress!) == CGPoint(x: 3, y: 4))
        }
    }

    /// The shift between two images of columns 0.977 and 4.07 mm apart, and of rows as given, centred on the same point of the patient.
    private func concentricDelta(_ cosines: [Double], rowSpacing: (Double, Double)) -> CGPoint {
        let centre = SIMD3(12.5, -81.25, 433.0)
        func plane(_ o: UnsafePointer<Double>, _ sx: Double, _ sy: Double, _ width: Int, _ height: Int) -> ImagePlaneCoordinates.Plane {
            let along = Double(width - 1) / 2 * sx, down = Double(height - 1) / 2 * sy
            let origin = centre - along * SIMD3(o[0], o[1], o[2]) - down * SIMD3(o[3], o[4], o[5])
            return .init(originX: origin.x, originY: origin.y, originZ: origin.z, spacingX: sx, spacingY: sy, width: width, height: height, orientation: o)
        }
        return cosines.withUnsafeBufferPointer { o in
            ImagePlaneCoordinates.originDelta(destination: plane(o.baseAddress!, 0.977, rowSpacing.0, 512, 327),
                                              sender: plane(o.baseAddress!, 4.07, rowSpacing.1, 168, 110), senderRatio: rowSpacing.1 / 4.07)
        }
    }

    @Test(arguments: [("axial, supine", [1.0, 0, 0, 0, 1, 0, 0, 0, 1]), ("axial, prone", [-1, 0, 0, 0, -1, 0, 0, 0, 1]),
                      ("coronal", [1, 0, 0, 0, 0, -1, 0, 1, 0]), ("sagittal", [0, 1, 0, 0, 0, -1, -1, 0, 0]),
                      ("oblique", [0.8, 0.6, 0, -0.36, 0.48, 0.8, 0.48, -0.64, 0.6])])
    func imagesWithOneCentreAreNotShifted(_ name: String, _ cosines: [Double]) {
        for spacing in [(0.977, 4.07), (1.25, 3.0)] {
            let delta = concentricDelta(cosines, rowSpacing: spacing)
            #expect(abs(delta.x) < 1e-9 && abs(delta.y) < 1e-9, "\(name), rows \(spacing) mm apart: \(delta)")
        }
    }

    @Test func theShiftOfAxialSupineImagesIsTheOneItAlwaysWas() {
        axial.withUnsafeBufferPointer { o in
            let d = ImagePlaneCoordinates.Plane(originX: -249.51, originY: -431.02, originZ: -613.5, spacingX: 0.977, spacingY: 0.977, width: 512, height: 512,
                                                orientation: o.baseAddress!)
            let s = ImagePlaneCoordinates.Plane(originX: -340.7, originY: -521.3, originZ: -612, spacingX: 4.07, spacingY: 4.07, width: 168, height: 168,
                                                orientation: o.baseAddress!)
            let x = d.originX - d.spacingX / 2 + d.spacingX * 256 - (s.originX - s.spacingX / 2 + s.spacingX * 84)
            let y = d.originY - d.spacingY / 2 + d.spacingY * 256 - (s.originY - s.spacingY / 2 + s.spacingY * 84)
            #expect(ImagePlaneCoordinates.originDelta(destination: d, sender: s, senderRatio: 1) == CGPoint(x: x / s.spacingX, y: y / s.spacingY))
        }
    }

    @Test func pointsTurnAroundACentre() {
        let p = ImagePlaneCoordinates.rotate(CGPoint(x: 2, y: 1), around: CGPoint(x: 1, y: 1), angle: Float.pi / 2)
        #expect(abs(p.x - 1) < 1e-6 && abs(p.y - 2) < 1e-6)
        #expect(ImagePlaneCoordinates.rotate(CGPoint(x: 5, y: 7), around: .zero, angle: 0) == CGPoint(x: 5, y: 7))
    }

    @Test func aTurnedImageNeedsItsBounds() {
        let straight = ImagePlaneCoordinates.usefulRect(width: 10, height: 4, scale: 1, pixelRatio: 1, rotation: 0)
        #expect(straight == CGRect(x: 0, y: 0, width: 10, height: 4))
        let turned = ImagePlaneCoordinates.usefulRect(width: 10, height: 4, scale: 2, pixelRatio: 1, rotation: 90)
        #expect(abs(turned.width - 8) < 1e-4 && abs(turned.height - 20) < 1e-4)
        #expect(ImagePlaneCoordinates.scaledSize(width: 10, height: 4, scale: 1.5, pixelRatio: 2) == (15, 12))
    }

    /// The first pixel of a rendering as the rendering computes it: the turn
    /// reversed by each flip, the output cut to whole pixels.
    private func firstRenderedPixel(width: Int = 96, height: Int = 60, rotation: Float, xFlipped: Bool = false, yFlipped: Bool = false,
                                    scale: Float = 1, pixelRatio: Double = 1) -> (index: CGPoint, width: Int32, height: Int32) {
        let bounds = ImagePlaneCoordinates.usefulRect(width: width, height: height, scale: scale, pixelRatio: pixelRatio, rotation: rotation)
        let scaled = ImagePlaneCoordinates.scaledSize(width: width, height: height, scale: scale, pixelRatio: pixelRatio)
        let w = ImagePlaneCoordinates.cInt(Double(bounds.width)), h = ImagePlaneCoordinates.cInt(Double(bounds.height))
        var angle = rotation * ImagePlaneCoordinates.degreesToRadians
        if xFlipped { angle = -angle }
        if yFlipped { angle = -angle }
        let index = ImagePlaneCoordinates.sourceIndexOfFirstRenderedPixel(
            bounds: bounds, outputWidth: w, outputHeight: h, width: width, height: height, scaledWidth: scaled.width,
            scaledHeight: scaled.height, angle: angle, xFlipped: xFlipped, yFlipped: yFlipped)
        return (index, w, h)
    }

    private func isNear(_ p: CGPoint, _ x: Double, _ y: Double) -> Bool {
        abs(p.x - x) < 1e-3 && abs(p.y - y) < 1e-3
    }

    @Test func theFirstPixelOfAMirroredOrQuarterTurnedImageIsACornerOfTheSource() {
        #expect(isNear(firstRenderedPixel(rotation: 0).index, 0, 0))
        #expect(isNear(firstRenderedPixel(rotation: 0, xFlipped: true).index, 95, 0))
        #expect(isNear(firstRenderedPixel(rotation: 0, yFlipped: true).index, 0, 59))
        #expect(isNear(firstRenderedPixel(rotation: 0, xFlipped: true, yFlipped: true).index, 95, 59))
        // Clockwise: the first row of the turned image is the first column of the source, read upwards.
        let quarter = firstRenderedPixel(rotation: 90)
        #expect(quarter.width == 60 && quarter.height == 96)
        #expect(isNear(quarter.index, 0, 59))
        #expect(isNear(firstRenderedPixel(rotation: 180).index, 95, 59))
        #expect(isNear(firstRenderedPixel(rotation: 270).index, 95, 0))
    }

    @Test func theFirstPixelOfAScaledImageLiesInsideAPixelOfTheSource() {
        // Twice as large and turned half a turn: the last quarter of the last pixel.
        #expect(isNear(firstRenderedPixel(width: 10, height: 4, rotation: 180, scale: 2).index, 9.25, 3.25))
        // Rows twice as tall as the columns are wide, mirrored: the last half of the last row.
        #expect(isNear(firstRenderedPixel(width: 10, height: 4, rotation: 0, yFlipped: true, pixelRatio: 2).index, 0, 3.25))
    }

    @Test func theCentreOfATurnedImageIsTheCentreOfTheSource() {
        for rotation: Float in [12.5, 30, 45, -30, 200] {
            let first = firstRenderedPixel(rotation: rotation)
            // From the centre of the turned image back to its first pixel, turned back into the source.
            let angle = Double(-rotation) * .pi / 180
            let dx = -Double(first.width - 1) / 2, dy = -Double(first.height - 1) / 2
            let x = 47.5 + cos(angle) * dx - sin(angle) * dy, y = 29.5 + sin(angle) * dx + cos(angle) * dy
            #expect(isNear(first.index, x, y), "turned by \(rotation)")
        }
    }

    @Test func aFlippedViewMirrorsTheOrientation() {
        let identity: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        #expect(ImagePlaneCoordinates.correctedOrientation(identity, rotation: 0, xFlipped: false, yFlipped: false) == identity)
        #expect(ImagePlaneCoordinates.correctedOrientation(identity, rotation: 0, xFlipped: true, yFlipped: false) == [-1, 0, 0, 0, 1, 0, 0, 0, -1])
        let half = ImagePlaneCoordinates.correctedOrientation(identity, rotation: 0, xFlipped: true, yFlipped: true)
        #expect(abs(half[0] + 1) < 1e-6 && abs(half[4] + 1) < 1e-6 && half[8] == 1)
    }

    @Test func conversionsSaturateAsArm64() {
        #expect(ImagePlaneCoordinates.cInt(Float.nan) == 0)
        #expect(ImagePlaneCoordinates.cInt(Float(1e20)) == Int32.max)
        #expect(ImagePlaneCoordinates.cInt(-2.9) == -2)
        #expect(ImagePlaneCoordinates.cUnsignedLong(-3) == 0)
        #expect(ImagePlaneCoordinates.cUnsignedLong(7.9) == 7)
        #expect(ImagePlaneCoordinates.cLong(.infinity) == Int.max)
    }
}

struct ImageRenderingTests {
    private func buffer(_ values: inout [Float], width: Int, height: Int) -> vImage_Buffer {
        values.withUnsafeMutableBytes { vImage_Buffer(data: $0.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4) }
    }

    @Test func anImageIsCopiedOverTheBackgroundAndClipped() {
        var source: [Float] = [1, 2, 3, 4]
        var destination = [Float](repeating: 9, count: 12)
        source.withUnsafeMutableBytes { s in
            destination.withUnsafeMutableBytes { d in
                ImageRendering.draw(vImage_Buffer(data: s.baseAddress, height: 2, width: 2, rowBytes: 8),
                                    into: vImage_Buffer(data: d.baseAddress, height: 3, width: 4, rowBytes: 16),
                                    offset: CGPoint(x: 3.7, y: 1), background: 0, transparency: false)
            }
        }
        #expect(destination == [0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 3])
    }

    @Test func aTransparentCopyKeepsOnlyWhatStandsAboveTheBackground() {
        var source: [Float] = [1000, 2, 950, 4]
        var destination = [Float](repeating: 9, count: 4)
        source.withUnsafeMutableBytes { s in
            destination.withUnsafeMutableBytes { d in
                ImageRendering.draw(vImage_Buffer(data: s.baseAddress, height: 2, width: 2, rowBytes: 8),
                                    into: vImage_Buffer(data: d.baseAddress, height: 2, width: 2, rowBytes: 8),
                                    offset: .zero, background: 50, transparency: true)
            }
        }
        #expect(destination == [1000, 9, 9, 9])
        source[0] = 1000.5
        source.withUnsafeMutableBytes { s in
            destination.withUnsafeMutableBytes { d in
                ImageRendering.draw(vImage_Buffer(data: s.baseAddress, height: 2, width: 2, rowBytes: 8),
                                    into: vImage_Buffer(data: d.baseAddress, height: 2, width: 2, rowBytes: 8),
                                    offset: .zero, background: 0, transparency: true)
            }
        }
        #expect(destination == [1000.5, 9, 950, 9])
    }

    /// Two parts of a radiograph in one image, each value of the second at the shade its own window gave it.
    @Test func aValueKeepsItsShadeInAnotherWindow() throws {
        func shade(_ value: Float, _ window: (level: Float, width: Float)) -> Float { (value - window.level) / window.width }
        for (first, second) in [((2000, 3000), (1500, 2000)), ((40, 400), (5, 10)), ((40, 400), (40, 80))] as [((Float, Float), (Float, Float))] {
            let conversion = try #require(ImageRendering.WindowConversion(fromLevel: second.0, width: second.1, toLevel: first.0, width: first.1))
            #expect(conversion.converted(second.0) == first.0)
            for value in [second.0 - second.1 / 2, second.0 + second.1 / 4, second.0 + second.1] {
                #expect(abs(shade(conversion.converted(value), first) - shade(value, second)) < 1e-5)
            }
        }
        #expect(ImageRendering.WindowConversion(fromLevel: 40, width: 400, toLevel: 40, width: 400) == nil)
        #expect(ImageRendering.WindowConversion(fromLevel: 40, width: 0, toLevel: 50, width: 400) == nil)
        #expect(ImageRendering.WindowConversion(fromLevel: 40, width: 400, toLevel: 50, width: 0) == nil)
    }

    @Test func theBackgroundOfAConvertedImageStaysTransparent() {
        // The background, a value whose conversion lies below it, and one of the image.
        var source: [Float] = [-1024, -100, 1500], destination: [Float] = [7, 8, 9]
        let conversion = ImageRendering.WindowConversion(fromLevel: 1500, width: 100, toLevel: 2000, width: 3000)
        source.withUnsafeMutableBytes { s in
            destination.withUnsafeMutableBytes { d in
                ImageRendering.draw(vImage_Buffer(data: s.baseAddress, height: 1, width: 3, rowBytes: 12),
                                    into: vImage_Buffer(data: d.baseAddress, height: 1, width: 3, rowBytes: 12),
                                    offset: .zero, background: -1024, transparency: true, conversion: conversion)
            }
        }
        #expect(destination == [7, -46000, 2000] && source == [-1024, -100, 1500])
    }

    @Test func theShutterIsRoundedAndKeptInTheImage() {
        let rect = ImageRendering.shutterRect(CGRect(x: -1.4, y: 2.6, width: 8.5, height: 30), width: 6, height: 10)
        #expect(rect == CGRect(x: 0, y: 3, width: 6, height: 7))
        var image = (0..<12).map(Float.init)
        let masked = image.withUnsafeMutableBufferPointer {
            ImageRendering.shuttered($0.baseAddress!, width: 4, height: 3, rect: CGRect(x: 1, y: 1, width: 2, height: 1), fill: -1)
        }
        defer { free(masked) }
        #expect(Array(UnsafeBufferPointer(start: masked, count: 12)) == [-1, -1, -1, -1, -1, 5, 6, -1, -1, -1, -1, -1])

        // What a circle or a polygon hides inside the rectangle is filled as well; a mask of another size is not one.
        let shape: [UInt8] = [1, 1, 1, 1, 1, 0, 1, 1, 1, 1, 1, 1]
        let shaped = image.withUnsafeMutableBufferPointer {
            ImageRendering.shuttered($0.baseAddress!, width: 4, height: 3, rect: CGRect(x: 1, y: 1, width: 2, height: 1), fill: -1, shape: shape)
        }
        defer { free(shaped) }
        #expect(Array(UnsafeBufferPointer(start: shaped, count: 12)) == [-1, -1, -1, -1, -1, -1, 6, -1, -1, -1, -1, -1])
        let ignored = image.withUnsafeMutableBufferPointer {
            ImageRendering.shuttered($0.baseAddress!, width: 4, height: 3, rect: CGRect(x: 1, y: 1, width: 2, height: 1), fill: -1, shape: [0, 0])
        }
        defer { free(ignored) }
        #expect(Array(UnsafeBufferPointer(start: ignored, count: 12)) == [-1, -1, -1, -1, -1, 5, 6, -1, -1, -1, -1, -1])
    }

    @Test func whatShowsBlackIsAtTheEndTheImageShowsBlack() {
        // Shown as stored: the least of the series, and the offset further down.
        let stored = ImageRendering.blackBackground(inverted: false, minimum: 500, maximum: 3500, offset: -1024)
        #expect(stored.value == 500 && stored.offset == -1024)
        #expect(stored.value + stored.offset == Float(500) - 1024, "what the shutter always hid a stored image with")
        // Shown inverted, the greatest value is the black one: the offset goes up.
        let inverted = ImageRendering.blackBackground(inverted: true, minimum: 500, maximum: 3500, offset: -1024)
        #expect(inverted.value == 3500 && inverted.offset == 1024)
        #expect(ImageRendering.blackBackground(inverted: true, minimum: 500, maximum: 3500, offset: 0) == (3500, 0))
        #expect(ImageRendering.blackBackground(inverted: false, minimum: -1000, maximum: 3000, offset: 0) == (-1000, 0))

        // The other end is not asked for: reading it may cost a pass over the series.
        var asked: [String] = []
        func least() -> Float { asked.append("minimum"); return 1 }
        func greatest() -> Float { asked.append("maximum"); return 9 }
        _ = ImageRendering.blackBackground(inverted: false, minimum: least(), maximum: greatest(), offset: 0)
        #expect(asked == ["minimum"])
        _ = ImageRendering.blackBackground(inverted: true, minimum: least(), maximum: greatest(), offset: 0)
        #expect(asked == ["minimum", "maximum"])
    }

    @Test func aRenderedImageHasTheSizeAsked() throws {
        var image = (0..<20).map(Float.init)
        let copy = malloc(80)!
        image.withUnsafeBytes { _ = memcpy(copy, $0.baseAddress!, 80) }
        let rendered = try #require(ImageRendering.rotatedImage(copy, ownsSource: true, width: 5, height: 4, xFlipped: true, yFlipped: false,
                                                                scaledWidth: 10, scaledHeight: 8, rotation: 90, outputWidth: 8, outputHeight: 10,
                                                                background: -5, backgroundOffset: 0))
        free(rendered)
    }

    @Test func aPanTurnedByAQuarterKeepsItsWholePixels() {
        for quarter: Float in [90, 180, 270] {
            let turned = ImagePlaneCoordinates.rotate(CGPoint(x: 21, y: -13), around: .zero,
                                                      angle: -quarter * ImagePlaneCoordinates.degreesToRadians)
            for offset in [25 - turned.y, 35 + turned.x, turned.x - 30, -turned.y - 40] {
                #expect(ImagePlaneCoordinates.cInt(ImagePlaneCoordinates.wholePixels(offset)) == Int32(offset.rounded()))
            }
        }
        #expect(ImagePlaneCoordinates.wholePixels(5.9999994) == 6 && ImagePlaneCoordinates.wholePixels(-35.9999994) == -36)
        #expect(ImagePlaneCoordinates.wholePixels(5.5) == 5.5 && ImagePlaneCoordinates.wholePixels(-7.98) == -7.98)
        #expect(ImagePlaneCoordinates.wholePixels(.nan).isNaN && ImagePlaneCoordinates.wholePixels(.infinity) == .infinity)
    }
}
