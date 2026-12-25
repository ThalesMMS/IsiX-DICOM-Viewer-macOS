/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Accelerate
import Foundation

// The flips and rotations of a 2D viewer's data set: what they do to the
// pixels of each slice and to the slice's orientation, origin and spacing.
// The viewer reads its DCMPix and applies the answers; nothing here knows
// DCMPix or the viewer.

/// A quarter turn of a data set, clockwise, as vImageRotate90_PlanarF takes it.
public enum SeriesRotation: Sendable, Equatable {
    case clockwise90, clockwise180, clockwise270

    /// The rotation of a vImage rotation constant (kRotate90DegreesClockwise…),
    /// nil for any other.
    public init?(vImageConstant constant: Int) {
        switch constant {
        case Int(kRotate90DegreesClockwise): self = .clockwise90
        case Int(kRotate180DegreesClockwise): self = .clockwise180
        case Int(kRotate270DegreesClockwise): self = .clockwise270
        default: return nil
        }
    }

    fileprivate var constant: UInt8 {
        switch self {
        case .clockwise90: UInt8(kRotate90DegreesClockwise)
        case .clockwise180: UInt8(kRotate180DegreesClockwise)
        case .clockwise270: UInt8(kRotate270DegreesClockwise)
        }
    }

    /// The width and height trade places.
    public var swapsAxes: Bool { self != .clockwise180 }

    /// Displacement from the old origin to the new one, measured along the
    /// turned axes in pixels of the output matrix.
    public func originPixel(width: Int, height: Int) -> (x: Double, y: Double) {
        switch self {
        case .clockwise90: return (Double(-width + 1), 0)
        case .clockwise180: return (Double(1 - width), Double(1 - height))
        case .clockwise270: return (0, Double(1 - height))
        }
    }
}

public enum SeriesTransforms {

    // MARK: Orientation

    /// A vertical flip reverses the columns' direction.
    public static func verticallyFlipped(_ o: [Double]) -> [Double] {
        var result = o
        result[3] *= -1
        result[4] *= -1
        result[5] *= -1
        return result
    }

    /// A horizontal flip reverses the rows' direction.
    public static func horizontallyFlipped(_ o: [Double]) -> [Double] {
        var result = o
        result[0] *= -1
        result[1] *= -1
        result[2] *= -1
        return result
    }

    /// A quarter turn permutes and negates the actual axes, including
    /// oblique axes. A trigonometric rotation would introduce drift on undo.
    public static func rotated(_ o: [Double], by rotation: SeriesRotation) -> [Double] {
        var result = o
        for k in 0..<3 {
            switch rotation {
            case .clockwise90: (result[k], result[k + 3]) = (-o[k + 3], o[k])
            case .clockwise180: (result[k], result[k + 3]) = (-o[k], -o[k + 3])
            case .clockwise270: (result[k], result[k + 3]) = (o[k + 3], -o[k])
            }
            let a = (k + 1) % 3, b = (k + 2) % 3
            result[k + 6] = (-(o[b] * o[a + 3])).addingProduct(o[a], o[b + 3])
        }
        return result
    }

    /// The position of the pixel (x, y) of a slice of this origin,
    /// orientation and spacing: the turned slice's origin.
    public static func origin(_ origin: [Double], orientation o: [Double], spacingX: Double, spacingY: Double,
                              pixel: (x: Double, y: Double)) -> [Double] {
        // origin + y*column*spacingY + x*row*spacingX, which clang fused into
        // fma(x*row, spacingX, fma(y*column, spacingY, origin)).
        return (0..<3).map { k in
            origin[k].addingProduct(pixel.y * o[3 + k], spacingY).addingProduct(pixel.x * o[k], spacingX)
        }
    }

    public enum Operation: Sendable, Equatable {
        case flipVertically, flipHorizontally, rotate(SeriesRotation)

        public var swapsAxes: Bool {
            if case .rotate(let rotation) = self { return rotation.swapsAxes }
            return false
        }

        public func orientation(_ vectors: [Double]) -> [Double] {
            switch self {
            case .flipVertically: verticallyFlipped(vectors)
            case .flipHorizontally: horizontallyFlipped(vectors)
            case .rotate(let rotation): rotated(vectors, by: rotation)
            }
        }

        /// Uses output dimensions and pixel centres, as DICOM does.
        public func originPixel(width: Int, height: Int) -> (x: Double, y: Double) {
            switch self {
            case .flipVertically: (0, Double(1 - height))
            case .flipHorizontally: (Double(1 - width), 0)
            case .rotate(let rotation): rotation.originPixel(width: width, height: height)
            }
        }

        /// ROI coordinates start at the outer corner of the input matrix.
        /// The first sample is at (0.5, 0.5), so reflected coordinates use
        /// the full extent of the axis.
        public func mapping(width: Int, height: Int) -> CGAffineTransform {
            let w = CGFloat(width), h = CGFloat(height)
            switch self {
            case .flipVertically: return CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
            case .flipHorizontally: return CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
            case .rotate(.clockwise90): return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
            case .rotate(.clockwise180): return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
            case .rotate(.clockwise270): return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
            }
        }

        /// Validate every range and reserve one workspace before the first
        /// write. The owner keeps the slices and brush masks alive throughout.
        public func apply(to buffers: [Buffer]) -> Bool {
            let ordered = buffers.sorted { $0.address < $1.address }
            var end: UInt = 0, largest = 0
            for buffer in ordered {
                guard buffer.address >= end else { return false }
                end = buffer.address + UInt(buffer.length)
                largest = max(largest, buffer.length)
            }
            guard largest > 0, let temporary = malloc(largest) else { return false }
            defer { free(temporary) }
            for buffer in ordered {
                let width = buffer.width, height = buffer.height, bytes = buffer.stride
                let outWidth = swapsAxes ? height : width, outHeight = swapsAxes ? width : height
                var src = vImage_Buffer(data: buffer.data, height: UInt(height), width: UInt(width), rowBytes: width * bytes)
                var dst = vImage_Buffer(data: temporary, height: UInt(outHeight), width: UInt(outWidth), rowBytes: outWidth * bytes)
                let status: vImage_Error
                switch (self, bytes == 1) {
                case (.flipVertically, true): status = vImageVerticalReflect_Planar8(&src, &dst, 0)
                case (.flipVertically, false): status = vImageVerticalReflect_PlanarF(&src, &dst, 0)
                case (.flipHorizontally, true): status = vImageHorizontalReflect_Planar8(&src, &dst, 0)
                case (.flipHorizontally, false): status = vImageHorizontalReflect_PlanarF(&src, &dst, 0)
                case (.rotate(let turn), true): status = vImageRotate90_Planar8(&src, &dst, turn.constant, 0, 0)
                case (.rotate(let turn), false): status = vImageRotate90_PlanarF(&src, &dst, turn.constant, 0, 0)
                }
                if status != kvImageNoError {
                    // Finish even if Accelerate cannot get internal workspace.
                    // The input of this slice is still intact.
                    let transform = mapping(width: width, height: height)
                    for y in 0..<height {
                        for x in 0..<width {
                            let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(transform)
                            memcpy(temporary + (Int(p.y) * outWidth + Int(p.x)) * bytes, buffer.data + (y * width + x) * bytes, bytes)
                        }
                    }
                }
                memcpy(buffer.data, temporary, buffer.length)
            }
            return true
        }
    }

    /// One borrowed matrix, with no assumption about the layout of its neighbours.
    public struct Buffer {
        fileprivate let data: UnsafeMutableRawPointer
        fileprivate let width: Int, height: Int, stride: Int
        fileprivate var address: UInt { UInt(bitPattern: data) }
        public var length: Int { width * height * stride }

        private init?(data: UnsafeMutableRawPointer, width: Int, height: Int, stride: Int) {
            guard width > 0, height > 0, width <= Int.max / stride / height else { return nil }
            self.data = data
            self.width = width
            self.height = height
            self.stride = stride
            guard address <= UInt.max - UInt(length) else { return nil }
        }

        public init?(pixels: UnsafeMutablePointer<Float>, width: Int, height: Int, volume: UnsafeRawBufferPointer) {
            self.init(data: pixels, width: width, height: height, stride: MemoryLayout<Float>.stride)
            let base = UInt(bitPattern: volume.baseAddress)
            guard address >= base, volume.count >= length, address - base <= UInt(volume.count - length) else { return nil }
        }

        public init?(mask: UnsafeMutablePointer<UInt8>, width: Int, height: Int) {
            self.init(data: mask, width: width, height: height, stride: 1)
        }
    }
}
