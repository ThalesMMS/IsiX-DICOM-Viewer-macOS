//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.


import Testing
@testable import IsiXSegmentation

@Suite struct CTBoneRemovalTests {
    private let width = 53, height = 37

    private func slice(_ pixels: [Float], _ mask: [UInt8]) throws -> CTBoneRemoval.Slice? {
        try pixels.withUnsafeBufferPointer { pixels in
            try mask.withUnsafeBufferPointer {
                try CTBoneRemoval.slice(index: 4, width: width, height: height, pixels: pixels, connected: $0)
            }
        }
    }

    @Test func marginIsLocalAndUndoIsExact() throws {
        let center = (height / 2) * width + width / 2
        var original = (0..<(height * width)).map { Float($0 % 80) + 0.125 }
        original[center] = 1100
        original[center + 15] = 1100
        var mask = [UInt8](repeating: 0, count: original.count)
        mask[center] = 255
        let plane = try #require(try slice(original, mask))
        #expect(plane.index == 4)
        var pixels = original
        #expect(pixels.withUnsafeBufferPointer { plane.matches($0, removed: false) })
        pixels.withUnsafeMutableBufferPointer { plane.write(to: $0, removing: true) }
        #expect(pixels[center] == -1000)
        #expect(pixels[center + 3] == -1000)
        #expect(pixels[center + 5] == original[center + 5])
        #expect(pixels[center + 15] == original[center + 15])
        #expect(pixels.withUnsafeBufferPointer { plane.matches($0, removed: true) })
        pixels[center] = 300
        #expect(!pixels.withUnsafeBufferPointer { plane.matches($0, removed: true) })
        pixels[center] = -1000
        pixels.withUnsafeMutableBufferPointer { plane.write(to: $0, removing: false) }
        #expect(pixels == original)
        pixels[center] = 900
        #expect(!pixels.withUnsafeBufferPointer { plane.matches($0, removed: false) })
    }

    @Test func seedAtEdgeNeverWrapsAroundRows() throws {
        var pixels = [Float](repeating: 15, count: width * height)
        var mask = [UInt8](repeating: 0, count: pixels.count)
        mask[0] = 255
        mask[mask.count - 1] = 255
        let plane = try #require(try slice(pixels, mask))
        pixels.withUnsafeMutableBufferPointer { plane.write(to: $0, removing: true) }
        #expect(pixels.first == -1000 && pixels.last == -1000)
        #expect(pixels[width - 1] == 15 && pixels[width * (height - 1)] == 15)
    }

    @Test func noEditOnEmptyOrInvalidPlane() throws {
        let pixels = [Float](repeating: 300, count: width * height)
        #expect(try slice(pixels, [UInt8](repeating: 0, count: pixels.count)) == nil)
        #expect(throws: CTBoneRemoval.Failure.invalidPlane) { try slice(pixels, [255]) }
        #expect(CTBoneRemoval.threshold == 250...2000)
    }
}
