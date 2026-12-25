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
import Testing
import IsiXImaging
@testable import IsiXDICOMFile

@Suite struct SelectedFieldAnonymizationTests {

    typealias Rules = SelectedFieldAnonymization

    func facts(exists: Bool = false, pixel: Bool = false, vr: String = "", dictionary: String = "LO",
               policy: Int = 1) -> Rules.ElementFacts {
        Rules.ElementFacts(exists: exists, isPixelData: pixel, valueRepresentation: vr,
                           dictionaryValueRepresentation: dictionary, catalogPolicy: policy)
    }

    @Test func acceptsTheListedStorageClassesOnly() {
        #expect(Rules.isSupportedStorage("1.2.840.10008.5.1.4.1.1.2"))
        #expect(Rules.isSupportedStorage(Rules.directoryStorageClass))
        for refused in [nil, "", "1.2.840.10008.1.1", "1.2.3.4", "1.3.46.670589", "1.2.840.10008.5.1.4.1.1.2 "] {
            #expect(!Rules.isSupportedStorage(refused))
        }
        #expect(Rules.isSupportedStorage("1.2.840.10008.5.1.4.1.1.66.7"))
        #expect(Rules.formerStorageClasses.count == 66)
        #expect(Rules.formerStorageClasses.isSubset(of: Rules.supportedStorageClasses))
    }

    /// One file of a class the gate refuses leaves the whole selection without a copy.
    @Test func acceptsEveryClassTheAppImports() {
        let imported = DICOMSOPClass.defaultImageSyntaxes + DICOMSOPClass.structuredReportSyntaxes()
            + [DICOMSOPClass.keyObjectSelectionDocumentStorage()] + DICOMSOPClass.presentationStateSyntaxes()
            + DICOMSOPClass.radiotherapySyntaxes()
        #expect(imported.filter { !Rules.isSupportedStorage($0) } == [])
        // Tomosynthesis, Legacy Converted CT, Enhanced PET, OCT, parametric map, a 3D report, a colour state, an RT record.
        for suffix in ["13.1.3", "2.2", "130", "77.1.5.4", "30", "88.34", "11.2", "481.4"] {
            #expect(Rules.isSupportedStorage("1.2.840.10008.5.1.4.1.1." + suffix))
        }
    }

    /// What the application wrote of the patient beside the name and the ID.
    @Test func tellsTheIdentityTheSelectedFieldsLeave() {
        let name: UInt32 = 0x0010_0010, id: UInt32 = 0x0010_0020, sex: UInt32 = 0x0010_0040
        let otherIDs: UInt32 = 0x0010_1000, otherNames: UInt32 = 0x0010_1001, studyComments: UInt32 = 0x0032_4000
        func left(_ selected: UInt32..., filled: UInt32...) -> [UInt32] { Rules.identityLeft(selected: Set(selected), isFilled: filled.contains) }
        #expect(left(name, id, sex, filled: name, id, otherNames, otherIDs) == [otherIDs, otherNames])
        #expect(left(name, filled: studyComments, 0x0020_4000, 0x0010_1002) == [0x0010_1002, studyComments, 0x0020_4000])
        #expect(left(id, otherIDs, filled: otherIDs, otherNames) == [otherNames])
        // Selected, empty or absent, there is nothing to ask.
        #expect(left(name, otherIDs, otherNames, filled: otherIDs, otherNames).isEmpty)
        #expect(left(name, id, filled: name, id, 0x0008_0090).isEmpty)
        // The patient stays in the files: the user is not making them anonymous.
        #expect(left(sex, filled: name, id, otherIDs, otherNames, studyComments).isEmpty)
    }

    /// Without the identifier of its exam or series, a file goes to those of the patient's name.
    @Test func theIdentifiersOfTheExamAndTheSeriesAreNeverBlank() {
        let study: UInt32 = 0x0020_000d, series: UInt32 = 0x0020_000e, name: UInt32 = 0x0010_0010
        for tag in [study, series] {
            for exists in [true, false] {
                let uid = facts(exists: exists, vr: "UI", dictionary: "UI")
                #expect(Rules.replacement(for: tag, valueIsEmpty: true, facts: uid) == .refuse)
                #expect(Rules.replacement(for: tag, valueIsEmpty: false, facts: uid) == (exists ? .putIntoExisting : .insertText))
            }
            #expect(Rules.fieldsMissingValue([(name, "ANON"), (tag, "")]) == [tag])
            #expect(Rules.fieldsMissingValue([(tag, " \0")]) == [tag])
            #expect(Rules.fieldsMissingValue([(tag, "1.2.3")]).isEmpty)
        }
        #expect(Rules.fieldsMissingValue([(series, ""), (study, "")]) == [series, study])
        // The other fields may be blank, and a field that is not selected is nobody's business.
        #expect(Rules.fieldsMissingValue([(name, ""), (0x0020_0010, "")]).isEmpty)
        #expect(Rules.replacement(for: 0x0020_0052, valueIsEmpty: true, facts: facts(exists: true, vr: "UI", dictionary: "UI")) == .putIntoExisting)
    }

    @Test func tellsTheAppsOwnReports() {
        func own(_ storage: String?, document: Bool = false, _ description: String?) -> Bool {
            Rules.isOwnReport(storageClass: storage, hasEncapsulatedDocument: document, seriesDescription: description)
        }
        for storage in ["1.2.840.10008.5.1.4.1.1.88.11", "1.2.840.10008.5.1.4.1.1.88.33"] {
            for name in ["OsiriX ROI SR", "OsiriX Report SR", "OsiriX Annotations SR", "OsiriX WindowsState SR"] {
                #expect(own(storage, name))
            }
            #expect(own(storage, document: true, "Renamed"))
            #expect(own(storage, document: true, nil))
            #expect(!own(storage, "Measurements"))
            #expect(!own(storage, nil))
        }
        // An encapsulated PDF has a document and is not a structured report.
        #expect(!own("1.2.840.10008.5.1.4.1.1.104.1", document: true, "Report PDF"))
        #expect(!own("1.2.840.10008.5.1.4.1.1.2", "OsiriX ROI SR"))
        #expect(!own(nil, document: true, "OsiriX ROI SR"))
    }

    @Test func privateGroupsAndCreatorsAreDCMTKs() {
        #expect(Rules.isPrivate(group: 0x0009))
        #expect(!Rules.isPrivate(group: 0x0007))
        #expect(!Rules.isPrivate(group: 0xffff))
        #expect(!Rules.isPrivate(group: 0x0010))
        #expect(Rules.isPrivateCreator(0x0009_0010))
        #expect(Rules.isPrivateCreator(0x0009_00ff))
        #expect(!Rules.isPrivateCreator(0x0009_1010))
        #expect(!Rules.isPrivateCreator(0x0009_000f))
        #expect(Rules.tagText(0x0010_0010) == "(0010,0010)")
        #expect(Rules.tagText(0x7fe0_0010) == "(7FE0,0010)")
        #expect(Rules.outputName(for: "IM1.dcm") == "anon_IM1.dcm")
    }

    @Test func replacementsFollowTheCatalogPolicy() {
        // Below group 8 nothing is replaced.
        #expect(Rules.replacement(for: 0x0002_0010, valueIsEmpty: true, facts: facts(policy: 2)) == .refuse)
        // A private element is only emptied, and only when present.
        #expect(Rules.replacement(for: 0x0009_1010, valueIsEmpty: true, facts: facts(exists: true, vr: "SQ")) == .clearExisting)
        #expect(Rules.replacement(for: 0x0009_1010, valueIsEmpty: false, facts: facts(exists: true)) == .refuse)
        #expect(Rules.replacement(for: 0x0009_1010, valueIsEmpty: true, facts: facts()) == .refuse)
        // A private creator is text, as LO.
        #expect(Rules.replacement(for: 0x0009_0010, valueIsEmpty: false, facts: facts(dictionary: "UN", policy: 0)) == .insertText)
        // Not in the catalog.
        #expect(Rules.replacement(for: 0x0010_0010, valueIsEmpty: false, facts: facts(policy: 0)) == .refuse)
        // An empty sequence only.
        #expect(Rules.replacement(for: 0x0008_1110, valueIsEmpty: true, facts: facts(policy: 3)) == .insertEmptySequence)
        #expect(Rules.replacement(for: 0x0008_1110, valueIsEmpty: false, facts: facts(policy: 3)) == .refuse)
        // Empty only.
        #expect(Rules.replacement(for: 0x7fe0_0010, valueIsEmpty: true,
                                  facts: facts(exists: true, pixel: true, vr: "OW", dictionary: "ox", policy: 2)) == .emptyPixelData)
        #expect(Rules.replacement(for: 0x0008_0000, valueIsEmpty: true, facts: facts(exists: true, vr: "UL", policy: 2)) == .clearExisting)
        #expect(Rules.replacement(for: 0x0008_0000, valueIsEmpty: true, facts: facts(dictionary: "UL", policy: 2)) == .insertEmpty)
        #expect(Rules.replacement(for: 0x0008_0000, valueIsEmpty: true, facts: facts(dictionary: "UN", policy: 2)) == .refuse)
        #expect(Rules.replacement(for: 0x0008_0000, valueIsEmpty: true, facts: facts(dictionary: "??", policy: 2)) == .refuse)
        #expect(Rules.replacement(for: 0x0008_0000, valueIsEmpty: false, facts: facts(dictionary: "UL", policy: 2)) == .refuse)
        // Text.
        #expect(Rules.replacement(for: 0x0010_0010, valueIsEmpty: false, facts: facts(exists: true, vr: "PN", dictionary: "PN")) == .putIntoExisting)
        #expect(Rules.replacement(for: 0x0010_0010, valueIsEmpty: false, facts: facts(dictionary: "PN")) == .insertText)
        #expect(Rules.replacement(for: 0x0010_0010, valueIsEmpty: false, facts: facts(exists: true, vr: "OB", dictionary: "PN")) == .refuse)
        #expect(Rules.replacement(for: 0x0028_0010, valueIsEmpty: false, facts: facts(dictionary: "US")) == .refuse)
    }

    @Test func textIsPlannedBeforeAnyCharacterSet() {
        func plan(_ text: String, vr: String = "PN", creator: Bool = false, declaration: String = "") -> Rules.TextPlan {
            let units = Array(text.utf16)
            return Rules.textPlan(utf8: Array(text.utf8), utf16: units, valueRepresentation: vr, privateCreator: creator,
                                  declaration: Array(declaration.utf8), isASCII: text.allSatisfy(\.isASCII))
        }
        #expect(Rules.textPlan(utf8: nil, utf16: [UInt16](), valueRepresentation: "PN", privateCreator: false,
                               declaration: [], isASCII: true) == .refuse)
        #expect(plan("") == .empty)
        #expect(plan("A\u{0}B") == .refuse)
        #expect(plan("A\u{1b}B") == .refuse)
        #expect(plan("A\u{85}B") == .refuse)
        #expect(plan("Name") == .foundation(useFallback: true))
        #expect(plan("Name", vr: "CS") == .foundation(useFallback: false))
        #expect(plan("Name", creator: true, declaration: "ISO_IR 100") == .foundation(useFallback: false))
        #expect(plan("José", declaration: "ISO_IR 100") == .declared(codeExtensions: false))
        #expect(plan("Name", declaration: "\\ISO 2022 IR 87") == .declared(codeExtensions: true))
        #expect(plan("José", declaration: "ISO 2022 IR 100") == .refuse)
        #expect(Rules.conversionDelimiters("PN") == "\\^=")
        #expect(Rules.conversionDelimiters("LT") == "")
        #expect(Rules.conversionDelimiters("LO") == "\\")
    }
}

@Suite struct DicomDirExportRulesTests {

    @Test func indexesSourceFilesOnly() {
        #expect(DicomDirExportRules.indexes(relativePath: "IMAGES/IM1"))
        #expect(DicomDirExportRules.indexes(relativePath: "DICOMDIR.TXT"))
        #expect(!DicomDirExportRules.indexes(relativePath: "DICOMDIR"))
        #expect(!DicomDirExportRules.indexes(relativePath: "DICOMDIR.BAK"))
        #expect(!DicomDirExportRules.indexes(relativePath: "IMAGES/.DS_Store"))
        #expect(!DicomDirExportRules.indexes(relativePath: "IMAGES/._IM1"))
        #expect(!DicomDirExportRules.indexes(relativePath: ".horos-zip-1234/archive.zip"))
        #expect(DicomDirExportRules.indexes(relativePath: "IMAGES/.horos-zip-1234"))
    }
}

@Suite struct DICOMDateTimeTextTests {

    @Test func writesTheContainingSecondAndItsFraction() {
        let utc = TimeZone(identifier: "UTC")!
        // 2026-10-28 13:45:07.25 UTC.
        let date = Date(timeIntervalSince1970: 1_793_195_107.25)
        #expect(DICOMDateTimeText.date(date, timeZone: utc) == "20261028")
        #expect(DICOMDateTimeText.time(date, fraction: false, timeZone: utc) == "134507.000000")
        #expect(DICOMDateTimeText.time(date, fraction: true, timeZone: utc) == "134507.250000")
        #expect(DICOMDateTimeText.parseDate("20261028", timeZone: utc) == Date(timeIntervalSince1970: 1_793_145_600))
        #expect(DICOMDateTimeText.parseDate("20261028XYZ", timeZone: utc) == Date(timeIntervalSince1970: 1_793_145_600))
        #expect(DICOMDateTimeText.parseDate("20261328", timeZone: utc) == nil)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let januaryFirst = calendar.date(from: DateComponents(year: calendar.component(.year, from: Date()), month: 1, day: 1))
        #expect(DICOMDateTimeText.parseDate("", timeZone: utc) == januaryFirst)
        let late = Date(timeIntervalSince1970: 1_793_195_107.9999996)
        #expect(DICOMDateTimeText.time(late, fraction: false, timeZone: utc) == "134507.000000")
    }
}

@Suite struct SecondaryCaptureExportTests {

    typealias Export = SecondaryCaptureExport

    @Test func refusesWhatItCannotWrite() {
        #expect(Export.refusal(samplesPerPixel: 1, bitsPerSample: 16) == nil)
        #expect(Export.refusal(samplesPerPixel: 3, bitsPerSample: 8) == nil)
        #expect(Export.refusal(samplesPerPixel: 4, bitsPerSample: 8)?.contains("sample per pixel") == true)
        #expect(Export.refusal(samplesPerPixel: 3, bitsPerSample: 16)?.contains("only 8 bits") == true)
        #expect(Export.refusal(samplesPerPixel: 1, bitsPerSample: 12)?.contains("unknown bits") == true)
        #expect(Export.bitLayout(bitsPerSample: 16)! == (15, 16))
    }

    @Test func premultipliesAlpha() {
        let rgba: [UInt8] = [200, 100, 50, 255, 200, 100, 50, 128, 10, 20, 30, 0]
        var rgb = [UInt8](repeating: 0, count: 9)
        rgba.withUnsafeBufferPointer { source in
            rgb.withUnsafeMutableBufferPointer { target in
                Export.premultipliedRGB(rgba: source.baseAddress!, rgb: target.baseAddress!, width: 3, height: 1)
            }
        }
        #expect(rgb == [200, 100, 50, 100, 50, 25, 0, 0, 0])
    }

    @Test func squaresAndTurns() {
        #expect(Export.squarePixelHeight(height: 101, spacingX: 0.5, spacingY: 1) == 202)
        #expect(Export.squarePixelHeight(height: 101, spacingX: 1, spacingY: 0.7) == 70)
        // An axial image turned: its rows become columns.
        let plane = Export.turnedPlane(.init(orientation: [1, 0, 0, 0, 1, 0], position: [10, 20, 30]),
                                       width: 4, spacingX: 0.5, spacingY: 2)
        #expect(plane.position == [10, 28, 30])
        #expect(plane.orientation.map { ($0 * 1e6).rounded() / 1e6 } == [0, -1, 0, 1, 0, 0])
        let none = Export.turnedPlane(.init(orientation: [0, 0, 0, 0, 1, 0], position: [1, 2, 3]),
                                      width: 4, spacingX: 1, spacingY: 1)
        #expect(none.position == [1, 2, 3])
        // 2 x 3 pixels turned into 3 x 2.
        var pixels: [UInt16] = [1, 2, 3, 4, 5, 6]
        let turned = pixels.withUnsafeMutableBytes {
            Export.turnPixels($0.baseAddress!, width: 2, height: 3, bitsPerSample: 16, samplesPerPixel: 1)
        }
        #expect(turned)
        #expect(pixels == [4, 1, 5, 2, 6, 3])
    }

    @Test func listsTheImageAttributes() {
        let image = Export.Image(width: 64, height: 32, samplesPerPixel: 1, bitsPerSample: 16, isSigned: false,
                                 offset: -1024, slope: 1, windowWidth: 400, windowLevel: 40, spacingX: 0.5, spacingY: 0.5,
                                 sliceThickness: 2.5, orientation: [1, 0, 0, 0, 1, 0], position: [1, 2, 3],
                                 slicePosition: nil)
        let edits = Export.imageEdits(image, instanceNumber: 7, modalityAsSource: true, sourceModality: "CT")
        #expect(edits.first == .remove(0x0002_0002))
        #expect(edits.contains(.put(0x0020_0013, "7")))
        #expect(edits.contains(.put(0x0028_0030, "0.500000\\0.500000")))
        #expect(edits.contains(.put(0x0020_0037, "1.000000\\0.000000\\0.000000\\0.000000\\1.000000\\0.000000")))
        #expect(edits.contains(.put(0x0028_1052, "-1024")))
        #expect(edits.contains(.put(0x0028_1054, "HU")))
        #expect(edits.contains(.put(0x0028_1050, "40")))
        #expect(!edits.contains(where: { if case .put(0x0020_1041, _) = $0 { return true }; return false }))
        let colour = Export.Image(width: 3, height: 3, samplesPerPixel: 3, bitsPerSample: 8, isSigned: false, offset: 0,
                                  slope: 1, windowWidth: -1, windowLevel: -1, spacingX: 0, spacingY: 0, sliceThickness: 0,
                                  orientation: [0, 0, 0, 0, 0, 0], position: nil, slicePosition: nil)
        let colourEdits = Export.imageEdits(colour, instanceNumber: 1, modalityAsSource: true, sourceModality: "CT")
        #expect(colourEdits.prefix(3) == [.put(0x0008_0060, "SC"), .putMeta(0x0002_0002, Export.secondaryCaptureStorage),
                                          .put(0x0008_0016, Export.secondaryCaptureStorage)])
        #expect(colourEdits.contains(.put(0x0028_0006, "0")))
        #expect(colourEdits.contains(.remove(0x0028_1052)))
        #expect(Export.pixelDataLength(colour).count == 27)
        #expect(Export.pixelDataLength(image) == (2048, true))
    }

    /// The Rescale Slope written for a 16-bit image of `slope`.
    private static func writtenSlope(_ slope: Float) -> String? {
        let image = Export.Image(width: 8, height: 1, samplesPerPixel: 1, bitsPerSample: 16, isSigned: false, offset: 0,
                                 slope: slope, windowWidth: -1, windowLevel: -1, spacingX: 1, spacingY: 1, sliceThickness: 1,
                                 orientation: [1, 0, 0, 0, 1, 0], position: [0, 0, 0], slicePosition: 0)
        return Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true, sourceModality: "PT")
            .compactMap { if case .put(0x0028_1053, let value) = $0 { return value }; return nil }.last
    }

    /// The samples were made with the slope itself: what is written is that
    /// number, however small, in the 16 characters of a DS.
    @Test func writesTheSlopeOfTheSamplesExactly() throws {
        for slope: Float in [4.578e-07, 1.526e-05, 9.156e-05, 0.015 / 32767, -0.000_152_592_55, -1.525_925_5e-05, 1, 0.12, 3.051_851, 1234.567] {
            let text = try #require(Self.writtenSlope(slope))
            #expect(Float(text) == slope && text.count <= 16, "\(slope) is written \(text)")
        }
    }

    /// A PET slice of almost no uptake, whose scanner gave it its own slope,
    /// comes back within half a step of that slope.
    @Test func aSliceOfLowUptakeComesBack() throws {
        var uptake: [Float] = [0, 0.000_1, 0.001, 0.003_3, 0.007_77, 0.01, 0.014_9, 0.015]
        let slope: Float = 0.015 / 32767, encoding = CaptureRaster.SixteenBitEncoding(minimumOfSeries: 0)
        var samples = [UInt16](repeating: 0, count: uptake.count)
        uptake.withUnsafeMutableBytes { source in
            samples.withUnsafeMutableBytes { target in
                CaptureRaster.convertFloatSamples(source.baseAddress, width: 8, height: 1, slope: slope, encoding: encoding,
                                                  into: target.baseAddress!)
            }
        }
        let read = try ExportedDataset([0x0028_1052: "0", 0x0028_1053: try #require(Self.writtenSlope(slope))]).read().rescale.slope
        for (sample, value) in zip(samples, uptake) {
            #expect(abs(Double(sample) * Double(read) - Double(value)) <= Double(slope) * 0.501, "\(value)")
        }
    }

    /// The window of a map of a narrow range keeps its fractions, whole ones
    /// are written as before, and one less than 1 wide says it is exact.
    @Test func theWindowKeepsItsFractions() {
        func window(_ width: Float, _ level: Float) -> [Export.Edit] {
            let image = Export.Image(width: 8, height: 1, samplesPerPixel: 1, bitsPerSample: 16, isSigned: true, offset: 0,
                                     slope: 1e-7, windowWidth: width, windowLevel: level, spacingX: 1, spacingY: 1, sliceThickness: 1,
                                     orientation: [1, 0, 0, 0, 1, 0], position: [0, 0, 0], slicePosition: 0)
            return Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true, sourceModality: "MR").filter {
                if case .put(let tag, _) = $0 { return [0x0028_1050, 0x0028_1051, 0x0028_1056].contains(tag) }
                return false
            }
        }
        #expect(window(400, -40) == [.put(0x0028_1050, "-40"), .put(0x0028_1051, "400")])
        #expect(window(3.5, 1.25) == [.put(0x0028_1050, "1.25"), .put(0x0028_1051, "3.5")])
        #expect(window(0.0021, 0.0012) == [.put(0x0028_1050, "0.0012"), .put(0x0028_1051, "0.0021"), .put(0x0028_1056, "LINEAR_EXACT")])
        #expect(window(5, 2.5) == [.put(0x0028_1050, "2.5"), .put(0x0028_1051, "5")])
        #expect(window(0.8, 0.4) == [.put(0x0028_1050, "0.4"), .put(0x0028_1051, "0.8"), .put(0x0028_1056, "LINEAR_EXACT")])
        #expect(window(1, 0.5) == [.put(0x0028_1050, "0.5"), .put(0x0028_1051, "1")])
        #expect(window(400, 40) == [.put(0x0028_1050, "40"), .put(0x0028_1051, "400")])
        for none: Float in [-1, 0, .nan, .infinity] { #expect(window(none, 2).isEmpty) }
        for value: Float in [1.234_567_8e-10, -1.234_567_8e-30, 16_777_216, 3.4e38, -98_765.43] {
            let text = Export.windowText(value)
            #expect(Float(text) == value && text.count <= 16, "\(value) is written \(text)")
        }
    }

    /// Values converted to SUV are written as such: read with the units of
    /// the source and its dose, they were multiplied by the factor again.
    @Test func valuesInSUVSayTheirUnits() {
        func units(suv: Bool, calculated: Bool = false, modality: String = "PT", bits: Int = 16, samples: Int = 1,
                   keepsModality: Bool = true) -> [Export.Edit] {
            let image = Export.Image(width: 8, height: 1, samplesPerPixel: samples, bitsPerSample: bits, isSigned: false, offset: 0,
                                     slope: 9e-5, windowWidth: 6, windowLevel: 3, spacingX: 1, spacingY: 1, sliceThickness: 1,
                                     orientation: [1, 0, 0, 0, 1, 0], position: [0, 0, 0], slicePosition: 0, valuesAreSUV: suv,
                                     valuesAreCalculated: calculated)
            return Export.imageEdits(image, instanceNumber: 1, modalityAsSource: keepsModality, sourceModality: modality).filter {
                switch $0 {
                case .put(let tag, _), .putMeta(let tag, _), .remove(let tag): return tag == 0x0054_1001 || tag == 0x0054_1006
                }
            }
        }
        #expect(units(suv: true) == [.put(0x0054_1001, "GML"), .put(0x0054_1006, "BW")])
        // Not converted, and a picture of the screen, which holds no values: the units stay the source's.
        #expect(units(suv: false).isEmpty)
        #expect(units(suv: true, bits: 8, samples: 3).isEmpty && units(suv: true, keepsModality: false).isEmpty)
        // Normalized or divided, they are neither SUV nor the activity of the source, whose Units may say either.
        #expect(units(suv: false, calculated: true) == [.put(0x0054_1001, "NONE"), .remove(0x0054_1006)])
        #expect(units(suv: false, calculated: true, modality: "CT").isEmpty)
        #expect(units(suv: false, calculated: true, bits: 8, samples: 3).isEmpty && units(suv: false, calculated: true, keepsModality: false).isEmpty)
        // What this app reads of them is an SUV already.
        var read = SUVParameters()
        (read.units, read.suvType) = ("GML", "BW")
        #expect(read.alreadyNormalized)
    }

    // MARK: - Over measured values

    /// The mapping of the source's samples to a measure does not hold on the
    /// samples of an export, whatever they are: the measure is what the rescale gives.
    @Test func noMappingOfTheSourceStays() {
        for (samples, bits, keepsModality) in [(1, 16, true), (1, 16, false), (1, 32, true), (1, 8, true), (3, 8, true)] {
            let image = Export.Image(width: 8, height: 1, samplesPerPixel: samples, bitsPerSample: bits, isSigned: false, offset: -1024,
                                     slope: 1, windowWidth: -1, windowLevel: -1, spacingX: 1, spacingY: 1, sliceThickness: 1,
                                     orientation: [1, 0, 0, 0, 1, 0], position: [0, 0, 0], slicePosition: 0)
            let edits = Export.imageEdits(image, instanceNumber: 1, modalityAsSource: keepsModality, sourceModality: "MR")
            #expect(edits.contains(.remove(0x0040_9096)), "\(samples) x \(bits) bits")
        }
    }

    /// The pixels of the source go in every form, and an image over a
    /// parametric map is a secondary capture; over an MR it stays one.
    @Test func noPixelsOfTheSourceStay() {
        for storage in ["1.2.840.10008.5.1.4.1.1.30", "1.2.840.10008.5.1.4.1.1.4"] {
            for (samples, bits) in [(1, 16), (1, 8), (3, 8)] {
                let image = Export.Image(width: 8, height: 1, samplesPerPixel: samples, bitsPerSample: bits, isSigned: false, offset: 0,
                                         slope: 0.01, windowWidth: -1, windowLevel: -1, spacingX: 1, spacingY: 1, sliceThickness: 1,
                                         orientation: [1, 0, 0, 0, 1, 0], position: [0, 0, 0], slicePosition: 0)
                let edits = Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true,
                                              source: .init(modality: "MR", sopClassUID: storage))
                #expect([0x7fe0_0008, 0x7fe0_0009, 0x7fe0_0010].allSatisfy { edits.contains(.remove($0)) }, "\(samples) x \(bits) bits")
                let isCapture = samples == 3 || storage.hasSuffix(".30")
                #expect(edits.contains(.put(0x0008_0060, "SC")) == isCapture)
                #expect(edits.contains(.put(0x0008_0016, Export.secondaryCaptureStorage)) == isCapture
                        && edits.contains(.putMeta(0x0002_0002, Export.secondaryCaptureStorage)) == isCapture)
            }
        }
    }

    /// The Rescale Type is the unit the values have, that of the image shown
    /// before that of its file, and none beside pixels that are not values.
    @Test func exportedValuesKeepTheirUnit() {
        func written(_ modality: String = "CT", shown: String? = nil, file: String?, suv: Bool = false, samples: Int = 1, bits: Int = 16,
                     keepsModality: Bool = true) -> String? {
            var source = Export.Source(modality: modality)
            source.valueUnit = file
            let image = Export.Image(width: 8, height: 1, samplesPerPixel: samples, bitsPerSample: bits, isSigned: false, offset: 0,
                                     slope: 1, windowWidth: -1, windowLevel: -1, spacingX: 1, spacingY: 1, sliceThickness: 1,
                                     orientation: [1, 0, 0, 0, 1, 0], position: [0, 0, 0], slicePosition: 0,
                                     valuesAreSUV: suv, valueUnit: shown)
            return Export.imageEdits(image, instanceNumber: 1, modalityAsSource: keepsModality, source: source).compactMap {
                if case .put(0x0028_1054, let unit) = $0 { unit } else { nil }
            }.last
        }
        for bits in [16, 32] {
            #expect(written(file: "MGML", bits: bits) == "MGML" && written(file: "HU", bits: bits) == "HU")
            // One that says US has no unit; nothing is known of a source that is not DICOM.
            #expect(written(file: "", bits: bits) == "US" && written(file: nil, bits: bits) == "HU" && written("MR", file: nil, bits: bits) == "US")
        }
        #expect(written(shown: "Z_EFF", file: "HU") == "Z_EFF" && written(shown: "", file: "HU") == "US")
        #expect(written("PT", shown: "BQML", file: "BQML", suv: true) == "US")
        // A secondary capture, and a picture of the screen.
        #expect(written(shown: "MGML", file: "MGML", keepsModality: false) == "US" && written(shown: "MGML", file: "MGML", bits: 8) == "US")
        #expect(written(shown: "MGML", file: "MGML", samples: 3, bits: 8) == nil)
    }

    // MARK: - Over a dose grid

    /// A plane of an RT Dose whose stored values times 0.001 are its dose in
    /// Gy, as an export writes `dose` over it: the samples of the capture, or
    /// `samples` with their slope and offset.
    private static func doseGrid(_ dose: [Float], as captured: (samples: [UInt16], slope: Float, offset: Int32, isSigned: Bool)? = nil)
    -> (samples: [Int], written: [UInt32: String]) {
        var values = dose, samples = [UInt16](repeating: 0, count: dose.count)
        let encoding = CaptureRaster.SixteenBitEncoding(minimumOfSeries: dose.min() ?? 0)
        let slope = CaptureRaster.doseSlope(for: values, count: values.count, encoding: encoding)
        values.withUnsafeMutableBytes { from in
            samples.withUnsafeMutableBytes { to in
                CaptureRaster.convertFloatSamples(from.baseAddress, width: dose.count, height: 1, slope: slope, encoding: encoding,
                                                  into: to.baseAddress!)
            }
        }
        samples = captured?.samples ?? samples
        let source: [UInt32: String] = [
            0x0008_0016: "1.2.840.10008.5.1.4.1.1.481.2", 0x0008_0060: "RTDOSE", 0x0028_0010: "1", 0x0028_0011: "\(dose.count)",
            0x0028_1052: "0", 0x0028_1053: "1", 0x3004_0002: "GY", 0x3004_000A: "PLAN", 0x3004_000C: "0\\2.5\\5", 0x3004_000E: "0.001",
        ]
        var image = Export.Image(width: dose.count, height: 1, samplesPerPixel: 1, bitsPerSample: 16,
                                 isSigned: captured?.isSigned ?? encoding.isSigned, offset: captured?.offset ?? encoding.offset,
                                 slope: captured?.slope ?? slope, windowWidth: 70, windowLevel: 35, spacingX: 2, spacingY: 2,
                                 sliceThickness: 2.5, orientation: [1, 0, 0, 0, 1, 0], position: [0, 0, 5], slicePosition: 5)
        if let grid = samples.withUnsafeBytes({ Export.doseGrid(image, samples: $0) }) { (image, samples) = grid }
        let rules = Export.Source(modality: "RTDOSE", rows: 1, columns: dose.count, sopClassUID: source[0x0008_0016], isDoseGrid: true)
        var written = source.filter { !Export.groupsRemoved(image, source: rules).contains(UInt16($0.key >> 16)) }
        for edit in Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true, source: rules) {
            switch edit {
            case .put(let tag, let value): written[tag] = value
            case .remove(let tag): written[tag] = nil
            case .putMeta: break
            }
        }
        return (samples.map { image.isSigned ? Int(Int16(bitPattern: $0)) : Int($0) }, written)
    }

    /// The sample times the scaling written gives back the dose of the source,
    /// a fraction of a Gy included; the dataset is a dose grid of one frame.
    @Test func anExportedDoseGridGivesBackItsDose() throws {
        // Stored values of 16 bits, none, and of 32 bits, beyond what 16-bit samples hold.
        let grids: [[Float]] = [[0, 1, 1800, 30_000, 59_999, 60_000], [0, 0, 0], [0, 1, 2_147_483, 70_000_123, 4_294_967_040]]
        for stored in grids {
            let dose = stored.map { $0 * 0.001 }
            let (samples, written) = Self.doseGrid(dose)
            let read = try ExportedDataset(written).read().rescale
            let scaling = Double(try #require(written[Export.doseGridScaling].flatMap(Double.init)))
            #expect(Float(scaling) == read.slope && read.intercept == 0 && read.rescaleType == "Gy")
            for (sample, value) in zip(samples, dose) {
                #expect(abs(Double(sample) * Double(read.slope) - Double(value)) <= Double(dose.max()!) / 65535 * 0.51, "\(value) Gy")
            }
            #expect([0x0028_1052, 0x0028_1053, 0x0028_1054, 0x3004_000C].allSatisfy { written[$0] == nil })
            #expect(written[0x0008_0060] == "RTDOSE" && written[0x0008_0016] == "1.2.840.10008.5.1.4.1.1.481.2" && written[0x3004_000A] == "PLAN")
            #expect(written[0x0028_0103] == "0" && written[0x0028_1050] == "35")
        }
    }

    /// Samples a caller shifted by an offset, which a dose grid cannot say.
    @Test func aDoseGridHasNoOffset() {
        let shifted = Self.doseGrid([0, 60], as: ([1024, 1084], 1, -1024, false))
        #expect(shifted.samples == [0, 60] && shifted.written[Export.doseGridScaling] == "1" && shifted.written[0x0028_0103] == "0")
        // A difference of doses has negative values, and is signed.
        let difference = Self.doseGrid([-5, 7], as: ([1019, 1031], 1, -1024, false))
        #expect(difference.samples == [-5, 7] && difference.written[0x0028_0103] == "1")
        // Signed already, and unsigned without an offset: as they are.
        #expect(Self.doseGrid([-5, 7], as: ([UInt16(bitPattern: -10), 14], 0.5, 0, true)).samples == [-10, 14])
        let whole = Self.doseGrid([0, 60], as: ([0, 60], 1, 0, false))
        #expect(whole.samples == [0, 60] && whole.written[Export.doseGridScaling] == "1")
    }

    /// A picture of a dose, or its values in another number of bits, is a
    /// secondary capture that says nothing of the scaling of the grid.
    @Test func whatIsNotADoseGridDoesNotScaleItsValues() {
        let source = Export.Source(modality: "RTDOSE", isDoseGrid: true)
        for (samples, bits, asSource) in [(3, 8, true), (1, 8, true), (1, 32, true), (1, 16, false)] {
            let image = Export.Image(width: 2, height: 1, samplesPerPixel: samples, bitsPerSample: bits, isSigned: false, offset: 0,
                                     slope: 1, windowWidth: -1, windowLevel: -1, spacingX: 1, spacingY: 1, sliceThickness: 1,
                                     orientation: [1, 0, 0, 0, 1, 0], position: nil, slicePosition: nil)
            let edits = Export.imageEdits(image, instanceNumber: 1, modalityAsSource: asSource, source: source)
            #expect(edits.contains(.put(0x0008_0016, Export.secondaryCaptureStorage)) && edits.contains(.remove(Export.doseGridScaling)))
            #expect(edits.contains { if case .put(0x0028_1053, _) = $0 { return true }; return false } == (samples == 1))
        }
        // A CT or an MR has no dose grid: nothing is said of its group.
        for modality in ["CT", "MR"] {
            let image = Export.Image(width: 2, height: 1, samplesPerPixel: 1, bitsPerSample: 16, isSigned: false, offset: -1024, slope: 1,
                                     windowWidth: -1, windowLevel: -1, spacingX: 1, spacingY: 1, sliceThickness: 1,
                                     orientation: [1, 0, 0, 0, 1, 0], position: nil, slicePosition: nil)
            let edits = Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true, source: Export.Source(modality: modality))
            #expect(edits.contains(.put(0x0028_1053, "1")) && edits.contains(.put(0x0028_1052, "-1024")))
            #expect(!edits.contains { edit in
                switch edit {
                case .put(let tag, _), .remove(let tag), .putMeta(let tag, _): return tag >> 16 == 0x3004
                }
            })
        }
    }

    /// A picture of the screen is already in the polarity it showed: the
    /// source's Presentation LUT goes, shape or table. Stored values keep it.
    @Test func dropsThePresentationLUTOfTheSourceFromAPictureOfTheScreen() {
        func edits(samplesPerPixel: Int, bitsPerSample: Int, modalityAsSource: Bool) -> [Export.Edit] {
            let image = Export.Image(width: 8, height: 8, samplesPerPixel: samplesPerPixel, bitsPerSample: bitsPerSample,
                                     isSigned: false, offset: 0, slope: 1, windowWidth: 400, windowLevel: 40, spacingX: 0,
                                     spacingY: 0, sliceThickness: 0, orientation: [0, 0, 0, 0, 0, 0], position: nil,
                                     slicePosition: nil)
            return Export.imageEdits(image, instanceNumber: 1, modalityAsSource: modalityAsSource, sourceModality: "DX")
        }
        let shape = Export.Edit.remove(0x2050_0020), table = Export.Edit.remove(0x2050_0010)
        #expect(Export.sourcePresentationLUT.sorted() == [0x2050_0010, 0x2050_0020])
        for modalityAsSource in [false, true] {
            for samplesPerPixel in [1, 3] {
                let screen = edits(samplesPerPixel: samplesPerPixel, bitsPerSample: 8, modalityAsSource: modalityAsSource)
                #expect(screen.contains(shape) && screen.contains(table))
                #expect(!screen.contains(where: { if case .put(let tag, _) = $0 { return tag >> 16 == 0x2050 }; return false }))
            }
            for bitsPerSample in [16, 32] {
                let stored = edits(samplesPerPixel: 1, bitsPerSample: bitsPerSample, modalityAsSource: modalityAsSource)
                #expect(!stored.contains(shape) && !stored.contains(table))
            }
        }
    }

    /// Stored values written over a MONOCHROME1 source are MONOCHROME1 still;
    /// a picture of the screen, and anything over another source, is not.
    @Test func keepsThePhotometricInterpretationOfStoredValues() {
        func image(samplesPerPixel: Int = 1, bitsPerSample: Int) -> Export.Image {
            Export.Image(width: 8, height: 6, samplesPerPixel: samplesPerPixel, bitsPerSample: bitsPerSample, isSigned: false,
                         offset: 0, slope: 1, windowWidth: -1, windowLevel: -1, spacingX: 0, spacingY: 0, sliceThickness: 0,
                         orientation: [0, 0, 0, 0, 0, 0], position: nil, slicePosition: nil)
        }
        let inverted = Export.Source(modality: "DX", photometricInterpretation: "MONOCHROME1 ", rows: 6, columns: 8)
        #expect(Export.photometricInterpretation(image(bitsPerSample: 16), source: inverted) == "MONOCHROME1")
        #expect(Export.photometricInterpretation(image(bitsPerSample: 32), source: inverted) == "MONOCHROME1")
        #expect(Export.photometricInterpretation(image(bitsPerSample: 8), source: inverted) == "MONOCHROME2")
        #expect(Export.photometricInterpretation(image(samplesPerPixel: 3, bitsPerSample: 8), source: inverted) == "RGB")
        for other in ["MONOCHROME2", "PALETTE COLOR", "RGB", nil] {
            let source = Export.Source(modality: "CT", photometricInterpretation: other, rows: 6, columns: 8)
            #expect(Export.photometricInterpretation(image(bitsPerSample: 16), source: source) == "MONOCHROME2")
        }
        let edits = Export.imageEdits(image(bitsPerSample: 16), instanceNumber: 1, modalityAsSource: true, source: inverted)
        #expect(edits.contains(.put(0x0028_0004, "MONOCHROME1")) && !edits.contains(.put(0x0028_0004, "MONOCHROME2")))
        // A caller that knows only the modality of its source writes MONOCHROME2, as before.
        let former = Export.imageEdits(image(bitsPerSample: 16), instanceNumber: 1, modalityAsSource: true, sourceModality: "DX")
        #expect(former.contains(.put(0x0028_0004, "MONOCHROME2")))
    }

    /// The shutter and the overlay planes of the source stay only with an
    /// image that has the source's rows and columns.
    @Test func dropsTheShutterAndTheOverlaysOfAnotherMatrix() {
        func image(width: Int, height: Int, samplesPerPixel: Int = 1, bitsPerSample: Int) -> Export.Image {
            Export.Image(width: width, height: height, samplesPerPixel: samplesPerPixel, bitsPerSample: bitsPerSample,
                         isSigned: false, offset: 0, slope: 1, windowWidth: -1, windowLevel: -1, spacingX: 0, spacingY: 0,
                         sliceThickness: 0, orientation: [0, 0, 0, 0, 0, 0], position: nil, slicePosition: nil)
        }
        let source = Export.Source(modality: "DX", photometricInterpretation: "MONOCHROME1", rows: 512, columns: 400)
        let overlays = Array(stride(from: UInt16(0x6000), through: 0x601e, by: 2))
        let shutter = Export.displayShutter.map { Export.Edit.remove($0) }
        #expect(Export.displayShutter.contains(0x0018_1600) && Export.displayShutter.allSatisfy { $0 >> 16 == 0x0018 })
        // The source's own matrix, in stored values or in colour.
        for same in [image(width: 400, height: 512, bitsPerSample: 16), image(width: 400, height: 512, samplesPerPixel: 3, bitsPerSample: 8)] {
            #expect(Export.hasMatrix(of: source, same))
            #expect(Export.groupsRemoved(same, source: source) == [0x0028, 0x5200])
            let edits = Export.imageEdits(same, instanceNumber: 1, modalityAsSource: true, source: source)
            #expect(shutter.allSatisfy { !edits.contains($0) })
        }
        // A picture of the screen, a cropped image, rows and columns exchanged, a source without a matrix.
        let others: [(Export.Image, Export.Source)] = [
            (image(width: 1920, height: 841, bitsPerSample: 8), source), (image(width: 841, height: 841, samplesPerPixel: 3, bitsPerSample: 8), source),
            (image(width: 400, height: 392, bitsPerSample: 16), source), (image(width: 512, height: 400, bitsPerSample: 16), source),
            (image(width: 400, height: 512, bitsPerSample: 16), Export.Source(modality: "DX")),
        ]
        for (other, from) in others {
            #expect(!Export.hasMatrix(of: from, other))
            #expect(Export.groupsRemoved(other, source: from) == [0x0028, 0x5200] + overlays)
            let edits = Export.imageEdits(other, instanceNumber: 1, modalityAsSource: true, source: from)
            #expect(shutter.allSatisfy { edits.contains($0) })
        }
    }
}
