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

/// The similarity that carries the model points onto the sensor points.
struct PointSetRegistrationTests {

    private func apply(_ m: [Double], _ p: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(m[0] * p.x + m[1] * p.y + m[2] * p.z + m[3],
              m[4] * p.x + m[5] * p.y + m[6] * p.z + m[7],
              m[8] * p.x + m[9] * p.y + m[10] * p.z + m[11])
    }

    private func close(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool {
        abs(a.x - b.x) < 1e-5 && abs(a.y - b.y) < 1e-5 && abs(a.z - b.z) < 1e-5
    }

    @Test func aRotationScaleAndShiftIsFound() throws {
        let model: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(10, 0, 0), SIMD3(10, 10, 0), SIMD3(0, 10, 5)]
        // A quarter turn about z, twice the size, then (5, -3, 2).
        let sensor = model.map { SIMD3(-2 * $0.y + 5, 2 * $0.x - 3, 2 * $0.z + 2) }
        let matrix = try #require(PointSetRegistration.similarity(model: model, sensor: sensor))
        for (from, to) in zip(model, sensor) { #expect(close(apply(matrix, from), to)) }
        #expect(Array(matrix[12...]) == [0, 0, 0, 1])
    }

    @Test func theRigidRegistrationKeepsTheSize() throws {
        let model: [SIMD3<Double>] = [SIMD3(-60, -40, -30), SIMD3(55, -35, 10), SIMD3(5, 70, 25), SIMD3(-20, 10, 80)]
        // A quarter turn about z, then (5, -3, 2).
        func moved(_ p: SIMD3<Double>) -> SIMD3<Double> { SIMD3(-p.y + 5, p.x - 3, p.z + 2) }
        let exact = try #require(PointSetRegistration.rigid(model: model, sensor: model.map(moved)))
        for p in model { #expect(close(apply(exact, p), moved(p))) }

        // Marked off by a few millimetres, outwards, and one of them by 15: the similarity takes it as a scale.
        for off in [[SIMD3(-1.0, -1.0, -1.5), SIMD3(1.0, -1.0, 0.5), SIMD3(0.0, 1.5, 1.0), SIMD3(-0.5, 0.5, 1.5)],
                    [SIMD3(0, 0, 0), SIMD3(0, 0, 0), SIMD3(0, 0, 0), SIMD3(0.0, 0.0, 15.0)]] {
            let sensor = zip(model, off).map { moved($0 + $1) }
            func sizes(_ m: [Double]) -> [Double] {
                (0..<3).map { c in (m[c] * m[c] + m[4 + c] * m[4 + c] + m[8 + c] * m[8 + c]).squareRoot() }
            }
            let rigid = try #require(PointSetRegistration.rigid(model: model, sensor: sensor))
            let similarity = try #require(PointSetRegistration.similarity(model: model, sensor: sensor))
            #expect(sizes(rigid).allSatisfy { abs($0 - 1) < 1e-6 })
            #expect(sizes(similarity).allSatisfy { $0 > 1.01 })
            // The same rotation, and the centre of the points on the centre of the others.
            for k in [0, 1, 2, 4, 5, 6, 8, 9, 10] { #expect(abs(rigid[k] * sizes(similarity)[0] - similarity[k]) < 1e-9) }
            let centre = model.reduce(.zero, +) / 4, target = sensor.reduce(.zero, +) / 4
            #expect(close(apply(rigid, centre), target))
        }
        #expect(PointSetRegistration.rigid(model: model, sensor: []) == nil)
    }

    @Test func fewPointsAreTranslationsOrNothing() throws {
        #expect(PointSetRegistration.similarity(model: [], sensor: []) == [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])
        #expect(PointSetRegistration.similarity(model: [SIMD3(1, 2, 3)], sensor: [SIMD3(4, 4, 4)])
                == [1, 0, 0, 3, 0, 1, 0, 2, 0, 0, 1, 1, 0, 0, 0, 1])
        #expect(PointSetRegistration.similarity(model: [SIMD3(1, 2, 3)], sensor: []) == nil)
        // All the model points at one place: only the centroids move.
        let same = try #require(PointSetRegistration.similarity(model: [SIMD3(1, 1, 1), SIMD3(1, 1, 1)],
                                                                sensor: [SIMD3(0, 0, 0), SIMD3(2, 0, 0)]))
        #expect(same == [1, 0, 0, 0, 0, 1, 0, -1, 0, 0, 1, -1, 0, 0, 0, 1])
    }

    @Test func twoPointsTakeTheSmallestRotation() throws {
        let model: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0)]
        let sensor: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(0, 3, 0)]
        let matrix = try #require(PointSetRegistration.similarity(model: model, sensor: sensor))
        for (from, to) in zip(model, sensor) { #expect(close(apply(matrix, from), to)) }
        // A half turn turns about an axis perpendicular to the segment.
        let opposite = try #require(PointSetRegistration.similarity(model: model, sensor: [SIMD3(0, 0, 0), SIMD3(-1, 0, 0)]))
        #expect(close(apply(opposite, SIMD3(1, 0, 0)), SIMD3(-1, 0, 0)))
    }

    @Test func duplicateLandmarksPreserveTheSmallestRotationInAnyOrder() throws {
        let model: [SIMD3<Double>] = [.zero, .zero, SIMD3(20, 0, 0)]
        let sensor: [SIMD3<Double>] = [SIMD3(10, 5, 3), SIMD3(10, 5, 3), SIMD3(10, 25, 3)]
        for order in [[0, 1, 2], [0, 2, 1], [2, 0, 1]] {
            let matrix = try #require(PointSetRegistration.similarity(model: order.map { model[$0] },
                                                                       sensor: order.map { sensor[$0] }))
            for (from, to) in zip(model, sensor) { #expect(close(apply(matrix, from), to)) }
            // A quarter turn about z leaves the normal in place.
            #expect(close(apply(matrix, SIMD3(0, 0, 1)), SIMD3(10, 5, 4)))
            #expect(close(apply(matrix, SIMD3(0, 1, 0)), SIMD3(9, 5, 3)))
        }
    }

    @Test func collinearSegmentMustHaveLengthInBothSets() throws {
        let model: [SIMD3<Double>] = [.zero, .zero, SIMD3(20, 0, 0)]
        let sensor: [SIMD3<Double>] = [SIMD3(10, 5, 3), SIMD3(10, 15, 3), SIMD3(10, 25, 3)]
        for (a, b) in [(model, sensor), (sensor, model)] {
            let matrix = try #require(PointSetRegistration.similarity(model: a, sensor: b))
            let control = try #require(PointSetRegistration.similarity(model: [a[0], a[2], a[1]], sensor: [b[0], b[2], b[1]]))
            #expect(matrix.allSatisfy { $0.isFinite })
            #expect(matrix == control)
        }
        // Neither segment from the first point works. Only the second
        // and third landmarks are separated in both sets.
        let crossed: [SIMD3<Double>] = [.zero, SIMD3(0, 20, 0), .zero]
        let matrix = try #require(PointSetRegistration.similarity(model: model, sensor: crossed))
        #expect(close(apply(matrix, model[2]) - apply(matrix, model[1]), SIMD3(0, -20, 0)))
    }

    @Test func invalidCoordinatesCannotProduceAnAffineTransform() {
        for invalid in [Double.infinity, -.infinity, .nan, .greatestFiniteMagnitude] {
            let bad = [SIMD3(0, invalid, 1)]
            #expect(PointSetRegistration.similarity(model: bad, sensor: [.zero]) == nil)
            #expect(PointSetRegistration.similarity(model: [.zero], sensor: bad) == nil)
        }
    }

    @Test func theViewerTakesTheRotationThenTheTranslation() {
        let matrix: [Double] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 0, 0, 0, 1]
        #expect(PointSetRegistration.rotationAndTranslation(matrix) == [1, 2, 3, 5, 6, 7, 9, 10, 11, 4, 8, 12])
    }
}
