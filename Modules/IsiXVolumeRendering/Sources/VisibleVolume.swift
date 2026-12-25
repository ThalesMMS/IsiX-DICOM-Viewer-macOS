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
import IsiXImaging
import simd

/// Threshold volumetry and the optional CT body selection, adapted from
/// CineRender by Oleksandr Berezovskyi (MIT). The mask and count use the
/// original float samples at voxel centres, independently of the camera,
/// transfer function, sampling step, label expansion and lighting.
public struct VisibleVolume: Sendable {
    public enum Failure: Error { case invalidInput, noBody }

    /// An affine voxel's physical size. The determinant accounts for tilt
    /// and the absolute value permits acquisition in either slice order.
    public struct Calibration: Sendable, Equatable {
        public let spacing: SIMD3<Double>
        public let millilitres: Double
        // A later calibration may preserve both spacing and volume while
        // changing the patient coordinates of every selected voxel.
        private let origin, column, row, step: SIMD3<Double>
        private let frameOfReference: String?

        public init?(column: SIMD3<Double>, row: SIMD3<Double>, step: SIMD3<Double>,
                     origin: SIMD3<Double> = .zero, frameOfReference: String? = nil) {
            let volume = abs(dot(cross(column, row), step))
            let distances = SIMD3(length(column), length(row), length(step))
            guard origin.x.isFinite, origin.y.isFinite, origin.z.isFinite,
                  distances.min() > 0, distances.max().isFinite, volume.isFinite, volume > 1e-9 else { return nil }
            self.origin = origin
            self.column = column
            self.row = row
            self.step = step
            self.frameOfReference = frameOfReference
            spacing = distances
            millilitres = volume / 1000
        }
    }

    /// Match the entire field. A format-style initializer alone may stop
    /// at an unexpected separator or an incomplete exponent.
    public static func threshold(_ text: String, locale: Locale) -> Float? {
        guard let decimal = ImageValueInput.decimal(text, locale: locale) else { return nil }
        let value = Float(decimal)
        return value.isFinite && (value != 0 || decimal == 0) ? value : nil
    }

    /// A Float needs up to nine significant digits. Localize its shortest
    /// round-trip decimal without rounding small signal values to zero.
    public static func thresholdText(_ value: Float, locale: Locale) -> String {
        guard value.isFinite, let decimal = Double(String(value)) else { return "—" }
        return decimal.formatted(.number.locale(locale).grouping(.never).precision(.significantDigits(1...9)))
    }

    public struct Measurement: Sendable {
        public let mask: Data
        public let count, atLowerThreshold, atHigherThreshold: Int
        public let millilitres: Double?
    }

    public let columns, rows, slices, count: Int
    public let calibration: Calibration?
    public let hounsfield: Bool

    public init?(columns: Int, rows: Int, slices: Int, calibration: Calibration?, hounsfield: Bool) {
        let (plane, overflowXY) = columns.multipliedReportingOverflow(by: rows)
        let (total, overflowZ) = plane.multipliedReportingOverflow(by: slices)
        guard columns > 0, rows > 0, slices > 0, !overflowXY, !overflowZ, total <= Int(Int32.max) else { return nil }
        self.columns = columns
        self.rows = rows
        self.slices = slices
        self.count = total
        self.calibration = calibration
        self.hounsfield = hounsfield
    }

    /// The VR camera slab is separate from the mapper crop. Transform
    /// each of its world-space half-spaces into voxel coordinates.
    public static func slabPlanes(camera: [Double], near: Double, far: Double,
                                  voxelToWorld: [Double]) throws -> [Float] {
        guard camera.count >= 6, voxelToWorld.count == 16,
              near.isFinite, far.isFinite, far >= near else { throw Failure.invalidInput }
        let eye = SIMD3<Double>(camera[0...2]), target = SIMD3<Double>(camera[3...5])
        let direction = normalize(target - eye)
        let axes = [0, 4, 8].map { dot(direction, SIMD3<Double>(voxelToWorld[$0...($0 + 2)])) }
        let offset = dot(direction, SIMD3<Double>(voxelToWorld[12...14]) - eye)
        let planes = (axes + [offset - near] + axes.map { -$0 } + [far - offset]).map(Float.init)
        guard planes.allSatisfy(\.isFinite), axes.contains(where: { $0 != 0 }) else { throw Failure.invalidInput }
        return planes
    }

    /// Planes use the same voxel-space half-spaces as VolumeCropPlanes.
    /// Clip each scanline once. Both filters, if present, must match the
    /// physical grid byte for byte, with zero outside the selection.
    public func measure(samples: Data, threshold: Float, delta: Float, clippingPlanes: [Float],
                        labels: Data? = nil, body: Data? = nil) throws -> Measurement {
        guard samples.count == count * MemoryLayout<Float>.stride, threshold.isFinite,
              delta >= 0, (threshold - delta).isFinite, (threshold + delta).isFinite,
              clippingPlanes.count.isMultiple(of: 4), clippingPlanes.allSatisfy(\.isFinite),
              labels?.count ?? count == count, body?.count ?? count == count else { throw Failure.invalidInput }
        try Task.checkCancellation()
        var mask = Data(count: count)
        var accepted = 0, lower = 0, higher = 0
        let planes = stride(from: 0, to: clippingPlanes.count, by: 4).map { i in
            SIMD4<Double>(Double(clippingPlanes[i]), Double(clippingPlanes[i+1]),
                          Double(clippingPlanes[i+2]), Double(clippingPlanes[i+3]))
        }
        try samples.withUnsafeBytes { (pixels: UnsafeRawBufferPointer) in
            try (labels ?? Data()).withUnsafeBytes { (visibility: UnsafeRawBufferPointer) in
                try (body ?? Data()).withUnsafeBytes { (inside: UnsafeRawBufferPointer) in
                    try mask.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                        for z in 0..<slices {
                            try Task.checkCancellation()
                            for y in 0..<rows {
                                var lo = 0, hi = columns - 1
                                for p in planes {
                                    let d = p.y * Double(y) + p.z * Double(z) + p.w
                                    if p.x == 0 {
                                        if d < 0 { hi = -1; break }
                                    } else if p.x > 0 {
                                        lo = max(lo, Int(min(Double(columns), max(0, ceil(-d / p.x)))))
                                    } else {
                                        hi = min(hi, Int(max(-1, min(Double(columns - 1), floor(-d / p.x)))))
                                    }
                                }
                                guard lo <= hi else { continue }
                                let base = (z * rows + y) * columns
                                for i in (base + lo)...(base + hi) {
                                    if !visibility.isEmpty && visibility[i] == 0 { continue }
                                    if !inside.isEmpty && inside[i] == 0 { continue }
                                    let value = pixels.loadUnaligned(fromByteOffset: i * 4, as: Float.self)
                                    guard value.isFinite, value >= threshold - delta else { continue }
                                    lower += 1
                                    if value >= threshold {
                                        output[i] = 1
                                        accepted += 1
                                        if value >= threshold + delta { higher += 1 }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return Measurement(mask: mask, count: accepted, atLowerThreshold: lower, atHigherThreshold: higher,
                           millilitres: calibration.map { Double(accepted) * $0.millilitres })
    }

    /// Estimate the body on a roughly 2 mm lattice. Remove thin supports,
    /// keep substantial connected components, regrow only through tissue,
    /// then close internal air cavities slice by slice. Nothing is written
    /// to the volume. An empty estimate is a failed operation.
    public func bodySelection(samples: Data) throws -> Data {
        guard hounsfield, let calibration, samples.count == count * 4 else { throw Failure.invalidInput }
        try Task.checkCancellation()
        let grid = BodyGrid(dimensions: SIMD3(columns, rows, slices), spacing: calibration.spacing)
        let coarse = try grid.selection(samples: samples)
        var output = Data(count: count)
        try output.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for z in 0..<slices {
                try Task.checkCancellation()
                for y in 0..<rows {
                    let base = (z * rows + y) * columns
                    let line = ((z / grid.fz) * grid.height + y / grid.fy) * grid.width
                    for x in 0..<columns { bytes[base + x] = coarse[line + x / grid.fx] }
                }
            }
        }
        return output
    }

    private struct BodyGrid {
        let dimensions: SIMD3<Int>
        let fx, fy, fz, width, height, depth, plane, size: Int

        init(dimensions: SIMD3<Int>, spacing: SIMD3<Double>) {
            self.dimensions = dimensions
            func factor(_ axis: Int) -> Int {
                Int(min(Double(dimensions[axis]), max(1, (2 / spacing[axis]).rounded())))
            }
            fx = factor(0)
            fy = factor(1)
            fz = factor(2)
            width = (dimensions.x + fx - 1) / fx
            height = (dimensions.y + fy - 1) / fy
            depth = (dimensions.z + fz - 1) / fz
            plane = width * height
            size = plane * depth
        }

        func neighbours(of i: Int, inSlice: Bool = false, _ visit: (Int) -> Void) {
            let x = i % width, y = (i / width) % height
            if x > 0 { visit(i - 1) }
            if x + 1 < width { visit(i + 1) }
            if y > 0 { visit(i - width) }
            if y + 1 < height { visit(i + width) }
            if !inSlice {
                if i >= plane { visit(i - plane) }
                if i + plane < size { visit(i + plane) }
            }
        }

        func selection(samples: Data) throws -> [UInt8] {
            var tissue = [UInt8](repeating: 0, count: size)
            var loose = tissue
            try samples.withUnsafeBytes { (data: UnsafeRawBufferPointer) in
                for z in 0..<depth {
                    try Task.checkCancellation()
                    for y in 0..<height {
                        for x in 0..<width {
                            let i = (z * height + y) * width + x
                            var sum: Float = 0
                            for corner in 0..<8 {
                                let u = min(dimensions.x - 1, x * fx + (corner & 1 == 0 ? fx / 4 : 3 * fx / 4))
                                let v = min(dimensions.y - 1, y * fy + (corner & 2 == 0 ? fy / 4 : 3 * fy / 4))
                                let w = min(dimensions.z - 1, z * fz + (corner & 4 == 0 ? fz / 4 : 3 * fz / 4))
                                let index = (w * dimensions.y + v) * dimensions.x + u
                                let value = data.loadUnaligned(fromByteOffset: index * 4, as: Float.self)
                                sum += value.isFinite ? value : -1024
                                if value.isFinite && value > -500 { loose[i] = 1 }
                            }
                            if sum > -300 * 8 { tissue[i] = 1 }
                        }
                    }
                }
            }
            var staged = [UInt8](repeating: 0, count: size)
            for _ in 0..<2 {
                for i in 0..<size {
                    if i.isMultiple(of: plane) { try Task.checkCancellation() }
                    var value = tissue[i]
                    if value != 0 {
                        if i % width == 0 || i % width == width - 1 ||
                            (i / width) % height == 0 || (i / width) % height == height - 1 ||
                            i < plane || i + plane >= size {
                            value = 0
                        } else {
                            neighbours(of: i) { value &= tissue[$0] }
                        }
                    }
                    staged[i] = value
                }
                swap(&staged, &tissue)
            }
            var queue = [Int32]()
            // Store each connected component as a contiguous range of the queue.
            var starts = [0], largest = 0
            for seed in 0..<size {
                if seed.isMultiple(of: plane) { try Task.checkCancellation() }
                guard tissue[seed] != 0 else { continue }
                let start = queue.count
                queue.append(Int32(seed))
                tissue[seed] = 0
                var cursor = start
                while cursor < queue.count {
                    if cursor.isMultiple(of: 65536) { try Task.checkCancellation() }
                    neighbours(of: Int(queue[cursor])) { i in
                        if tissue[i] != 0 { tissue[i] = 0; queue.append(Int32(i)) }
                    }
                    cursor += 1
                }
                starts.append(cursor)
                largest = max(largest, cursor - start)
            }
            guard largest > 0 else { throw Failure.noBody }
            for (from, to) in zip(starts, starts.dropFirst()) where (to - from) * 25 >= largest {
                for j in from..<to { tissue[Int(queue[j])] = 1 }
            }

            // Expand from the frontier instead of scanning every cell for every pass.
            queue.removeAll(keepingCapacity: true)
            for i in 0..<size where tissue[i] != 0 { queue.append(Int32(i)) }
            var start = 0
            for _ in 0..<27 {
                let end = queue.count
                if start == end { break }
                for j in start..<end {
                    if j.isMultiple(of: 65536) { try Task.checkCancellation() }
                    neighbours(of: Int(queue[j])) { i in
                        if loose[i] != 0 && tissue[i] == 0 { tissue[i] = 1; queue.append(Int32(i)) }
                    }
                }
                start = end
            }

            for z in 0..<depth {
                try Task.checkCancellation()
                queue.removeAll(keepingCapacity: true)
                let base = z * plane
                func visit(_ i: Int) {
                    if tissue[i] == 0 { tissue[i] = 2; queue.append(Int32(i)) }
                }
                for x in 0..<width { visit(base + x); visit(base + plane - width + x) }
                for y in 0..<height { visit(base + y * width); visit(base + y * width + width - 1) }
                var cursor = 0
                while cursor < queue.count {
                    neighbours(of: Int(queue[cursor]), inSlice: true, visit)
                    cursor += 1
                }
                for i in base..<(base + plane) { tissue[i] = tissue[i] == 2 ? 0 : 1 }
            }
            for _ in 0..<2 {
                for i in 0..<size {
                    if i.isMultiple(of: plane) { try Task.checkCancellation() }
                    var value = tissue[i]
                    if value == 0 { neighbours(of: i) { value |= tissue[$0] } }
                    staged[i] = value
                }
                swap(&staged, &tissue)
            }
            return tissue
        }
    }
}
