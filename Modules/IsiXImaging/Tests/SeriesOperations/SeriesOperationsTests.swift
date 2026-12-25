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
import Testing
@testable import IsiXImaging

@Suite struct SeriesReslicePlanTests {

    @Test func smallStackIsSquaredToTheInterval() {
        // 12 slices 2.5 apart, rows 0.8: 37.5 rows, 36 once even.
        let plan = SeriesReslicePlan(direction: 0, sliceCount: 12, width: 24, height: 20, spacingX: 0.8, spacingY: 0.6, sliceInterval: 2.5)
        #expect(plan.square && !plan.squareAbandoned)
        #expect(plan.sliceCount == 20 && plan.width == 24 && plan.height == 36)
        #expect(plan.spacingX == 0.8 && plan.spacingY == 0.8)
    }

    @Test func squareAbandonedWhenItAddsNoRows() {
        let plan = SeriesReslicePlan(direction: 1, sliceCount: 12, width: 24, height: 20, spacingX: 0.8, spacingY: 0.6, sliceInterval: -0.5)
        #expect(!plan.square && plan.squareAbandoned)
        #expect(plan.sliceCount == 24 && plan.width == 20 && plan.height == 12)
        #expect(plan.spacingX == 0.6 && plan.spacingY == 0.5)
    }

    @Test func largeStacksAreNotSquared() {
        #expect(!SeriesReslicePlan(direction: 0, sliceCount: 100, width: 10, height: 10, spacingX: 1, spacingY: 1, sliceInterval: 1).square)
        #expect(!SeriesReslicePlan(direction: 0, sliceCount: 10, width: 257, height: 10, spacingX: 1, spacingY: 1, sliceInterval: 5).square)
        let plan = SeriesReslicePlan(direction: 0, sliceCount: 13, width: 25, height: 21, spacingX: 1, spacingY: 1, sliceInterval: 0.25)
        #expect(plan.width == 24 && plan.height == 12 && plan.squareAbandoned)
    }

    @Test func referenceSliceIsTheLastOfAnEvenCount() {
        #expect(SeriesReslicePlan.referenceSliceIndex(sliceCount: 13) == 11)
        #expect(SeriesReslicePlan.referenceSliceIndex(sliceCount: 12) == 11)
    }

    @Test func noSpacingDoesNotTrap() {
        let plan = SeriesReslicePlan(direction: 0, sliceCount: 10, width: 10, height: 10, spacingX: 0, spacingY: 0, sliceInterval: 1)
        #expect(plan.square && plan.height == Int.max / 2 * 2)
    }
}

@Suite struct SeriesResliceTests {

    @Test func orientationTakesTheNormalAsColumns() {
        let axial: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        #expect(SeriesReslice.orientation(direction: 0, reference: axial, sign: 1) == [1, 0, 0, 0, 0, -1, 0, 0, 1])
        #expect(SeriesReslice.orientation(direction: 1, reference: axial, sign: 1) == [0, 1, 0, 0, 0, -1, 0, 0, 1])
    }

    @Test func rowsAreGatheredLastSliceFirst() {
        let slices: [[Float]] = [[1, 2, 3, 4], [5, 6, 7, 8], [9, 10, 11, 12]]	// 2×2 each
        var out = [Float](repeating: 0, count: 6)
        let pointers = slices.map { s -> UnsafePointer<Float> in
            let p = UnsafeMutablePointer<Float>.allocate(capacity: 4); p.initialize(from: s, count: 4); return UnsafePointer(p)
        }
        defer { pointers.forEach { UnsafeMutablePointer(mutating: $0).deallocate() } }
        SeriesReslice.gatherRows(pointers, row: 1, sourceWidth: 2, width: 2, into: &out, sign: 1)
        #expect(out == [11, 12, 7, 8, 3, 4])
        SeriesReslice.gatherRows(pointers, row: 0, sourceWidth: 2, width: 2, into: &out, sign: -1)
        #expect(out == [1, 2, 5, 6, 9, 10])
    }

    @Test func columnsAreGatheredFromTheLastSliceBackwards() {
        // Two slices of 2×3 (width 2, height 3), stored one after the other.
        let volume: [Float] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
        var out = [Float](repeating: 0, count: 6)
        volume.withUnsafeBufferPointer { v in
            SeriesReslice.gatherColumns(v.baseAddress! + 6, column: 1, count: 2, sliceFloatCount: 6, rowFloats: 2, width: 3, into: &out, sign: 1)
        }
        // Row x of the new slice is slice count-1-x's column 1.
        #expect(out == [8, 10, 12, 2, 4, 6])
        volume.withUnsafeBufferPointer { v in
            SeriesReslice.gatherColumns(v.baseAddress!, column: 0, count: 2, sliceFloatCount: 6, rowFloats: 2, width: 3, into: &out, sign: -1)
        }
        #expect(out == [1, 3, 5, 7, 9, 11])
    }
}

@Suite struct SeriesTransformsTests {

    @Test func rotationConstants() {
        #expect(SeriesRotation(vImageConstant: Int(kRotate90DegreesClockwise)) == .clockwise90)
        #expect(SeriesRotation(vImageConstant: Int(kRotate180DegreesClockwise)) == .clockwise180)
        #expect(SeriesRotation(vImageConstant: Int(kRotate270DegreesClockwise)) == .clockwise270)
        #expect(SeriesRotation(vImageConstant: Int(kRotate0DegreesClockwise)) == nil)
        #expect(!SeriesRotation.clockwise180.swapsAxes && SeriesRotation.clockwise90.swapsAxes)
    }

    @Test func originPixelOfEachTurn() {
        #expect(SeriesRotation.clockwise90.originPixel(width: 10, height: 6) == (-9, 0))
        #expect(SeriesRotation.clockwise180.originPixel(width: 10, height: 6) == (-9, -5))
        #expect(SeriesRotation.clockwise270.originPixel(width: 10, height: 6) == (0, -5))
    }

    @Test func flipsReverseRowsOrColumns() {
        let o: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        #expect(SeriesTransforms.verticallyFlipped(o) == [1, 0, 0, -0.0, -1, -0.0, 0, 0, 1])
        #expect(SeriesTransforms.horizontallyFlipped(o) == [-1, -0.0, -0.0, 0, 1, 0, 0, 0, 1])
    }

    @Test func quarterTurnOfAnAxialSlice() {
        let o = SeriesTransforms.rotated([1, 0, 0, 0, 1, 0, 0, 0, 0], by: .clockwise90)
        #expect(Array(o[6...8]) == [0, 0, 1])
        #expect(abs(o[0]) < 1e-7 && abs(o[1] + 1) < 1e-7)
        #expect(abs(o[3] - 1) < 1e-7 && abs(o[4]) < 1e-7)
    }

    private typealias Operation = SeriesTransforms.Operation
    private typealias Buffer = SeriesTransforms.Buffer

    @Test func eachObliqueSampleAndItsContourKeepTheirPatientPosition() throws {
        let vectors = [0.6, 0.8, 0.0, -0.64, 0.48, 0.6, 0.48, -0.36, 0.8]
        let sx = 0.47295, sy = 1.25073
        let origin = [12.0, 23.0, 34.0]
        let operations: [Operation] = [.flipVertically, .flipHorizontally, .rotate(.clockwise90),
                                       .rotate(.clockwise180), .rotate(.clockwise270)]
        for operation in operations {
            var samples = (0..<35).map(Float.init)
            try samples.withUnsafeMutableBufferPointer { pixels in
                let buffer = try #require(Buffer(pixels: pixels.baseAddress!, width: 7, height: 5, volume: UnsafeRawBufferPointer(pixels)))
                #expect(operation.apply(to: [buffer]))
            }
            let w = operation.swapsAxes ? 5 : 7, h = 35 / w
            let dx = operation.swapsAxes ? sy : sx, dy = operation.swapsAxes ? sx : sy
            let turned = operation.orientation(vectors)
            let offset = operation.originPixel(width: w, height: h)
            let start = SeriesTransforms.origin(origin, orientation: turned, spacingX: dx, spacingY: dy, pixel: offset)
            let mapping = operation.mapping(width: 7, height: 5)
            for (j, value) in samples.enumerated() {
                let x = Double(Int(value) % 7), y = Double(Int(value) / 7)
                let u = Double(j % w), v = Double(j / w)
                let point = CGPoint(x: x + 0.5, y: y + 0.5).applying(mapping)
                #expect(point == CGPoint(x: u + 0.5, y: v + 0.5))
                for k in 0..<3 {
                    let before = origin[k] + x * sx * vectors[k] + y * sy * vectors[3 + k]
                    let after = start[k] + u * dx * turned[k] + v * dy * turned[3 + k]
                    #expect(abs(before - after) < 1e-12)
                }
            }
        }
    }

    @Test func mixedShapesGapsAndBrushUseTheirOwnStrides() throws {
        var samples: [Float] = [1, 2, 3, 4, 5, 6, -1, 7, 8, 9, 10, 11, 12, 13, 14, 15, -2]
        var brush: [UInt8] = [0, 1, 2, 3, 255, 5]
        let original = samples
        func apply(_ operation: Operation, turned: Bool) throws {
            try samples.withUnsafeMutableBufferPointer { pixels in
                try brush.withUnsafeMutableBufferPointer { bytes in
                    let base = pixels.baseAddress!, volume = UnsafeRawBufferPointer(pixels)
                    let w = turned ? 2 : 3, h = turned ? 3 : 2
                    let a = try #require(Buffer(pixels: base, width: w, height: h, volume: volume))
                    let b = try #require(Buffer(pixels: base + 7, width: h, height: w, volume: volume))
                    let c = try #require(Buffer(pixels: base + 13, width: turned ? 1 : 3, height: turned ? 3 : 1, volume: volume))
                    let mask = try #require(Buffer(mask: bytes.baseAddress!, width: w, height: h))
                    #expect(operation.apply(to: [b, mask, c, a]))
                }
            }
        }
        try apply(.rotate(.clockwise90), turned: false)
        #expect(samples == [4, 1, 5, 2, 6, 3, -1, 11, 9, 7, 12, 10, 8, 13, 14, 15, -2])
        #expect(brush == [3, 0, 255, 1, 5, 2])
        try apply(.rotate(.clockwise270), turned: true)
        #expect(samples == original)
        #expect(brush == [0, 1, 2, 3, 255, 5])
        try apply(.flipHorizontally, turned: false)
        #expect(samples == [3, 2, 1, 6, 5, 4, -1, 8, 7, 10, 9, 12, 11, 15, 14, 13, -2])
        #expect(brush == [2, 1, 0, 5, 255, 3])
        try apply(.flipVertically, turned: false)
        #expect(samples == [6, 5, 4, 3, 2, 1, -1, 12, 11, 10, 9, 8, 7, 15, 14, 13, -2])
        #expect(brush == [5, 255, 3, 2, 1, 0])
        try apply(.rotate(.clockwise180), turned: false)
        #expect(samples == original)
        #expect(brush == [0, 1, 2, 3, 255, 5])
    }

    @Test func invalidRangesLeaveTheWholeSeriesUntouched() throws {
        var samples = (0..<12).map(Float.init)
        try samples.withUnsafeMutableBufferPointer { pixels in
            let base = pixels.baseAddress!, volume = UnsafeRawBufferPointer(pixels)
            #expect(Buffer(pixels: base, width: Int.max, height: 2, volume: volume) == nil)
            #expect(Buffer(pixels: base, width: 3, height: 0, volume: volume) == nil)
            #expect(Buffer(pixels: base + 7, width: 3, height: 2, volume: volume) == nil)
            let a = try #require(Buffer(pixels: base, width: 3, height: 2, volume: volume))
            let b = try #require(Buffer(pixels: base + 5, width: 3, height: 2, volume: volume))
            #expect(!Operation.rotate(.clockwise90).apply(to: [a, b]))
        }
        #expect(samples == (0..<12).map(Float.init))
    }
}

@Suite struct SeriesConsistencyTests {

    @Test func matrixMismatchesAndTheSliceThatCanGo() {
        let one = SeriesConsistency.matrixMismatches(widths: [9, 8, 8, 8, 8], heights: [6, 6, 6, 6, 6], width: 8, height: 6)
        #expect(one.count == 1 && one.first == 0)
        #expect(SeriesConsistency.dropsOneSlice(mismatches: one, sliceCount: 5) == 0)
        let middle = SeriesConsistency.matrixMismatches(widths: [8, 8, 9, 8, 8], heights: [6, 6, 6, 6, 6], width: 8, height: 6)
        #expect(SeriesConsistency.dropsOneSlice(mismatches: middle, sliceCount: 5) == nil)
        let last = SeriesConsistency.matrixMismatches(widths: [8, 8, 8, 8, 8], heights: [6, 6, 6, 6, 7], width: 8, height: 6)
        #expect(SeriesConsistency.dropsOneSlice(mismatches: last, sliceCount: 5) == 4)
    }

    @Test func orientationTolerance() {
        let a: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        #expect(!SeriesConsistency.orientationDiffers([1.0005, 0, 0, 0, 1, 0, 0, 0, 1], from: a))
        #expect(SeriesConsistency.orientationDiffers([1, 0, 0, 0, 0.998, 0, 0, 0, 1], from: a))
    }

    @Test func endSlicesContinueTheStack() {
        #expect(SeriesConsistency.extrapolatedFirstOrigin(second: [0, 0, 2], third: [0, 0, 4]) == [0, 0, 0])
        #expect(SeriesConsistency.extrapolatedLastOrigin(penultimate: [1, 0, 6], antepenultimate: [1, 0, 4]) == [1, 0, 8])
    }
}

@Suite struct GantryTiltCorrectionTests {

    @Test func sameOrientationOnly() {
        let model: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        #expect(GantryTiltCorrection.hasModelOrientation([1, 0, 0, 0, 1, 0, 0.3, 0, 0.9], model: model))
        #expect(!GantryTiltCorrection.hasModelOrientation([1, 0, 0, 0, 0.9999, 0.01, 0, 0, 1], model: model))
    }

    @Test func parametersOfASlideAlongTheGantry() {
        let axial: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        let p = GantryTiltCorrection.parameters(sensor: axial, model: axial, offset: [0, 1.5, -4])
        #expect(p == [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 1.5, -4])
        // Only the part of the offset along the normal is kept.
        #expect(GantryTiltCorrection.projectedOrigin(modelOrigin: [10, 20, 30], model: axial, offset: [0, 1.5, -4]) == [10, 20, 26])
    }

    @Test func theSliceIsBroughtAlongTheNormalAlone() {
        let axial: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        // Sheared along its columns: what is left within the plane, 1.5 mm, is the shift of the pixels.
        #expect(GantryTiltCorrection.frameTranslation(offset: [0, 1.5, -4], model: axial) == [0, 0, -4])
        // Tilted 20 degrees about x, stepping 2 mm along the table: the distance of the planes, 2 cos 20.
        let c = cos(20 * Double.pi / 180), s = sin(20 * Double.pi / 180)
        let tilted: [Double] = [1, 0, 0, 0, c, -s, 0, s, c]
        let t = GantryTiltCorrection.frameTranslation(offset: [0, 0, 2], model: tilted)
        #expect(t[0] == 0 && t[1] == 0 && abs(t[2] - 2 * c) < 1e-12)
    }

    @Test func theContentMovesByThePartOfTheOffsetInThePlane() {
        // Tilted 20 degrees about x, stepping along the table: 60 mm from the model, the rows slide by 60 sin 20.
        let c = cos(20 * Double.pi / 180), s = sin(20 * Double.pi / 180)
        let tilted: [Double] = [1, 0, 0, 0, c, -s, 0, s, c]
        let shift = GantryTiltCorrection.pixelShift(offset: [0, 0, 60], model: tilted, spacingX: 0.5, spacingY: 0.4)
        #expect(shift.dx == 0)
        #expect(abs(Double(shift.dy) * 0.4 + 20.521) < 0.001)
        // It is the way from the corrected origin back to the slice's own.
        let corrected = GantryTiltCorrection.projectedOrigin(modelOrigin: [0, 0, 0], model: tilted, offset: [0, 0, 60])
        let back = (0..<3).reduce(0.0) { $0 + ([0, 0, 60][$1] - corrected[$1]) * tilted[3 + $1] }
        #expect(abs(Double(shift.dy) * 0.4 - back) < 1e-9)
        // The model, and a slice straight above it, do not move.
        #expect(GantryTiltCorrection.pixelShift(offset: [0, 0, 0], model: tilted, spacingX: 0.5, spacingY: 0.4) == .zero)
        #expect(GantryTiltCorrection.pixelShift(offset: [0, 2 * s, 2 * c], model: tilted, spacingX: 0.5, spacingY: 0.4) == .zero)
    }

    @Test func aCorrectedStackTellsTheSliceItWasBroughtOnto() {
        let axial: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        // Five slices of a gantry tilted about x: 2 mm along z, 1 mm along y.
        let files = (0..<5).map { [0, Double($0), 2 * Double($0)] }
        func corrected(onto model: Int) -> [[Double]] {
            files.map { GantryTiltCorrection.projectedOrigin(modelOrigin: files[model], model: axial,
                                                             offset: zip($0, files[model]).map { $0 - $1 }) }
        }
        #expect(GantryTiltCorrection.modelSlice(fileOrigins: files, origins: corrected(onto: 2), orientation: axial) == 2)
        // The middle of a stack reversed since is another slice.
        #expect(GantryTiltCorrection.modelSlice(fileOrigins: files, origins: corrected(onto: 3), orientation: axial) == 3)
        // As the files give it, the stack has no model.
        #expect(GantryTiltCorrection.modelSlice(fileOrigins: files, origins: files, orientation: axial) == nil)
        // Moved in another way (every origin typed 5 mm off but one): not a correction.
        var typed = files.map { [$0[0] + 5, $0[1], $0[2]] }
        typed[2] = files[2]
        #expect(GantryTiltCorrection.modelSlice(fileOrigins: files, origins: typed, orientation: axial) == nil)
        #expect(GantryTiltCorrection.modelSlice(fileOrigins: files, origins: Array(files.dropLast()), orientation: axial) == nil)
    }
}
