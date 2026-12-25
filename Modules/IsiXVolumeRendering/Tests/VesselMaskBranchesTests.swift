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
@testable import IsiXVolumeRendering

struct VesselMaskBranchesTests {
    let dimensions = SIMD3(81, 23, 53)
    let spacing = SIMD3(0.4, 0.6, 0.9)
    let seed = SIMD3(40.0, 11, 5)
    let fork = SIMD3(40.0, 11, 23)
    let tips = [SIMD3(11.0, 11, 47), SIMD3(69.0, 11, 47)]

    func distance(_ voxel: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let line = (b - a) * spacing, delta = (voxel - a) * spacing
        let t = max(0, min(1, (line * delta).sum() / (line * line).sum()))
        let error = delta - line * t
        return (error * error).sum().squareRoot()
    }

    func yTube(gap: Bool = false) -> Data {
        var labels = Data()
        for z in 0..<dimensions.z {
            for y in 0..<dimensions.y {
                for x in 0..<dimensions.x {
                    let p = SIMD3(Double(x), Double(y), Double(z))
                    let inside = distance(p, seed, fork) <= 1.8 || tips.contains { distance(p, fork, $0) <= 1.6 }
                    labels.append(inside && !(gap && x < 40 && z == 36) ? 3 : 0)
                }
            }
        }
        return labels
    }

    @Test func theTwoArmsHaveDifferentAxesInPhysicalSpace() throws {
        let labels = yTube()
        var progress = [Double]()
        let paths = try VesselMaskBranches.trace(labels: labels, bytesPerLabel: 1, value: 3, dimensions: dimensions,
                                                  spacing: spacing, start: seed) { progress.append($0) }
        #expect(progress == progress.sorted() && progress.last == 1)
        try #require(paths.count == 2)
        let ordered = paths.sorted { $0.nodes.last!.x < $1.nodes.last!.x }
        for (path, tip) in zip(ordered, tips) {
            #expect(path.nodes.first == seed)
            let end = try #require(path.nodes.last)
            #expect(abs(end.x - tip.x) * spacing.x <= 1.6)
            #expect(abs(end.z - tip.z) * spacing.z <= 1.8)
            let errors = path.nodes.map { min(distance($0, seed, fork), distance($0, fork, tip)) }
            print("Mask branch \(tip.x), length \(path.lengthMM) mm, mean \(errors.reduce(0, +) / Double(errors.count)) mm, maximum \(errors.max()!) mm")
            #expect(errors.max()! < 1.0)
            #expect((39...45).contains(path.lengthMM))
            // Measure coverage in the other direction, too: a trace ending
            // at the fork could have no centre error while missing an arm.
            let segments = zip(path.nodes, path.nodes.dropFirst())
            let samples = (0...200).map { i -> SIMD3<Double> in
                if i <= 100 { return seed + (fork - seed) * (Double(i) / 100) }
                return fork + (tip - fork) * (Double(i - 100) / 100)
            }
            let covered = samples.filter { sample in segments.contains { distance(sample, $0, $1) < 0.5 } }
            print("Mask branch \(tip.x), reference coverage within 0.5 mm: \(covered.count)/\(samples.count)")
            #expect(covered.count == samples.count)
            for (a, b) in zip(path.nodes, path.nodes.dropFirst()) {
                #expect((0..<3).allSatisfy { abs(a[$0] - b[$0]) <= 1 })
                let i = Int(b.x) + dimensions.x * (Int(b.y) + dimensions.y * Int(b.z))
                #expect(labels[i] == 3)
            }
        }
        let wide = labels.map { UInt16($0) * 100 }
        let again = try VesselMaskBranches.trace(labels: wide.withUnsafeBytes { Data($0) }, bytesPerLabel: 2, value: 300,
                                                  dimensions: dimensions, spacing: spacing, start: seed)
        #expect(again == paths)
    }

    @Test func anInterruptedArmIsNotSilentlyOmitted() {
        let interrupted = yTube(gap: true)
        #expect(throws: VesselMaskError.disconnected) {
            try VesselMaskBranches.trace(labels: interrupted, bytesPerLabel: 1, value: 3, dimensions: dimensions,
                                         spacing: spacing, start: seed)
        }
    }

    @Test func neitherRowWrapNorCornerContactIsAConnection() {
        for second in [4, 6, 10] {
            var labels = Data(count: 16)
            labels[3] = 1
            labels[second] = 1
            #expect(throws: VesselMaskError.disconnected) {
                try VesselMaskBranches.trace(labels: labels, bytesPerLabel: 1, value: 1, dimensions: SIMD3(4, 2, 2),
                                             spacing: spacing, start: SIMD3(3, 0, 0))
            }
        }
    }

    @Test func malformedVolumesAndSeedsAreRefusedBeforeTheSearch() {
        let labels = Data(repeating: 1, count: 8)
        for shape in [SIMD3(Int.max, 1, 1), SIMD3(0, 1, 1), SIMD3(2, 2, 3)] {
            #expect(throws: VesselMaskError.invalidGrid) {
                try VesselMaskBranches.trace(labels: labels, bytesPerLabel: 1, value: 1, dimensions: shape,
                                             spacing: spacing, start: .zero)
            }
        }
        for start in [SIMD3(Double.nan, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 2, 0)] {
            #expect(throws: VesselMaskError.missingSeed) {
                try VesselMaskBranches.trace(labels: labels, bytesPerLabel: 1, value: 1, dimensions: SIMD3(2, 2, 2),
                                             spacing: spacing, start: start)
            }
        }
        #expect(throws: VesselMaskError.tooLarge) {
            try VesselMaskBranches.trace(labels: Data(repeating: 1, count: 510_000), bytesPerLabel: 1, value: 1,
                                         dimensions: SIMD3(100, 100, 51), spacing: spacing, start: .zero)
        }
    }

    @Test func cancellationDiscardsTheWholeTree() async {
        let labels = yTube()
        let work = Task {
            try VesselMaskBranches.trace(labels: labels, bytesPerLabel: 1, value: 3, dimensions: dimensions,
                                         spacing: spacing, start: seed) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        await #expect(throws: CancellationError.self) { try await work.value }
    }
}
