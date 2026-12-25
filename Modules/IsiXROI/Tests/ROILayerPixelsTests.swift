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
@testable import IsiXROI

/// The pixels a layer ROI draws from the samples of a bitmap, laid out as a
/// bitmap of AppKit keeps those of each kind of picture file. The files
/// themselves are read in tests/test-roi-layer-pictures.py.
@Suite struct ROILayerPixelsTests {
    private static let width = 37, height = 11

    /// The samples of a pixel, of 8 bits: they differ from pixel to pixel and
    /// from one another. The alpha is of four values, clear and opaque included.
    private func pixel(_ x: Int, _ y: Int, samples: Int) -> [UInt8] {
        (0..<samples).map { sample in
            let isAlpha = (samples == 2 || samples == 4) && sample == samples - 1
            return isAlpha ? [255, 128, 0, 64][(x + y) % 4] : UInt8((x * 5 + y * 11 + sample * 70) % 256)
        }
    }

    /// The picture as a bitmap keeps it: `bitsPerPixel` from pixel to pixel and
    /// `padding` bytes after each row, those of no sample set to 0xEE. Samples
    /// of 16 bits are in the order of the Mac, with two different bytes.
    private func bitmap(samples: Int, bits: Int, bitsPerPixel: Int, padding: Int) -> (bytes: [UInt8], bytesPerRow: Int) {
        let step = bitsPerPixel / 8, bytesPerRow = Self.width * step + padding
        var bytes = [UInt8](repeating: 0xEE, count: bytesPerRow * Self.height)
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let start = y * bytesPerRow + x * step
                for (index, value) in pixel(x, y, samples: samples).enumerated() {
                    if bits == 16 {
                        let wide = UInt16(min(Int(value) * 257 + 90, 65535))
                        withUnsafeBytes(of: wide) { bytes[start + index * 2] = $0[0]; bytes[start + index * 2 + 1] = $0[1] }
                    } else {
                        bytes[start + index] = value
                    }
                }
            }
        }
        return (bytes, bytesPerRow)
    }

    @Test(arguments: [(3, 8, 32), (3, 8, 24), (3, 16, 48), (3, 16, 64), (2, 8, 16), (2, 16, 32), (4, 8, 32), (4, 16, 64), (1, 8, 8), (1, 16, 16)]
        as [(samples: Int, bits: Int, bitsPerPixel: Int)], [0, 6])
    func layerHasTheColoursOfThePicture(kind: (samples: Int, bits: Int, bitsPerPixel: Int), padding: Int) throws {
        let (bytes, bytesPerRow) = bitmap(samples: kind.samples, bits: kind.bits, bitsPerPixel: kind.bitsPerPixel, padding: padding)
        for (opacity, constant) in [(1, true), (0.5, true), (0.5, false)] as [(Float, Bool)] {
            let argb = try #require(ROILayerPixels.argb(
                from: bytes, width: Self.width, height: Self.height, bytesPerRow: bytesPerRow, bitsPerPixel: kind.bitsPerPixel,
                samplesPerPixel: kind.samples, bitsPerSample: kind.bits, opacity: opacity, constantOpacity: constant))
            defer { free(argb) }
            var expected: [UInt8] = []
            for y in 0..<Self.height {
                for x in 0..<Self.width {
                    let of = pixel(x, y, samples: kind.samples)
                    let rgb = kind.samples < 3 ? [of[0], of[0], of[0]] : Array(of[0..<3])
                    let alpha = kind.samples == 2 || kind.samples == 4 ? of[kind.samples - 1] : 255
                    // Without a constant opacity, the mean of the colour makes the alpha.
                    expected.append(constant ? alpha : UInt8(Float(rgb.reduce(0) { $0 + Int($1) } / 3) * opacity))
                    expected += rgb
                }
            }
            #expect(Array(UnsafeBufferPointer(start: argb, count: Self.width * 4 * Self.height)) == expected)
        }
    }

    @Test func layoutsOfTheSamples() {
        func argb(_ samples: [UInt8], width: Int, height: Int = 1, row: Int, bitsPerPixel: Int, samples count: Int, bits: Int = 8, bigEndian: Bool = false) -> [UInt8]? {
            guard let bytes = ROILayerPixels.argb(from: samples, width: width, height: height, bytesPerRow: row, bitsPerPixel: bitsPerPixel, samplesPerPixel: count,
                                                  bitsPerSample: bits, bigEndian: bigEndian, opacity: 1, constantOpacity: true) else { return nil }
            defer { free(bytes) }
            return Array(UnsafeBufferPointer(start: bytes, count: width * height * 4))
        }
        let colours: [UInt8] = [255, 1, 2, 3, 255, 4, 5, 6]
        // Opaque RGB in three bytes, as a palette gives it, and in four; rows with padding.
        #expect(argb([1, 2, 3, 4, 5, 6], width: 2, row: 6, bitsPerPixel: 24, samples: 3) == colours)
        #expect(argb([1, 2, 3, 0, 4, 5, 6, 0], width: 2, row: 8, bitsPerPixel: 32, samples: 3) == colours)
        #expect(argb([1, 2, 3, 9, 4, 5, 6, 9], width: 1, height: 2, row: 4, bitsPerPixel: 24, samples: 3) == colours)
        // 16 bits: the nearest of 8, in the order of the bytes told.
        #expect(argb([0x01, 0xFF, 0x80, 0x00], width: 2, row: 4, bitsPerPixel: 16, samples: 1, bits: 16, bigEndian: true) == [255, 2, 2, 2, 255, 128, 128, 128])
        #expect(argb([0xFF, 0x01, 0x00, 0x80], width: 2, row: 4, bitsPerPixel: 16, samples: 1, bits: 16) == [255, 2, 2, 2, 255, 128, 128, 128])
        // A depth that is not read, and rows shorter than the pixels, give nothing.
        #expect(argb([UInt8](repeating: 0, count: 16), width: 1, row: 16, bitsPerPixel: 96, samples: 3, bits: 32) == nil)
        #expect(argb([1, 2, 3, 4], width: 2, row: 4, bitsPerPixel: 24, samples: 3) == nil)
    }
}
