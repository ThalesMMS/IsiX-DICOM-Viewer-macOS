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

/// A confirmed source image and the measurements made on it. The slice
/// index alone does not identify a frame in a multi-phase examination.
public struct L3Composition: Sendable, Encodable {
    public enum Failure: Error { case selection, calibration, coverage, saturation, segmentation }

    public struct Reference: Sendable, Encodable, Equatable {
        public let series: String
        public let phase: Int
        public let sop: String
        public let frame: Int
        public let slice: Int
        fileprivate let key: MaskVolumeKey
        fileprivate let placement: MaskPlacement
        private enum CodingKeys: CodingKey { case series, phase, sop, frame, slice }

        public init?(layer: MaskLayer, slice: Int, source: MaskSourceSlice, confirmed: Bool) {
            guard confirmed, !layer.key.seriesInstanceUID.isEmpty, let sop = source.sopInstanceUID,
                  !sop.isEmpty, (source.frameNumber ?? 1) > 0, let placement = layer.placement,
                  placement.holds(slice: slice, origin: source.origin, orientation: source.orientation) else { return nil }
            series = layer.key.seriesInstanceUID
            phase = layer.key.phase
            self.sop = sop
            frame = source.frameNumber ?? 1
            self.slice = slice
            key = layer.key
            self.placement = placement
        }
    }

    public struct Measurement: Sendable, Encodable {
        public let areaCM2: Double
        public let meanHU: Double

        fileprivate init?(_ sum: Double, _ count: Int, _ pixelArea: Double) {
            guard count > 0 else { return nil }
            areaCM2 = pixelArea * Double(count) / 100
            meanHU = sum / Double(count)
        }
    }

    public enum Tissue: UInt8, Sendable, CaseIterable {
        case subcutaneous = 1, intermuscular, visceral, muscleRange, boneRange, undividedFat
    }

    public let method = "L3-CT/2"
    public let reference: Reference
    public let columns, rows: Int
    public let columnSpacingMM, rowSpacingMM: Double
    public let origin, orientation: [Double]
    public let wallClosed: Bool
    public let identifiedMuscles: Measurement?
    public let muscles: [Int: Measurement]
    public let tissues: [Int: Measurement]
    public let muscleNames: [Int: String]
    public let tissueNames: [Int: String]
    /// Pixel-exact masks in row-major order. Overlapping muscle labels
    /// retain independent bits. A tissue code of zero is unclassified.
    public let muscleBitsUInt32LE: Data
    public let tissueCodesUInt8: Data

    public init(layers: [MaskLayer], reference: Reference, calibratedCT: [Float]) throws {
        guard let first = layers.first, let grid = first.grid, let placement = first.placement,
              grid.origins.indices.contains(reference.slice), first.key == reference.key,
              placement == reference.placement, abs(grid.normal.z) > 0.95,
              layers.allSatisfy({ $0.key == first.key && $0.placement == first.placement &&
                  $0.volume.rows == grid.rows && $0.volume.columns == grid.columns }) else { throw Failure.selection }
        let width = grid.columns, height = grid.rows
        let n = width * height, pixelArea = grid.columnSpacing * grid.rowSpacing
        guard n <= 4_194_304, width > 2, height > 2,
              grid.columnSpacing >= 0.125, grid.rowSpacing >= 0.125, pixelArea.isFinite,
              calibratedCT.count == n, calibratedCT.allSatisfy(\.isFinite) else { throw Failure.calibration }
        // A saturated pixel may indicate metal. Do not silently include it
        // in attenuation or infer a missing compartment from a truncated wall.
        guard !calibratedCT.contains(where: { $0 >= 3000 }) else { throw Failure.saturation }
        let mask = Plane(width: width, height: height)
        let body = try mask.filled(mask.largest(calibratedCT.map { $0 > -500 }))
        guard body.contains(true), !mask.touchesBorder(body) else { throw Failure.coverage }

        let profile = MuscleProfile.abdomen
        var bits = [UInt32](repeating: 0, count: n)
        for layer in layers {
            var lookup = [UInt32](repeating: 0, count: layer.volume.storage.maximumLabel + 1)
            for label in layer.labels {
                if let slot = profile.slot(label), lookup.indices.contains(label.value) {
                    lookup[label.value] = 1 << slot
                }
            }
            let wide = layer.volume.bytesPerLabel == 2
            layer.volume.plane(reference.slice).withUnsafeBytes { (data: UnsafeRawBufferPointer) in
                for i in bits.indices {
                    let v = wide ? Int(data.loadUnaligned(fromByteOffset: 2*i, as: UInt16.self)) : Int(data[i])
                    bits[i] |= lookup[v]
                }
            }
        }
        guard bits.contains(where: { $0 != 0 }), !bits.indices.contains(where: { bits[$0] != 0 && !body[$0] })
        else { throw Failure.segmentation }

        // Apply the single-slice tissue windows independently from the 3D
        // labels. Intensity alone cannot establish anatomical muscle identity.
        // The skin is a closed ring of soft tissue too, so the wall is looked for
        // underneath it. Every pixel of the body is still classified below.
        let wall = try mask.closedWall(hu: calibratedCT, body: body, dx: grid.columnSpacing, dy: grid.rowSpacing)
        let enclosed = try mask.filled(wall)
        let cavity = body.indices.lazy.filter { body[$0] && enclosed[$0] && !wall[$0] }.count
        let validWall = Double(cavity) >= 0.05 * Double(body.filter { $0 }.count)
        var values = [UInt8](repeating: 0, count: n)
        var regionCounts = [Int](repeating: 0, count: profile.left + 1)
        var regionSums = [Double](repeating: 0, count: regionCounts.count)
        var tissueCounts = [Int](repeating: 0, count: Tissue.allCases.count + 1)
        var tissueSums = [Double](repeating: 0, count: tissueCounts.count)
        for i in body.indices where body[i] {
            let hu = Double(calibratedCT[i])
            if bits[i] != 0 {
                var slots = profile.includingSides(bits[i]) | 1
                while slots != 0 {
                    let slot = slots.trailingZeroBitCount
                    regionSums[slot] += hu
                    regionCounts[slot] += 1
                    slots &= slots - 1
                }
            }
            guard hu >= -190 else { continue }
            let tissue: Tissue
            if hu < -29.5 {
                if !validWall { tissue = .undividedFat }
                else if wall[i] { tissue = .intermuscular }
                else { tissue = enclosed[i] ? .visceral : .subcutaneous }
            } else { tissue = hu < 150.5 ? .muscleRange : .boneRange }
            values[i] = tissue.rawValue
            tissueSums[Int(tissue.rawValue)] += hu
            tissueCounts[Int(tissue.rawValue)] += 1
        }
        self.reference = reference
        self.columns = width
        self.rows = height
        self.columnSpacingMM = grid.columnSpacing
        self.rowSpacingMM = grid.rowSpacing
        let p = grid.origins[reference.slice]
        origin = [p.x, p.y, p.z]
        orientation = placement.orientation
        wallClosed = validWall
        identifiedMuscles = Measurement(regionSums[0], regionCounts[0], pixelArea)
        var perSlot = [Int: Measurement]()
        for id in 1...profile.left { perSlot[id] = Measurement(regionSums[id], regionCounts[id], pixelArea) }
        muscles = perSlot
        var perTissue = [Int: Measurement]()
        for id in 1..<tissueCounts.count { perTissue[id] = Measurement(tissueSums[id], tissueCounts[id], pixelArea) }
        tissues = perTissue
        muscleNames = Dictionary(uniqueKeysWithValues: (profile.names + ["right_union","left_union"]).enumerated().map { ($0.offset+1,$0.element) })
        tissueNames = Dictionary(uniqueKeysWithValues: Tissue.allCases.map { (Int($0.rawValue),String(describing: $0)) })
        muscleBitsUInt32LE = bits.withUnsafeBytes { Data($0) }
        tissueCodesUInt8 = Data(values)
    }
}

private struct Plane {
    let width, height: Int

    func touchesBorder(_ mask: [Bool]) -> Bool {
        mask.prefix(width).contains(true) || mask.suffix(width).contains(true) ||
            (0..<height).contains { mask[$0 * width] || mask[$0 * width + width - 1] }
    }

    /// Flood with four-connected neighbourhoods. Seeds are marked before
    /// enqueueing so a concavity cannot enqueue the same pixel twice.
    func flood(_ seeds: [Int], through open: inout [Bool]) throws -> [Int] {
        var queue = seeds
        for seed in seeds { open[seed] = false }
        func visit(_ i: Int) {
            if open[i] { open[i] = false; queue.append(i) }
        }
        var i = 0
        while i < queue.count {
            if i & 0xFFFF == 0 { try Task.checkCancellation() }
            let p = queue[i]
            if p >= width { visit(p - width) }
            if p + width < open.count { visit(p + width) }
            if p % width != 0 { visit(p-1) }
            if p % width != width-1 { visit(p+1) }
            i += 1
        }
        return queue
    }

    func largest(_ tissue: [Bool]) throws -> [Bool] {
        var open = tissue, chosen = [Int]()
        for seed in open.indices where open[seed] {
            let component = try flood([seed], through: &open)
            if component.count > chosen.count { chosen = component }
        }
        var result = [Bool](repeating: false, count: open.count)
        for i in chosen { result[i] = true }
        return result
    }

    func filled(_ mask: [Bool]) throws -> [Bool] {
        var empty = mask.map(!)
        let edge = empty.indices.filter { empty[$0] && ($0 < width || $0 >= empty.count-width || $0 % width == 0 || $0 % width == width-1) }
        let exterior = try flood(edge, through: &empty)
        var result = [Bool](repeating: true, count: mask.count)
        for i in exterior { result[i] = false }
        return result
    }

    /// Bridge gaps with a disc of radius 6 mm, leaving out the outer 4 mm of the
    /// body, which hold the skin. Both radii come from physical spacing,
    /// including non-square pixels. Zero padding prevents edge wrap.
    func closedWall(hu: [Float], body: [Bool], dx: Double, dy: Double) throws -> [Bool] {
        func disc(_ radius: Double) -> (pixels: [UInt8], rx: Int, ry: Int) {
            let rx = Int(radius / dx), ry = Int(radius / dy), w = 2*rx+1
            var pixels = [UInt8](repeating: 0, count: w * (2*ry+1))
            for y in -ry...ry {
                for x in -rx...rx where hypot(Double(x)*dx, Double(y)*dy) <= radius {
                    pixels[(y+ry)*w + x+rx] = 255
                }
            }
            return (pixels, rx, ry)
        }
        let gap = disc(6), skin = disc(4)
        let stride = width + 2*gap.rx, rows = height + 2*gap.ry
        func padded(_ i: Int) -> Int { (i/width + gap.ry)*stride + i%width + gap.rx }
        var mask = [UInt8](repeating: 0, count: rows * stride)
        for i in body.indices where body[i] { mask[padded(i)] = 255 }
        var scratch = [UInt8](repeating: 0, count: mask.count)
        func apply(_ kernel: (pixels: [UInt8], rx: Int, ry: Int), dilating: Bool) throws {
            let result = mask.withUnsafeMutableBytes { bytes in
                scratch.withUnsafeMutableBytes { temp in
                    var src = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(rows), width: vImagePixelCount(stride), rowBytes: stride)
                    var dst = vImage_Buffer(data: temp.baseAddress, height: src.height, width: src.width, rowBytes: stride)
                    let h = vImagePixelCount(2*kernel.ry+1), w = vImagePixelCount(2*kernel.rx+1)
                    return dilating ? vImageDilate_Planar8(&src, &dst, 0, 0, kernel.pixels.map { 255 - $0 }, h, w, 0)
                        : vImageErode_Planar8(&src, &dst, 0, 0, kernel.pixels, h, w, 0)
                }
            }
            guard result == kvImageNoError else { throw L3Composition.Failure.segmentation }
            swap(&mask, &scratch)
        }
        try apply(skin, dilating: false)
        let interior = body.indices.map { mask[padded($0)] != 0 }
        for i in body.indices where hu[i] < -29.5 { mask[padded(i)] = 0 }
        try apply(gap, dilating: true)
        try apply(gap, dilating: false)
        return body.indices.map { interior[$0] && mask[padded($0)] != 0 }
    }
}
