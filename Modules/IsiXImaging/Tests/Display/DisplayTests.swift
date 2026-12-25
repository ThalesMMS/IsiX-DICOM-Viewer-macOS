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

/// The display image's rules on their own. The comparison with the
/// Objective-C they replaced, bit for bit, is tests/test-dcmpix-display.py.
struct ShutterMaskTests {
    @Test func theRectangleIsHeldInsideAndRounded() {
        #expect(ShutterMask.heldRect(CGRect(x: -2.4, y: 3.5, width: 10.6, height: 100), width: 8, height: 20)
                == CGRect(x: 0, y: 4, width: 8, height: 16))
    }

    /// An origin and a size that both end in a half, against the bottom and
    /// the right edge: both rounded up, the rectangle left the picture.
    @Test func aRectangleFromAHalfPixelStaysInThePicture() {
        for (rect, held) in [
            (CGRect(x: 100, y: 10.5, width: 300, height: 501.5), CGRect(x: 100, y: 11, width: 300, height: 501)),
            (CGRect(x: 10.5, y: 100, width: 501.5, height: 200), CGRect(x: 11, y: 100, width: 501, height: 200)),
            (CGRect(x: 10.5, y: 20.5, width: 900, height: 900), CGRect(x: 11, y: 21, width: 501, height: 491)),
            (CGRect(x: 511.5, y: 511.5, width: 0.5, height: 0.5), CGRect(x: 512, y: 512, width: 0, height: 0)),
        ] {
            #expect(ShutterMask.heldRect(rect, width: 512, height: 512) == held)
        }
        // Drawn: the last row and the last column are kept, and what is above and left of the rectangle is hidden.
        let bottom = ShutterMask.heldRect(CGRect(x: 1, y: 1.5, width: 2, height: 2.5), width: 4, height: 4)
        #expect(kept(bottom) == [0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 1, 0])
        let right = ShutterMask.heldRect(CGRect(x: 1.5, y: 1, width: 2.5, height: 2), width: 4, height: 4)
        #expect(kept(right) == [0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 0, 0])
    }

    /// A mask given a rectangle that was not held: only the part of it in the picture is kept.
    @Test func aRectangleLargerThanThePictureKeepsItsPart() {
        #expect(kept(CGRect(x: 2, y: 1, width: 10, height: 1)) == [0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(kept(CGRect(x: 1, y: 3, width: 1, height: 400)) == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0])
        #expect(kept(CGRect(x: -3, y: -2, width: 5, height: 3)) == [1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(kept(CGRect(x: -500, y: -500, width: 5000, height: 5000)) == [UInt8](repeating: 1, count: 16))
        for nothing in [CGRect(x: 9, y: 0, width: 4, height: 4), CGRect(x: 0, y: 4, width: 4, height: 4),
                        CGRect(x: 0, y: -9, width: 4, height: 4), CGRect(x: CGFloat.nan, y: 0, width: 4, height: 4)] {
            #expect(kept(nothing) == [UInt8](repeating: 0, count: 16))
        }
    }

    /// The pixels of a 4 × 4 picture that `rect` keeps, the same ones in grey and in colour.
    private func kept(_ rect: CGRect) -> [UInt8] {
        var grey = [UInt8](repeating: 1, count: 4 * 4), colour = [UInt8](repeating: 1, count: 4 * 4 * 4)
        grey.withUnsafeMutableBufferPointer {
            ShutterMask.maskGrey($0.baseAddress!, width: 4, height: 4, rect: rect, black: 0,
                                 circleCentre: .zero, circleRadius: 0, polygon: nil, polygonCount: 0)
        }
        colour.withUnsafeMutableBytes { ShutterMask.maskColour($0.baseAddress!, width: 4, height: 4, rect: rect) }
        #expect(colour == grey.flatMap { [$0, $0, $0, $0] })
        return grey
    }

    @Test func outsideTheRectangleIsBlack() {
        var picture = [UInt8](repeating: 9, count: 16)
        picture.withUnsafeMutableBufferPointer {
            ShutterMask.maskGrey($0.baseAddress!, width: 4, height: 4, rect: CGRect(x: 1, y: 1, width: 2, height: 2), black: 3,
                                 circleCentre: .zero, circleRadius: 0, polygon: nil, polygonCount: 0)
        }
        #expect(picture == [3, 3, 3, 3, 3, 9, 9, 3, 3, 9, 9, 3, 3, 3, 3, 3])
        var colour = [UInt8](repeating: 7, count: 4 * 4 * 4)
        colour.withUnsafeMutableBytes {
            ShutterMask.maskColour($0.baseAddress!, width: 4, height: 4, rect: CGRect(x: 3, y: 3, width: 1, height: 1))
        }
        #expect(colour.filter { $0 == 7 }.count == 4 && Array(colour[60..<64]) == [7, 7, 7, 7])
    }

    @Test func aPolygonHasItsLeftEdgeAndNotItsRight() {
        let square = [CGPoint(x: 1, y: 1), CGPoint(x: 3, y: 1), CGPoint(x: 3, y: 3), CGPoint(x: 1, y: 3)]
        square.withUnsafeBufferPointer { p in
            #expect(ShutterMask.contains(p.baseAddress!, count: 4, x: 1, y: 1))
            #expect(ShutterMask.contains(p.baseAddress!, count: 4, x: 2, y: 2))
            #expect(!ShutterMask.contains(p.baseAddress!, count: 4, x: 3, y: 2))
            #expect(!ShutterMask.contains(p.baseAddress!, count: 4, x: 2, y: 3))
        }
    }

    /// The polygon is filled by rows: the pixels it keeps are the ones `contains` finds inside.
    @Test func aPolygonKeepsThePixelsItContains() {
        let width = 40, height = 30
        let polygons: [(name: String, points: [CGPoint])] = [
            ("convex", [CGPoint(x: 5, y: 3), CGPoint(x: 30, y: 6), CGPoint(x: 34, y: 25), CGPoint(x: 8, y: 22)]),
            ("on the pixels", [CGPoint(x: 4, y: 4), CGPoint(x: 20, y: 4), CGPoint(x: 20, y: 20), CGPoint(x: 4, y: 20)]),
            ("between the pixels", [CGPoint(x: 4.5, y: 4.5), CGPoint(x: 20.25, y: 3.75), CGPoint(x: 27.1, y: 20.5), CGPoint(x: 3.3, y: 19.9)]),
            ("concave", [CGPoint(x: 2, y: 2), CGPoint(x: 12, y: 20), CGPoint(x: 20, y: 5), CGPoint(x: 28, y: 20), CGPoint(x: 38, y: 2),
                         CGPoint(x: 33, y: 28), CGPoint(x: 6, y: 28)]),
            ("crossing itself", [CGPoint(x: 20, y: 1), CGPoint(x: 29, y: 28), CGPoint(x: 5, y: 11), CGPoint(x: 35, y: 11), CGPoint(x: 11, y: 28)]),
            ("a bow", [CGPoint(x: 3, y: 3), CGPoint(x: 36, y: 26), CGPoint(x: 36, y: 3), CGPoint(x: 3, y: 26)]),
            ("leaving the image", [CGPoint(x: -15, y: 12), CGPoint(x: 18, y: -20), CGPoint(x: 60, y: 14), CGPoint(x: 22, y: 50)]),
            ("around the image", [CGPoint(x: -5, y: -5), CGPoint(x: 90, y: -5), CGPoint(x: 90, y: 90), CGPoint(x: -5, y: 90)]),
            ("beside the image", [CGPoint(x: 50, y: 5), CGPoint(x: 70, y: 5), CGPoint(x: 60, y: 25)]),
            ("closed by its first point", [CGPoint(x: 5, y: 5), CGPoint(x: 30, y: 9), CGPoint(x: 12, y: 27), CGPoint(x: 5, y: 5)]),
            ("a line", [CGPoint(x: 5, y: 5), CGPoint(x: 30, y: 25)]),
            ("a point that is not a number", [CGPoint(x: 5, y: 5), CGPoint(x: CGFloat.nan, y: 15), CGPoint(x: 30, y: 25), CGPoint(x: 30, y: CGFloat.nan)]),
            ("no points", []),
        ]
        // Quarters of a pixel, in and around the image: the same ones every time.
        let scattered = (0..<40).map { n in
            (name: "scattered", points: (0..<3 + n % 7).map { i in
                CGPoint(x: Double((n * 61 + i * i * 97 + i * 29) % 241 - 40) / 4, y: Double((n * 83 + i * i * 53 + i * 71) % 201 - 40) / 4)
            })
        }
        for polygon in polygons + scattered {
            var picture = [UInt8](repeating: 200, count: width * height), expected = picture
            // An empty array has no address of its own points to give; the shutter has one.
            (polygon.points + [.zero]).withUnsafeBufferPointer { points in
                let first = points.baseAddress!, count = polygon.points.count
                for i in expected.indices where !ShutterMask.contains(first, count: count, x: Float(i % width), y: Float(i / width)) {
                    expected[i] = 3
                }
                picture.withUnsafeMutableBufferPointer {
                    ShutterMask.maskGrey($0.baseAddress!, width: width, height: height, rect: CGRect(x: 0, y: 0, width: width, height: height),
                                         black: 3, circleCentre: .zero, circleRadius: 0, polygon: first, polygonCount: count)
                }
            }
            #expect(picture == expected, "\(polygon.name): \(polygon.points)")
        }
    }

    @Test func aCircleKeepsItsInside() {
        var picture = [UInt8](repeating: 1, count: 11 * 11)
        picture.withUnsafeMutableBufferPointer {
            ShutterMask.eraseOutsideCircle($0.baseAddress!, width: 11, height: 11, cx: 5, cy: 5, radius: 4, black: 0)
        }
        #expect(picture[5 * 11 + 5] == 1 && picture[0] == 0 && picture[5 * 11 + 10] == 0 && picture[1 * 11 + 1] == 0)
        var untouched = [UInt8](repeating: 1, count: 4)
        untouched.withUnsafeMutableBufferPointer {
            ShutterMask.eraseOutsideCircle($0.baseAddress!, width: 2, height: 2, cx: 5, cy: 0, radius: 1, black: 0)
        }
        #expect(untouched == [1, 1, 1, 1])
    }

    /// The pixels the circle and the polygon keep, for an image rendered from
    /// the stored values: the ones the 8-bit picture does not blacken.
    @Test func theShapesKeepWhatTheScreenKeeps() throws {
        let width = 24, height = 20
        let triangle = [CGPoint(x: 12, y: 2), CGPoint(x: 21, y: 17), CGPoint(x: 3, y: 17)]
        let cases: [(centre: CGPoint, radius: Int, polygon: [CGPoint]?)] = [
            (CGPoint(x: 12, y: 10), 7, nil), (.zero, 0, triangle), (CGPoint(x: 12, y: 10), 7, triangle),
        ]
        for shutter in cases {
            // What the screen draws: a picture with no black of its own, under the whole image as rectangle.
            var picture = [UInt8](repeating: 200, count: width * height)
            let mask: [UInt8]? = picture.withUnsafeMutableBufferPointer { screen in
                func masks(_ polygon: UnsafePointer<CGPoint>?) -> [UInt8]? {
                    ShutterMask.maskGrey(screen.baseAddress!, width: width, height: height, rect: CGRect(x: 0, y: 0, width: width, height: height),
                                         black: 0, circleCentre: shutter.centre, circleRadius: shutter.radius,
                                         polygon: polygon, polygonCount: shutter.polygon?.count ?? 0)
                    return ShutterMask.shapeMask(width: width, height: height, circleCentre: shutter.centre, circleRadius: shutter.radius,
                                                 polygon: polygon, polygonCount: shutter.polygon?.count ?? 0)
                }
                guard let polygon = shutter.polygon else { return masks(nil) }
                return polygon.withUnsafeBufferPointer { masks($0.baseAddress) }
            }
            let kept = try #require(mask)
            #expect(kept == picture.map { $0 == 0 ? 0 : 1 }, "radius \(shutter.radius), polygon \(shutter.polygon?.count ?? 0)")
            #expect(kept.contains(0) && kept.contains(1), "a part is hidden, a part is kept")
        }
        // With neither a circle nor a polygon there is nothing to add to the rectangle.
        #expect(ShutterMask.shapeMask(width: width, height: height, circleCentre: .zero, circleRadius: 0, polygon: nil, polygonCount: 0) == nil)
    }
}

struct ThumbnailIconTests {
    @Test func theLongestSideIsThePreviewSize() {
        #expect(ThumbnailIcon.size(width: 136, height: 68) == (68, 34))
        #expect(ThumbnailIcon.size(width: 30, height: 60) == (34, 68))
    }

    @Test func greyIsWindowedInIntegers() {
        let image: [Float] = [-10, 0, 50, 100, 200, 99]
        var icon = [UInt8](repeating: 0, count: 68 * 68)
        image.withUnsafeBytes { source in
            icon.withUnsafeMutableBufferPointer {
                ThumbnailIcon.draw(source.baseAddress!, into: $0.baseAddress!, width: 6, height: 1, iconWidth: 68, level: 50, window: 100,
                                   isRGB: false)
            }
        }
        // 6 pixels over 68: each is drawn about 11 times.
        #expect(icon[0] == 0 && icon[12] == 0 && icon[23] == 127 && icon[34] == 255 && icon[46] == 255 && icon[67] == 252)
        ThumbnailIcon.invert(&icon, count: 1)
        #expect(icon[0] == 255)
    }

    private func icon(_ image: [Float], side: Int, level: Float, window: Float) -> [UInt8] {
        var icon = [UInt8](repeating: 0, count: 68 * 68)
        image.withUnsafeBytes {
            ThumbnailIcon.draw($0.baseAddress!, into: &icon, width: Int32(side), height: Int32(side), iconWidth: 68, level: level,
                               window: window, isRGB: false)
        }
        return icon
    }

    /// The thumbnail in whole numbers, as a CT or an MR has always had it.
    private func wholeNumberIcon(_ image: [Float], side: Int, level: Int, window: Int) -> [UInt8] {
        let low = level - window / 2, high = max(level + window / 2, low + 1), ratio = Float(side) / 68
        return (0..<68 * 68).map { i in
            let value = min(max(Int(image[side * Int(ratio * Float(i / 68)) + Int(Float(i % 68) * ratio)]), low), high)
            return UInt8((value - low) * 255 / (high - low))
        }
    }

    @Test(arguments: [Float(0.003), 1, 3.5, 7]) func aMapOfFractionsHasItsShades(top: Float) {
        let ramp = (0..<128 * 128).map { Float($0) * top / Float(128 * 128 - 1) }
        let shades = Set(icon(ramp, side: 128, level: top / 2, window: top))
        #expect(shades.count >= 60 && shades.min() == 0 && shades.max()! >= 250, "0 to \(top) has \(shades.count) shades")
        // In whole numbers, as they were drawn, they are lost.
        #expect(Set(wholeNumberIcon(ramp, side: 128, level: Int(top / 2), window: Int(top))).count < 10)
    }

    @Test func otherImagesAreDrawnInWholeNumbers() {
        let ramp = (0..<128 * 128).map { Float($0) * 2000 / Float(128 * 128 - 1) }
        #expect(icon(ramp, side: 128, level: 1000, window: 2000) == wholeNumberIcon(ramp, side: 128, level: 1000, window: 2000))
        // Whole values through a narrow window, as a brain CT.
        let counts = (0..<128 * 128).map { Float(($0 * 37) % 300 - 100) }
        for (level, window) in [(40, 80), (5, 1), (0, 255)] {
            #expect(icon(counts, side: 128, level: Float(level), window: Float(window))
                == wholeNumberIcon(counts, side: 128, level: level, window: window), "window \(level)/\(window)")
        }
    }

    @Test func aWindowWithoutWidthOrNotFiniteDraws() {
        var ramp = (0..<128 * 128).map { Float($0) / Float(128 * 128 - 1) }
        (ramp[0], ramp[2], ramp[4]) = (.nan, .infinity, -.infinity)
        for level in [0, 0.5, Float.nan, .infinity, -.infinity] {
            for window in [0, 1, -1, 1000, Float.nan, .infinity, -.infinity, .leastNonzeroMagnitude] {
                #expect(icon(ramp, side: 128, level: level, window: window).count == 68 * 68)
            }
        }
    }
}

/// The window of an object whose VOI LUT Function is SIGMOID.
struct SigmoidWindowTests {
    private let level: Float = 2048, width: Float = 1024

    private func drawn(_ values: [Float]) -> [UInt8] {
        var picture = [UInt8](repeating: 0, count: values.count)
        SigmoidWindow.table.withUnsafeBytes {
            WindowRendering.throughTable(values, into: &picture, width: values.count, height: 1, level: level,
                                         window: width * SigmoidWindow.span, table: $0.bindMemory(to: Float.self).baseAddress!, threads: 1)
        }
        return picture
    }

    @Test func theCurveKeepsContrastPastTheEdgesOfTheWindow() {
        #expect(drawn([1536, 2048, 2304, 2560]) == [30, 128, 186, 225])
        #expect(drawn([-10000, 0, 4096, 65535]) == [0, 0, 255, 255])
        let ramp = (0..<4096).map(Float.init)
        for (value, shade) in zip(ramp, drawn(ramp)) {
            let curve = 255 / (1 + exp(-4 * Double(value - level) / Double(width)))
            #expect(abs(Double(shade) - curve) <= 1, "\(value) is \(shade), not \(curve)")
        }
    }

    @Test func theThumbnailIsDrawnThroughTheSameCurve() {
        // A ramp of rows as wide as the thumbnail: every pixel is sampled.
        let side = 68, image = (0..<side * side).map { Float($0) }
        var icon = [UInt8](repeating: 0, count: side * side)
        SigmoidWindow.table.withUnsafeBytes {
            ThumbnailIcon.drawGrey(image, into: &icon, width: side, height: side, iconWidth: side, level: level,
                                   window: width * SigmoidWindow.span, table: $0.bindMemory(to: Float.self).baseAddress!)
        }
        #expect(icon == drawn(image))
    }
}

struct ThickSlabReductionTests {
    @Test func aSlabIsReducedWhereItsSlicesAreIntoABufferOfItsOwn() {
        // 1000 pixels of five slices whose values are not integers, shared out among workers that do not divide them.
        let count = 1000
        let slices: [[Float]] = (0..<5).map { z in (0..<count).map { Float($0 % 37) * 0.3 - Float(z) * 1.7 + Float(($0 * (z + 3)) % 11) / 7 } }
        let before = slices
        for mode in [ThickSlabReduction.mean, ThickSlabReduction.maximum, ThickSlabReduction.minimum] {
            for others in [[1], [1, 2, 3, 4], [4, 2]] {
                // What computeThickSlab does: the current image copied, folded with the others in order, the mean divided.
                var expected = slices[0]
                expected.withUnsafeMutableBufferPointer { result in
                    for other in others {
                        slices[other].withUnsafeBufferPointer {
                            ThickSlabReduction.fold(into: result.baseAddress!, count: count, slices: [$0.baseAddress!], mode: mode, workers: 1)
                        }
                    }
                    if mode == ThickSlabReduction.mean { ThickSlabReduction.divide(result.baseAddress!, count: count, by: Float(others.count + 1)) }
                }
                var pointers: [UnsafeMutablePointer<Float>] = []
                for slice in slices {
                    let pointer = UnsafeMutablePointer<Float>.allocate(capacity: count)
                    pointer.update(from: slice, count: count)
                    pointers.append(pointer)
                }
                let read: [UnsafePointer<Float>] = others.map { (index: Int) in UnsafePointer<Float>(pointers[index]) }
                let reduced = ThickSlabReduction.slab(of: UnsafePointer<Float>(pointers[0]), count: count, slices: read, mode: mode, workers: 7)
                #expect(reduced.length == count * MemoryLayout<Float>.size)
                let made = [Float](UnsafeBufferPointer(start: reduced.bytes.assumingMemoryBound(to: Float.self), count: count))
                #expect(made.map { $0.bitPattern } == expected.map { $0.bitPattern }, "mode \(mode), slices \(others)")
                // The slices are read, never written.
                for (pointer, slice) in zip(pointers, before) {
                    #expect([Float](UnsafeBufferPointer(start: pointer, count: count)) == slice)
                    pointer.deallocate()
                }
            }
        }
        // No other slice: the image itself, in a buffer of its own.
        var alone: [Float] = [3, -1, 0.5]
        let copy: NSData = alone.withUnsafeMutableBufferPointer { buffer in
            ThickSlabReduction.slab(of: UnsafePointer<Float>(buffer.baseAddress!), count: 3, slices: [], mode: 1, workers: 4)
        }
        #expect([Float](UnsafeBufferPointer(start: copy.bytes.assumingMemoryBound(to: Float.self), count: 3)) == [3, -1, 0.5])
    }

    /// NaN, the infinities and zeros of both signs come out of a slab as vDSP's
    /// operations, the ones computeThickSlab calls, make them: NaN and the sign
    /// of a zero included, which a reduction of its own with `max` and `min`
    /// may decide otherwise. The mean is the sum times the reciprocal of the count.
    @Test func exceptionalSamplesAreReducedAsVDSPReducesThem() {
        let first: [Float] = [.nan, .infinity, -.infinity, -0.0, 0.0, 1, -3, 8, .infinity, -0.0]
        let next: [Float] = [2, 3, 4, 0.0, -0.0, .nan, .infinity, -.infinity, -.infinity, -0.0]
        let count = first.count
        for mode in [ThickSlabReduction.mean, ThickSlabReduction.maximum, ThickSlabReduction.minimum] {
            var expected = [Float](repeating: 0, count: count)
            first.withUnsafeBufferPointer { a in next.withUnsafeBufferPointer { b in expected.withUnsafeMutableBufferPointer { out in
                switch mode {
                case ThickSlabReduction.maximum: vDSP_vmax(a.baseAddress!, 1, b.baseAddress!, 1, out.baseAddress!, 1, vDSP_Length(count))
                case ThickSlabReduction.minimum: vDSP_vmin(a.baseAddress!, 1, b.baseAddress!, 1, out.baseAddress!, 1, vDSP_Length(count))
                default:
                    vDSP_vadd(a.baseAddress!, 1, b.baseAddress!, 1, out.baseAddress!, 1, vDSP_Length(count))
                    var inverse: Float = 1.0 / 2
                    vDSP_vsmul(out.baseAddress!, 1, &inverse, out.baseAddress!, 1, vDSP_Length(count))
                }
            } } }
            // Shared out among workers that do not divide the samples, as the bridge and computeThickSlab share them.
            let reduced = first.withUnsafeBufferPointer { a in next.withUnsafeBufferPointer { b in
                ThickSlabReduction.slab(of: a.baseAddress!, count: count, slices: [b.baseAddress!], mode: mode, workers: 3)
            } }
            let made = [Float](UnsafeBufferPointer(start: reduced.bytes.assumingMemoryBound(to: Float.self), count: count))
            for index in 0..<count {
                #expect(made[index].bitPattern == expected[index].bitPattern || (made[index].isNaN && expected[index].isNaN),
                        "mode \(mode), sample \(index): \(made[index]), vDSP's \(expected[index])")
            }
        }
    }

    @Test func slicesAreFoldedByMode() {
        let a: [Float] = [1, 5, 3], b: [Float] = [4, 2, 6]
        for (mode, expected) in [(ThickSlabReduction.maximum, [Float](arrayLiteral: 4, 5, 6)), (ThickSlabReduction.minimum, [1, 2, 3]),
                                 (ThickSlabReduction.mean, [2.5, 3.5, 4.5])] {
            var result: [Float] = [1, 5, 3]
            a.withUnsafeBufferPointer { _ in
                b.withUnsafeBufferPointer { other in
                    result.withUnsafeMutableBufferPointer {
                        ThickSlabReduction.fold(into: $0.baseAddress!, count: 3, slices: [other.baseAddress!], mode: mode, workers: 5)
                        if mode == ThickSlabReduction.mean { ThickSlabReduction.divide($0.baseAddress!, count: 3, by: 2) }
                    }
                }
            }
            #expect(result == expected)
        }
    }

    @Test func colourBytesAreFoldedOneByOne() {
        let a = [UInt8](0..<23).map { $0 * 3 }, b = [UInt8](0..<23).map { 60 - $0 * 2 }
        var r = [UInt8](repeating: 0, count: 24)
        a.withUnsafeBytes { x in b.withUnsafeBytes { y in r.withUnsafeMutableBytes {
            ThickSlabReduction.foldBytes(x.baseAddress!, y.baseAddress!, into: $0.baseAddress!, pixels: 5, keepLarger: true)
        } } }
        #expect(Array(r[0..<20]) == (0..<20).map { Swift.max(a[$0], b[$0]) } && r[20] == 0)
    }

    @Test func aValueIsReadThroughTheSlab() {
        let current: [Float] = [10, 20], next: [Float] = [30, 0]
        current.withUnsafeBufferPointer { c in next.withUnsafeBufferPointer { n in
            #expect(ThickSlabReduction.value(at: 0, current: c.baseAddress!, neighbours: [n.baseAddress!], mode: 1, isRGB: false) == 20)
            #expect(ThickSlabReduction.value(at: 1, current: c.baseAddress!, neighbours: [n.baseAddress!], mode: 3, isRGB: false) == 0)
            #expect(ThickSlabReduction.value(at: 1, current: c.baseAddress!, neighbours: nil, mode: 2, isRGB: false) == 20)
        } }
    }

    @Test func colourReadingsFollowTheProjectedBytesInEitherDirection() {
        // In little-endian ARGB storage the first white pixel is a NaN
        // when misread as a float. The second pixel has mixed extrema.
        let first = [Float(bitPattern: 0xffffffff), Float(bitPattern: 0x0a0af0ff)]
        let last = [Float(bitPattern: 0x323232ff), Float(bitPattern: 0x14c81400)]
        let cases: [(Int, [UInt8])] = [
            (1, [255, 153, 153, 153, 128, 130, 105, 15]),
            (2, [255, 255, 255, 255, 255, 240, 200, 20]),
            (3, [255, 50, 50, 50, 0, 20, 10, 10])
        ]
        first.withUnsafeBufferPointer { a in last.withUnsafeBufferPointer { b in
            for (start, end) in [(a.baseAddress!, b.baseAddress!), (b.baseAddress!, a.baseAddress!)] {
                for (mode, expected) in cases {
                    let samples = ThickSlabReduction.Samples(first: start, rest: [end], mode: mode)
                    var bytes = [UInt8](repeating: 0, count: 8)
                    bytes.withUnsafeMutableBytes { samples.renderColour(into: $0.baseAddress!, pixels: 2) }
                    #expect(bytes == expected)
                    for i in 0..<2 {
                        let rgb = samples.rgb(at: i)
                        let channels = expected[(4 * i + 1)...(4 * i + 3)].map(Int.init)
                        #expect([rgb.red, rgb.green, rgb.blue] == channels)
                        let value = ThickSlabReduction.value(at: i, current: start, neighbours: [end], mode: mode, isRGB: true)
                        #expect(value == Float(channels.reduce(0, +)) / 3)
                    }
                }
            }
            #expect(ThickSlabReduction.value(at: 0, current: a.baseAddress!, neighbours: nil, mode: 0, isRGB: true) == 255)
            let planes = Array(repeating: a.baseAddress!, count: Int(Int16.max) - 1)
            #expect(ThickSlabReduction.value(at: 0, current: b.baseAddress!, neighbours: planes, mode: 1, isRGB: true) == 255)
        } }
    }
}

struct ColourChannelsTests {
    @Test func greyAndColourChange() {
        let argb: [UInt8] = [255, 10, 20, 31, 0, 1, 2, 3]
        var grey = [Float](repeating: -1, count: 2)
        argb.withUnsafeBufferPointer { s in grey.withUnsafeMutableBufferPointer {
            ColourChannels.grey(fromARGB: s.baseAddress!, into: $0.baseAddress!, count: 2, mode: 3)
        } }
        #expect(grey == [Float(61.0 / 3.0), 2])
        var pixels: [Float] = [0, 100, 50, 200]
        pixels.withUnsafeMutableBufferPointer {
            ColourChannels.toARGB($0.baseAddress!, width: 2, height: 2, mode: 1, level: 100, window: 200)
            ColourChannels.fillAlpha(UnsafeMutableRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: 4)
        }
        let bytes = pixels.withUnsafeBytes { Array($0) }
        #expect(bytes[1] == 0 && bytes[3] == 0 && bytes[6] == 128 && bytes[4] == 42)
    }

    @Test(arguments: [(Float(2.5), Float(5)), (1.25, 2.5), (0.5, 1), (40, 400)])
    func colourIsWhatANarrowWindowShows(level: Float, window: Float) {
        // Eighths of the window, from its bottom to its top, and past both.
        let samples = [-0.25, 0, 0.125, 0.25, 0.5, 0.625, 0.75, 0.9, 1, 1.5].map { level + window * Float($0 - 0.5) }
        var pixels = samples
        pixels.withUnsafeMutableBufferPointer {
            ColourChannels.toARGB($0.baseAddress!, width: 5, height: 2, mode: 3, level: level, window: window)
        }
        let bytes = pixels.withUnsafeBytes { Array($0) }
        for (i, sample) in samples.enumerated() {
            let shown = min(max((sample - (level - window / 2)) / window * 255, 0), 255)
            for channel in 1...3 { #expect(abs(Float(bytes[i * 4 + channel]) - shown) <= 1, "\(sample) in \(level)/\(window)") }
        }
        // A MONOCHROME1 image: the same shades inverted, in the channel written alone.
        var inverted = samples
        inverted.withUnsafeMutableBufferPointer {
            ColourChannels.toARGB($0.baseAddress!, width: 5, height: 2, mode: 2, level: level, window: window, inverted: true)
        }
        let negative = inverted.withUnsafeBytes { Array($0) }
        for i in samples.indices { #expect(Array(negative[(i * 4)..<(i * 4 + 4)]) == [0, 0, 0, 255 - bytes[i * 4 + 3]]) }
    }

    @Test(arguments: [(40, 400), (127, 256), (300, 1501), (-7, 3)])
    func wholeWindowsGiveWhatTheyGave(level: Int, window: Int) {
        let samples = (0..<64).map { Float(level) + Float($0 - 32) * Float(window) / 50 }
        var pixels = samples, eight = [UInt8](repeating: 0, count: 64)
        pixels.withUnsafeMutableBufferPointer {
            ColourChannels.toARGB($0.baseAddress!, width: 8, height: 8, mode: 0, level: level, window: window)
        }
        // The limits the selector has always used: whole numbers.
        let low = Float(level - window / 2), high = Float(level + window / 2)
        samples.withUnsafeBufferPointer { from in eight.withUnsafeMutableBufferPointer { to in
            WindowRendering.linear(from.baseAddress!, into: to.baseAddress!, width: 8, height: 8, level: (low + high) / 2, window: high - low)
        } }
        let bytes = pixels.withUnsafeBytes { Array($0) }
        #expect((0..<64).map { bytes[$0 * 4 + 1] } == eight)
        #expect((0..<64).allSatisfy { bytes[$0 * 4] == 0 && bytes[$0 * 4 + 2] == 0 && bytes[$0 * 4 + 3] == 0 })
    }
}

struct DisplayWindowRangeTests {
    @Test func storedBitsGiveTheLastResortWindow() {
        let unsigned = DisplayWindowRange.storedRange(bitsStored: 12, bitsAllocated: 16, isSigned: false, slope: 1, intercept: -1024)
        #expect(unsigned?.level == 1023.5 && unsigned?.width == 4095)
        let narrow = DisplayWindowRange.storedRange(bitsStored: 1, bitsAllocated: 8, isSigned: false, slope: 0.1, intercept: 0)
        #expect(narrow?.width == 1)
        #expect(DisplayWindowRange.storedRange(bitsStored: 12, bitsAllocated: 16, isSigned: true, slope: .nan, intercept: 0) == nil)
        #expect(!DisplayWindowRange.isUsableStoredWindow(level: 40, width: 0))
        #expect(!DisplayWindowRange.isUsableFrameRange(level: 40, width: -1))
    }

    @Test func largePicturesAreRedrawnSmaller() {
        #expect(DisplayWindowRange.resizedSize(CGSize(width: 512, height: 900), pixelWidth: 256, pixelHeight: 256) == nil)
        #expect(DisplayWindowRange.resizedSize(CGSize(width: 2000, height: 1500), pixelWidth: 256, pixelHeight: 200)
                == CGSize(width: 1333, height: 1000))
        #expect(DisplayWindowRange.resizedSize(CGSize(width: 600, height: 520), pixelWidth: 700, pixelHeight: 600) == nil)
    }
}
