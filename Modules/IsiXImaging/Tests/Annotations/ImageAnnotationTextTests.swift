//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation
import Testing
@testable import IsiXImaging

/// The rules of the custom annotations and of the encapsulated documents on
/// their own. The comparison with the Objective-C they replaced is
/// tests/test-dcmpix-annotations-documents-rtstruct.py.
struct ImageAnnotationTextTests {
    private let templates: NSDictionary = [
        "CT": ["TopLeft": [], "sameAsDefault": 0],
        "MR": ["TopLeft": [], "sameAsDefault": 1],
        "PT": ["TopLeft": [], "sameAsDefault": "1"],
        "Default": ["MiddleLeft": [], "sameAsDefault": 0],
    ]

    @Test func aModalityHasItsOwnTemplateUnlessItIsTheDefaultOne() {
        #expect(ImageAnnotationText.template(forModality: "CT", in: templates)?.object(forKey: "TopLeft") != nil)
        for modality in ["MR", "PT", "US", nil] as [String?] {
            #expect(ImageAnnotationText.template(forModality: modality, in: templates)?.object(forKey: "MiddleLeft") != nil)
        }
        #expect(ImageAnnotationText.template(forModality: "CT", in: nil) == nil)
    }

    @Test func theRepetitionAndEchoTimesComeFromTheReadingToSixDigits() {
        #expect(ImageAnnotationText.readField(group: 0x18, element: 0x80) == .repetitionTime)
        #expect(ImageAnnotationText.readField(group: 0x18, element: 0x81) == .echoTime)
        #expect(ImageAnnotationText.readField(group: 0x10, element: 0x10) == nil)
        #expect(ImageAnnotationText.decimal(("2500.123456" as NSString).floatValue) == "2500.12")
        #expect(ImageAnnotationText.decimal(12.5) == "12.5")
    }

    @Test func valuesAreJoinedAndAnEmptyOneIsADash() {
        #expect(ImageAnnotationText.joined([]) == nil)
        #expect(ImageAnnotationText.joined(["0.703125", "0.703125"]) == "0.703125 / 0.703125")
        #expect(ImageAnnotationText.shown(nil) == ("-", false))
        #expect(ImageAnnotationText.shown("") == ("-", false))
        #expect(ImageAnnotationText.shown("AXIAL") == ("AXIAL", true))
    }

    @Test func manualTextIsFollowedByASpace() {
        #expect(ImageAnnotationText.manual(nil) == "- ")
        #expect(ImageAnnotationText.manual("") == "- ")
        #expect(ImageAnnotationText.manual("TR") == "TR ")
    }

    @Test func theSpecialFieldsAreKnownByEitherName() {
        let special = { ImageAnnotationText.special($0, localizedActualAge: "Idade", localizedAgeAtAcquisition: "Idade no exame") }
        #expect(special("Patient's Actual Age") == .actualAge)
        #expect(special("Idade") == .actualAge)
        #expect(special("Patient's Age At Acquisition") == .ageAtAcquisition)
        #expect(special("Idade no exame") == .ageAtAcquisition)
        #expect(special("Something else") == .other)
        #expect(special(nil) == .other)
    }

    @Test func theFieldsOfThePlaceAreKnownByTheirTags() {
        #expect(ImagePlaceField(group: 0x18, element: 0x50) == .sliceThickness)
        #expect(ImagePlaceField(group: 0x20, element: 0x13) == .instanceNumber)
        #expect(ImagePlaceField(group: 0x20, element: 0x32) == .imagePosition)
        #expect(ImagePlaceField(group: 0x20, element: 0x1041) == .sliceLocation)
        #expect(ImagePlaceField(group: 0x20, element: 0x37) == .imageOrientation)
        #expect(ImagePlaceField(group: 0x28, element: 0x30) == .pixelSpacing)
        #expect(ImagePlaceField(group: 0x18, element: 0x88) == .spacingBetweenSlices)
        #expect(ImagePlaceField(group: 0x28, element: 0x10) == .rows)
        #expect(ImagePlaceField(group: 0x28, element: 0x11) == .columns)
        #expect(ImagePlaceField(group: 0x10, element: 0x20) == nil)
    }

    @Test func aGeneratedImageTellsItsOwnPlaceOrNone() {
        let place = ImagePlace(thickness: 1.25, position: [-10.5, 0, 33], location: 33, orientation: [1, -1e-17, 0, 0, 0.6, -0.8, 0, 0.8, 0.6],
                               spacingX: 0.5, spacingY: 0.75, interval: -2.5, width: 512, height: 256)
        let none = ImagePlace(thickness: 0, position: [], location: 0, orientation: [], spacingX: 0, spacingY: 0, interval: 0, width: 0, height: 0)
        let thickness = AnnotationPlaceFields([1: .sliceThickness], hasOtherContent: false)
        #expect(thickness.line(["Thickness ", "5"], at: place) as? [String] == ["Thickness ", "1.25"])
        #expect(thickness.line(["Thickness ", "5"], at: nil) == nil)
        #expect(thickness.line(["Thickness ", "5"], at: none) == nil)
        let mixed = AnnotationPlaceFields([1: .imagePosition, 2: .sliceLocation, 3: .instanceNumber, 9: .sliceLocation], hasOtherContent: true)
        #expect(mixed.line(["ID", "1 / 2 / 3", "4", "12"], at: place) as? [String] == ["ID", "-10.5 / 0 / 33", "33", "-"])
        #expect(mixed.line(["ID", "1 / 2 / 3", "4", "12"], at: nil) as? [String] == ["ID", "-", "-", "-"])
        let grid = AnnotationPlaceFields([1: .imageOrientation, 2: .pixelSpacing, 3: .spacingBetweenSlices, 4: .rows, 5: .columns], hasOtherContent: true)
        let read = ["ID", "1 / 0 / 0 / 0 / 1 / 0", "1 / 1", "5", "64", "64"], empty = ["ID", "-", "-", "-", "-", "-"]
        #expect(grid.line(read, at: place) as? [String] == ["ID", "1 / 0 / 0 / 0 / 0.6 / -0.8", "0.75 / 0.5", "2.5", "256", "512"])
        #expect(grid.line(read, at: none) as? [String] == empty)
        #expect(grid.line(read, at: nil) as? [String] == empty)
    }

    @Test func anImageTurnedInItsPlaneTellsItsNewGrid() {
        let fields = AnnotationPlaceFields([1: .imagePosition, 2: .imageOrientation, 3: .pixelSpacing, 4: .rows, 5: .columns,
                                            6: .sliceThickness, 7: .instanceNumber, 8: .sliceLocation, 9: .spacingBetweenSlices, 12: .rows], hasOtherContent: true)
        let read = ["ID", "-10 / 0 / 33", "1 / 0 / 0 / 0 / 1 / 0", "0.75 / 0.5", "256", "512", "5", "9", "77", "4.5"]
        // A quarter turn clockwise of 512 x 256 pixels: the first is the one that was at the bottom left.
        let turned = ImagePlace(thickness: 1, position: [-10, 191.25, 33], location: 33, orientation: [0, -1, 0, 1, 1e-17, 0, 0, 0, 1],
                                spacingX: 0.75, spacingY: 0.5, interval: 0, width: 256, height: 512)
        let line = fields.line(read, turnedTo: turned)
        #expect(line as? [String] == ["ID", "-10 / 191.25 / 33", "0 / -1 / 0 / 1 / 0 / 0", "0.5 / 0.75", "512", "256", "5", "9", "77", "4.5"])
        // Turned back, but for the rounding, it reads as it did.
        let back = ImagePlace(thickness: 1, position: [-10, -2e-14, 33], location: 33, orientation: [1, -1e-17, 0, 0, 1, 0, 0, 0, 1],
                              spacingX: 0.5, spacingY: 0.75, interval: 0, width: 512, height: 256)
        #expect(fields.line(line, turnedTo: back) as? [String] == read)
        // What the file does not say is not made up from what the pixels are placed by.
        let unplaced = ["ID", "-", "-", "-", "256", "512", "-", "9", "-", "-"]
        #expect(fields.line(unplaced, turnedTo: turned) as? [String] == ["ID", "-", "-", "-", "512", "256", "-", "9", "-", "-"])
    }
}

struct EncapsulatedDocumentTests {
    @Test func theKindComesFromTheSOPClass() {
        let kind = { EncapsulatedDocument.kind(sopClassUID: $0, pdfStorage: "1.2.840.10008.5.1.4.1.1.104.1", cdaStorage: "1.2.840.10008.5.1.4.1.1.104.2") }
        #expect(kind("1.2.840.10008.5.1.4.1.1.104.1") == .pdf)
        #expect(kind("1.2.840.10008.5.1.4.1.1.104.2") == .cda)
        #expect(kind("1.2.840.10008.5.1.4.1.1.88.33") == .structuredReport)
        #expect(kind("1.2.840.10008.5.1.4.1.1.2") == .other)
        #expect(kind(nil) == .other)
    }

    private func writePDF(_ xml: String, pages: Int) -> Bool {
        let url = URL(fileURLWithPath: xml).appendingPathExtension("pdf")
        guard let context = CGContext(url as CFURL, mediaBox: nil, nil) else { return false }
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.fill(CGRect(x: 5, y: 5, width: 10, height: 10))
            context.endPDFPage()
        }
        context.closePDF()
        return true
    }

    @Test(arguments: [false, true])
    func reportPDFSeparatesDatabasesAndRevisions(reverse: Bool) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let a = root.appendingPathComponent("A/confidential.dcm")
        let b = root.appendingPathComponent("B/confidential.dcm")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        func store(_ file: URL, _ pages: UInt8) throws {
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([pages]).write(to: file, options: .atomic)
            try files.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        var conversions = 0
        func read(_ file: URL, pages: Int) throws -> String {
            let result = EncapsulatedDocument.reportPDF(of: file.path, in: root.path) { input, xml in
                conversions += 1
                #expect(!input.contains("confidential") && !xml.contains("confidential"))
                guard let count = try? Data(contentsOf: URL(fileURLWithPath: input)).first else { return false }
                return writePDF(xml, pages: Int(count))
            }
            let path = try #require(result)
            #expect(!path.contains("confidential"))
            #expect(CGPDFDocument(URL(fileURLWithPath: path) as CFURL)?.numberOfPages == pages)
            return path
        }
        try store(a, 1)
        try store(b, 2)
        let first = try read(reverse ? b : a, pages: reverse ? 2 : 1)
        let second = try read(reverse ? a : b, pages: reverse ? 1 : 2)
        #expect(first != second)
        let repeated = try read(a, pages: 1)
        #expect(repeated == (reverse ? second : first))
        #expect(conversions == 2)
        try store(b, 3)
        let replaced = try read(b, pages: 3)
        #expect(replaced != first && replaced != second)
        try store(b, 1)
        let sameContents = try read(b, pages: 1)
        #expect(sameContents != repeated)
        #expect(conversions == 4)
    }

    @Test func failedAndInterruptedReportsAreNeverPublished() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let file = root.appendingPathComponent("report.dcm")
        try Data([1]).write(to: file)
        let failed = EncapsulatedDocument.reportPDF(of: file.path, in: root.path) { _, xml in
            #expect(writePDF(xml, pages: 1))
            return false
        }
        #expect(failed == nil)
        let incomplete = EncapsulatedDocument.reportPDF(of: file.path, in: root.path) { _, xml in
            files.createFile(atPath: xml + ".pdf", contents: Data("%PDF-".utf8))
        }
        #expect(incomplete == nil)
        let changed = EncapsulatedDocument.reportPDF(of: file.path, in: root.path) { _, xml in
            try? Data([2]).write(to: file)
            return writePDF(xml, pages: 1)
        }
        #expect(changed == nil)
        let cache = root.appendingPathComponent("dicomsr_osirix")
        let remaining = try files.contentsOfDirectory(atPath: cache.path)
        #expect(remaining.isEmpty)
        let retry = EncapsulatedDocument.reportPDF(of: file.path, in: root.path) { _, xml in
            writePDF(xml, pages: 2)
        }
        #expect(retry != nil)
    }
}
