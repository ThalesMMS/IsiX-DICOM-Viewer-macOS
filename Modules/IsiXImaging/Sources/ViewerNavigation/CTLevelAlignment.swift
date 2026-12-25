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

/// One-dimensional, reversible navigation only. A matching level is not a
/// rigid registration and must not be used for projecting points or ROIs.
public struct CTLevelAlignment: Sendable {
    public struct Slice: Sendable {
        public let center: SIMD3<Float>
        public let normal: SIMD3<Float>
        public let hu: [Float]
        public init(center: SIMD3<Float>, normal: SIMD3<Float>, hu: [Float]) {
            self.center = center
            self.normal = normal
            self.hu = hu
        }
    }
    public let offsetMM: Double
    public let correlation: Double
    public let overlap: Double
    public let margin: Double
    public let forward: [Int?]
    public let reverse: [Int?]

    private struct Profile {
        var samples = [(z: Double, values: SIMD4<Double>)]()
        let spacing: Double
        var start: Double { samples[0].z }
        var end: Double { samples[samples.count-1].z }
        var span: Double { end - start }

        init?(_ slices: [Slice], along axis: SIMD3<Float>) {
            guard (12...4096).contains(slices.count) else { return nil }
            for slice in slices {
                let z = Double(simd_dot(axis, slice.center))
                guard z.isFinite, abs(z) < 1e6, abs(simd_length(slice.normal)-1) < 0.001,
                      abs(simd_dot(slice.normal, axis)) > 0.999,
                      slice.hu.count >= 64 else { return nil }
                var bins = SIMD4<Double>.zero
                for x in slice.hu {
                    guard x.isFinite else { return nil }
                    if x > -450 { bins[0] += 1 }
                    if x > -160 && x < -40 { bins[1] += 1 }
                    if x > 300 { bins[2] += 1 }
                    if x > -900 && x <= -450 { bins[3] += 1 }
                }
                samples.append((z, bins / Double(slice.hu.count)))
            }
            samples.sort { $0.z < $1.z }
            let gaps = zip(samples.dropFirst(), samples).map { $0.z - $1.z }
            let step = gaps.sorted()[gaps.count/2]
            guard step > 0.1, step <= 12, gaps.allSatisfy({ $0 > 0.5*step && $0 < 1.6*step }) else { return nil }
            spacing = step
        }

        func value(at z: Double, index: inout Int) -> SIMD4<Double> {
            while index+1 < samples.count-1 && samples[index+1].z < z { index += 1 }
            let a = samples[index], b = samples[index+1]
            return a.values + (b.values - a.values) * ((z-a.z)/(b.z-a.z))
        }
    }

    public static func estimate(_ a: [Slice], _ b: [Slice]) -> Self? {
        guard let axis = a.first?.normal, let left = Profile(a, along: axis),
              let right = Profile(b, along: axis) else { return nil }
        let shorter = min(left.span,right.span)
        let step = max(0.5, min(left.spacing,right.spacing)/2, max(left.span,right.span)/800)
        let scale = max(left.spacing,right.spacing)
        let minimum = max(shorter*0.6, 10*scale)
        guard minimum <= shorter else { return nil }
        typealias Peak = (score: Double, shift: Double, overlap: Double)
        var candidates = [Peak]()
        let origin = right.start-left.start
        // Sample the overlap in millimetres, not by acquisition index. A
        // clipped channel limits the influence of unexpected contrast changes.
        for k in Int(((minimum-left.span)/step).rounded(.up))...Int(((right.span-minimum)/step).rounded(.down)) {
            guard !Task.isCancelled else { return nil }
            let shift = origin + Double(k)*step
            let low = max(left.start,right.start-shift), high = min(left.end,right.end-shift)
            var i = 0, j = 0, count = 0.0
            var x = SIMD4<Double>.zero, xx = x, y = x, yy = x, xy = x
            for z in stride(from: low, through: high, by: max(scale/2,step)) {
                let p = left.value(at: z, index: &i)
                let q = right.value(at: z+shift, index: &j)
                count += 1
                x += p; xx += p*p; y += q; yy += q*q; xy += p*q
            }
            let u = xx - x*x/count, v = yy - y*y/count, cross = xy - x*y/count
            var score = 0.0, total = 0.0
            for c in 0..<4 {
                let d = (u[c]*v[c]).squareRoot()
                let weight = min(0.04, (max(u[c],v[c])/count).squareRoot())
                guard weight > 0.005 else { continue }
                // A flat channel on just one side counts against agreement.
                // Otherwise a shared linear trend could mask missing peaks.
                if d > count*0.000025 { score += weight * cross[c]/d }
                total += weight
            }
            if total >= 0.02 { candidates.append((score/total,shift,(high-low)/shorter)) }
        }
        guard let peak = candidates.max(by: { $0.score < $1.score }), peak.score >= 0.85 else { return nil }
        let separated = candidates.filter { abs($0.shift-peak.shift) >= max(3*scale, 8) }
        guard let second = separated.map(\.score).max(), peak.score-second >= 0.06 else { return nil }
        let sync = SliceSynchronizer(parallelPlaneTolerance: 0.05, syncPlaneTolerance: 0.05)
        func indices(_ source: [Slice], _ target: [Slice], _ offset: Double, _ spacing: Double) -> [Int?] {
            let planes = target.map { SliceSynchronizer.Plane(normal: axis, origin: $0.center, matchesType: false) }
            return source.map { slice in
                if Task.isCancelled { return nil }
                let point = slice.center + axis * Float(offset)
                let result = sync.nearestPlane(to: point, among: planes, parallelTo: nil, current: nil, currentNormal: nil)
                return abs(result.distance) <= Float(spacing*0.8) ? result.index : nil
            }
        }
        return Self(offsetMM: peak.shift, correlation: peak.score, overlap: peak.overlap, margin: peak.score-second,
                    forward: indices(a,b,peak.shift,right.spacing), reverse: indices(b,a,-peak.shift,left.spacing))
    }
}
