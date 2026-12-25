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

/// A duplex mirrored or turned in the pixels of its series: 120 by 90, the
/// tissue above and a spectral strip below.
@Suite struct UltrasoundRegionTurnTests {
    typealias Operation = SeriesTransforms.Operation

    private static let width = 120, height = 90
    static let operations: [Operation] = [.flipHorizontally, .flipVertically, .rotate(.clockwise90), .rotate(.clockwise180), .rotate(.clockwise270)]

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

    private static func region(from a: CGPoint, to b: CGPoint, in regions: [USRegion]) -> USRegion? {
        USRegion.region(holding: (Int32(a.x), Int32(a.y)), (Int32(b.x), Int32(b.y)), in: regions)
    }

    /// The length in mm between two points of a 2D region.
    private static func length(from a: CGPoint, to b: CGPoint, in region: USRegion?) -> Double? {
        region?.pixelSpacing.map { (((b.x - a.x) * $0.x) * ((b.x - a.x) * $0.x) + ((b.y - a.y) * $0.y) * ((b.y - a.y) * $0.y)).squareRoot() }
    }

    @Test(arguments: operations) func aLineKeepsItsRegionAndItsMeasure(_ operation: Operation) throws {
        let before = [USRegion(Self.tissue), USRegion(Self.strip)]
        var turn = UltrasoundRegionTurn(operation)
        let after = turn.moved(before, width: Self.width, height: Self.height)
        let mapping = operation.mapping(width: Self.width, height: Self.height)

        // Up to the last row of the tissue, beside the strip.
        let (a, b) = (CGPoint(x: 20.5, y: 5.25), CGPoint(x: 60.5, y: 49.75))
        let (a1, b1) = (a.applying(mapping), b.applying(mapping))
        let held = Self.region(from: a1, to: b1, in: after)
        #expect(held === after[0] && held?.isTwoDimensionalInCentimetres == true)
        let old = try #require(Self.length(from: a, to: b, in: before[0])), new = try #require(Self.length(from: a1, to: b1, in: held))
        #expect(abs(old - new) < 1e-9)

        // On the strip: the seconds and the velocity of each end are those it had, on the axis where they are now.
        let (c, d) = (CGPoint(x: 10.25, y: 50.5), CGPoint(x: 90.75, y: 80.5))
        let (c1, d1) = (c.applying(mapping), d.applying(mapping))
        #expect(Self.region(from: c1, to: d1, in: after) === after[1])
        #expect([after[1].physicalUnitsXDirection, after[1].physicalUnitsYDirection] == (operation.swapsAxes ? [7, 4] : [4, 7]))
        for (point, moved) in [(c, c1), (d, d1)] {
            let was = before[1].physicalPosition(x: point.x, y: point.y), now = after[1].physicalPosition(x: moved.x, y: moved.y)
            let (time, velocity) = operation.swapsAxes ? (now.y, now.x) : (now.x, now.y)
            #expect(try abs(#require(time) - #require(was.x)) < 1e-9 && abs(#require(velocity) - #require(was.y)) < 1e-9)
        }
        // A line from one to the other is in neither, as before.
        #expect(Self.region(from: a1, to: d1, in: after) == nil)
    }

    /// What the regions left where the file has them gave.
    @Test func upsideDownTheTissueIsNoLongerWhereTheFileHasIt() {
        let regions = [USRegion(Self.tissue), USRegion(Self.strip)]
        let mapping = Operation.flipVertically.mapping(width: Self.width, height: Self.height)
        let (a, b) = (CGPoint(x: 20.5, y: 5.5).applying(mapping), CGPoint(x: 60.5, y: 30.5).applying(mapping))
        #expect(Self.region(from: a, to: b, in: regions) === regions[1])
    }

    @Test(arguments: operations) func turnedBackTheRegionsAreThoseOfTheFile(_ operation: Operation) {
        let given = USRegion(Self.tissue), other = USRegion(Self.strip)
        let (width, height) = operation.swapsAxes ? (Self.height, Self.width) : (Self.width, Self.height)
        // A cine whose frames share their regions, and a frame with its own.
        var there = UltrasoundRegionTurn(operation), back = UltrasoundRegionTurn(operation.inverse)
        let frames = [[given, other], [given, other], [USRegion(Self.tissue)]].map { there.moved($0, width: Self.width, height: Self.height) }
        #expect(frames[0][0] === frames[1][0] && frames[0][1] === frames[1][1] && frames[2][0] !== frames[0][0])
        #expect(frames[0].map(\.values) == frames[1].map(\.values) && frames[0][0].values != Self.tissue)
        // A copy of the image in another window has those given.
        #expect(given.values == Self.tissue && other.values == Self.strip)
        // A calibration scales each region it meets once: the frames see the same one.
        frames[0][0].physicalDeltaX *= 2
        #expect(frames[1][0].physicalDeltaX == frames[0][0].physicalDeltaX)
        frames[0][0].physicalDeltaX /= 2
        for frame in frames.prefix(2) {
            #expect(back.moved(frame, width: width, height: height).map(\.values) == [Self.tissue, Self.strip])
        }
        #expect(there.moved([], width: Self.width, height: Self.height).isEmpty)
    }

    @Test func severalMovesAreTakenBackFromTheLast() {
        let moves: [Operation] = [.rotate(.clockwise90), .flipHorizontally, .rotate(.clockwise270), .flipVertically, .rotate(.clockwise90)]
        var region = Self.strip, width = Self.width, height = Self.height
        for move in moves {
            region = region.turned(by: move, width: width, height: height)
            if move.swapsAxes { swap(&width, &height) }
        }
        #expect(region != Self.strip && region.turnedBack(from: moves, width: width, height: height) == Self.strip)
        #expect(Self.strip.turnedBack(from: [], width: 1, height: 1) == Self.strip)
    }

    @Test(arguments: operations) func aRegionThatIsNotOneIsMovedWithoutAStop(_ operation: Operation) {
        var region = Self.strip
        (region.regionLocationMinX0, region.regionLocationMaxX1) = (.min, .max)
        (region.regionLocationMinY0, region.regionLocationMaxY1) = (.max, .min)
        (region.referencePixelX0, region.referencePixelY0) = (.min, .max)
        let (width, height) = operation.swapsAxes ? (Self.height, Self.width) : (Self.width, Self.height)
        let there = region.turned(by: operation, width: Self.width, height: Self.height)
        #expect(there.turned(by: operation.inverse, width: width, height: height) == region)
    }
}
