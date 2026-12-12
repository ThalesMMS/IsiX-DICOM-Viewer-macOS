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
import Testing
import IsiXImaging

@Test func mprAlignmentPreservesTriadAndPatientAxes() throws {
    let x = SIMD3<Double>(1, 0, 0), y = SIMD3<Double>(0, 1, 0)
    let a = SIMD3<Double>(-100, 2, 5), b = SIMD3<Double>(12, 6, 1), c = SIMD3<Double>(4, 7, 10)
    let r = try #require(MPRPlaneAlignment.rotation(row: x, column: y, a: a, b: b, c: c))
    #expect(simd_distance(r * x, simd_normalize(b - a)) < 1e-10)
    #expect(abs(simd_dot(r * simd_cross(x, y), c - a)) < 1e-10)
    #expect(abs(r.determinant - 1) < 1e-10)
    #expect(MPRPlaneAlignment.rotation(row: x, column: y, a: a, b: b, c: b) == nil)
}
