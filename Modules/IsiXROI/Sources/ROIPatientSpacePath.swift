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

/// A path through patient space: the open polygon whose vertices were clicked
/// on several slices of a series, kept as the positions of those vertices in
/// millimetres instead of pixels of one image.
///
/// An image shows of it what lies on that image: the vertices in its slice,
/// the stretches of the path inside the slice, and the points where the path
/// goes through the image's plane. The length is measured along the same
/// curve, so the number and the drawing cannot disagree, on any plane the
/// volume is cut along.
public struct ROIPatientSpacePath: Sendable, Equatable {
    /// A position in the patient, x y z in millimetres.
    public typealias Point = SIMD3<Double>

    public var vertices: [Point]
    /// Whether the path is the smooth curve through the vertices, or the
    /// straight segments between them.
    public var smoothed: Bool

    public init(vertices: [Point], smoothed: Bool) {
        self.vertices = vertices
        self.smoothed = smoothed
    }

    // MARK: - Payload

    /// The persisted form, as ROI archives carry it:
    /// `{version: 1, id, series, frameOfReference, points: [[x, y, z], ...], smoothed, ...}`.
    /// nil unless `payload` is a version 1 path with its identifiers and two
    /// finite vertices or more, not all at one place.
    public init?(payload: Any?) {
        guard let payload = payload as? NSDictionary, Self.integer(payload["version"]) == 1 else { return nil }
        for key in ["id", "series", "frameOfReference"] {
            guard let value = payload[key] as? NSString, value.length > 0 else { return nil }
        }
        guard let listed = payload["points"] as? NSArray, listed.count >= 2 else { return nil }
        var vertices: [Point] = []
        vertices.reserveCapacity(listed.count)
        for entry in listed {
            guard let coordinates = entry as? NSArray, coordinates.count == 3 else { return nil }
            var point = Point()
            for i in 0..<3 {
                guard let number = coordinates[i] as? NSNumber, number.doubleValue.isFinite else { return nil }
                point[i] = number.doubleValue
            }
            vertices.append(point)
        }
        guard let first = vertices.first, vertices.contains(where: { Self.distance($0, first) > 1e-6 }) else { return nil }
        self.vertices = vertices
        self.smoothed = (payload["smoothed"] as? NSNumber)?.boolValue ?? false
    }

    /// Whether `payload` is a path's, as `init(payload:)` reads it.
    public static func isValid(payload: Any?) -> Bool {
        ROIPatientSpacePath(payload: payload) != nil
    }

    /// The vertices as a payload lists them.
    public var payloadPoints: [[NSNumber]] {
        vertices.map { [NSNumber(value: $0.x), NSNumber(value: $0.y), NSNumber(value: $0.z)] }
    }

    // MARK: - Curve

    /// The path as a line of points close enough to be drawn and measured as
    /// straight pieces, with where each vertex is on it.
    public struct Curve: Sendable, Equatable {
        public var points: [Point]
        /// The index in `points` of each vertex, in order.
        public var vertexSamples: [Int]

        /// The sum of the pieces, in millimetres.
        public var length: Double {
            var total = 0.0
            var i = 1
            while i < points.count {
                total += ROIPatientSpacePath.distance(points[i], points[i - 1])
                i += 1
            }
            return total
        }
    }

    /// The points of the smooth curve taken for each millimetre of it.
    public static let samplesPerMillimetre = 4.0

    /// The curve: the vertices themselves, or the smooth curve through them
    /// when the path is smoothed and can be (three vertices or more, no two
    /// consecutive ones at the same place).
    public func curve() -> Curve {
        if smoothed, let smooth = Self.smooth(vertices, density: Self.samplesPerMillimetre) { return smooth }
        return Curve(points: vertices, vertexSamples: Array(vertices.indices))
    }

    /// The length of the path, in millimetres.
    public var length: Double { curve().length }

    /// The cubic spline through `vertices`, with the distance along the path
    /// as its parameter, sampled `density` times a millimetre; nil when the
    /// path cannot be smoothed.
    ///
    /// It is the spline the outline of a planar ROI is smoothed with
    /// (`ROISpline`), with one more coordinate: a path whose vertices lie on
    /// one image, of square pixels, is the curve that image draws for the same
    /// vertices. Each end takes the vertex next to the other end as its
    /// neighbour beyond the path, as that spline does.
    static func smooth(_ vertices: [Point], density: Double) -> Curve? {
        let total = vertices.count
        guard total >= 3, density > 0 else { return nil }
        let count = total + 2
        var p = [Point](repeating: Point(), count: count)
        for i in 0..<total { p[i + 1] = vertices[i] }
        p[0] = p[count - 3]
        p[count - 1] = p[2]
        for i in 1..<count where p[i] == p[i - 1] { return nil }

        // h[i]: from point i to the next; d[i]: from the start to point i.
        var h = [Double](repeating: 0, count: count), d = [Double](repeating: 0, count: count)
        for i in 0..<(count - 1) {
            h[i] = distance(p[i + 1], p[i]) * density
            d[i + 1] = d[i] + h[i]
        }
        var a = [Double](repeating: 0, count: count), c = [Double](repeating: 0, count: count)
        for i in 2..<(count - 1) { a[i] = 2.0 * h[i - 1] / (h[i] + h[i - 1]) }
        for i in 1..<(count - 2) { c[i] = 2.0 * h[i] / (h[i] + h[i - 1]) }

        // The second derivatives, from the divided differences of the three
        // coordinates at once.
        var g = [Point](repeating: Point(), count: count), u = [Point](repeating: Point(), count: count)
        var gamma = [Double](repeating: 0, count: count + 1)
        for i in 1..<(count - 1) {
            g[i] = 6.0 * (((p[i - 1] - p[i]) / (d[i - 1] - d[i])) - ((p[i] - p[i + 1]) / (d[i] - d[i + 1]))) / (d[i - 1] - d[i + 1])
        }
        let b = 4.0
        var beta = b
        u[1] = g[1] / b
        for j in 2..<(count - 1) {
            gamma[j] = c[j - 1] / beta
            beta = b - a[j] * gamma[j]
            u[j] = (g[j] - a[j] * u[j - 1]) / beta
        }
        for j in stride(from: count - 2, through: 1, by: -1) {
            u[j] -= gamma[j + 1] * u[j + 1]
        }

        // On each interval S(t) = a + b t + c t2 + d t3, sampled at its start
        // and then at every whole t.
        var points: [Point] = []
        var vertexSamples: [Int] = []
        for i in 1..<(count - 2) {
            let cubic = (u[i + 1] - u[i]) / (3.0 * h[i])
            let linear = (p[i + 1] - p[i]) / h[i] - (h[i] / 3.0) * (u[i + 1] + 2.0 * u[i])
            vertexSamples.append(points.count)
            points.append(p[i])
            guard h[i] < 1e6 else { continue }
            var t = 1.0
            while t <= h[i] {
                points.append(p[i] + linear * t + u[i] * (t * t) + cubic * (t * t * t))
                t += 1
            }
        }
        // Whole steps may stop short of the last vertex: it is kept exact.
        vertexSamples.append(points.count)
        points.append(vertices[total - 1])
        return Curve(points: points, vertexSamples: vertexSamples)
    }

    // MARK: - On an image

    /// The depth an image shows, in millimetres from its plane: a slice is
    /// `half` thick on each side; a thick slab (`stacked`) runs from `lower`
    /// to `upper` and gives no vertex to drag.
    public struct Slab: Sendable, Equatable {
        public var half: Double
        public var lower: Double
        public var upper: Double
        public var stacked: Bool

        public init(half: Double, lower: Double, upper: Double, stacked: Bool) {
            self.half = half
            self.lower = lower
            self.upper = upper
            self.stacked = stacked
        }

        /// One slice, `half` thick on each side of its plane.
        public init(half: Double) {
            self.init(half: half, lower: -half, upper: half, stacked: false)
        }
    }

    /// A vertex that lies in the image's slice, where it projects.
    public struct Handle: Sendable, Equatable {
        public var vertex: Int
        public var point: CGPoint
    }

    /// What an image shows of a path, in the image's pixels.
    public struct Appearance: Sendable, Equatable {
        /// The vertices in the slice.
        public var handles: [Handle] = []
        /// The stretches of the path inside the slice, cut where it leaves it.
        public var runs: [[CGPoint]] = []
        /// Where the path goes through the image's plane.
        public var crossings: [CGPoint] = []
        /// The whole path where it projects on the image's plane, on an image
        /// the path reaches: the reader sees where the rest of it goes, as
        /// with a length between two images. Empty on the other images.
        public var outline: [CGPoint] = []

        /// False on an image the path does not reach.
        public var isVisible: Bool { !handles.isEmpty || !runs.isEmpty || !crossings.isEmpty }

        /// The points shown: the outline, which holds every other one.
        public var points: [CGPoint] { outline }
    }

    /// What the image of `plane` shows of `curve` within `slab`; nothing on a
    /// plane without valid geometry.
    public static func appearance(of curve: Curve, on plane: ROIImagePlane, slab: Slab) -> Appearance {
        var shown = Appearance()
        guard plane.isValid, !curve.points.isEmpty else { return shown }
        let o = plane.orientation
        let row = Point(o[0], o[1], o[2]), column = Point(o[3], o[4], o[5])
        let normal = Point(row.y * column.z - row.z * column.y, row.z * column.x - row.x * column.z, row.x * column.y - row.y * column.x)
        let origin = Point(plane.origin.x, plane.origin.y, plane.origin.z)

        var image: [CGPoint] = []
        var depth: [Double] = []
        image.reserveCapacity(curve.points.count)
        depth.reserveCapacity(curve.points.count)
        for point in curve.points {
            let offset = point - origin
            image.append(CGPoint(x: dot(offset, row) / plane.spacingX, y: dot(offset, column) / plane.spacingY))
            depth.append(dot(offset, normal))
        }

        var isShownVertex = Set<Int>()
        if !slab.stacked {
            for (vertex, sample) in curve.vertexSamples.enumerated() where sample < depth.count && abs(depth[sample]) <= slab.half {
                shown.handles.append(Handle(vertex: vertex, point: image[sample]))
                isShownVertex.insert(sample)
            }
        }

        func between(_ i: Int, _ j: Int, at level: Double) -> CGPoint {
            let t = (level - depth[i]) / (depth[j] - depth[i])
            return CGPoint(x: image[i].x + t * (image[j].x - image[i].x), y: image[i].y + t * (image[j].y - image[i].y))
        }
        func inside(_ value: Double) -> Bool { value >= slab.lower && value <= slab.upper }
        /// The side of the slab `value` is beyond.
        func limit(beyond value: Double) -> Double { value > slab.upper ? slab.upper : slab.lower }

        var run: [CGPoint] = []
        func close() {
            if run.count >= 2, run.contains(where: { $0 != run[0] }) { shown.runs.append(run) }
            run = []
        }
        if inside(depth[0]) { run.append(image[0]) }
        var i = 1
        while i < depth.count {
            let from = depth[i - 1], to = depth[i]
            switch (inside(from), inside(to)) {
            case (true, true):
                run.append(image[i])
            case (true, false):
                run.append(between(i - 1, i, at: limit(beyond: to)))
                close()
            case (false, true):
                run = [between(i - 1, i, at: limit(beyond: from)), image[i]]
            case (false, false):
                // Through the whole slab between two points of the curve.
                if (from < slab.lower && to > slab.upper) || (from > slab.upper && to < slab.lower) {
                    run = [between(i - 1, i, at: limit(beyond: from)), between(i - 1, i, at: limit(beyond: to))]
                    close()
                }
            }

            if (from < 0 && to > 0) || (from > 0 && to < 0) {
                shown.crossings.append(between(i - 1, i, at: 0))
            } else if to == 0, i + 1 < depth.count, from * depth[i + 1] < 0, !isShownVertex.contains(i) {
                shown.crossings.append(image[i])
            }
            i += 1
        }
        close()
        if shown.isVisible { shown.outline = image }
        return shown
    }

    // MARK: - Editing

    /// The path with vertex `index` at `point`; itself for an index it has not.
    public func moving(vertex index: Int, to point: Point) -> ROIPatientSpacePath {
        guard vertices.indices.contains(index) else { return self }
        var moved = self
        moved.vertices[index] = point
        return moved
    }

    /// The path moved as a whole by `offset`.
    public func translated(by offset: Point) -> ROIPatientSpacePath {
        ROIPatientSpacePath(vertices: vertices.map { $0 + offset }, smoothed: smoothed)
    }

    // MARK: - Arithmetic

    static func distance(_ a: Point, _ b: Point) -> Double {
        let d = a - b
        return dot(d, d).squareRoot()
    }

    private static func dot(_ a: Point, _ b: Point) -> Double {
        a.x * b.x + a.y * b.y + a.z * b.z
    }

    /// `-integerValue` of a number or a string; 0 for anything else.
    private static func integer(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? (value as? NSString)?.integerValue ?? 0
    }
}
