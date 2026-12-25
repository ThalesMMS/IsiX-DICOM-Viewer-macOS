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
import simd
@testable import IsiXImaging

// A 2D viewer's reslice, made as ViewerSeriesReslice makes it from the plan,
// the orientation and the worker, on stacks placed in the patient: every pixel
// of the new slices must hold what the stack has where the new slice says the
// pixel is.

/// Slices placed in the patient (mm), their pixels one after the other.
private struct PlacedStack {
    var width: Int
    var height: Int
    var spacingX: Double
    var spacingY: Double
    var row: SIMD3<Double>
    var column: SIMD3<Double>
    var origins: [SIMD3<Double>]
    var pixels: [Float]

    var count: Int { origins.count }
    var normal: SIMD3<Double> { simd_cross(row, column) }
    /// The interval from the first slice to the second along the normal, as the viewer works it out.
    var interval: Double { count > 1 ? simd_dot(origins[1] - origins[0], normal) : 0 }
    var orientation: [Double] { [row.x, row.y, row.z, column.x, column.y, column.z, normal.x, normal.y, normal.z] }

    /// Where pixel (x, y) of slice `slice` is: its origin is the first pixel's centre.
    func position(slice: Int, x: Double, y: Double) -> SIMD3<Double> {
        origins[slice] + x * spacingX * row + y * spacingY * column
    }

    func pixel(slice: Int, x: Int, y: Int) -> Float { pixels[(slice * height + y) * width + x] }
}

/// A stack of one value per slice, plus a pattern within the slices that a
/// resampling between slices keeps as it is.
private struct Synthetic {
    let values: [Float]
    let stack: PlacedStack

    static func pattern(_ x: Double, _ y: Double) -> Double { x * 0.25 + y * 0.0625 }

    init(values: [Float], width: Int, height: Int, spacing: Double, row: SIMD3<Double>, column: SIMD3<Double>,
         first: SIMD3<Double>, interval: Double) {
        self.values = values
        let normal = simd_cross(row, column)
        var pixels: [Float] = []
        for value in values {
            for y in 0..<height { for x in 0..<width { pixels.append(value + Float(Synthetic.pattern(Double(x), Double(y)))) } }
        }
        stack = PlacedStack(width: width, height: height, spacingX: spacing, spacingY: spacing, row: row, column: column,
                            origins: values.indices.map { first + Double($0) * interval * normal }, pixels: pixels)
    }

    /// What lies at `p`: its place along the stack in slices from the first,
    /// its pixel within the slices, and the value the stack gives it there,
    /// linearly between the two slices around it, the first or last past them.
    func truth(at p: SIMD3<Double>) -> (slice: Double, x: Double, y: Double, value: Double) {
        let d = p - stack.origins[0]
        let slice = simd_dot(d, stack.normal) / stack.interval
        let x = simd_dot(d, stack.row) / stack.spacingX, y = simd_dot(d, stack.column) / stack.spacingY
        let clamped = min(max(slice, 0), Double(values.count - 1))
        let k = min(Int(clamped), values.count - 2), t = clamped - Double(k)
        let along = Double(values[k]) * (1 - t) + Double(values[k + 1]) * t
        return (slice, x, y, along + Synthetic.pattern(x, y))
    }
}

/// What the viewer's reslice makes of `stack`: the plan, and the new slices
/// placed as it places them, their pixels gathered by the worker.
private func reslice(_ stack: PlacedStack, direction: Int, isRGB: Bool = false) -> (plan: SeriesReslicePlan, stack: PlacedStack) {
    let plan = SeriesReslicePlan(direction: direction, sliceCount: stack.count, width: stack.width, height: stack.height,
                                 spacingX: stack.spacingX, spacingY: stack.spacingY, sliceInterval: stack.interval)
    let reference = SeriesReslicePlan.referenceSliceIndex(sliceCount: stack.count)
    let count = plan.gatheredSliceCount(of: stack.count)
    let offset = plan.firstRowOffset(gathered: count, referenceSlice: reference)
    let o = SeriesReslice.orientation(direction: direction, reference: stack.orientation, sign: plan.orientationSign)

    var source = stack.pixels
    var pixels = [Float](repeating: .nan, count: plan.sliceCount * plan.width * plan.height)
    let sliceFloats = stack.width * stack.height
    source.withUnsafeMutableBufferPointer { s in
        pixels.withUnsafeMutableBufferPointer { p in
            guard let base = s.baseAddress, let out = p.baseAddress else { return }
            let destinations = (0..<plan.sliceCount).map { out + $0 * plan.width * plan.height }
            let job: SeriesResliceJob = direction == 0
                ? .rows(of: (0..<count).map { UnsafePointer(base + $0 * sliceFloats) }, sourceWidth: stack.width, isRGB: isRGB,
                        plan: plan, sign: 1, into: destinations)
                : .columns(from: UnsafePointer(base + (count - 1) * sliceFloats), count: count, sliceFloatCount: sliceFloats,
                           rowFloats: stack.width, isRGB: isRGB, plan: plan, sign: 1, into: destinations)
            SeriesResliceWorker().gatherAndWait(job)
        }
    }
    // convertPix… of the reference's row (X) or column (Y), then the first row's offset.
    let origins = (0..<plan.sliceCount).map { i -> SIMD3<Double> in
        let p = direction == 0 ? stack.position(slice: reference, x: 0, y: Double(i)) : stack.position(slice: reference, x: Double(i), y: 0)
        guard offset != 0 else { return p }
        let moved = SeriesReslice.origin([p.x, p.y, p.z], movedBy: offset, alongColumnsOf: o)
        return SIMD3(moved[0], moved[1], moved[2])
    }
    return (plan, PlacedStack(width: plan.width, height: plan.height, spacingX: plan.spacingX, spacingY: plan.spacingY,
                              row: SIMD3(o[0], o[1], o[2]), column: SIMD3(o[3], o[4], o[5]), origins: origins, pixels: pixels))
}

/// The pixels of `resliced` that do not hold what `truth` has where they say
/// they are, are not on a pixel of its slices, or say they are more than half
/// a slice past its first or last slice; the first few described.
private func misplaced(_ resliced: PlacedStack, _ truth: Synthetic) -> (count: Int, first: [String]) {
    var count = 0, first: [String] = []
    let last = Double(truth.values.count - 1)
    for i in 0..<resliced.count {
        for r in 0..<resliced.height {
            for x in 0..<resliced.width {
                let t = truth.truth(at: resliced.position(slice: i, x: Double(x), y: Double(r)))
                let value = Double(resliced.pixel(slice: i, x: x, y: r))
                let onPixel = abs(t.x - t.x.rounded()) < 1e-6 && abs(t.y - t.y.rounded()) < 1e-6
                let inside = t.slice >= -0.5 - 1e-9 && t.slice <= last + 0.5 + 1e-9
                if abs(value - t.value) <= 1e-2 && onPixel && inside { continue }
                count += 1
                if first.count < 3 { first.append("slice \(i) row \(r) column \(x) holds \(value), says slice \(t.slice) (\(t.x), \(t.y)) of \(t.value)") }
            }
        }
    }
    return (count, first)
}

@Suite struct SeriesReslicePlacementTests {

    /// Every slice its own value.
    static func values(_ count: Int) -> [Float] {
        (0..<count).map { Float(($0 * 37) % 41 * 50 - 1000) }
    }

    /// `count` axial slices of 24×20 pixels of 1 mm, `interval` apart along
    /// their normal from z = `firstZ`; columns toward +y unless said otherwise.
    private static func axial(count: Int = 41, interval: Double = 2, firstZ: Double = 30,
                              column: SIMD3<Double> = [0, 1, 0]) -> Synthetic {
        Synthetic(values: values(count), width: 24, height: 20, spacing: 1, row: [1, 0, 0], column: column,
                  first: [-12, -10, firstZ], interval: interval)
    }

    @Test func squaredRowsAreCentredOnTheStack() {
        // 41 slices 2 mm apart, rows of 1 mm: 82 rows, the first a quarter
        // of a slice before the last slice gathered.
        let plan = SeriesReslicePlan(direction: 0, sliceCount: 41, width: 24, height: 20, spacingX: 1, spacingY: 1, sliceInterval: 2)
        #expect(plan.square && plan.height == 82 && plan.spacingY == 1)
        #expect(plan.gatheredSliceCount(of: 41) == 41)
        #expect(plan.rowSampling(gathered: 41) == SeriesResliceRowSampling(first: -0.25, step: 0.5))
        // Slice 39, the reference, is gathered row 1: the first row lies 2.5 mm before it.
        #expect(plan.firstRowOffset(gathered: 41, referenceSlice: 39) == -2.5)
        #expect(plan.orientationSign == 1)

        let even = SeriesReslicePlan(direction: 1, sliceCount: 40, width: 24, height: 20, spacingX: 1, spacingY: 1, sliceInterval: -2)
        #expect(even.height == 80 && even.rowSampling(gathered: 40) == SeriesResliceRowSampling(first: -0.25, step: 0.5))
        #expect(even.firstRowOffset(gathered: 40, referenceSlice: 39) == -0.5)
        #expect(even.orientationSign == -1)

        // Not squared: one row per slice of an even number, the first on the reference.
        let unsquared = SeriesReslicePlan(direction: 0, sliceCount: 41, width: 24, height: 20, spacingX: 1, spacingY: 1, sliceInterval: 0.5)
        #expect(!unsquared.square && unsquared.gatheredSliceCount(of: 41) == 40 && unsquared.rowSampling(gathered: 40) == nil)
        #expect(unsquared.firstRowOffset(gathered: 40, referenceSlice: 39) == 0)
    }

    @Test func resampledRowsAreCopiesOnTheSourceRowsAndLinearBetween() {
        let source: [Float] = [10, 20, 30, 40, 50, 60]	// 3 rows of 2
        var out = [Float](repeating: .nan, count: 12)
        SeriesReslice.resampleRows(source, rows: 3, into: &out, newRows: 6, width: 2, first: -0.25, step: 0.5)
        // Rows at -0.25 (the first), 0.25, 0.75, 1.25, 1.75, 2.25 (the last).
        #expect(out == [10, 20, 15, 25, 25, 35, 35, 45, 45, 55, 50, 60])
    }

    /// The four bytes of an ARGB pixel in the place of a float, as a colour slice keeps them.
    private static func argb(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Float {
        unsafeBitCast(SIMD4<UInt8>(255, red, green, blue), to: Float.self)
    }

    private static func channels(_ pixel: Float) -> SIMD4<UInt8> { unsafeBitCast(pixel, to: SIMD4<UInt8>.self) }

    @Test func resampledColourRowsAreSampledChannelByChannel() {
        let source = [Self.argb(100, 100, 100), Self.argb(0, 255, 7), Self.argb(50, 50, 50), Self.argb(255, 0, 8)]	// 2 rows of 2
        var out = [Float](repeating: 0, count: 6)
        SeriesReslice.resampleColorRows(source, rows: 2, into: &out, newRows: 3, width: 2, first: 0, step: 0.5)
        #expect(out.map(Self.channels) == [[255, 100, 100, 100], [255, 0, 255, 7], [255, 75, 75, 75], [255, 128, 128, 8],
                                           [255, 50, 50, 50], [255, 255, 0, 8]])
    }

    @Test func colourSlicesKeepTheirColoursInTheNewPlanes() {
        // 41 colour slices of 24×20, 2 mm apart: 82 rows of 1 mm, the three
        // channels changing from slice to slice, each in its own way.
        let ct = Self.axial()
        func colour(_ slice: Int, _ x: Int, _ y: Int) -> SIMD4<UInt8> {
            [255, UInt8((slice * 53 + x) % 256), UInt8((slice * 97 + y * 3) % 256), UInt8((slice * 151 + x * 5) % 256)]
        }
        var stack = ct.stack
        stack.pixels = (0..<stack.count).flatMap { s in
            (0..<stack.height).flatMap { y in (0..<stack.width).map { x in unsafeBitCast(colour(s, x, y), to: Float.self) } }
        }
        for direction in [0, 1] {
            let (plan, resliced) = reslice(stack, direction: direction, isRGB: true)
            #expect(plan.square && plan.height == 82)
            var wrong = 0
            for i in 0..<resliced.count {
                for r in 0..<resliced.height {
                    for x in 0..<resliced.width {
                        let t = ct.truth(at: resliced.position(slice: i, x: Double(x), y: Double(r)))
                        let place = min(max(t.slice, 0), Double(stack.count - 1))
                        let k = min(Int(place), stack.count - 2), column = Int(t.x.rounded()), row = Int(t.y.rounded())
                        let low = SIMD4<Double>(colour(k, column, row)), high = SIMD4<Double>(colour(k + 1, column, row))
                        let got = Self.channels(resliced.pixel(slice: i, x: x, y: r))
                        let difference = simd_abs(SIMD4<Double>(got) - (low + (high - low) * (place - Double(k))))
                        if got[0] != 255 || difference.max() > 1 { wrong += 1 }
                    }
                }
            }
            #expect(wrong == 0, "direction \(direction): \(wrong) pixels of another colour")
        }
    }

    @Test func coronalAndSagittalRowsLieWhereTheyHaveTheirPixels() {
        // 41 slices 2 mm apart, centres from z = 30 to 110: the coronal and
        // sagittal slices keep 82 rows of 1 mm, centred on the stack from
        // z = 110.5 down to 29.5.
        let ct = Self.axial()
        for direction in [0, 1] {
            let (plan, resliced) = reslice(ct.stack, direction: direction)
            #expect(plan.square && plan.height == 82 && plan.spacingY == 1)
            for i in [0, resliced.count / 2, resliced.count - 1] {
                #expect(abs(resliced.position(slice: i, x: 0, y: 0).z - 110.5) < 1e-9, "direction \(direction)")
                #expect(abs(resliced.position(slice: i, x: 0, y: 81).z - 29.5) < 1e-9, "direction \(direction)")
                // The first row is a copy of the last slice, the last row of the first.
                let source = direction == 0 ? (x: 0, y: i) : (x: i, y: 0)
                #expect(resliced.pixel(slice: i, x: 0, y: 0) == ct.stack.pixel(slice: 40, x: source.x, y: source.y))
                #expect(resliced.pixel(slice: i, x: 0, y: 81) == ct.stack.pixel(slice: 0, x: source.x, y: source.y))
            }
            let wrong = misplaced(resliced, ct)
            #expect(wrong.count == 0, "direction \(direction): \(wrong.count) pixels misplaced, \(wrong.first)")
        }
    }

    @Test func descendingStacksLieWhereTheyHaveTheirPixels() {
        // Slices from z = 110 down to 30: their normal points down, or they
        // go against it (a negative interval, a stack the viewer did not
        // reverse).
        let stacks = [Self.axial(firstZ: 110, column: [0, -1, 0]), Self.axial(interval: -2, firstZ: 110)]
        for (s, ct) in stacks.enumerated() {
            for direction in [0, 1] {
                let (plan, resliced) = reslice(ct.stack, direction: direction)
                #expect(plan.square && plan.height == 82 && plan.spacingY == 1)
                let ends = [resliced.position(slice: 0, x: 0, y: 0).z, resliced.position(slice: 0, x: 0, y: 81).z].sorted()
                #expect(abs(ends[0] - 29.5) < 1e-9 && abs(ends[1] - 110.5) < 1e-9, "stack \(s) direction \(direction): \(ends)")
                let wrong = misplaced(resliced, ct)
                #expect(wrong.count == 0, "stack \(s) direction \(direction): \(wrong.count) pixels misplaced, \(wrong.first)")
            }
        }
    }

    @Test func otherStacksLieWhereTheyHaveTheirPixels() {
        let a = 15 * Double.pi / 180, b = 40 * Double.pi / 180
        let obliqueRow = SIMD3(cos(a), sin(a), 0), obliqueColumn = SIMD3(-sin(a) * cos(b), cos(a) * cos(b), -sin(b))
        let stacks = [
            // Even, 2.5 mm apart, pixels of 0.8 mm, oblique.
            Synthetic(values: Self.values(12), width: 24, height: 20, spacing: 0.8, row: obliqueRow, column: obliqueColumn,
                      first: [3.25, -7.5, 12], interval: 2.5),
            // Odd, oblique, against its normal.
            Synthetic(values: Self.values(13), width: 25, height: 21, spacing: 0.5, row: obliqueRow, column: obliqueColumn,
                      first: [3.25, -7.5, 12], interval: -1.5),
            // Too thin to square: one row per slice.
            Self.axial(interval: 0.5),
            // Too many to square.
            Synthetic(values: (0..<120).map { Float($0 % 41) }, width: 12, height: 10, spacing: 1, row: [1, 0, 0], column: [0, 1, 0],
                      first: [0, 0, 0], interval: 1.5),
        ]
        for (s, ct) in stacks.enumerated() {
            for direction in [0, 1] {
                let wrong = misplaced(reslice(ct.stack, direction: direction).stack, ct)
                #expect(wrong.count == 0, "stack \(s) direction \(direction): \(wrong.count) pixels misplaced, \(wrong.first)")
            }
        }
    }

    @Test func backToAxialTheSlicesLieWhereTheyHaveTheirPixels() {
        for ct in [Self.axial(), Self.axial(firstZ: 110, column: [0, -1, 0])] {
            for direction in [0, 1] {
                // Coronal or sagittal, then back to axial along the new slices' rows.
                let turned = reslice(ct.stack, direction: direction).stack
                let (plan, axial) = reslice(turned, direction: 0)
                #expect(!plan.square && axial.count == 82)
                let wrong = misplaced(axial, ct)
                #expect(wrong.count == 0, "direction \(direction): \(wrong.count) pixels misplaced, \(wrong.first)")
            }
        }

        // The ascending stack's coronal back to axial: slice i at z = 110.5 - i.
        // The viewer turns them upright and reverses the descending stack, so
        // that it numbers slice 62 (z = 48.5) 19 and slice 60 (z = 50.5) 21.
        let ct = Self.axial()
        let axial = reslice(reslice(ct.stack, direction: 0).stack, direction: 0).stack
        let v = ct.values
        for (slice, z, below, fraction) in [(62, 48.5, 9, 0.25), (60, 50.5, 10, 0.25)] {
            let origin = axial.origins[slice]
            #expect(abs(origin.z - z) < 1e-9)
            let t = ct.truth(at: origin)
            #expect(abs(t.slice - (Double(below) + fraction)) < 1e-9)
            let along = Double(axial.pixel(slice: slice, x: 0, y: 0)) - Synthetic.pattern(t.x, t.y)
            #expect(abs(along - (Double(v[below]) * (1 - fraction) + Double(v[below + 1]) * fraction)) < 1e-2)
        }
    }
}
