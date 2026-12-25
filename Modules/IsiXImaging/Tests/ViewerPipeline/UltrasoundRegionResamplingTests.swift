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

/// A duplex resampled: 120 by 90, the tissue above and a spectral strip below.
@Suite struct UltrasoundRegionResamplingTests {
    private static let width = 120, height = 90
    /// Half and double, another factor along each axis, one axis alone (as for
    /// square pixels), and factors that divide no edge.
    static let factors: [SIMD2<Float>] = [[2, 2], [0.5, 0.5], [2, 0.5], [1, 1.5], [0.75, 1], [1.7, 2.3], [1, 1]]

    /// 2D, in centimetres, of another scale along each axis.
    private static var tissue: UltrasoundRegion {
        var region = UltrasoundRegion()
        region.regionSpatialFormat = 1
        (region.physicalUnitsXDirection, region.physicalUnitsYDirection) = (3, 3)
        (region.regionLocationMaxX1, region.regionLocationMaxY1) = (119, 49)
        (region.physicalDeltaX, region.physicalDeltaY) = (0.02, 0.03)
        return region
    }

    /// Seconds along the rows, centimetres a second up the columns from a baseline.
    private static var strip: UltrasoundRegion {
        var region = UltrasoundRegion()
        region.regionSpatialFormat = 3
        (region.physicalUnitsXDirection, region.physicalUnitsYDirection) = (4, 7)
        (region.regionLocationMinX0, region.regionLocationMinY0) = (10, 50)
        (region.regionLocationMaxX1, region.regionLocationMaxY1) = (109, 89)
        (region.isReferencePixelX0Present, region.isReferencePixelY0Present) = (true, true)
        (region.referencePixelX0, region.referencePixelY0) = (5, 25)
        (region.refPixelPhysicalValueX, region.refPixelPhysicalValueY) = (1, -2)
        (region.physicalDeltaX, region.physicalDeltaY) = (0.01, -0.5)
        return region
    }

    private static func plan(_ factor: SIMD2<Float>) throws -> VolumeResamplingPlan {
        try #require(VolumeResamplingPlan(width: width, height: height, count: 1, sliceInterval: 0, xFactor: factor.x, yFactor: factor.y, zFactor: 1))
    }

    private static func region(from a: CGPoint, to b: CGPoint, in regions: [USRegion]) -> USRegion? {
        USRegion.region(holding: (Int32(a.x), Int32(a.y)), (Int32(b.x), Int32(b.y)), in: regions)
    }

    /// The length in mm between two points of a 2D region.
    private static func length(from a: CGPoint, to b: CGPoint, in region: USRegion?) -> Double? {
        region?.pixelSpacing.map { (((b.x - a.x) * $0.x) * ((b.x - a.x) * $0.x) + ((b.y - a.y) * $0.y) * ((b.y - a.y) * $0.y)).squareRoot() }
    }

    @Test(arguments: factors) func aLineKeepsItsRegionAndItsMeasure(_ factor: SIMD2<Float>) throws {
        let before = [USRegion(Self.tissue), USRegion(Self.strip)]
        let plan = try Self.plan(factor)
        var resampled = ResampledUltrasoundRegions(plan)
        let after = resampled.made(of: before)
        let mapping = CGAffineTransform(scaleX: 1 / Double(factor.x), y: 1 / Double(factor.y))

        // A line down to near the last row of the tissue, beside the strip.
        let (a, b) = (CGPoint(x: 20.5, y: 5.25), CGPoint(x: 60.5, y: 47.5))
        let (a1, b1) = (a.applying(mapping), b.applying(mapping))
        let held = Self.region(from: a1, to: b1, in: after)
        #expect(held === after[0] && held?.isTwoDimensionalInCentimetres == true)
        let old = try #require(Self.length(from: a, to: b, in: before[0])), new = try #require(Self.length(from: a1, to: b1, in: held))
        #expect(abs(old - new) < 1e-9)

        // On the strip: the units, and the seconds and the velocity of each end.
        let (c, d) = (CGPoint(x: 13.5, y: 53.5), CGPoint(x: 90.75, y: 80.5))
        let (c1, d1) = (c.applying(mapping), d.applying(mapping))
        #expect(Self.region(from: c1, to: d1, in: after) === after[1])
        #expect([after[1].physicalUnitsXDirection, after[1].physicalUnitsYDirection] == [4, 7])
        for (point, moved) in [(c, c1), (d, d1)] {
            let was = before[1].physicalPosition(x: point.x, y: point.y), now = after[1].physicalPosition(x: moved.x, y: moved.y)
            #expect(try abs(#require(now.x) - #require(was.x)) < 1e-9 && abs(#require(now.y) - #require(was.y)) < 1e-9)
        }
        // A line from one to the other is in neither, as before.
        #expect(Self.region(from: a1, to: d1, in: after) == nil)

        // The two still touch without a row in common, and end with the image.
        #expect(after[1].regionLocationMinY0 == after[0].regionLocationMaxY1 + 1)
        #expect(Int(after[0].regionLocationMaxX1) == plan.width - 1 && Int(after[1].regionLocationMaxY1) == plan.height - 1)

        // The images they were made from have theirs.
        #expect(before.map(\.values) == [Self.tissue, Self.strip])
        if factor == [1, 1] { #expect(after.map(\.values) == before.map(\.values)) }
    }

    /// What the regions left as the file has them gave, in an image halved.
    @Test func halvedTheTissueIsNoLongerAsTheFileHasIt() throws {
        let regions = [USRegion(Self.tissue), USRegion(Self.strip)]
        let (a, b) = (CGPoint(x: 20, y: 10), CGPoint(x: 60, y: 10)), half = CGAffineTransform(scaleX: 0.5, y: 0.5)
        let old = try #require(Self.length(from: a, to: b, in: regions[0]))
        #expect(Self.length(from: a.applying(half), to: b.applying(half), in: regions[0]) == old / 2)
        // A line on the strip falls in the tissue.
        #expect(Self.region(from: CGPoint(x: 20, y: 60).applying(half), to: CGPoint(x: 60, y: 80).applying(half), in: regions) === regions[0])
    }

    @Test func imagesThatShareARegionShareTheOneMadeOfIt() throws {
        let shared = USRegion(Self.tissue)
        var resampled = ResampledUltrasoundRegions(try Self.plan([2, 0.5]))
        let first = resampled.made(of: [shared]), second = resampled.made(of: [shared]), other = resampled.made(of: [USRegion(Self.tissue)])
        #expect(first[0] === second[0] && first[0] !== other[0] && first[0] !== shared && first[0].values == other[0].values)
        #expect(first[0].physicalDeltaX == 0.04 && first[0].physicalDeltaY == 0.015)
        #expect(resampled.made(of: []).isEmpty)
    }

    @Test(arguments: factors) func aRegionThatIsNotOneIsResampledWithoutAStop(_ factor: SIMD2<Float>) throws {
        var region = Self.strip
        (region.regionLocationMinX0, region.regionLocationMaxX1) = (.min, .max)
        (region.regionLocationMinY0, region.regionLocationMaxY1) = (.max, .min)
        (region.referencePixelX0, region.referencePixelY0) = (.min, .max)
        let made = region.resampled(by: try Self.plan(factor))
        #expect(made.regionLocationMinX0 < made.regionLocationMaxX1 && made.regionLocationMinY0 > made.regionLocationMaxY1)

        // One pixel wide, it is still somewhere.
        (region.regionLocationMinX0, region.regionLocationMaxX1) = (7, 7)
        let narrow = region.resampled(by: try Self.plan(factor))
        #expect(narrow.regionLocationMinX0 <= narrow.regionLocationMaxX1)
    }
}
