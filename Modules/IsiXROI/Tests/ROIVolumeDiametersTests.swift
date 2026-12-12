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
import simd
import Testing
@testable import IsiXROI

@Suite struct ROIVolumeDiametersTests {
    typealias Measure = ROIVolumeDiameters
    typealias Point = SIMD3<Double>

    private func section(_ z: Double, _ boundaries: [Measure.Boundary], spacingX: Double = 1,
                         column: Point = Point(0, 1, 0)) -> Measure.Section? {
        Measure.Section(origin: Point(0, 0, z), row: Point(1, 0, 0), column: column,
                        spacingX: spacingX, spacingY: 1, boundaries: boundaries)
    }

    @Test(arguments: [0.0, 0.47, 1.8])
    func obliquePlanesAndRotatedContour(angle: Double) throws {
        let x = simd_normalize(Point(1, 2, 3)), y = simd_normalize(Point(2, -1, 0))
        let z = simd_cross(x, y)
        let origin = Point(51, -80, 200)
        func ring(_ depth: Double, a: Double, b: Double) throws -> Measure.Section {
            let points = [CGPoint(x: a, y: 0), CGPoint(x: 0, y: b),
                          CGPoint(x: -a, y: 0), CGPoint(x: 0, y: -b)].map { p in
                CGPoint(x: 30 + (cos(angle) * p.x - sin(angle) * p.y) / 0.4,
                        y: 23 + (sin(angle) * p.x + cos(angle) * p.y) / 1.6)
            }
            return try #require(Measure.Section(origin: origin + z * depth, row: x, column: y,
                spacingX: 0.4, spacingY: 1.6, boundaries: [.contour(points)]))
        }
        let slices = try [ring(-2.5, a: 0.4, b: 0.2), ring(0, a: 6, b: 4), ring(3.5, a: 0.4, b: 0.2)]
        for planes in [slices, Array(slices.reversed())] {
            let result = try #require(Measure.measure(planes))
            #expect(abs(result.longest - 12) < 1e-8)
            #expect(abs(result.transverse - 8) < 1e-8)
            #expect(abs(result.thickness - 6) < 1e-8)
            let axes = [result.major, result.width, result.depth]
            for i in axes.indices {
                let direction = axes[i].end - axes[i].start
                for j in axes.indices where i < j {
                    #expect(abs(simd_dot(direction, axes[j].end - axes[j].start)) < 1e-8)
                }
            }
            // With the first two dimensions in-plane the third projects to
            // one point, even though its full length is six millimetres.
            let plane = ROISlicePlane(origin: origin + 3.5 * z, rowDirection: x, columnDirection: y,
                                      columnSpacing: 0.4, rowSpacing: 1.6)
            let line = result.major.projected(on: plane)
            #expect(abs((line.start.x + line.end.x) / 2 - 30) < 1e-8)
            #expect(abs((line.start.y + line.end.y) / 2 - 23) < 1e-8)
            #expect(abs(abs(line.start.x - line.end.x) - abs(12 * cos(angle) / 0.4)) < 1e-8)
            let normal = result.depth.projected(on: plane)
            #expect(hypot(normal.end.x - normal.start.x, normal.end.y - normal.start.y) < 1e-8)
        }
    }

    @Test func tiltedMaskUsesPaintedEdgesAndPatientPositions() throws {
        // Each painted pixel is 2 by 1 mm. Their centres are 6 mm
        // apart horizontally and 5 mm apart through the stack.
        let mask: [UInt8] = [0, 0, 0, 0, 1, 0, 0, 0, 0]
        func pixel(x: Int, z: Double) throws -> Measure.Section {
            let brush = Measure.Boundary.brush(corner: CGPoint(x: x, y: 11), width: 3, height: 3, pixels: mask)
            return try #require(section(z, [brush], spacingX: 2))
        }
        let planes = try [pixel(x: 10, z: 10), pixel(x: 13, z: 15)]
        let result = try #require(Measure.measure(planes))
        #expect(abs(result.longest - sqrt(8 * 8 + 1 + 5 * 5)) < 1e-9)
        let slice = ROISlicePlane(origin: Point(0, 0, 10), rowDirection: Point(1, 0, 0),
                                  columnDirection: Point(0, 1, 0), columnSpacing: 2, rowSpacing: 1)
        let line = result.major.projected(on: slice)
        #expect([line.start.x, line.end.x].sorted() == [11, 15])
        #expect([line.start.y, line.end.y].sorted() == [12, 13])
        // Project (4, -1, 5) orthogonally to (8, 1, 5). The third
        // direction is parallel to their common normal (5, -10, -6).
        #expect(abs(result.transverse - sqrt(322.0 / 45.0)) < 1e-9)
        #expect(abs(result.thickness - 20 / sqrt(161.0)) < 1e-9)
        let repeated = try #require(Measure.measure(planes.reversed()))
        #expect(abs(repeated.transverse - result.transverse) < 1e-8)
        #expect(abs(repeated.thickness - result.thickness) < 1e-8)
    }

    @Test func multipleIslandsKeepExtremaWithoutFillingTheBoundingBox() throws {
        let pixels: [UInt8] = [0, 1, 0, 255, 0, 255, 0, 1, 0]
        let mask = Measure.Boundary.brush(corner: .zero, width: 3, height: 3, pixels: pixels)
        let first = try #require(section(0, [mask]))
        let second = try #require(section(4, [mask]))
        let result = try #require(Measure.measure([first, second]))
        #expect(abs(result.longest - sqrt(3 * 3 + 1 + 4 * 4)) < 1e-9)
    }

    @Test func rejectsUncalibratedEmptyOrCoplanarData() throws {
        let square = Measure.Boundary.brush(corner: .zero, width: 1, height: 1, pixels: [255])
        let first = try #require(section(0, [square]))
        #expect(section(0, [square], spacingX: 0) == nil)
        #expect(section(.nan, [square]) == nil)
        #expect(section(0, [square], column: Point(1, 0, 0)) == nil)
        #expect(Measure.measure([first]) == nil)
        #expect(Measure.measure([first, first]) == nil)
        let rotated = try #require(section(1, [square], column: Point(0, 0, 1)))
        #expect(Measure.measure([first, rotated]) == nil)
        for pixels: [UInt8] in [[], [0], [1, 1]] {
            let invalid = Measure.Boundary.brush(corner: .zero, width: 1, height: 1, pixels: pixels)
            let second = try #require(section(1, [invalid]))
            #expect(Measure.measure([first, second]) == nil)
        }
    }
}
