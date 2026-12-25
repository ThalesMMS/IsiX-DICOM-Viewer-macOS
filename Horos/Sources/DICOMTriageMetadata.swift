//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import IsiXDICOMFile

/// Metadata needed by the two incoming-image gates. Both gates must interpret
/// the negotiated transfer syntax in the same way, before thumbnail loading.
struct DICOMTriageMetadata {
    private struct Value {
        let vr: String
        let bytes: Data
        let littleEndian: Bool
    }
    private var values: [UInt32: Value] = [:]
    var pixelDataBytes = 0
    var hasPixelData = false
    private(set) var floatingPixelBits: Int?
    private(set) var completeFloatingPixels = false
    var encapsulated = false
    /// Offset just past the dataset's Pixel Data, when every byte of it is in the
    /// file; nil when it is cut short or its fragments do not terminate.
    var pixelDataEnd: Int?
    /// Offset of the dataset's Pixel Data value: its first item when encapsulated.
    var pixelDataValueOffset: Int?
    private var ambiguousImage = false

    /// Inspect only the root value once the ordinary item walk has failed.
    /// A broken nested sequence, icon or float image cannot nominate a repair.
    func openJPEGFrames(in reader: DICOMTriageReader) throws -> EncapsulatedPixelRepair? {
        // The general triage accessors tolerate wrong VRs and extract the
        // first value of a list. A repair needs an unambiguous scalar.
        func dimension(_ element: UInt16) -> Int? {
            guard let value = values[0x00280000 | UInt32(element)],
                  value.vr == "US", value.bytes.count == 2 else { return nil }
            return int(group: 0x28, element: element)
        }
        func identity(_ tag: UInt32) -> String? {
            guard let value = values[tag], value.vr == "UI", value.bytes.count <= 64,
                  value.bytes.count.isMultiple(of: 2) else { return nil }
            var bytes = value.bytes
            if bytes.last == 0 { bytes.removeLast() }
            let components = bytes.split(separator: 46, omittingEmptySubsequences: false)
            guard components.count >= 2, components.allSatisfy({ component in
                !component.isEmpty && (component.count == 1 || component.first != 48)
                    && component.allSatisfy { (48...57).contains($0) }
            }) else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }
        guard encapsulated, pixelDataEnd == nil, !ambiguousImage,
              let syntax = identity(0x00020010), let offset = pixelDataValueOffset,
              let rows = dimension(0x10), let columns = dimension(0x11),
              let bits = dimension(0x100), let samples = dimension(2),
              !contains(group: 0x7fe0, element: 1), !contains(group: 0x7fe0, element: 2),
              let sop = identity(0x00080016), sop != "1.2.840.10008.1.3.10",
              let uid = identity(0x00080018), let study = identity(0x0020000D), let series = identity(0x0020000E),
              Set([uid, study, series, sop]).count == 4,
              values[0x00020002] == nil || identity(0x00020002) == sop,
              values[0x00020003] == nil || identity(0x00020003) == uid else { return nil }
        let stored = dimension(0x101)
        if values[0x00280101] != nil && stored == nil { return nil }
        let frames: Int
        if contains(group: 0x28, element: 8) {
            guard let value = values[0x00280008], value.vr == "IS", value.bytes.count <= 12,
                  let text = string(group: 0x28, element: 8), let count = Int(text) else { return nil }
            frames = count
        } else {
            frames = 1
        }
        return try EncapsulatedPixelRepair(reader: reader, pixelOffset: offset, syntax: syntax, frames: frames,
                                           rows: rows, columns: columns, samples: samples, bits: bits, stored: stored)
    }

    func contains(group: UInt16, element: UInt16) -> Bool {
        values[UInt32(group) << 16 | UInt32(element)] != nil
    }
    func string(group: UInt16, element: UInt16) -> String? {
        guard let value = values[UInt32(group) << 16 | UInt32(element)] else { return nil }
        let text = String(decoding: value.bytes, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
        return text.isEmpty ? nil : text
    }
    func int(group: UInt16, element: UInt16) -> Int? {
        guard let value = values[UInt32(group) << 16 | UInt32(element)] else { return nil }
        if ["US", "SS"].contains(value.vr), value.bytes.count >= 2 {
            let number = UInt16(Self.number(value.bytes, 0, 2, value.littleEndian))
            return value.vr == "SS" ? Int(Int16(bitPattern: number)) : Int(number)
        }
        if ["UL", "SL"].contains(value.vr), value.bytes.count >= 4 {
            let number = UInt32(Self.number(value.bytes, 0, 4, value.littleEndian))
            return value.vr == "SL" ? Int(Int32(bitPattern: number)) : Int(number)
        }
        return string(group: group, element: element)?.split(separator: "\\").first.flatMap { Int($0) }
    }
    func double(group: UInt16, element: UInt16) -> Double? {
        guard let value = values[UInt32(group) << 16 | UInt32(element)] else { return nil }
        if value.vr == "FD", value.bytes.count >= 8 {
            return Double(bitPattern: Self.number(value.bytes, 0, 8, value.littleEndian))
        }
        return string(group: group, element: element).flatMap(Double.init)
    }

    /// Storage classes that carry no picture of their own and are stored as
    /// such: encapsulated PDF/CDA, presentation states, radiotherapy, waveforms.
    private static let nonPixelStorageClasses: [String] = [
        "1.2.840.10008.5.1.4.1.1.104.",   // encapsulated PDF, CDA
        "1.2.840.10008.5.1.4.1.1.11.",    // presentation states
        "1.2.840.10008.5.1.4.1.1.481.",   // radiotherapy
        "1.2.840.10008.5.1.4.1.1.9.",     // waveforms
    ]

    /// Classes without a picture whose UIDs are no prefix: the spatial registration
    /// family, which a CT processed on a vendor post-processing workstation carries beside its
    /// slices. Matched exactly, so a segmentation (…66.4, …66.7), which has pixels, is judged
    /// by its frames (segmentationStorage).
    private static let nonPixelStorageExact: Set<String> = [
        "1.2.840.10008.5.1.4.1.1.66.1",   // spatial registration
        "1.2.840.10008.5.1.4.1.1.66.2",   // spatial fiducials
        "1.2.840.10008.5.1.4.1.1.66.3",   // deformable spatial registration
    ]

    /// Segmentation Storage and Label Map Segmentation Storage. Their frames
    /// are labels laid over the series they reference, not pictures: a
    /// BINARY one has one bit per pixel, which no image of the pixel stack
    /// has, and is kept for what it is. A frame without a size is still refused.
    static let segmentationStorage: Set<String> = [
        "1.2.840.10008.5.1.4.1.1.66.4",   // segmentation
        "1.2.840.10008.5.1.4.1.1.66.7",   // label map segmentation
    ]

    /// The other classes the listener accepts beside the images: spectroscopy
    /// and the private objects of the equipment. That list matches by the start
    /// of the UID, which takes in the segmentations, after raw data, and the
    /// private image classes of a vendor root; those have pixels.
    private static func isKeptBesideImages(_ sop: String) -> Bool {
        DICOMSOPClass.isSupportedPrivateClasses(sop) && !DICOMSOPClass.isImageStorage(sop) && !segmentationStorage.contains(sop)
    }

    /// An object the application keeps without a pixel thumbnail: SR, encapsulated
    /// PDF, presentation state, radiotherapy, waveform, raw data, spatial
    /// registration, spectroscopy or private object, with no Pixel Data. The DICOM reader accepts them; refusing
    /// them for having no image size kept a valid encapsulated PDF out of the
    /// database, and sent a retrieved study's raw data to NOT READABLE on every
    /// retrieve. The same for each triage, whatever the modality: that of the exam
    /// is often the one of its report. One that claims Pixel Data is judged as an image.
    var isStoredWithoutImage: Bool {
        guard !hasPixelData, let sop = string(group: 0x0008, element: 0x0016) else { return false }
        return sop.hasPrefix("1.2.840.10008.5.1.4.1.1.88.") || Self.nonPixelStorageClasses.contains { sop.hasPrefix($0) }
            || Self.nonPixelStorageExact.contains(sop) || Self.isKeptBesideImages(sop)
    }

    /// One bit per pixel, of the kind the viewer draws.
    var hasDrawnOneBitPixels: Bool {
        int(group: 0x0028, element: 0x0100) == 1
            && OneBitPixels.areDrawn(samplesPerPixel: int(group: 0x0028, element: 0x0002) ?? 1,
                                     photometricInterpretation: string(group: 0x0028, element: 0x0004), encapsulated: encapsulated)
    }

    var pixelSpacing: (x: Double, y: Double) {
        let parts = string(group: 0x0028, element: 0x0030)?.split(separator: "\\")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? []
        return parts.count >= 2 ? (parts[1], parts[0]) : (parts.first ?? 0, parts.first ?? 0)
    }

    /// Deflated Explicit VR Little Endian: the dataset after the File Meta
    /// Information is one deflate stream, which the gates here do not read.
    static let deflatedTransferSyntax = "1.2.840.10008.1.2.1.99"

    /// The transfer syntax the File Meta Information names, read without
    /// touching the dataset; nil when the file is not Part 10 DICOM.
    static func transferSyntax(_ data: DICOMTriageReader) throws -> String? {
        guard data.hasPreamble else { return nil }
        var meta = Self(), offset = 132
        guard try meta.read(data, &offset, end: data.count, implicit: false,
                            littleEndian: true, depth: 0, meta: true) else { return nil }
        return meta.string(group: 2, element: 0x10)
    }

    static func parse(_ data: DICOMTriageReader) throws -> Self? {
        guard data.hasPreamble else { return nil }
        var result = Self(), offset = 132
        guard try result.read(data, &offset, end: data.count, implicit: false,
                              littleEndian: true, depth: 0, meta: true) else { return nil }
        let syntax = result.string(group: 2, element: 0x10)
        // Deflated datasets must first go through the application's decoder:
        // the incoming scan sends them to it (isDeflatedDICOM(atPath:)).
        guard syntax != deflatedTransferSyntax else { return nil }
        guard try result.read(data, &offset, end: data.count,
                              implicit: syntax == "1.2.840.10008.1.2",
                              littleEndian: syntax != "1.2.840.10008.1.2.2", depth: 0),
              data.sizeUnchanged else { return nil }
        return result
    }

    private static func number(_ data: Data, _ offset: Int, _ count: Int, _ little: Bool) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<count {
            value |= UInt64(data[offset + i]) << ((little ? i : count - 1 - i) * 8)
        }
        return value
    }

    private mutating func read(_ data: DICOMTriageReader, _ offset: inout Int, end: Int,
                               implicit: Bool, littleEndian: Bool, depth: Int,
                               meta: Bool = false) throws -> Bool {
        guard depth <= 16 else { return false }
        while end - offset >= 8 {
            let bytes = try data.bytes(at: offset, count: min(12, end - offset))
            let group = UInt16(Self.number(bytes, 0, 2, littleEndian))
            let element = UInt16(Self.number(bytes, 2, 2, littleEndian))
            if meta && group != 2 { return true }
            if group == 0xFFFE { return true }
            let key = UInt32(group) << 16 | UInt32(element)
            let vr = implicit ? Self.implicitVR(key) : String(decoding: bytes[4..<6], as: UTF8.self)
            let longVR = ["OB", "OD", "OF", "OL", "OV", "OW", "SQ", "SV", "UC", "UN", "UR", "UT", "UV"].contains(vr)
            let header = implicit || !longVR ? 8 : 12
            guard end - offset >= header else { return false }
            let length = Int(Self.number(bytes, implicit ? 4 : longVR ? 8 : 6,
                                         implicit || longVR ? 4 : 2, littleEndian))
            offset += header
            let undefined = length == 0xFFFFFFFF
            if depth == 0, values[key] != nil {
                switch key {
                case 0x00020002, 0x00020003, 0x00020010, 0x00080016, 0x00080018, 0x0020000D, 0x0020000E,
                     0x00280002, 0x00280008, 0x00280010, 0x00280011, 0x00280100, 0x00280101:
                    ambiguousImage = true
                default: break
                }
            }
            if depth == 0 && (key == 0x7FE00008 || key == 0x7FE00009) {
                // OF and OD are native arrays. Keep their bytes out of the
                // metadata dictionary and the integer pixel repair path.
                let single = key == 0x7FE00008
                hasPixelData = true
                floatingPixelBits = single ? 32 : 64
                pixelDataBytes = min(length, end - offset)
                completeFloatingPixels = !undefined && length <= end - offset
                    && (implicit || vr == (single ? "OF" : "OD"))
                return true
            }
            if key == 0x7FE00010 && depth == 0 {
                if implicit || !littleEndian || (vr != "OB" && vr != "OW") || bytes[6] != 0 || bytes[7] != 0 {
                    ambiguousImage = true
                }
                hasPixelData = true
                encapsulated = undefined
                pixelDataBytes = undefined ? 0 : min(length, end - offset)
                pixelDataValueOffset = offset
                if undefined {
                    var fragmentsEnd = offset
                    if try skipFragments(data, &fragmentsEnd, end: end, littleEndian: littleEndian) {
                        pixelDataEnd = fragmentsEnd
                    }
                } else if length <= end - offset {
                    pixelDataEnd = offset + length
                }
                // The gate needs metadata only, never copies or decodes pixels.
                return true
            }
            // Encapsulated Pixel Data inside an item - an Icon Image Sequence the
            // incoming compressor re-encoded as JPEG 2000 - holds fragments, not a
            // dataset. Read as a sequence it failed, and the whole file was
            // refused as not DICOM.
            if key == 0x7FE00010 && undefined {
                guard try skipFragments(data, &offset, end: end, littleEndian: littleEndian) else { return false }
                continue
            }
            if vr == "SQ" || undefined {
                if depth == 0 { values[key] = Value(vr: "SQ", bytes: Data(), littleEndian: littleEndian) }
                let sequenceEnd = undefined ? end : offset + min(length, end - offset)
                guard undefined || length <= end - offset else { return false }
                // PS3.5 6.2.2 (CP-246): an explicit UN with undefined length
                // contains Implicit VR Little Endian items, regardless of the
                // enclosing transfer syntax. Keep that change local to its value.
                let unknownSequence = !implicit && vr == "UN" && undefined
                guard try readItems(data, &offset, end: sequenceEnd, implicit: implicit || unknownSequence,
                                    littleEndian: littleEndian || unknownSequence,
                                    depth: depth + 1, undefined: undefined) else { return false }
            } else {
                guard length <= end - offset else { return false }
                // Image identity/dimensions belong to the root. An embedded icon
                // must not supply missing Rows/Columns. Geometry and ultrasound
                // calibration may be inside functional groups or region items.
                let nestedGeometry = key == 0x00280030 || (group == 0x0018 && element >= 0x6012 && element <= 0x602E)
                if depth == 0 || (nestedGeometry && values[key] == nil) {
                    // The scalar attributes used by the gates fit a short VR
                    // length. Keep only the presence of larger binary values.
                    let value = length > UInt16.max ? Data() : try data.bytes(at: offset, count: length)
                    values[key] = Value(vr: vr, bytes: value, littleEndian: littleEndian)
                }
                offset += length
            }
        }
        return offset == end
    }

    static func itemHeader(_ data: DICOMTriageReader, at offset: Int, littleEndian: Bool) throws -> (UInt32, Int) {
        let bytes = try data.bytes(at: offset, count: 8)
        let tag = UInt32(number(bytes, 0, 2, littleEndian)) << 16 | UInt32(number(bytes, 2, 2, littleEndian))
        return (tag, Int(number(bytes, 4, 4, littleEndian)))
    }

    private mutating func readItems(_ data: DICOMTriageReader, _ offset: inout Int, end: Int,
                                    implicit: Bool, littleEndian: Bool, depth: Int,
                                    undefined: Bool) throws -> Bool {
        guard depth <= 16 else { return false }
        while end - offset >= 8 {
            let (tag, length) = try Self.itemHeader(data, at: offset, littleEndian: littleEndian)
            offset += 8
            if tag == 0xFFFEE0DD { return undefined && length == 0 }
            guard tag == 0xFFFEE000 else { return false }
            let itemUndefined = length == 0xFFFFFFFF
            guard itemUndefined || length <= end - offset else { return false }
            let itemEnd = itemUndefined ? end : offset + length
            guard try read(data, &offset, end: itemEnd, implicit: implicit,
                           littleEndian: littleEndian, depth: depth) else { return false }
            if itemUndefined {
                guard end - offset >= 8,
                      try Self.itemHeader(data, at: offset, littleEndian: littleEndian) == (0xFFFEE00D, 0) else { return false }
                offset += 8
            } else if offset != itemEnd { return false }
        }
        return !undefined && offset == end
    }

    /// Items of explicit length up to the Sequence Delimitation Item (PS3.5 A.4).
    private func skipFragments(_ data: DICOMTriageReader, _ offset: inout Int, end: Int, littleEndian: Bool) throws -> Bool {
        while end - offset >= 8 {
            let (tag, length) = try Self.itemHeader(data, at: offset, littleEndian: littleEndian)
            offset += 8
            if tag == 0xFFFEE0DD { return length == 0 }
            guard tag == 0xFFFEE000, length != 0xFFFFFFFF, length <= end - offset else { return false }
            offset += length
        }
        return false
    }

    private static func implicitVR(_ key: UInt32) -> String {
        switch key {
        case 0x00280002, 0x00280010, 0x00280011, 0x00280100...0x00280103,
             0x00186012, 0x00186014, 0x00186024, 0x00186026,
             0x00281101...0x00281103: return "US"
        case 0x00186016, 0x00186018, 0x0018601A, 0x0018601C, 0x0018601E: return "UL"
        case 0x0018602C, 0x0018602E: return "FD"
        case 0x00186011, 0x52009229, 0x52009230, 0x00289110, 0x00289132,
             0x00209111, 0x00209113, 0x00209116, 0x0040A730, 0x00880200: return "SQ"
        default: return "UN"
        }
    }
}

/// One open file and one dataset parse shared by both gates on a single thread.
final class DICOMTriageFile {
    private let path: String
    private(set) lazy var reader = DICOMTriageReader(path: path)
    private(set) lazy var transferSyntax = try? reader.flatMap(DICOMTriageMetadata.transferSyntax)
    private(set) lazy var parsed = try? reader.flatMap(DICOMTriageMetadata.parse)

    init(path: String) { self.path = path }

    var readFailed: Bool { reader?.readFailed ?? true }
    var isDeflated: Bool { transferSyntax == DICOMTriageMetadata.deflatedTransferSyntax && reader?.sizeUnchanged == true }
    var hasRepairableOpenJPEG: Bool {
        guard !Thread.current.isCancelled, EncapsulatedPixelRepair.supports(transferSyntax),
              let reader, let parsed else { return false }
        return (try? parsed.openJPEGFrames(in: reader)) != nil
    }
}
