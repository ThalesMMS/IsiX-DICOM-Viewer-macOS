import Foundation

public enum FinderError: Error, LocalizedError {
    case message(String)
    public var errorDescription: String? { if case let .message(text) = self { return text }; return nil }
}

public enum DICOMUID {
    public static func isValid(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty, bytes.count <= 64,
              bytes.allSatisfy({ (48...57).contains($0) || $0 == 46 }) else { return false }
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        return components.count >= 2 && components.allSatisfy { part in
            !part.isEmpty && (part.count == 1 || part.first != "0")
        }
    }
    public static let native: Set<String> = ["1.2.840.10008.1.2", "1.2.840.10008.1.2.1", "1.2.840.10008.1.2.2"]
    public static let names: [(String, String)] = [
        ("1.2.840.10008.1.2", "Implicit VR Little Endian"),
        ("1.2.840.10008.1.2.1", "Explicit VR Little Endian"),
        ("1.2.840.10008.1.2.2", "Explicit VR Big Endian"),
        ("1.2.840.10008.1.2.1.99", "Deflated Explicit VR Little Endian"),
        ("1.2.840.10008.1.2.4.50", "JPEG Baseline"),
        ("1.2.840.10008.1.2.4.51", "JPEG Extended"),
        ("1.2.840.10008.1.2.4.57", "JPEG Lossless"),
        ("1.2.840.10008.1.2.4.70", "JPEG Lossless SV1"),
        ("1.2.840.10008.1.2.4.80", "JPEG-LS Lossless"),
        ("1.2.840.10008.1.2.4.81", "JPEG-LS Near-lossless"),
        ("1.2.840.10008.1.2.4.90", "JPEG 2000 Lossless"),
        ("1.2.840.10008.1.2.4.91", "JPEG 2000"),
        ("1.2.840.10008.1.2.5", "RLE Lossless")
    ]
    public static func name(_ uid: String) -> String { names.first { $0.0 == uid }?.1 ?? uid }
}

/// What a scan looks for. A file whose syntax cannot be read never matches, in either direction.
public struct ScanCriteria: Equatable {
    public let uid: String
    /// Match every readable file whose TransferSyntaxUID differs from `uid`.
    public let excluding: Bool
    /// Inspect only the first image of each series instead of every file.
    public let sampled: Bool
    public init(uid: String, excluding: Bool, sampled: Bool) { self.uid = uid; self.excluding = excluding; self.sampled = sampled }
    public func matches(_ syntax: String) -> Bool { (syntax == uid) != excluding }
    public var label: String {
        (excluding ? "≠ " : "= ") + uid + " · " + DICOMUID.name(uid) + (sampled ? " · " + L10n.string("criteria.sampled") : "")
    }
}

public struct FileMeta: Equatable {
    public let transferSyntaxUID: String
    public let sopClassUID: String
    public let sopInstanceUID: String
    public let datasetOffset: UInt64
    public let hasPreamble: Bool
}

/// Reads group 0002 only. It never asks a codec to open Pixel Data.
/// Raw datasets without File Meta Information are not assigned a guessed UID.
public enum DICOMReader {
    private static let longVR: Set<String> = ["OB", "OD", "OF", "OL", "OV", "OW", "SQ", "SV", "UC", "UN", "UR", "UT", "UV"]
    private static let validVR: Set<String> = longVR.union(["AE", "AS", "AT", "CS", "DA", "DS", "DT", "FL", "FD", "IS", "LO", "LT", "PN", "SH", "SL", "SS", "ST", "TM", "UI", "UL", "US"])
    static func u16(_ data: Data, _ start: Int, big: Bool = false) -> UInt16 {
        let bytes = Array(data)
        return big ? (UInt16(bytes[start]) << 8 | UInt16(bytes[start+1])) : (UInt16(bytes[start]) | UInt16(bytes[start+1]) << 8)
    }
    static func u32(_ data: Data, _ start: Int, big: Bool = false) -> UInt32 {
        let bytes = Array(data)
        let order = big ? [start+3, start+2, start+1, start] : [start, start+1, start+2, start+3]
        return order.enumerated().reduce(UInt32(0)) { $0 | UInt32(bytes[$1.element]) << UInt32(8*$1.offset) }
    }
    static func read(_ handle: FileHandle, count: Int) throws -> Data {
        guard count >= 0 else { throw FinderError.message(L10n.string("error.invalidLength")) }
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw FinderError.message(L10n.string("error.truncatedFile")) }
        return data
    }
    static func text(_ data: Data) throws -> String {
        var bytes = Array(data)
        // A UI value may have one trailing NUL pad. Whitespace is tolerated at the end.
        while bytes.last == 0 || bytes.last == 32 { bytes.removeLast() }
        guard let value = String(bytes: bytes, encoding: .ascii) else { throw FinderError.message(L10n.string("error.nonASCIIUID")) }
        return value
    }
    public static func meta(at url: URL) throws -> FileMeta {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let prefix = try handle.read(upToCount: 132) ?? Data()
        let preamble = prefix.count == 132 && Array(prefix.suffix(4)) == [68, 73, 67, 77]
        let hasBareMeta = prefix.count >= 8 && u16(prefix, 0) == 2
        guard preamble || hasBareMeta else { throw FinderError.message(L10n.string("error.noFileMeta")) }
        var offset: UInt64 = preamble ? 132 : 0
        let start = offset
        var values: [UInt16: String] = [:]
        while offset + 8 <= size {
            guard offset - start <= 1_048_576 else { throw FinderError.message(L10n.string("error.fileMetaTooLarge")) }
            try handle.seek(toOffset: offset)
            let head = try read(handle, count: 8)
            guard u16(head, 0) == 2 else { break }
            let element = u16(head, 2)
            let vr = String(data: head.subdata(in: 4..<6), encoding: .ascii) ?? ""
            guard validVR.contains(vr), vr != "UN" else { throw FinderError.message(L10n.string("error.invalidMetaVR")) }
            var length = UInt64(u16(head, 6)); var headerSize: UInt64 = 8
            if longVR.contains(vr) {
                guard head[6] == 0, head[7] == 0 else { throw FinderError.message(L10n.string("error.invalidReservedBytes")) }
                length = UInt64(u32(try read(handle, count: 4), 0)); headerSize = 12
            }
            guard length != 0xffff_ffff, length % 2 == 0,
                  offset + headerSize + length <= size,
                  offset + headerSize + length - start <= 1_048_576 else {
                throw FinderError.message(L10n.string("error.invalidMetaLength"))
            }
            if [UInt16(2), 3, 0x10].contains(element) {
                guard vr == "UI", length > 0, length <= 64, values[element] == nil else {
                    throw FinderError.message(L10n.string("error.invalidMetaUID"))
                }
                let value = try text(read(handle, count: Int(length)))
                guard DICOMUID.isValid(value) else { throw FinderError.message(L10n.string("error.malformedUID")) }
                values[element] = value
            }
            offset += headerSize + length
        }
        guard let syntax = values[0x10] else { throw FinderError.message(L10n.string("error.noSyntaxTag")) }
        return FileMeta(transferSyntaxUID: syntax, sopClassUID: values[2] ?? "", sopInstanceUID: values[3] ?? "",
                        datasetOffset: offset, hasPreamble: preamble)
    }

    public struct PixelInfo {
        public let meta: FileMeta
        public let range: Range<UInt64>
        public let attributes: [UInt32: Data]
        public let bigEndian: Bool
        public func string(_ tag: UInt32) -> String { (try? DICOMReader.text(attributes[tag] ?? Data())) ?? "" }
        public func integer(_ tag: UInt32) -> Int {
            guard let data = attributes[tag], data.count >= 2 else { return 0 }
            return Int(DICOMReader.u16(data, 0, big: bigEndian))
        }
    }
    /// Called only on decoded/native copies, not on the database scan path.
    public static func pixels(at url: URL) throws -> PixelInfo {
        let meta = try self.meta(at: url)
        guard DICOMUID.native.contains(meta.transferSyntaxUID) else { throw FinderError.message(L10n.string("error.notNativePixels")) }
        let implicit = meta.transferSyntaxUID == "1.2.840.10008.1.2"
        let big = meta.transferSyntaxUID == "1.2.840.10008.1.2.2"
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        var offset = meta.datasetOffset
        var attributes: [UInt32: Data] = [:]
        let wanted: Set<UInt32> = [0x00080016, 0x00080018, 0x00080060, 0x0020000D, 0x0020000E, 0x00280002, 0x00280004, 0x00280006, 0x00280008, 0x00280010, 0x00280011, 0x00280100, 0x00280101, 0x00280102, 0x00280103, 0x00282110, 0x00180050, 0x00180088, 0x00200032, 0x00200037, 0x00200052, 0x00201041, 0x00280030, 0x00281052, 0x00281053, 0x00281054]
        var pixelRange: Range<UInt64>?
        var undefinedDepth = 0
        var elements = 0
        while offset + 8 <= size {
            elements += 1
            guard elements < 2_000_000, undefinedDepth <= 128 else { throw FinderError.message(L10n.string("error.tooComplex")) }
            try handle.seek(toOffset: offset)
            let head = try read(handle, count: 8)
            let group = u16(head, 0, big: big), element = u16(head, 2, big: big)
            let tag = UInt32(group) << 16 | UInt32(element)
            var length: UInt64
            var headerSize: UInt64 = 8
            if group == 0xFFFE || implicit { length = UInt64(u32(head, 4, big: big)) }
            else {
                let vr = String(data: head.subdata(in: 4..<6), encoding: .ascii) ?? ""
                guard validVR.contains(vr) else { throw FinderError.message(L10n.string("error.invalidDatasetVR")) }
                if longVR.contains(vr) {
                    length = UInt64(u32(try read(handle, count: 4), 0, big: big)); headerSize = 12
                } else { length = UInt64(u16(head, 6, big: big)) }
            }
            let valueOffset = offset + headerSize
            if tag == 0xFFFEE00D || tag == 0xFFFEE0DD {
                guard undefinedDepth > 0, length == 0 else { throw FinderError.message(L10n.string("error.unexpectedDelimiter")) }
                undefinedDepth -= 1; offset = valueOffset; continue
            }
            if length == 0xFFFF_FFFF {
                guard tag != 0x7FE00010 else { throw FinderError.message(L10n.string("error.encapsulatedPixels")) }
                undefinedDepth += 1; offset = valueOffset; continue
            }
            guard length % 2 == 0, valueOffset + length <= size else { throw FinderError.message(L10n.string("error.truncatedDataset")) }
            if undefinedDepth == 0 {
                if tag == 0x7FE00010 {
                    guard pixelRange == nil, length > 0 else { throw FinderError.message(L10n.string("error.pixelDataMissingOrDuplicated")) }
                    pixelRange = valueOffset..<(valueOffset+length)
                } else if wanted.contains(tag) {
                    guard attributes[tag] == nil, length <= 4096 else { throw FinderError.message(L10n.string("error.invalidImageAttribute")) }
                    attributes[tag] = try read(handle, count: Int(length))
                }
            }
            offset = valueOffset + length
        }
        guard undefinedDepth == 0, let range = pixelRange else { throw FinderError.message(L10n.string("error.noValidNativePixels")) }
        let result = PixelInfo(meta: meta, range: range, attributes: attributes, bigEndian: big)
        guard !meta.sopInstanceUID.isEmpty, result.string(0x00080018) == meta.sopInstanceUID,
              !meta.sopClassUID.isEmpty, result.string(0x00080016) == meta.sopClassUID else {
            throw FinderError.message(L10n.string("error.sopMismatch"))
        }
        return result
    }
    public static func compareBytes(_ lhs: URL, range lhsRange: Range<UInt64>, _ rhs: URL, range rhsRange: Range<UInt64>) throws -> Bool {
        guard lhsRange.count == rhsRange.count else { return false }
        let a = try FileHandle(forReadingFrom: lhs), b = try FileHandle(forReadingFrom: rhs)
        defer { try? a.close(); try? b.close() }
        try a.seek(toOffset: lhsRange.lowerBound); try b.seek(toOffset: rhsRange.lowerBound)
        var remaining = lhsRange.upperBound - lhsRange.lowerBound
        while remaining > 0 {
            let count = Int(min(remaining, 1_048_576))
            guard try read(a, count: count) == read(b, count: count) else { return false }
            remaining -= UInt64(count)
        }
        return true
    }
}
