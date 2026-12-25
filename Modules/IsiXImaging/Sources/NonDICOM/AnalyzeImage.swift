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

import Foundation

/// The header of an Analyze 7.5 image (a `.hdr` of 348 bytes beside its `.img`)
/// as DCMPix reads it: in the file's byte order, which is the other one when
/// `dim[0]` is not 0...15.
public struct AnalyzeHeader {
    public let swapsBytes: Bool
    public let width: Int
    public let height: Int
    public let pixelSpacingX: Float
    public let pixelSpacingY: Float
    public let sliceThickness: Float
    public let datatype: Int16

    /// Nil unless `data` is 348 bytes long.
    public init?(_ data: Data) {
        guard data.count == 348 else { return nil }
        let file = NonDICOMFileBytes(data)
        let short = { (offset: Int) in Int16(bitPattern: file.uint16(at: offset)) }
        let float = { (offset: Int) in Float(bitPattern: file.uint32(at: offset)) }
        let swaps = short(40) < 0 || short(40) > 15
        swapsBytes = swaps
        // The C kept a short as it was, and a swapped one as Endian16_Swap answers it: unsigned.
        let dimension = { (offset: Int) in swaps ? Int(UInt16(bitPattern: short(offset)).byteSwapped) : Int(short(offset)) }
        height = dimension(44)
        width = dimension(42)
        let spacing = { (offset: Int) in swaps ? Float(bitPattern: float(offset).bitPattern.byteSwapped) : float(offset) }
        pixelSpacingX = spacing(80)
        pixelSpacingY = spacing(84)
        sliceThickness = spacing(88)
        datatype = swaps ? Int16(bitPattern: UInt16(bitPattern: short(70)).byteSwapped) : short(70)
    }
}

/// A frame of an Analyze image.
public enum AnalyzeImage {
    public struct Frame {
        /// The pixels, `width` x `height` floats; nil when the frame is not read.
        public var pixels: [Float]?
        /// What the reading has to say, in order.
        public var messages: [String] = []
    }

    /// Frame `frame` of the `.img` at `path`, of which only that frame is read:
    /// the whole file, for each frame of a long series, is the file over and over.
    public static func frame(_ frame: Int, ofFileAt path: String, header: AnalyzeHeader, name: String) -> Frame {
        let length = Swift.max(header.width * header.height, 0) * bytesPerVoxel(header.datatype)
        var data: Data?
        if length > 0, frame >= 0, let file = FileHandle(forReadingAtPath: path) {
            defer { try? file.close() }
            if (try? file.seek(toOffset: UInt64(frame) * UInt64(length))) != nil {
                data = try? file.read(upToCount: length)
            }
        }
        return self.frame(frame, of: data, startingAt: frame, header: header, name: name)
    }

    /// Of the datatypes read: unsigned bytes (2), signed 16-bit (4) and 32-bit (8)
    /// integers, floats (16) and doubles (64); zero for the others.
    private static func bytesPerVoxel(_ datatype: Int16) -> Int {
        switch datatype {
        case 2: return 1
        case 4: return 2
        case 8, 16: return 4
        case 64: return 8
        default: return 0
        }
    }

    /// Frame `number` of `image` (the `.img` from frame `first` on, nil when it could not be read), named `name` in the messages.
    /// The voxels are the values of the file as floats, those that are not finite included.
    /// A frame the file does not hold, or of a datatype that is not read, has no pixels.
    public static func frame(_ number: Int, of image: Data?, startingAt first: Int = 0, header: AnalyzeHeader, name: String) -> Frame {
        var result = Frame()
        let bytesPerVoxel = bytesPerVoxel(header.datatype)
        guard bytesPerVoxel != 0 else {
            result.messages.append("---- Analyze: \(name) holds datatype \(header.datatype), which is not shown")
            return result
        }
        let count = header.width * header.height
        let data = image ?? Data()
        let frame = number - first
        if UInt(bitPattern: data.count) < UInt(bitPattern: (frame + 1) * count * bytesPerVoxel) {
            result.messages.append(String(format: "---- Analyze: %@ is shorter than frame %ld needs", name, number))
            return result
        }
        var pixels = [Float](repeating: 0, count: Swift.max(count, 0))
        if !pixels.isEmpty {
            let length = pixels.count * bytesPerVoxel
            let voxels = UnsafeMutableRawBufferPointer.allocate(byteCount: length, alignment: 8)
            defer { voxels.deallocate() }
            NonDICOMFileBytes(data).read(voxels.baseAddress!, at: frame * length, count: length)
            if header.swapsBytes {
                switch bytesPerVoxel {
                case 2: swapBytes(voxels.bindMemory(to: UInt16.self))
                case 4: swapBytes(voxels.bindMemory(to: UInt32.self))
                case 8: swapBytes(voxels.bindMemory(to: UInt64.self))
                default: break
                }
            }
            NIfTIImage.floats(voxels.baseAddress!, datatype: header.datatype, count: pixels.count, into: &pixels)
        }
        result.pixels = pixels
        return result
    }

    private static func swapBytes(_ values: UnsafeMutableBufferPointer<some FixedWidthInteger>) {
        for i in values.indices { values[i] = values[i].byteSwapped }
    }
}
