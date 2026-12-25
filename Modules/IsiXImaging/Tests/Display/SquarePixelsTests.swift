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
@testable import IsiXImaging

struct SquarePixelsTests {
    @Test func oneSideGrowsAndNoneShrinks() {
        #expect(SquarePixels.size(width: 48, height: 24, pixelRatio: 2) == (48, 48))
        #expect(SquarePixels.size(width: 24, height: 48, pixelRatio: 0.5) == (48, 48))
        #expect(SquarePixels.size(width: 1024, height: 496, pixelRatio: 0.0039 / 0.011) == (2888, 496))
        #expect(SquarePixels.size(width: 512, height: 512, pixelRatio: 1) == (512, 512))
        // The noise of two spacings written with a different number of digits.
        #expect(SquarePixels.size(width: 512, height: 512, pixelRatio: 1.0000001) == (512, 512))
    }

    @Test(arguments: [0, -2, Double.nan, .infinity, -.infinity, 1e9, 1e-9]) func aRatioThatIsNoneLeavesThePicture(ratio: Double) {
        #expect(SquarePixels.size(width: 48, height: 24, pixelRatio: ratio) == (48, 24))
        #expect(SquarePixels.size(width: 0, height: 24, pixelRatio: ratio) == (0, 24))
    }

    /// A disc of 24 mm in 48 × 48 mm, its rows and columns `rowSpacing` and `columnSpacing` apart, in the rows of a wider buffer.
    @Test(arguments: [(1.0, 0.5), (0.5, 1.0)], [1, 3]) func aDiscIsRound(spacing: (row: Double, column: Double), samples: Int) {
        let width = Int(48 / spacing.column), height = Int(48 / spacing.row), rowBytes = width * samples + 5
        var picture = [UInt8](repeating: 77, count: rowBytes * height)
        for y in 0..<height {
            for x in 0..<width {
                let mm = (x: (Double(x) + 0.5) * spacing.column - 24, y: (Double(y) + 0.5) * spacing.row - 24)
                for sample in 0..<samples { picture[y * rowBytes + x * samples + sample] = hypot(mm.x, mm.y) <= 12 ? UInt8(200 - sample * 50) : 0 }
            }
        }
        let size = SquarePixels.size(width: width, height: height, pixelRatio: spacing.row / spacing.column)
        #expect(size == (96, 96))
        var square = [UInt8](repeating: 0, count: size.width * size.height * samples)
        #expect(SquarePixels.resample(picture, width: width, height: height, rowBytes: rowBytes, samplesPerPixel: samples, into: &square, size: size))
        func isDisc(_ x: Int, _ y: Int) -> Bool { square[(y * size.width + x) * samples] >= 100 }
        let across = (0..<96).filter { x in (0..<96).contains { isDisc(x, $0) } }.count
        let down = (0..<96).filter { y in (0..<96).contains { isDisc($0, y) } }.count
        #expect(abs(across - down) <= 1 && abs(across - 48) <= 1, "\(across) × \(down)")
        // Each sample is its own channel's.
        for sample in 0..<samples { #expect(abs(Int(square[(48 * 96 + 48) * samples + sample]) - (200 - sample * 50)) <= 1) }
    }
}
