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
import UniformTypeIdentifiers

/// The rules of turning image files (JPEG, PNG, TIFF, HEIC) into DICOM Secondary
/// Capture images and PDF files into DICOM Encapsulated PDF documents of an
/// existing study: which files are taken, how the new series and their
/// instances are numbered, and the attributes each object carries, built from
/// the study's patient and study values so that the database files the
/// objects under that study.
public enum StudyFileImport {

    /// What a file becomes.
    public enum Kind: Sendable, Equatable, Hashable {
        /// A Secondary Capture image, one per file, or per page of a TIFF.
        case image
        /// An Encapsulated PDF document, one per file.
        case pdf
    }

    /// The types of the files that become images. HEIC, the photos of a
    /// phone, and HEIF are apart: neither type conforms to the other.
    private static let imageTypes: [UTType] = [.jpeg, .png, .tiff, .heic, .heif]

    /// The types the file panel offers: the images and PDF.
    public static let acceptedTypes: [UTType] = imageTypes + [.pdf]

    /// The kind a file becomes, from the type its extension names; nil for
    /// any other file, a DICOM file or a folder name among them.
    public static func kind(ofPath path: String) -> Kind? {
        let fileExtension = (path as NSString).pathExtension
        guard !fileExtension.isEmpty, let type = UTType(filenameExtension: fileExtension) else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        if imageTypes.contains(where: { type.conforms(to: $0) }) { return .image }
        return nil
    }

    /// The files of a request, sorted as the Finder sorts their names, each
    /// once; `refused` keeps the files of no accepted kind.
    public struct Selection: Sendable, Equatable {
        public var images: [String] = []
        public var pdfs: [String] = []
        public var refused: [String] = []

        public init(images: [String] = [], pdfs: [String] = [], refused: [String] = []) {
            self.images = images
            self.pdfs = pdfs
            self.refused = refused
        }

        public var isEmpty: Bool { images.isEmpty && pdfs.isEmpty }
    }

    public static func selection(of paths: [String]) -> Selection {
        var seen = Set<String>()
        let unique = paths.filter { seen.insert($0).inserted }.sorted {
            let order = ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent)
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
        var selection = Selection()
        for path in unique {
            switch kind(ofPath: path) {
            case .image: selection.images.append(path)
            case .pdf: selection.pdfs.append(path)
            case nil: selection.refused.append(path)
            }
        }
        return selection
    }

    /// Whether files dropped on a study are converted into it: only when
    /// every one of them is an accepted image or PDF. Anything else (a DICOM
    /// file, a folder, a database, a mix) goes to the import as before.
    public static func convertsDrop(of paths: [String]) -> Bool {
        !paths.isEmpty && paths.allSatisfy { kind(ofPath: $0) != nil }
    }

    // MARK: - Numbering

    /// The numbers of `count` new series, ascending: each above every number
    /// the study has, so that the series come last in the study, which lists
    /// its series by number, and taken by no series of it. The app's own SR
    /// series (KeyObjectDocumentContent.ownSeriesNumbers) are not listed and
    /// do not count, and their numbers are left to them. An acquired series
    /// can be numbered in the thousands, as the reconstructions of some
    /// workstations are: only the highest number says where the study ends.
    public static func newSeriesNumbers(existing: [Int], count: Int) -> [Int] {
        let own = KeyObjectDocumentContent.ownSeriesNumbers
        var used = Set(existing)
        var next = max(existing.filter { !own.contains($0) }.max() ?? 0, 0) + 1
        var numbers: [Int] = []
        while numbers.count < count {
            if !used.contains(next) && !own.contains(next) {
                numbers.append(next)
                used.insert(next)
            }
            next += 1
        }
        return numbers
    }

    /// The description of the new series of a kind.
    public static func seriesDescription(of kind: Kind) -> String {
        switch kind {
        case .image: return "Imported images"
        case .pdf: return "Imported PDF"
        }
    }

    /// The title of the document made of `path`: its name without the extension.
    public static func documentTitle(ofPath path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    // MARK: - Attributes

    /// An attribute written in a converted object, by its tag (group << 16 |
    /// element). Text is UTF-8: the objects declare ISO_IR 192.
    public struct Attribute: Sendable, Equatable {
        public let tag: UInt32
        public let value: String

        public init(_ tag: UInt32, _ value: String) {
            self.tag = tag
            self.value = value
        }
    }

    /// A patient or study value the converted objects carry.
    public enum StudyField: CaseIterable, Sendable, Hashable {
        case patientName, patientID, patientBirthDate, patientSex
        case studyInstanceUID, studyID, studyDate, studyTime, accessionNumber, studyDescription, referringPhysicianName
        case institutionName, performingPhysicianName

        public var tag: UInt32 {
            switch self {
            case .patientName: return 0x0010_0010
            case .patientID: return 0x0010_0020
            case .patientBirthDate: return 0x0010_0030
            case .patientSex: return 0x0010_0040
            case .studyInstanceUID: return 0x0020_000d
            case .studyID: return 0x0020_0010
            case .studyDate: return 0x0008_0020
            case .studyTime: return 0x0008_0030
            case .accessionNumber: return 0x0008_0050
            case .studyDescription: return 0x0008_1030
            case .referringPhysicianName: return 0x0008_0090
            case .institutionName: return 0x0008_0080
            case .performingPhysicianName: return 0x0008_1050
            }
        }

        /// Whether the value says where and by whom the images were made, which
        /// may differ between the series of one study: it tells no study from
        /// another, and is written only when there is one (type 3).
        public var describesAcquisition: Bool { self == .institutionName || self == .performingPhysicianName }
    }

    /// The patient and study values of the study the files go into.
    public struct StudyValues: Sendable, Equatable {
        public private(set) var values: [StudyField: String]

        public init(_ values: [StudyField: String]) {
            self.values = values.filter { !$0.value.isEmpty }
        }

        public subscript(field: StudyField) -> String { values[field] ?? "" }

        /// A document confirmed against the database must not take a different
        /// identity from a source file. The browser capitalizes names and
        /// descriptions and displays name components with spaces. Preserve
        /// the original spelling on disk. Identifiers remain case sensitive.
        public func agreesWithPreview(_ preview: StudyValues) -> Bool {
            guard identifiesStudy, !self[.patientID].isEmpty else { return false }
            for field in StudyField.allCases where field != .studyTime && !field.describesAcquisition {
                let actual = self[field], displayed = preview[field]
                if actual.isEmpty || actual == displayed { continue }
                if field == .studyDescription && actual.lowercased() == displayed.lowercased() { continue }
                guard field == .patientName || field == .referringPhysicianName,
                      !displayed.isEmpty,
                      actual.lowercased().split(whereSeparator: { $0 == "^" || $0.isWhitespace }) ==
                      displayed.lowercased().split(whereSeparator: { $0 == "^" || $0.isWhitespace }) else { return false }
            }
            return true
        }

        /// The values of a DICOM file of the study (`source`, text as the
        /// file has it, the name with its components) over those of the
        /// study's record (`record`), which fill what the file lacks. The
        /// patient is the file's while the database files the study by it,
        /// and the record's after the study took another patient in the
        /// database alone (PatientUIDRule.documentPatient). The Study Instance
        /// UID is the record's: it names the study the files go into.
        ///
        /// - Parameter patientUID: the study's patient identifier.
        public static func merged(source: [StudyField: String], record: [StudyField: String], patientUID: String?,
                                  settings: ImportSettings) -> StudyValues {
            var merged: [StudyField: String] = [:]
            for field in StudyField.allCases {
                let first = field == .studyInstanceUID ? record[field] : source[field]
                let second = field == .studyInstanceUID ? source[field] : record[field]
                if let first, !first.isEmpty {
                    merged[field] = first
                } else if let second, !second.isEmpty {
                    merged[field] = second
                }
            }
            func patient(_ values: [StudyField: String]) -> PatientUIDRule.Patient {
                .init(name: values[.patientName], patientID: values[.patientID], birthDate: values[.patientBirthDate])
            }
            if let patient = PatientUIDRule.documentPatient(inFile: patient(merged), ofStudy: patient(record), studyUID: patientUID, settings: settings) {
                merged[.patientName] = patient.name
                merged[.patientID] = patient.patientID
                merged[.patientBirthDate] = patient.birthDate
            }
            return StudyValues(merged)
        }

        /// Whether the objects can be filed under a study: they need its UID.
        public var identifiesStudy: Bool { !self[.studyInstanceUID].isEmpty }
    }

    /// A new patient and study for the files, as typed in the sheet of File >
    /// Import > Import Images and PDFs as New Study…: the files make the study,
    /// which no other object names, with a study UID of its own.
    public struct NewStudy: Sendable, Equatable {
        public var patientName: String
        public var patientID: String
        /// The day of the study, and the time it is written with.
        public var studyDate: Date
        public var studyDescription: String

        public init(patientName: String, patientID: String, studyDate: Date, studyDescription: String) {
            self.patientName = patientName
            self.patientID = patientID
            self.studyDate = studyDate
            self.studyDescription = studyDescription
        }

        /// The most characters a value takes: the 64 of LO, and of each
        /// component group of PN.
        public static let maximumLength = 64

        /// `text` as an attribute writes it: without the spaces and lines
        /// around it, a backslash (which would split it into several values)
        /// written as a slash, and no longer than `maximumLength`.
        public static func cleaned(_ text: String) -> String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\\", with: "/")
                .components(separatedBy: .newlines).joined(separator: " ")
            return String(trimmed.prefix(maximumLength)).trimmingCharacters(in: .whitespaces)
        }

        /// Whether the files can make the study: the patient needs a name and
        /// an ID, which the database tells patients apart by.
        public var isComplete: Bool {
            !Self.cleaned(patientName).isEmpty && !Self.cleaned(patientID).isEmpty
        }

        /// The values the objects carry: the fields typed, the study's new
        /// UID, and its date and time in `timeZone`. What was not typed (birth
        /// date, sex, accession number, study ID, referring physician) is
        /// written empty, as type 2 asks. Nil until the fields are complete or
        /// without a UID.
        public func values(studyInstanceUID: String,
                           timeZone: TimeZone = DICOMDateTimeText.defaultTimeZone) -> StudyValues? {
            guard isComplete, !studyInstanceUID.isEmpty else { return nil }
            let when = StudyFileImport.dateAndTime(studyDate, timeZone: timeZone)
            return StudyValues([
                .patientName: Self.cleaned(patientName),
                .patientID: Self.cleaned(patientID),
                .studyInstanceUID: studyInstanceUID,
                .studyDate: when.date,
                .studyTime: when.time,
                .studyDescription: Self.cleaned(studyDescription),
            ])
        }
    }

    /// The new series an object belongs to.
    public struct Series: Sendable, Equatable {
        public let uid: String
        public let number: Int
        public let description: String

        public init(uid: String, number: Int, description: String) {
            self.uid = uid
            self.number = number
            self.description = description
        }
    }

    /// Secondary Capture Image Storage.
    public static let secondaryCaptureStorage = "1.2.840.10008.5.1.4.1.1.7"
    /// Encapsulated PDF Storage.
    public static let encapsulatedPDFStorage = "1.2.840.10008.5.1.4.1.1.104.1"

    /// A stable SOP Instance UID for retries of one document operation.
    public static func documentInstanceUID(for operation: UUID) -> String {
        let number = withUnsafeBytes(of: operation.uuid) {
            UInt128(bigEndian: $0.loadUnaligned(as: UInt128.self))
        }
        return "2.25.\(number)"
    }

    /// YYYYMMDD and HHMMSS of `date` in `timeZone`.
    static func dateAndTime(_ date: Date, timeZone: TimeZone) -> (date: String, time: String) {
        (DICOMDateTimeText.date(date, timeZone: timeZone),
         String(DICOMDateTimeText.time(date, fraction: false, timeZone: timeZone).prefix(6)))
    }

    /// The attributes of the object of kind `kind` numbered `instanceNumber`
    /// in `series`, made at `created`, for the study `study`: its SOP class,
    /// the patient and study modules from the study's values (type 2 values
    /// the study lacks are written empty), the series and the instance, and
    /// the conversion (a workstation, WSD). A PDF also carries its title,
    /// `documentTitle`. The pixel module of an image is imagePixelAttributes'.
    /// The SOP Instance UID is the writer's.
    ///
    /// The series and the content are of the conversion, too; but of the date
    /// and time of the study when `datedAsStudy`, as in the study the files
    /// make: an old film or report is of the day typed for it, and the database
    /// files an exam by the date of its content before that of its study. The
    /// conversion is then the creation of the instance.
    public static func attributes(of kind: Kind, study: StudyValues, series: Series, instanceNumber: Int,
                                  documentTitle: String, created: Date, datedAsStudy: Bool = false,
                                  timeZone: TimeZone = DICOMDateTimeText.defaultTimeZone) -> [Attribute] {
        let now = dateAndTime(created, timeZone: timeZone)
        let content = datedAsStudy ? (date: study[.studyDate], time: study[.studyTime]) : now
        var attributes = [
            Attribute(0x0008_0005, "ISO_IR 192"),
            Attribute(0x0008_0016, kind == .image ? secondaryCaptureStorage : encapsulatedPDFStorage),
            Attribute(0x0008_0060, kind == .image ? "OT" : "DOC"),
            Attribute(0x0008_0064, "WSD"),
            Attribute(0x0008_0070, "IsiX DICOM Viewer"),
        ]
        attributes += StudyField.allCases.filter { !$0.describesAcquisition || !study[$0].isEmpty }.map { Attribute($0.tag, study[$0]) }
        attributes += [
            Attribute(0x0020_000e, series.uid),
            Attribute(0x0020_0011, String(series.number)),
            Attribute(0x0008_103e, series.description),
            Attribute(0x0008_0021, content.date),
            Attribute(0x0008_0031, content.time),
            Attribute(0x0020_0013, String(instanceNumber)),
            Attribute(0x0008_0023, content.date),
            Attribute(0x0008_0033, content.time),
        ]
        if datedAsStudy {
            attributes += [
                Attribute(0x0008_0012, now.date), // Instance Creation Date
                Attribute(0x0008_0013, now.time), // Instance Creation Time
            ]
        }
        switch kind {
        case .image:
            attributes += [
                Attribute(0x0008_0008, "DERIVED\\SECONDARY"),
                Attribute(0x0018_1012, now.date), // Date of Secondary Capture
                Attribute(0x0018_1014, now.time), // Time of Secondary Capture
                Attribute(0x0020_0020, ""), // Patient Orientation, type 2: unknown
            ]
        case .pdf:
            attributes += [
                Attribute(0x0042_0010, documentTitle),
                // Burned In Annotation: nobody read the document, and it can name the patient.
                Attribute(0x0028_0301, "YES"),
            ]
        }
        return attributes
    }

    /// The largest number of rows or columns a DICOM image can say (US).
    public static let maximumImageSide = 65535

    /// Why an image of `width` × `height` cannot become a Secondary Capture,
    /// nil when it can.
    public static func imageRefusal(width: Int, height: Int) -> String? {
        if width <= 0 || height <= 0 { return "The image has no pixels." }
        if width > maximumImageSide || height > maximumImageSide {
            return "The image is larger than \(maximumImageSide) pixels on a side."
        }
        return nil
    }

    /// Where the pixels of an image as it is shown are in the pixels as its
    /// file stores them, by the Exif (and TIFF) orientation of the file: a
    /// camera stores the rows of its sensor and says how it was held, and an
    /// orientation of 2, 4, 5 or 7 is also a mirror image. The pixels are only
    /// put in another order, so that none changes its value.
    public struct ShownPixels: Sendable, Equatable {
        /// The size of the image as it is shown.
        public let width: Int
        public let height: Int
        /// The byte of the pixel shown at the top left, and the bytes from a
        /// pixel to the one shown at its right and to the one shown below it.
        public let first: Int
        public let nextColumn: Int
        public let nextRow: Int

        /// For `width` × `height` stored pixels, row by row, of
        /// `bytesPerPixel` in rows of `bytesPerRow`. No orientation, or one
        /// that does not exist, is 1: shown as stored.
        public init(orientation: Int?, width: Int, height: Int, bytesPerPixel: Int, bytesPerRow: Int) {
            let orientation = orientation ?? 1
            // From 5 on a stored row is shown as a column.
            let transposed = (5...8).contains(orientation)
            let fromLastColumn = [2, 3, 7, 8].contains(orientation)
            let fromLastRow = [3, 4, 6, 7].contains(orientation)
            let column = fromLastColumn ? -bytesPerPixel : bytesPerPixel
            let row = fromLastRow ? -bytesPerRow : bytesPerRow
            self.width = transposed ? height : width
            self.height = transposed ? width : height
            first = (fromLastColumn ? (width - 1) * bytesPerPixel : 0) + (fromLastRow ? (height - 1) * bytesPerRow : 0)
            nextColumn = transposed ? row : column
            nextRow = transposed ? column : row
        }
    }

    /// The pixel module of an image of 8-bit samples, `samplesPerPixel` 1
    /// (grey, MONOCHROME2) or 3 (RGB, colour by pixel), stored row by row
    /// from the top left.
    public static func imagePixelAttributes(width: Int, height: Int, samplesPerPixel: Int) -> [Attribute] {
        var attributes = [
            Attribute(0x0028_0002, String(samplesPerPixel)),
            Attribute(0x0028_0004, samplesPerPixel == 3 ? "RGB" : "MONOCHROME2"),
            Attribute(0x0028_0010, String(height)),
            Attribute(0x0028_0011, String(width)),
            Attribute(0x0028_0100, "8"),
            Attribute(0x0028_0101, "8"),
            Attribute(0x0028_0102, "7"),
            Attribute(0x0028_0103, "0"),
        ]
        if samplesPerPixel == 3 {
            attributes.append(Attribute(0x0028_0006, "0"))
        }
        return attributes
    }
}
