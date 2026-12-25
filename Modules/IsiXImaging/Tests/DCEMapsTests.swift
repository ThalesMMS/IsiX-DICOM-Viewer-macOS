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

@Suite struct DCEMapsTests {
    private let clock = DCEParameters(baselineCount: 2, earlyPhase: 2, subtractionPhase: 6,
                                      seconds: [0, 7, 14, 21, 28, 35, 42])
    private let fast: [Float] = [100, 100, 180, 250, 214, 170, 155]
    private let plateau: [Float] = [100, 100, 130, 145, 145, 145, 145]

    @Test func captureMustKeepPhysicalPlaneAndReference() {
        let plane = DCEMapPlane.Grid(width: 96, height: 80, spacing: [1.2, 0.8],
                                     origin: [12, -17, 5], orientation: [0.8, 0.6, 0, -0.6, 0.8, 0],
                                     thickness: 3, reference: "1.2.3.4")
        var rounded = plane
        rounded.origin[0] += 0.000001
        rounded.spacing[1] -= 0.0000004
        rounded.orientation[1] -= 0.0000004
        #expect(plane.matches(rounded))
        let corruptions: [(inout DCEMapPlane.Grid) -> Void] = [
            { $0.width += 1 }, { $0.height -= 1 }, { $0.spacing.reverse() },
            { $0.spacing = [] }, { $0.spacing[0] = .nan },
            { $0.origin[2] += 3 }, { $0.origin = [0, 0] },
            { $0.orientation[3] *= -1 }, { $0.orientation.removeLast() },
            { $0.thickness = 1.5 }, { $0.thickness = nil }, { $0.reference = "1.2.3.5" }
        ]
        for change in corruptions {
            var other = plane
            change(&other)
            #expect(!plane.matches(other))
        }
        var large = plane
        large.width = 20_000
        var drift = large
        drift.spacing[1] += 0.000005
        #expect(!large.matches(drift))
    }

    @Test func uniformRegionsAcrossFourSlices() throws {
        let expected: [(DCEMetric, Double)] = [(.early, 80), (.peak, 150), (.washIn, 80.0 / 7),
                                                (.timeToPeak, 14), (.washOut, 38), (.auc, 280), (.subtraction, 55)]
        for slice in 0..<4 {
            let frames: [[Float]] = zip(fast, plateau).map { a, b in
                [Float(slice + 1) * a, b, 2, b]
            }
            for (metric, reference) in expected {
                let settings = DCEMapPlane.Settings(metric: metric, parameters: clock, minimumBaseline: 5)
                let map = try DCEMapPlane(width: 2, height: 2, frames: frames, region: [1, 1, 1, 0], settings: settings)
                let scale = metric == .subtraction ? Double(slice + 1) : 1
                #expect(abs(Double(map.values[0]) - reference * scale) < 0.001)
                #expect(map.validCount == 2)
                #expect(map.values[2].isNaN && map.values[3].isNaN)
                let rgb = try map.rgb(scale: map.automaticScale)
                #expect(rgb.count == 12 && rgb.suffix(6).allSatisfy { $0 == 0 })
                if metric == .washOut {
                    #expect(map.values[1] == 0)
                    #expect(rgb[3..<6].elementsEqual([68, 1, 84]))
                    #expect(rgb[0..<3].elementsEqual([253, 231, 37]))
                }
            }
        }
    }

    @Test func negativeSubtractionManualScaleAndInvalidSamples() throws {
        let frames: [[Float]] = [[100, 100, 100, 0], [100, 100, .nan, 0], [50, 150, 150, 10]]
        let p = DCEParameters(baselineCount: 2, earlyPhase: 2, subtractionPhase: 2, seconds: nil)
        let map = try DCEMapPlane(width: 4, height: 1, frames: frames, settings: .init(metric: .subtraction, parameters: p))
        #expect(map.automaticScale == -50.0...50.0)
        #expect(map.values[0] == -50 && map.values[1] == 50 && map.validCount == 2)
        let rgb = try map.rgb(scale: -25...25)
        #expect(rgb == [68, 1, 84, 253, 231, 37, 0, 0, 0, 0, 0, 0])
        #expect(throws: DCEMapPlane.Failure.self) { try map.rgb(scale: 4...4) }
        for metric in [DCEMetric.washIn, .timeToPeak, .auc] {
            #expect(throws: DCEMapPlane.Failure.self) {
                try DCEMapPlane(width: 4, height: 1, frames: frames, settings: .init(metric: metric, parameters: p))
            }
        }
    }

    @Test func GaussianSmoothingMatchesIndependentImpulse() throws {
        // A single positive noise spike in the final phase. For sigma = 1,
        // the normalized separable kernel gives 1 / sum(weights)^2 at centre.
        let centre = 12 * 25 + 12
        let constant = [Float](repeating: 100, count: 25 * 25)
        var last = constant
        last[centre] = 200
        let p = DCEParameters(baselineCount: 2, earlyPhase: 2, subtractionPhase: 2, seconds: nil)
        let map = try DCEMapPlane(width: 25, height: 25, frames: [constant, constant, last],
                                  settings: .init(metric: .subtraction, parameters: p, sigma: 1))
        #expect(abs(map.values[centre] - 15.9241) < 0.001)
        #expect(abs(map.values[centre + 1] - 9.6585) < 0.001)
        #expect(abs(map.values[centre + 4]) < 0.001)
    }

    @Test func smoothingCannotFillBackgroundOrAnExcludedRegion() throws {
        let middle = 12 * 25 + 12
        var baseline = [Float](repeating: 100, count: 25 * 25)
        baseline[middle] = 0
        baseline[middle + 1] = 2
        let frames = fast.map { signal in baseline.map { $0 * signal / 100 } }
        var region = [UInt8](repeating: 1, count: baseline.count)
        region[middle + 2] = 0
        let settings = DCEMapPlane.Settings(metric: .early, parameters: clock, sigma: 1, minimumBaseline: 5)
        let map = try DCEMapPlane(width: 25, height: 25, frames: frames, region: region, settings: settings)
        #expect(map.validCount == baseline.count - 3)
        #expect(map.values[middle...middle + 2].allSatisfy { $0.isNaN })
        #expect(abs(map.values[middle - 1] - 80) < 0.001)
        let rgb = try map.rgb(scale: map.automaticScale)
        #expect(rgb[3 * middle ..< 3 * (middle + 3)].allSatisfy { $0 == 0 })
    }

    /// What is at each voxel: air, tissue, a lesion or a darker tissue.
    private enum Matter { case air, tissue, lesion, dark }

    /// Seven phases of 128 by 128 rounded magnitudes with Rician noise from a
    /// fixed seed. The tissue enhances by 40%, the lesion by 120%.
    private func scan(tissue: Double, dark: Double? = nil, deviation: Double, baselineCount: Int = 2,
                      zeroedAir: Bool = false, onlyTissue: Bool = false) -> (frames: [[Float]], matter: [Matter]) {
        var state: UInt64 = 20261223
        func uniform() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return (Double(state >> 11) + 0.5) / 9007199254740992
        }
        func normal() -> Double { (-2 * log(uniform())).squareRoot() * cos(2 * .pi * uniform()) }
        let matter = (0..<128 * 128).map { i -> Matter in
            let x = Double(i % 128) - 64, y = Double(i / 128) - 64
            if hypot(x - 16, y) < 8 { return .lesion }
            guard onlyTissue || hypot(x, y) < 44 else { return .air }
            return dark != nil && x < 0 ? .dark : .tissue
        }
        let frames = (0..<7).map { t -> [Float] in
            let uptake = min(1, 0.5 * Double(max(0, t - baselineCount + 1)))
            return matter.map { kind in
                let signal = switch kind {
                case .air: 0.0
                case .tissue: tissue * (1 + 0.4 * uptake)
                case .lesion: tissue * (1 + 1.2 * uptake)
                case .dark: (dark ?? 0) * (1 + 0.2 * uptake)
                }
                if kind == .air && zeroedAir { return 0 }
                return Float(hypot(signal + deviation * normal(), deviation * normal()).rounded())
            }
        }
        return (frames, matter)
    }

    private func peak(_ frames: [[Float]], cutoff: Double, baselineCount: Int = 2) throws -> DCEMapPlane {
        let p = DCEParameters(baselineCount: baselineCount, earlyPhase: 2, subtractionPhase: 6, seconds: nil)
        return try DCEMapPlane(width: 128, height: 128, frames: frames,
                               settings: .init(metric: .peak, parameters: p, minimumBaseline: cutoff))
    }

    @Test(arguments: [80.0, 300], [3.0, 5, 10])
    func estimatedBaselineLeavesOutNoisyAirAndNoTissue(tissue: Double, deviation: Double) throws {
        let (frames, matter) = scan(tissue: tissue, deviation: deviation)
        let map = try peak(frames, cutoff: DCEMapPlane.backgroundCutoff(frames: frames, baselineCount: 2))
        #expect(zip(map.values, matter).allSatisfy { $0.isFinite == ($1 != .air) })
        #expect(map.automaticScale.upperBound < 300)
    }

    @Test(arguments: [3.0, 5])
    func airNoLongerFlattensTheLesionOfTheOpeningMap(deviation: Double) throws {
        let (frames, matter) = scan(tissue: 300, deviation: deviation)
        func separation(_ cutoff: Double) throws -> Double {
            let map = try peak(frames, cutoff: cutoff)
            let scale = map.automaticScale
            func level(_ kind: Matter) -> Double {
                let values = zip(map.values, matter).filter { $1 == kind }.map { Double($0.0) }
                return 255 * (values.reduce(0, +) / Double(values.count) - scale.lowerBound) / (scale.upperBound - scale.lowerBound)
            }
            return level(.lesion) - level(.tissue)
        }
        #expect(try separation(DCEMapPlane.backgroundCutoff(frames: frames, baselineCount: 2)) >= 100)
        #expect(try separation(0) < 20)
    }

    @Test(arguments: [1, 2]) func airIsTheOnlyGroupLeftOutBesideTwoTissues(baselineCount: Int) throws {
        let (frames, matter) = scan(tissue: 300, dark: 60, deviation: 3, baselineCount: baselineCount)
        let map = try peak(frames, cutoff: DCEMapPlane.backgroundCutoff(frames: frames, baselineCount: baselineCount),
                           baselineCount: baselineCount)
        #expect(zip(map.values, matter).allSatisfy { $0.isFinite == ($1 != .air) })
    }

    @Test(arguments: [80.0, 300], [3.0, 10])
    func estimatedBaselineIsZeroWithoutNoisyAir(tissue: Double, deviation: Double) throws {
        for baselineCount in [1, 2] {
            for dark in [nil, 4.0, 2] {
                let zeroed = scan(tissue: tissue, dark: dark.map { tissue / $0 }, deviation: deviation,
                                  baselineCount: baselineCount, zeroedAir: true)
                #expect(try DCEMapPlane.backgroundCutoff(frames: zeroed.frames, baselineCount: baselineCount) == 0)
            }
            for dark in [nil, tissue / 2] {
                let full = scan(tissue: tissue, dark: dark, deviation: deviation, baselineCount: baselineCount, onlyTissue: true)
                #expect(try DCEMapPlane.backgroundCutoff(frames: full.frames, baselineCount: baselineCount) == 0)
            }
        }
        // Air that runs into dark tissue, without a gap that a threshold could use.
        let ramp = scan(tissue: 0, deviation: 3, onlyTissue: true).frames.map { frame in
            frame.enumerated().map { $1 + Float($0 % 128) / 2 }
        }
        #expect(try DCEMapPlane.backgroundCutoff(frames: ramp, baselineCount: 2) == 0)
        let flat = [[Float]](repeating: [Float](repeating: 100, count: 64), count: 3)
        #expect(try DCEMapPlane.backgroundCutoff(frames: flat, baselineCount: 2) == 0)
        #expect(try DCEMapPlane.backgroundCutoff(frames: flat.map { $0.map { _ in 0 } }, baselineCount: 1) == 0)
        #expect(throws: DCEMapPlane.Failure.self) { try DCEMapPlane.backgroundCutoff(frames: flat, baselineCount: 3) }
        #expect(throws: DCEMapPlane.Failure.self) { try DCEMapPlane.backgroundCutoff(frames: [], baselineCount: 1) }
    }

    @Test func rejectIncompatiblePlanesUnsafeSizesAndSettings() {
        let settings = DCEMapPlane.Settings(metric: .peak, parameters: clock)
        let planes = fast.map { [$0] }
        #expect(throws: DCEMapPlane.Failure.self) { try DCEMapPlane.checkedSize(width: Int.max, height: 2, phases: 3) }
        #expect(throws: DCEMapPlane.Failure.self) { try DCEMapPlane.checkedSize(width: 2048, height: 2048, phases: 100) }
        #expect(throws: DCEMapPlane.Failure.self) { try DCEMapPlane(width: 2, height: 1, frames: planes, settings: settings) }
        #expect(throws: DCEMapPlane.Failure.self) {
            try DCEMapPlane(width: 1, height: 1, frames: planes, region: [], settings: settings)
        }
        for sigma in [Double.nan, 0.1, 4.1] {
            #expect(throws: DCEMapPlane.Failure.self) {
                try DCEMapPlane(width: 1, height: 1, frames: planes, settings: .init(metric: .peak, parameters: clock, sigma: sigma))
            }
        }
    }

    @Test func cancelledRequestHasNoResult() async {
        let settings = DCEMapPlane.Settings(metric: .early, parameters: clock)
        let frames = fast.map { [$0] }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try DCEMapPlane(width: 1, height: 1, frames: frames, settings: settings)
        }
        if case .success = await task.result { Issue.record("A cancelled request produced a map") }
    }
}
