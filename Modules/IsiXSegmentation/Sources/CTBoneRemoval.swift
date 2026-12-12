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

/// The connected threshold and contour margins used for CT bone removal.
/// Only the connected component comes from the volume filter. Its margins
/// are computed in the image plane, never across adjacent slices.
public enum CTBoneRemoval {
    public static let center: Float = 1125
    public static let interval: Float = 1750
    public static let threshold = (center - interval / 2)...(center + interval / 2)
    public static let dilation = 10
    public static let erosion = 6
    public static let air: Float = -1000

    private static let outer = MorphologyKernel.dilation(side: 2 * dilation + 1)
    private static let inner = MorphologyKernel.erosion(side: 2 * erosion + 1)

    /// The pixels to replace and their original values, as contiguous runs.
    /// Neither undo nor redo keeps a copy of the whole CT.
    public struct Slice: Sendable {
        public let index: Int
        private let count: Int
        private var runs: [Range<Int>] = []
        private var original: [Float] = []

        fileprivate init(index: Int, width: Int, height: Int, pixels: UnsafeBufferPointer<Float>,
                         padded: UnsafeBufferPointer<UInt8>, stride: Int) {
            self.index = index
            count = width * height
            guard let mask = padded.baseAddress else { return }
            for y in 0..<height {
                let row = mask + (y + dilation) * stride + dilation
                var x = 0
                while x < width, let start = memchr(row + x, 255, width - x) {
                    let left = row.distance(to: start.assumingMemoryBound(to: UInt8.self))
                    x = memchr(start, 0, width - left).map { row.distance(to: $0.assumingMemoryBound(to: UInt8.self)) } ?? width
                    let run = (y * width + left)..<(y * width + x)
                    runs.append(run)
                    original.append(contentsOf: pixels[run])
                }
            }
        }

        /// Validate every affected slice before writing any. A different
        /// edit or a reload must never be overwritten by a stale undo.
        public func matches(_ pixels: UnsafeBufferPointer<Float>, removed: Bool) -> Bool {
            guard pixels.count == count, let base = pixels.baseAddress else { return false }
            return original.withUnsafeBufferPointer { values in
                guard let source = values.baseAddress else { return false }
                var offset = 0
                for run in runs {
                    if removed {
                        if !pixels[run].allSatisfy({ $0 == air }) { return false }
                    } else if memcmp(base + run.lowerBound, source + offset, run.count * MemoryLayout<Float>.stride) != 0 {
                        return false
                    }
                    offset += run.count
                }
                return true
            }
        }

        public func write(to pixels: UnsafeMutableBufferPointer<Float>, removing: Bool) {
            guard pixels.count == count, let base = pixels.baseAddress else { return }
            original.withUnsafeBufferPointer { values in
                guard let source = values.baseAddress else { return }
                var offset = 0
                for run in runs {
                    let start = base + run.lowerBound
                    if removing {
                        start.update(repeating: air, count: run.count)
                    } else {
                        start.update(from: source + offset, count: run.count)
                    }
                    offset += run.count
                }
            }
        }
    }

    /// Each occupied plane is padded to let the dilation extend past the
    /// image edge before erosion. Empty planes require no work or undo data.
    public static func slice(index: Int, width: Int, height: Int, pixels: UnsafeBufferPointer<Float>,
                             connected: UnsafeBufferPointer<UInt8>) throws -> Slice? {
        guard width > 0, height > 0, width <= 65535, height <= 65535, index >= 0,
              pixels.count == width * height, connected.count == pixels.count,
              let base = connected.baseAddress else { throw Failure.invalidPlane }
        guard memchr(base, 255, connected.count) != nil else { return nil }
        let stride = width + 2 * dilation, rows = height + 2 * dilation
        var mask = [UInt8](repeating: 0, count: stride * rows)
        var scratch = [UInt8](repeating: 0, count: mask.count)
        try mask.withUnsafeMutableBytes { data in
            guard let bytes = data.baseAddress else { throw Failure.invalidPlane }
            for y in 0..<height {
                memcpy(bytes + (y + dilation) * stride + dilation, base + y * width, width)
            }
            var source = vImage_Buffer(data: bytes, height: vImagePixelCount(rows), width: vImagePixelCount(stride), rowBytes: stride)
            try scratch.withUnsafeMutableBytes { temp in
                var target = vImage_Buffer(data: temp.baseAddress, height: source.height, width: source.width, rowBytes: stride)
                let a = vImagePixelCount(2 * dilation + 1), b = vImagePixelCount(2 * erosion + 1)
                guard vImageDilate_Planar8(&source, &target, 0, 0, outer, a, a, 0) == kvImageNoError,
                      vImageErode_Planar8(&target, &source, 0, 0, inner, b, b, 0) == kvImageNoError
                else { throw Failure.filter }
            }
        }
        return mask.withUnsafeBufferPointer {
            Slice(index: index, width: width, height: height, pixels: pixels, padded: $0, stride: stride)
        }
    }

    public enum Failure: Error { case invalidPlane, filter }
}
