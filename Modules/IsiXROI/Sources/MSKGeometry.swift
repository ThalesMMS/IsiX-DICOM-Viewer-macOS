//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import simd

// Geometry adapted from MSK Measure. The construction lives entirely in the
// patient's coordinate system, so non-square pixels need no special drawing
// correction here. The viewer maps each primitive back to its own slice.
private typealias V = SIMD3<Double>

extension MSKMeasurement {
    /// The viewer must establish a common frame of reference before combining
    /// slices and use LPS axes for signed femoral torsion. Pixel measurements
    /// require a single image. The reference plane belongs to landmark A.
    public func compute(_ points: [MSKLandmark]) -> MSKResult? {
        guard points.count == formula.count, points.count == steps.count,
              let first = points.first, let normal = direction(first.normal) else { return nil }

        var offsets: [Double] = []
        var projected: [V] = []
        for landmark in points {
            guard first.calibrated == landmark.calibrated,
                  let n = direction(landmark.normal), abs(simd_dot(normal, n)) >= 1 - 1e-6,
                  finite(landmark.point) else { return nil }
            let offset = simd_dot(landmark.point - first.point, normal)
            guard first.calibrated || abs(offset) < 1e-9 else { return nil }
            offsets.append(offset)
            projected.append(landmark.point - normal * offset)
        }

        var construction = Construction(normal: normal, offsets: offsets)
        guard let value = construction.evaluate(formula, projected), value.isFinite,
              construction.primitives.allSatisfy({ finite($0.a) && finite($0.b) }) else { return nil }
        return MSKResult(value: value, unit: unit == "mm" && !first.calibrated ? "px" : unit,
                         calibrated: first.calibrated, primitives: construction.primitives)
    }
}

private func finite(_ v: V) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }

private func direction(_ v: V) -> V? {
    let length = simd_length(v)
    return length.isFinite && length > 1e-9 ? v / length : nil
}

private func angle(_ u: V, _ v: V, unoriented: Bool = false) -> Double? {
    guard let a = direction(u), let b = direction(v) else { return nil }
    let dot = simd_dot(a, b)
    return atan2(simd_length(simd_cross(a, b)), unoriented ? abs(dot) : dot) * 180 / .pi
}

private func circleCenter(_ a: V, _ b: V, _ c: V) -> V? {
    let ab = b - a, ac = c - a
    guard let u = direction(ab), let v = direction(ac), direction(b - c) != nil,
          simd_length(simd_cross(u, v)) > 1e-6 else { return nil }
    let n = simd_cross(ab, ac)
    let x = simd_cross(n, ab) * simd_length_squared(ac)
    let y = simd_cross(ac, n) * simd_length_squared(ab)
    return a + (x + y) / (2 * simd_length_squared(n))
}

private struct Construction {
    let normal: V
    let offsets: [Double]
    var primitives: [MSKPrimitive] = []

    mutating func add(_ kind: MSKPrimitive.Kind, _ a: V, _ b: V, host: Int = 0) {
        // Zero projected offset is a valid measurement. Avoid a collapsed ROI.
        guard a != b else { return }
        let lift = normal * offsets[host]
        primitives.append(MSKPrimitive(kind: kind, host: host, a: a + lift, b: b + lift))
    }

    mutating func evaluate(_ formula: MSKMeasurement.Formula, _ p: [V]) -> Double? {
        let a = p[0], b = p[1]
        switch formula {
        case .distance, .meanHeight, .ratio:
            guard direction(b - a) != nil else { return nil }
            let ab = simd_distance(a, b)
            add(.segment, a, b)
            if formula == .distance { return ab }
            let other = formula == .ratio ? 1 : 2
            let from = p[other], to = p[other + 1]
            guard direction(to - from) != nil else { return nil }
            add(.segment, from, to, host: other)
            let length = simd_distance(from, to)
            return formula == .ratio ? length / ab : (ab + length) / 2

        case .vertebralSlip:
            let c = p[2]
            guard let axis = direction(c - b) else { return nil }
            let offset = simd_dot(a - b, axis)
            add(.segment, b, c, host: 1)
            add(.segment, b, b + axis * offset, host: 1)
            return 100 * offset / simd_distance(b, c)

        case .tibialOffset:
            guard let axis = direction(b - a) else { return nil }
            let c = p[2], d = p[3]
            let displacement = simd_dot(d - c, axis)
            add(.line, a, b)
            add(.segment, c, a + axis * simd_dot(c - a, axis), host: 2)
            add(.segment, d, d - axis * displacement, host: 3)
            return abs(displacement)

        case .trochlearDepth:
            guard let axis = direction(b - a) else { return nil }
            add(.line, a, b)
            var depths: [Double] = []
            for point in p.dropFirst(2) {
                let foot = a + axis * simd_dot(point - a, axis)
                depths.append(simd_distance(point, foot))
                add(.segment, point, foot)
            }
            return (depths[0] + depths[2]) / 2 - depths[1]

        case .vertex, .supplement, .calcanealPitch:
            let tip = formula == .calcanealPitch ? a : b
            let end = formula == .calcanealPitch ? b : a
            guard let degrees = angle(end - tip, p[2] - tip) else { return nil }
            let style: MSKPrimitive.Kind = formula == .vertex ? .segment : .line
            add(style, tip, end)
            add(style, tip, p[2])
            return formula == .supplement ? 180 - degrees : degrees

        case .axes, .acetabularVersion, .femoralVersion:
            let c = p[2], d = p[3]
            guard let degrees = angle(b - a, d - c, unoriented: true) else { return nil }
            add(.line, a, b)
            add(.line, c, d, host: 2)
            if formula == .axes { return degrees }
            if formula == .acetabularVersion {
                return simd_dot(a - b, d - c) < 0 ? degrees - 90 : 90 - degrees
            }

            // The same positive sign means anterior on either side of the body.
            // Refuse a plane that cannot distinguish anterior from posterior.
            let anterior = V(0, -1, 0)
            guard let axial = direction(simd_cross(normal, d - c)) else { return nil }
            let projection = simd_dot(axial, anterior)
            guard abs(projection) > 1e-6 else { return nil }
            return simd_dot(a - b, axial) * projection < 0 ? -degrees : degrees

        case .tibialSlope:
            guard direction(b - a) != nil, direction(p[3] - p[2]) != nil else { return nil }
            let top = (a + b) / 2, bottom = (p[2] + p[3]) / 2
            guard let degrees = angle(top - bottom, p[5] - p[4], unoriented: true) else { return nil }
            add(.segment, a, b)
            add(.segment, p[2], p[3], host: 2)
            add(.line, bottom, top)
            add(.line, p[4], p[5], host: 4)
            return 90 - degrees

        case .alpha, .centerEdge, .neckShaft:
            guard let center = circleCenter(a, b, p[2]) else { return nil }
            let d = p[3]
            add(.circle, center, a)
            add(formula == .neckShaft ? .line : .segment, center, d)
            if formula == .alpha {
                add(.segment, center, p[4])
                return angle(d - center, p[4] - center)
            }
            let axis = p[5] - p[4]
            add(.line, p[4], p[5], host: 4)
            if formula == .neckShaft { return angle(center - d, axis) }
            guard let vertical = direction(simd_cross(normal, axis)) else { return nil }
            let length = simd_distance(center, a) * 1.8
            let up = simd_dot(vertical, d - center) < 0 ? -vertical : vertical
            add(.segment, center, center + up * length)
            return angle(vertical, d - center, unoriented: true)

        case .glenoidVersion:
            let middle = (a + b) / 2
            let medial = p[2] - middle
            guard let degrees = angle(b - a, medial, unoriented: true) else { return nil }
            add(.line, a, b)
            add(.segment, p[2], middle, host: 2)
            return simd_dot(b - a, medial) > 0 ? degrees - 90 : 90 - degrees
        }
    }
}
