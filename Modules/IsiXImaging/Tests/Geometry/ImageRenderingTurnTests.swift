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

/// The image a view renders, flipped and turned: an exported 16-bit image
/// "as stored in memory" is made of it, and its values are the source's.
struct ImageRenderingTurnTests {
    /// A block of distinct values, 5 columns by 3 rows.
    private let width = 5, height = 3
    private var block: [Float] { (0..<15).map { Float($0 * 7 + 1) } }

    /// `values` (width × height) rendered at their own size, flipped and
    /// turned, into `outputWidth` × `outputHeight`.
    private func rendered(_ values: [Float], width: Int, height: Int, xFlipped: Bool = false, yFlipped: Bool = false,
                          rotation: Float, outputWidth: Int, outputHeight: Int) throws -> [Float] {
        let source = malloc(values.count * 4)!
        values.withUnsafeBytes { _ = memcpy(source, $0.baseAddress!, values.count * 4) }
        let output = try #require(ImageRendering.rotatedImage(
            source, ownsSource: true, width: width, height: height, xFlipped: xFlipped, yFlipped: yFlipped,
            scaledWidth: UInt(width), scaledHeight: UInt(height), rotation: rotation,
            outputWidth: Int32(outputWidth), outputHeight: Int32(outputHeight), background: -1000, backgroundOffset: 0))
        defer { free(output) }
        return Array(UnsafeBufferPointer(start: output.assumingMemoryBound(to: Float.self), count: outputWidth * outputHeight))
    }

    /// The values of a width × height image moved, not resampled: mirrored
    /// left to right, upside down, then turned clockwise by `quarters`.
    private func moved(_ values: [Float], width: Int, height: Int, xFlipped: Bool = false, yFlipped: Bool = false,
                       quarters: Int) -> [Float] {
        var grid = (0..<height).map { row in (0..<width).map { values[row * width + $0] } }
        if xFlipped { grid = grid.map { Array($0.reversed()) } }
        if yFlipped { grid.reverse() }
        for _ in 0..<(((quarters % 4) + 4) % 4) {
            let rows = grid.count, columns = grid[0].count
            // A clockwise quarter turn: the first row becomes the last column.
            grid = (0..<columns).map { column in (0..<rows).map { grid[rows - 1 - $0][column] } }
        }
        return grid.flatMap { $0 }
    }

    @Test func aQuarterTurnMovesTheValuesAsTheyAre() throws {
        for (rotation, quarters) in [(Float(90), 1), (180, 2), (270, 3), (-90, 3), (360, 0), (450, 1)] {
            let sideways = quarters % 2 == 1
            let turned = try rendered(block, width: width, height: height, rotation: rotation,
                                      outputWidth: sideways ? height : width, outputHeight: sideways ? width : height)
            #expect(turned == moved(block, width: width, height: height, quarters: quarters), "turned by \(rotation)°")
        }
    }

    /// Values of any size and fraction come back bit for bit, the wide range
    /// of a 16-bit image and of a PET in SUV included: nothing on the way (the
    /// scaling to the image's own size, the turn) rounds them.
    @Test func aQuarterTurnKeepsEveryBitOfAValue() throws {
        let wide = 64, high = 48
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        let values = (0..<(wide * high)).map { _ -> Float in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int64(seed >> 33) % 70000) * 0.37 - 4096.125
        }
        for (rotation, quarters) in [(Float(0), 0), (90, 1), (180, 2), (270, 3)] {
            for xFlipped in [false, true] {
                let turns = xFlipped ? -quarters : quarters
                let sideways = quarters % 2 == 1
                let turned = try rendered(values, width: wide, height: high, xFlipped: xFlipped, rotation: rotation,
                                          outputWidth: sideways ? high : wide, outputHeight: sideways ? wide : high)
                let expected = moved(values, width: wide, height: high, xFlipped: xFlipped, quarters: turns)
                #expect(turned.map(\.bitPattern) == expected.map(\.bitPattern), "flipped \(xFlipped), turned by \(rotation)°")
            }
        }
    }

    @Test func aMirrorMovesTheValuesAsTheyAre() throws {
        for xFlipped in [false, true] {
            for yFlipped in [false, true] {
                for rotation in [Float(0), 90, 180, 270] {
                    // Each flip reverses the turn that follows it.
                    let flips = (xFlipped ? 1 : 0) + (yFlipped ? 1 : 0)
                    let quarters = Int(rotation / 90) * (flips % 2 == 0 ? 1 : -1)
                    let sideways = quarters % 2 != 0
                    let turned = try rendered(block, width: width, height: height, xFlipped: xFlipped, yFlipped: yFlipped,
                                              rotation: rotation, outputWidth: sideways ? height : width,
                                              outputHeight: sideways ? width : height)
                    #expect(turned == moved(block, width: width, height: height, xFlipped: xFlipped, yFlipped: yFlipped,
                                            quarters: quarters),
                            "flipped \(xFlipped)/\(yFlipped), turned by \(rotation)°")
                }
            }
        }
    }

    /// The exact turn goes the way the resampled one went, which the view
    /// still uses for other angles: of the four quarter turns of a ramp, the
    /// one the rendering gives is the nearest to the resampled turn, which
    /// shifts and rings the values by a fraction of a pixel.
    @Test func theExactTurnGoesTheWayTheViewTurns() throws {
        let side = 12
        let ramp = (0..<(side * side)).map { Float($0 % side) * 3 + Float($0 / side) * 50 }
        for xFlipped in [false, true] {
            for rotation in [Float(90), 180, 270] {
                let exact = try rendered(ramp, width: side, height: side, xFlipped: xFlipped, rotation: rotation,
                                         outputWidth: side, outputHeight: side)
                let flipped = xFlipped ? moved(ramp, width: side, height: side, xFlipped: true, quarters: 0) : ramp
                let angle = rotation * ImagePlaneCoordinates.degreesToRadians * (xFlipped ? -1 : 1)
                var input = flipped
                var resampled = [Float](repeating: 0, count: side * side)
                input.withUnsafeMutableBytes { input in
                    resampled.withUnsafeMutableBytes { output in
                        var src = vImage_Buffer(data: input.baseAddress, height: vImagePixelCount(side),
                                                width: vImagePixelCount(side), rowBytes: side * 4)
                        var dst = vImage_Buffer(data: output.baseAddress, height: vImagePixelCount(side),
                                                width: vImagePixelCount(side), rowBytes: side * 4)
                        _ = vImageRotate_PlanarF(&src, &dst, nil, -angle, 0, vImage_Flags(kvImageHighQualityResampling))
                    }
                }
                // How far a candidate is from the resampled turn, away from the edges.
                func distance(_ candidate: [Float]) -> Float {
                    var sum: Float = 0
                    for row in 2..<(side - 2) {
                        for column in 2..<(side - 2) {
                            sum += abs(candidate[row * side + column] - resampled[row * side + column])
                        }
                    }
                    return sum / Float((side - 4) * (side - 4))
                }
                let candidates = (0..<4).map { moved(flipped, width: side, height: side, quarters: $0) }
                let nearest = candidates.min { distance($0) < distance($1) }
                #expect(nearest == exact, "flipped \(xFlipped), turned by \(rotation)°: \(candidates.map(distance))")
            }
        }
    }

    @Test func anotherAngleStillResamples() throws {
        let turned = try rendered(block, width: width, height: height, rotation: 30, outputWidth: 7, outputHeight: 7)
        let values = Set(block)
        #expect(turned.contains { $0 != -1000 && !values.contains($0) })
    }

    /// The corners a turn uncovers get the background and its offset at every
    /// angle that is not a whole number of quarter turns, a fraction of a
    /// degree from one included: 90.5° is not 90°, nor 0.7° no turn at all.
    @Test func anAngleBesideAQuarterTurnFillsItsCornersAsAnyOther() throws {
        let side = 40
        let flat = [Float](repeating: 500, count: side * side)
        for rotation: Float in [30, 0.7, 90.5, 179.9, -89.6] {
            let source = malloc(flat.count * 4)!
            flat.withUnsafeBytes { _ = memcpy(source, $0.baseAddress!, flat.count * 4) }
            // Into a larger output, whose corners the turned image does not reach.
            let output = try #require(ImageRendering.rotatedImage(
                source, ownsSource: true, width: side, height: side, xFlipped: false, yFlipped: false,
                scaledWidth: UInt(side), scaledHeight: UInt(side), rotation: rotation,
                outputWidth: Int32(side * 2), outputHeight: Int32(side * 2), background: -1000, backgroundOffset: -24))
            defer { free(output) }
            let values = output.assumingMemoryBound(to: Float.self)
            #expect(values[0] == -1024, "the corner of a turn by \(rotation)° is \(values[0])")
            #expect(abs(values[side * 2 * side + side] - 500) < 0.01, "the centre of a turn by \(rotation)°")
        }
    }

    @Test func aQuarterTurnIntoAnotherSizeIsResampled() throws {
        // The view's own size, not the image's turned: the turn alone does not fill it.
        let turned = try rendered(block, width: width, height: height, rotation: 90, outputWidth: 5, outputHeight: 5)
        #expect(turned.count == 25)
        #expect(ImageRendering.exactQuarterTurn(90, from: vImage_Buffer(data: nil, height: 3, width: 5, rowBytes: 20),
                                                into: vImage_Buffer(data: nil, height: 5, width: 5, rowBytes: 20)) == nil)
        #expect(ImageRendering.exactQuarterTurn(90.5, from: vImage_Buffer(data: nil, height: 3, width: 5, rowBytes: 20),
                                                into: vImage_Buffer(data: nil, height: 5, width: 3, rowBytes: 12)) == nil)
    }
}
