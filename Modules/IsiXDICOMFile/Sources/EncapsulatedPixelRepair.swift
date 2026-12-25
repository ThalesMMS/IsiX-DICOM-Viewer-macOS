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

/// A candidate for recovery of a missing Sequence Delimitation Item. The
/// offset must come from parsing root Pixel Data. Never scan pixel bytes for
/// a DICOM tag. Even a successful structural check still requires decoding
/// every frame before a copy can be indexed.
public struct EncapsulatedPixelRepair: Sendable, Equatable {
    public static let delimiter = Data([0xfe, 0xff, 0xdd, 0xe0, 0, 0, 0, 0])
    private static let frameMarker: [String: UInt8] = [
        "1.2.840.10008.1.2.4.50": 0xc0, "1.2.840.10008.1.2.4.51": 0xc1,
        "1.2.840.10008.1.2.4.53": 0xc2, "1.2.840.10008.1.2.4.55": 0xc2,
        "1.2.840.10008.1.2.4.57": 0xc3, "1.2.840.10008.1.2.4.70": 0xc3,
        "1.2.840.10008.1.2.4.80": 0xf7, "1.2.840.10008.1.2.4.81": 0xf7
    ]

    public static func supports(_ syntax: String?) -> Bool {
        guard let syntax else { return false }
        return frameMarker[syntax] != nil
    }

    public let frames: Int
    public let decodedFrameBytes: Int
    public let sourceLength: Int

    /// Account for JPEG marker segments across fragment boundaries. Skip the
    /// declared body of each segment (including embedded thumbnails), honor
    /// stuffed bytes and restart markers, and require EOI to consume the
    /// entire fragment. A decoder can otherwise silently stop after the first
    /// of two pictures packed into one item.
    private struct JPEGStream {
        let expectedMarker: UInt8
        let rows, columns, samples, bits: Int
        let stored: Int?
        var marker = false
        var segment: UInt8 = 0
        var lengthBytes = 0
        var length = 0
        var skip = 0
        var header: [UInt8] = []
        var hasFrame = false
        var inScan = false
        var hasScanData = false

        // A check of the decoded buffer length alone cannot distinguish a
        // 32 × 128 image from a 64 × 64 one. Read the SOF even across items.
        mutating func consumeBody(_ byte: UInt8) -> Bool {
            skip -= 1
            if segment == expectedMarker && header.count < 6 {
                header.append(byte)
                if header.count == 6 {
                    let precision = Int(header[0])
                    guard (2...bits).contains(precision), stored == nil || stored == precision,
                          (Int(header[1]) << 8 | Int(header[2])) == rows,
                          (Int(header[3]) << 8 | Int(header[4])) == columns,
                          Int(header[5]) == samples else { return false }
                    hasFrame = true
                }
            } else if segment == 0xda {
                if skip == length - 3 {
                    guard (1...samples).contains(Int(byte)), length == 6 + 2 * Int(byte) else { return false }
                }
                if skip == 0 { inScan = true }
            }
            return true
        }

        mutating func consume(_ reader: DICOMTriageReader, from start: Int, to end: Int) throws -> Bool? {
            var offset = start
            while offset < end {
                if Thread.current.isCancelled { throw CancellationError() }
                let block = try reader.bytes(at: offset, count: min(end - offset, 64 * 1024))
                for byte in block {
                    offset += 1
                    if skip > 0 {
                        guard consumeBody(byte) else { return nil }
                        continue
                    }
                    if lengthBytes > 0 {
                        length = length * 256 + Int(byte)
                        lengthBytes -= 1
                        if lengthBytes == 0 {
                            guard length >= 2 else { return nil }
                            if segment == expectedMarker, length != 8 + 3 * samples { return nil }
                            if segment == 0xda, length < 8 { return nil }
                            skip = length - 2
                        }
                        continue
                    }
                    if byte == 0xff { marker = true; continue }
                    if !marker {
                        guard inScan else { return nil }
                        hasScanData = true
                        continue
                    }
                    marker = false
                    if inScan {
                        if byte == 0 || (expectedMarker == 0xf7 && byte < 0x80) {
                            hasScanData = true
                            continue
                        }
                        if (0xd0...0xd7).contains(byte) { continue }
                        guard hasScanData else { return nil }
                        inScan = false
                    }
                    switch byte {
                    case 0xd9:
                        guard hasFrame, hasScanData else { return nil }
                        if offset == end { return true }
                        guard offset + 1 == end, try reader.bytes(at: offset, count: 1).first == 0 else { return nil }
                        return true
                    case 0xc0...0xc3, 0xf7:
                        guard byte == expectedMarker, !hasFrame else { return nil }
                    case 0xda:
                        guard hasFrame else { return nil }
                        hasScanData = false
                    case 0xc4, 0xdb, 0xdd, 0xe0...0xef, 0xf8, 0xfe: break
                    default: return nil
                    }
                    segment = byte
                    length = 0
                    lengthBytes = 2
                }
            }
            return false
        }
    }

    /// JPEG and JPEG-LS frames start at fragment boundaries and terminate
    /// with EOI, optionally followed by one zero padding byte. The Basic
    /// Offset Table, when populated, must address exactly these boundaries.
    /// Reject ambiguous boundaries rather than guess from a tolerant decoder.
    public init?(reader: DICOMTriageReader, pixelOffset: Int, syntax: String, frames: Int, rows: Int,
                 columns: Int, samples: Int, bits: Int, stored: Int?) throws {
        guard let marker = Self.frameMarker[syntax], pixelOffset >= 0, pixelOffset < reader.count,
              (1...Int(Int32.max)).contains(frames), frames <= (reader.count - pixelOffset) / 10,
              (1...65535).contains(rows), (1...65535).contains(columns),
              samples == 1 || samples == 3, bits == 8 || bits == 16 else { return nil }
        let bytes = rows * columns * samples * (bits / 8)
        guard bytes <= Int(Int32.max) else { return nil }

        func littleWord(at offset: Int) throws -> Int {
            let data = try reader.bytes(at: offset, count: 4)
            return Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian })
        }
        func itemLength(at offset: Int) throws -> Int? {
            guard reader.count - offset >= 8, try littleWord(at: offset) == 0xe000fffe else { return nil }
            let length = try littleWord(at: offset + 4)
            guard length.isMultiple(of: 2), length <= reader.count - offset - 8 else { return nil }
            return length
        }

        guard let table = try itemLength(at: pixelOffset), table == 0 || table == frames * 4 else { return nil }
        let first = pixelOffset + 8 + table
        var offset = first, completed = 0, startsFrame = true
        let empty = JPEGStream(expectedMarker: marker, rows: rows, columns: columns, samples: samples,
                               bits: bits, stored: stored)
        var stream = empty
        while offset < reader.count {
            guard completed < frames, let length = try itemLength(at: offset), length >= 2 else { return nil }
            if startsFrame {
                guard try reader.bytes(at: offset + 8, count: 2) == Data([0xff, 0xd8]) else { return nil }
                if table > 0 {
                    guard try littleWord(at: pixelOffset + 8 + 4 * completed) == offset - first else { return nil }
                }
                stream = empty
            }
            let start = offset + 8 + (startsFrame ? 2 : 0)
            offset += 8 + length
            guard let complete = try stream.consume(reader, from: start, to: offset) else { return nil }
            startsFrame = complete
            if startsFrame { completed += 1 }
        }
        guard completed == frames, startsFrame, reader.sizeUnchanged else { return nil }
        self.frames = frames
        self.decodedFrameBytes = bytes
        self.sourceLength = reader.count
    }

    /// Write with no clobber even if a concurrent importer chose the same
    /// destination. The caller owns only a complete, successfully returned copy.
    public func writeCopy(from reader: DICOMTriageReader, to path: String,
                          cancelled: () -> Bool) throws {
        guard reader.count == sourceLength else { throw CocoaError(.fileReadCorruptFile) }
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            var offset = 0
            while offset < reader.count {
                if cancelled() { throw CancellationError() }
                let bytes = try reader.bytes(at: offset, count: min(1024 * 1024, reader.count - offset))
                try output.write(contentsOf: bytes)
                offset += bytes.count
            }
            try output.write(contentsOf: Self.delimiter)
            try output.close()
            guard reader.sizeUnchanged else { throw CocoaError(.fileReadCorruptFile) }
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(atPath: path)
            throw error
        }
    }
}
