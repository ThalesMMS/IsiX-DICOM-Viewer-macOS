/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, �version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. �See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. �If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: � OsiriX
 �Copyright (c) OsiriX Team
 �All rights reserved.
 �Distributed under GNU - LGPL
 �
 �See http://www.osirix-viewer.com/copyright.html for details.
 � � This software is distributed WITHOUT ANY WARRANTY; without even
 � � the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 � � PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Accelerate
import Foundation

/// The thick slab of a series (-[DCMPix computeThickSlab], -computeThickSlabRGB,
/// -getPixelValueX:Y:): the images of the slab (ThickSlabSpan), the first of
/// them folded with those after it by mean, maximum or minimum, element by
/// element.
public enum ThickSlabReduction {
    /// The modes of a slab, as DCMPix numbers them.
    public static let mean = 1, maximum = 2, minimum = 3

    /// A click on a projected pixel belongs to the plane that supplied its
    /// value. Equal extrema keep the first plane in the display direction.
    /// A mean or a composite has no single source voxel.
    public static func sourceVoxel(in ordered: [Int], mode: Int, sample: (Int) -> Float?) -> (slice: Int, value: Float)? {
        guard ordered.count == 1 || mode == maximum || mode == minimum,
              let first = ordered.first, let initial = sample(first), initial.isFinite else { return nil }
        var result = (slice: first, value: initial)
        for index in ordered.dropFirst() {
            guard let value = sample(index), value.isFinite else { return nil }
            if mode == maximum ? value > result.value : value < result.value { result = (index, value) }
        }
        return result
    }

    /// Folds `slices`, in order, into `result` (which holds the first image of
    /// the slab, `count` floats): added for the mean, kept the larger for the maximum,
    /// the smaller otherwise. The pixels are shared out among `workers`, each
    /// a contiguous run of them. The result of the mean is the sum; the count
    /// to divide it by is `slices.count + 1`.
    public static func fold(into result: UnsafeMutablePointer<Float>, count: Int, slices: [UnsafePointer<Float>], mode: Int,
                            workers: Int) {
        guard !slices.isEmpty, count > 0 else { return }
        let threads = max(workers, 1)
        let shared = Shared(result: result, slices: slices)
        DispatchQueue.concurrentPerform(iterations: threads) { position in
            let from = (position * count) / threads, to = ((position + 1) * count) / threads
            let size = vDSP_Length(to - from)
            guard size > 0 else { return }
            let output = shared.result + from
            for slice in shared.slices {
                let next = slice + from
                switch mode {
                case maximum: vDSP_vmax(output, 1, next, 1, output, 1, size)
                case mean: vDSP_vadd(output, 1, next, 1, output, 1, size)
                default: vDSP_vmin(output, 1, next, 1, output, 1, size)
                }
            }
        }
    }

    /// The sum of a mean slab of `slabCount` images divided by it.
    public static func divide(_ result: UnsafeMutablePointer<Float>, count: Int, by slabCount: Float) {
        guard slabCount > 1 else { return }
        var inverse = 1.0 / slabCount
        vDSP_vsmul(result, 1, &inverse, result, 1, vDSP_Length(count))
    }

    /// The slab of `current`, its first image (`count` floats), and `slices`, as a new buffer:
    /// what -[DCMPix computeThickSlab] makes of them, by `fold` and, for the
    /// mean, `divide`. The slices are read where they are: nothing but the
    /// result is allocated, whatever the thickness of the slab.
    public static func slab(of current: UnsafePointer<Float>, count: Int, slices: [UnsafePointer<Float>], mode: Int,
                            workers: Int) -> NSData {
        let bytes = count * MemoryLayout<Float>.size
        let reduced = NSMutableData(bytes: current, length: bytes)
        let result = reduced.mutableBytes.assumingMemoryBound(to: Float.self)
        fold(into: result, count: count, slices: slices, mode: mode, workers: workers)
        if mode == mean { divide(result, count: count, by: Float(slices.count + 1)) }
        return reduced
    }

    /// Each byte of `r` the larger (`keepLarger`) or the smaller of the bytes
    /// of `a` and `b`: `pixels` pixels of four bytes. `r` may be `a`.
    public static func foldBytes(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer, into r: UnsafeMutableRawPointer, pixels: Int,
                                 keepLarger: Bool) {
        let bytes = pixels * 4
        let vectors = bytes / 16
        for v in 0..<max(vectors, 0) {
            let x = a.loadUnaligned(fromByteOffset: v * 16, as: SIMD16<UInt8>.self)
            let y = b.loadUnaligned(fromByteOffset: v * 16, as: SIMD16<UInt8>.self)
            r.storeBytes(of: keepLarger ? pointwiseMax(x, y) : pointwiseMin(x, y), toByteOffset: v * 16, as: SIMD16<UInt8>.self)
        }
        let ta = a.assumingMemoryBound(to: UInt8.self), tb = b.assumingMemoryBound(to: UInt8.self)
        let tr = r.assumingMemoryBound(to: UInt8.self)
        var i = vectors * 16
        while i < bytes {
            tr[i] = keepLarger ? (ta[i] > tb[i] ? ta[i] : tb[i]) : (ta[i] < tb[i] ? ta[i] : tb[i])
            i += 1
        }
    }

    /// Borrowed pixels of the available planes, in display order. Resolve the
    /// planes once for a whole profile, even when it crosses thousands of pixels.
    public struct Samples {
        private let first: UnsafePointer<Float>
        private let rest: ArraySlice<UnsafePointer<Float>>
        private let mode: Int

        public init(first: UnsafePointer<Float>, rest: ArraySlice<UnsafePointer<Float>>, mode: Int) {
            self.first = first
            self.rest = rest
            self.mode = mode
        }

        /// Reduce ARGB bytes independently, including alpha. A stack has at
        /// most Int16.max planes. Round the exact sum once, with ties up.
        private func argb(at index: Int) -> SIMD4<UInt8> {
            func pixel(_ plane: UnsafePointer<Float>) -> SIMD4<UInt8> {
                UnsafeRawPointer(plane + index).loadUnaligned(as: SIMD4<UInt8>.self)
            }
            var result = pixel(first)
            guard !rest.isEmpty else { return result }
            switch mode {
            case mean:
                var sum = SIMD4<UInt32>(truncatingIfNeeded: result)
                for plane in rest { sum &+= SIMD4<UInt32>(truncatingIfNeeded: pixel(plane)) }
                let count = UInt32(rest.count + 1)
                return SIMD4<UInt8>(truncatingIfNeeded: (sum &+ (count / 2)) / count)
            case maximum:
                for plane in rest { result = pointwiseMax(result, pixel(plane)) }
            case minimum:
                for plane in rest { result = pointwiseMin(result, pixel(plane)) }
            default: break
            }
            return result
        }

        public func rgb(at index: Int) -> (red: Int, green: Int, blue: Int) {
            let pixel = argb(at: index)
            return (Int(pixel[1]), Int(pixel[2]), Int(pixel[3]))
        }

        /// Use the vectorized whole-plane fold for extrema. For the mean,
        /// accumulate one pixel at a time without a second image-sized buffer.
        public func renderColour(into output: UnsafeMutableRawPointer, pixels: Int) {
            if rest.isEmpty || !(mean...minimum).contains(mode) {
                memcpy(output, first, pixels * 4)
            } else if mode == mean {
                for i in 0..<pixels {
                    output.storeBytes(of: argb(at: i), toByteOffset: i * 4, as: SIMD4<UInt8>.self)
                }
            } else {
                var reduced = UnsafeRawPointer(first)
                for plane in rest {
                    foldBytes(reduced, plane, into: output, pixels: pixels, keepLarger: mode == maximum)
                    reduced = UnsafeRawPointer(output)
                }
            }
        }

        public func value(at index: Int, isRGB: Bool) -> Float {
            if isRGB {
                let pixel = rgb(at: index)
                return Float(pixel.red + pixel.green + pixel.blue) / 3
            }
            var value = first[index]
            for next in rest {
                let v = next[index]
                switch mode {
                case mean: value += v
                case maximum: if v > value { value = v }
                case minimum: if v < value { value = v }
                default: break
                }
            }
            if mode == mean { value /= Float(rest.count + 1) }
            return value
        }
    }

    /// A colour measurement averages the projected channels, excluding alpha.
    public static func value(at index: Int, current: UnsafePointer<Float>, neighbours: [UnsafePointer<Float>]?, mode: Int,
                             isRGB: Bool) -> Float {
        Samples(first: current, rest: neighbours?[...] ?? [], mode: mode).value(at: index, isRGB: isRGB)
    }

    private struct Shared: @unchecked Sendable {
        let result: UnsafeMutablePointer<Float>
        let slices: [UnsafePointer<Float>]
    }
}
