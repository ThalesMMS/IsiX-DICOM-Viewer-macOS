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
@testable import IsiXDICOMFile

@Suite struct StudyFileImportTests {

    typealias Rules = StudyFileImport

    @Test func takesJPEGPNGTIFFHEICAndPDFByTheirExtensionOnly() {
        for path in ["/a/photo.jpg", "/a/photo.JPEG", "/a/scan.jpe", "/a/shot.png", "/a/scan.tif", "/a/scan.TIFF",
                     "/a/IMG_0001.HEIC", "/a/photo.heic", "/a/photo.heif"] {
            #expect(Rules.kind(ofPath: path) == .image, "\(path)")
        }
        #expect(Rules.kind(ofPath: "/a/letter.pdf") == .pdf)
        #expect(Rules.kind(ofPath: "/a/letter.PDF") == .pdf)
        for path in ["/a/IM0001.dcm", "/a/IM0001", "/a/folder", "/a/movie.mov", "/a/notes.txt", "/a/volume.nii",
                     "/a/Database.sql", "/a/image.jp2", "/a/image.gif", "/a/archive.zip"] {
            #expect(Rules.kind(ofPath: path) == nil, "\(path)")
        }
        #expect(Rules.acceptedTypes.map(\.identifier) == ["public.jpeg", "public.png", "public.tiff", "public.heic", "public.heif", "com.adobe.pdf"])
    }

    @Test func sortsTheSelectionAsTheFinderAndKeepsEachFileOnce() {
        let selection = Rules.selection(of: ["/b/page10.png", "/b/page2.png", "/b/report.pdf", "/b/IM1.dcm",
                                             "/a/page1.jpg", "/b/page2.png", "/b/annex.pdf"])
        #expect(selection.images == ["/a/page1.jpg", "/b/page2.png", "/b/page10.png"])
        #expect(selection.pdfs == ["/b/annex.pdf", "/b/report.pdf"])
        #expect(selection.refused == ["/b/IM1.dcm"])
        #expect(!selection.isEmpty)
        #expect(Rules.selection(of: ["/b/IM1.dcm"]).isEmpty)
    }

    @Test func convertsOnlyADropOfAcceptedFiles() {
        #expect(Rules.convertsDrop(of: ["/a/photo.jpg", "/a/letter.pdf", "/a/scan.tiff"]))
        #expect(Rules.convertsDrop(of: (1...5).map { "/a/photo\($0).jpg" } + ["/a/IMG_0001.HEIC"]))
        #expect(!Rules.convertsDrop(of: ["/a/IMG_0001.HEIC", "/a/IM0001.dcm"]))
        #expect(!Rules.convertsDrop(of: ["/a/IMG_0001.HEIC", "/a/folder"]))
        #expect(!Rules.convertsDrop(of: []))
        #expect(!Rules.convertsDrop(of: ["/a/photo.jpg", "/a/IM0001.dcm"]))
        #expect(!Rules.convertsDrop(of: ["/a/DATABASE.noindex"]))
        #expect(!Rules.convertsDrop(of: ["/a/folder"]))
    }

    @Test func numbersTheNewSeriesAfterTheAcquiredOnes() {
        #expect(Rules.newSeriesNumbers(existing: [], count: 1) == [1])
        #expect(Rules.newSeriesNumbers(existing: [1, 2, 3], count: 2) == [4, 5])
        // The app's own SR series (5002 to 5006) do not push the number past them.
        #expect(Rules.newSeriesNumbers(existing: [1, 2, 5002, 5004], count: 2) == [3, 4])
        // Series numbered in the thousands are the study's as any other: the
        // new ones come after them, not first.
        #expect(Rules.newSeriesNumbers(existing: [5305, 5533, 5577], count: 2) == [5578, 5579])
        #expect(Rules.newSeriesNumbers(existing: [1, 2, 5002, 66541], count: 2) == [66542, 66543])
        // Past the app's own series, their numbers stay theirs.
        #expect(Rules.newSeriesNumbers(existing: [5001, 5003], count: 2) == [5007, 5008])
        // A number already taken is skipped; 0 (a report) does not count.
        #expect(Rules.newSeriesNumbers(existing: [0, 7, 8, 9], count: 1) == [10])
        #expect(Rules.newSeriesNumbers(existing: [3, 4], count: 2) == [5, 6])
        #expect(Rules.newSeriesNumbers(existing: [-4], count: 1) == [1])
        #expect(Rules.newSeriesNumbers(existing: [1], count: 0) == [])
        #expect(Rules.documentTitle(ofPath: "/a/Lab results 2026.pdf") == "Lab results 2026")
        #expect(Rules.seriesDescription(of: .image) != Rules.seriesDescription(of: .pdf))
    }

    @Test func theFileValuesComeFirstButTheStudyUIDIsTheRecords() {
        let source: [Rules.StudyField: String] = [.patientName: "DOE^JANE", .patientID: "P-1", .studyInstanceUID: "1.2.3.9",
                                                  .accessionNumber: "", .studyDate: "20260102"]
        let record: [Rules.StudyField: String] = [.patientName: "DOE JANE", .patientID: "P-1", .studyInstanceUID: "1.2.3.4",
                                                  .accessionNumber: "ACC7", .studyDescription: "CT HEAD"]
        let values = Rules.StudyValues.merged(source: source, record: record, patientUID: "DOE JANE-P-1-", settings: ImportSettings())
        #expect(values[.patientName] == "DOE^JANE")
        #expect(values[.studyInstanceUID] == "1.2.3.4")
        #expect(values[.accessionNumber] == "ACC7")
        #expect(values[.studyDescription] == "CT HEAD")
        #expect(values[.studyDate] == "20260102")
        #expect(values[.referringPhysicianName] == "")
        #expect(values.identifiesStudy)
        #expect(Rules.StudyValues.merged(source: [.studyInstanceUID: "1.5"], record: [:], patientUID: nil, settings: ImportSettings())[.studyInstanceUID] == "1.5")
        #expect(!Rules.StudyValues.merged(source: [.patientName: "A"], record: [.studyInstanceUID: ""], patientUID: nil, settings: ImportSettings()).identifiesStudy)
    }

    /// After a unification in the database alone the files keep the former
    /// patient, and what is imported into the study is of the present one.
    @Test func theFilesOfAStudyUnifiedInTheDatabaseGiveNoFormerPatient() {
        let former: [Rules.StudyField: String] = [.patientName: "SILVA^JOAO C", .patientID: "124", .patientBirthDate: "19500101",
                                                  .studyInstanceUID: "1.2", .accessionNumber: "ACC7"]
        func values(name: String = "SILVA^JOAO", id: String = "123", birth: String? = "19800101") -> [String] {
            let record: [Rules.StudyField: String] = [.patientName: name, .patientID: id, .patientBirthDate: birth ?? "", .studyInstanceUID: "1.2"]
            let uid = PatientUIDRule.uid(name: name as NSString, patientID: id, birthDate: birth, settings: ImportSettings())
            let merged = Rules.StudyValues.merged(source: former, record: record, patientUID: uid, settings: ImportSettings())
            #expect(merged[.accessionNumber] == "ACC7")
            return [merged[.patientName], merged[.patientID], merged[.patientBirthDate]]
        }
        #expect(values() == ["SILVA^JOAO", "123", "19800101"])
        // The Patient ID alone differs, as it is enough to file a document apart.
        #expect(values(name: "SILVA JOAO C", birth: "19500101") == ["SILVA JOAO C", "123", "19500101"])
        #expect(values(name: "SILVA JOAO C", id: "124", birth: nil) == ["SILVA JOAO C", "124", ""])
        #expect(values(name: "SILVA JOAO C", id: "124", birth: "19500101") == ["SILVA^JOAO C", "124", "19500101"])
    }

    @Test func reviewedDocumentsRequireTheDisplayedPatientAndStudy() {
        let record = Rules.StudyValues([.patientName: "Doe Jane", .patientID: "P-1", .patientBirthDate: "19840229",
                                        .patientSex: "F", .studyInstanceUID: "1.2.3", .accessionNumber: "ACC7",
                                        .studyDescription: "Hanging Mr Acceptance"])
        var file = record.values
        file[.patientName] = "DOE^JANE"
        file[.studyDescription] = "Hanging MR Acceptance"
        #expect(Rules.StudyValues(file).agreesWithPreview(record))
        var lowerID = file
        lowerID[.patientID] = "p-1"
        #expect(!Rules.StudyValues(lowerID).agreesWithPreview(record))
        for field in Rules.StudyField.allCases where field != .studyTime {
            var other = file
            other[field] = "OTHER"
            // Another series of the study may come from another place and another physician.
            #expect(Rules.StudyValues(other).agreesWithPreview(record) == field.describesAcquisition)
        }
        for field in [Rules.StudyField.studyInstanceUID, .patientID] {
            var missing = file
            missing.removeValue(forKey: field)
            #expect(!Rules.StudyValues(missing).agreesWithPreview(record))
        }
    }

    func values(_ attributes: [Rules.Attribute]) -> [UInt32: String] {
        Dictionary(attributes.map { ($0.tag, $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    let study = Rules.StudyValues([.patientName: "Müller^José", .patientID: "PID-738", .patientBirthDate: "19700131",
                                   .patientSex: "O", .studyInstanceUID: "1.2.826.0.1.3680043.2.1125.1",
                                   .studyID: "42", .studyDate: "20260926", .studyTime: "123456",
                                   .accessionNumber: "ACC-1", .studyDescription: "Chest",
                                   .referringPhysicianName: "House^Gregory", .institutionName: "Probe Hospital",
                                   .performingPhysicianName: "Cuddy^Lisa"])
    let series = Rules.Series(uid: "1.2.826.0.1.3680043.2.1125.2", number: 4, description: "Imported images")
    // 2026-11-08 09:08:07 UTC.
    let created = Date(timeIntervalSince1970: 1_794_128_887)
    let utc = TimeZone(identifier: "UTC")!

    @Test func aSecondaryCaptureCarriesTheStudyTheSeriesAndTheConversion() {
        let attributes = Rules.attributes(of: .image, study: study, series: series, instanceNumber: 3,
                                          documentTitle: "ignored", created: created, timeZone: utc)
        #expect(attributes.count == Set(attributes.map(\.tag)).count, "each tag once")
        let v = values(attributes)
        #expect(v[0x0008_0005] == "ISO_IR 192")
        #expect(v[0x0008_0016] == "1.2.840.10008.5.1.4.1.1.7")
        #expect(v[0x0008_0060] == "OT")
        #expect(v[0x0008_0064] == "WSD")
        #expect(v[0x0010_0010] == "Müller^José")
        #expect(v[0x0010_0020] == "PID-738")
        #expect(v[0x0010_0030] == "19700131")
        #expect(v[0x0010_0040] == "O")
        #expect(v[0x0020_000d] == "1.2.826.0.1.3680043.2.1125.1")
        #expect(v[0x0020_0010] == "42")
        #expect(v[0x0008_0020] == "20260926")
        #expect(v[0x0008_0030] == "123456")
        #expect(v[0x0008_0050] == "ACC-1")
        #expect(v[0x0008_1030] == "Chest")
        #expect(v[0x0008_0090] == "House^Gregory")
        #expect(v[0x0008_0080] == "Probe Hospital" && v[0x0008_1050] == "Cuddy^Lisa")
        #expect(v[0x0020_000e] == "1.2.826.0.1.3680043.2.1125.2")
        #expect(v[0x0020_0011] == "4")
        #expect(v[0x0008_103e] == "Imported images")
        #expect(v[0x0020_0013] == "3")
        #expect(v[0x0008_0023] == "20261108" && v[0x0008_0033] == "090807")
        #expect(v[0x0008_0021] == "20261108" && v[0x0008_0031] == "090807")
        #expect(v[0x0018_1012] == "20261108" && v[0x0018_1014] == "090807")
        #expect(v[0x0008_0008] == "DERIVED\\SECONDARY")
        #expect(v[0x0020_0020] == "")
        #expect(v[0x0042_0010] == nil)
        #expect(v[0x0008_0018] == nil, "the writer makes the SOP Instance UID")
    }

    @Test func aPDFCarriesItsTitleAndTheStudyEvenWhereTheStudyLacksValues() {
        let sparse = Rules.StudyValues([.studyInstanceUID: "1.2.3", .patientID: "X", .accessionNumber: ""])
        let attributes = Rules.attributes(of: .pdf, study: sparse, series: series, instanceNumber: 1,
                                          documentTitle: "Lab results", created: created, timeZone: utc)
        let v = values(attributes)
        #expect(v[0x0008_0016] == "1.2.840.10008.5.1.4.1.1.104.1")
        #expect(v[0x0008_0060] == "DOC")
        #expect(v[0x0042_0010] == "Lab results")
        #expect(v[0x0028_0301] == "YES", "nothing says that the document does not name the patient")
        #expect(v[0x0020_000d] == "1.2.3")
        #expect(v[0x0010_0020] == "X")
        // The type 2 values the study does not have are written, empty.
        for field in Rules.StudyField.allCases where field != .studyInstanceUID && field != .patientID && !field.describesAcquisition {
            #expect(v[field.tag] == "", "\(field)")
        }
        #expect(v[0x0008_0080] == nil && v[0x0008_1050] == nil)
        #expect(v[0x0008_0008] == nil && v[0x0018_1012] == nil)
    }

    @Test func thePixelModuleOfGreyAndColourImages() {
        let rgb = values(Rules.imagePixelAttributes(width: 640, height: 480, samplesPerPixel: 3))
        #expect(rgb[0x0028_0002] == "3" && rgb[0x0028_0004] == "RGB" && rgb[0x0028_0006] == "0")
        #expect(rgb[0x0028_0010] == "480" && rgb[0x0028_0011] == "640")
        #expect(rgb[0x0028_0100] == "8" && rgb[0x0028_0101] == "8" && rgb[0x0028_0102] == "7" && rgb[0x0028_0103] == "0")
        let grey = values(Rules.imagePixelAttributes(width: 3, height: 2, samplesPerPixel: 1))
        #expect(grey[0x0028_0004] == "MONOCHROME2" && grey[0x0028_0002] == "1" && grey[0x0028_0006] == nil)
        #expect(Rules.imageRefusal(width: 65535, height: 1) == nil)
        #expect(Rules.imageRefusal(width: 65536, height: 1) != nil)
        #expect(Rules.imageRefusal(width: 0, height: 10) != nil)
    }

    /// Exif: which side of the image shown the first stored row and the
    /// first stored column are on.
    @Test func thePixelsAreShownAsTheOrientationSays() {
        // Stored rows ABC and DEF, two bytes a pixel, two more at the end of a row.
        let stored = Array("AaBbCc..DdEeFf..".utf8)
        func shown(_ orientation: Int?) -> [String] {
            let pixels = Rules.ShownPixels(orientation: orientation, width: 3, height: 2, bytesPerPixel: 2, bytesPerRow: 8)
            return (0..<pixels.height).map { row in
                String(decoding: (0..<pixels.width).map { stored[pixels.first + row * pixels.nextRow + $0 * pixels.nextColumn] }, as: UTF8.self)
            }
        }
        #expect(shown(1) == ["ABC", "DEF"])
        #expect(shown(2) == ["CBA", "FED"], "first row at the top, first column at the right")
        #expect(shown(3) == ["FED", "CBA"], "bottom, right")
        #expect(shown(4) == ["DEF", "ABC"], "bottom, left")
        #expect(shown(5) == ["AD", "BE", "CF"], "left, top")
        #expect(shown(6) == ["DA", "EB", "FC"], "right, top")
        #expect(shown(7) == ["FC", "EB", "DA"], "right, bottom")
        #expect(shown(8) == ["CF", "BE", "AD"], "left, bottom")
        for none in [nil, 0, 9] {
            #expect(shown(none) == ["ABC", "DEF"], "no such orientation")
        }
    }

    // MARK: - A new study

    @Test func aNewStudyNeedsAPatientNameAndID() {
        var typed = Rules.NewStudy(patientName: "", patientID: "", studyDate: created, studyDescription: "")
        #expect(!typed.isComplete)
        typed.patientName = "Doe^Jane"
        #expect(!typed.isComplete, "no ID")
        typed.patientID = "   \n"
        #expect(!typed.isComplete, "an ID of spaces is none")
        typed.patientID = "F-001"
        #expect(typed.isComplete)
        typed.patientName = " \t "
        #expect(!typed.isComplete, "a name of spaces is none")
        #expect(typed.values(studyInstanceUID: "1.2.3", timeZone: utc) == nil)
        typed.patientName = "Doe^Jane"
        #expect(typed.values(studyInstanceUID: "", timeZone: utc) == nil, "no UID, no study")
    }

    @Test func aNewStudyCarriesWhatWasTypedItsUIDAndItsDate() throws {
        let typed = Rules.NewStudy(patientName: "  Doe^Jane ", patientID: "F-001\n", studyDate: created,
                                   studyDescription: " Film scans ")
        let values = try #require(typed.values(studyInstanceUID: "1.2.826.0.1.3680043.2.1125.9", timeZone: utc))
        #expect(values.identifiesStudy)
        #expect(values[.patientName] == "Doe^Jane")
        #expect(values[.patientID] == "F-001")
        #expect(values[.studyInstanceUID] == "1.2.826.0.1.3680043.2.1125.9")
        #expect(values[.studyDate] == "20261108")
        #expect(values[.studyTime] == "090807")
        #expect(values[.studyDescription] == "Film scans")
        for field in [Rules.StudyField.patientBirthDate, .patientSex, .studyID, .accessionNumber, .referringPhysicianName] {
            #expect(values[field] == "", "\(field) is not typed")
        }

        // The objects of a new study carry it whole, with the empty type 2 values.
        let v = self.values(Rules.attributes(of: .image, study: values, series: series, instanceNumber: 1,
                                             documentTitle: "", created: created, timeZone: utc))
        #expect(v[0x0010_0010] == "Doe^Jane" && v[0x0010_0020] == "F-001")
        #expect(v[0x0020_000d] == "1.2.826.0.1.3680043.2.1125.9")
        #expect(v[0x0008_0020] == "20261108" && v[0x0008_1030] == "Film scans")
        #expect(v[0x0010_0030] == "" && v[0x0008_0050] == "")
    }

    /// The database files an exam by its Content Date before its Study Date.
    @Test func theFilesOfANewStudyAreOfTheDateTypedNotOfTheirConversion() throws {
        // 2019-05-10 14:30:15 UTC, converted in 2026.
        let typed = Rules.NewStudy(patientName: "A", patientID: "1", studyDate: Date(timeIntervalSince1970: 1_557_498_615), studyDescription: "")
        let study = try #require(typed.values(studyInstanceUID: "1.2", timeZone: utc))
        for kind in [Rules.Kind.image, .pdf] {
            let attributes = Rules.attributes(of: kind, study: study, series: series, instanceNumber: 1, documentTitle: "",
                                              created: created, datedAsStudy: true, timeZone: utc)
            #expect(attributes.count == Set(attributes.map(\.tag)).count, "each tag once")
            let v = values(attributes)
            for (date, time) in [(0x0008_0020, 0x0008_0030), (0x0008_0021, 0x0008_0031), (0x0008_0023, 0x0008_0033)] as [(UInt32, UInt32)] {
                #expect(v[date] == "20190510" && v[time] == "143015", "\(kind) \(String(date, radix: 16))")
            }
            #expect(v[0x0008_0012] == "20261108" && v[0x0008_0013] == "090807", "the conversion")
            #expect(v[0x0018_1012] == (kind == .image ? "20261108" : nil) && v[0x0018_1014] == (kind == .image ? "090807" : nil))
        }
    }

    @Test func aNewStudyDayIsTheOneTypedInTheTimeZone() throws {
        // 2026-11-08 09:08:07 UTC is still the 7th in Honolulu, ten hours behind.
        let typed = Rules.NewStudy(patientName: "A", patientID: "1", studyDate: created, studyDescription: "")
        let honolulu = try #require(TimeZone(identifier: "Pacific/Honolulu"))
        let values = try #require(typed.values(studyInstanceUID: "1.2", timeZone: honolulu))
        #expect(values[.studyDate] == "20261107")
        #expect(values[.studyTime] == "230807")
    }

    @Test func aNewStudyWritesEachValueAsOneValueOfItsLength() {
        #expect(Rules.NewStudy.cleaned("Smith\\John") == "Smith/John", "a backslash would make two values")
        #expect(Rules.NewStudy.cleaned("two\nlines") == "two lines")
        let long = String(repeating: "x", count: 80)
        #expect(Rules.NewStudy.cleaned(long).count == Rules.NewStudy.maximumLength)
        #expect(Rules.NewStudy.cleaned(String(repeating: "y", count: 63) + "   z") == String(repeating: "y", count: 63),
                "no space left at the end of the cut")
    }
}
