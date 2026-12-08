//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import XCTest
@testable import IsiXGeometry

final class StretchedReformatGeometryTests: XCTestCase {

    /// A polyline through the points.
    private func polyline(_ points: [Vector3]) -> BezierCore {
        let core = BezierCore()
        for (index, point) in points.enumerated() {
            core.add(index == 0 ? .moveTo : .lineTo, endpoint: point)
        }
        return core
    }

    /// A straight path of 100 mm along x, 5 mm above the mid-height point
    /// along the normal z, on a picture of `pixelsHigh` rows and 101 columns,
    /// one per millimetre: the centerline is the projection the picture of the
    /// curved reformat makes of the path, row = (v - mid)·n / spacing + rows/2.
    private func straightPicture(spacing: Double = 1, pixelsHigh: Double = 100) -> StretchedReformatGeometry? {
        let path = polyline([Vector3(0, 0, 5), Vector3(100, 0, 5)])
        let mid = Vector3(50, 0, 0)
        let normal = Vector3(0, 0, 1)
        let columns = Int(100 / spacing)
        let centerline = polyline((0...columns).map { column in
            let vector = Vector3(Double(column) * spacing, 0, 5)
            return Vector3(Double(column), (vector - mid).dotProduct(normal) / spacing + pixelsHigh / 2, Double(column) / Double(columns))
        })
        return StretchedReformatGeometry(path: path, centerline: centerline, projectionNormal: normal, midHeightPoint: mid,
                                         sampleSpacing: spacing)
    }

    /// The row the picture shows a point of the volume on.
    private func row(of point: Vector3, in picture: StretchedReformatGeometry, pixelsHigh: Double = 100) -> Double {
        (point - picture.midHeightPoint).dotProduct(picture.projectionNormal) / picture.sampleSpacing + pixelsHigh / 2
    }

    func testTheColumnGivesThePointOfThePathItShows() throws {
        let picture = try XCTUnwrap(straightPicture())
        let crossing = try XCTUnwrap(picture.centerlineCrossing(atColumn: 25))
        XCTAssertEqual(crossing.relativePosition, 0.25, accuracy: 1e-12)
        XCTAssertEqual(crossing.row, 55, accuracy: 1e-12)
        let onTheLine = try XCTUnwrap(picture.point(atColumn: 25, row: 55))
        XCTAssertEqual(onTheLine.x, 25, accuracy: 1e-9)
        XCTAssertEqual(onTheLine.y, 0, accuracy: 1e-9)
        XCTAssertEqual(onTheLine.z, 5, accuracy: 1e-9)
        // Between two columns, the point between the two points they show.
        let between = try XCTUnwrap(picture.point(atColumn: 25.5, row: 55))
        XCTAssertEqual(between.x, 25.5, accuracy: 1e-9)
    }

    func testTheRowsMoveThePointAlongTheNormal() throws {
        let picture = try XCTUnwrap(straightPicture())
        let above = try XCTUnwrap(picture.point(atColumn: 40, row: 70))
        XCTAssertEqual(above.x, 40, accuracy: 1e-9)
        XCTAssertEqual(above.z, 20, accuracy: 1e-9)
        let below = try XCTUnwrap(picture.point(atColumn: 40, row: 45))
        XCTAssertEqual(below.z, -5, accuracy: 1e-9)
        // The picture shows the point on the row the cursor is on.
        XCTAssertEqual(row(of: above, in: picture), 70, accuracy: 1e-9)
        XCTAssertEqual(row(of: below, in: picture), 45, accuracy: 1e-9)
    }

    func testTheSpacingScalesTheRows() throws {
        let picture = try XCTUnwrap(straightPicture(spacing: 0.5))
        // Columns every half millimetre: column 80 shows x = 40.
        let point = try XCTUnwrap(picture.point(atColumn: 80, row: 70))
        XCTAssertEqual(point.x, 40, accuracy: 1e-9)
        // The centerline is on row 60; ten rows of half a millimetre above it.
        XCTAssertEqual(point.z, 10, accuracy: 1e-9)
        XCTAssertEqual(row(of: point, in: picture), 70, accuracy: 1e-9)
    }

    func testAColumnBeyondTheCenterlinePlacesNoPoint() throws {
        let picture = try XCTUnwrap(straightPicture())
        XCTAssertNil(picture.point(atColumn: -3, row: 55))
        XCTAssertNil(picture.point(atColumn: 100.5, row: 55))
        XCTAssertNil(picture.point(atColumn: .nan, row: 55))
        XCTAssertNil(picture.point(atColumn: 30, row: .infinity))
        XCTAssertNil(picture.centerlineCrossing(atColumn: 140))
    }

    func testTheSameCursorGivesTheSamePointAtEveryStep() throws {
        // A bent path, whose relative positions change with any node moved.
        let path = polyline([Vector3(0, 0, 0), Vector3(30, 10, 0), Vector3(60, 0, 0), Vector3(90, 10, 0)])
        let normal = Vector3(0, 0, 1)
        let length = path.length
        var centerlinePoints: [Vector3] = []
        var distance = 0.0
        var previous = path.segments[0].endpoint
        for segment in path.segments {
            distance += previous.distance(to: segment.endpoint)
            centerlinePoints.append(Vector3(distance, 40, distance / length))
            previous = segment.endpoint
        }
        let picture = try XCTUnwrap(StretchedReformatGeometry(path: path, centerline: polyline(centerlinePoints),
                                                              projectionNormal: normal, midHeightPoint: .zero, sampleSpacing: 1))
        let column = centerlinePoints[1].x
        let first = try XCTUnwrap(picture.point(atColumn: column, row: 52))
        XCTAssertEqual(first.x, 30, accuracy: 1e-9)
        XCTAssertEqual(first.y, 10, accuracy: 1e-9)
        XCTAssertEqual(first.z, 12, accuracy: 1e-9)

        // The drag moves the node, and the path made from it changes; the
        // picture the drag began on does not, and the cursor that did not move
        // keeps the node where it was.
        path.add(.lineTo, endpoint: Vector3(120, 50, 0))
        for _ in 0..<5 {
            let again = try XCTUnwrap(picture.point(atColumn: column, row: 52))
            XCTAssertEqual(again, first)
        }
    }

    func testTheNormalIsMadeUnit() throws {
        let path = polyline([Vector3(0, 0, 0), Vector3(10, 0, 0)])
        let centerline = polyline([Vector3(0, 10, 0), Vector3(10, 10, 1)])
        let picture = try XCTUnwrap(StretchedReformatGeometry(path: path, centerline: centerline,
                                                              projectionNormal: Vector3(0, 3, 0), midHeightPoint: .zero,
                                                              sampleSpacing: 1))
        XCTAssertEqual(picture.projectionNormal, Vector3(0, 1, 0))
        let point = try XCTUnwrap(picture.point(atColumn: 5, row: 12))
        XCTAssertEqual(point.y, 2, accuracy: 1e-9)
    }

    func testAPictureThatPlacesNothingIsRefused() {
        let path = polyline([Vector3(0, 0, 0), Vector3(10, 0, 0)])
        let centerline = polyline([Vector3(0, 10, 0), Vector3(10, 10, 1)])
        let normal = Vector3(0, 0, 1)
        XCTAssertNil(StretchedReformatGeometry(path: path, centerline: centerline, projectionNormal: .zero,
                                               midHeightPoint: .zero, sampleSpacing: 1))
        XCTAssertNil(StretchedReformatGeometry(path: path, centerline: centerline, projectionNormal: normal,
                                               midHeightPoint: .zero, sampleSpacing: 0))
        XCTAssertNil(StretchedReformatGeometry(path: path, centerline: centerline, projectionNormal: normal,
                                               midHeightPoint: .zero, sampleSpacing: .nan))
        XCTAssertNil(StretchedReformatGeometry(path: path, centerline: polyline([Vector3(0, 10, 0)]), projectionNormal: normal,
                                               midHeightPoint: .zero, sampleSpacing: 1))
        XCTAssertNil(StretchedReformatGeometry(path: BezierCore(), centerline: centerline, projectionNormal: normal,
                                               midHeightPoint: .zero, sampleSpacing: 1))
    }
}
