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
@testable import IsiXROI

struct ROIPatientSpacePathTests {
    typealias Point = ROIPatientSpacePath.Point

    /// An axial series of 1 mm pixels and slices 2 mm apart, 2 mm thick, and
    /// the planes the same volume is resliced along.
    private func axial(slice: Int) -> ROIImagePlane {
        plane(origin: Point(0, 0, Double(slice) * 2), orientation: [1, 0, 0, 0, 1, 0], spacingX: 1, spacingY: 1)
    }

    /// The coronal image at `y` millimetres: columns run along the slices.
    private func coronal(y: Double) -> ROIImagePlane {
        plane(origin: Point(0, y, 0), orientation: [1, 0, 0, 0, 0, 1], spacingX: 1, spacingY: 2)
    }

    /// The sagittal image at `x` millimetres.
    private func sagittal(x: Double) -> ROIImagePlane {
        plane(origin: Point(x, 0, 0), orientation: [0, 1, 0, 0, 0, 1], spacingX: 1, spacingY: 2)
    }

    private func plane(origin: Point, orientation: [Double], spacingX: Double, spacingY: Double) -> ROIImagePlane {
        (orientation + [0, 0, 0]).withUnsafeBufferPointer {
            ROIImagePlane(originX: origin.x, y: origin.y, z: origin.z, orientation: $0.baseAddress,
                          spacingX: spacingX, spacingY: spacingY, hasFrameOfReference: true)
        }
    }

    private let slice = ROIPatientSpacePath.Slab(half: 1)

    /// One vertex on each of the slices 1, 6 and 11.
    private let threeSlices = [Point(20, 30, 2), Point(50, 40, 12), Point(80, 30, 22)]

    private func near(_ a: CGPoint, _ b: CGPoint, _ tolerance: Double = 1e-9) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
    }

    // MARK: Length

    @Test func straightPathMeasuresItsSegmentsInSpace() {
        let path = ROIPatientSpacePath(vertices: [Point(0, 0, 0), Point(3, 4, 0), Point(3, 4, 12)], smoothed: false)
        #expect(abs(path.length - 17) < 1e-12)
    }

    @Test func smoothedPathThroughAlignedVerticesIsTheStraightLine() {
        let vertices = [Point(0, 0, 0), Point(6, 8, 10), Point(12, 16, 20), Point(21, 28, 35)]
        let straight = ROIPatientSpacePath(vertices: vertices, smoothed: false).length
        let smooth = ROIPatientSpacePath(vertices: vertices, smoothed: true)
        #expect(smooth.curve().points.count > vertices.count)
        #expect(abs(smooth.length - straight) < 1e-9)
    }

    @Test func smoothedPathIsLongerThanItsChordsAndPassesThroughTheVertices() {
        let smooth = ROIPatientSpacePath(vertices: threeSlices, smoothed: true)
        let curve = smooth.curve()
        #expect(curve.vertexSamples.count == 3)
        for (vertex, sample) in curve.vertexSamples.enumerated() {
            #expect(curve.points[sample] == threeSlices[vertex])
        }
        let straight = ROIPatientSpacePath(vertices: threeSlices, smoothed: false).length
        #expect(smooth.length > straight)
        #expect(smooth.length < straight * 1.2)
    }

    /// Eight vertices round a helix of 20 mm radius that climbs 40 mm in one
    /// turn: the smooth curve is within a hundredth of the helix's length, the
    /// straight segments fall short of it.
    @Test func smoothedPathFollowsAHelixOfKnownLength() {
        let radius = 20.0, climb = 40.0
        let vertices = (0...8).map { i -> Point in
            let angle = Double(i) / 8 * 2 * Double.pi
            return Point(radius * cos(angle), radius * sin(angle), climb * Double(i) / 8)
        }
        let helix = ((2 * Double.pi * radius) * (2 * Double.pi * radius) + climb * climb).squareRoot()
        let straight = ROIPatientSpacePath(vertices: vertices, smoothed: false).length
        // Away from the ends, where the curve has no neighbour to turn with.
        let curve = ROIPatientSpacePath(vertices: vertices, smoothed: true).curve()
        let inner = ROIPatientSpacePath.Curve(points: Array(curve.points[curve.vertexSamples[2]...curve.vertexSamples[6]]), vertexSamples: [])
        #expect(abs(inner.length - helix / 2) < helix / 2 * 0.01)
        #expect(straight < helix * 0.98)
    }

    /// On one image of square pixels, the curve is the one the image draws
    /// for the same vertices.
    @Test func smoothedPathOnOnePlaneIsThePlanarSpline() throws {
        let outline = [CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 25), CGPoint(x: 60, y: 60), CGPoint(x: 30, y: 80), CGPoint(x: 15, y: 50)]
        let planar = ROISpline.smooth(outline, scale: 4).points
        let curve = try #require(ROIPatientSpacePath.smooth(outline.map { Point($0.x, $0.y, 7) }, density: 4))
        #expect(curve.points.count == planar.count)
        for (point, expected) in zip(curve.points, planar) {
            #expect(abs(point.x - expected.x) < 1e-9 && abs(point.y - expected.y) < 1e-9 && point.z == 7)
        }
    }

    @Test func pathThatCannotBeSmoothedIsItsSegments() {
        // A vertex repeated, and too few vertices.
        let repeated = ROIPatientSpacePath(vertices: [Point(0, 0, 0), Point(5, 0, 0), Point(5, 0, 0), Point(5, 5, 4)], smoothed: true)
        #expect(repeated.curve().points == repeated.vertices)
        let two = ROIPatientSpacePath(vertices: [Point(0, 0, 0), Point(0, 0, 9)], smoothed: true)
        #expect(two.length == 9)
    }

    // MARK: On an image

    @Test func eachSliceShowsItsVertexAndTheStretchInsideIt() {
        let curve = ROIPatientSpacePath(vertices: threeSlices, smoothed: false).curve()

        let first = ROIPatientSpacePath.appearance(of: curve, on: axial(slice: 1), slab: slice)
        #expect(first.handles == [ROIPatientSpacePath.Handle(vertex: 0, point: CGPoint(x: 20, y: 30))])
        #expect(first.crossings.isEmpty)
        // From the vertex to where the path leaves the slice, 1 mm above it: a tenth of the way to the next vertex.
        #expect(first.runs.count == 1 && near(first.runs[0][0], CGPoint(x: 20, y: 30)) && near(first.runs[0][1], CGPoint(x: 23, y: 31)))

        let middle = ROIPatientSpacePath.appearance(of: curve, on: axial(slice: 6), slab: slice)
        #expect(middle.handles.map(\.vertex) == [1])
        #expect(middle.runs.count == 1 && middle.runs[0].count == 3)
        #expect(near(middle.runs[0][0], CGPoint(x: 47, y: 39)) && near(middle.runs[0][2], CGPoint(x: 53, y: 39)))

        let last = ROIPatientSpacePath.appearance(of: curve, on: axial(slice: 11), slab: slice)
        #expect(last.handles.map(\.vertex) == [2])
    }

    @Test func aSliceBetweenTwoVerticesShowsWhereThePathCrossesIt() {
        let curve = ROIPatientSpacePath(vertices: threeSlices, smoothed: false).curve()
        // Slice 10 is at 20 mm: 8 of the 10 mm between the vertices of the slices 6 and 11.
        let shown = ROIPatientSpacePath.appearance(of: curve, on: axial(slice: 10), slab: slice)
        #expect(shown.handles.isEmpty)
        #expect(shown.crossings.count == 1 && near(shown.crossings[0], CGPoint(x: 74, y: 32)))
        #expect(shown.runs.count == 1 && near(shown.runs[0][0], CGPoint(x: 71, y: 33)) && near(shown.runs[0][1], CGPoint(x: 77, y: 31)))
        #expect(shown.isVisible)
    }

    @Test func everySliceThePathReachesShowsTheWholeOfItProjected() {
        let curve = ROIPatientSpacePath(vertices: threeSlices, smoothed: false).curve()
        for index in [1, 3, 6, 10, 11] {
            let shown = ROIPatientSpacePath.appearance(of: curve, on: axial(slice: index), slab: slice)
            #expect(shown.outline.count == 3)
            #expect(near(shown.outline[0], CGPoint(x: 20, y: 30)) && near(shown.outline[1], CGPoint(x: 50, y: 40))
                    && near(shown.outline[2], CGPoint(x: 80, y: 30)))
            #expect(shown.points == shown.outline)
        }
        for index in [0, 13] {
            #expect(ROIPatientSpacePath.appearance(of: curve, on: axial(slice: index), slab: slice).outline.isEmpty)
        }
        // Seen from the front, the same path at the heights of its slices.
        let front = ROIPatientSpacePath.appearance(of: curve, on: coronal(y: 35), slab: ROIPatientSpacePath.Slab(half: 0.5))
        #expect(front.isVisible && front.outline.count == 3)
        #expect(ROIPatientSpacePath.appearance(of: curve, on: coronal(y: 45), slab: ROIPatientSpacePath.Slab(half: 0.5)).outline.isEmpty)
    }

    @Test func aSliceThePathDoesNotReachShowsNothing() {
        for smoothed in [false, true] {
            let curve = ROIPatientSpacePath(vertices: threeSlices, smoothed: smoothed).curve()
            #expect(!ROIPatientSpacePath.appearance(of: curve, on: axial(slice: 0), slab: slice).isVisible)
            #expect(!ROIPatientSpacePath.appearance(of: curve, on: axial(slice: 13), slab: slice).isVisible)
        }
    }

    @Test func theSmoothedPathCrossesEverySliceBetweenItsEnds() {
        let curve = ROIPatientSpacePath(vertices: threeSlices, smoothed: true).curve()
        for index in 2...10 where index != 6 {
            let shown = ROIPatientSpacePath.appearance(of: curve, on: axial(slice: index), slab: slice)
            #expect(shown.crossings.count == 1, "slice \(index)")
            #expect(shown.handles.isEmpty, "slice \(index)")
        }
    }

    /// The coronal and sagittal planes of the same volume show the crossing at
    /// the place the path has there, in their own pixels.
    @Test func reslicedPlanesShowTheCrossingAtItsPlace() {
        let curve = ROIPatientSpacePath(vertices: threeSlices, smoothed: false).curve()
        // y = 35 mm is half way between the first two vertices: x 35 mm, z 7 mm, which is row 3.5 of 2 mm rows.
        let coronalImage = ROIPatientSpacePath.appearance(of: curve, on: coronal(y: 35), slab: ROIPatientSpacePath.Slab(half: 0.5))
        #expect(coronalImage.handles.isEmpty)
        #expect(coronalImage.crossings.count == 2)
        #expect(near(coronalImage.crossings[0], CGPoint(x: 35, y: 3.5)))
        // And again on the way back to y = 30: x 65 mm, z 17 mm.
        #expect(near(coronalImage.crossings[1], CGPoint(x: 65, y: 8.5)))

        // x = 65 mm: y 35 mm, z 17 mm.
        let sagittalImage = ROIPatientSpacePath.appearance(of: curve, on: sagittal(x: 65), slab: ROIPatientSpacePath.Slab(half: 0.5))
        #expect(sagittalImage.crossings.count == 1 && near(sagittalImage.crossings[0], CGPoint(x: 35, y: 8.5)))

        #expect(!ROIPatientSpacePath.appearance(of: curve, on: coronal(y: 45), slab: ROIPatientSpacePath.Slab(half: 0.5)).isVisible)
        #expect(!ROIPatientSpacePath.appearance(of: curve, on: sagittal(x: 10), slab: ROIPatientSpacePath.Slab(half: 0.5)).isVisible)
    }

    @Test func aThickSlabShowsTheStretchItHoldsAndNoVertexToDrag() {
        let curve = ROIPatientSpacePath(vertices: threeSlices, smoothed: false).curve()
        // Slices 5 to 7, each 2 mm thick, seen from slice 6: from 9 to 15 mm.
        let slab = ROIPatientSpacePath.Slab(half: 1, lower: -3, upper: 3, stacked: true)
        let shown = ROIPatientSpacePath.appearance(of: curve, on: axial(slice: 6), slab: slab)
        #expect(shown.handles.isEmpty)
        #expect(shown.runs.count == 1 && shown.runs[0].count == 3)
        #expect(near(shown.runs[0][0], CGPoint(x: 41, y: 37)) && near(shown.runs[0][2], CGPoint(x: 59, y: 37)))
    }

    @Test func aPathLyingOnTheImageIsOneRunWithAllItsVertices() {
        let flat = ROIPatientSpacePath(vertices: [Point(10, 10, 4), Point(30, 10, 4), Point(30, 40, 4)], smoothed: false).curve()
        let shown = ROIPatientSpacePath.appearance(of: flat, on: axial(slice: 2), slab: slice)
        #expect(shown.handles.map(\.vertex) == [0, 1, 2])
        #expect(shown.crossings.isEmpty)
        #expect(shown.runs == [[CGPoint(x: 10, y: 10), CGPoint(x: 30, y: 10), CGPoint(x: 30, y: 40)]])
    }

    // MARK: Payload and editing

    private func payload(points: [[Any]], extra: [String: Any] = [:]) -> NSDictionary {
        var values: [String: Any] = ["version": 1, "id": "p", "series": "1.2.3", "frameOfReference": "1.2.4", "points": points]
        values.merge(extra) { _, new in new }
        return values as NSDictionary
    }

    @Test func payloadRoundTrip() throws {
        let path = ROIPatientSpacePath(vertices: threeSlices, smoothed: true)
        let read = try #require(ROIPatientSpacePath(payload: payload(points: path.payloadPoints, extra: ["smoothed": true])))
        #expect(read == path)
        #expect(ROIPatientSpacePath(payload: payload(points: path.payloadPoints))?.smoothed == false)
    }

    @Test func payloadsThatAreNoPathAreRefused() {
        let points = ROIPatientSpacePath(vertices: threeSlices, smoothed: false).payloadPoints
        #expect(!ROIPatientSpacePath.isValid(payload: nil))
        #expect(!ROIPatientSpacePath.isValid(payload: payload(points: points, extra: ["version": 2])))
        #expect(!ROIPatientSpacePath.isValid(payload: payload(points: points, extra: ["frameOfReference": ""])))
        #expect(!ROIPatientSpacePath.isValid(payload: payload(points: [[1, 2, 3]])))
        #expect(!ROIPatientSpacePath.isValid(payload: payload(points: [[1, 2, 3], [1, 2]])))
        #expect(!ROIPatientSpacePath.isValid(payload: payload(points: [[1, 2, 3], [1, 2, Double.nan]])))
        #expect(!ROIPatientSpacePath.isValid(payload: payload(points: [[1, 2, 3], [1, 2, 3]])))
        // The two ends of a length between slices are not a path.
        #expect(!ROIPatientSpacePath.isValid(payload: ["version": 1, "id": "l", "series": "s", "frameOfReference": "f",
                                                        "a": [0, 0, 0], "b": [1, 1, 1]] as NSDictionary))
    }

    @Test func movingAVertexAndThePathKeepsTheOthersInPlace() {
        let path = ROIPatientSpacePath(vertices: threeSlices, smoothed: false)
        #expect(path.moving(vertex: 1, to: Point(55, 45, 12)).vertices == [threeSlices[0], Point(55, 45, 12), threeSlices[2]])
        #expect(path.moving(vertex: 3, to: Point(0, 0, 0)) == path)
        let moved = path.translated(by: Point(2, -3, 0))
        #expect(moved.vertices == [Point(22, 27, 2), Point(52, 37, 12), Point(82, 27, 22)])
        #expect(abs(moved.length - path.length) < 1e-12)
    }
}
