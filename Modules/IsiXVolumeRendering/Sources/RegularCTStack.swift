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

/// A single conventional CT stack. Patient-space directions follow increasing
/// column, row and slice indices. No resampling of gaps or gantry tilt.
public struct RegularCTStack {
    public struct Slice {
        public let key: String
        public let columns, rows: Int
        public let origin, x, y: SIMD3<Double>
        public let spacing: SIMD2<Double>
        public let group: [String]
        public let step: Double?

        public init?(key: String, columns: Int, rows: Int, position: [Double], orientation: [Double],
                     pixelSpacing: [Double], group: [String], spacingBetweenSlices: Double?) {
            guard (2...2048).contains(columns), (2...2048).contains(rows), position.count == 3,
                  orientation.count == 6, pixelSpacing.count == 2, !key.isEmpty,
                  position.allSatisfy({ $0.isFinite }), orientation.allSatisfy({ $0.isFinite }),
                  pixelSpacing.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
            let u = SIMD3<Double>(orientation.prefix(3)), v = SIMD3<Double>(orientation.suffix(3))
            guard abs(length(u) - 1) < 0.0001, abs(length(v) - 1) < 0.0001, abs(dot(u,v)) < 0.0001 else { return nil }
            self.key = key
            self.columns = columns
            self.rows = rows
            self.origin = SIMD3(position)
            x = normalize(u)
            y = normalize(v - dot(v, x) * x)
            spacing = SIMD2(pixelSpacing[1], pixelSpacing[0])
            self.group = group
            self.step = spacingBetweenSlices
        }
    }

    public let first: Slice
    public let normal: SIMD3<Double>
    public let step: Double
    public let keys: [String]

    public init?(_ slices: [Slice]) {
        guard let ref = slices.first, (3...2048).contains(slices.count),
              slices.count * ref.columns * ref.rows <= 64 * 1024 * 1024,
              Set(slices.map(\.key)).count == slices.count else { return nil }
        let n = normalize(cross(ref.x, ref.y))
        let ordered = slices.sorted { dot($0.origin, n) < dot($1.origin, n) }
        let base = ordered[0]
        let dz = dot(ordered[ordered.count-1].origin - base.origin, n) / Double(ordered.count - 1)
        guard dz.isFinite, dz > 0.01 else { return nil }
        for (index, s) in ordered.enumerated() {
            let expected = base.origin + n * (Double(index) * dz)
            guard s.columns == ref.columns, s.rows == ref.rows, s.group == ref.group,
                  distance(s.x, ref.x) < 0.0001, distance(s.y, ref.y) < 0.0001,
                  distance(s.spacing, ref.spacing) < 0.0001,
                  distance(s.origin, expected) < min(0.05, dz * 0.02) else { return nil }
            if let step = s.step, !step.isFinite || abs(step - dz) > 0.01 { return nil }
        }
        first = base
        normal = n
        step = dz
        keys = ordered.map(\.key)
    }
}
