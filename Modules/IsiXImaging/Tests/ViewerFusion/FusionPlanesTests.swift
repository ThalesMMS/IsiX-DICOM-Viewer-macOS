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
import Testing
@testable import IsiXImaging

@Suite struct FusionPlanesTests {

    /// An axial orientation turned within its plane.
    private func axial(turned degrees: Double) -> [Float] {
        let angle = degrees * .pi / 180
        let c = Float(cos(angle)), s = Float(sin(angle))
        return [c, s, 0, -s, c, 0, 0, 0, 1]
    }

    @Test func seriesTurnedWithinThePlaneAreNotAligned() {
        let tolerance: Float = 0.01   // PARALLELPLANETOLERANCE as registered
        let base = axial(turned: 0)
        for (degrees, expected) in [(0.0, FusionPlanes.aligned), (0.3, .aligned), (5, .turnedInPlane), (-8, .turnedInPlane), (180, .turnedInPlane)] {
            #expect(FusionPlanes.relation(base, axial(turned: degrees), tolerance: tolerance) == expected, "\(degrees)°")
            #expect(FusionPlanes.relation(axial(turned: degrees), base, tolerance: tolerance) == expected, "\(degrees)°")
        }
        // Two series planned with the same turn are aligned.
        #expect(FusionPlanes.relation(axial(turned: 8), axial(turned: 8), tolerance: tolerance) == .aligned)
    }

    @Test func differentNormalsAreNotParallel() {
        let tolerance: Float = 0.01
        let sagittal: [Float] = [0, 1, 0, 0, 0, -1, -1, 0, 0]
        let flipped: [Float] = [1, 0, 0, 0, -1, 0, 0, 0, -1]
        #expect(FusionPlanes.relation(axial(turned: 0), sagittal, tolerance: tolerance) == .notParallel)
        #expect(FusionPlanes.relation(axial(turned: 0), flipped, tolerance: tolerance) == .notParallel)
        // Without an orientation nothing is known; one alone is not parallel, as before.
        let none = [Float](repeating: 0, count: 9)
        #expect(FusionPlanes.relation(none, none, tolerance: tolerance) == .aligned)
        #expect(FusionPlanes.relation(axial(turned: 0), none, tolerance: tolerance) == .notParallel)
        #expect(FusionPlanes.relation(axial(turned: 0), [0, 0, 0, 0, 0, 0, 0, 0, 1], tolerance: tolerance) == .aligned)
    }

    /// Reorienting a turned series: a voxel of the output grid, at the fixed
    /// series' position, is read in the turned series at the same point of the
    /// patient, at the centre and at the edge.
    @Test func reorientingATurnedSeriesKeepsEachPointOfThePatient() {
        let fixed = axial(turned: 0), turned = axial(turned: 8)
        let matrix = PointRegistration.orientationTransform(sensor: turned, model: fixed)
        for patient in [[Float(5), -10, 20], [92, -10, 20], [5, 77, 20], [-82, -97, 20]] {
            let there = PointRegistration.rotated(patient, fixed), here = PointRegistration.rotated(patient, turned)
            for row in 0..<3 {
                let mapped = matrix[3 * row] * Double(there[0]) + matrix[3 * row + 1] * Double(there[1]) + matrix[3 * row + 2] * Double(there[2])
                #expect(abs(mapped - Double(here[row])) < 0.01)
            }
        }
    }
}
