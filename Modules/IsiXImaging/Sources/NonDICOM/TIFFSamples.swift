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

/// Layout of a native-endian libtiff raster, before its orientation is applied.
/// Each displayed row starts at `first + y * down` and walks by `across` pixels.
public struct TIFFSamples {
    public let width: Int
    public let height: Int
    public let byteCount: Int
    public let planes: Int
    private let count: Int
    private let first: Int, across: Int, down: Int
    private let bits: UInt16, format: UInt16
    private let samples: Int

    public init?(columns: UInt32, rows: UInt32, orientation: UInt16, bits: UInt16,
                 sampleFormat: UInt16, samples: UInt16, planar: UInt16, photometric: UInt16) {
        let w = Int(columns), h = Int(rows)
        guard w > 0, h > 0, w <= Int32.max, h <= Int32.max, planar == 1 || planar == 2 else { return nil }
        let integer = sampleFormat == 1 || sampleFormat == 2
        switch samples {
        case 1:
            guard (integer && (bits == 8 || bits == 16 || bits == 32))
                    || (sampleFormat == 3 && bits == 32) else { return nil }
        case 3, 4:
            guard photometric == 2, sampleFormat == 1, bits == 8 || bits == 16 else { return nil }
        default:
            return nil
        }
        let bytes = Int(samples) * Int(bits / 8)
        count = w * h
        guard count <= (Int.max - 100) / max(4, bytes) else { return nil }
        byteCount = count * bytes
        planes = planar == 2 ? Int(samples) : 1
        self.samples = Int(samples)
        self.bits = bits
        format = sampleFormat
        width = orientation >= 5 ? h : w
        height = orientation >= 5 ? w : h
        switch orientation {
        case 1: (first, across, down) = (0, 1, w)
        case 2: (first, across, down) = (w - 1, -1, w)
        case 3: (first, across, down) = (count - 1, -1, -w)
        case 4: (first, across, down) = (count - w, 1, -w)
        case 5: (first, across, down) = (0, w, 1)
        case 6: (first, across, down) = (count - w, -w, 1)
        case 7: (first, across, down) = (count - 1, -w, -1)
        case 8: (first, across, down) = (w - 1, w, -1)
        default: return nil
        }
    }

    /// Convert a complete page into the visible rectangle of the volume. The
    /// source stride belongs to the uncropped page. A grey page keeps the
    /// file's values, so the pages of a stack measure on one scale; a floating
    /// point sample that is no number, or infinite, is 0, and the window
    /// computed from the pixels stays finite.
    /// Returns true for ARGB, false for scalar floats.
    public func convert(_ raster: UnsafeRawPointer, into output: UnsafeMutableRawPointer,
                        width: Int, height: Int) -> Bool {
        precondition(width > 0 && width <= self.width && height > 0 && height <= self.height)
        if samples > 1 {
            let argb = output.assumingMemoryBound(to: UInt8.self)
            let colour = bits == 8
                ? rgb(raster.assumingMemoryBound(to: UInt8.self), into: argb, width: width, height: height)
                : rgb(raster.assumingMemoryBound(to: UInt16.self), into: argb, width: width, height: height)
            if !colour {
                for i in 0..<(width * height) {
                    output.storeBytes(of: Float(argb[4 * i + 1]), toByteOffset: 4 * i, as: Float.self)
                }
            }
            return colour
        }

        let destination = output.assumingMemoryBound(to: Float.self)
        let length = vDSP_Length(width)
        for y in 0..<height {
            let row = raster + (first + y * down) * Int(bits / 8)
            let out = destination + y * width
            switch (bits, format) {
            case (32, 3):
                let samples = row.assumingMemoryBound(to: Float.self)
                for x in 0..<width {
                    let value = samples[x * across]
                    out[x] = value.isFinite ? value : 0
                }
            case (8, 1): vDSP_vfltu8(row.assumingMemoryBound(to: UInt8.self), across, out, 1, length)
            case (8, 2): vDSP_vflt8(row.assumingMemoryBound(to: Int8.self), across, out, 1, length)
            case (16, 1): vDSP_vfltu16(row.assumingMemoryBound(to: UInt16.self), across, out, 1, length)
            case (16, 2): vDSP_vflt16(row.assumingMemoryBound(to: Int16.self), across, out, 1, length)
            case (32, 1): vDSP_vfltu32(row.assumingMemoryBound(to: UInt32.self), across, out, 1, length)
            default: vDSP_vflt32(row.assumingMemoryBound(to: Int32.self), across, out, 1, length)
            }
        }
        return false
    }

    /// Read the stored RGB channels in either layout. A fourth sample is read
    /// and validated with the page but does not replace any colour channel.
    /// DCMPix fills its own alpha byte with the mean of the three channels.
    private func rgb<T: FixedWidthInteger & UnsignedInteger>(_ source: UnsafePointer<T>,
                         into argb: UnsafeMutablePointer<UInt8>, width: Int, height: Int) -> Bool {
        let pixel = planes == 1 ? samples : 1
        let channel = planes == 1 ? 1 : count
        let shift = T.bitWidth - 8
        var colour = false
        for y in 0..<height {
            var i = (first + y * down) * pixel
            for x in 0..<width {
                let r = source[i], g = source[i + channel], b = source[i + 2 * channel]
                if r != g || r != b { colour = true }
                let j = (y * width + x) * 4
                argb[j] = 0
                argb[j + 1] = UInt8(truncatingIfNeeded: r >> shift)
                argb[j + 2] = UInt8(truncatingIfNeeded: g >> shift)
                argb[j + 3] = UInt8(truncatingIfNeeded: b >> shift)
                i += across * pixel
            }
        }
        return colour
    }
}
