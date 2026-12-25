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

@Suite struct ROIEditingTests {

    @Test func xmlShapeFollowsThePointCount() {
        #expect(ROIEditing.xmlShape(pointCount: 1) == .point)
        #expect(ROIEditing.xmlShape(pointCount: 2) == .length)
        #expect(ROIEditing.xmlShape(pointCount: 0) == .polygon)
        #expect(ROIEditing.xmlShape(pointCount: 3) == .polygon)
        #expect(ROIEditing.xmlShape(pointCount: 40) == .polygon)
    }

    private let corners = ROIPlanarGeometry.outline(ofRectangle: CGRect(x: 10.25, y: 20.1, width: 40.3, height: 30))

    @Test func aRectangleAndAnOvalComeBackFromTheirOutline() {
        let frame = CGRect(x: 10.25, y: 20.1, width: 40.3, height: 30)
        guard case .rectangle(let rectangle) = ROIEditing.xmlShape(type: "rectangle", points: corners) else { Issue.record("not a rectangle"); return }
        #expect(ROIPlanarGeometry.outline(ofRectangle: rectangle) == corners)

        guard case .oval(let oval) = ROIEditing.xmlShape(type: "oval", points: ROIPlanarGeometry.outline(ofOval: frame, resolution: 200))
        else { Issue.record("not an oval"); return }
        #expect(abs(oval.minX - frame.minX) < 1e-9 && abs(oval.minY - frame.minY) < 1e-9)
        #expect(abs(oval.width - frame.width) < 1e-9 && abs(oval.height - frame.height) < 1e-9)
    }

    @Test(arguments: [("openPolygon", 4), ("closedPolygon", 4), ("pencil", 7), ("angle", 3), ("arrow", 2), ("axis", 4), ("dynamicAngle", 4), ("tagt", 6)])
    func theTypeOfTheFileIsKept(type: String, count: Int) {
        let points = (0..<count).map { CGPoint(x: $0 * 3, y: $0 * $0) }
        #expect(ROIEditing.xmlShape(type: type, points: points) == .kind(type))
    }

    @Test func theCornersDoNotMakeARectangleOfAnotherType() {
        #expect(ROIEditing.xmlShape(type: "closedPolygon", points: corners) == .kind("closedPolygon"))
        #expect(ROIEditing.xmlShape(type: "brush", points: corners) == .polygon)
    }

    @Test func aTypeWithoutItsPointsGoesByTheirNumber() {
        let points = [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4), CGPoint(x: 9, y: 4)]
        #expect(ROIEditing.xmlShape(type: "angle", points: Array(points.prefix(2))) == .length)
        #expect(ROIEditing.xmlShape(type: "length", points: Array(points.prefix(2))) == .length)
        #expect(ROIEditing.xmlShape(type: "point2D", points: Array(points.prefix(1))) == .point)
        #expect(ROIEditing.xmlShape(type: "brush", points: points) == .polygon)
        #expect(ROIEditing.xmlShape(type: "unknown", points: points) == .polygon)
        #expect(ROIEditing.xmlShape(type: "rectangle", points: []) == .polygon)
    }

    @Test func aFileWithoutTypesIsReadByItsPoints() {
        guard case .rectangle(let frame) = ROIEditing.xmlShape(type: nil, points: corners) else { Issue.record("not a rectangle"); return }
        #expect(ROIPlanarGeometry.outline(ofRectangle: frame) == corners)
        // Not upright, in another order, or without a surface: as any other points.
        var moved = corners
        moved[2].x += 0.5
        #expect(ROIEditing.xmlShape(type: nil, points: moved) == .polygon)
        #expect(ROIEditing.xmlShape(type: nil, points: [corners[0], corners[2], corners[1], corners[3]]) == .polygon)
        #expect(ROIEditing.xmlShape(type: nil, points: Array(corners.reversed())) == .polygon)
        #expect(ROIEditing.xmlShape(type: nil, points: Array(repeating: corners[0], count: 4)) == .polygon)
        #expect(ROIEditing.xmlShape(type: nil, points: Array(corners.prefix(3))) == .polygon)
        #expect(ROIEditing.xmlShape(type: nil, points: Array(corners.prefix(2))) == .length)
        #expect(ROIEditing.xmlShape(type: nil, points: Array(corners.prefix(1))) == .point)
    }

    @Test func clipboardTextSeparatesROIsWithCarriageReturns() {
        #expect(ROIEditing.clipboardText([]) == "")
        #expect(ROIEditing.clipboardText(["a\t1"]) == "a\t1")
        #expect(ROIEditing.clipboardText(["a\t1", "b\t2", "c"]) == "a\t1\rb\t2\rc")
    }

    @Test func planePointProjectsOnTheImageAxes() {
        // An axial image at z = 10, origin (-5, 7, 10): rows along x, columns along y.
        let axial: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        #expect(ROIEditing.planePoint((3, 9, 10), origin: (-5, 7, 10), orientation: axial) == CGPoint(x: 8, y: 2))
        // Out of the plane, the normal component is dropped.
        #expect(ROIEditing.planePoint((3, 9, 42), origin: (-5, 7, 10), orientation: axial) == CGPoint(x: 8, y: 2))
        // A sagittal image: rows along y, columns along -z.
        let sagittal: [Double] = [0, 1, 0, 0, 0, -1, 1, 0, 0]
        #expect(ROIEditing.planePoint((4, 6, -3), origin: (0, 1, 2), orientation: sagittal) == CGPoint(x: 5, y: 5))
    }

    @Test func planePointFusesAsTheObjectiveCDid() {
        // v1·o1 rounded, then v0·o0 and v2·o2 added each in one rounding.
        let o: [Double] = [0.1, 0.7, 0.3, 0.2, 0.9, 0.4, 0, 0, 0]
        let v = (1.0 / 3.0, 2.0 / 7.0, 5.0 / 11.0)
        let p = ROIEditing.planePoint(v, origin: (0, 0, 0), orientation: o)
        let x: Double = (v.1 * o[1]).addingProduct(v.0, o[0]).addingProduct(v.2, o[2])
        let y: Double = (v.1 * o[4]).addingProduct(v.0, o[3]).addingProduct(v.2, o[5])
        #expect(Double(p.x).bitPattern == x.bitPattern)
        #expect(Double(p.y).bitPattern == y.bitPattern)
    }
}
