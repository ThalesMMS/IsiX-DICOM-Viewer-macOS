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

/// Descriptive local morphometry, with no classification of cause, timing or
/// fracture. The reliability checks below concern sampling, not diagnosis.
public struct VertebralProfile: Sendable {
    public struct Height: Sendable {
        public let inferior: SIMD3<Double>
        public let superior: SIMD3<Double>
        public var mm: Double { simd_distance(inferior, superior) }
    }
    /// Central sagittal plane, anterior on the left and superior at the top.
    public let plane: MaskSamplingPlane
    /// Positions on the source grid of the centre of each reconstructed pixel.
    /// -1 marks a pixel outside the acquisition.
    public let indices: [Int]
    public let lines: [Height]
    /// Median anterior, middle and posterior heights over three sagittal planes.
    public let heights: SIMD3<Double>
    public let spread: SIMD3<Double>
    public var anteriorToPosterior: Double { heights.x / heights.z }
    public var middleToPosterior: Double { heights.y / heights.z }

    init?(component: MaskComponent, grid: MaskVolumeGrid) {
        guard let affine = grid.affine, component.indices.count >= 64,
              component.indices.count <= 500_000 else { return nil }
        let inverse = simd_double3x3(columns: (affine.columnStep, affine.rowStep, affine.sliceStep)).inverse
        let w = grid.columns, n = w * grid.rows
        // The major transverse axis gives local yaw. Avoid estimating yaw
        // from the source orientation alone when the patient is turned.
        var sum = SIMD3<Double>.zero, products = sum
        for i in component.indices {
            let p = affine.columnStep * Double(i % w) + affine.rowStep * Double(i % n / w)
                + affine.sliceStep * Double(i / n)
            sum += p
            products += SIMD3(p.x * p.x, p.y * p.y, p.x * p.y)
        }
        let count = Double(component.indices.count), center = sum / count
        let variance = products / count - SIMD3(center.x * center.x, center.y * center.y, center.x * center.y)
        let difference = variance.x - variance.y
        let yaw = hypot(difference, 2 * variance.z) < 0.08 * (variance.x + variance.y)
            ? 0 : 0.5 * atan2(2 * variance.z, difference)
        guard yaw.isFinite, abs(yaw) < .pi / 4 else { return nil }
        let lateral = SIMD3(cos(yaw), sin(yaw), 0), posterior = SIMD3(-sin(yaw), cos(yaw), 0)
        let down = SIMD3<Double>(0, 0, -1)
        let mask = Set(component.indices)
        // The raster is 80 x 80 mm. Neither an open profile at its edge nor
        // a broken column across the endplates is used to infer a height.
        let side = 161, step = 0.5
        var profiles = [SIMD3<Double>]()
        var central: (MaskSamplingPlane, [Int], [Height])?
        var sampledProfiles = Set<[Int]>()
        for shift in [-2.0, 0, 2] {
            guard !Task.isCancelled else { return nil }
            let corner = center + lateral * shift - (posterior + down) * 40
            let origin = affine.origin + corner
            guard let sampling = MaskSamplingPlane(origin: origin,
                    orientation: [posterior.x, posterior.y, 0, 0, 0, -1],
                    columnSpacing: step, rowSpacing: step, width: side, height: side) else { return nil }
            var pixels = [Int](repeating: -1, count: side * side)
            var occupied = [[Int]](repeating: [], count: side)
            let base = inverse * corner, right = inverse * (posterior * step), lower = inverse * (down * step)
            for j in 0..<side {
                let start = base + lower * Double(j)
                for i in 0..<side {
                    let voxel = (start + right * Double(i)).rounded(.toNearestOrAwayFromZero)
                    guard voxel.x >= 0, voxel.x < Double(w), voxel.y >= 0, voxel.y < Double(grid.rows),
                          voxel.z >= 0, voxel.z < Double(grid.slices) else { continue }
                    let index = Int(voxel.z) * n + Int(voxel.y) * w + Int(voxel.x)
                    pixels[j * side + i] = index
                    if mask.contains(index) { occupied[i].append(j) }
                }
            }
            guard let first = occupied.firstIndex(where: { !$0.isEmpty }),
                  let last = occupied.lastIndex(where: { !$0.isEmpty }),
                  first > 0, last < side - 1, last - first >= 12 else { return nil }
            var bars = [Height]()
            var samples = [Int]()
            for fraction in [0.2, 0.5, 0.8] {
                let x = first + Int((fraction * Double(last - first)).rounded())
                guard let a = occupied[x].first, let b = occupied[x].last,
                      a > 0, b < side - 1, b - a >= 5, b - a + 1 == occupied[x].count else { return nil }
                // The 0.5 mm display grid must not turn repeated samples
                // from two or three native voxels into a confident height.
                let column = (a...b).map { pixels[$0 * side + x] }
                guard Set(column).count >= 4 else { return nil }
                samples.append(contentsOf: column)
                let top = origin + posterior * (Double(x) * step)
                bars.append(Height(inferior: top + down * ((Double(b) + 0.5) * step),
                                   superior: top + down * ((Double(a) - 0.5) * step)))
            }
            guard sampledProfiles.insert(samples).inserted else { return nil }
            profiles.append(SIMD3(bars[0].mm, bars[1].mm, bars[2].mm))
            if shift == 0 { central = (sampling, pixels, bars) }
        }
        let low = simd_min(simd_min(profiles[0], profiles[1]), profiles[2])
        let high = simd_max(simd_max(profiles[0], profiles[1]), profiles[2])
        heights = profiles.reduce(.zero, +) - low - high
        spread = high - low
        guard (spread / heights).max() <= 0.20, let central else { return nil }
        (plane, indices, lines) = central
    }
}
