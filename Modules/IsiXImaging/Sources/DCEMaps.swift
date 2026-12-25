//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Accelerate
import Foundation

/// One axial sample grid at every phase. The original samples never leave
/// the viewer as pointers and no calculation needs an entire 4D copy.
public struct DCEMapPlane: Sendable {
    public enum Failure: Error {
        case incompatibleInput, tooLarge, invalidSettings, missingTimes, smoothingFailed
    }

    /// Compare the actual capture with its source plane. Spacing is in DICOM
    /// order (row, column). The writer rounds decimal strings to six places.
    public struct Grid: Sendable {
        public var width, height: Int
        public var spacing, origin, orientation: [Double]
        public var thickness: Double?
        public var reference: String?

        public init(width: Int, height: Int, spacing: [Double], origin: [Double],
                    orientation: [Double], thickness: Double?, reference: String?) {
            self.width = width
            self.height = height
            self.spacing = spacing
            self.origin = origin
            self.orientation = orientation
            self.thickness = thickness
            self.reference = reference
        }

        public func matches(_ other: Self) -> Bool {
            func close(_ a: [Double], _ b: [Double], count: Int, tolerance: Double) -> Bool {
                a.count == count && b.count == count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
            }
            guard width > 0, height > 0, width == other.width, height == other.height,
                  reference == other.reference,
                  close(spacing, other.spacing, count: 2, tolerance: 0.00001),
                  zip(spacing, other.spacing).allSatisfy({ $0 > 0 && $1 > 0 }),
                  abs(spacing[0] - other.spacing[0]) * Double(height) <= 0.05,
                  abs(spacing[1] - other.spacing[1]) * Double(width) <= 0.05,
                  close(origin, other.origin, count: 3, tolerance: 0.001),
                  close(orientation, other.orientation, count: 6, tolerance: 0.00001)
            else { return false }
            if let thickness, let value = other.thickness {
                return thickness > 0 && value > 0 && abs(thickness - value) <= 0.00001
            }
            return thickness == nil && other.thickness == nil
        }
    }

    public struct Settings: Sendable, Equatable {
        public let metric: DCEMetric
        public let parameters: DCEParameters
        /// Gaussian standard deviation in pixels. Zero disables smoothing.
        public let sigma: Double
        /// Absolute cutoff in the same signal units as the baseline.
        public let minimumBaseline: Double

        public init(metric: DCEMetric, parameters: DCEParameters, sigma: Double = 0, minimumBaseline: Double = 0) {
            self.metric = metric
            self.parameters = parameters
            self.sigma = sigma
            self.minimumBaseline = minimumBaseline
        }

        public func validate(phases: Int) throws {
            guard parameters.valid(for: phases), sigma == 0 || (0.2...4).contains(sigma),
                  minimumBaseline.isFinite, minimumBaseline >= 0 else { throw Failure.invalidSettings }
            if parameters.seconds == nil, metric == .washIn || metric == .timeToPeak || metric == .auc {
                throw Failure.missingTimes
            }
        }
    }

    public let width: Int
    public let height: Int
    /// NaN denotes a masked or unavailable sample. Zero is a measurement.
    public let values: [Float]
    public let validCount: Int
    public let automaticScale: ClosedRange<Double>

    /// Check before taking any snapshot. Reserve room for both phase buffers
    /// during filtering, one mask, scalar output and packed display pixels.
    public static func checkedSize(width: Int, height: Int, phases: Int) throws -> Int {
        guard width > 0, height > 0, phases > 1 else { throw Failure.incompatibleInput }
        let budget = 256 * 1024 * 1024
        guard phases <= 65535, width <= 65535, height <= 65535,
              width <= budget / (8 * phases + 24) / height else { throw Failure.tooLarge }
        return width * height
    }

    /// Input is phase-major. The optional region is applied to the map after
    /// smoothing the source signal, so changing it cannot change a value inside.
    public init(width: Int, height: Int, frames: [[Float]], region: [UInt8]? = nil, settings: Settings) throws {
        let phases = frames.count
        let size = try Self.checkedSize(width: width, height: height, phases: phases)
        guard frames.allSatisfy({ $0.count == size }), region == nil || region?.count == size else {
            throw Failure.incompatibleInput
        }
        try settings.validate(phases: phases)
        let planes = try Self.filtered(frames, width: width, height: height, sigma: settings.sigma)
        var samples = [Double](repeating: 0, count: phases)
        var output = [Float](repeating: .nan, count: size)
        var low = 0.0, high = 0.0, valid = 0
        for i in 0..<size {
            if i % 256 == 0 { try Task.checkCancellation() }
            if region?[i] == 0 { continue }
            // A bright neighbour must not turn background into a measured
            // voxel. Check the original baseline as well as the filtered one.
            if settings.sigma > 0 {
                let count = settings.parameters.baselineCount
                var sum = 0.0
                for t in 0..<count { sum += Double(frames[t][i]) }
                let original = sum / Double(count)
                guard original.isFinite, original > 0, original >= settings.minimumBaseline else { continue }
            }
            for t in 0..<phases { samples[t] = Double(planes[t][i]) }
            let measurement = settings.parameters.measure(samples)
            guard let baseline = measurement[.baseline], baseline >= settings.minimumBaseline,
                  let value = measurement[settings.metric], Float(value).isFinite else { continue }
            output[i] = Float(value)
            low = min(low, value)
            high = max(high, value)
            valid += 1
        }
        self.width = width
        self.height = height
        self.values = output
        self.validCount = valid
        self.automaticScale = low...(high > low ? high : 1)
    }

    private static func filtered(_ planes: [[Float]], width: Int, height: Int, sigma: Double) throws -> [[Float]] {
        guard sigma > 0 else { return planes }
        let radius = Int(ceil(2.5 * sigma))
        let weights = (-radius...radius).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let sum = weights.reduce(0, +)
        let kernel = weights.map { Float($0 / sum) }
        let length = UInt32(kernel.count)
        return try planes.map { plane in
            try Task.checkCancellation()
            var result = [Float](repeating: 0, count: plane.count)
            try plane.withUnsafeBufferPointer { input in
                try result.withUnsafeMutableBufferPointer { output in
                    var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: input.baseAddress),
                                               height: vImagePixelCount(height), width: vImagePixelCount(width),
                                               rowBytes: width * MemoryLayout<Float>.stride)
                    var destination = vImage_Buffer(data: output.baseAddress, height: source.height,
                                                    width: source.width, rowBytes: source.rowBytes)
                    let status = kernel.withUnsafeBufferPointer { k in
                        vImageSepConvolve_PlanarF(&source, &destination, nil, 0, 0, k.baseAddress, length,
                                                  k.baseAddress, length, 0, 0, vImage_Flags(kvImageEdgeExtend))
                    }
                    guard status == kvImageNoError else { throw Failure.smoothingFailed }
                }
            }
            return result
        }
    }

    /// The legend and every export use this same lookup table. Reserve black
    /// for unavailable data, even when the value at the low end is zero.
    public static let palette: [UInt8] = {
        let stops: [[Double]] = [[68, 1, 84], [59, 82, 139], [33, 145, 140], [94, 201, 98], [253, 231, 37]]
        var table: [UInt8] = []
        for i in 0...255 {
            let position = Double(i) * 4 / 255
            let index = min(3, Int(position))
            for c in 0..<3 {
                let a = stops[index][c], b = stops[index + 1][c]
                table.append(UInt8((a + (b - a) * (position - Double(index))).rounded()))
            }
        }
        return table
    }()

    /// RGB8, top row first, one output pixel per source voxel. A caller
    /// exporting multiple planes freezes the displayed scale once per series.
    public func rgb(scale: ClosedRange<Double>) throws -> [UInt8] {
        let span = scale.upperBound - scale.lowerBound
        guard span.isFinite, span > 0 else { throw Failure.invalidSettings }
        var output = [UInt8](repeating: 0, count: values.count * 3)
        for (i, value) in values.enumerated() {
            if i % 4096 == 0 { try Task.checkCancellation() }
            guard value.isFinite else { continue }
            let ratio = (Double(value) - scale.lowerBound) / span
            let offset = 3 * Int((255 * min(1, max(0, ratio))).rounded())
            output[3 * i] = Self.palette[offset]
            output[3 * i + 1] = Self.palette[offset + 1]
            output[3 * i + 2] = Self.palette[offset + 2]
        }
        return output
    }
}
