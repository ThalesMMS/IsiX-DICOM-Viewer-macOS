//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation
import Testing
@testable import IsiXImaging

@Suite struct ViewGeometryTests {

    @Test func openingFramesTheContentOnlyWhenItZoomsIn() {
        let full = Double(ViewTransform.fitScale(viewSize: CGSize(width: 512, height: 512), width: 512, height: 512,
                                                 pixelRatio: 1, rotation: 0, fallback: 1))
        #expect(full == 1)
        // Content of half the image: twice the full fit.
        let half = CGRect(x: 128, y: 128, width: 256, height: 256)
        #expect(ViewTransform.openingScale(content: half, viewport: CGSize(width: 512, height: 512), pixelRatio: 1,
                                           rotation: 0, fullFit: full) == 2)
        // Never more than three times the full fit.
        let small = CGRect(x: 250, y: 250, width: 12, height: 12)
        #expect(ViewTransform.openingScale(content: small, viewport: CGSize(width: 512, height: 512), pixelRatio: 1,
                                           rotation: 0, fullFit: full) == 3)
        // Within 5 % of the full fit, or no content: the full fit instead.
        let almost = CGRect(x: 5, y: 5, width: 500, height: 500)
        #expect(ViewTransform.openingScale(content: almost, viewport: CGSize(width: 512, height: 512), pixelRatio: 1,
                                           rotation: 0, fullFit: full) == nil)
        #expect(ViewTransform.openingScale(content: .zero, viewport: CGSize(width: 512, height: 512), pixelRatio: 1,
                                           rotation: 0, fullFit: full) == nil)
        // The pan centres the content.
        let origin = ViewTransform.openingOrigin(content: CGRect(x: 0, y: 0, width: 256, height: 256), width: 512, height: 512,
                                                 scale: 2, pixelRatio: 1)
        #expect(origin.x == 256 && origin.y == -256)
    }

    /// 100 mm of the image are 100 mm of the screen, whatever pixels a point has.
    @Test func thePhysicalSizeCountsThePixelsOfAPoint() {
        /// The millimetres of the screen that `length` mm of the image cover: its pixels at the
        /// scale, `density` of them in a point.
        func shown(_ length: Double, spacing: Double, millimetres: CGSize, points: CGSize, density: CGFloat) -> Double {
            let scale = ViewTransform.physicalScale(pixelSpacing: spacing, screenMillimetres: millimetres, screenPoints: points, backingScale: density)
            return length / spacing * scale / Double(density) * Double(millimetres.width / points.width)
        }
        // A screen without Retina; one of 0.2 mm a point; the same panel at a scaled resolution, with
        // more points on it and the window still drawn at 2.
        for (millimetres, points, density) in [(CGSize(width: 530, height: 301), CGSize(width: 1920, height: 1080), CGFloat(1)),
                                               (CGSize(width: 302.4, height: 196.4), CGSize(width: 1512, height: 982), 2),
                                               (CGSize(width: 302.4, height: 196.4), CGSize(width: 1800, height: 1169), 2)] {
            for spacing in [0.143, 0.2, 0.977] {
                #expect(abs(shown(100, spacing: spacing, millimetres: millimetres, points: points, density: density) - 100) < 1e-9)
            }
        }
        // Density 1 and an unknown one: the millimetres of a point, as before.
        let screen = CGSize(width: 530, height: 301), points = CGSize(width: 1920, height: 1080)
        for density in [CGFloat(1), 0] {
            #expect(ViewTransform.physicalScale(pixelSpacing: 0.5, screenMillimetres: screen, screenPoints: points, backingScale: density)
                    == 0.5 / Double(screen.width / points.width))
        }
        #expect(abs(ViewTransform.physicalScale(pixelSpacing: 0.2, screenMillimetres: CGSize(width: 302.4, height: 196.4),
                                                screenPoints: CGSize(width: 1512, height: 982), backingScale: 2) - 2) < 1e-9)
    }

    @Test func fitFallsBackWithoutASize() {
        #expect(ViewTransform.fitScale(viewSize: .zero, width: 512, height: 512, pixelRatio: 1, rotation: 0, fallback: 7) == 7)
        #expect(ViewTransform.fitScale(viewSize: CGSize(width: 100, height: 100), width: 0, height: 512, pixelRatio: 1,
                                       rotation: 0, fallback: 7) == 7)
        // A wide image fits by its width; turned a quarter, by its height.
        #expect(ViewTransform.fitScale(viewSize: CGSize(width: 400, height: 400), width: 800, height: 200, pixelRatio: 1,
                                       rotation: 0, fallback: 1) == 0.5)
        #expect(abs(ViewTransform.fitScale(viewSize: CGSize(width: 400, height: 800), width: 800, height: 200, pixelRatio: 1,
                                           rotation: 90, fallback: 1) - 1) < 1e-6)
    }

    @Test func shutterOriginCentresTheShutter() {
        let shutter = CGRect(x: 0, y: 0, width: 100, height: 50)
        #expect(ViewTransform.shutterOrigin(width: 200, height: 100, shutter: shutter, scale: 2, pixelRatio: nil)
                == CGPoint(x: 100, y: -50))
        #expect(ViewTransform.shutterOrigin(width: 200, height: 100, shutter: shutter, scale: 2, pixelRatio: 2)
                == CGPoint(x: 100, y: -100))
    }

    @Test func resizeFactorFollowsTheAreaAndIsBounded() {
        #expect(ViewTransform.resizeFactor(from: CGSize(width: 100, height: 100), to: CGSize(width: 200, height: 200)) == 2)
        #expect(ViewTransform.resizeFactor(from: CGSize(width: 100, height: 100), to: CGSize(width: 50, height: 200)) == 1)
        #expect(ViewTransform.resizeFactor(from: CGSize(width: 100, height: 100), to: .zero) == 0.01)
        #expect(ViewTransform.resizeFactor(from: .zero, to: CGSize(width: 100, height: 100)) == 0.01)
    }

    @Test func tilesFillTheGridRowByRow() {
        let size = CGSize(width: 301, height: 200)
        #expect(ViewTransform.tileFrame(superSize: size, rows: 2, columns: 3, tag: 0) == CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(ViewTransform.tileFrame(superSize: size, rows: 2, columns: 3, tag: 4) == CGRect(x: 100, y: 100, width: 100, height: 100))
    }

    @Test func windowResizeScales() {
        #expect([0, 1, 2, 3, 4, 9].map { ViewTransform.windowResizeScale(tag: $0, width: 640, height: 320) } == [0.25, 0.5, 1, 2, 3, 1])
        #expect(ViewTransform.windowResizeScale(tag: 5, width: 640, height: 320) == 0.5)
    }

    @Test func windowFrameStaysCentredAndOnScreen() {
        let window = CGRect(x: 100, y: 100, width: 600, height: 600)
        let screen = (frame: CGRect(x: 0, y: 0, width: 1000, height: 800), usable: CGRect(x: 0, y: 0, width: 1000, height: 780))
        // Two columns of 300-point views showing a 100-pixel image at 2: each
        // view loses 100 points.
        let frame = ViewTransform.windowFrame(window, viewSize: CGSize(width: 300, height: 600), width: 100, height: 100,
                                              scale: 2, rows: 1, columns: 2, screens: [screen])
        #expect(frame == CGRect(x: 200, y: 300, width: 400, height: 200))
        // Larger than the usable part: limited to it, and centred in it.
        let big = ViewTransform.windowFrame(window, viewSize: CGSize(width: 300, height: 600), width: 1000, height: 1000,
                                            scale: 1, rows: 1, columns: 1, screens: [screen])
        #expect(big.size == CGSize(width: 1000, height: 780))
        #expect(big.midY == 390)
    }

    /// A window of 520 × 560 points whose view shows an image of 512 × 512, resized to `scale` on two screens: the main
    /// one with the menu bar (and a Dock of `dock` points), and one at `other`.
    private func resized(from origin: CGPoint, size: CGSize = CGSize(width: 520, height: 560), to scale: Float,
                         other: CGPoint, dock: CGFloat = 0) -> CGRect {
        let main = (frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), usable: CGRect(x: 0, y: dock, width: 1920, height: 1055 - dock))
        let second = CGRect(origin: other, size: CGSize(width: 1920, height: 1080))
        return ViewTransform.windowFrame(CGRect(origin: origin, size: size), viewSize: CGSize(width: size.width - 8, height: size.height - 48),
                                         width: 512, height: 512, scale: scale, rows: 1, columns: 1,
                                         screens: [main, (frame: second, usable: second)])
    }

    @Test func aWindowResizedOnAnotherScreenStaysThere() {
        // A screen above the main one, and one beside it a little higher: a
        // window that fits keeps its centre.
        for (other, origin) in [(CGPoint(x: 0, y: 1080), CGPoint(x: 400, y: 1200)), (CGPoint(x: 1920, y: 360), CGPoint(x: 2400, y: 800)),
                                (CGPoint(x: -1920, y: -300), CGPoint(x: -1500, y: 0))] {
            let centre = CGPoint(x: origin.x + 260, y: origin.y + 280)
            for scale in [Float(0.25), 1] {
                let frame = resized(from: origin, to: scale, other: other)
                #expect(frame.size == CGSize(width: 8 + 512 * Double(scale), height: 48 + 512 * Double(scale)))
                #expect(CGPoint(x: frame.midX, y: frame.midY) == centre, "\(scale) at \(other)")
            }
        }
        // One that would pass an edge stops there, on the same screen.
        let above = resized(from: CGPoint(x: 10, y: 1100), to: 1.5, other: CGPoint(x: 0, y: 1080))
        #expect(above == CGRect(x: 0, y: 1080, width: 776, height: 816))
        let beside = resized(from: CGPoint(x: 3300, y: 860), to: 1.5, other: CGPoint(x: 1920, y: 360))
        #expect(beside == CGRect(x: 3840 - 776, y: 1440 - 816, width: 776, height: 816))
    }

    @Test func aWindowAsTallAsTheScreenStaysAboveTheDock() {
        let frame = resized(from: CGPoint(x: 400, y: 200), to: 2, other: CGPoint(x: 0, y: 1080), dock: 90)
        #expect(frame == CGRect(x: 144, y: 90, width: 1032, height: 965))
    }

    @Test func alphaTableEnds() {
        #expect(ViewTransform.alphaTable(mode: 0, alpha: 0)[255] == 255)
        #expect(ViewTransform.alphaTable(mode: 0, alpha: -256).allSatisfy { $0 == 0 })
        #expect(ViewTransform.alphaTable(mode: 3, alpha: 256).allSatisfy { $0 == 255 })
        #expect(ViewTransform.alphaTable(mode: 5, alpha: 0).allSatisfy { $0 == 128 })
        #expect(ViewTransform.alphaTable(mode: 1, alpha: 0)[127] == 0)
    }

    /// The part of an image of 512 × 512 a view of `framing` shows at `scale` and `origin`: its centre and its height, in
    /// pixels of the image.
    static func region(_ framing: SavedFraming, scale: Float, origin: (x: Float, y: Float)) -> [Double] {
        let height = framing.pixels.height
        let centre = PlanarPresentation.fusedImagePixel(backing: CGPoint(x: framing.pixels.width / 2, y: height / 2), frame: framing.pixels,
                                                        xFlipped: false, yFlipped: false, scale: scale, rotation: 0,
                                                        origin: CGPoint(x: CGFloat(origin.x), y: CGFloat(origin.y)), image: (width: 512, height: 512, pixelRatio: 1))
        return [centre.x, centre.y, height / Double(scale)]
    }

    @Test func aSeriesSavedInOneViewShowsTheSameRegionInAnotherSizeOrDensity() throws {
        func view(_ width: Double, _ height: Double, density: Double) -> SavedFraming {
            SavedFraming(points: CGSize(width: width, height: height), pixels: CGSize(width: width * density, height: height * density))
        }
        // Half as wide in the same proportion, and the same view on a screen of another density.
        for (from, to) in [(view(1600, 1000, density: 1), view(800, 500, density: 1)), (view(1600, 1000, density: 2), view(1600, 1000, density: 1)),
                           (view(1600, 1000, density: 1), view(1600, 1000, density: 2)), (view(1600, 1000, density: 2), view(800, 500, density: 1))] {
            let scale: Float = 5.5, pan: (x: Float, y: Float) = (400, -150)
            let style = SavedFraming.displayStyle
            let savedScale = try #require(from.saved(scale)), x = try #require(from.saved(pan.x)), y = try #require(from.saved(pan.y))
            let shown = Self.region(to, scale: to.scale(savedScale, displayStyle: style),
                                    origin: (to.offset(x, displayStyle: style), to.offset(y, displayStyle: style)))
            for (a, b) in zip(shown, Self.region(from, scale: scale, origin: pan)) { #expect(abs(a - b) < 0.001) }
            // In the former style the pan stayed as many pixels, and the scale took no notice of the density.
            let former = Self.region(to, scale: to.scale(Float(Double(scale) / 1600000.0.squareRoot()), displayStyle: 3),
                                     origin: (to.offset(pan.x, displayStyle: 3), to.offset(pan.y, displayStyle: 3)))
            #expect(zip(former, shown).contains { abs($0 - $1) > 1 })
        }
        #expect(SavedFraming(points: .zero, pixels: .zero).saved(3) == nil)
    }

    @Test func whatEarlierVersionsSavedIsReadAsItWas() {
        let framing = SavedFraming(points: CGSize(width: 400, height: 900), pixels: CGSize(width: 800, height: 1800))
        #expect(framing.scale(Float(3.0 / 600.0), displayStyle: 3) == 3)
        #expect(framing.scale(0.01, displayStyle: 2) == Float(0.01 * 400.0))
        #expect(framing.scale(4, displayStyle: 1) == 4 && framing.scale(4, displayStyle: nil) == 4)
        for style in [nil, 0, 1, 2, 3] as [Int32?] { #expect(framing.offset(-37.5, displayStyle: style) == -37.5) }
    }

    @Test func petWindowAndSUV() {
        #expect(ViewTransform.window(from: 100, to: 300) == (width: 200, level: 200))
        #expect(ViewTransform.percentOfMaximum(2000, 25) == 500)
        #expect(ViewTransform.suv(5000, weight: 70, dose: 350_000_000, decay: 1) == 1)
        #expect(ViewTransform.blendedSUV(5000, weight: 70, dose: 350_000_000, decay: 0.5) == 2)
    }

    @Test func planesMeetAlongTheCrossProduct() {
        let n1: [Float] = [0, 0, 1], n2: [Float] = [1, 0, 0]
        var u: [Float] = [0, 0, 0]
        PlaneGeometry.twoPlanesDirection(n1: n1, n2: n2, u: &u)
        #expect(u == [0, 1, 0])
        #expect(abs(PlaneGeometry.angle(n1, n2) - Float.pi / 2) < 1e-6)
        #expect(PlaneGeometry.angle(n1, [0, 0, 0]) == Float(Double.pi))
    }

    /// The normals of two oblique series of one plane, their cosines written
    /// with six decimals: the field of the second is turned in the plane.
    static let samePlane: (a: SIMD3<Float>, b: SIMD3<Float>) = {
        func normal(_ cosines: [Double]) -> SIMD3<Float> {
            var o = cosines + [0, 0, 0]
            ImagePlaneGeometry.computeNormal(&o)
            return SIMD3(Float(o[6]), Float(o[7]), Float(o[8]))
        }
        return (normal([1, 0, 0, 0, 0.916715, 0.399541]), normal([0.961624, 0.251519, 0.109622, -0.27437, 0.881536, 0.384208]))
    }()

    @Test func theAngleOfNearlyParallelNormalsIsNearlyZero() {
        func array(_ v: SIMD3<Float>) -> [Float] { [v.x, v.y, v.z] }
        /// The cosine before it is limited, as the arc cosine took it.
        func cosine(_ u: [Float], _ v: [Float]) -> Float {
            func dot(_ u: [Float], _ v: [Float]) -> Float { u[0] * v[0] + u[1] * v[1] + u[2] * v[2] }
            return Float(Double(dot(u, v)) / (Double(dot(u, u)).squareRoot() * Double(dot(v, v)).squareRoot()))
        }
        // As a slice has it, from cosines that differ in the sixth decimal.
        let written = [[0.990766, 0.135581, 0, -0.121965, 0.891269, 0.436766], [0.990766, 0.135583, 0, -0.121967, 0.891269, 0.436766]]
            .map { ImagePlaneGeometry.normalizedOrientation($0)[6...].map { Float($0) } }
        for (a, b) in [(array(Self.samePlane.a), array(Self.samePlane.b)), (written[0], written[1])] {
            #expect(acosf(cosine(a, b)).isNaN)
            // Under the tolerance of parallel planes, 0.01, with which
            // intersect3D_2Planes refuses them.
            #expect(PlaneGeometry.angle(a, b) < 0.001 && PlaneGeometry.angle(b, a) < 0.001)
            #expect(abs(PlaneGeometry.angle(a, b.map { -$0 }) - Float.pi) < 0.001)
        }
        // Every other angle is what it was.
        for (a, b) in [([0.2, -0.3, 0.9], [1, 0.1, 0]), ([1, 2, 3], [-3, 2, 1]), ([0, 0, 1], [0.05, 0, 1])] as [([Float], [Float])] {
            #expect(PlaneGeometry.angle(a, b) == acosf(cosine(a, b)))
        }
        // Finite vectors whose squares no Float holds.
        #expect(PlaneGeometry.angle([1e30, 0, 0], [1e30, 0, 0]) == 0)
        #expect(abs(PlaneGeometry.angle([1e-30, 0, 0], [0, 1e-30, 0]) - Float.pi / 2) < 1e-6)
    }

    @Test func sliceIntersectionCrossesTwoEdgesOrNone() {
        // The image is the plane z = 0, one unit a pixel; the slice is x = 3.
        let normal: [Float] = [0, 0, 0, 0, 0, 0, 1, 0, 0]
        let point: [Float] = [3, 0, 0]
        var sft = [Float](repeating: 0, count: 6)
        PlaneGeometry.sliceIntersection(width: 10, height: 10, normal: Array(normal[6...]), point: point,
                                        toDICOM: { x, y, d in d[0] = x; d[1] = y; d[2] = 0 },
                                        toSlice: { d, s in s[0] = d[0]; s[1] = d[1]; s[2] = d[2] },
                                        into: &sft)
        #expect(sft[0] == 3 && sft[3] == 3)
        #expect(Set([sft[1], sft[4]]) == [0, 10])
        // Beyond the image: no line.
        PlaneGeometry.sliceIntersection(width: 10, height: 10, normal: Array(normal[6...]), point: [30, 0, 0],
                                        toDICOM: { x, y, d in d[0] = x; d[1] = y; d[2] = 0 },
                                        toSlice: { d, s in s[0] = d[0]; s[1] = d[1]; s[2] = d[2] },
                                        into: &sft)
        #expect(sft.allSatisfy { $0 == .infinity })
    }
}
