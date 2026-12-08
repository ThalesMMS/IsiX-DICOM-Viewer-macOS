//
// DicomHeaderReader.swift
// dcmtag2table
//
// Reads the attributes the table needs from the header of a DICOM file
// (PS3.10): explicit and implicit VR little endian and explicit VR big endian,
// with or without the preamble. It reads the file in blocks, skips the values
// and sequences it does not need, and stops at the pixel data: no pixel value
// is read beyond the block that holds the pixel data element's header.
//
// Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
// This file is free software: you can redistribute it and/or modify it under the
// terms of the GNU Lesser General Public License as published by the Free
// Software Foundation, version 3 of the License.
//
// It is distributed in the hope that it will be useful, but WITHOUT ANY
// WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
// A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.
//

import Foundation

/// The value of one attribute as the file stores it.
struct DicomRawValue: Sendable, Equatable {
    /// The VR the file gives, or nil when the transfer syntax is implicit VR.
    var vr: String?
    var bytes: [UInt8]
}

enum DicomHeaderError: Error, Equatable {
    /// Deflated datasets are not read.
    case unsupportedTransferSyntax(String)
    /// A sequence or an item does not end as PS3.5 says it must.
    case malformed(String)
}

/// Reads the top-level attributes named by `tags` from DICOM files.
struct DicomHeaderReader: Sendable {
    static let specificCharacterSet: UInt32 = 0x0008_0005

    /// The attributes to keep; every other value is skipped without being read.
    let tags: Set<UInt32>

    /// The values of the attributes found at the top level of the dataset,
    /// by tag. A file without the "DICM" prefix is read as a dataset that
    /// starts at its first byte.
    func read(_ url: URL) throws -> [UInt32: DicomRawValue] {
        let source = try ByteSource(url: url)
        defer { source.close() }

        var hasMeta = false
        if source.size >= 132, Array(try source.peek(132)[128...]) == Array("DICM".utf8) {
            try source.skip(132)
            hasMeta = true
        } else if let first = try? source.peek(2), first.count == 2, first[0] == 0x02, first[1] == 0x00 {
            hasMeta = true
        }

        var transferSyntax: String?
        if hasMeta {
            transferSyntax = try readFileMeta(source)
        }

        var syntax = Syntax(explicitVR: true, littleEndian: true)
        switch transferSyntax {
        case "1.2.840.10008.1.2": syntax.explicitVR = false
        case "1.2.840.10008.1.2.2": syntax.littleEndian = false
        case "1.2.840.10008.1.2.1.99": throw DicomHeaderError.unsupportedTransferSyntax("Deflated Explicit VR Little Endian")
        default: break
        }
        // The first element decides between explicit and implicit VR when the
        // file says otherwise or says nothing: two capital letters after its tag
        // are a VR (an implicit length would have to exceed 16 kB to look so).
        if let first = try? source.peek(6), first.count == 6 {
            syntax.explicitVR = Self.capitals.contains(first[4]) && Self.capitals.contains(first[5])
        }

        var values: [UInt32: DicomRawValue] = [:]
        while source.remaining >= 8 {
            let tag = try readTag(source, syntax)
            if Self.pixelDataTags.contains(tag) { break }
            if tag >> 16 == 0xFFFE {
                // An item or delimiter outside a sequence: no VR, a 4-byte length.
                let length = try readUInt32(source, syntax)
                if length != Self.undefinedLength { try source.skip(UInt64(length)) }
                continue
            }
            let (vr, length) = try readVRAndLength(source, syntax)
            if length == Self.undefinedLength {
                try skipUndefinedLengthValue(source, vr == "UN" ? .implicitLittleEndian : syntax)
                continue
            }
            if tags.contains(tag) || tag == Self.specificCharacterSet {
                values[tag] = DicomRawValue(vr: vr, bytes: try source.read(Int(length)))
            } else {
                try source.skip(UInt64(length))
            }
        }
        return values
    }

    // MARK: - Encoding

    struct Syntax: Sendable {
        var explicitVR: Bool
        var littleEndian: Bool
        static let implicitLittleEndian = Syntax(explicitVR: false, littleEndian: true)
    }

    static let undefinedLength: UInt32 = 0xFFFF_FFFF
    static let item: UInt32 = 0xFFFE_E000
    static let itemDelimiter: UInt32 = 0xFFFE_E00D
    static let sequenceDelimiter: UInt32 = 0xFFFE_E0DD
    /// Pixel Data, Float Pixel Data and Double Float Pixel Data: reading stops at the first of them.
    static let pixelDataTags: Set<UInt32> = [0x7FE0_0010, 0x7FE0_0008, 0x7FE0_0009]
    /// The VRs whose explicit length takes 4 bytes after 2 reserved ones.
    static let longLengthVRs: Set<String> = ["OB", "OD", "OF", "OL", "OV", "OW", "SQ", "SV", "UC", "UN", "UR", "UT", "UV"]
    private static let capitals: ClosedRange<UInt8> = 0x41...0x5A

    /// The group 0002 elements, always explicit VR little endian; returns the Transfer Syntax UID.
    private func readFileMeta(_ source: ByteSource) throws -> String? {
        let meta = Syntax(explicitVR: true, littleEndian: true)
        var transferSyntax: String?
        while source.remaining >= 8, let group = try? source.peek(2), group == [0x02, 0x00] {
            let tag = try readTag(source, meta)
            let (_, length) = try readVRAndLength(source, meta)
            guard length != Self.undefinedLength else { throw DicomHeaderError.malformed("undefined length in the file meta information") }
            if tag == 0x0002_0010 {
                let text = String(decoding: try source.read(Int(length)), as: UTF8.self)
                transferSyntax = text.trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
            } else {
                try source.skip(UInt64(length))
            }
        }
        return transferSyntax
    }

    private func readTag(_ source: ByteSource, _ syntax: Syntax) throws -> UInt32 {
        let bytes = try source.read(4)
        guard bytes.count == 4 else { throw DicomHeaderError.malformed("truncated element") }
        let group = Self.uint16(bytes[0], bytes[1], syntax.littleEndian)
        let element = Self.uint16(bytes[2], bytes[3], syntax.littleEndian)
        return UInt32(group) << 16 | UInt32(element)
    }

    private func readUInt32(_ source: ByteSource, _ syntax: Syntax) throws -> UInt32 {
        let bytes = try source.read(4)
        guard bytes.count == 4 else { throw DicomHeaderError.malformed("truncated element") }
        return syntax.littleEndian
            ? UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            : UInt32(bytes[3]) | UInt32(bytes[2]) << 8 | UInt32(bytes[1]) << 16 | UInt32(bytes[0]) << 24
    }

    /// The VR (nil in implicit VR) and the value length that follow a tag.
    private func readVRAndLength(_ source: ByteSource, _ syntax: Syntax) throws -> (String?, UInt32) {
        guard syntax.explicitVR else { return (nil, try readUInt32(source, syntax)) }
        let header = try source.read(4)
        guard header.count == 4 else { throw DicomHeaderError.malformed("truncated element") }
        let vr = String(decoding: header[0..<2], as: UTF8.self)
        if Self.longLengthVRs.contains(vr) {
            return (vr, try readUInt32(source, syntax))
        }
        return (vr, UInt32(Self.uint16(header[2], header[3], syntax.littleEndian)))
    }

    /// Skips a value of undefined length: the items of a sequence (or the
    /// fragments of an encapsulated value) up to the sequence delimiter.
    private func skipUndefinedLengthValue(_ source: ByteSource, _ syntax: Syntax) throws {
        while source.remaining >= 8 {
            let tag = try readTag(source, syntax)
            let length = try readUInt32(source, syntax)
            switch tag {
            case Self.sequenceDelimiter:
                return
            case Self.item where length == Self.undefinedLength:
                try skipUndefinedLengthItem(source, syntax)
            case Self.item:
                try source.skip(UInt64(length))
            default:
                throw DicomHeaderError.malformed(String(format: "element (%04X,%04X) inside a sequence", tag >> 16, tag & 0xFFFF))
            }
        }
    }

    /// Skips the elements of an item of undefined length, up to its delimiter.
    private func skipUndefinedLengthItem(_ source: ByteSource, _ syntax: Syntax) throws {
        while source.remaining >= 8 {
            let tag = try readTag(source, syntax)
            if tag == Self.itemDelimiter {
                _ = try readUInt32(source, syntax)
                return
            }
            let (vr, length) = try readVRAndLength(source, syntax)
            if length == Self.undefinedLength {
                try skipUndefinedLengthValue(source, vr == "UN" ? .implicitLittleEndian : syntax)
            } else {
                try source.skip(UInt64(length))
            }
        }
    }

    private static func uint16(_ a: UInt8, _ b: UInt8, _ littleEndian: Bool) -> UInt16 {
        littleEndian ? UInt16(a) | UInt16(b) << 8 : UInt16(b) | UInt16(a) << 8
    }
}

/// The bytes of a file, read forwards in blocks. A read past the end returns
/// what there is; a skip past the end leaves the source at its end.
private final class ByteSource {
    private static let blockSize = 16 * 1024

    let size: UInt64
    private let handle: FileHandle
    private(set) var offset: UInt64 = 0
    private var block: [UInt8] = []
    private var blockStart: UInt64 = 0

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        size = try handle.seekToEnd()
    }

    var remaining: UInt64 { size - offset }

    func close() { try? handle.close() }

    func peek(_ count: Int) throws -> [UInt8] {
        let wanted = Int(min(UInt64(count), remaining))
        let blockEnd = blockStart + UInt64(block.count)
        if offset < blockStart || offset + UInt64(wanted) > blockEnd {
            try handle.seek(toOffset: offset)
            block = Array(try handle.read(upToCount: max(wanted, Self.blockSize)) ?? Data())
            blockStart = offset
        }
        let start = Int(offset - blockStart)
        return Array(block[start..<min(start + wanted, block.count)])
    }

    func read(_ count: Int) throws -> [UInt8] {
        let bytes = try peek(count)
        offset += UInt64(bytes.count)
        return bytes
    }

    func skip(_ count: UInt64) throws {
        offset += min(count, remaining)
    }
}
