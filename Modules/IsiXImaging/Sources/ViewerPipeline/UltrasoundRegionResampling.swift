//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// The calibrated regions of an ultrasound image are placed by its rows and
// columns, and scaled by the size of its pixels: a resampled image needs its own.

extension UltrasoundRegion {
    /// The region in an image resampled by `plan`: over the same part of the
    /// picture, with the same length and the same value at each point of it.
    public func resampled(by plan: VolumeResamplingPlan) -> UltrasoundRegion {
        resampledAlongRows(by: plan.xFactor).transposed.resampledAlongRows(by: plan.yFactor).transposed
    }

    /// The edges are rounded as the plan rounds the width of the image, so that
    /// regions side by side stay so and one as wide as the image still is. The
    /// file can say anything here, so nothing traps on it.
    private func resampledAlongRows(by factor: Float) -> UltrasoundRegion {
        func edge(_ column: Double) -> Double { (Double(Float(column) / factor) + 0.5).rounded(.down) }
        func stored(_ value: Double) -> Int32 { Int32(max(Double(Int32.min), min(Double(Int32.max), value))) }

        let start = Double(regionLocationMinX0), end = Double(regionLocationMaxX1) + 1
        let first = edge(start), last = edge(end) - 1
        var region = self
        region.regionLocationMinX0 = stored(first)
        // One narrower than a new pixel keeps one.
        region.regionLocationMaxX1 = stored(end > start ? max(first, last) : last)
        region.physicalDeltaX = physicalDeltaX * Double(factor)
        if isReferencePixelX0Present {
            // The reference pixel is a whole one, from the start of the region:
            // what the rounding moves it by goes to its value, or a velocity
            // would be read from another baseline.
            let reference = start + Double(referencePixelX0), moved = edge(reference)
            region.referencePixelX0 = stored(moved - first)
            region.refPixelPhysicalValueX += (moved * Double(factor) - reference) * physicalDeltaX
        }
        return region
    }
}

/// The regions of the images of a resampled series. The frames of a cine share
/// their region objects, and several new slices are made of one: what shared one
/// shares the one made of it, so that a calibration still finds it once. The
/// objects given are not changed: the images they are of keep them.
public struct ResampledUltrasoundRegions {
    private let plan: VolumeResamplingPlan
    /// The region given stays with the one made of it: its identity is the key.
    private var known: [ObjectIdentifier: (given: USRegion, made: USRegion)] = [:]

    public init(_ plan: VolumeResamplingPlan) {
        self.plan = plan
    }

    /// The regions of an image made from one that has `regions`.
    public mutating func made(of regions: [USRegion]) -> [USRegion] {
        regions.map { region in
            if let known = known[ObjectIdentifier(region)] { return known.made }
            let made = USRegion(region.values.resampled(by: plan))
            known[ObjectIdentifier(region)] = (region, made)
            return made
        }
    }
}
