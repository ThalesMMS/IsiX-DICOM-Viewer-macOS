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

// Values worked out by hand on small shapes. The bit-for-bit comparison with
// the Objective-C the module replaced runs outside the package, against the
// application's own objects.
@Suite struct PlanarGeometryTests {
    func area(_ points: [CGPoint]) -> Float {
        points.withUnsafeBufferPointer { ROIPlanarGeometry.area(ofPolygon: $0.baseAddress, count: $0.count) }
    }

    @Test func polygonAreaIsUnsignedAndClosed() {
        let triangle = [CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 10), CGPoint(x: 10, y: 50)]
        #expect(area(triangle) == 600)
        #expect(area(triangle.reversed()) == 600)
        #expect(area([]) == 0)
        #expect(area([CGPoint(x: 1, y: 1)]) == 0)
    }

    /// A smoothed outline of `radius` pixels around the origin, irregular and
    /// sampled as a ROI samples it to be measured, moved to `centre`. The
    /// points are moved after the smoothing: only the sum is under test.
    func outline(radius: Double, at centre: CGPoint) -> [CGPoint] {
        let factors = [1, 0.83, 1.12, 0.95, 1.07, 0.78, 1.15, 0.9, 1.02, 0.86, 1.1, 0.97]
        var vertices = factors.enumerated().map { i, factor in
            CGPoint(x: radius * factor * cos(Double(i) * .pi / 6), y: radius * factor * sin(Double(i) * .pi / 6))
        }
        vertices.append(vertices[0])
        return ROISpline.smooth(vertices, scale: 5).points.map { CGPoint(x: $0.x + centre.x, y: $0.y + centre.y) }
    }

    /// The sum of earlier versions, in `Float` from the corner of the image.
    func areaFromTheCorner(_ points: [CGPoint]) -> Float {
        var area: Float = 0
        for (i, p) in points.enumerated() {
            let q = points[(i + 1) % points.count]
            area = area.addingProduct(Float(p.x), Float(q.y))
            area = area.addingProduct(-Float(p.y), Float(q.x))
        }
        return abs(area * 0.5)
    }

    @Test func theAreaOfAnOutlineIsTheSameAnywhereInALargeImage() {
        let centres = [(250.0, 250.0), (1000.3, 700.9), (2500, 3300), (2800.37, 3500.61), (4000, 5000)].map { CGPoint(x: $0.0, y: $0.1) }
        var worst: Float = 0
        for radius in [5.0, 10, 20, 36, 70] {
            let expected = area(outline(radius: radius, at: .zero))
            #expect(expected > Float(2.5 * radius * radius) && expected < Float(3.5 * radius * radius))
            for centre in centres {
                let points = outline(radius: radius, at: centre)
                #expect(points.count > 100)
                #expect(abs(area(points) / expected - 1) < 1e-4, "\(radius) px at \(centre): \(area(points)), not \(expected)")
                worst = max(worst, abs(areaFromTheCorner(points) / expected - 1))
            }
        }
        // The outlines are ones the former sum got wrong by more than the tolerance.
        #expect(worst > 1e-3)
    }

    @Test func areasInSmallImagesStayWhatTheyWere() {
        for radius in [5.0, 10, 20, 36, 70] {
            for centre in [CGPoint(x: 100, y: 100), CGPoint(x: 256.5, y: 256.25), CGPoint(x: 430, y: 430)] {
                let points = outline(radius: radius, at: centre)
                #expect(abs(area(points) / areaFromTheCorner(points) - 1) < 1e-3)
            }
        }
    }

    @Test func exactAndDegenerateAreasFarFromTheCorner() {
        let square = [CGPoint(x: 4001, y: 5001), CGPoint(x: 4004, y: 5001), CGPoint(x: 4004, y: 5004), CGPoint(x: 4001, y: 5004)]
        #expect(area(square) == 9)
        #expect(area([CGPoint(x: 4001, y: 5001), CGPoint(x: 4004, y: 5001), CGPoint(x: 4001, y: 5006)]) == 7.5)
        #expect(area([square[0], square[2]]) == 0)
        #expect(area([square[0], square[0], square[0]]) == 0)
        #expect(area([CGPoint(x: 4001, y: 5001), CGPoint(x: 4002, y: 5002), CGPoint(x: 4007, y: 5007)]) == 0)
    }

    @Test func ellipseAndMaskAreas() {
        #expect(ROIPlanarGeometry.area(ofEllipseWithHalfSize: CGSize(width: 2, height: 3)) == Float(Double.pi * 6))
        let mask: [UInt8] = [0, 255, 1, 0, 0, 9]
        #expect(mask.withUnsafeBufferPointer { ROIPlanarGeometry.area(ofMask: $0.baseAddress, count: $0.count) } == 3)
        #expect(ROIPlanarGeometry.area(ofMask: nil, count: 4) == 0)
    }

    @Test func lengthsInCentimetresOrPixels() {
        let a = CGPoint(x: 0, y: 0), b = CGPoint(x: 30, y: 40)
        #expect(ROIPlanarGeometry.length(from: a, to: b, spacingX: 0, spacingY: 0, inPixels: false) == 50)
        #expect(ROIPlanarGeometry.length(from: a, to: b, spacingX: 0.5, spacingY: 0.5, inPixels: true) == 50)
        // 15 mm by 20 mm: 25 mm, 2.5 cm.
        #expect(abs(ROIPlanarGeometry.length(from: a, to: b, spacingX: 0.5, spacingY: 0.5, inPixels: false) - 2.5) < 1e-6)
        #expect(ROIPlanarGeometry.length(from: a, to: CGPoint(x: 0, y: 7), spacingX: 1, spacingY: 2, inPixels: false) == Float(1.4))
        var pixels: Float = -1
        let cm = ROIPlanarGeometry.measureLength(from: a, to: b, spacingX: 0.5, spacingY: 0.5, pixels: &pixels)
        #expect(abs(cm - 2.5) < 1e-6 && abs(pixels - 50) < 1e-4)
        #expect(ROIPlanarGeometry.measureLength(from: a, to: b, spacingX: 0, spacingY: 0, pixels: &pixels) == 50 && pixels == 50)
    }

    @Test func perimeterOpenAndClosed() {
        let triangle = [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 0, y: 40)]
        triangle.withUnsafeBufferPointer { p in
            #expect(ROIPlanarGeometry.perimeter(of: p.baseAddress, count: 3, closed: true, spacingX: 0, spacingY: 0) == 120)
            #expect(ROIPlanarGeometry.perimeter(of: p.baseAddress, count: 3, closed: false, spacingX: 0, spacingY: 0) == 80)
            #expect(ROIPlanarGeometry.perimeter(of: p.baseAddress, count: 1, closed: true, spacingX: 0, spacingY: 0) == 0)
        }
        #expect(ROIPlanarGeometry.perimeter(of: nil, count: 0, closed: true, spacingX: 0, spacingY: 0) == 0)
    }

    @Test func pathAcrossSlices() {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 3, y: 0), CGPoint(x: 3, y: 4)]
        let slices: [Int32] = [0, 0, 2]
        let length = points.withUnsafeBufferPointer { p in
            slices.withUnsafeBufferPointer { s in
                ROIPlanarGeometry.pathLength(of: p.baseAddress, slices: s.baseAddress, count: 3, spacingX: 1, spacingY: 1, sliceInterval: 1.5)
            }
        }
        #expect(length == 3 + 5)   // 3, then 4 by 3 across two slices of 1.5 mm
    }

    @Test func lengthDirectionsAndCalibratedAngles() {
        let o = CGPoint.zero, x = CGPoint(x: 4, y: 0), diagonal = CGPoint(x: 4, y: 4)
        #expect(!ROIPlanarGeometry.definesDirection(from: o, to: o))
        #expect(!ROIPlanarGeometry.definesDirection(from: CGPoint(x: CGFloat.nan, y: 0), to: x))
        #expect(ROIPlanarGeometry.definesDirection(from: o, to: diagonal))
        for (a, b) in [(diagonal, o), (o, diagonal)] {
            let angle = ROIPlanarGeometry.acuteAngle(betweenLine: a, b, andLine: o, x, spacingX: 2, spacingY: 1)
            #expect(abs(angle - 26.56505) < 0.0001)
            #expect(ROIPlanarGeometry.acuteAngle(betweenLine: a, b, andLine: o, x, spacingX: 0, spacingY: 0) == 45)
        }
    }

    @Test func angles() {
        let vertex = CGPoint(x: 0, y: 0)
        #expect(abs(ROIPlanarGeometry.angle(at: vertex, from: CGPoint(x: 1, y: 0), to: CGPoint(x: 0, y: 1), spacingX: 0, spacingY: 0) - 90) < 1e-4)
        #expect(ROIPlanarGeometry.angle(at: vertex, from: vertex, to: CGPoint(x: 0, y: 1), spacingX: 0, spacingY: 0) == 0)
        // Anisotropic spacing turns 45 degrees in pixels into atan(2) in millimetres.
        let skewed = ROIPlanarGeometry.angle(at: vertex, from: CGPoint(x: 1, y: 0), to: CGPoint(x: 1, y: 1), spacingX: 1, spacingY: 2)
        #expect(abs(Double(skewed) - atan(2) * 180 / .pi) < 1e-4)
        let between = ROIPlanarGeometry.angle(betweenLine: CGPoint(x: 1, y: 1), vertex, andLine: CGPoint(x: 1, y: 0), vertex)
        #expect(abs(between - 45) < 1e-12)
        // The dynamic angle folds any crossing into 0...90.
        let acute = ROIPlanarGeometry.acuteAngle(betweenLine: vertex, CGPoint(x: 10, y: 0), andLine: vertex, CGPoint(x: -10, y: 3),
                                                 spacingX: 0, spacingY: 0)
        #expect(abs(Double(acute) - atan(0.3) * 180 / .pi) < 1e-4)
    }

    /// The angle as it was computed before the cosine was limited.
    func angleWithoutLimit(at vertex: CGPoint, from a: CGPoint, to b: CGPoint, spacing: Double) -> Float {
        let s = spacing != 0 ? Double(Float(spacing)) : 1
        let ax = Float((-(vertex.x * s)).addingProduct(a.x, s)), ay = Float((-(vertex.y * s)).addingProduct(a.y, s))
        let bx = Float((-(vertex.x * s)).addingProduct(b.x, s)), by = Float((-(vertex.y * s)).addingProduct(b.y, s))
        let dot = (ay * by).addingProduct(ax, bx)
        let lengths = Double((ay * ay).addingProduct(ax, ax)).squareRoot() * Double((by * by).addingProduct(bx, bx)).squareRoot()
        return Float(acos(Double(Float(Double(dot) / lengths))) / Double(Float(Double.pi / 180.0)))
    }

    @Test func alignedPointsMakeAStraightAngleOrNone() {
        func angle(_ vertex: CGPoint, _ a: CGPoint, _ b: CGPoint, _ spacing: Double) -> Float {
            ROIPlanarGeometry.angle(at: vertex, from: a, to: b, spacingX: spacing, spacingY: spacing)
        }
        let vertex = CGPoint(x: 100, y: 100)
        #expect(angle(vertex, CGPoint(x: 91, y: 91), CGPoint(x: 163, y: 163), 0.7) == 180)
        var limited = 0, wrong: [String] = []
        for spacing in [0.7, 0.488, 0.35, 0] {
            #expect(angle(vertex, vertex, CGPoint(x: 5, y: 7), spacing) == 0)
            #expect(angle(vertex, CGPoint(x: 5, y: 7), vertex, spacing) == 0)
            #expect(angle(vertex, vertex, vertex, spacing) == 0)
            for (dx, dy) in [(1.0, 0.0), (0, 1), (1, 1), (3, -7), (-2.3, 0.9)] {
                for i in 1...40 {
                    for j in 1...40 {
                        let from = Double(i) * 1.37, to = Double(j) * 0.83
                        let a = CGPoint(x: vertex.x + dx * from, y: vertex.y + dy * from)
                        for (side, expected) in [(1.0, Float(0)), (-1, 180)] {
                            let b = CGPoint(x: vertex.x + side * dx * to, y: vertex.y + side * dy * to)
                            let value = angle(vertex, a, b, spacing)
                            let former = angleWithoutLimit(at: vertex, from: a, to: b, spacing: spacing)
                            if former.isNaN { limited += 1 }
                            // A cosine one step from 1 is an angle of 0.03 degrees.
                            if !(abs(value - expected) < 0.05) || !(former.isNaN || value == former) {
                                wrong.append("\(a) \(b) \(spacing): \(value), not \(expected); it was \(former)")
                            }
                        }
                    }
                }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count), the first \(wrong.first ?? "")")
        #expect(limited > 100)   // the points are ones that were not a number
    }

    @Test func otherAnglesKeepEveryBit() {
        let vertex = CGPoint(x: 212.25, y: 187.6)
        var changed: [String] = []
        for spacing in [0.7, 0.488, 0.35, 0] {
            for i in 0..<60 {
                for j in 0..<60 {
                    let a = CGPoint(x: vertex.x + 31.7 * cos(Double(i) * 0.11), y: vertex.y + 31.7 * sin(Double(i) * 0.11))
                    let b = CGPoint(x: vertex.x + 58.3 * cos(Double(j) * 0.13), y: vertex.y + 58.3 * sin(Double(j) * 0.13))
                    let former = angleWithoutLimit(at: vertex, from: a, to: b, spacing: spacing)
                    let value = ROIPlanarGeometry.angle(at: vertex, from: a, to: b, spacingX: spacing, spacingY: spacing)
                    if !former.isNaN && value.bitPattern != former.bitPattern { changed.append("\(a) \(b) \(spacing): \(value), not \(former)") }
                }
            }
        }
        #expect(changed.isEmpty, "\(changed.count), the first \(changed.first ?? "")")
    }

    /// The Cobb's Angle ROI: two lines, the acute angle between them and the
    /// other one, which with it makes 180°, never 360°.
    @Test func cobbsAngleTellsTheAcuteAngleAndItsSupplement() {
        let o = CGPoint(x: 0, y: 0)
        // Lines 30° apart, drawn in either direction, and crossing or not.
        let thirty = CGPoint(x: 10 * cos(Double.pi / 6), y: 10 * sin(Double.pi / 6))
        let cases: [(CGPoint, CGPoint, CGPoint, CGPoint)] = [
            (o, CGPoint(x: 10, y: 0), o, thirty),
            (CGPoint(x: 10, y: 0), o, o, thirty),
            (o, CGPoint(x: 10, y: 0), thirty, o),
            (CGPoint(x: -10, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: -thirty.x, y: -thirty.y + 5), CGPoint(x: thirty.x, y: thirty.y + 5)),
        ]
        for (a1, a2, b1, b2) in cases {
            let acute = ROIPlanarGeometry.acuteAngle(betweenLine: a1, a2, andLine: b1, b2, spacingX: 0, spacingY: 0)
            #expect(abs(acute - 30) < 1e-3, "\(a1) \(a2) \(b1) \(b2): \(acute)")
            let other = ROIPlanarGeometry.supplementaryAngle(of: acute)
            #expect(abs(other - 150) < 1e-3)
            #expect(abs(acute + other - 180) < 1e-4)
        }
        // Perpendicular lines: both angles are right angles.
        let right = ROIPlanarGeometry.acuteAngle(betweenLine: o, CGPoint(x: 0, y: 10), andLine: o, CGPoint(x: 10, y: 0),
                                                 spacingX: 0, spacingY: 0)
        #expect(abs(right - 90) < 1e-4 && abs(ROIPlanarGeometry.supplementaryAngle(of: right) - 90) < 1e-4)
        // Parallel lines: no angle, and the other is a straight one.
        let parallel = ROIPlanarGeometry.acuteAngle(betweenLine: o, CGPoint(x: 10, y: 0), andLine: CGPoint(x: 0, y: 5),
                                                    CGPoint(x: 10, y: 5), spacingX: 0, spacingY: 0)
        #expect(parallel == 0 && ROIPlanarGeometry.supplementaryAngle(of: parallel) == 180)
    }

    @Test func distancesToALine() {
        let start = CGPoint(x: 0, y: 0), end = CGPoint(x: 10, y: 0)
        // The parameter along the line is a float, as it was: 0.4 is not exact.
        let projected = ROIPlanarGeometry.projection(of: CGPoint(x: 4, y: 7), onLineFrom: start, to: end)
        #expect(projected.x == Double(Float(0.4)) * 10 && projected.y == 0)
        #expect(ROIPlanarGeometry.distance(from: CGPoint(x: 4, y: 7), toSegmentFrom: start, to: end) == 7)
        #expect(ROIPlanarGeometry.distance(from: CGPoint(x: 20, y: 7), toSegmentFrom: start, to: end) == nil)
        var distance: Float = 0
        #expect(ROIPlanarGeometry.distance(from: CGPoint(x: -5, y: 1), toSegmentFrom: start, to: end, distance: &distance) == 0 && distance == 100)
        #expect(ROIPlanarGeometry.magnitude(from: start, to: CGPoint(x: 3, y: 4)) == 5)
        #expect(ROIPlanarGeometry.projection(onSegment: start, end, of: CGPoint(x: 15, y: -2)) == CGPoint(x: 15, y: 0))
    }

    @Test func aClickBeyondASegmentIsNotOnItHoweverSmallTheImageIsShown() {
        let start = CGPoint(x: 1000, y: 1000), end = CGPoint(x: 1000, y: 3000)
        for scale: Float in [6, 1, 0.05, 0.04, 0.01] {
            func isOn(_ x: Double, _ y: Double) -> Bool {
                ROIPlanarGeometry.isOnSegment(CGPoint(x: x, y: y), from: start, to: end, scale: scale, radius: 5)
            }
            #expect(isOn(1000, 1000) && isOn(1000, 2000) && isOn(1000, 3000))
            #expect(isOn(1000 + 4.9 / Double(scale), 2000) && isOn(1000 - 4.9 / Double(scale), 2000))
            #expect(!isOn(1000 + 5.1 / Double(scale), 2000))
            // In line with it past either end, and far away beside no part of it.
            #expect(!isOn(1000, 3100) && !isOn(1000, 900) && !isOn(8000, 9000) && !isOn(20, 40))
        }
        // The distance the plugins get there stays 100, which so small an image shows as 4 points.
        var distance: Float = 0
        #expect(ROIPlanarGeometry.distance(from: CGPoint(x: 8000, y: 9000), toSegmentFrom: start, to: end, distance: &distance) == 0)
        #expect(distance == 100 && distance * 0.04 < 5)
        // A segment of no length has no side to click on.
        #expect(!ROIPlanarGeometry.isOnSegment(end, from: start, to: start, scale: 0.04, radius: 5))
    }

    @Test func centroidAndOutlines() {
        let square = [CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 0), CGPoint(x: 4, y: 2), CGPoint(x: 0, y: 2)]
        #expect(square.withUnsafeBufferPointer { ROIPlanarGeometry.centroid(of: $0.baseAddress, count: 4) } == CGPoint(x: 2, y: 1))
        #expect(ROIPlanarGeometry.outline(ofRectangle: CGRect(x: 1, y: 2, width: 3, height: 4)) ==
                [CGPoint(x: 1, y: 2), CGPoint(x: 1, y: 6), CGPoint(x: 4, y: 6), CGPoint(x: 4, y: 2)])
        let oval = ROIPlanarGeometry.outline(ofOval: CGRect(x: 10, y: 20, width: 5, height: 3), resolution: 4)
        #expect(oval.count == 4 && oval[0] == CGPoint(x: 15, y: 20) && abs(oval[1].y - 23) < 1e-6 && abs(oval[2].x - 5) < 1e-6)
    }

    @Test func positionsAndResampling() {
        let square = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10)]
        #expect(ROIPlanarGeometry.position(atDistance: 0, along: square) == CGPoint(x: 0, y: 0))
        #expect(ROIPlanarGeometry.position(atDistance: 15, along: square) == CGPoint(x: 10, y: 5))
        #expect(ROIPlanarGeometry.position(atDistance: 35, along: square) == CGPoint(x: 0, y: 5))
        #expect(ROIPlanarGeometry.position(atDistance: 3, along: []) == .zero)
        let resampled = ROIPlanarGeometry.resample(square, count: 8)
        #expect(resampled.count == 8 && resampled[0].x == 0)
        #expect(Set(resampled.map { "\($0.x),\($0.y)" }) == Set(["0.0,0.0", "5.0,0.0", "10.0,0.0", "10.0,5.0", "10.0,10.0", "5.0,10.0", "0.0,10.0", "0.0,5.0"]))
        #expect(ROIPlanarGeometry.resample([], count: 3).isEmpty && ROIPlanarGeometry.resample(square, count: 0).isEmpty)
        #expect(ROIPlanarGeometry.length(between: CGPoint(x: 0, y: 0), and: CGPoint(x: 6, y: 8)) == 10)
        #expect(ROIPlanarGeometry.point(between: CGPoint(x: 0, y: 0), and: CGPoint(x: 10, y: 20), ratio: 0.25) == CGPoint(x: 2.5, y: 5))
    }

    @Test func contourInterpolationPreservesAreaAndTranslation() {
        let square = [CGPoint(x: 10, y: 10), CGPoint(x: 30, y: 10), CGPoint(x: 30, y: 30), CGPoint(x: 10, y: 30)]
        for step in [1, -1] {
            for start in square.indices {
                let shifted = square.indices.map { i in
                    let p = square[(start + 4 + step * i) % 4]
                    return CGPoint(x: p.x + 8, y: p.y - 4)
                }
                for ratio: Float in [0, 0.25, 0.5, 1] {
                    let result = ROIPlanarGeometry.interpolatedContour(from: square, to: shifted, closed: true, ratio: ratio)
                    let center = result.withUnsafeBufferPointer { ROIPlanarGeometry.centroid(of: $0.baseAddress, count: $0.count) }
                    #expect(result.count == 4 && area(result) == 400)
                    #expect(center == CGPoint(x: 20 + 8 * CGFloat(ratio), y: 20 - 4 * CGFloat(ratio)))
                }
            }
        }
    }

    @Test func verticesArePairedOnlyWhenBothOutlinesHaveAsMany() {
        let triangle = [CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 6)]
        #expect(ROIPlanarGeometry.pairsVertices(of: triangle, and: triangle.reversed(), closed: true))
        #expect(!ROIPlanarGeometry.pairsVertices(of: triangle, and: triangle + [CGPoint(x: 0, y: 6)], closed: true))
        // A double click ends an outline with its last vertex twice, and a
        // closed one may repeat its first: neither is a vertex more.
        #expect(ROIPlanarGeometry.pairsVertices(of: triangle, and: triangle + [triangle[2], triangle[0]], closed: true))
        #expect(!ROIPlanarGeometry.pairsVertices(of: triangle, and: triangle + [triangle[2], triangle[0]], closed: false))
    }

    @Test func contourInterpolationRetainsCornersWithDifferentSampling() {
        let corner = CGPoint(x: 0, y: 0)
        let outline = [corner, CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 6), CGPoint(x: 0, y: 6)]
        var dense = outline
        dense.insert(CGPoint(x: 15, y: 0), at: 1)
        let closed = ROIPlanarGeometry.interpolatedContour(from: outline, to: (dense + [corner]).reversed(), closed: true, ratio: 0.5)
        #expect(closed == dense && area(closed) == 120)
        let open = ROIPlanarGeometry.interpolatedContour(from: outline, to: dense.reversed(), closed: false, ratio: 0.5)
        #expect(open == dense)
        #expect(ROIPlanarGeometry.interpolatedContour(from: [], to: dense, closed: false, ratio: 0.5).isEmpty)
        #expect(ROIPlanarGeometry.interpolatedContour(from: outline, to: [corner, corner, corner], closed: true, ratio: 0.5).isEmpty)
    }
}

@Suite struct PixelStatisticsTests {
    func statistics(_ values: [Float], moments: Bool = true) -> ROIPixelStatistics {
        values.withUnsafeBufferPointer {
            ROIPixelStatistics(samples: ROIPixelSamples(values: $0.baseAddress, count: $0.count), deviation: true, higherMoments: moments)
        }
    }

    func median(_ values: [Float]) -> Double {
        values.withUnsafeBufferPointer { ROIPixelStatistics.median(of: ROIPixelSamples(values: $0.baseAddress, count: $0.count)) }
    }

    @Test func ordinaryStatistics() {
        let s = statistics([9, 1, 5])
        #expect(s.mean == 5 && s.total == 15 && s.deviation == 4 && s.minimum == 1 && s.maximum == 9 && s.count == 3)
        let t = statistics([9, 1, 5, 3])
        #expect(t.mean == 4.5 && t.total == 18 && abs(Double(t.deviation) - (35.0 / 3).squareRoot()) < 1e-6)
    }

    @Test func emptySingleAndInvalid() {
        let empty = statistics([])
        #expect(empty.mean == 0 && empty.total == 0 && empty.deviation == 0 && empty.minimum == 0 && empty.maximum == 0)
        #expect(empty.deviation.sign == .plus)
        #expect(statistics([42]).deviation == 0)
        #expect(statistics([.nan]).deviation.isNaN && statistics([.infinity]).deviation.isNaN)
        let none = ROIPixelStatistics(samples: ROIPixelSamples(values: nil, count: 7), deviation: true, higherMoments: true)
        #expect(none.count == 0 && none.mean == 0)
    }

    @Test func wideRangeDeviation() {
        for scale: Float in [2e38, 1e-30] {
            let deviation = statistics([-scale, scale]).deviation
            #expect(deviation.isFinite && abs(Double(deviation) / (2.0.squareRoot() * Double(scale)) - 1) < 1e-6)
        }
    }

    @Test func higherMoments() {
        // Symmetric samples have no skewness; for 1, 2, 3, 4, 5 the sample
        // moments over n - 1 are m2 = 2.5 and m4 = 8.5, so the kurtosis is 8.5 / 6.25 - 3.
        let s = statistics([1, 2, 3, 4, 5])
        #expect(abs(s.skewness) < 1e-7)
        #expect(abs(Double(s.kurtosis) - (8.5 / 6.25 - 3)) < 1e-6)
        #expect(statistics([1, 2, 3, 4, 5], moments: false).kurtosis == 0)
        #expect(statistics([7]).skewness == 0)
        let right = statistics([0, 0, 0, 10])
        #expect(right.skewness > 0)
    }

    @Test func medianOfFiniteSamples() {
        #expect(median([9, 1, 5]) == 5)
        #expect(median([9, 1, 5, 3]) == 4)
        #expect(median([]).isNaN)
        #expect(median([.nan, 1, 3, .infinity]) == 2)
        #expect(median([.nan, -.infinity]).isNaN)
        #expect(median([.greatestFiniteMagnitude, .greatestFiniteMagnitude]) == Double(Float.greatestFiniteMagnitude))
        var values: [Float] = [9, 1, 5, 3]
        _ = values.withUnsafeMutableBufferPointer { ROIPixelStatistics.median(of: ROIPixelSamples(values: $0.baseAddress, count: 4)) }
        #expect(values == [9, 1, 5, 3])
    }
}

@Suite struct PatientSpaceLengthTests {
    let axial: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]

    func plane(_ orientation: [Double], spacing: Double = 0.5, frame: Bool = true) -> ROIImagePlane {
        orientation.withUnsafeBufferPointer {
            ROIImagePlane(originX: 1, y: 2, z: 3, orientation: $0.baseAddress, spacingX: spacing, spacingY: spacing * 2, hasFrameOfReference: frame)
        }
    }

    @Test func planeValidity() {
        #expect(plane(axial).isValid)
        #expect(!plane(axial, frame: false).isValid)
        #expect(!plane(axial, spacing: 0).isValid)
        #expect(!plane([1, 0, 0, 1, 0, 0, 0, 0, 0]).isValid)
        #expect(!plane([1, 0, 0, 0, .nan, 0, 0, 0, 1]).isValid)
    }

    @Test func patientPointAndProjection() {
        let p = plane(axial)
        let patient = p.patientPoint(of: CGPoint(x: 4, y: 3))!
        #expect(patient.map(\.doubleValue) == [3, 5, 3])
        var depth = 0.0
        #expect(p.project([3, 5, 10] as NSArray, depth: &depth) == CGPoint(x: 4, y: 3) && depth == 7)
        #expect(p.patientPoint(of: CGPoint(x: Double.nan, y: 0)) == nil)
        #expect(plane(axial, spacing: 0).patientPoint(of: .zero) == nil)
    }

    @Test func payloads() {
        let payload: NSDictionary = ["version": 1, "id": "V", "series": "S", "frameOfReference": "F", "a": [0, 0, 0], "b": [3, 4, 12]]
        #expect(ROIPatientSpaceLength.isValid(payload: payload))
        #expect(ROIPatientSpaceLength.distance(ofPayload: payload) == 13)
        let same = payload.mutableCopy() as! NSMutableDictionary
        same["b"] = [0, 0, 0]
        #expect(!ROIPatientSpaceLength.isValid(payload: same))
        same["b"] = [Double.nan, 1, 2]
        #expect(!ROIPatientSpaceLength.isValid(payload: same))
        same["b"] = [1, 2]
        #expect(!ROIPatientSpaceLength.isValid(payload: same))
        same["b"] = [3, 4, 12]; same["version"] = 2
        #expect(!ROIPatientSpaceLength.isValid(payload: same))
        same["version"] = 1; same["id"] = ""
        #expect(!ROIPatientSpaceLength.isValid(payload: same))
        #expect(!ROIPatientSpaceLength.isValid(payload: "not a dictionary"))
    }

    /// An oblique image: rows along +y, columns along -z, 0.4 by 0.8 mm.
    let sagittal = ROIPatientPositionRevision.Plane(orientation: [0, 1, 0, 0, 0, -1], spacingX: 0.4, spacingY: 0.8)!

    @Test func thePointsOfAnImageAreCountedFromTheCornerOfItsFirstPixel() {
        #expect(ROIPatientPositionRevision.Plane(orientation: [1, 0, 0, 0, 1], spacingX: 1, spacingY: 1) == nil)
        #expect(ROIPatientPositionRevision.Plane(orientation: [1, 0, 0, 0, 1, 0], spacingX: 0, spacingY: 1) == nil)
        #expect(ROIPatientPositionRevision.Plane(orientation: [1, 0, 0, 0, .nan, 0], spacingX: 1, spacingY: 1) == nil)
        let corner = ROIPatientPositionRevision.corner(ofFirstPixelCentre: (10, 20, 30), plane: sagittal)
        #expect(corner.x == 10 && abs(corner.y - 19.8) < 1e-12 && abs(corner.z - 30.4) < 1e-12)

        // The centre of the first pixel is the point (0.5, 0.5) of the image,
        // and the centre of pixel (column 3, row 2) is (3.5, 2.5).
        let orientation: [Double] = [0, 1, 0, 0, 0, -1, 1, 0, 0]
        let plane = orientation.withUnsafeBufferPointer {
            ROIImagePlane(originX: corner.x, y: corner.y, z: corner.z, orientation: $0.baseAddress, spacingX: 0.4, spacingY: 0.8, hasFrameOfReference: true)
        }
        let first = plane.patientPoint(of: CGPoint(x: 0.5, y: 0.5))!.map(\.doubleValue)
        #expect(abs(first[0] - 10) < 1e-12 && abs(first[1] - 20) < 1e-12 && abs(first[2] - 30) < 1e-12)
        let other = plane.patientPoint(of: CGPoint(x: 3.5, y: 2.5))!.map(\.doubleValue)
        #expect(abs(other[0] - 10) < 1e-12 && abs(other[1] - 21.2) < 1e-12 && abs(other[2] - 28.4) < 1e-12)
        let numbers: [NSNumber] = [10, 21.2, 28.4]
        #expect(plane.patientPoint(of: CGPoint(x: 3.5, y: 2.5)).map { zip($0, numbers).allSatisfy { abs($0.doubleValue - $1.doubleValue) < 1e-12 } } == true)
    }

    func position(_ payload: [AnyHashable: Any], _ key: String) -> [Double] {
        (payload[key] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
    }

    func close(_ a: [Double], _ b: [Double]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-12 }
    }

    @Test func aLengthMadeBeforeGoesBackHalfAPixelOfTheImageOfEachEnd() throws {
        let axial: [String: Any] = ["imageOrientationPatient": [1, 0, 0, 0, 1, 0], "pixelSpacing": [1.0, 2.0]]
        let oblique: [String: Any] = ["imageOrientationPatient": [0, 1, 0, 0, 0, -1], "pixelSpacing": [0.4, 0.8]]
        let payload: [AnyHashable: Any] = ["version": 1, "id": "V", "series": "S", "frameOfReference": "F", "a": [10.5, 21, 5], "b": [3, 4.2, 11.6],
                                           "referenceA": axial, "referenceB": oblique]
        #expect(!ROIPatientPositionRevision.isCurrent(payload))
        let updated = try #require(ROIPatientPositionRevision.upToDate(payload, seriesPlane: nil))
        #expect(position(updated, "a") == [10, 20, 5])
        #expect(close(position(updated, "b"), [3, 4, 12]))
        #expect(ROIPatientPositionRevision.isCurrent(updated) && ROIPatientSpaceLength.isValid(payload: updated))
        #expect(updated["id"] as? String == "V" && (updated["referenceA"] as? [String: Any])?.count == 2)
        // Once only.
        #expect(ROIPatientPositionRevision.upToDate(updated, seriesPlane: sagittal) == nil)

        // An end without the image it was placed on takes the series'; with
        // neither it stays, and the payload is not looked at again.
        let bare: [AnyHashable: Any] = ["version": 1, "id": "V", "series": "S", "frameOfReference": "F", "a": [10.5, 21, 5], "b": [3, 4.2, 11.6]]
        let bySeries = try #require(ROIPatientPositionRevision.upToDate(bare, seriesPlane: sagittal))
        #expect(close(position(bySeries, "a"), [10.5, 20.8, 5.4]))
        let left = try #require(ROIPatientPositionRevision.upToDate(bare, seriesPlane: nil))
        #expect(position(left, "a") == [10.5, 21, 5] && ROIPatientPositionRevision.isCurrent(left))
    }

    @Test func aPathMadeBeforeGoesBackByAnImageOfItsSeriesAndWaitsForOne() throws {
        let payload: [AnyHashable: Any] = ["version": 1, "id": "P", "series": "S", "frameOfReference": "F", "smoothed": true,
                                           "points": [[1, 2.2, 3], [4, 5.2, 6], [7, 8.2, 10]]]
        #expect(ROIPatientPositionRevision.upToDate(payload, seriesPlane: nil) == nil)
        let updated = try #require(ROIPatientPositionRevision.upToDate(payload, seriesPlane: sagittal))
        let points = (updated["points"] as? [[Double]]) ?? []
        #expect(points.count == 3)
        for (point, expected) in zip(points, [[1, 2, 3.4], [4, 5, 6.4], [7, 8, 10.4]]) {
            #expect(close(point, expected))
        }
        #expect(ROIPatientPositionRevision.isCurrent(updated) && updated["smoothed"] as? Bool == true)
        #expect(ROIPatientSpacePath(payload: updated) != nil)
        #expect(ROIPatientPositionRevision.upToDate(updated, seriesPlane: sagittal) == nil)
        #expect(ROIPatientPositionRevision.isCurrent([ROIPatientPositionRevision.key: "2"]) && !ROIPatientPositionRevision.isCurrent(nil))
    }

    @Test func crossings() {
        let a = CGPoint(x: 0, y: 0), b = CGPoint(x: 10, y: 0)
        let thin = ROIPlaneCrossing(a: a, b: b, depthA: -1, depthB: 1, half: 0.5, lower: -0.5, upper: 0.5, stacked: false)
        #expect(thin.visible && thin.crossesPlane && thin.intersection == CGPoint(x: 5, y: 0) && !thin.handleA && !thin.handleB)
        let missed = ROIPlaneCrossing(a: a, b: b, depthA: 2, depthB: 3, half: 0.5, lower: -0.5, upper: 0.5, stacked: false)
        #expect(!missed.visible)
        let slab = ROIPlaneCrossing(a: a, b: b, depthA: -10, depthB: 10, half: 0.5, lower: -0.5, upper: 4.5, stacked: true)
        #expect(slab.visible && slab.a == CGPoint(x: 4.75, y: 0) && slab.b == CGPoint(x: 7.25, y: 0))
        let onPlane = ROIPlaneCrossing(a: a, b: b, depthA: 0, depthB: 0.2, half: 0.5, lower: -0.5, upper: 0.5, stacked: false)
        #expect(onPlane.handleA && onPlane.handleB)
    }
}

@Suite struct ArchiveTests {
    final class Marker: NSObject {}

    func archive(_ write: (NSCoder) -> Void) -> Data {
        let archiver = NSArchiver(forWritingWith: NSMutableData())
        write(archiver)
        return archiver.archiverData as Data
    }

    func read(_ data: Data, version: Int = ROIArchiveRecord.currentVersion) -> (ROIArchiveRecord?, ROIArchiveRefusal) {
        let unarchiver = NSUnarchiver(forReadingWith: data)!
        var refusal = ROIArchiveRefusal.none
        let record = ROIArchiveCoder.read(from: unarchiver, version: version, pointClass: NSString.self, colorClass: NSString.self,
                                          refusal: &refusal)
        return (record, refusal)
    }

    func brush() -> ROIArchiveRecord {
        let record = ROIArchiveRecord()
        record.type = 20
        record.points = NSMutableArray()
        record.name = "Brush"
        record.textureWidth = 3
        record.textureHeight = 2
        record.textureUpLeftCornerX = 4
        record.textureUpLeftCornerY = 5
        record.textureDownRightCornerX = 6
        record.textureDownRightCornerY = 6
        record.texture = NSData(bytes: [0, 255, 0, 255, 255, 0] as [UInt8], length: 6)
        record.zPositions = NSMutableArray(array: [NSNumber(value: 3)])
        record.textNameOnly = true
        record.hidden = true
        return record
    }

    @Test func roundTrip() {
        let original = brush()
        let (record, refusal) = read(archive { ROIArchiveCoder.write(original, to: $0) })
        #expect(refusal == .none)
        guard let record else { return }
        #expect(record.tool == 20 && record.name == "Brush" && record.texture == original.texture)
        #expect(record.textureDownRightCornerX == 6 && record.textNameOnly && record.hidden && record.selectable)
        #expect(record.zPositions == original.zPositions && record.displayTextualData)
    }

    @Test func olderVersionsKeepTheirDefaults() {
        let original = brush()
        // Version 1 stops after the brush texture; an earlier writer never wrote what follows.
        let data = archive { coder in
            coder.encode(original.points)
            coder.encode(NSStringFromRect(.zero) as NSString)
            coder.encode(NSNumber(value: Float(11)))
            for value: Float in [0, 2, 0, 0.5, 65535, 0, 0] { coder.encode(NSNumber(value: value)) }
            coder.encode("Old" as NSString)
            coder.encode(nil)
            coder.encode(NSNumber(value: Float(0.75)))
            coder.encode(NSStringFromPoint(.zero) as NSString)
        }
        let (record, refusal) = read(data, version: 1)
        #expect(refusal == .none)
        #expect(record?.pixelSpacingY == 0.75 && record?.zPositions?.count == 0 && record?.selectable == true && record?.locked == false)
        #expect(record?.displayTextualData == true && record?.comments == nil)
    }

    @Test func refusals() {
        let shortTexture = brush()
        shortTexture.texture = NSData(bytes: [0, 1] as [UInt8], length: 2)
        #expect(read(archive { ROIArchiveCoder.write(shortTexture, to: $0) }).1 == .invalidValue)
        let wide = brush()
        wide.textureWidth = 70000
        #expect(read(archive { ROIArchiveCoder.write(wide, to: $0) }).1 == .invalidValue)
        let foreign = brush()
        foreign.points = NSMutableArray(array: [NSNumber(value: 1)])
        #expect(read(archive { ROIArchiveCoder.write(foreign, to: $0) }).1 == .invalidValue)
        let ball = brush()
        ball.type = 30
        #expect(read(archive { ROIArchiveCoder.write(ball, to: $0) }).1 == .unsupportedTool)
        let unknown = brush()
        unknown.type = 1e9
        #expect(read(archive { ROIArchiveCoder.write(unknown, to: $0) }).1 == .invalidValue)
    }

    @Test func farCornerIsPutBack() {
        let far = brush()
        far.textureDownRightCornerX = 1_000_000
        far.textureDownRightCornerY = -50
        let record = read(archive { ROIArchiveCoder.write(far, to: $0) }).0
        #expect(record?.textureDownRightCornerX == 6 && record?.textureDownRightCornerY == 6)
    }
}
