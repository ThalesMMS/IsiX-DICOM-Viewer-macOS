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
import Testing
@testable import IsiXImaging

@Suite struct MPRPlaneRulesTests {

    @Test func laysOutThePlanesForTheScreenOfTheWindow() {
        let portrait = CGSize(width: 1200, height: 1920), landscape = CGSize(width: 1920, height: 1200)
        func isPortrait(_ window: CGSize?, _ viewer: CGSize?, opening: Bool = false) -> Bool {
            MPRPlaneRules.laysOutForPortrait(windowScreen: window, viewerScreen: viewer, isOpening: opening)
        }
        // The 2D viewer went on to another series, and tells no screen any more.
        #expect(isPortrait(portrait, nil))
        #expect(!isPortrait(landscape, nil))
        // The window was moved to another screen than the 2D viewer's.
        #expect(isPortrait(portrait, landscape))
        #expect(!isPortrait(landscape, portrait))
        // At the opening the window is not on its screen yet.
        #expect(isPortrait(landscape, portrait, opening: true))
        #expect(!isPortrait(portrait, landscape, opening: true))
        #expect(isPortrait(portrait, nil, opening: true))
        // A window that is on no screen, and nothing to tell one.
        #expect(isPortrait(nil, portrait))
        #expect(!isPortrait(nil, nil) && !isPortrait(nil, nil, opening: true))
        #expect(!isPortrait(CGSize(width: 1000, height: 1000), nil))
    }

    @Test func reslicesTheProjectionsOnly() {
        #expect(!MPRPlaneRules.reslices(projectionMode: 0))
        #expect(MPRPlaneRules.reslices(projectionMode: 1) && MPRPlaneRules.reslices(projectionMode: 3))
        #expect(!MPRPlaneRules.reslices(projectionMode: 4))
    }

    @Test func takesTheSmallestUsableSpacing() {
        #expect(MPRPlaneRules.sampleStep(sliceInterval: -2, sliceThickness: 5, pixelSpacingX: 0.7, pixelSpacingY: 0.8) == 0.7)
        #expect(MPRPlaneRules.sampleStep(sliceInterval: 0, sliceThickness: 0.5, pixelSpacingX: 0.7, pixelSpacingY: 0.8) == 0.5)
        // An unknown pixel spacing counts as 1 mm.
        #expect(MPRPlaneRules.sampleStep(sliceInterval: 3, sliceThickness: 0, pixelSpacingX: 0, pixelSpacingY: .nan) == 1)
        #expect(MPRPlaneRules.sampleStep(sliceInterval: 0, sliceThickness: 0, pixelSpacingX: 1, pixelSpacingY: 1) == nil)
        #expect(MPRPlaneRules.sampleStep(sliceInterval: .infinity, sliceThickness: 1, pixelSpacingX: 1, pixelSpacingY: 1) == nil)
        #expect(MPRPlaneRules.sampleStep(sliceInterval: 1, sliceThickness: 1, pixelSpacingX: .infinity, pixelSpacingY: 1) == nil)
    }

    /// The thinnest slab of a window holds one sample: the reslice gives the
    /// plane, and VTK's ray caster, which has no ray of one sample, the mean.
    @Test func aSlabOfOneStepHasNoProjection() {
        for step in [0.390625, 0.625, 0.7, 1] {
            #expect(MPRPlaneRules.isSinglePlane(thickness: step, sampleStep: step))
            #expect(MPRPlaneRules.isSinglePlane(thickness: Double(Float(step)), sampleStep: step))
            #expect(MPRPlaneRules.isSinglePlane(thickness: 0, sampleStep: step))
            #expect(!MPRPlaneRules.isSinglePlane(thickness: step * 1.01, sampleStep: step))
            #expect((0...3).map { MPRPlaneRules.rayCastMode($0, thickness: Double(Float(step)), sampleStep: step) } == [0, 3, 3, 3])
            #expect((0...3).map { MPRPlaneRules.rayCastMode($0, thickness: step * 1.01, sampleStep: step) } == [0, 1, 2, 3])
        }
        // No slab, or a volume whose spacing is not usable.
        #expect((0...3).map { MPRPlaneRules.rayCastMode($0, thickness: 0, sampleStep: 0.7) } == [0, 1, 2, 3])
        #expect((0...3).map { MPRPlaneRules.rayCastMode($0, thickness: 0.7, sampleStep: nil) } == [0, 1, 2, 3])
    }

    @Test func samplesThePixelCentre() {
        // An axial plane: rows along x, columns along y, 0.5 mm pixels.
        let centre = MPRPlaneRules.pixelCentre(corner: [10, 20, 30], cosines: [1, 0, 0, 0, 1, 0, 0, 0, 1], spacing: 0.5)
        #expect(centre == [10.25, 20.25, 30])
    }

    /// A position in a plane's picture, in pixels from its upper-left corner
    /// (the centre of pixel (column, row) is half a pixel past both), in the
    /// patient and back, as the plane converts it from the corner it has for
    /// an origin.
    @Test func aPositionInAPlaneIsWhereTheResliceSamplesIt() {
        // An oblique plane of 0.4 mm pixels: rows and columns turned 30 degrees about z.
        let c = Float(0.8660254), s = Float(0.5)
        let cosines: [Float] = [c, s, 0, -s, c, 0, 0, 0, 1], corner: [Float] = [-37.5, 12.25, 80]
        // The cosines are single precision: a hundredth of a micrometre is far below the half pixel at stake.
        let spacing = 0.4, tolerance = 1e-5
        let first = MPRPlaneRules.pixelCentre(corner: corner, cosines: cosines, spacing: spacing)
        let orientation = cosines.map(Double.init)
        for (column, row) in [(0, 0), (7, 3), (255, 127)] {
            // Where the reslice samples the pixel: whole pixels from the first centre.
            let sampled = (0..<3).map { first[$0] + spacing * (Double(column) * orientation[$0] + Double(row) * orientation[$0 + 3]) }
            let point = ImagePlaneCoordinates.patientPoint(
                x: Double(column) + 0.5, y: Double(row) + 0.5, pixelCenter: MPRPlaneRules.originIsFirstPixelCentre,
                originX: Double(corner[0]), originY: Double(corner[1]), originZ: Double(corner[2]),
                orientation: orientation, spacingX: spacing, spacingY: spacing)
            #expect(abs(point.x - sampled[0]) < tolerance && abs(point.y - sampled[1]) < tolerance && abs(point.z - sampled[2]) < tolerance)
            // As in an image read from a file, it lay half a pixel before, along the row and the column.
            let asInAFile = ImagePlaneCoordinates.patientPoint(
                x: Double(column) + 0.5, y: Double(row) + 0.5, pixelCenter: true,
                originX: Double(corner[0]), originY: Double(corner[1]), originZ: Double(corner[2]),
                orientation: orientation, spacingX: spacing, spacingY: spacing)
            let off = (0..<3).map { [point.x, point.y, point.z][$0] - [asInAFile.x, asInAFile.y, asInAFile.z][$0] }
            let half = (0..<3).map { 0.5 * spacing * (orientation[$0] + orientation[$0 + 3]) }
            #expect((0..<3).allSatisfy { abs(off[$0] - half[$0]) < tolerance })
            // And back: the position the point was marked at.
            let back = ImagePlaneCoordinates.slicePoint(
                point, pixelCenter: MPRPlaneRules.originIsFirstPixelCentre,
                originX: Double(corner[0]), originY: Double(corner[1]), originZ: Double(corner[2]),
                orientation: orientation, spacingX: spacing, spacingY: spacing)
            #expect(abs(back.x / spacing - (Double(column) + 0.5)) < tolerance && abs(back.y / spacing - (Double(row) + 0.5)) < tolerance)
            #expect(abs(back.z) < tolerance)
        }
    }

    @Test func makesTheCubicPlaneOnAThinSlabOnly() {
        func draws(_ thickness: Float, thinEnd: Double, preference: Bool = true, fused: Bool = false) -> Bool {
            MPRPlaneRules.drawsCubicDisplayPlane(preference: preference, fused: fused, thickness: thickness, thinEnd: thinEnd)
        }
        // Up to 1 mm, as before, whatever the thin end below it.
        for thin in [0.4, 0.625, 0.7, 1] {
            #expect(draws(Float(thin), thinEnd: thin))
            #expect(draws(1.0, thinEnd: thin))
            #expect(draws(1.0005, thinEnd: thin))
            #expect(draws(0.999, thinEnd: thin))
            #expect(!draws(1.01, thinEnd: thin))
            #expect(!draws(2, thinEnd: thin))
        }
        // A window whose thinnest slab is above 1 mm has it at that slab.
        #expect(draws(1.2, thinEnd: 1.2))
        #expect(draws(Float(1.2), thinEnd: Double(Float(1.2))))
        #expect(draws(1.0, thinEnd: 1.2))
        #expect(!draws(1.21, thinEnd: 1.2))
        #expect(!draws(2, thinEnd: 1.2))
        #expect(draws(1.0, thinEnd: .nan))
        #expect(!draws(0.5, thinEnd: 0.7, fused: true))
        #expect(!draws(0.5, thinEnd: 0.7, preference: false))
    }

    /// Thickened, thinned and brought back, a slab keeps its middle, whichever way its plane looks.
    @Test func aSlabKeepsItsMiddleAsItsThicknessChanges() {
        func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { ((a - b) * (a - b)).sum().squareRoot() }
        let c = 0.8660254037844386, middle = SIMD3(-12.5, 40, 118)
        for normal in [SIMD3<Double>(0, 0, 1), SIMD3(-1, 0, 0), SIMD3(0.5 * c, -c * c, 0.5)] {
            var start = middle - 0.5 * normal, thickness = 1.0
            for next in [20.0, 50, 0.7, 1] {
                // The camera's direction, as far as its focal point, is not of length 1.
                start = MPRPlaneRules.slabStart(start, along: 40 * normal, thickness: thickness, becoming: next)
                thickness = next
                #expect(distance(start + thickness / 2 * normal, middle) < 1e-9)
            }
            #expect(distance(start, middle - 0.5 * normal) < 1e-9)
        }
        #expect(MPRPlaneRules.slabStart(middle, along: .zero, thickness: 1, becoming: 20) == middle)
    }

    /// A mark dragged in the picture moves its point along the plane only: the
    /// point keeps its depth in the slab.
    @Test func aDraggedPointKeepsItsDistanceFromThePlane() {
        let c = Float(0.8660254), s = Float(0.5)
        let cosines: [Float] = [c, s, 0, 0, 0, -1, -s, c, 0]
        let point = SIMD3(12.0, -7, 55), normal = SIMD3(-0.5, 0.8660254, 0)
        #expect(MPRPlaneRules.dragged(point, byPixels: .zero, spacing: SIMD2(0.4, 0.4), cosines: cosines) == point)
        let moved = MPRPlaneRules.dragged(point, byPixels: SIMD2(10, -5), spacing: SIMD2(0.4, 0.6), cosines: cosines)
        #expect(abs(((moved - point) * normal).sum()) < 1e-6)
        #expect(abs(moved.x - 15.4641016) < 1e-6 && abs(moved.y + 5) < 1e-6 && abs(moved.z - 58) < 1e-6)
    }

    @Test func aSlabShowsThePointsItHolds() {
        let axial: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1], coronal: [Float] = [1, 0, 0, 0, 0, -1, 0, 1, 0]
        #expect(MPRPlaneRules.pointReach(slab: 20, cosines: axial, sliceInterval: 1, seriesCosines: axial) == 10)
        // Thinner than the interval: the point marked in it, on the nearest image, stays in sight.
        let thin = MPRPlaneRules.pointReach(slab: 0.7, cosines: axial, sliceInterval: -1, seriesCosines: axial)
        #expect(thin > 0.5 && thin < 0.51)
        #expect(MPRPlaneRules.pointReach(slab: 0.7, cosines: axial, sliceInterval: 5, seriesCosines: axial) == 0.7)
        #expect(MPRPlaneRules.pointReach(slab: 0.7, cosines: coronal, sliceInterval: 5, seriesCosines: axial) == 0.35)
    }
}
