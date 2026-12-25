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
import CoreGraphics
import IsiXDICOMFile

/// Shared ROI/SEG model, identities, commands and DICOM SEG persistence.
/// Classic JSON interchange and archive identity keep their own
/// types; this type uses the same UID keys so a second patient-name matcher is
/// never introduced. Overlay in planar/MPR viewers is not implemented here.
/// Surface meshes are extracted by `HorosSEGSurface` from these masks.

public enum DicomSEGKind: String, Equatable {
    case binary = "BINARY"
    case fractional = "FRACTIONAL"
}

public enum DicomSEGDiagnosis: String, Equatable, Hashable, Error {
    case emptySegment = "empty-segment"
    case truncatedFrames = "truncated-frames"
    case missingReferencedSOP = "missing-referenced-sop"
    case incompatibleGeometry = "incompatible-geometry"
    case missingFrameOfReference = "missing-frame-of-reference"
    case unsupportedTransferSyntax = "unsupported-transfer-syntax"
    case notSegmentation = "not-segmentation"
    case silentBinarize = "fractional-requires-explicit-threshold"
    case notDICOM = "not-dicom"
    case invalidSourceReference = "invalid-source-reference"
    case invalidColor = "invalid-display-color"
    case valueTooLong = "value-too-long"
    case missingPixelSpacing = "missing-pixel-spacing"
    case missingSliceThickness = "missing-slice-thickness"
    case missingOrientation = "missing-orientation"
    case unevenGeometry = "frames-of-different-geometry"
    case unclosedSequence = "unclosed-sequence"

    /// What a person is told of it.
    public var message: String {
        switch self {
        case .valueTooLong:
            return NSLocalizedString("A value of the segmentation is too long to be written in DICOM.",
                                     comment: "Reason a DICOM segmentation cannot be written")
        case .missingPixelSpacing:
            return NSLocalizedString("The segmentation does not state its Pixel Spacing, or states it unreadably.",
                                     comment: "Reason a DICOM segmentation is refused; Pixel Spacing is the name of a DICOM attribute")
        case .missingSliceThickness:
            return NSLocalizedString("The segmentation does not state its Slice Thickness, or states it unreadably.",
                                     comment: "Reason a DICOM segmentation is refused; Slice Thickness is the name of a DICOM attribute")
        case .missingOrientation:
            return NSLocalizedString("The segmentation does not state its Image Orientation (Patient), or states it unreadably.",
                                     comment: "Reason a DICOM segmentation is refused; Image Orientation (Patient) is the name of a DICOM attribute")
        case .unevenGeometry:
            return NSLocalizedString("The frames of the segmentation differ in pixel spacing, slice thickness or orientation.",
                                     comment: "Reason a DICOM segmentation is refused")
        case .unclosedSequence:
            return NSLocalizedString("The segmentation is damaged or incomplete: a sequence in it has no end.",
                                     comment: "Reason a DICOM segmentation is refused; a sequence is a DICOM list of items")
        case .emptySegment:
            return NSLocalizedString("A segment of the segmentation has no marked voxel.",
                                     comment: "Reason a DICOM segmentation is refused")
        case .truncatedFrames:
            return NSLocalizedString("The segmentation is damaged or incomplete: some of its frames are missing.",
                                     comment: "Reason a DICOM segmentation is refused")
        case .missingReferencedSOP:
            return NSLocalizedString("The segmentation does not say which images it was made from.",
                                     comment: "Reason a DICOM segmentation is refused")
        case .incompatibleGeometry:
            return NSLocalizedString("The geometry of the segmentation is incomplete or cannot be used.",
                                     comment: "Reason a DICOM segmentation is refused")
        case .missingFrameOfReference:
            return NSLocalizedString("The segmentation does not state its Frame of Reference.",
                                     comment: "Reason a DICOM segmentation is refused")
        case .unsupportedTransferSyntax:
            return NSLocalizedString("The compression of the segmentation is not supported.",
                                     comment: "Reason a DICOM segmentation is refused")
        case .notSegmentation:
            return NSLocalizedString("The file is not a DICOM segmentation.",
                                     comment: "Reason a DICOM segmentation is refused")
        case .silentBinarize:
            return NSLocalizedString("A fractional SEG requires an explicit threshold before surface extraction.",
                                     comment: "Reason a DICOM segmentation is refused")
        case .notDICOM:
            return NSLocalizedString("The file is not DICOM.",
                                     comment: "Reason a DICOM segmentation is refused")
        case .invalidSourceReference:
            return NSLocalizedString("The segmentation has an invalid reference to a source image.",
                                     comment: "Reason a DICOM segmentation is refused")
        case .invalidColor:
            return NSLocalizedString("The segmentation has an invalid display color.",
                                     comment: "Reason a DICOM segmentation is refused")
        }
    }
}

extension DicomSEGDiagnosis: LocalizedError {
    public var errorDescription: String? { message }
}

/// An instance a segmentation was made from.
public struct DicomSEGSourceInstance: Equatable, Sendable {
    public var sopInstanceUID: String
    /// Empty when nothing states it.
    public var sopClassUID: String

    public init(sopInstanceUID: String, sopClassUID: String = "") {
        self.sopInstanceUID = sopInstanceUID
        self.sopClassUID = sopClassUID
    }

    /// CT Image Storage, which this application once wrote for every source.
    private static let ctImageStorage = "1.2.840.10008.5.1.4.1.1.2"

    /// The class of an instance of which a segmentation states `stated` and
    /// the instance itself, where it is known, `known`: the one stated, but
    /// for a CT Image Storage that may have been written without looking.
    static func sopClass(stated: String, known: String) -> String {
        known.isEmpty || !(stated.isEmpty || stated == ctImageStorage) ? stated : known
    }
}

/// A series a segmentation was made from, with the instances of it that the
/// segmentation names: an item of its Referenced Series Sequence (PS 3.3
/// C.12.2).
public struct DicomSEGSourceSeries: Equatable, Sendable {
    /// The series of the sources, which is never the segmentation's own.
    /// Empty when the object does not say which it is.
    public var seriesInstanceUID: String
    public var instances: [DicomSEGSourceInstance]

    public init(seriesInstanceUID: String, instances: [DicomSEGSourceInstance]) {
        self.seriesInstanceUID = seriesInstanceUID
        self.instances = instances
    }
}

public struct DicomSEGIdentity: Equatable {
    public var sopInstanceUID: String
    /// The series of the segmentation itself.
    public var seriesInstanceUID: String
    public var studyInstanceUID: String
    public var frameOfReferenceUID: String
    /// Every instance the segmentation was made from, whatever its series.
    public var sourceSOPInstanceUIDs: [String]
    /// The same instances by the series they are of, where that is known:
    /// one of `sourceSOPInstanceUIDs` that no series here holds is of a
    /// series nobody stated.
    public var sourceSeries: [DicomSEGSourceSeries] = []

    /// The sources by series, each instance with the series and the class
    /// that `origin` knows for it where the identity states none (see
    /// `DicomSEGSourceInstance.sopClass`). No series is taken from `origin`
    /// for an instance whose series is stated.
    public func namingSourceSeries(with origin: (String) -> DicomSEGSourceSeries?) -> [DicomSEGSourceSeries] {
        var named: [DicomSEGSourceSeries] = []
        func add(_ instance: DicomSEGSourceInstance, to series: String) {
            if let index = named.firstIndex(where: { $0.seriesInstanceUID == series }) {
                if !named[index].instances.contains(where: { $0.sopInstanceUID == instance.sopInstanceUID }) {
                    named[index].instances.append(instance)
                }
            } else {
                named.append(DicomSEGSourceSeries(seriesInstanceUID: series, instances: [instance]))
            }
        }
        var stated = Set<String>()
        for series in sourceSeries where !series.seriesInstanceUID.isEmpty {
            for instance in series.instances {
                var instance = instance
                instance.sopClassUID = DicomSEGSourceInstance.sopClass(
                    stated: instance.sopClassUID, known: origin(instance.sopInstanceUID)?.instances.first?.sopClassUID ?? "")
                add(instance, to: series.seriesInstanceUID)
                stated.insert(instance.sopInstanceUID)
            }
        }
        let unstated = sourceSeries.filter { $0.seriesInstanceUID.isEmpty }.flatMap(\.instances)
            + sourceSOPInstanceUIDs.map { DicomSEGSourceInstance(sopInstanceUID: $0) }
        for instance in unstated where !stated.contains(instance.sopInstanceUID) {
            let known = origin(instance.sopInstanceUID)
            var instance = instance
            instance.sopClassUID = DicomSEGSourceInstance.sopClass(
                stated: instance.sopClassUID, known: known?.instances.first?.sopClassUID ?? "")
            add(instance, to: known?.seriesInstanceUID ?? "")
            stated.insert(instance.sopInstanceUID)
        }
        return named
    }

    public static let jsonKeys = [
        "sopInstanceUID", "seriesInstanceUID", "studyInstanceUID",
        "frameOfReferenceUID", "frame"
    ]
}

/// What an object written here says of the patient and the study it is of,
/// which are those of the images it was made from, and of what made it.
public struct DicomSEGHeader: Equatable {
    /// A text attribute, by its tag, and whether every object has it, empty
    /// where it is not known (type 2 in PS 3.3).
    public struct Attribute: Sendable {
        public let tag: Int
        let vr: String
        let isRequired: Bool
    }
    /// What is repeated from the header of an image. The name, the identifier
    /// and the birth date are what a database tells patients apart by.
    public static let repeated = [
        Attribute(tag: 0x0008_0020, vr: "DA", isRequired: true),   // Study Date
        Attribute(tag: 0x0008_0030, vr: "TM", isRequired: true),   // Study Time
        Attribute(tag: 0x0008_0050, vr: "SH", isRequired: true),   // Accession Number
        Attribute(tag: 0x0008_0080, vr: "LO", isRequired: false),  // Institution Name
        Attribute(tag: 0x0008_0090, vr: "PN", isRequired: true),   // Referring Physician's Name
        Attribute(tag: 0x0008_1030, vr: "LO", isRequired: false),  // Study Description
        Attribute(tag: 0x0008_1050, vr: "PN", isRequired: false),  // Performing Physician's Name
        Attribute(tag: 0x0010_0010, vr: "PN", isRequired: true),   // Patient's Name
        Attribute(tag: 0x0010_0020, vr: "LO", isRequired: true),   // Patient ID
        Attribute(tag: 0x0010_0030, vr: "DA", isRequired: true),   // Patient's Birth Date
        Attribute(tag: 0x0010_0040, vr: "CS", isRequired: true),   // Patient's Sex
        Attribute(tag: 0x0010_1010, vr: "AS", isRequired: false),  // Patient's Age
        Attribute(tag: 0x0020_0010, vr: "SH", isRequired: true),   // Study ID
        Attribute(tag: 0x0020_1040, vr: "LO", isRequired: true)    // Position Reference Indicator
    ]

    /// The texts of `repeated`, by tag.
    public var values: [Int: String]
    public var seriesNumber: Int
    public var manufacturer = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "IsiX"
    public var softwareVersions = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    /// `value` gives the text an image has for a tag.
    public init(seriesNumber: Int = 1, value: (Int) -> String? = { _ in nil }) {
        values = Dictionary(uniqueKeysWithValues: Self.repeated.compactMap { attribute in
            value(attribute.tag).map { (attribute.tag, $0.trimmingCharacters(in: CharacterSet(charactersIn: " \0"))) }
        })
        self.seriesNumber = seriesNumber
    }

    /// The elements of an object made at `date`.
    func elements(date: Date) -> [DicomBinary.Element] {
        func now(_ format: String) -> String {
            // Local time, as a date and a time that state no offset are read.
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            return formatter.string(from: date)
        }
        let study = Self.repeated.compactMap { attribute -> DicomBinary.Element? in
            let text = values[attribute.tag] ?? ""
            if text.isEmpty && !attribute.isRequired { return nil }
            return DicomBinary.text(UInt16(attribute.tag >> 16), UInt16(attribute.tag & 0xFFFF), attribute.vr, text)
        }
        return study + [
            DicomBinary.is(0x0020, 0x0011, "\(seriesNumber)"),
            DicomBinary.is(0x0020, 0x0013, "1"),
            DicomBinary.text(0x0008, 0x0023, "DA", now("yyyyMMdd")),
            DicomBinary.text(0x0008, 0x0033, "TM", now("HHmmss")),
            DicomBinary.lo(0x0008, 0x0070, manufacturer),
            DicomBinary.lo(0x0008, 0x1090, manufacturer),
            DicomBinary.lo(0x0018, 0x1000, "1"),
            DicomBinary.lo(0x0018, 0x1020, softwareVersions)
        ]
    }
}

public struct DicomSEGGeometry: Equatable {
    public var rows: Int
    public var columns: Int
    public var frames: Int
    public var spacingRow: Double
    public var spacingCol: Double
    public var sliceThickness: Double
    public var origin: [Double]
    public var orientation: [Double]
    public var frameOfReferenceUID: String
    public var frameOrigins: [[Double]]
    /// The distance between the centres of consecutive slices (Spacing
    /// Between Slices), where the object states it.
    public var spacingBetweenSlices: Double? = nil

    public var voxelCount: Int { max(0, rows) * max(0, columns) * max(0, frames) }

    public func patientPoint(column i: Int, row j: Int, frame k: Int) -> [Double]? {
        guard orientation.count >= 6 else { return nil }
        let origin = frameOrigin(k)
        guard origin.count >= 3 else { return nil }
        let col = [orientation[0], orientation[1], orientation[2]]
        let rowC = [orientation[3], orientation[4], orientation[5]]
        return [
            origin[0] + Double(i) * spacingCol * col[0] + Double(j) * spacingRow * rowC[0],
            origin[1] + Double(i) * spacingCol * col[1] + Double(j) * spacingRow * rowC[1],
            origin[2] + Double(i) * spacingCol * col[2] + Double(j) * spacingRow * rowC[2]
        ]
    }

    public func frameOrigin(_ k: Int) -> [Double] {
        if k >= 0 && k < frameOrigins.count && frameOrigins[k].count >= 3 {
            return frameOrigins[k]
        }
        return origin
    }

    public func indexOfFrame(matchingOrigin candidate: [Double], tolerance: Double = 0.05) -> Int? {
        guard candidate.count >= 3 else { return nil }
        for (index, origin) in frameOrigins.enumerated() where origin.count >= 3 {
            let d = hypot(hypot(origin[0] - candidate[0], origin[1] - candidate[1]), origin[2] - candidate[2])
            if d <= tolerance { return index }
        }
        return nil
    }
}

/// A source image reference from a SEG functional group. DICOM frame numbers
/// are one-based; an empty list references the complete SOP instance.
public struct DicomSEGSourceReference: Equatable {
    public var sopInstanceUID: String
    public var sopClassUID: String
    public var frameNumbers: [Int]
}

public struct DicomSEGSegment: Equatable {
    public var number: UInt16
    public var label: String
    public var trackingUID: String
    /// Display color in sRGB. The codec converts to/from DICOM PCS CIELab.
    public var color: (r: Double, g: Double, b: Double)
    public var visible: Bool
    public var kind: DicomSEGKind
    public var algorithm: String
    public var provenance: String
    public var referencedSOPInstanceUIDs: [String]
    /// Planar frames in the order of the geometry's planes. Binary: 0/1. Fractional: 0...maximumFractionalValue.
    public var frames: [Data]
    public var maximumFractionalValue: UInt8
    public var frameReferences: [[DicomSEGSourceReference]] = []
    /// Preserve imported PCS, including colors outside the display gamut, until edited.
    public var originalDisplayColorPCS: [UInt16]? = nil
    /// Tracking ID, the text that goes with `trackingUID`; the label where the
    /// object states none.
    public var trackingID = ""
    /// The items of Segmented Property Category and Segmented Property Type
    /// Code Sequence of the object read, whole, with their modifiers; empty
    /// where it has none.
    var propertyCategory: [[DicomBinary.Element]] = []
    var propertyType: [[DicomBinary.Element]] = []

    public static func == (lhs: DicomSEGSegment, rhs: DicomSEGSegment) -> Bool {
        lhs.number == rhs.number
            && lhs.label == rhs.label
            && lhs.trackingUID == rhs.trackingUID
            && lhs.color.r == rhs.color.r && lhs.color.g == rhs.color.g && lhs.color.b == rhs.color.b
            && lhs.visible == rhs.visible
            && lhs.kind == rhs.kind
            && lhs.algorithm == rhs.algorithm
            && lhs.provenance == rhs.provenance
            && lhs.referencedSOPInstanceUIDs == rhs.referencedSOPInstanceUIDs
            && lhs.frames == rhs.frames
            && lhs.maximumFractionalValue == rhs.maximumFractionalValue
            && lhs.frameReferences == rhs.frameReferences
            && lhs.originalDisplayColorPCS == rhs.originalDisplayColorPCS
            && lhs.trackingID == rhs.trackingID
            && lhs.propertyCategory == rhs.propertyCategory
            && lhs.propertyType == rhs.propertyType
    }

    public var occupiedVoxels: Int {
        frames.reduce(0) { $0 + $1.reduce(0) { $0 + ($1 > 0 ? 1 : 0) } }
    }
}

public struct DicomSEGDocument: Equatable {
    public var identity: DicomSEGIdentity
    public var geometry: DicomSEGGeometry
    public var kind: DicomSEGKind
    public var segments: [DicomSEGSegment]
    public var diagnoses: [DicomSEGDiagnosis]
    public var sourceBytes: Data?
    /// What a fractional value means, PROBABILITY or OCCUPANCY (Segmentation
    /// Fractional Type, PS 3.3 C.8.20.2): as the object read states it.
    public var fractionalType = "PROBABILITY"
    /// SEG is never a scalar acquisition in preview.
    public var previewKind: String { "segmentation" }

    /// The type the object is written with, which is one for all its
    /// segments (Segmentation Type): FRACTIONAL while any segment holds
    /// fractions, BINARY once every one is a mask, whatever the document was
    /// when it was read. A document whose segments were all thresholded is a
    /// binary object.
    public var writtenKind: DicomSEGKind {
        segments.contains(where: { $0.kind == .fractional }) ? .fractional : .binary
    }

    /// The Maximum Fractional Value a fractional object is written with: that
    /// of its fractional segments, the first one's.
    public var writtenMaximumFractionalValue: UInt8 {
        max(1, segments.first(where: { $0.kind == .fractional })?.maximumFractionalValue ?? 255)
    }

    /// The frames of `segment` as a fractional object holds them, every value
    /// out of `writtenMaximumFractionalValue`. A mask among fractional
    /// segments is all there where it is there: its voxels take the maximum,
    /// which a reader takes for 1, where 1 written as it stands is the
    /// smallest fraction there is. Fractions out of another maximum are
    /// brought to this one.
    public func fractionalFrames(of segment: DicomSEGSegment) -> [Data] {
        let maximum = writtenMaximumFractionalValue
        if segment.kind == .binary {
            return segment.frames.map { Data($0.map { $0 > 0 ? maximum : 0 }) }
        }
        let own = max(1, segment.maximumFractionalValue)
        if own == maximum { return segment.frames }
        return segment.frames.map { Data($0.map { UInt8(min(255, (Int(min($0, own)) * Int(maximum) + Int(own) / 2) / Int(own))) }) }
    }
}

public enum DicomSEGCommand: Equatable {
    case setLabel(number: UInt16, from: String, to: String)
    case setColor(number: UInt16, from: (Double, Double, Double), to: (Double, Double, Double))
    case setVisibility(number: UInt16, from: Bool, to: Bool)
    case setOpacity(number: UInt16, from: Double, to: Double)
    case setMask(number: UInt16, from: [Data], to: [Data], explicit: Bool)
    case binarize(from: DicomSEGSegment, to: DicomSEGSegment)
    case duplicate(from: UInt16, created: DicomSEGSegment)
    case remove(index: Int, segment: DicomSEGSegment)

    public static func == (lhs: DicomSEGCommand, rhs: DicomSEGCommand) -> Bool {
        switch (lhs, rhs) {
        case let (.setLabel(n1, a1, b1), .setLabel(n2, a2, b2)):
            return n1 == n2 && a1 == a2 && b1 == b2
        case let (.setColor(n1, a1, b1), .setColor(n2, a2, b2)):
            return n1 == n2 && a1 == a2 && b1 == b2
        case let (.setVisibility(n1, a1, b1), .setVisibility(n2, a2, b2)):
            return n1 == n2 && a1 == a2 && b1 == b2
        case let (.setOpacity(n1, a1, b1), .setOpacity(n2, a2, b2)):
            return n1 == n2 && a1 == a2 && b1 == b2
        case let (.setMask(n1, a1, b1, e1), .setMask(n2, a2, b2, e2)):
            return n1 == n2 && a1 == a2 && b1 == b2 && e1 == e2
        case let (.binarize(a1, b1), .binarize(a2, b2)):
            return a1 == a2 && b1 == b2
        case let (.duplicate(a, s1), .duplicate(b, s2)):
            return a == b && s1 == s2
        case let (.remove(i1, s1), .remove(i2, s2)):
            return i1 == i2 && s1 == s2
        default:
            return false
        }
    }
}

@objc(HorosDicomSEGStore)
public final class DicomSEGStore: NSObject {
    public private(set) var document: DicomSEGDocument
    private var undoStack: [DicomSEGCommand] = []
    private var redoStack: [DicomSEGCommand] = []
    private var surfaceOpacities: [String: Double] = [:]

    public init(document: DicomSEGDocument, surfaceOpacities: [String: Double] = [:]) {
        self.document = document
        self.surfaceOpacities = surfaceOpacities.filter { $0.value.isFinite && (0...1).contains($0.value) }
        super.init()
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    @discardableResult
    public func setLabel(_ label: String, segment number: UInt16) -> Bool {
        guard let index = index(of: number) else { return false }
        let previous = document.segments[index].label
        apply(.setLabel(number: number, from: previous, to: label), record: true)
        return true
    }

    @discardableResult
    public func setColor(_ color: (Double, Double, Double), segment number: UInt16) -> Bool {
        guard let index = index(of: number) else { return false }
        let previous = document.segments[index].color
        apply(.setColor(number: number, from: (previous.r, previous.g, previous.b), to: color), record: true)
        return true
    }

    @discardableResult
    public func setVisibility(_ visible: Bool, segment number: UInt16) -> Bool {
        guard let index = index(of: number) else { return false }
        let previous = document.segments[index].visible
        apply(.setVisibility(number: number, from: previous, to: visible), record: true)
        return true
    }

    public func opacity(segment number: UInt16) -> Double {
        guard let index = index(of: number) else { return 1 }
        return surfaceOpacities[document.segments[index].trackingUID] ?? 1
    }

    @discardableResult
    public func setOpacity(_ opacity: Double, segment number: UInt16) -> Bool {
        guard index(of: number) != nil, opacity.isFinite else { return false }
        apply(.setOpacity(number: number, from: self.opacity(segment: number),
                          to: max(0, min(1, opacity))), record: true)
        return true
    }

    public func setMask(_ frames: [Data], segment number: UInt16, explicit: Bool) -> DicomSEGDiagnosis? {
        guard let index = index(of: number) else { return .emptySegment }
        let segment = document.segments[index]
        if segment.kind == .fractional && !explicit {
            return .silentBinarize
        }
        apply(.setMask(number: number, from: segment.frames, to: frames, explicit: explicit), record: true)
        return nil
    }

    public func binarize(segment number: UInt16, threshold: UInt8) -> DicomSEGDiagnosis? {
        guard let index = index(of: number) else { return .emptySegment }
        let segment = document.segments[index]
        var converted = segment
        converted.frames = segment.frames.map { frame in
            Data(frame.map { $0 >= threshold ? UInt8(1) : 0 })
        }
        converted.kind = .binary
        converted.provenance += "; thresholded at \(threshold)"
        apply(.binarize(from: segment, to: converted), record: true)
        return nil
    }

    public func duplicate(segment number: UInt16) -> UInt16? {
        guard let index = index(of: number) else { return nil }
        var copy = document.segments[index]
        let created = nextNumber()
        copy.number = created
        copy.trackingUID = DicomSEGCodec.makeUID()
        copy.trackingID = ""
        copy.label += " copy"
        copy.provenance = "duplicated from segment \(number) of \(document.identity.sopInstanceUID)"
        apply(.duplicate(from: number, created: copy), record: true)
        return created
    }

    @discardableResult
    public func remove(segment number: UInt16) -> Bool {
        guard let index = index(of: number) else { return false }
        let segment = document.segments[index]
        apply(.remove(index: index, segment: segment), record: true)
        return true
    }

    public func undo() -> Bool {
        guard let command = undoStack.popLast() else { return false }
        invert(command)
        redoStack.append(command)
        return true
    }

    public func redo() -> Bool {
        guard let command = redoStack.popLast() else { return false }
        apply(command, record: false)
        undoStack.append(command)
        return true
    }

    /// The document as an object of its own, in a series of its own, of the
    /// patient and the study `header` tells.
    public func exportDerived(header: DicomSEGHeader = DicomSEGHeader()) throws -> Data {
        var derived = document
        derived.identity.sopInstanceUID = DicomSEGCodec.makeUID()
        derived.identity.seriesInstanceUID = DicomSEGCodec.makeUID()
        derived.sourceBytes = nil
        for i in derived.segments.indices {
            // Numbered from 1 by 1 (PS 3.3 C.8.20.2), whatever was deleted.
            derived.segments[i].number = UInt16(i + 1)
            if derived.segments[i].algorithm == "MANUAL" { continue }
            derived.segments[i].algorithm = "SEMIAUTOMATIC"
            if !derived.segments[i].provenance.contains("derived from") {
                derived.segments[i].provenance = "derived from \(document.identity.sopInstanceUID); " + derived.segments[i].provenance
            }
        }
        return try DicomSEGCodec.encode(derived, header: header)
    }

    private func index(of number: UInt16) -> Int? {
        document.segments.firstIndex { $0.number == number }
    }

    private func nextNumber() -> UInt16 {
        (document.segments.map(\.number).max() ?? 0) + 1
    }

    private func apply(_ command: DicomSEGCommand, record: Bool) {
        switch command {
        case let .setLabel(number, _, to):
            if let i = index(of: number) { document.segments[i].label = to }
        case let .setColor(number, _, to):
            if let i = index(of: number) { document.segments[i].color = (to.0, to.1, to.2) }
        case let .setVisibility(number, _, to):
            if let i = index(of: number) { document.segments[i].visible = to }
        case let .setOpacity(number, _, to):
            if let i = index(of: number) { surfaceOpacities[document.segments[i].trackingUID] = to }
        case let .setMask(number, _, to, _):
            if let i = index(of: number) { document.segments[i].frames = to }
        case let .binarize(_, to):
            if let i = index(of: to.number) { document.segments[i] = to }
        case let .duplicate(source, created):
            surfaceOpacities[created.trackingUID] = opacity(segment: source)
            if document.segments.contains(where: { $0.number == created.number }) == false {
                document.segments.append(created)
            }
        case let .remove(_, segment):
            document.segments.removeAll { $0.number == segment.number }
        }
        if record {
            undoStack.append(command)
            redoStack.removeAll()
        }
    }

    private func invert(_ command: DicomSEGCommand) {
        switch command {
        case let .setLabel(number, from, _):
            if let i = index(of: number) { document.segments[i].label = from }
        case let .setColor(number, from, _):
            if let i = index(of: number) { document.segments[i].color = (from.0, from.1, from.2) }
        case let .setVisibility(number, from, _):
            if let i = index(of: number) { document.segments[i].visible = from }
        case let .setOpacity(number, from, _):
            if let i = index(of: number) { surfaceOpacities[document.segments[i].trackingUID] = from }
        case let .setMask(number, from, _, _):
            if let i = index(of: number) { document.segments[i].frames = from }
        case let .binarize(from, _):
            if let i = index(of: from.number) { document.segments[i] = from }
        case let .duplicate(_, created):
            document.segments.removeAll { $0.number == created.number }
        case let .remove(index, segment):
            let clamped = min(max(index, 0), document.segments.count)
            if document.segments.contains(where: { $0.number == segment.number }) == false {
                document.segments.insert(segment, at: clamped)
            }
        }
    }
}

public enum DicomSEGGeometryMap {
    public static func map(segment: DicomSEGSegment,
                            from source: DicomSEGGeometry,
                            onto destination: DicomSEGGeometry) -> Result<[Data], DicomSEGDiagnosis> {
        if source.frameOfReferenceUID.isEmpty || destination.frameOfReferenceUID.isEmpty {
            return .failure(.missingFrameOfReference)
        }
        if source.frameOfReferenceUID != destination.frameOfReferenceUID {
            return .failure(.incompatibleGeometry)
        }
        var output: [Data] = []
        for destFrame in 0..<destination.frames {
            var plane = Data(repeating: 0, count: destination.rows * destination.columns)
            for row in 0..<destination.rows {
                for column in 0..<destination.columns {
                    guard let patient = destination.patientPoint(column: column, row: row, frame: destFrame) else { continue }
                    if let sample = sample(segment: segment, source: source, patient: patient) {
                        plane[row * destination.columns + column] = sample
                    }
                }
            }
            output.append(plane)
        }
        return .success(output)
    }

    private static func sample(segment: DicomSEGSegment, source: DicomSEGGeometry, patient: [Double]) -> UInt8? {
        guard source.orientation.count >= 6, source.spacingCol != 0, source.spacingRow != 0 else { return nil }
        let col = [source.orientation[0], source.orientation[1], source.orientation[2]]
        let rowC = [source.orientation[3], source.orientation[4], source.orientation[5]]
        var best: (Int, Double)? = nil
        for (index, origin) in source.frameOrigins.enumerated() where origin.count >= 3 {
            let d = hypot(hypot(origin[0] - patient[0], origin[1] - patient[1]), origin[2] - patient[2])
            if best == nil || d < best!.1 { best = (index, d) }
        }
        guard let frame = best?.0, frame < segment.frames.count else { return nil }
        let origin = source.frameOrigin(frame)
        let dx = patient[0] - origin[0], dy = patient[1] - origin[1], dz = patient[2] - origin[2]
        let i = Int((dx * col[0] + dy * col[1] + dz * col[2]) / source.spacingCol + 0.5)
        let j = Int((dx * rowC[0] + dy * rowC[1] + dz * rowC[2]) / source.spacingRow + 0.5)
        guard i >= 0, j >= 0, i < source.columns, j < source.rows else { return nil }
        let bytes = segment.frames[frame]
        let offset = j * source.columns + i
        guard offset < bytes.count else { return nil }
        return bytes[offset]
    }
}

public enum DicomSEGCodec {
    public static let sopClassUID = "1.2.840.10008.5.1.4.1.1.66.4"
    public static let explicitLittleEndian = "1.2.840.10008.1.2.1"
    /// The owner of the private elements of a segment (PS 3.5 7.8.1), whose
    /// block holds in full, as Unlimited Text, what does not fit the Long
    /// String it goes in: the label and where the segment came from.
    static let privateCreator = "ISIX SEGMENT TEXT"
    private static let privateGroup: UInt16 = 0x0063
    private static let fullLabel: UInt16 = 0x01
    private static let fullProvenance: UInt16 = 0x02

    public static func makeUID() -> String {
        let millis = UInt64(Date().timeIntervalSince1970 * 1000)
        let random = UInt64.random(in: 1...999_999_999)
        return "2.25.\(millis).\(random)"
    }

    /// `goesOn` is told the part of the frames unpacked, from 0 to 1, and
    /// answers whether to go on; a decoding it stops gives no segment.
    public static func decode(_ data: Data, goesOn: (Double) -> Bool = { _ in true }) -> DicomSEGDocument {
        var diagnoses: [DicomSEGDiagnosis] = []
        guard data.count >= 132, data[128..<132] == Data("DICM".utf8) else {
            return emptyDocument(diagnoses: [.notDICOM])
        }
        let (elements, isClosed) = DicomBinary.dataSet(data)
        let metaLength = DicomBinary.data(elements, 0x0002, 0x0000)
        // Earlier local exports embedded the whole meta header in this UL.
        // Refuse that invalid format instead of reinterpreting its old bit order.
        if !metaLength.isEmpty && metaLength.count != 4 {
            return emptyDocument(diagnoses: [.notDICOM])
        }
        let ts = DicomBinary.string(elements, 0x0002, 0x0010)
        if !ts.isEmpty && ts != explicitLittleEndian {
            diagnoses.append(.unsupportedTransferSyntax)
        }
        // Everything after the sequence is unknown: what else would be found
        // missing is not missing from the object.
        if !isClosed {
            return emptyDocument(diagnoses: diagnoses + [.unclosedSequence])
        }
        let sopClass = DicomBinary.string(elements, 0x0008, 0x0016)
        if sopClass != sopClassUID {
            diagnoses.append(.notSegmentation)
        }
        let ownSeries = DicomBinary.string(elements, 0x0020, 0x000E)
        let sourceSeries = referencedSeries(elements, ownSeries: ownSeries)
        var sourceSOPs: [String] = []
        for uid in sourceSeries.flatMap(\.instances).map(\.sopInstanceUID) where !sourceSOPs.contains(uid) { sourceSOPs.append(uid) }
        var identity = DicomSEGIdentity(
            sopInstanceUID: DicomBinary.string(elements, 0x0008, 0x0018),
            seriesInstanceUID: ownSeries,
            studyInstanceUID: DicomBinary.string(elements, 0x0020, 0x000D),
            frameOfReferenceUID: DicomBinary.string(elements, 0x0020, 0x0052),
            sourceSOPInstanceUIDs: sourceSOPs,
            sourceSeries: sourceSeries
        )
        let rows = Int(DicomBinary.us(elements, 0x0028, 0x0010) ?? 0)
        let columns = Int(DicomBinary.us(elements, 0x0028, 0x0011) ?? 0)
        let pixelFrames = max(1, Int(DicomBinary.string(elements, 0x0028, 0x0008)) ?? 1)
        let kind = DicomBinary.string(elements, 0x0062, 0x0001) == "FRACTIONAL" ? DicomSEGKind.fractional : .binary
        let bits = Int(DicomBinary.us(elements, 0x0028, 0x0100) ?? (kind == .binary ? 1 : 8))
        let maxFrac = UInt8(min(255, DicomBinary.us(elements, 0x0062, 0x000E) ?? 255))
        let shared = DicomBinary.sequence(elements, 0x5200, 0x9229).first ?? []
        let perFrame = DicomBinary.sequence(elements, 0x5200, 0x9230)
        // Volumes and surfaces are measured with these: what the object does
        // not state is not made up, it is refused.
        func stated(_ macro: (UInt16, UInt16), _ attribute: (UInt16, UInt16), count: Int, missing: DicomSEGDiagnosis) -> [Double] {
            switch groupValue(shared: shared, perFrame: perFrame, macro: macro, attribute: attribute, count: count) {
            case .success(let values): return values
            case .failure(.unevenGeometry): diagnoses.append(.unevenGeometry)
            case .failure: diagnoses.append(missing)
            }
            return []
        }
        let pixelMeasures: (UInt16, UInt16) = (0x0028, 0x9110)
        let spacing = stated(pixelMeasures, (0x0028, 0x0030), count: 2, missing: .missingPixelSpacing)
        let thickness = stated(pixelMeasures, (0x0018, 0x0050), count: 1, missing: .missingSliceThickness)
        // An object need not state this one, and slices unevenly spaced have no
        // one value of it.
        let spacingBetweenSlices = try? groupValue(shared: shared, perFrame: perFrame, macro: pixelMeasures,
                                                   attribute: (0x0018, 0x0088), count: 1).get().first
        let orientation = stated((0x0020, 0x9116), (0x0020, 0x0037), count: 6, missing: .missingOrientation)
        var frameOrigins: [[Double]] = []
        var frameSegment: [UInt16] = []
        var frameSOPs: [String] = []
        var frameReferences: [[DicomSEGSourceReference]] = []
        for item in perFrame {
            let position = DicomBinary.sequence(item, 0x0020, 0x9113).first ?? []
            let origin = DicomBinary.doubles(DicomBinary.string(position, 0x0020, 0x0032)) ?? []
            frameOrigins.append(origin)
            let ident = DicomBinary.sequence(item, 0x0062, 0x000A).first ?? []
            frameSegment.append(DicomBinary.us(ident, 0x0062, 0x000B) ?? 1)
            let sources = DicomBinary.sequence(item, 0x0008, 0x9124).flatMap {
                DicomBinary.sequence($0, 0x0008, 0x2112)
            }
            let references = sources.map { source -> DicomSEGSourceReference in
                let uid = DicomBinary.string(source, 0x0008, 0x1155)
                let text = DicomBinary.string(source, 0x0008, 0x1160)
                let values = text.isEmpty ? [] : text.split(separator: "\\", omittingEmptySubsequences: false)
                let numbers = values.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                if uid.isEmpty || numbers.count != values.count || numbers.contains(where: { $0 < 1 }) {
                    diagnoses.append(.invalidSourceReference)
                }
                return DicomSEGSourceReference(sopInstanceUID: uid,
                    sopClassUID: DicomBinary.string(source, 0x0008, 0x1150), frameNumbers: numbers)
            }
            frameReferences.append(references)
            frameSOPs.append(references.first?.sopInstanceUID ?? "")
        }
        // An object that names no series for its sources still names the
        // sources, frame by frame: they are what it was made from.
        if identity.sourceSOPInstanceUIDs.isEmpty {
            for reference in frameReferences.flatMap({ $0 }) where !reference.sopInstanceUID.isEmpty
                && !identity.sourceSOPInstanceUIDs.contains(reference.sopInstanceUID) {
                identity.sourceSOPInstanceUIDs.append(reference.sopInstanceUID)
            }
        }
        if frameOrigins.isEmpty {
            frameOrigins = [Array(repeating: 0, count: 3)]
        }
        var spatialOrigins: [[Double]] = []
        for origin in frameOrigins {
            if !spatialOrigins.contains(where: { closeOrigin($0, origin) }) {
                spatialOrigins.append(origin)
            }
        }
        spatialOrigins = alongNormal(spatialOrigins, orientation: orientation)
        let geometry = DicomSEGGeometry(
            rows: rows, columns: columns, frames: spatialOrigins.count,
            spacingRow: spacing.first ?? 0,
            spacingCol: spacing.last ?? 0,
            sliceThickness: thickness.first ?? 0,
            origin: spatialOrigins.first ?? [0, 0, 0],
            orientation: orientation,
            frameOfReferenceUID: identity.frameOfReferenceUID,
            frameOrigins: spatialOrigins,
            spacingBetweenSlices: spacingBetweenSlices
        )
        let pixel = DicomBinary.data(elements, 0x7FE0, 0x0010)
        let emptyPlane = Data(repeating: 0, count: max(0, rows * columns))
        guard let unpacked = unpack(pixel, plane: emptyPlane, frames: pixelFrames, bits: bits, kind: kind, goesOn: goesOn) else {
            return emptyDocument(diagnoses: [.truncatedFrames])
        }
        if unpacked.truncated { diagnoses.append(.truncatedFrames) }
        if frameSOPs.contains(where: { $0.isEmpty }) && !identity.sourceSOPInstanceUIDs.isEmpty {
            diagnoses.append(.missingReferencedSOP)
        }
        var segments: [DicomSEGSegment] = []
        let characterSet = DicomBinary.string(elements, 0x0008, 0x0005)
        for item in DicomBinary.sequence(elements, 0x0062, 0x0002) {
            let number = DicomBinary.us(item, 0x0062, 0x0004) ?? 1
            let color = DicomBinary.usArray(item, 0x0062, 0x000D)
            var rgb: (Double, Double, Double) = (1, 0, 0)
            if !color.isEmpty {
                if let converted = DicomSEGColor.rgb(color) { rgb = converted }
                else { diagnoses.append(.invalidColor) }
            }
            var planes = Array(repeating: emptyPlane, count: spatialOrigins.count)
            var occupied = Array(repeating: false, count: spatialOrigins.count)
            var refs = Array(repeating: "", count: spatialOrigins.count)
            var sources = Array(repeating: [DicomSEGSourceReference](), count: spatialOrigins.count)
            for (index, assigned) in frameSegment.enumerated() where assigned == number {
                let origin = index < frameOrigins.count ? frameOrigins[index] : []
                let spatial = spatialOrigins.firstIndex(where: { closeOrigin($0, origin) }) ?? min(index, max(0, spatialOrigins.count - 1))
                if index < unpacked.frames.count {
                    planes[spatial] = unpacked.frames[index].plane
                    occupied[spatial] = unpacked.frames[index].occupied
                }
                if index < frameSOPs.count {
                    refs[spatial] = frameSOPs[index]
                    sources[spatial] = frameReferences[index]
                }
            }
            if !occupied.contains(true) {
                diagnoses.append(.emptySegment)
            }
            segments.append(DicomSEGSegment(
                number: number,
                label: wholeText(item, startingWith: 0x0005, fullLabel, characterSet),
                trackingUID: DicomBinary.string(item, 0x0062, 0x0021),
                color: rgb,
                visible: true,
                kind: kind,
                algorithm: DicomBinary.string(item, 0x0062, 0x0008),
                provenance: wholeText(item, startingWith: 0x0009, fullProvenance, characterSet),
                referencedSOPInstanceUIDs: refs,
                frames: planes,
                maximumFractionalValue: maxFrac,
                frameReferences: sources,
                originalDisplayColorPCS: color.isEmpty ? nil : color,
                trackingID: DicomBinary.text(item, 0x0062, 0x0020, characterSet),
                propertyCategory: DicomBinary.sequence(item, 0x0062, 0x0003).map { DicomBinary.inUTF8($0, characterSet) },
                propertyType: DicomBinary.sequence(item, 0x0062, 0x000F).map { DicomBinary.inUTF8($0, characterSet) }
            ))
        }
        if identity.frameOfReferenceUID.isEmpty {
            diagnoses.append(.missingFrameOfReference)
        }
        let fractionalType = DicomBinary.string(elements, 0x0062, 0x0010)
        return DicomSEGDocument(
            identity: identity,
            geometry: geometry,
            kind: kind,
            segments: segments,
            diagnoses: Array(Set(diagnoses)),
            sourceBytes: data,
            fractionalType: fractionalType.isEmpty ? "PROBABILITY" : fractionalType
        )
    }

    /// The `count` numbers of an attribute of a functional group macro, which
    /// an object states once for all its frames, in Shared Functional Groups,
    /// or in the item of each frame (PS 3.3 C.7.6.16). It fails with
    /// `incompatibleGeometry` when a frame has none, or has text that is not
    /// those numbers, and with `unevenGeometry` when frames differ: a volume of
    /// masks has one geometry.
    private static func groupValue(shared: [DicomBinary.Element], perFrame: [[DicomBinary.Element]], macro: (UInt16, UInt16),
                                   attribute: (UInt16, UInt16), count: Int) -> Result<[Double], DicomSEGDiagnosis> {
        func text(_ groups: [DicomBinary.Element]) -> String {
            DicomBinary.string(DicomBinary.sequence(groups, macro.0, macro.1).first ?? [], attribute.0, attribute.1)
        }
        let common = text(shared)
        let own = perFrame.map(text)
        if common.isEmpty && (own.isEmpty || own.contains("")) { return .failure(.incompatibleGeometry) }
        var found: [Double]?
        for text in [common] + own where !text.isEmpty {
            guard let values = DicomBinary.doubles(text), values.count == count else { return .failure(.incompatibleGeometry) }
            // Over the 512 columns of an image this is the 0.05 mm within
            // which two positions are one.
            if let found, zip(found, values).contains(where: { !(abs($0 - $1) <= 1e-4) }) { return .failure(.unevenGeometry) }
            found = found ?? values
        }
        return .success(found ?? [])
    }

    /// The planes in the order of their positions along their normal. An object
    /// with its frames grouped by segment, and none where a segment is empty,
    /// has them in the order its segments happen to reach them. Planes already
    /// in order, ascending or descending, stay as the file has them.
    private static func alongNormal(_ origins: [[Double]], orientation: [Double]) -> [[Double]] {
        guard orientation.count == 6, origins.allSatisfy({ $0.count == 3 }) else { return origins }
        let (r, c) = (orientation.prefix(3).map { $0 }, orientation.suffix(3).map { $0 })
        let normal = [r[1] * c[2] - r[2] * c[1], r[2] * c[0] - r[0] * c[2], r[0] * c[1] - r[1] * c[0]]
        let placed = origins.map { origin in (origin: origin, position: zip(origin, normal).reduce(0) { $0 + $1.0 * $1.1 }) }
        guard placed.allSatisfy(\.position.isFinite) else { return origins }
        let steps = zip(placed, placed.dropFirst()).map { $1.position - $0.position }
        if steps.allSatisfy({ $0 > 0 }) || steps.allSatisfy({ $0 < 0 }) { return origins }
        return placed.sorted { $0.position < $1.position }.map(\.origin)
    }

    /// Two positions this close, in mm, are one.
    static let positionTolerance = 0.05

    private static func closeOrigin(_ a: [Double], _ b: [Double]) -> Bool {
        guard a.count >= 3, b.count >= 3 else { return false }
        return hypot(hypot(a[0] - b[0], a[1] - b[1]), a[2] - b[2]) <= positionTolerance
    }

    /// The text of a segment whose start is the Long String (0062,`long`): the
    /// one in this application's private block, wherever the block was
    /// reserved, or the Long String itself without it. Another program may
    /// change the Long String and keep a private element it does not know,
    /// which is then no longer its text.
    private static func wholeText(_ item: [DicomBinary.Element], startingWith long: UInt16, _ element: UInt16,
                                  _ characterSet: String) -> String {
        let start = DicomBinary.text(item, 0x0062, long, characterSet)
        for block in UInt16(0x10)...0xFF where DicomBinary.string(item, privateGroup, block) == privateCreator {
            let whole = DicomBinary.text(item, privateGroup, block << 8 | element, characterSet)
            return whole.hasPrefix(start) ? whole : start
        }
        return start
    }

    /// A reference to a source states the class of the image: the one its
    /// frame states for it or else that of the identity's `sourceSeries`. An
    /// image whose class neither states is not referred to, as a reader may
    /// not take a class that is not the image's for it. With
    /// `namingUnclassedSources` it is, with an empty class, for this
    /// application to read back and never for a file.
    public static func encode(_ document: DicomSEGDocument, header: DicomSEGHeader = DicomSEGHeader(),
                              namingUnclassedSources: Bool = false) throws -> Data {
        guard let rows = UInt16(exactly: document.geometry.rows),
              let columns = UInt16(exactly: document.geometry.columns) else { throw DicomSEGDiagnosis.valueTooLong }
        // By what the segments hold now: see DicomSEGDocument.writtenKind.
        let kind = document.writtenKind
        let bits: UInt16 = kind == .binary ? 1 : 8
        var classes: [String: String] = [:]
        for reference in document.segments.flatMap(\.frameReferences).flatMap({ $0 }) where !reference.sopClassUID.isEmpty {
            classes[reference.sopInstanceUID] = classes[reference.sopInstanceUID] ?? reference.sopClassUID
        }
        for instance in document.identity.sourceSeries.flatMap(\.instances) where !instance.sopClassUID.isEmpty {
            classes[instance.sopInstanceUID] = instance.sopClassUID
        }
        /// The class to write for an instance; nil for one not to be named.
        func sopClass(_ stated: String, of instance: String) -> String? {
            stated.isEmpty ? classes[instance] ?? (namingUnclassedSources ? "" : nil) : stated
        }
        var frames: [(segment: Int, plane: Int, sources: [DicomSEGSourceReference])] = []
        var planes: [Data] = []
        for (position, segment) in document.segments.enumerated() {
            let written = kind == .fractional ? document.fractionalFrames(of: segment) : segment.frames
            let hasVoxels = written.contains { $0.contains { $0 != 0 } }
            for (index, plane) in written.enumerated() {
                let sop = index < segment.referencedSOPInstanceUIDs.count ? segment.referencedSOPInstanceUIDs[index] : (segment.referencedSOPInstanceUIDs.first ?? "")
                let sources = index < segment.frameReferences.count ? segment.frameReferences[index]
                    : (sop.isEmpty ? [] : [DicomSEGSourceReference(sopInstanceUID: sop, sopClassUID: "", frameNumbers: [])])
                // A plane that another segment reaches and this one does not:
                // the object read had no such frame, and none is written.
                if sources.isEmpty, hasVoxels, plane.allSatisfy({ $0 == 0 }) { continue }
                frames.append((position, index, sources.compactMap { source in
                    sopClass(source.sopClassUID, of: source.sopInstanceUID).map {
                        DicomSEGSourceReference(sopInstanceUID: source.sopInstanceUID, sopClassUID: $0, frameNumbers: source.frameNumbers)
                    }
                }))
                planes.append(plane)
            }
        }
        var pixel = kind == .binary
            ? packBinary(planes, rows: document.geometry.rows, columns: document.geometry.columns)
            : planes.reduce(into: Data()) { $0.append($1) }
        if pixel.count % 2 != 0 { pixel.append(0) }
        // The frames are arranged by segment and, within each, by plane.
        let reached = Set(frames.map(\.plane)).sorted()
        let rank = Dictionary(uniqueKeysWithValues: reached.enumerated().map { ($1, $0 + 1) })
        let frameItems = frames.map { frame in
            perFrameItem(origin: document.geometry.frameOrigin(frame.plane), segment: document.segments[frame.segment].number,
                         sources: frame.sources, indices: [frame.segment + 1, rank[frame.plane] ?? 1])
        }
        let dimensions = DicomBinary.ui(0x0020, 0x9164, makeUID())
        var dataset: [DicomBinary.Element] = [
            // Every text is written in UTF-8 (`DicomBinary.pad`).
            DicomBinary.cs(0x0008, 0x0005, "ISO_IR 192"),
            DicomBinary.ui(0x0008, 0x0016, sopClassUID),
            DicomBinary.ui(0x0008, 0x0018, document.identity.sopInstanceUID),
            DicomBinary.ui(0x0020, 0x000D, document.identity.studyInstanceUID),
            DicomBinary.ui(0x0020, 0x000E, document.identity.seriesInstanceUID),
            DicomBinary.ui(0x0020, 0x0052, document.geometry.frameOfReferenceUID),
            DicomBinary.cs(0x0008, 0x0060, "SEG"),
            DicomBinary.cs(0x0008, 0x0008, "DERIVED\\PRIMARY"),
            DicomBinary.cs(0x0028, 0x2110, "00"),
            DicomBinary.cs(0x0070, 0x0080, "SEGMENTATION"),
            DicomBinary.lo(0x0070, 0x0081, ""),
            DicomBinary.text(0x0070, 0x0084, "PN", ""),
            DicomBinary.sq(0x0020, 0x9221, [[dimensions]]),
            DicomBinary.sq(0x0020, 0x9222, [
                [dimensions, DicomBinary.at(0x0020, 0x9165, 0x0062, 0x000B), DicomBinary.at(0x0020, 0x9167, 0x0062, 0x000A)],
                [dimensions, DicomBinary.at(0x0020, 0x9165, 0x0020, 0x0032), DicomBinary.at(0x0020, 0x9167, 0x0020, 0x9113)]
            ]),
            DicomBinary.cs(0x0062, 0x0001, kind.rawValue),
            DicomBinary.us(0x0028, 0x0002, 1),
            DicomBinary.cs(0x0028, 0x0004, "MONOCHROME2"),
            DicomBinary.is(0x0028, 0x0008, "\(max(1, frameItems.count))"),
            DicomBinary.us(0x0028, 0x0010, rows),
            DicomBinary.us(0x0028, 0x0011, columns),
            DicomBinary.us(0x0028, 0x0100, bits),
            DicomBinary.us(0x0028, 0x0101, bits),
            DicomBinary.us(0x0028, 0x0102, bits == 1 ? 0 : 7),
            DicomBinary.us(0x0028, 0x0103, 0)
        ] + header.elements(date: Date())
        if kind == .fractional {
            dataset.append(DicomBinary.us(0x0062, 0x000E, UInt16(document.writtenMaximumFractionalValue)))
            dataset.append(DicomBinary.cs(0x0062, 0x0010, document.fractionalType == "OCCUPANCY" ? "OCCUPANCY" : "PROBABILITY"))
        }
        dataset.append(DicomBinary.sq(0x0062, 0x0002, try document.segments.map(segmentItem)))
        dataset.append(DicomBinary.sq(0x5200, 0x9229, [sharedItem(document.geometry)]))
        dataset.append(DicomBinary.sq(0x5200, 0x9230, frameItems))
        let referenced = referencedSeriesItems(document.identity, sopClass: sopClass)
        if !referenced.isEmpty {
            dataset.append(DicomBinary.sq(0x0008, 0x1115, referenced))
        }
        dataset.append(DicomBinary.ob(0x7FE0, 0x0010, pixel))
        return try DicomBinary.file(classUID: sopClassUID, instanceUID: document.identity.sopInstanceUID, dataset: dataset)
    }

    private static func emptyDocument(diagnoses: [DicomSEGDiagnosis]) -> DicomSEGDocument {
        DicomSEGDocument(
            identity: DicomSEGIdentity(sopInstanceUID: "", seriesInstanceUID: "", studyInstanceUID: "", frameOfReferenceUID: "", sourceSOPInstanceUIDs: []),
            geometry: DicomSEGGeometry(rows: 0, columns: 0, frames: 0, spacingRow: 1, spacingCol: 1, sliceThickness: 1, origin: [0, 0, 0], orientation: [1, 0, 0, 0, 1, 0], frameOfReferenceUID: "", frameOrigins: []),
            kind: .binary,
            segments: [],
            diagnoses: diagnoses,
            sourceBytes: nil
        )
    }

    /// The items of Referenced Series Sequence (0008,1115): the series the
    /// segmentation was made from and, under Referenced Instance Sequence
    /// (0008,114A), the instances of each.
    ///
    /// What this application wrote before listed the instances under
    /// Referenced Image Sequence (0008,1140), which is not an attribute of
    /// the item, and gave the segmentation's own series for theirs. Such an
    /// item is still read, its instances kept, and a series that is the
    /// segmentation's own is taken as not stated: no source is of it.
    private static func referencedSeries(_ elements: [DicomBinary.Element], ownSeries: String) -> [DicomSEGSourceSeries] {
        var all: [DicomSEGSourceSeries] = []
        for series in DicomBinary.sequence(elements, 0x0008, 0x1115) {
            var items = DicomBinary.sequence(series, 0x0008, 0x114A)
            if items.isEmpty { items = DicomBinary.sequence(series, 0x0008, 0x1140) }
            let instances = items.compactMap { item -> DicomSEGSourceInstance? in
                let uid = DicomBinary.string(item, 0x0008, 0x1155)
                return uid.isEmpty ? nil : DicomSEGSourceInstance(sopInstanceUID: uid, sopClassUID: DicomBinary.string(item, 0x0008, 0x1150))
            }
            if instances.isEmpty { continue }
            let uid = DicomBinary.string(series, 0x0020, 0x000E)
            all.append(DicomSEGSourceSeries(seriesInstanceUID: uid == ownSeries ? "" : uid, instances: instances))
        }
        return all
    }

    /// The frames of Pixel Data, a byte for each voxel, and whether each has
    /// any that is not zero; `plane` is an empty one, which every empty frame
    /// shares. Only the frames Pixel Data holds, the last one maybe in part, are
    /// made: Number of Frames is whatever the object says. Nil when `goesOn` stops it.
    private static func unpack(_ pixel: Data, plane empty: Data, frames: Int, bits: Int, kind: DicomSEGKind,
                               goesOn: (Double) -> Bool) -> (frames: [(plane: Data, occupied: Bool)], truncated: Bool)? {
        let plane = empty.count
        if plane == 0 { return ([], pixel.isEmpty) }
        let packed = kind == .binary && bits == 1
        let voxels = packed ? pixel.count * 8 : pixel.count
        let present = min(frames, (voxels + plane - 1) / plane)
        var out: [(plane: Data, occupied: Bool)] = []
        out.reserveCapacity(present)
        for frame in 0..<present {
            guard goesOn(Double(frame) / Double(present)) else { return nil }
            var unpacked = empty
            let start = frame * plane, count = min(plane, voxels - start)
            let occupied = pixel.withUnsafeBytes { source in
                packed ? isOccupied(bits: source, from: start, count: count)
                    : isOccupied(bytes: UnsafeRawBufferPointer(rebasing: source[start..<start + count]))
            }
            if occupied {
                pixel.withUnsafeBytes { source in
                    unpacked.withUnsafeMutableBytes { target in
                        if packed {
                            unpackBits(source, from: start, count: count, into: target)
                        } else {
                            target.copyMemory(from: UnsafeRawBufferPointer(rebasing: source[start..<start + count]))
                        }
                    }
                }
            }
            out.append((unpacked, occupied))
        }
        return (out, frames > voxels / plane)
    }

    private static func isOccupied(bytes: UnsafeRawBufferPointer) -> Bool {
        var index = 0
        while index + 8 <= bytes.count {
            if bytes.loadUnaligned(fromByteOffset: index, as: UInt64.self) != 0 { return true }
            index += 8
        }
        return bytes[index...].contains { $0 != 0 }
    }

    /// Whether any of the `count` bits from `start` on of `source`, LSB first, is set.
    private static func isOccupied(bits source: UnsafeRawBufferPointer, from start: Int, count: Int) -> Bool {
        guard count > 0 else { return false }
        let last = start + count - 1
        // The bits of the first and of the last byte that are of another frame.
        let head = UInt8(0xFF) << UInt8(start % 8), tail = UInt8(0xFF) >> UInt8(7 - last % 8)
        if start / 8 == last / 8 { return source[start / 8] & head & tail != 0 }
        return source[start / 8] & head != 0 || source[last / 8] & tail != 0
            || isOccupied(bytes: UnsafeRawBufferPointer(rebasing: source[(start / 8 + 1)..<(last / 8)]))
    }

    /// Writes the bits set among the `count` from `start` on of `source`, LSB
    /// first, as ones into `target`, which holds zeros. A frame need not begin
    /// at a byte: only the complete Pixel Data value is padded.
    private static func unpackBits(_ source: UnsafeRawBufferPointer, from start: Int, count: Int, into target: UnsafeMutableRawBufferPointer) {
        var index = 0
        while index < count {
            let bit = start + index, byte = source[bit / 8]
            if bit % 8 == 0 && index + 8 <= count {
                if byte != 0 {
                    // Bit n of the byte, alone in byte n of the word, then carried to its top bit.
                    let alone = (UInt64(byte) &* 0x0101_0101_0101_0101) & 0x8040_2010_0804_0201
                    let ones = ((alone &+ 0x7F7F_7F7F_7F7F_7F7F) >> 7) & 0x0101_0101_0101_0101
                    target.storeBytes(of: ones.littleEndian, toByteOffset: index, as: UInt64.self)
                }
                index += 8
            } else {
                target[index] = (byte >> UInt8(bit % 8)) & 1
                index += 1
            }
        }
    }

    /// DICOM binary frames form one LSB-first bit stream. Only the complete
    /// Pixel Data value is padded to an even byte length, never each frame.
    private static func packBinary(_ frames: [Data], rows: Int, columns: Int) -> Data {
        let count = rows * columns
        var packed = Data(repeating: 0, count: (count * frames.count + 7) / 8)
        for (frameIndex, frame) in frames.enumerated() {
            for i in 0..<min(count, frame.count) where frame[i] != 0 {
                let bit = frameIndex * count + i
                packed[bit / 8] |= 1 << (bit % 8)
            }
        }
        return packed
    }

    private static func segmentItem(_ segment: DicomSEGSegment) throws -> [DicomBinary.Element] {
        let color: [UInt16]
        if let original = segment.originalDisplayColorPCS, let rgb = DicomSEGColor.rgb(original),
           rgb.0 == segment.color.r, rgb.1 == segment.color.g, rgb.2 == segment.color.b {
            color = original
        } else { color = try DicomSEGColor.pcs(segment.color) }
        let label = longString(segment.label)
        // Only whole clauses of the provenance: half a list of vertices would
        // read as another outline.
        var clauses = segment.provenance.components(separatedBy: ";")
        while clauses.count > 1 && clauses.joined(separator: ";").unicodeScalars.count > longStringLimit { clauses.removeLast() }
        // It goes in Segment Algorithm Name, which a segment drawn by hand may
        // not have (PS 3.3 C.8.20.2): the private element alone tells its own.
        let algorithm = segment.algorithm.isEmpty ? "MANUAL" : segment.algorithm
        let provenance = algorithm == "MANUAL" ? "" : longString(clauses.joined(separator: ";"))
        var item = [
            DicomBinary.us(0x0062, 0x0004, segment.number),
            DicomBinary.lo(0x0062, 0x0005, label),
            DicomBinary.cs(0x0062, 0x0008, algorithm),
            DicomBinary.sq(0x0062, 0x0003, segment.propertyCategory.isEmpty ? [tissue] : segment.propertyCategory),
            DicomBinary.sq(0x0062, 0x000F, segment.propertyType.isEmpty ? [tissue] : segment.propertyType),
            DicomBinary.usArray(0x0062, 0x000D, color)
        ]
        if !provenance.isEmpty { item.append(DicomBinary.lo(0x0062, 0x0009, provenance)) }
        // Each of the two is there when the other is.
        if !segment.trackingUID.isEmpty {
            let name = segment.trackingID.isEmpty ? segment.label : segment.trackingID
            item.append(DicomBinary.ut(0x0062, 0x0020, name.isEmpty ? "Segment \(segment.number)" : name))
            item.append(DicomBinary.ui(0x0062, 0x0021, segment.trackingUID))
        }
        var full: [DicomBinary.Element] = []
        if label != segment.label { full.append(DicomBinary.ut(privateGroup, 0x1000 | fullLabel, segment.label)) }
        if provenance != segment.provenance { full.append(DicomBinary.ut(privateGroup, 0x1000 | fullProvenance, segment.provenance)) }
        if !full.isEmpty { item += [DicomBinary.lo(privateGroup, 0x0010, privateCreator)] + full }
        return item
    }

    private static func code(_ value: String, _ scheme: String, _ meaning: String) -> [DicomBinary.Element] {
        [DicomBinary.text(0x0008, 0x0100, "SH", value), DicomBinary.text(0x0008, 0x0102, "SH", scheme),
         DicomBinary.lo(0x0008, 0x0104, meaning)]
    }

    /// The category and the type of a segment of which nothing says what it is.
    private static let tissue = code("85756007", "SCT", "Tissue")

    /// The characters a value of Long String holds (PS 3.5 6.2).
    private static let longStringLimit = 64

    /// The start of `text` that a Long String holds, whole characters of it.
    private static func longString(_ text: String) -> String {
        guard text.unicodeScalars.count > longStringLimit else { return text }
        var start = "", length = 0
        for character in text {
            length += character.unicodeScalars.count
            if length > longStringLimit { break }
            start.append(character)
        }
        return start
    }

    private static func sharedItem(_ geometry: DicomSEGGeometry) -> [DicomBinary.Element] {
        let spacing = String(format: "%.6g\\%.6g", geometry.spacingRow, geometry.spacingCol)
        let orientation = geometry.orientation.prefix(6).map { String(format: "%.8g", $0) }.joined(separator: "\\")
        var measures = [
            DicomBinary.ds(0x0028, 0x0030, spacing),
            DicomBinary.ds(0x0018, 0x0050, String(format: "%.6g", geometry.sliceThickness))
        ]
        if let between = geometry.spacingBetweenSlices {
            measures.append(DicomBinary.ds(0x0018, 0x0088, String(format: "%.6g", between)))
        }
        return [
            DicomBinary.sq(0x0028, 0x9110, [measures]),
            DicomBinary.sq(0x0020, 0x9116, [[
                DicomBinary.ds(0x0020, 0x0037, orientation)
            ]])
        ]
    }

    private static func perFrameItem(origin: [Double], segment: UInt16, sources: [DicomSEGSourceReference],
                                     indices: [Int]) -> [DicomBinary.Element] {
        let position = origin.prefix(3).map { String(format: "%.8g", $0) }.joined(separator: "\\")
        var items: [DicomBinary.Element] = [
            DicomBinary.sq(0x0020, 0x9111, [[DicomBinary.ul(0x0020, 0x9157, indices.map { UInt32($0) })]]),
            DicomBinary.sq(0x0020, 0x9113, [[DicomBinary.ds(0x0020, 0x0032, position)]]),
            DicomBinary.sq(0x0062, 0x000A, [[DicomBinary.us(0x0062, 0x000B, segment)]])
        ]
        if !sources.isEmpty {
            items.append(DicomBinary.sq(0x0008, 0x9124, [[
                DicomBinary.sq(0x0008, 0x9215, [code("113076", "DCM", "Segmentation")]),
                DicomBinary.sq(0x0008, 0x2112, sources.map { source in
                    var fields = [DicomBinary.ui(0x0008, 0x1150, source.sopClassUID),
                                  DicomBinary.ui(0x0008, 0x1155, source.sopInstanceUID),
                                  DicomBinary.sq(0x0040, 0xA170, [code("121322", "DCM", "Source image for image processing operation")])]
                    if !source.frameNumbers.isEmpty {
                        fields.append(DicomBinary.is(0x0008, 0x1160,
                            source.frameNumbers.map(String.init).joined(separator: "\\")))
                    }
                    return fields
                })
            ]]))
        }
        return items
    }

    /// One item of Referenced Series Sequence for each series the sources
    /// are known to be of: its Series Instance UID and, under Referenced
    /// Instance Sequence (0008,114A), its instances with their classes
    /// (PS 3.3 C.12.2), which `sopClass` tells from the one stated and the
    /// instance: nil for an instance not to be named.
    ///
    /// The segmentation's own series is the source of nothing, and an
    /// instance whose series nobody stated has no item to go in: it stays
    /// named by the frames made from it, in their Source Image Sequence.
    private static func referencedSeriesItems(_ identity: DicomSEGIdentity,
                                              sopClass: (String, String) -> String?) -> [[DicomBinary.Element]] {
        identity.namingSourceSeries { _ in nil }
            .filter { !$0.seriesInstanceUID.isEmpty && $0.seriesInstanceUID != identity.seriesInstanceUID }
            .compactMap { series in
                let instances = series.instances.compactMap { instance in
                    sopClass(instance.sopClassUID, instance.sopInstanceUID).map {
                        [DicomBinary.ui(0x0008, 0x1150, $0), DicomBinary.ui(0x0008, 0x1155, instance.sopInstanceUID)]
                    }
                }
                return instances.isEmpty ? nil : [DicomBinary.sq(0x0008, 0x114A, instances),
                        DicomBinary.ui(0x0020, 0x000E, series.seriesInstanceUID)]
            }
    }
}

/// PS3.3 C.10.7.1.1 uses ICC PCS Lab (D50), not an unsigned RGB triplet.
/// CoreGraphics/ColorSync performs the profile conversion, including D50/D65
/// adaptation. Keep only DICOM's 16-bit packing rule here.
private enum DicomSEGColor {
    private static let lab = CGColorSpace(name: CGColorSpace.genericLab)
    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB)

    static func rgb(_ pcs: [UInt16]) -> (Double, Double, Double)? {
        guard pcs.count == 3, let lab, let srgb,
              let color = CGColor(colorSpace: lab, components: [
                CGFloat(pcs[0]) * 100 / 65535,
                CGFloat(pcs[1]) * 255 / 65535 - 128,
                CGFloat(pcs[2]) * 255 / 65535 - 128, 1]),
              let values = color.converted(to: srgb, intent: .relativeColorimetric, options: nil)?.components,
              values.count == 4, values.allSatisfy(\.isFinite) else { return nil }
        // PCS colors outside sRGB's gamut are clipped only for display.
        let rgb = values.prefix(3).map { Double(max(0, min(1, $0))) }
        return (rgb[0], rgb[1], rgb[2])
    }

    static func pcs(_ rgb: (r: Double, g: Double, b: Double)) throws -> [UInt16] {
        let components = [rgb.r, rgb.g, rgb.b]
        guard components.allSatisfy(\.isFinite), let srgb, let lab,
              let color = CGColor(colorSpace: srgb,
                components: components.map { CGFloat(max(0, min(1, $0))) } + [1]),
              let values = color.converted(to: lab, intent: .relativeColorimetric, options: nil)?.components,
              values.count == 4, values.allSatisfy(\.isFinite) else { throw DicomSEGDiagnosis.invalidColor }
        return [values[0] * 65535 / 100, (values[1] + 128) * 65535 / 255,
                (values[2] + 128) * 65535 / 255].map { UInt16(max(0, min(65535, $0)).rounded()) }
    }
}

enum DicomBinary {
    struct Element: Equatable {
        var group: UInt16
        var element: UInt16
        var vr: String
        var value: Data
        var items: [[Element]]
    }

    static func file(classUID: String, instanceUID: String, dataset: [Element]) throws -> Data {
        let metaBody = try encode([
            ob(0x0002, 0x0001, Data([0x00, 0x01])),
            ui(0x0002, 0x0002, classUID),
            ui(0x0002, 0x0003, instanceUID),
            ui(0x0002, 0x0010, DicomSEGCodec.explicitLittleEndian),
            ui(0x0002, 0x0012, "2.25.376")
        ])
        var length = Data()
        length.append(contentsOf: u16(0x0002))
        length.append(contentsOf: u16(0x0000))
        length.append(contentsOf: Array("UL".utf8))
        length.append(contentsOf: u16(4))
        length.append(contentsOf: u32(UInt32(metaBody.count)))
        length.append(metaBody)
        var file = Data(repeating: 0, count: 128)
        file.append(contentsOf: Array("DICM".utf8))
        file.append(length)
        file.append(try encode(dataset))
        return file
    }

    static func parse(_ data: Data) -> [Element] { dataSet(data).elements }

    /// The elements of a file, and whether every sequence and item of
    /// undefined length has the delimiter that ends it. Without one nothing
    /// tells what follows it from what it holds, and the elements are those
    /// before it.
    static func dataSet(_ data: Data) -> (elements: [Element], isClosed: Bool) {
        var offset = 132
        var elements: [Element] = []
        do {
            while let element = try readElement(data, offset: &offset, end: data.count) { elements.append(element) }
        } catch {
            return (elements, false)
        }
        return (elements, true)
    }

    /// What is ASCII whatever the character set: identifiers, codes, numbers.
    /// See `text` for the rest.
    static func string(_ elements: [Element], _ group: UInt16, _ element: UInt16) -> String {
        guard let bytes = elements.first(where: { $0.group == group && $0.element == element })?.value else { return "" }
        return String(data: bytes, encoding: .ascii)?.trimmingCharacters(in: CharacterSet(charactersIn: " \0")) ?? ""
    }

    /// A text a person wrote, in the character set the item states or, without
    /// one, in `characterSet`, the Specific Character Set of the data set.
    ///
    /// Bytes that are not text in it, or with none stated, are read as UTF-8,
    /// which this application wrote without stating it, and then as what
    /// `DICOMCharacterSet` takes an unstated one for: text is never dropped.
    static func text(_ elements: [Element], _ group: UInt16, _ element: UInt16, _ characterSet: String) -> String {
        let bytes = data(elements, group, element)
        if bytes.isEmpty { return "" }
        let own = string(elements, 0x0008, 0x0005)
        let stated = own.isEmpty ? characterSet : own
        var text = ""
        if !stated.isEmpty {
            let encodings = DICOMCharacterSet.encodings(forSpecificCharacterSet: stated)
            text = bytes.withUnsafeBytes {
                DICOMCharacterSet.string(withBytes: $0.bindMemory(to: CChar.self).baseAddress, length: UInt32($0.count), encodings: encodings)
            } ?? ""
        }
        if text.isEmpty {
            text = String(data: bytes, encoding: .utf8)
                ?? String(data: bytes, encoding: String.Encoding(rawValue: DICOMCharacterSet.encoding(forDICOMCharacterSet: nil)))
                ?? String(data: bytes, encoding: .isoLatin1) ?? ""
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
    }

    /// `elements`, of an object whose Specific Character Set is `characterSet`,
    /// for one written in UTF-8.
    static func inUTF8(_ elements: [Element], _ characterSet: String) -> [Element] {
        let own = string(elements, 0x0008, 0x0005)
        let stated = own.isEmpty ? characterSet : own
        return elements.filter { ($0.group, $0.element) != (0x0008, 0x0005) }.map { element in
            var element = element
            element.items = element.items.map { inUTF8($0, stated) }
            if ["LO", "LT", "PN", "SH", "ST", "UC", "UT"].contains(element.vr) {
                element.value = pad(text([element], element.group, element.element, stated))
            }
            return element
        }
    }

    static func data(_ elements: [Element], _ group: UInt16, _ element: UInt16) -> Data {
        elements.first(where: { $0.group == group && $0.element == element })?.value ?? Data()
    }

    static func us(_ elements: [Element], _ group: UInt16, _ element: UInt16) -> UInt16? {
        let bytes = data(elements, group, element)
        guard bytes.count >= 2 else { return nil }
        return UInt16(bytes[0]) | UInt16(bytes[1]) << 8
    }

    static func usArray(_ elements: [Element], _ group: UInt16, _ element: UInt16) -> [UInt16] {
        let bytes = data(elements, group, element)
        var values: [UInt16] = []
        var i = 0
        while i + 1 < bytes.count {
            values.append(UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)
            i += 2
        }
        return values
    }

    static func sequence(_ elements: [Element], _ group: UInt16, _ element: UInt16) -> [[Element]] {
        elements.first(where: { $0.group == group && $0.element == element })?.items ?? []
    }

    /// The numbers of a Decimal String, whose every value may be padded with
    /// spaces (PS 3.5 6.2); nil when one of them is not a number.
    static func doubles(_ text: String) -> [Double]? {
        var numbers: [Double] = []
        for value in text.split(separator: "\\", omittingEmptySubsequences: false) {
            guard let number = Double(value.trimmingCharacters(in: .whitespaces)) else { return nil }
            numbers.append(number)
        }
        return numbers
    }

    static func ui(_ g: UInt16, _ e: UInt16, _ value: String) -> Element { make(g, e, "UI", padUID(value)) }
    static func cs(_ g: UInt16, _ e: UInt16, _ value: String) -> Element { make(g, e, "CS", pad(value)) }
    static func lo(_ g: UInt16, _ e: UInt16, _ value: String) -> Element { make(g, e, "LO", pad(value)) }
    static func ut(_ g: UInt16, _ e: UInt16, _ value: String) -> Element { make(g, e, "UT", pad(value)) }
    static func ds(_ g: UInt16, _ e: UInt16, _ value: String) -> Element { make(g, e, "DS", pad(value)) }
    static func `is`(_ g: UInt16, _ e: UInt16, _ value: String) -> Element { make(g, e, "IS", pad(value)) }
    /// The one value `value` of a text attribute of the VR `vr`.
    static func text(_ g: UInt16, _ e: UInt16, _ vr: String, _ value: String) -> Element { make(g, e, vr, pad(value)) }
    static func ul(_ g: UInt16, _ e: UInt16, _ values: [UInt32]) -> Element { make(g, e, "UL", Data(values.flatMap { u32($0) })) }
    /// An attribute whose value is the tag (`group`,`element`).
    static func at(_ g: UInt16, _ e: UInt16, _ group: UInt16, _ element: UInt16) -> Element { make(g, e, "AT", Data(u16(group) + u16(element))) }
    static func ob(_ g: UInt16, _ e: UInt16, _ value: Data) -> Element { Element(group: g, element: e, vr: "OB", value: value, items: []) }
    static func us(_ g: UInt16, _ e: UInt16, _ value: UInt16) -> Element {
        var bytes = Data(count: 2)
        bytes[0] = UInt8(value & 0xff)
        bytes[1] = UInt8(value >> 8)
        return Element(group: g, element: e, vr: "US", value: bytes, items: [])
    }
    static func usArray(_ g: UInt16, _ e: UInt16, _ values: [UInt16]) -> Element {
        var bytes = Data()
        for value in values {
            bytes.append(UInt8(value & 0xff))
            bytes.append(UInt8(value >> 8))
        }
        return Element(group: g, element: e, vr: "US", value: bytes, items: [])
    }
    static func sq(_ g: UInt16, _ e: UInt16, _ items: [[Element]]) -> Element {
        Element(group: g, element: e, vr: "SQ", value: Data(), items: items)
    }

    private static func make(_ g: UInt16, _ e: UInt16, _ vr: String, _ value: Data) -> Element {
        Element(group: g, element: e, vr: vr, value: value, items: [])
    }

    private static func pad(_ text: String) -> Data {
        var data = Data(text.utf8)
        if data.count % 2 == 1 { data.append(0x20) }
        return data
    }

    private static func padUID(_ text: String) -> Data {
        var data = Data(text.utf8)
        if data.count % 2 == 1 { data.append(0x00) }
        return data
    }

    /// The elements of a data set or of an item, in the ascending order of
    /// their tags that PS 3.5 7.1 asks for, whatever order they were put
    /// together in. A value longer than the length field of its VR states is
    /// refused (`valueTooLong`).
    private static func encode(_ elements: [Element]) throws -> Data {
        var data = Data()
        let ordered = elements.enumerated().sorted {
            ($0.element.group, $0.element.element, $0.offset) < ($1.element.group, $1.element.element, $1.offset)
        }
        for (_, element) in ordered { data.append(try encode(element)) }
        return data
    }

    private static func encode(_ element: Element) throws -> Data {
        var data = Data()
        data.append(contentsOf: u16(element.group))
        data.append(contentsOf: u16(element.element))
        data.append(contentsOf: Array(element.vr.utf8))
        let long = ["OB", "OW", "SQ", "UN", "UT", "UC", "UR"].contains(element.vr)
        let payload: Data
        if element.vr == "SQ" {
            payload = try encodeSequence(element.items)
        } else {
            payload = element.value
        }
        if long {
            data.append(contentsOf: u16(0))
            data.append(contentsOf: u32(try length(payload)))
        } else {
            guard let short = UInt16(exactly: payload.count) else { throw DicomSEGDiagnosis.valueTooLong }
            data.append(contentsOf: u16(short))
        }
        data.append(payload)
        return data
    }

    /// The length of what a 32-bit length field introduces, all of whose bits
    /// set say an undefined length instead.
    private static func length(_ content: Data) throws -> UInt32 {
        guard let length = UInt32(exactly: content.count), length != .max else { throw DicomSEGDiagnosis.valueTooLong }
        return length
    }

    private static func encodeSequence(_ items: [[Element]]) throws -> Data {
        var data = Data()
        for item in items {
            let content = try encode(item)
            data.append(contentsOf: u16(0xFFFE))
            data.append(contentsOf: u16(0xE000))
            data.append(contentsOf: u32(try length(content)))
            data.append(content)
        }
        return data
    }

    private static func boundedEnd(_ offset: Int, _ length: Int, _ count: Int) -> Int? {
        guard offset >= 0, length >= 0, offset <= count else { return nil }
        let end = offset + length
        guard end >= offset else { return nil }
        return min(count, end)
    }

    private struct UnclosedSequence: Error {}
    /// The length of a sequence or an item that ends at its delimiter instead
    /// (PS 3.5 7.5.1 and 7.5.2).
    private static let undefinedLength = Int(UInt32.max)
    /// Far more sequences within sequences than an object has; a damaged file
    /// can have as many as it has bytes for.
    private static let deepest = 64

    /// The element at `offset`, which `end` bounds, that of the item it is in
    /// or of the file; nil where there is none.
    ///
    /// `isImplicit` is for what an element of unknown VR and undefined length
    /// holds, a sequence written without the VR of its elements (PS 3.5 6.2.2).
    private static func readElement(_ data: Data, offset: inout Int, end: Int, isImplicit: Bool = false,
                                    depth: Int = 0) throws -> Element? {
        guard offset + 8 <= end else { return nil }
        let group = u16(data, offset), element = u16(data, offset + 2)
        // A delimiter: of the item, for `readItems`, or of nothing.
        if group == 0xFFFE { return nil }
        offset += 4
        var vr = "UN"
        let length: Int
        if isImplicit {
            length = Int(u32(data, offset)); offset += 4
        } else {
            vr = String(data: data.subdata(in: offset..<offset + 2), encoding: .ascii) ?? "UN"
            offset += 2
            if ["OB", "OW", "SQ", "UN", "UT", "UC", "UR"].contains(vr) {
                guard offset + 6 <= end else { return nil }
                length = Int(u32(data, offset + 2)); offset += 6
            } else {
                length = Int(u16(data, offset)); offset += 2
            }
        }
        if vr == "SQ" || (vr == "UN" && length == undefinedLength) {
            let items = try readItems(data, offset: &offset, length: length, end: end, isImplicit: isImplicit || vr == "UN", depth: depth + 1)
            return Element(group: group, element: element, vr: vr, value: Data(), items: items)
        }
        guard let valueEnd = boundedEnd(offset, length, end) else { return nil }
        let value = data.subdata(in: offset..<valueEnd)
        offset = valueEnd
        return Element(group: group, element: element, vr: vr, value: value, items: [])
    }

    /// The items of a sequence whose value starts at `offset`, which is left
    /// after it.
    private static func readItems(_ data: Data, offset: inout Int, length: Int, end: Int, isImplicit: Bool,
                                  depth: Int) throws -> [[Element]] {
        guard depth <= deepest else { throw UnclosedSequence() }
        let isUndefined = length == undefinedLength
        let sequenceEnd = isUndefined ? end : min(end, offset + length)
        var items: [[Element]] = []
        while offset + 8 <= sequenceEnd {
            let tag = (u16(data, offset), u16(data, offset + 2))
            let itemLength = Int(u32(data, offset + 4))
            if tag == (0xFFFE, 0xE0DD) {
                offset = isUndefined ? offset + 8 : sequenceEnd
                return items
            }
            guard tag == (0xFFFE, 0xE000) else { break }
            offset += 8
            let isItemUndefined = itemLength == undefinedLength
            let itemEnd = isItemUndefined ? sequenceEnd : min(sequenceEnd, offset + itemLength)
            var item: [Element] = []
            while let element = try readElement(data, offset: &offset, end: itemEnd, isImplicit: isImplicit, depth: depth) {
                item.append(element)
            }
            if isItemUndefined {
                guard offset + 8 <= itemEnd, u16(data, offset) == 0xFFFE, u16(data, offset + 2) == 0xE00D else { throw UnclosedSequence() }
                offset += 8
            } else {
                offset = itemEnd
            }
            items.append(item)
        }
        if isUndefined { throw UnclosedSequence() }
        offset = sequenceEnd
        return items
    }

    private static func u16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8)] }
    private static func u32(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)]
    }
    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset + 1 < data.count else { return 0 }
        return UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }
    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset + 3 < data.count else { return 0 }
        return UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
    }
}
