//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import simd

/// Spine landmark estimation adapted from MSK Measure by Oleksandr Berezovskyi (MIT).
/// A proposal is in image pixels, with (0.5, 0.5) at the first voxel centre.
public struct MSKSpineLandmarks: Sendable {
    public let slice: Int
    public let points: [SIMD2<Double>]

    public enum Failure: Error { case missingLevel, insufficientMask, missingArch }

    public struct Target: Sendable, Equatable {
        public let measurement: String
        public let title: String
        fileprivate let levels: [String]
    }

    // All automatic protocols here require a vertebral body. The atlas
    // lacks that landmark and C1–C2 has no intervertebral disc.
    private static let cervical = (2...7).map { "C\($0)" }
    private static let lumbar = (1...5).map { "L\($0)" }
    private static let vertebrae = cervical + (1...12).map { "T\($0)" } + lumbar + ["S1"]

    public static func supports(_ measurement: String) -> Bool {
        ["sp.lordosis", "sp.disc", "sp.listhesis", "sp.canalL", "sp.canalC"].contains(measurement)
    }

    /// Only adjacent anatomical levels form a segment. A gap in a segmentation
    /// must never silently turn L3 and L5 into a disc.
    public static func targets(for measurement: String, levels: Set<String>) -> [Target] {
        switch measurement {
        case "sp.disc", "sp.listhesis":
            return zip(vertebrae, vertebrae.dropFirst()).compactMap { up, low in
                guard levels.contains(up), levels.contains(low) else { return nil }
                return Target(measurement: measurement, title: up + "–" + low, levels: [up, low])
            }
        case "sp.canalC", "sp.canalL":
            return (measurement == "sp.canalL" ? lumbar : cervical).compactMap { name in
                guard levels.contains(name) else { return nil }
                return Target(measurement: measurement, title: name, levels: [name])
            }
        case "sp.lordosis":
            let needed = ["L1", "L2", "L5", "S1"]
            return levels.isSuperset(of: needed) ? [Target(measurement: measurement, title: "L1–S1", levels: needed)] : []
        default:
            return []
        }
    }

    /// A snapshot of the native label map, retaining its original storage.
    /// Numeric IDs are local to the mask. Only identified vertebrae participate.
    public struct Mask: Sendable {
        fileprivate let width: Int
        fileprivate let height: Int
        fileprivate let slices: Int
        fileprivate let bytes: Data
        fileprivate let stride: Int
        fileprivate let spacing: SIMD2<Double>
        fileprivate let posterior: SIMD2<Double>
        fileprivate let inferior: SIMD2<Double>
        fileprivate let levels: [Int: String]

        public init?(width: Int, height: Int, slices: Int, bytes: Data, bytesPerLabel: Int,
                     levels: [Int: String], spacing: SIMD2<Double>, row: SIMD3<Double>, column: SIMD3<Double>) {
            guard width > 0, height > 0, slices > 0, width <= 16_384, height <= 16_384,
                  (1...2).contains(bytesPerLabel), width * height <= 16_777_216,
                  bytes.count / (width * height * bytesPerLabel) == slices,
                  bytes.count % (width * height * bytesPerLabel) == 0,
                  spacing.x.isFinite, spacing.y.isFinite, spacing.min() > 0, spacing.max() < 100,
                  abs(simd_length(row) - 1) < 0.001, abs(simd_length(column) - 1) < 0.001,
                  abs(simd_dot(row, column)) < 0.001, abs(simd_cross(row, column).x) >= 0.94,
                  levels.keys.allSatisfy({ $0 > 0 && $0 <= (bytesPerLabel == 1 ? 255 : 65535) }),
                  Set(levels.values).count == levels.count else { return nil }
            self.width = width
            self.height = height
            self.slices = slices
            self.bytes = bytes
            self.stride = bytesPerLabel
            self.spacing = spacing
            self.levels = levels
            posterior = simd_normalize(SIMD2(row.y, column.y))
            inferior = simd_normalize(SIMD2(-row.z, -column.z))
        }

        /// Select the nearest common slice to the centre of the requested
        /// vertebrae. A large unrelated level cannot move the selected plane.
        fileprivate func plane(_ target: Target) throws -> (Int, [UInt8]) {
            let required = target.levels
            guard Set(levels.values).isSuperset(of: required) else { throw Failure.missingLevel }
            var table = [UInt8](repeating: 0, count: stride == 1 ? 256 : 65536)
            for (value, name) in levels {
                if let index = required.firstIndex(of: name) {
                    table[value] = UInt8(index + 1)
                }
            }
            let area = width * height
            return try bytes.withUnsafeBytes { raw -> (Int, [UInt8]) in
                func label(_ index: Int) -> UInt8 {
                    let id = stride == 1 ? Int(raw[index]) : Int(raw.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self))
                    return table[id]
                }
                var candidates = [Int]()
                var total = 0.0, weighted = 0.0
                var counts = [Int](repeating: 0, count: required.count + 1)
                for z in 0..<slices {
                    for i in counts.indices { counts[i] = 0 }
                    for i in z * area..<(z + 1) * area {
                        if i & 65535 == 0 { try Task.checkCancellation() }
                        counts[Int(label(i))] += 1
                    }
                    let count = Double(area - counts[0])
                    total += count
                    weighted += count * Double(z)
                    if counts.dropFirst().allSatisfy({ Double($0) * spacing.x * spacing.y >= 60 }) {
                        candidates.append(z)
                    }
                }
                guard total > 0 else { throw Failure.missingLevel }
                let center = weighted / total
                guard let z = candidates.min(by: { abs(Double($0) - center) < abs(Double($1) - center) })
                else { throw Failure.insufficientMask }
                var result = [UInt8](repeating: 0, count: area)
                for i in result.indices {
                    if i & 65535 == 0 { try Task.checkCancellation() }
                    result[i] = label(z * area + i)
                }
                return (z, result)
            }
        }
    }

    private typealias Point = SIMD2<Double>

    private struct Body {
        let samples: [Point]
        let center: Point

        func extent(_ direction: Point) -> (Double, Double) {
            var lo = Double.infinity, hi = -Double.infinity
            for point in samples {
                let s = simd_dot(point, direction)
                lo = min(lo, s)
                hi = max(hi, s)
            }
            return (lo, hi)
        }
    }

    /// Separate the largest four-connected component of each level from its
    /// posterior arch. Keep the arch in the plane for canal measurement.
    private static func bodies(_ plane: inout [UInt8], count: Int, mask: Mask) throws -> [Body] {
        let w = mask.width
        var seen = [Bool](repeating: false, count: plane.count)
        var best = [[Int]](repeating: [], count: count)
        for start in plane.indices {
            if start & 65535 == 0 { try Task.checkCancellation() }
            let value = plane[start]
            guard value != 0, !seen[start] else { continue }
            var queue = [start], head = 0
            seen[start] = true
            func visit(_ i: Int) {
                if !seen[i], plane[i] == value {
                    seen[i] = true
                    queue.append(i)
                }
            }
            while head < queue.count {
                if head & 4095 == 0 { try Task.checkCancellation() }
                let i = queue[head]
                head += 1
                if i % w > 0 { visit(i - 1) }
                if i % w + 1 < w { visit(i + 1) }
                if i >= w { visit(i - w) }
                if i + w < plane.count { visit(i + w) }
            }
            let j = Int(value) - 1
            // For a canal, the remaining components will be searched for the
            // arch. Reject isolated samples and one-dimensional streaks.
            if count == 1 && (queue.count < 4 || !queue.contains(where: { $0 % w != start % w })
                              || !queue.contains(where: { $0 / w != start / w })) {
                for i in queue { plane[i] = 0 }
                continue
            }
            if queue.count > best[j].count { best[j] = queue }
        }
        return try best.map { component in
            guard Double(component.count) * mask.spacing.x * mask.spacing.y >= 60,
                  component.count <= 1_048_576 else { throw Failure.insufficientMask }
            var sum = Point.zero
            let samples = component.map { i in
                plane[i] = 0
                let p = Point(Double(i % w) + 0.5, Double(i / w) + 0.5) * mask.spacing
                sum += p
                return p
            }
            let body = Body(samples: samples, center: sum / Double(component.count))
            let (front, back) = body.extent(mask.posterior)
            let (top, bottom) = body.extent(mask.inferior)
            guard back - front >= 5, bottom - top >= 5 else { throw Failure.insufficientMask }
            return body
        }
    }

    private static func transverse(_ axis: Point, mask: Mask) -> Point {
        let v = Point(-axis.y, axis.x)
        return simd_dot(v, mask.posterior) > 0 ? v : -v
    }

    /// Estimate the endplate using the central 70% of the outward contour.
    /// Refit along its own normal and stop the ends at the first rounded rim.
    private static func plate(_ body: Body, facing: Point, mask: Mask,
                              within reference: Body? = nil) throws -> (front: Point, back: Point) {
        var axis = simd_normalize(facing)
        for pass in 0..<3 {
            try Task.checkCancellation()
            let across = transverse(axis, mask: mask)
            var (lo, hi) = body.extent(across)
            if let reference {
                let (a, b) = reference.extent(across)
                lo = max(lo, a - 3)
                hi = min(hi, b + 3)
            }
            let pitch = simd_abs(across * mask.spacing).max()
            let offset = simd_abs(axis * mask.spacing).max() * 0.5
            let bins = ceil((hi - lo) / pitch)
            guard bins >= 6, bins <= 32768 else { throw Failure.insufficientMask }
            let n = Int(bins)
            var edge = [Double](repeating: -.infinity, count: n)
            for point in body.samples {
                let k = floor((simd_dot(point, across) - lo) / pitch)
                if k >= 0, k < bins { edge[Int(k)] = max(edge[Int(k)], simd_dot(point, axis) + offset) }
            }
            func x(_ i: Int) -> Double { lo + (Double(i) + 0.5) * pitch }
            var mean = Point.zero, length = 0.0
            let middle = Int(0.15 * bins)..<Int(0.85 * bins)
            for i in middle where edge[i].isFinite {
                mean += Point(x(i), edge[i])
                length += 1
            }
            guard length >= 5 else { throw Failure.insufficientMask }
            mean /= length
            var variance = 0.0, covariance = 0.0
            for i in middle where edge[i].isFinite {
                let s = x(i) - mean.x
                variance += s * s
                covariance += s * (edge[i] - mean.y)
            }
            guard variance > 1e-9 else { throw Failure.insufficientMask }
            let slope = covariance / variance
            func fit(_ i: Int) -> Double { mean.y + slope * (x(i) - mean.x) }
            func close(_ i: Int) -> Bool { abs(edge[i] - fit(i)) < 1.5 * max(1, pitch) }
            var first = n / 2, last = n / 2
            guard close(first) else { throw Failure.insufficientMask }
            while first > 0, close(first - 1) { first -= 1 }
            while last < n - 1, close(last + 1) { last += 1 }
            guard last - first >= 4 else { throw Failure.insufficientMask }
            let a = across * x(first) + axis * fit(first)
            let b = across * x(last) + axis * fit(last)
            let normal = simd_normalize(axis - across * slope)
            if pass == 2 || simd_dot(axis, normal) > 0.99985 { return (a, b) }
            axis = normal
        }
        throw Failure.insufficientMask
    }

    private static func canal(_ body: Body, arch: [UInt8], mask: Mask) throws -> [Point] {
        let across = transverse(mask.inferior, mask: mask)
        // Clip the physical midline through the centroid to each labelled
        // pixel rectangle. Sampling discrete steps with floor() would put a
        // mirrored wall half a sample farther away than the original wall.
        func crossing(_ pixel: Point) -> ClosedRange<Double>? {
            let delta = pixel - body.center
            var lower = -Double.infinity, upper = Double.infinity
            for i in 0..<2 {
                let half = mask.spacing[i] / 2
                if abs(across[i]) < 1e-12 {
                    guard abs(delta[i]) <= half else { return nil }
                } else {
                    let a = (delta[i] - half) / across[i], b = (delta[i] + half) / across[i]
                    lower = max(lower, min(a, b))
                    upper = min(upper, max(a, b))
                }
            }
            return upper - lower > 1e-9 ? lower...upper : nil
        }
        var back = -Double.infinity
        for (i, p) in body.samples.enumerated() {
            if i & 4095 == 0 { try Task.checkCancellation() }
            if let span = crossing(p) { back = max(back, span.upperBound) }
        }
        guard back.isFinite else { throw Failure.insufficientMask }
        var front = Double.infinity
        for i in arch.indices {
            if i & 65535 == 0 { try Task.checkCancellation() }
            guard arch[i] != 0 else { continue }
            let center = Point(Double(i % mask.width) + 0.5, Double(i / mask.width) + 0.5) * mask.spacing
            if let span = crossing(center), span.lowerBound > back { front = min(front, span.lowerBound) }
        }
        guard front - back >= 1, front - back < 45 else { throw Failure.missingArch }
        return [body.center + back * across, body.center + front * across]
    }

    public static func suggest(_ target: Target, in mask: Mask) throws -> Self {
        var (slice, plane) = try mask.plane(target)
        let bones = try bodies(&plane, count: target.levels.count, mask: mask)
        for (up, low) in zip(bones, bones.dropFirst()) {
            guard simd_dot(low.center - up.center, mask.inferior) > 0 else { throw Failure.insufficientMask }
        }
        let points: [Point]
        switch target.measurement {
        case "sp.lordosis":
            let top = try plate(bones[0], facing: bones[0].center - bones[1].center, mask: mask)
            let bottom = try plate(bones[3], facing: bones[2].center - bones[3].center, mask: mask, within: bones[2])
            points = [top.front, top.back, bottom.front, bottom.back]
        case "sp.disc", "sp.listhesis":
            let axis = bones[1].center - bones[0].center
            let top = try plate(bones[0], facing: axis, mask: mask)
            let bottom = try plate(bones[1], facing: -axis, mask: mask, within: target.levels.last == "S1" ? bones[0] : nil)
            guard simd_dot(bottom.front - top.front, axis) > 1e-9,
                  simd_dot(bottom.back - top.back, axis) > 1e-9 else { throw Failure.insufficientMask }
            points = target.measurement == "sp.disc" ? [top.front, bottom.front, top.back, bottom.back] :
                [top.back, bottom.back, bottom.front]
        default:
            points = try canal(bones[0], arch: plane, mask: mask)
        }
        let pixels = points.map { $0 / mask.spacing }
        guard pixels.allSatisfy({ $0.x >= 0 && $0.x < Double(mask.width) && $0.y >= 0 && $0.y < Double(mask.height) })
        else { throw Failure.insufficientMask }
        return Self(slice: slice, points: pixels)
    }
}
