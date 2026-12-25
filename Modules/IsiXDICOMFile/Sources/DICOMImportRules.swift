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
import IsiXImaging

/// What the import makes of the attributes it reads from a DICOM file: the
/// slice location, the image and series identifiers, the cardiac phase, and
/// what it says of an object whose pixels are missing. Values come in as the
/// file holds them; nothing here reads a file.
public enum DICOMImportRules {

    // MARK: - Geometry

    /// The coordinate of `origin` along the axis the plane's normal mostly
    /// points along (`ImagePlaneGeometry.dominantAxis`, which the viewer uses
    /// too), 0 without a normal. The normal is the cross product of the row and
    /// column directions of `orientation` (Image Orientation (Patient), six values).
    public static func sliceLocation(origin: [Double], orientation: [Double]) -> Double {
        guard origin.count >= 3, orientation.count >= 6 else { return 0 }
        let axis = ImagePlaneGeometry.dominantAxis(ofNormal: orientation[1] * orientation[5] - orientation[2] * orientation[4],
                                                   orientation[2] * orientation[3] - orientation[0] * orientation[5],
                                                   orientation[0] * orientation[4] - orientation[1] * orientation[3])
        return axis.map { origin[$0] } ?? 0
    }

    // MARK: - Origin

    /// The key, in the attributes read from a file, that says that this
    /// application wrote it. A rebuild has nothing else to tell a mask made here
    /// from one that came with the exam.
    public static let madeHereKey = "IsiXMadeHere"

    /// Whether a file is a mask that this application saved: a segmentation with
    /// the application's name as both Manufacturer and Manufacturer's Model Name.
    /// A development build adds a word to the name. A mask saved by the
    /// application on another computer says the same.
    public static func isMaskMadeHere(modality: String?, manufacturer: String?, modelName: String?) -> Bool {
        guard modality == "SEG", let manufacturer = manufacturer?.trimmingCharacters(in: .whitespaces) else { return false }
        return manufacturer.hasPrefix("IsiX DICOM Viewer") && manufacturer == modelName?.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Identifiers

    /// The image identifier of an Instance Number, "%5d".
    public static func imageIdentifier(instanceNumber: Int32) -> String {
        String(format: "%5d", instanceNumber)
    }

    /// The image identifier of a file whose Instance Number is missing or
    /// reaches 99999: 10000 plus ten times the slice location, truncated as C
    /// converts a double to an int on this processor (toward zero, saturated,
    /// NaN to 0).
    public static func imageIdentifier(sliceLocation location: Double) -> String {
        imageIdentifier(instanceNumber: cInt(10000 + location * 10.0))
    }

    /// Whether the image identifier read from the file is replaced by the one
    /// of the slice location: none, or one that reaches 99999.
    public static func needsLocationIdentifier(_ imageID: String?) -> Bool {
        guard let imageID else { return true }
        return (imageID as NSString).intValue >= 99999
    }

    /// The Instance Number the database keeps for a file: that of
    /// `identifier`, its image identifier, which is the one of the slice
    /// location when the number `read` reaches 99999. A file of one frame that
    /// states no position has no location to be numbered by, and every such
    /// file of a series would get 10000: it keeps the number read. The frames
    /// of a file count from its identifier, which the key of its series holds
    /// too.
    public static func storedInstanceNumber(read: String?, identifier: String?, hasPosition: Bool, frames: Int) -> Int32 {
        let kept = !hasPosition && frames <= 1 ? read ?? identifier : identifier
        return ((kept ?? "") as NSString).intValue
    }

    /// The frames, counted from 0, that `value`, the Frame of Interest
    /// Description (0028,6022) of a file of `frames` frames, marks as key
    /// images: the numbers this application lists there. The attribute is free
    /// text for everybody else: a list with anything but a number marks none,
    /// and a frame the file does not have is left out.
    public static func keyFrames(in value: String?, frames: Int) -> [Int] {
        var marked: [Int] = []
        for item in (value ?? "").components(separatedBy: "\\") {
            guard let frame = Int(item.trimmingCharacters(in: .whitespaces)) else { return [] }
            if frame >= 0 && frame < max(1, frames) { marked.append(frame) }
        }
        return marked
    }

    /// The double-to-int conversion of the processor: toward zero, saturated
    /// at the bounds of Int32, NaN to 0.
    public static func cInt(_ value: Double) -> Int32 {
        if value.isNaN { return 0 }
        if value >= Double(Int32.max) { return Int32.max }
        if value <= Double(Int32.min) { return Int32.min }
        return Int32(value.rounded(.towardZero))
    }

    /// The cardiac phase of a Siemens cardiac series, from Scan Options: the
    /// one or two digits that follow "TP" at its start ("TP12", "TP3x"); -1
    /// when there are none.
    public static func cardiacTime(scanOptions: [UInt8]) -> Int {
        guard scanOptions.count >= 4, scanOptions[0] == UInt8(ascii: "T"), scanOptions[1] == UInt8(ascii: "P"),
              isDigit(scanOptions[2]) else { return -1 }
        let tens = Int(scanOptions[2] - UInt8(ascii: "0"))
        if isDigit(scanOptions[3]) { return tens * 10 + Int(scanOptions[3] - UInt8(ascii: "0")) }
        return tens
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    // MARK: - Localizers

    /// The modalities of the projection images, each of which the preferences
    /// can file as a series of its own or in one series of the study.
    public static let projectionModalities: Set<String> = ["MG", "CR", "DR", "DX", "RF"]

    /// Whether a single-frame image goes in the series of its study's
    /// localizers. LOCALIZER or REF in its Image Type says so. Its own Series
    /// Description says so too when it holds one of `names`, except in two
    /// cases where such a word names the exam ("bone survey"): a CT image whose
    /// Image Type states another kind in its third value, and a radiograph.
    public static func isLocalizer(modality: String?, imageType: [String], seriesDescription: String?, names: String?) -> Bool {
        if imageType.contains("LOCALIZER") || imageType.contains("REF") { return true }
        if let modality, projectionModalities.contains(modality) { return false }
        let kind = imageType.count > 2 ? imageType[2].trimmingCharacters(in: .whitespaces) : ""
        if modality == "CT", !kind.isEmpty, kind != "LOCALIZER" { return false }
        return holdsLocalizerName(seriesDescription, names: names)
    }

    /// Whether `text` holds one of `names`, separated by commas, whatever the
    /// case. The space around a name, which the preferences do not show, is not
    /// of it, and a name of nothing else is none.
    public static func holdsLocalizerName(_ text: String?, names: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        return (names?.components(separatedBy: ",") ?? []).contains { listed in
            let name = listed.trimmingCharacters(in: .whitespacesAndNewlines)
            return !name.isEmpty && (text as NSString).range(of: name, options: .caseInsensitive).location != NSNotFound
        }
    }

    /// What the import groups a file's series under, before the localizer and
    /// multiframe rules: the Series Instance UID (or the patient's name when
    /// there is none), then, in this order and each when it applies, the
    /// cardiac phase, the series number, the image type, the series
    /// description, the SOP class of a hidden image class and the echo time.
    public struct SeriesGrouping {
        public var seriesInstanceUID: String?
        public var patientName: String?
        /// -1 when the file states none.
        public var cardiacTime: Int = -1
        public var separateCardiac4D = false
        public var modality: String?
        public var seriesNumber: String?
        public var imageType: String?
        public var seriesDescription: String?
        public var useSeriesDescription = false
        /// The SOP class, when it is one of the hidden image classes.
        public var hiddenSOPClassUID: String?
        public var echoTime: String?
        public var splitMultiEchoMR = false

        public init() {}

        /// The grouping identifier, as the import has always built it.
        public var identifier: String? {
            identifier(record: nil)
        }

        /// Replaying the rule against a stored key can record the exact
        /// contributions without changing the identifier used for import.
        func identifier(record: ((SeriesGroupingEvidence.Rule, String) -> Void)?) -> String? {
            var identifier = seriesInstanceUID ?? patientName
            if cardiacTime != -1 && separateCardiac4D && modality != "SC" {
                identifier = String(format: "%@ %2.2d", describe(identifier), Int32(truncatingIfNeeded: cardiacTime))
                record?(.cardiac, String(cardiacTime))
            }
            if let seriesNumber {
                identifier = String(format: "%8.8d %@", (seriesNumber as NSString).intValue, describe(identifier))
                record?(.number, String((seriesNumber as NSString).intValue))
            }
            if let imageType, useSeriesDescription {
                identifier = "\(describe(identifier)) \(imageType)"
                record?(.imageType, imageType)
            }
            if let seriesDescription, useSeriesDescription {
                identifier = "\(describe(identifier)) \(seriesDescription)"
                record?(.description, seriesDescription)
            }
            if let hiddenSOPClassUID {
                identifier = "\(describe(identifier)) \(hiddenSOPClassUID)"
                record?(.sopClass, hiddenSOPClassUID)
            }
            if let echoTime, splitMultiEchoMR {
                identifier = "\(describe(identifier)) TE-\(echoTime)"
                record?(.echo, echoTime)
            }
            return identifier
        }

        /// A missing value in a format: "(null)", as %@ printed nil.
        private func describe(_ value: String?) -> String { value ?? "(null)" }
    }

    // MARK: - Multiframe series

    /// Where a frame of a multiframe file lies: its Image Position (Patient),
    /// three values, and the Image Orientation (Patient) that serves it, six.
    public struct FramePlane: Equatable, Sendable {
        public var position: [Double]
        public var orientation: [Double]

        public init(position: [Double], orientation: [Double]) {
            self.position = position
            self.orientation = orientation
        }
    }

    /// What the import reads of a multiframe file to decide its series: the
    /// class, the size, and the plane of each frame that states its position,
    /// in the order of the file.
    public struct MultiframeLayout: Equatable, Sendable {
        public var sopClassUID: String?
        public var columns: Int
        public var rows: Int
        public var frames: Int
        public var planes: [FramePlane]

        public init(sopClassUID: String?, columns: Int, rows: Int, frames: Int, planes: [FramePlane]) {
            self.sopClassUID = sopClassUID
            self.columns = columns
            self.rows = rows
            self.frames = frames
            self.planes = planes
        }
    }

    /// The classes whose multiframe files are volumes: each frame a slice,
    /// placed by the functional groups. An acquisition in time (a functional
    /// or a diffusion series, a dynamic one) may come as one such file per
    /// volume, all of one Series Instance UID. The legacy converted classes
    /// are single-frame images put in one file with the same functional
    /// groups, which the reading takes the planes from whatever the class.
    public static let volumeMultiframeSOPClasses: Set<String> = [
        "1.2.840.10008.5.1.4.1.1.4.1", // Enhanced MR Image Storage
        "1.2.840.10008.5.1.4.1.1.2.1", // Enhanced CT Image Storage
        "1.2.840.10008.5.1.4.1.1.130", // Enhanced PET Image Storage
        "1.2.840.10008.5.1.4.1.1.4.4", // Legacy Converted Enhanced MR Image Storage
        "1.2.840.10008.5.1.4.1.1.2.2", // Legacy Converted Enhanced CT Image Storage
        "1.2.840.10008.5.1.4.1.1.128.1", // Legacy Converted Enhanced PET Image Storage
    ]

    /// The parts of a millimetre and of a direction cosine that two files of
    /// one acquisition may differ by and still lie in the same place: a
    /// hundredth of a millimetre, a thousandth of a cosine.
    static let positionSteps = 100.0, orientationSteps = 1000.0

    /// The series key of a multiframe file as it has always been: the file
    /// alone, by its image identifier and its SOP Instance UID after the
    /// grouping. A database indexed before volumes shared a key holds every
    /// multiframe file under this one.
    public static func formerMultiframeSeriesKey(grouping: String?, imageID: String?, sopInstanceUID: String?) -> String {
        "\(grouping ?? "(null)")-\(imageID ?? "(null)")-\(sopInstanceUID ?? "(null)")"
    }

    /// The series key that the multiframe files of one volume geometry share,
    /// nil for a file that keeps a series of its own. A file shares when its
    /// class is one of `volumeMultiframeSOPClasses`, every frame states its
    /// position, one orientation serves every frame and no two frames have the
    /// same slice location: one volume, which another file of the same
    /// grouping, size and planes repeats at another time. A cine, a file of
    /// several planes or of several phases, a segmentation and any other class
    /// do not.
    ///
    /// The key is the grouping, "volume", columns x rows x frames, and sixteen
    /// hexadecimal digits: the FNV-1a hash, of 64 bits, of the orientation in
    /// thousandths and of the positions in hundredths of a millimetre, the
    /// positions in the order of their slice locations. The same on every run
    /// and processor.
    public static func volumeSeriesKey(grouping: String?, layout: MultiframeLayout) -> String? {
        guard let sopClassUID = layout.sopClassUID, volumeMultiframeSOPClasses.contains(sopClassUID),
              layout.frames > 1, layout.columns > 0, layout.rows > 0, layout.planes.count == layout.frames,
              let first = layout.planes.first, let orientation = steps(first.orientation, count: 6, orientationSteps)
        else { return nil }
        var slices: [(location: Int64, position: [Int64])] = []
        for plane in layout.planes {
            guard steps(plane.orientation, count: 6, orientationSteps) == orientation,
                  let position = steps(plane.position, count: 3, positionSteps),
                  let location = steps([sliceLocation(origin: plane.position, orientation: plane.orientation)],
                                       count: 1, positionSteps)
            else { return nil }
            slices.append((location[0], position))
        }
        slices.sort { $0.location < $1.location }
        for index in slices.indices.dropFirst() where slices[index].location == slices[index - 1].location { return nil }
        let geometry = ([orientation] + slices.map(\.position))
            .map { $0.map(String.init).joined(separator: " ") }.joined(separator: "|")
        return "\(grouping ?? "(null)")-volume-\(layout.columns)x\(layout.rows)x\(layout.frames)-\(stableHash(geometry))"
    }

    /// The series key of a multiframe file: the one its volume shares, or the
    /// file's own.
    public static func multiframeSeriesKey(grouping: String?, imageID: String?, sopInstanceUID: String?,
                                           layout: MultiframeLayout) -> String {
        volumeSeriesKey(grouping: grouping, layout: layout)
            ?? formerMultiframeSeriesKey(grouping: grouping, imageID: imageID, sopInstanceUID: sopInstanceUID)
    }

    /// `values` in whole steps, `perUnit` of them to one, rounded to the
    /// nearest; nil unless there are `count` of them, all finite and small
    /// enough to count.
    private static func steps(_ values: [Double], count: Int, _ perUnit: Double) -> [Int64]? {
        guard values.count == count else { return nil }
        var whole: [Int64] = []
        for value in values {
            let scaled = (value * perUnit).rounded(.toNearestOrAwayFromZero)
            guard scaled.isFinite, abs(scaled) < 1e15 else { return nil }
            whole.append(Int64(scaled))
        }
        return whole
    }

    /// The FNV-1a hash, of 64 bits, of the UTF-8 of `text`, as sixteen
    /// hexadecimal digits. Swift's own hash changes from run to run, and this
    /// one is stored.
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let digits = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }

    // MARK: - Pixels

    /// What is said of an object that declares a picture of `columns` x
    /// `rows`, from what the file carries; nil when nothing is wrong with it.
    public enum PixelData {
        /// The Pixel Data element is absent; what the object has instead.
        case absent(floatPixels: Bool, doubleFloatPixels: Bool, icon: (columns: UInt16, rows: UInt16)?)
        /// Native pixel data of `length` bytes.
        case native(length: UInt)
        /// Native OF/OD. Both the VR and the byte count must match the declared layout.
        case floating(bits: UInt16, length: UInt)
        /// Encapsulated pixel data, whose length says nothing.
        case encapsulated
    }

    /// The samples native pixel data stores per pixel, of the
    /// `samplesPerPixel` an object declares: two for YBR_FULL_422 and
    /// YBR_PARTIAL_422, whose chrominance is subsampled horizontally, so that
    /// two pixels are stored as Y Y Cb Cr (PS3.3 C.7.6.3.1.2) although three
    /// samples per pixel are declared; the declared number otherwise.
    public static func storedSamplesPerPixel(_ samplesPerPixel: Int, photometricInterpretation: String?) -> Int {
        guard samplesPerPixel == 3, let photometric = photometricInterpretation?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")).uppercased() else { return samplesPerPixel }
        return photometric == "YBR_FULL_422" || photometric == "YBR_PARTIAL_422" ? 2 : samplesPerPixel
    }

    /// OF/OD have no fragments or final byte of padding. Require the exact
    /// frame count even in a scanner that has only read the header.
    public static func floatingPixelDataProblem(columns: Int, rows: Int, frames: Int, samples: Int, allocated: Int,
                                                bits: Int, photometry: String?, length: UInt, complete: Bool) -> String? {
        guard (1...65535).contains(columns), (1...65535).contains(rows), allocated == bits,
              (bits == 32 || bits == 64), samples == 1, frames > 0, photometry == "MONOCHROME2", complete else {
            return "invalid floating point image layout"
        }
        let stride = UInt(columns) * UInt(rows) * UInt(bits / 8)
        guard length % stride == 0, length / stride == UInt(frames) else {
            return "floating point pixel data has \(length) bytes for \(frames) frames of \(stride) bytes"
        }
        return nil
    }

    /// The problem of a picture of `columns` x `rows`, whose samples are
    /// `bitsAllocated` bits and `samplesPerPixel` (each 0 when the file does
    /// not state it), laid out as `photometricInterpretation` says, in
    /// `frames` frames, carried as `pixels`.
    public static func pixelDataProblem(columns: UInt16, rows: UInt16, bitsAllocated: UInt16, samplesPerPixel: UInt16,
                                        photometricInterpretation: String? = nil,
                                        frames: Int, pixels: PixelData) -> String? {
        if rows == 0 || columns == 0 {
            return "it declares a picture of \(columns) x \(rows)"
        }
        switch pixels {
        case let .absent(floatPixels, doubleFloatPixels, icon):
            if floatPixels {
                return "its pixels are in Float Pixel Data (7fe0,0008) with an invalid or conflicting pixel layout"
            }
            if doubleFloatPixels {
                return "its pixels are in Double Float Pixel Data (7fe0,0009) with an invalid or conflicting pixel layout"
            }
            if let icon {
                return "its only picture is a \(icon.columns) x \(icon.rows) preview icon in "
                    + "Icon Image Sequence (0088,0200), not the \(columns) x \(rows) image it declares"
            }
            return "it carries no pixel data at all"
        case let .floating(bits, length):
            return floatingPixelDataProblem(columns: Int(columns), rows: Int(rows), frames: frames, samples: Int(samplesPerPixel),
                                            allocated: Int(bitsAllocated), bits: Int(bits), photometry: photometricInterpretation,
                                            length: length, complete: true)
        case .native(let length):
            if length == 0 { return "its pixel data is empty" }
            guard bitsAllocated > 0, samplesPerPixel > 0 else { return nil }
            let samples = storedSamplesPerPixel(Int(samplesPerPixel), photometricInterpretation: photometricInterpretation)
            let values = UInt64(rows) &* UInt64(columns) &* UInt64(samples) &* UInt64(truncatingIfNeeded: max(1, frames))
            // One bit per value is packed across pixels and frames with no
            // padding but at the very end (PS3.5 8.1.1), as binary
            // segmentations and overlays store it; wider values take whole bytes.
            let expected = bitsAllocated == 1 ? (values &+ 7) / 8 : values &* UInt64((Int(bitsAllocated) + 7) / 8)
            if UInt64(length) < expected {
                return "its pixel data is \(length) bytes where \(expected) are needed for \(columns)x\(rows)"
            }
            return nil
        case .encapsulated:
            return nil
        }
    }

    /// What a file has to fill the frames it declares.
    public enum FramePixels {
        /// Native pixel data of `length` bytes.
        case native(length: UInt)
        /// Encapsulated pixel data: its fragments without the offset table, and
        /// the bytes they take.
        case encapsulated(fragments: Int, length: UInt, transferSyntax: String?)
        /// No picture of a stated size, in a file of `fileLength` bytes.
        case none(fileLength: UInt)
    }

    /// How many frames of the `declared` a file can have, one at least: each
    /// becomes a row of the database, and a damaged Number of Frames can state
    /// two thousand million of them. An intact file has them all. The bits of
    /// the frames follow one another without padding (PS3.5 8.1.1).
    public static func storedFrames(declared: Int, columns: UInt16, rows: UInt16, bitsAllocated: UInt16, samplesPerPixel: UInt16,
                                    photometricInterpretation: String? = nil, pixels: FramePixels) -> Int {
        guard declared > 1 else { return declared }
        let limit: Int
        switch pixels {
        case let .native(length) where rows > 0 && columns > 0:
            let samples = storedSamplesPerPixel(Int(max(1, samplesPerPixel)), photometricInterpretation: photometricInterpretation)
            // Four 16-bit numbers: within 64 bits.
            let frame = UInt64(rows) * UInt64(columns) * UInt64(samples) * UInt64(max(1, bitsAllocated))
            limit = Int(clamping: min(UInt64(length), UInt64(UInt32.max)) * 8 / frame)
        case let .encapsulated(fragments, _, syntax) where hasAFragmentForEachFrame(syntax):
            limit = fragments
        case let .native(length), let .encapsulated(_, length, _), let .none(length):
            // A video is one stream, and an object without a picture has none:
            // its frames cannot be counted. The least a frame takes, coded or
            // described, is a few bytes; a number the bytes cannot hold says nothing.
            limit = UInt(declared) <= length / 8 ? declared : 1
        }
        return max(1, min(declared, limit))
    }

    /// The transfer syntaxes of still images, where a fragment holds bytes of
    /// one frame alone (PS3.5 A.4): RLE, JPEG and its successors, encapsulated
    /// uncompressed and deflated frames. In a video, a multi-component JPEG
    /// 2000 and a private syntax, one fragment can hold them all.
    private static func hasAFragmentForEachFrame(_ syntax: String?) -> Bool {
        let family = "1.2.840.10008.1.2.4."
        guard let syntax else { return false }
        if syntax.hasPrefix(family), let member = Int(syntax.dropFirst(family.count)) {
            return (50...91).contains(member) || (110...112).contains(member) || (201...203).contains(member)
        }
        return ["1.2.840.10008.1.2.5", "1.2.840.10008.1.2.1.98", "1.2.840.10008.1.2.8.1"].contains(syntax)
    }

    /// The problem of an object that declares no picture and is of none of the
    /// kinds the application shows.
    public static func undisplayableObjectProblem(sopClassUID: String) -> String {
        "it is a \(sopClassUID) object, which this application keeps but cannot display"
    }
}
