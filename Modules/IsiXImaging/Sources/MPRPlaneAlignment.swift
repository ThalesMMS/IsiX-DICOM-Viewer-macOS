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

/// Rigid rotation from the current image axes to a basis on three patient
/// points. Apply it to the whole triad to preserve the inter-plane angles.
public enum MPRPlaneAlignment {
    public static func rotation(row: SIMD3<Double>, column: SIMD3<Double>,
                                a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>) -> simd_double3x3? {
        func basis(_ x: SIMD3<Double>, _ y: SIMD3<Double>) -> simd_double3x3? {
            let z = simd_cross(x, y)
            guard simd_length(x).isFinite, simd_length(x) > 1e-8,
                  simd_length(z).isFinite, simd_length(z) > 1e-8 else { return nil }
            let u = simd_normalize(x), n = simd_normalize(z)
            return simd_double3x3(columns: (u, simd_cross(n, u), n))
        }
        guard let source = basis(row, column), let target = basis(b - a, c - a) else { return nil }
        return target * source.transpose
    }
}
