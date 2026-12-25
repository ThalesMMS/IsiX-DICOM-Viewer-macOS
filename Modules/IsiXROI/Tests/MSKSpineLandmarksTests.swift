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
import IsiXROI

/// Reference solids and tolerances adapted from the MSK Measure automatic landmark tests.
@Suite struct MSKSpineLandmarksTests {
    private typealias Spine = MSKSpineLandmarks

    private struct Phantom {
        static let w = 320, h = 420
        var spacing = SIMD2(0.5, 0.5)
        var names = [31: "L1", 30: "L2", 29: "L3", 28: "L4", 27: "L5", 25: "S1"]
        var image = [UInt8](repeating: 0, count: w * h)

        mutating func box(_ value: UInt8, _ x: Double, _ y: Double, _ degrees: Double,
                          width: Double = 34, height: Double = 26) {
            let theta = degrees * .pi / 180
            let c = cos(theta), s = sin(theta)
            for row in 0..<Self.h {
                let dy = (Double(row) + 0.5) * spacing.y - y
                for col in 0..<Self.w {
                    let dx = (Double(col) + 0.5) * spacing.x - x
                    if abs(c * dx + s * dy) <= width / 2 && abs(c * dy - s * dx) <= height / 2 {
                        image[Self.w * row + col] = value
                    }
                }
            }
        }

        func mask(mirror: Bool = false, wide: Bool = false) throws -> Spine.Mask {
            let ids = wide ? names.reduce(into: [Int:String]()) { $0[$1.key + 300] = $1.value } : names
            let pixels = wide ? image.map { $0 == 0 ? UInt16(0) : UInt16($0) + 300 }.withUnsafeBytes { Data($0) } : Data(image)
            var stack = Data(count: 2 * pixels.count)
            stack.append(pixels)
            stack.append(pixels)
            stack.append(pixels)
            stack.append(Data(count: pixels.count))
            return try #require(Spine.Mask(width: Self.w, height: Self.h, slices: 6, bytes: stack, bytesPerLabel: wide ? 2 : 1,
                                           levels: ids, spacing: spacing, row: SIMD3(0, mirror ? -1 : 1, 0), column: SIMD3(0, 0, -1)))
        }

        func target(_ measurement: String, _ level: String) throws -> Spine.Target {
            try #require(Spine.targets(for: measurement, levels: Set(names.values)).first { $0.title == level })
        }

        func measure(_ id: String, _ level: String, mirror: Bool = false, wide: Bool = false) throws -> Double {
            let proposal = try Spine.suggest(target(id, level), in: mask(mirror: mirror, wide: wide))
            #expect(proposal.slice == 3)
            let raw = proposal.points.map { p in
                MSKLandmark(point: SIMD3(0, (mirror ? -1 : 1) * p.x * spacing.x, -p.y * spacing.y),
                            normal: SIMD3(1, 0, 0), calibrated: true)
            }
            return try #require(MSKMeasurement.named(id)?.compute(raw)?.value)
        }
    }

    @Test func obliqueEndplatesAndPosteriorArch() throws {
        var p = Phantom()
        let tilt = [16.0, 8, 0, -8, -16]
        let cx = [62.0, 58, 56, 58, 63], cy = [22.0, 58, 94, 130, 165]
        for i in 0..<5 {
            let value = UInt8(31 - i)
            let angle = tilt[i] * .pi / 180
            p.box(value, cx[i], cy[i], tilt[i])
            p.box(value, cx[i] + 43 * cos(angle), cy[i] + 43 * sin(angle), tilt[i], width: 20, height: 18)
        }
        p.box(25, 74, 199, -40, width: 34, height: 24)
        p.box(25, 88, 216, -55, width: 28, height: 36)
        #expect(abs(try p.measure("sp.lordosis", "L1–S1") - 56) <= 2.5)
        #expect(abs(try p.measure("sp.disc", "L3–L4") - 10.1) <= 1.5)
        #expect(abs(try p.measure("sp.listhesis", "L2–L3")) <= 3)
        #expect(abs(try p.measure("sp.canalL", "L3") - 16) <= 1)
        p.names[29] = "C5"
        #expect(abs(try p.measure("sp.canalC", "C5") - 16) <= 1)
    }

    @Test func discAndSlipMirrorAndAnisotropy() throws {
        for mirror in [false, true] {
            var p = Phantom()
            p.spacing.y = 1
            p.box(28, mirror ? 109 : 51, 60, 0)
            p.box(27, mirror ? 100 : 60, 96, 0)
            let slip = try p.measure("sp.listhesis", "L4–L5", mirror: mirror, wide: true)
            #expect(abs(slip - 100 * 9 / 34) <= 4)
            let height = try p.measure("sp.disc", "L4–L5", mirror: mirror)
            // Both corner pairs span the vertical gap and the displacement.
            #expect(abs(height - hypot(10, 9)) <= 1.5)
        }
    }

    @Test func manualCorrectionOfDiscHeight() throws {
        var p = Phantom()
        p.spacing.y = 1
        p.box(28, 60, 60, 0)
        p.box(27, 60, 96, 0)
        let target = try p.target("sp.disc", "L4–L5")
        let result = try Spine.suggest(target, in: p.mask())
        var points = result.points.map { $0 * p.spacing }
        func height() throws -> Double {
            let landmarks = points.map {
                MSKLandmark(point: SIMD3(0, $0.x, -$0.y), normal: SIMD3(1, 0, 0), calibrated: true)
            }
            return try #require(MSKMeasurement.named("sp.disc")?.compute(landmarks)?.value)
        }
        #expect(abs(try height() - 10) < 0.001)
        points[1].y -= 4
        #expect(abs(try height() - 8) < 0.001)
    }

    @Test func canalUsesPhysicalBoundariesAndIgnoresIsolatedLabels() throws {
        // A 34 mm body and a 20 mm arch centred 43 mm apart. Their facing
        // surfaces are 43 - 17 - 10 = 16 mm apart in either row direction.
        for mirror in [false, true] {
            var p = Phantom()
            p.spacing.y = 1
            let sign = mirror ? -1.0 : 1.0
            p.box(28, 80, 60, 0)
            let canal = try p.target("sp.canalL", "L4")
            let x = Int((80 + sign * 22) / p.spacing.x)
            p.image[60 * Phantom.w + x] = 28
            let noisy = try p.mask(mirror: mirror)
            #expect(throws: Spine.Failure.missingArch) { try Spine.suggest(canal, in: noisy) }
            p.box(28, 80 + sign * 43, 60, 0, width: 20, height: 18)
            #expect(abs(try p.measure("sp.canalL", "L4", mirror: mirror) - 16) < 1e-6)
            p.image[60 * Phantom.w + x] = 0
            #expect(abs(try p.measure("sp.canalL", "L4", mirror: mirror, wide: true) - 16) < 1e-6)
        }
    }

    @Test func coincidentEndplatesDoNotProposeACollapsedDisc() throws {
        var p = Phantom()
        p.box(28, 60, 60, 0)
        p.box(27, 60, 86, 0)
        let disc = try p.target("sp.disc", "L4–L5")
        let mask = try p.mask()
        #expect(throws: Spine.Failure.insufficientMask) { try Spine.suggest(disc, in: mask) }
    }

    @Test func missingLevelSmallIslandAndMissingArch() throws {
        let cervical: Set<String> = ["C1", "C2", "C3"]
        for id in ["sp.disc", "sp.listhesis"] {
            #expect(Spine.targets(for: id, levels: cervical).map(\.title) == ["C2–C3"])
        }
        #expect(Spine.targets(for: "sp.canalC", levels: cervical).map(\.title) == ["C2", "C3"])
        #expect(Spine.targets(for: "sp.disc", levels: ["L3", "L5"]).isEmpty)
        #expect(Spine.targets(for: "sp.canalC", levels: ["L1"]).isEmpty)
        #expect(!Spine.supports("sp.cobb"))
        var p = Phantom()
        p.box(28, 60, 60, 0)
        let disc = try p.target("sp.disc", "L4–L5")
        let canal = try p.target("sp.canalL", "L4")
        let mask = try p.mask()
        #expect(throws: Spine.Failure.insufficientMask) { try Spine.suggest(disc, in: mask) }
        #expect(throws: Spine.Failure.missingArch) { try Spine.suggest(canal, in: mask) }
        p.box(27, 60, 96, 0, width: 6, height: 4)
        let small = try p.mask()
        #expect(throws: Spine.Failure.insufficientMask) { try Spine.suggest(disc, in: small) }
        p.box(27, 60, 24, 0)
        let reversed = try p.mask()
        #expect(throws: Spine.Failure.insufficientMask) { try Spine.suggest(disc, in: reversed) }
    }

    @Test func invalidCalibrationAndCancellation() async throws {
        func invalid(_ row: SIMD3<Double>, _ column: SIMD3<Double>, spacing: Double = 1) -> Spine.Mask? {
            Spine.Mask(width: 1, height: 1, slices: 1, bytes: Data([1]), bytesPerLabel: 1,
                       levels: [1: "L3"], spacing: SIMD2(spacing, 1), row: row, column: column)
        }
        #expect(invalid(SIMD3(1,0,0), SIMD3(0,1,0)) == nil)
        #expect(invalid(SIMD3(0,1,0), SIMD3(0,0,-1), spacing: 0) == nil)
        #expect(invalid(SIMD3(0,1,0), SIMD3(0,1,0)) == nil)
        var p = Phantom()
        p.box(28, 60, 60, 0)
        p.box(27, 60, 96, 0)
        let target = try p.target("sp.disc", "L4–L5")
        let mask = try p.mask()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try Spine.suggest(target, in: mask)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
