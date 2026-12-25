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
@testable import IsiXROI

@Suite struct MSKMeasurementTests {
    typealias V = SIMD3<Double>

    private func landmarks(_ points: [V], normal: V = V(0, 0, 1), calibrated: Bool = true) -> [MSKLandmark] {
        points.map { MSKLandmark(point: $0, normal: normal, calibrated: calibrated) }
    }

    private func check(_ id: String, _ points: [V], _ expected: Double,
                       sourceLocation: SourceLocation = #_sourceLocation) throws {
        let measurement = try #require(MSKMeasurement.named(id))
        let result = try #require(measurement.compute(landmarks(points)), "\(id)", sourceLocation: sourceLocation)
        #expect(abs(result.value - expected) < 1e-6, "\(id): \(result.value)", sourceLocation: sourceLocation)
        #expect(result.calibrated && result.unit == measurement.unit)
        #expect(!result.primitives.isEmpty)
        for shape in result.primitives {
            let slice = try #require(points.indices.contains(shape.host) ? points[shape.host] : nil)
            #expect(abs(slice.z - shape.a.z) < 1e-9)
            #expect(abs(slice.z - shape.b.z) < 1e-9)
        }

        // The same planar problem in an oblique LPS frame. Rotate about
        // the posterior axis so the sign of femoral version is preserved.
        // Every landmark now lives on a different parallel image. The
        // expected values are the original analytical references.
        let origin = V(68, -130, 254), normal = V(-0.8, 0, 0.6)
        func patient(_ point: V, image: Int) -> V {
            let inPlane = V(0.6 * point.x, point.y, 0.8 * point.x)
            return origin + inPlane + normal * (Double(image) * 13)
        }
        let shifted = points.enumerated().map { index, p in
            MSKLandmark(point: patient(p, image: index), normal: index.isMultiple(of: 2) ? 2 * normal : -normal,
                        calibrated: true)
        }
        let oblique = try #require(measurement.compute(shifted), "\(id)", sourceLocation: sourceLocation)
        #expect(abs(oblique.value - expected) < 1e-6, "\(id)", sourceLocation: sourceLocation)
        #expect(oblique.primitives.count == result.primitives.count, "\(id)", sourceLocation: sourceLocation)
        for (original, transformed) in zip(result.primitives, oblique.primitives) {
            #expect(transformed.host == original.host && transformed.kind == original.kind)
            for (a, b) in [(original.a, transformed.a), (original.b, transformed.b)] {
                let difference = patient(a, image: original.host) - b
                #expect(abs(difference.x) + abs(difference.y) + abs(difference.z) < 1e-6,
                        "\(id)", sourceLocation: sourceLocation)
            }
        }
    }

    private func polar(_ radius: Double, _ degrees: Double) -> V {
        let angle = degrees * .pi / 180
        return V(radius * cos(angle), radius * sin(angle), 0)
    }

    private func rotated(_ points: [V], by degrees: Double) -> [V] {
        let x = polar(1, degrees)
        return points.map { p in V(p.x * x.x - p.y * x.y, p.x * x.y + p.y * x.x, p.z) }
    }

    @Test func knee() throws {
        let patella = [V.zero, V(0, 40, 0)]
        for id in ["knee.is", "knee.is.mr"] {
            try check(id, patella + [V(30, 80, 0)], 1.25)
            try check(id, patella + [V(0, 68, 0)], 0.7)
        }
        try check("knee.is.mr", patella + [V(0, 104, 0)], 1.6)
        try check("knee.cd", [.zero, V(0, 30, 0), V(18, 54, 0)], 1)
        let offsets = [V(-20, 30, 0), V(25, 30, 0), V(10, -5, 0), V(28, -12, -40)]
        try check("knee.tttg", offsets, 18)
        try check("knee.tttg", rotated(offsets, by: 30), 18)
        try check("knee.sulcus", [V(-20, -6, 0), .zero, V(20, -6, 0)], 2 * atan(20.0 / 6) * 180 / .pi)
        let condyles = [V(-25, 0, 0), V(25, 0, 0)]
        try check("knee.depth", condyles + [V(-18, -62, 0), V(0, -59, 0), V(20, -66, 0)], 5)
        let edge = V(2, -59, 0)
        try check("knee.lti", condyles + [edge, edge + polar(20, -15)], 15)
        let start = V(-20, -80, 15)
        try check("knee.tilt", condyles + [start, start + polar(40, -25)], 25)
        let cortex = [V(-15, 50, 0), V(15, 50, 0), V(-12, 120, 0), V(12, 120, 0)]
        let plateau = V(-22, 0, 0)
        try check("knee.slope", cortex + [plateau, plateau + polar(45, 8)], 8)
        try check("knee.acl", [.zero, polar(30, -40)] + condyles, 40)
    }

    @Test func hip() throws {
        let head = [V(0, -25, 0), V(-25, 0, 0), V(0, 25, 0)]
        try check("hip.alpha", head + [V(40, 0, 0), polar(25, -60)], 60)
        let pelvis = head + [polar(30, -60), V(-40, 50, 0), V(-200, 50, 0)]
        try check("hip.lce", pelvis, 30)
        try check("hip.lce", rotated(pelvis, by: 10), 30)
        let rim = V(-90, 0, 0)
        for degrees in [18.0, -8] {
            let points = [rim + polar(40, degrees - 90), rim, V(-100, -15, 0), V(100, -15, 0)]
            try check("hip.acetver", points, degrees)
            try check("hip.acetver", points.map { V(-$0.x, $0.y, $0.z) }, degrees)
        }
        try check("hip.ccd", head + [polar(40, 40), V(60, 90, 0), V(60, 200, 0)], 130)
        for degrees in [15.0, -5] {
            let points = [polar(40, 180 + degrees), .zero, V(-30, 20, -400), V(25, 20, -400)]
            try check("hip.femver", points, degrees)
            try check("hip.femver", points.map { V(-$0.x, $0.y, $0.z) }, degrees)
        }
    }

    @Test func shoulder() throws {
        try check("sh.ahi", [.zero, V(0, 5.5, 0)], 5.5)
        try check("sh.csa", [V(0, -35, 0), .zero, polar(45, -52)], 38)
        let rim = polar(15, -78)
        try check("sh.glenver", [rim, -rim, V(-110, 0, 0)], -12)
        try check("sh.glenver", [-rim, rim, V(-110, 0, 0)], 12)
    }

    @Test func spine() throws {
        for degrees in [32.0, 4] {
            let lower = V(-20, 150, 0)
            try check("sp.cobb", [V(-20, 0, 0), V(20, 0, 0), lower, lower + polar(40, degrees)], degrees)
        }
        let sacrum = V(10, 180, 0)
        try check("sp.lordosis", [.zero, V(35, 0, 0), sacrum, sacrum + polar(35, -30)], 30)
        let endplate = [V(36, 0, 0), .zero]
        try check("sp.listhesis", [V(24, -8, 0)] + endplate, 100.0 / 3)
        try check("sp.listhesis", [V(40, -8, 0)] + endplate, -100.0 / 9)
        try check("sp.listhesis", [V(35.5, -8, 0)] + endplate, 50.0 / 36)
        try check("sp.listhesis", [V(36, -8, 0)] + endplate, 0)
        try check("sp.canalL", [.zero, V(11, 0, 0)], 11)
        try check("sp.canalC", [.zero, V(9, 0, 0)], 9)
        try check("sp.disc", [.zero, V(0, 12, 0), V(35, 2, 0), V(35, 9, 0)], 9.5)
    }

    @Test func foot() throws {
        let toe = V(0, -5, 0)
        try check("ft.hva", [V(0, 60, 0), .zero, toe, toe + polar(30, -62)], 28)
        let second = V(12, 60, 0)
        try check("ft.ima", [V(0, 60, 0), .zero, second, second + polar(60, -77)], 13)
        try check("ft.bohler", [V(30, 0, 0), .zero, polar(35, 168)], 12)
        try check("ft.pitch", [.zero, polar(60, -24), V(150, 0, 0)], 24)
    }

    @Test func everyProtocolHasACompleteConstruction() throws {
        let all = MSKMeasurement.all
        #expect(Set(all.map(\.id)).count == 28)
        #expect(Set(all.map(\.title)).count == 27)
        #expect(all.compactMap(\.variant) == ["Radiograph", "MRI"])
        #expect(Dictionary(grouping: all, by: \.region).mapValues(\.count) ==
            ["Knee": 10, "Hip": 5, "Shoulder": 3, "Spine": 6, "Foot": 4])
        for item in all {
            #expect(!item.view.isEmpty && !item.method.isEmpty && !item.source.isEmpty)
            #expect(!item.steps.contains(""))
            #expect(item.sketch.count == item.steps.count)
            let demo = landmarks(item.sketch.map { V($0.x, $0.y, 0) })
            let result = try #require(item.compute(demo), "\(item.id)")
            #expect(!result.primitives.isEmpty)
            #expect(item.compute(Array(demo.dropLast())) == nil)
            #expect(item.compute(demo + demo) == nil)
            #expect(item.compute(landmarks(Array(repeating: .zero, count: item.steps.count))) == nil)
        }
        #expect(MSKMeasurement.named("unknown") == nil)
    }

    @Test func alphaInAnisotropicPixelsOnASagittalPlane() throws {
        let protocolItem = try #require(MSKMeasurement.named("hip.alpha"))
        let points = [V(0, -25, 0), V(-50, 0, 0), V(0, 25, 0), V(80, 0, 0), V(25, -25 * sin(.pi / 3), 0)]
        let center = V(42, 130, 27)
        let sagittal = points.map { center + V(0, 0.5 * $0.x, $0.y) }
        let result = try #require(protocolItem.compute(landmarks(sagittal, normal: V(2, 0, 0))))
        let circle = try #require(result.primitives.first { $0.kind == .circle })
        #expect(abs(result.value - 60) < 1e-6)
        #expect(circle.a == center)
        #expect(circle.b == center + V(0, 0, -25))
    }

    @Test func unitsAndProjectionFailures() throws {
        let distance = try #require(MSKMeasurement.named("sh.ahi"))
        let pixels = landmarks([.zero, V(3, 4, 0)], calibrated: false)
        let result = try #require(distance.compute(pixels))
        #expect(!result.calibrated && result.unit == "px" && result.value == 5)
        let mm = try #require(distance.compute(landmarks([.zero, V(3, 4, 12)])))
        #expect(mm.calibrated && mm.unit == "mm" && mm.value == 5)
        let second = V(3, 4, 0)
        let normals = [V.zero, V(1, 0, 0), V(.infinity, 0, 1), V(.nan, 0, 1)]
        for normal in normals {
            let bad = MSKLandmark(point: second, normal: normal, calibrated: false)
            #expect(distance.compute([pixels[0], bad]) == nil)
        }
        #expect(distance.compute([pixels[0], landmarks([second])[0]]) == nil)
        #expect(distance.compute(landmarks([.zero, V(3, 4, 1)], calibrated: false)) == nil)
        #expect(distance.compute(landmarks([.zero, V(.nan, 4, 0)])) == nil)
        let torsion = try #require(MSKMeasurement.named("hip.femver"))
        #expect(torsion.compute(landmarks([second, .zero, .zero, V(0, 2, 0)])) == nil)
        let alpha = try #require(MSKMeasurement.named("hip.alpha"))
        #expect(alpha.compute(landmarks([.zero, second, 2 * second, V(1, 1, 0), V(5, 1, 0)])) == nil)
    }
}
