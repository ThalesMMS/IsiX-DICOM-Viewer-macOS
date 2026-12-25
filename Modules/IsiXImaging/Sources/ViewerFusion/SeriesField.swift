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

/// The part of the patient a series has voxels in, as the resampling onto
/// another series takes it: the stack of its first image, along its normal, at
/// one interval. A pixel resampled outside it is not a value of the series but
/// the background the resampling fills with, its lowest value.
public struct SeriesField: Sendable {
    /// From the first corner, the step to the next column, row and image: a
    /// point's place along each, in voxels, is its product with these.
    private let origin: SIMD3<Double>
    private let axes: [SIMD3<Double>]
    /// The first and the last place along each axis that have a value.
    private let limits: [ClosedRange<Double>]

    /// The resampling gives a series of one image this thickness, in millimetres.
    static let onlyImageInterval = 0.1

    /// The places along an axis are not taken to its very end, by this part of
    /// a voxel: there, the rounding decides whether the resampling finds a value.
    static let margin = 0.001

    /// The field of `count` images from `first`, `interval` mm apart along
    /// `normal`; nil when they do not say where they are.
    public init?(first: SeriesImagePairing.Grid, normal: SIMD3<Float>, interval: Double, count: Int) {
        let step = count == 1 ? Self.onlyImageInterval : interval
        let across = SIMD3<Double>(normal) * step
        let sides = [(SIMD3<Double>(first.rowEnd) - SIMD3<Double>(first.origin)) / Double(first.columns),
                     (SIMD3<Double>(first.columnEnd) - SIMD3<Double>(first.origin)) / Double(first.rows), across]
        guard count > 0, first.columns > 0, first.rows > 0, sides.allSatisfy({ ($0 * $0).sum() > 0 && ($0 * $0).sum().isFinite }) else { return nil }
        origin = SIMD3<Double>(first.origin)
        axes = sides.map { $0 / ($0 * $0).sum() }
        // The corner is that of the first pixel, and is in the middle of the first image.
        limits = [Self.margin...(Double(first.columns) - Self.margin), Self.margin...(Double(first.rows) - Self.margin),
                  (Self.margin - 0.5)...(Double(count) - 0.5 - Self.margin)]
    }

    /// For each row of `image`, its pixels whose centre is in the field.
    public func rows(of image: SeriesImagePairing.Grid) -> [Range<Int>] {
        guard image.columns > 0, image.rows > 0 else { return [] }
        let corner = SIMD3<Double>(image.origin) - origin
        let column = (SIMD3<Double>(image.rowEnd) - SIMD3<Double>(image.origin)) / Double(image.columns)
        let row = (SIMD3<Double>(image.columnEnd) - SIMD3<Double>(image.origin)) / Double(image.rows)
        return (0..<image.rows).map { index in
            let first = corner + column / 2 + row * (Double(index) + 0.5)
            var lower = 0.0, upper = Double(image.columns - 1)
            for (axis, limit) in zip(axes, limits) {
                let place = (first * axis).sum(), step = (column * axis).sum()
                guard abs(step) > 1e-9 else {
                    if limit.contains(place) { continue }
                    return 0..<0
                }
                let ends = [(limit.lowerBound - place) / step, (limit.upperBound - place) / step].sorted()
                lower = max(lower, ends[0].rounded(.up))
                upper = min(upper, ends[1].rounded(.down))
            }
            return lower <= upper ? Int(lower)..<Int(upper) + 1 : 0..<0
        }
    }
}
