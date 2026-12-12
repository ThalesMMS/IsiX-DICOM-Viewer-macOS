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

/// Three orthogonal extents of a set of contours in patient millimetres.
/// The measured surface ends at the first and last occupied image planes.
public struct ROIVolumeDiameters: Sendable, Equatable {
    public struct Axis: Sendable, Equatable {
        public let start: SIMD3<Double>
        public let end: SIMD3<Double>

        public var length: Double { simd_distance(start, end) }

        /// Orthogonal projection in ROI coordinates. Projecting the endpoints
        /// can shorten the line, so labels always use its patient-space length.
        public func projected(on plane: ROISlicePlane) -> (start: CGPoint, end: CGPoint) {
            func pixel(_ point: SIMD3<Double>) -> CGPoint {
                let position = plane.pixel(of: point)
                return CGPoint(x: position.column + 0.5, y: position.row + 0.5)
            }
            return (pixel(start), pixel(end))
        }
    }

    public let major: Axis
    public let width: Axis
    public let depth: Axis
    public var longest: Double { major.length }
    public var transverse: Double { width.length }
    public var thickness: Double { depth.length }

    public enum Boundary: Sendable {
        case contour([CGPoint])
        case brush(corner: CGPoint, width: Int, height: Int, pixels: [UInt8])
    }

    public struct Section: Sendable {
        fileprivate let plane: ROISlicePlane
        fileprivate let boundaries: [Boundary]

        /// Validate calibration before constructing the viewer plane, whose
        /// display defaults would otherwise turn missing spacing into 1 mm.
        public init?(origin: SIMD3<Double>, row: SIMD3<Double>, column: SIMD3<Double>,
                     spacingX: Double, spacingY: Double, boundaries: [Boundary]) {
            guard !boundaries.isEmpty, simd_length_squared(origin).isFinite,
                  spacingX.isFinite, spacingY.isFinite, spacingX > 0, spacingY > 0,
                  abs(simd_length(row) - 1) < 0.001, abs(simd_length(column) - 1) < 0.001,
                  abs(simd_dot(row, column)) < 0.001 else { return nil }
            plane = ROISlicePlane(origin: origin, rowDirection: row, columnDirection: column,
                                  columnSpacing: spacingX, rowSpacing: spacingY)
            self.boundaries = boundaries
        }
    }

    private typealias Point = SIMD3<Double>
    private typealias Pixel = SIMD2<Double>

    public static func measure(_ sections: [Section]) -> Self? {
        guard sections.count > 1, let first = sections.first?.plane else { return nil }
        var points = [Point]()
        var depth = 0.0
        for section in sections {
            let plane = section.plane
            guard !Task.isCancelled, abs(simd_dot(plane.normal, first.normal)) > 0.9999 else { return nil }
            depth = max(depth, abs(first.distance(to: plane.origin)))
            var pixels = [Pixel]()
            for boundary in section.boundaries {
                guard append(boundary, to: &pixels) else { return nil }
            }
            // A linear projection has the same extrema on the convex hull.
            // Use the actual pixel edges, including the half-pixel offset
            // between ROI coordinates and DICOM pixel centres.
            let hull = convexHull(pixels)
            guard hull.count >= 3 else { return nil }
            for p in hull {
                let point = plane.patientPoint(column: p.x - 0.5, row: p.y - 0.5)
                guard simd_length_squared(point).isFinite else { return nil }
                points.append(point)
            }
        }
        guard depth > 1e-4, let major = farthestPair(points) else { return nil }
        let u = simd_normalize(major.end - major.start)
        let base = (major.start + major.end) * 0.5
        let projected = points.map { p -> Point in
            let delta = p - base
            return delta - u * simd_dot(delta, u)
        }
        guard let second = farthestPair(projected) else { return nil }
        let v = simd_normalize(second.end - second.start)
        let normal = simd_normalize(simd_cross(u, v))
        // The two remaining dimensions span parallel support planes. Draw
        // them through the midpoint of the true longest diameter, keeping
        // each side's actual extent for asymmetric structures.
        func span(_ direction: Point) -> Axis {
            var low = Double.infinity, high = -Double.infinity
            for point in projected {
                let distance = simd_dot(point, direction)
                low = min(low, distance)
                high = max(high, distance)
            }
            return Axis(start: base + low * direction, end: base + high * direction)
        }
        let thickness = span(normal)
        guard thickness.length > 1e-6, thickness.length.isFinite else { return nil }
        return Self(major: major, width: span(v), depth: thickness)
    }

    /// Each nonempty row contributes the outer corners of its painted
    /// pixels. Holes, padding and gaps between islands add no extrema.
    private static func append(_ boundary: Boundary, to points: inout [Pixel]) -> Bool {
        switch boundary {
        case .contour(let contour):
            guard contour.count >= 3 else { return false }
            for p in contour {
                guard p.x.isFinite, p.y.isFinite else { return false }
                points.append(Pixel(p.x, p.y))
            }
        case let .brush(corner, width, height, pixels):
            guard corner.x.isFinite, corner.y.isFinite, width > 0, height > 0,
                  pixels.count / height == width, pixels.count % height == 0 else { return false }
            let start = points.count
            for row in 0..<height {
                let offset = row * width
                var left = 0, right = width
                while left < width && pixels[offset + left] == 0 { left += 1 }
                if left == width { continue }
                while pixels[offset + right - 1] == 0 { right -= 1 }
                let x = corner.x + Double(left), end = corner.x + Double(right)
                let y = corner.y + Double(row)
                points.append(Pixel(x, y))
                points.append(Pixel(end, y))
                points.append(Pixel(x, y + 1))
                points.append(Pixel(end, y + 1))
            }
            guard points.count > start else { return false }
        }
        return true
    }

    private static func convexHull(_ pixels: [Pixel]) -> [Pixel] {
        let sorted = pixels.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        func half(_ indices: some Sequence<Int>) -> [Pixel] {
            var chain = [Pixel]()
            for i in indices {
                let p = sorted[i]
                while chain.count >= 2 {
                    let a = chain[chain.count - 2], b = chain[chain.count - 1]
                    if (b.x - a.x) * (p.y - a.y) > (b.y - a.y) * (p.x - a.x) { break }
                    chain.removeLast()
                }
                chain.append(p)
            }
            return chain
        }
        return Array(half(sorted.indices).dropLast() + half(sorted.indices.reversed()).dropLast())
    }

    /// Exact farthest pair. In descending order of distance from a common
    /// centre, the sum of the two radii bounds every remaining pair.
    private static func farthestPair(_ points: [Point]) -> Axis? {
        let center = points.reduce(.zero, +) / Double(points.count)
        let ranked = points.map { (point: $0, radius: simd_distance($0, center)) }
            .sorted { $0.radius > $1.radius }
        var best: Axis?, length = 0.0
        for i in ranked.indices {
            if Task.isCancelled { return nil }
            let a = ranked[i]
            if 2 * a.radius <= length { break }
            for j in (i + 1)..<ranked.count {
                let b = ranked[j]
                if a.radius + b.radius <= length { break }
                let vector = a.point - b.point
                let squared = simd_length_squared(vector)
                if squared > length * length {
                    best = Axis(start: b.point, end: a.point)
                    length = squared.squareRoot()
                }
            }
        }
        return length.isFinite && length > 1e-6 ? best : nil
    }
}
