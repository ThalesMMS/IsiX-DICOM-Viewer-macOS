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
@testable import IsiXROI

struct ROIPathAcrossSlicesTests {

    /// A loop that turns back on itself in the image, as a bowel loop does.
    private let loop: [CGPoint] = [CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 25), CGPoint(x: 60, y: 60),
                                   CGPoint(x: 30, y: 80), CGPoint(x: 15, y: 50)]

    private func length(_ points: [CGPoint], _ slices: [Int32], smoothed: Bool,
                        spacing: Double = 0.7, interval: Double = 2.5) -> Double? {
        ROIPathAcrossSlices.length(of: points, slices: slices, smoothed: smoothed, scale: 5,
                                   spacingX: spacing, spacingY: spacing, sliceInterval: interval)
    }

    @Test func aPathOnOneSliceHasNoLengthAcrossSlices() {
        #expect(length(loop, [4, 4, 4, 4, 4], smoothed: true) == nil)
        #expect(length(loop, [4, 4, 4, 4, 4], smoothed: false) == nil)
        #expect(length([CGPoint(x: 1, y: 1)], [3], smoothed: false) == nil)
    }

    @Test func straightSegmentsAddTheDistanceBetweenSlices() throws {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 3, y: 4), CGPoint(x: 3, y: 4)]
        let straight = try #require(length(points, [0, 0, 2], smoothed: false, spacing: 1, interval: 1.5))
        #expect(abs(straight - (5 + 3)) < 1e-9)
    }

    @Test func theSplineIsSampledAsItIsDrawn() throws {
        let slices: [Double] = [0, 2, 3, 5, 6]
        let samples = try #require(ROIPathAcrossSlices.smoothedSamples(loop, slices: slices, scale: 5))
        #expect(samples.points == ROISpline.smooth(loop, scale: 5).points)
        #expect(samples.slices.first == 0 && samples.slices.last == 6)
        #expect(zip(samples.slices, samples.slices.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func withoutDistanceBetweenSlicesTheLengthIsTheOutlines() throws {
        let alongSpline = try #require(length(loop, [0, 1, 2, 3, 4], smoothed: true, spacing: 0.7, interval: 0))
        let outline = ROISpline.smooth(loop, scale: 5).points
        let projected = outline.withUnsafeBufferPointer {
            ROIPlanarGeometry.perimeter(of: $0.baseAddress, count: outline.count, closed: false, spacingX: 0.7, spacingY: 0.7)
        }
        // The outline's length is in centimetres and single precision.
        #expect(abs(alongSpline / 10 - Double(projected)) < 1e-4)
    }

    @Test func theSplineIsNoShorterThanTheSegmentsThroughTheSameVertices() throws {
        let slices: [Int32] = [0, 3, 5, 8, 10]
        let alongSpline = try #require(length(loop, slices, smoothed: true))
        let straight = try #require(length(loop, slices, smoothed: false))
        #expect(alongSpline >= straight)
        #expect(alongSpline < straight * 1.2)
    }

    @Test func aStraightRunGivesNearlyTheSameLengthEitherWay() throws {
        let line = (0..<5).map { CGPoint(x: Double($0) * 10, y: Double($0) * 5) }
        let slices: [Int32] = [0, 1, 2, 3, 4]
        let alongSpline = try #require(length(line, slices, smoothed: true))
        let straight = try #require(length(line, slices, smoothed: false))
        // The spline bends slightly at its ends, even through aligned vertices.
        #expect(alongSpline >= straight && alongSpline - straight < 0.005 * straight)
    }

    @Test func aVertexRepeatedOnAnotherSliceFallsBackToStraightSegments() throws {
        // Two clicks on the same pixel of consecutive slices: the outline
        // cannot be smoothed, so the vertices are joined straight.
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)]
        let measured = try #require(length(points, [0, 1, 1], smoothed: true, spacing: 1, interval: 2))
        #expect(abs(measured - 12) < 1e-9)
    }

    @Test func aClickOnTheLastVertexAddsOneOnlyOnAnotherSliceOfAnOpenPolygon() {
        #expect(ROIPathAcrossSlices.addsVertexOverLast(type: 10, lastVertexSlice: 4, clickSlice: 5))
        #expect(!ROIPathAcrossSlices.addsVertexOverLast(type: 10, lastVertexSlice: 4, clickSlice: 4))
        // A vertex without a recorded slice: the click ends the drawing, as before.
        #expect(!ROIPathAcrossSlices.addsVertexOverLast(type: 10, lastVertexSlice: nil, clickSlice: 5))
        // A closed polygon and an angle lie on one image.
        #expect(!ROIPathAcrossSlices.addsVertexOverLast(type: 11, lastVertexSlice: 4, clickSlice: 5))
        #expect(!ROIPathAcrossSlices.addsVertexOverLast(type: 12, lastVertexSlice: 4, clickSlice: 5))
    }
}
