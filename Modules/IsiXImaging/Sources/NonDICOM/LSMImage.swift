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

/// A Zeiss LSM file: a little-endian TIFF whose directories alternate images
/// and thumbnails, read directly as DCMPix did. The strips of a compressed one
/// are decoded by libtiff (`CompressedPage`).
public enum LSMImage {
    /// One 12-byte entry of a directory: its tag and the 32-bit count and value.
    struct Entry {
        let tag: Int32
        let count: Int32
        let value: Int32
        let firstByte: Int32

        init(_ bytes: [UInt8]) {
            tag = (Int32(bytes[1]) << 8) | Int32(bytes[0])
            count = (Int32(bytes[7]) << 24) | (Int32(bytes[6]) << 16) | (Int32(bytes[5]) << 8) | Int32(bytes[4])
            value = (Int32(bytes[11]) << 24) | (Int32(bytes[10]) << 16) | (Int32(bytes[9]) << 8) | Int32(bytes[8])
            firstByte = Int32(bytes[8])
        }
    }

    /// Where the image of a frame and channel is, and what the first directory says.
    public struct Layout {
        /// Directories before the frame's (its index, for libtiff).
        public var directory = 0
        /// The file offset of the frame's pixels for the channel.
        public var imageOffset = 0
        /// The first directory's: width and height (in tag order), compression and CZ_LSMINFO offset.
        public var width: Int32?
        public var height: Int32?
        public var compression: Int32 = 0
        /// Whether the first directory has a compression tag (its value was logged).
        public var compressionTagged = false
        /// Whether the strips have to be decoded: neither untagged nor 1, "none".
        public var isCompressed: Bool { compression != 0 && compression != 1 }
        public var lsmInfo: Int32 = 0
        /// Why the file is not read further, if it is not.
        public var refusal: String?
    }

    /// The layout of frame `frame`, channel `channel`.
    public static func layout(_ file: NonDICOMFileBytes, frame: Int, channel: Int) -> Layout {
        var layout = Layout()
        var entry = [UInt8](repeating: 0, count: 12)
        /// Entry `k` of `directory`, the bytes of a directory after its count.
        func readEntry(_ k: Int, of directory: NonDICOMFileBytes) -> Entry {
            entry.withUnsafeMutableBytes { _ = directory.read($0.baseAddress!, at: 12 * k, count: 12) }
            return Entry(entry)
        }

        // The directories, until the frame's: thumbnails (subfile type not 0) are not counted.
        // A file cut short still tells the frames of the whole one, and its last
        // directory may point past the end: a frame that is not there is refused.
        var position: Int32 = 8
        var directories: Set<Int32> = []
        var channels: Int32 = 0, stripOffsets: Int32 = 0
        var goodFrames = 0
        var visited = 0
        var found = false
        var lastByte: UInt8 = 0
        while position != 0 {
            guard directories.insert(position).inserted else {
                layout.refusal = "LoadLSM: the directories of the file go round in a circle before frame \(frame)"
                return layout
            }
            // The whole table of entries has to be there. Past the end the count reads as none.
            let entries = Int(file.uint16(at: Int(position)))
            let directory = file.section(at: Int(position) + 2, count: 12 * entries + 4)
            guard entries > 0, directory.read(&lastByte, at: 12 * entries - 1, count: 1) == 1 else {
                layout.refusal = "LoadLSM: the file ends before the directory of frame \(frame)"
                return layout
            }
            var subfileType: Int32 = -1
            for k in 0..<entries {
                let e = readEntry(k, of: directory)
                switch e.tag {
                case 254: subfileType = e.value
                case 273:
                    channels = e.count
                    stripOffsets = e.value
                default: break
                }
            }
            if subfileType == 0 {
                if goodFrames == frame {
                    if channels == 1 {
                        layout.imageOffset = Int(stripOffsets)
                    } else {
                        if channels > 1 && channel >= Int(channels) {
                            layout.refusal = String(format: "LoadLSM: zero indexed serieNo (%d) is greater than number of channels (%d)",
                                                    Int32(truncatingIfNeeded: channel), channels)
                            return layout
                        }
                        var offset: UInt32 = 0
                        for i in 0...Swift.max(channel, 0) {
                            offset = file.uint32(at: Int(stripOffsets) + 4 * i, fallback: offset)
                        }
                        layout.imageOffset = Int(Int32(bitPattern: offset))
                    }
                    layout.directory = visited
                    found = true
                    break
                }
                goodFrames += 1
            }
            position = Int32(bitPattern: directory.uint32(at: 12 * entries))
            visited += 1
        }
        guard found else {
            layout.refusal = "LoadLSM: the file has \(goodFrames) images, and no frame \(frame)"
            return layout
        }

        // The first directory in detail.
        let firstEntries = Int(file.uint16(at: 8))
        let firstDirectory = file.section(at: 10, count: 12 * firstEntries)
        for k in 0..<firstEntries {
            let e = readEntry(k, of: firstDirectory)
            switch e.tag {
            case 254:
                if e.value != 0 {
                    layout.refusal = "LoadLSM unable to handle files in which the first image directory entry is a thumbnail"
                    return layout
                }
            case 256: layout.width = e.value
            case 257: layout.height = e.value
            case 259:
                layout.compression = e.firstByte
                layout.compressionTagged = true
            case 34412: layout.lsmInfo = e.value
            default: break
            }
        }
        return layout
    }

    /// What CZ_LSMINFO gives: the datatype (1: 8 bits, 2: 16 bits, 5: float) and the voxel size in metres.
    public struct Info {
        public var datatype: Int32
        public var voxelX: Double
        public var voxelY: Double
        public var voxelZ: Double
    }

    public static func info(_ file: NonDICOMFileBytes, at offset: Int) -> Info {
        Info(datatype: Int32(bitPattern: file.uint32(at: offset + 28)),
             voxelX: file.double(at: offset + 40), voxelY: file.double(at: offset + 48), voxelZ: file.double(at: offset + 56))
    }

    /// Where a channel lies in a page of a compressed LSM once libtiff has decoded
    /// it: in a plane of its own, or in one sample of each pixel.
    public struct CompressedPage {
        /// The plane to decode, whole, and its size.
        public let plane: UInt16
        public let planeBytes: Int
        private let columns: Int, rows: Int
        private let sampleBytes: Int, pixelBytes: Int, first: Int

        /// Nil for an arrangement that is not read: samples of another width
        /// than `datatype` says, or a channel the page does not have.
        public init?(columns: UInt32, rows: UInt32, bits: UInt16, samples: UInt16, planar: UInt16, channel: Int, datatype: Int32) {
            let width: UInt16 = datatype == 2 ? 16 : datatype == 5 ? 32 : 8
            guard columns > 0, rows > 0, columns <= Int32.max, rows <= Int32.max, bits == width,
                  channel >= 0, channel < Int(samples), planar == 1 || planar == 2 else { return nil }
            self.columns = Int(columns)
            self.rows = Int(rows)
            sampleBytes = Int(bits / 8)
            pixelBytes = planar == 2 ? sampleBytes : sampleBytes * Int(samples)
            plane = planar == 2 ? UInt16(channel) : 0
            first = planar == 2 ? 0 : channel * sampleBytes
            let (bytes, overflow) = (self.columns * self.rows).multipliedReportingOverflow(by: pixelBytes)
            guard !overflow else { return nil }
            planeBytes = bytes
        }

        /// The channel's samples in the first `height` rows of `width` pixels of
        /// the decoded `plane`, one after the other as an LSM that is not
        /// compressed holds them. Nil when the page is smaller.
        public func samples(_ plane: UnsafeRawPointer, width: Int, height: Int) -> Data? {
            guard width > 0, height > 0, width <= columns, height <= rows else { return nil }
            var samples = Data(count: width * height * sampleBytes)
            samples.withUnsafeMutableBytes { out in
                for y in 0..<height {
                    let row = plane + y * columns * pixelBytes + first
                    let place = out.baseAddress! + y * width * sampleBytes
                    if pixelBytes == sampleBytes {
                        place.copyMemory(from: row, byteCount: width * sampleBytes)
                    } else {
                        for x in 0..<width {
                            (place + x * sampleBytes).copyMemory(from: row + x * pixelBytes, byteCount: sampleBytes)
                        }
                    }
                }
            }
            return samples
        }
    }

    /// `count` pixels from `offset`: bytes or little-endian shorts, both unsigned
    /// in the format, as 16-bit samples, or little-endian floats.
    public enum Pixels {
        case samples([UInt16])
        case floats([Float])
    }

    public static func pixels(_ file: NonDICOMFileBytes, datatype: Int32, at offset: Int, count: Int) -> Pixels {
        let count = Swift.max(count, 0)
        switch datatype {
        case 2:
            var shorts = [UInt16](repeating: 0, count: count)
            shorts.withUnsafeMutableBytes { _ = file.read($0.baseAddress!, at: offset, count: count * 2) }
            return .samples(shorts.map { UInt16(littleEndian: $0) })
        case 5:
            var floats = [UInt32](repeating: 0, count: count)
            floats.withUnsafeMutableBytes { _ = file.read($0.baseAddress!, at: offset, count: count * 4) }
            return .floats(floats.map { Float(bitPattern: UInt32(littleEndian: $0)) })
        default:
            var bytes = [UInt8](repeating: 0, count: count)
            bytes.withUnsafeMutableBytes { _ = file.read($0.baseAddress!, at: offset, count: count) }
            return .samples(bytes.map { UInt16($0) })
        }
    }
}
