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
import IsiXPreferences
@testable import IsiXDICOMFile

// Values worked out by hand. The comparison with the Objective-C the module
// replaced runs outside the package, in tests/.
@Suite struct DICOMFileRulesTests {
    private func cleaned(_ text: String) -> String {
        ImportedText.cleaned(text as NSString)! as String
    }

    @Test func statedCharacterSetFillsTheTable() {
        let latin1 = String.Encoding.isoLatin1.rawValue, utf8 = String.Encoding.utf8.rawValue
        let japanese = String.Encoding.iso2022JP.rawValue
        #expect(DICOMCharacterSet.encodings(forSpecificCharacterSet: "ISO_IR 192") == [UInt](repeating: utf8, count: 10))
        #expect(DICOMCharacterSet.encodings(forSpecificCharacterSet: "\\ISO 2022 IR 87")
                == [DICOMCharacterSet.encoding(forDICOMCharacterSet: "")] + [UInt](repeating: japanese, count: 9))
        let absent = DICOMCharacterSet.encodings(forSpecificCharacterSet: nil)
        #expect(absent == [DICOMCharacterSet.encoding(forDICOMCharacterSet: nil)] + [UInt](repeating: 0, count: 9))
        let tooMany = Array(repeating: "ISO_IR 100", count: 10).joined(separator: "\\")
        #expect(DICOMCharacterSet.encodings(forSpecificCharacterSet: tooMany) == absent)
        #expect(DICOMCharacterSet.encodings(forSpecificCharacterSet: "ISO_IR 100")[9] == latin1)
    }

    /// A document with the text of a file, byte for byte, declares what the file's is read in.
    @Test func copiedTextDeclaresTheCharacterSetItIsReadIn() {
        func declaration(_ declared: String?, ascii: Bool = false, whenAbsent: String? = nil) -> String? {
            DICOMCharacterSet.declaration(forTextOfFileDeclaring: declared, isASCII: ascii, whenAbsent: whenAbsent)
        }
        for absent in [nil, "", "ISO_IR 6", "ISO 2022 IR 6"] { #expect(declaration(absent) == "ISO_IR 100") }
        #expect(declaration(nil, whenAbsent: "WINDOWS-1251") == "WINDOWS-1251")
        #expect(declaration(nil, whenAbsent: "ISO_IR 6") == "ISO_IR 100")
        #expect(declaration("ISO_IR 6", whenAbsent: "WINDOWS-1251") == "ISO_IR 100") // read as Latin-1, not as the preference
        for stated in ["ISO_IR 100", "ISO_IR 192", "\\ISO 2022 IR 87", "ISO-IR-144"] {
            #expect(declaration(stated, whenAbsent: "WINDOWS-1251") == stated)
            #expect(declaration(stated, ascii: true) == stated)
        }
        #expect(declaration(nil, ascii: true, whenAbsent: "WINDOWS-1251") == nil)
        #expect(declaration("ISO_IR 6", ascii: true) == "ISO_IR 6")
    }

    /// The texts of a document read as they do in the file and in the study, in one character set.
    @Test func documentTextsAreInTheCharacterSetItDeclares() {
        typealias Text = DICOMCharacterSet.DocumentText
        func document(_ texts: [Text?], _ declared: String?, whenAbsent: String? = nil) -> (characterSet: String?, texts: [String?], values: [[UInt8]?]) {
            let made = DICOMCharacterSet.document(with: texts, ofFileDeclaring: declared, whenAbsent: whenAbsent)
            return (made.characterSet, made.values.map { $0.map { DICOMCharacterSet.decoded($0, declaring: made.characterSet) } }, made.values)
        }
        let joao: Text = .ofFile([0x4A, 0xC3, 0x4F]) // JÃO in Latin-1
        let plain = document([.ofStudy("ID"), nil, .ofFile([0x41])], nil)
        #expect(plain.characterSet == nil && plain.values == [[0x49, 0x44], nil, [0x41]])
        for declared in ["ISO_IR 100", nil] {
            let latin = document([joao, .ofStudy("JOÃO1")], declared)
            #expect(latin.characterSet == "ISO_IR 100" && latin.values[0] == [0x4A, 0xC3, 0x4F] && latin.values[1] == [0x4A, 0x4F, 0xC3, 0x4F, 0x31])
        }
        // A text that does not fit takes all of them to UTF-8, also when others came before it.
        for (declared, other) in [("ISO_IR 100", "宮崎"), (nil, "Иван")] as [(String?, String)] {
            let converted = document([joao, .ofStudy("É"), .ofStudy(other), nil], declared)
            #expect(converted.characterSet == "ISO_IR 192" && converted.texts == ["JÃO", "É", other, nil])
        }
        // The term that has the characters; an accent has none here, the empty term being ASCII.
        for declared in ["\\ISO 2022 IR 87", "ISO 2022 IR 13\\ISO 2022 IR 87"] {
            let japanese = document([.ofStudy("宮崎 花子")], declared)
            #expect(japanese.characterSet == declared && japanese.texts == ["宮崎 花子"] && japanese.values[0]?.first == 0x1B)
            #expect(document([.ofStudy("Crânio")], declared).characterSet == "ISO_IR 192")
        }
        let preferred = document([.ofStudy("Иван")], nil, whenAbsent: "WINDOWS-1251")
        #expect(preferred.characterSet == "WINDOWS-1251" && preferred.texts == ["Иван"])
    }

    /// What is written where no character set of the file has a text.
    @Test func aTextHasAnASCIIVersion() {
        for (text, ascii) in [("ROIs", "ROIs"), ("Série — pós", "Serie - pos"), ("ROI 图像", "ROI tu xiang"), ("A\\B\u{1b}\n", "A/B"), ("😀", "")] {
            #expect(DICOMCharacterSet.asciiVersion(of: text) == ascii)
        }
        for text in ["ROIとキー画像", "ROI и ключевые изображения", "ROI 및 핵심 이미지", "صور"] {
            let ascii = DICOMCharacterSet.asciiVersion(of: text)
            #expect(!ascii.isEmpty && ascii.utf8.allSatisfy { (0x20...0x7e).contains($0) }, "\(text): \(ascii)")
        }
    }

    @Test func textIsCleanedAsBefore() {
        #expect(cleaned("DOE^JOHN") == "DOE JOHN")
        #expect(cleaned("A,B/C\r\n\"D\"") == "A B-C'D'")
        #expect(cleaned("a      b") == "a b")         // six spaces: two, then one
        #expect(cleaned("a    b") == "a b")           // four: two, then one
        #expect(cleaned("a     b") == "a  b")         // five: three, then two
        #expect(cleaned("name   ") == "name")
        #expect(cleaned("   ") == " ")                // the first character stays
        #expect(cleaned("") == "")
        // Outside ASCII the Foundation searches run, with the same result here.
        #expect(cleaned("JOSÉ^ÁLVARO  ") == "JOSÉ ÁLVARO")
        #expect(ImportedText.cleaned(nil) == nil)
    }

    @Test func cStringIsCleanedForLatin1Only() {
        var bytes = Array("A/B^C  ".utf8CString)
        bytes.withUnsafeMutableBufferPointer { buffer in
            ImportedText.cleanCString(buffer.baseAddress!, encoding: String.Encoding.isoLatin1.rawValue)
        }
        #expect(String(cString: bytes) == "A-B C")
        var other = Array("A/B ".utf8CString)
        other.withUnsafeMutableBufferPointer { buffer in
            ImportedText.cleanCString(buffer.baseAddress!, encoding: String.Encoding.utf8.rawValue)
        }
        #expect(String(cString: other) == "A/B ")
    }

    @Test func textIsDecodedAcrossEscapeSequences() {
        let latin1 = String.Encoding.isoLatin1.rawValue
        let encodings: [UInt] = [latin1, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        func decode(_ bytes: [UInt8]) -> String {
            let text = bytes.map { CChar(bitPattern: $0) } + [0]
            return text.withUnsafeBufferPointer { pointer in
                encodings.withUnsafeBufferPointer { list in
                    DICOMTextDecoding.decode(pointer.baseAddress!, encodings: list.baseAddress!) { term in
                        term == "ISO 2022 IR 144" ? String.Encoding.windowsCP1251.rawValue : latin1
                    } as String
                }
            }
        }
        #expect(decode(Array("DOE^JOHN".utf8)) == "DOE^JOHN")
        #expect(decode([0x4A, 0xC9]) == "JÉ")
        #expect(decode(Array("A=B".utf8)) == "A=B")
        #expect(decode([0x1B, 0x28, 0x42, 0x41]) == "A")
    }

    @Test func fileNamesGiveTheirTrailingNumber() {
        #expect(FileNameNumbering.trailingNumber(of: "scan0001")! == ("0001", 4))
        #expect(FileNameNumbering.trailingNumber(of: "scan12345")! == ("2345", 5))
        #expect(FileNameNumbering.trailingNumber(of: "x001")! == ("001", 1))
        #expect(FileNameNumbering.trailingNumber(of: "a12")! == ("12", 1))
        #expect(FileNameNumbering.trailingNumber(of: "7")! == ("7", 0))
        #expect(FileNameNumbering.trailingNumber(of: "image") == nil)
        #expect(FileNameNumbering.trailingNumber(of: "") == nil)
    }

    @Test func patientUIDJoinsTheWantedParts() {
        var settings = ImportSettings()
        #expect(PatientUIDRule.uid(name: "Doe^John-Paul=ドウ", patientID: "id-1", birthDate: "19700101",
                                   settings: settings) == "DOE JOHN PAUL-ID-1-19700101")
        #expect(PatientUIDRule.uid(name: nil, patientID: nil, birthDate: nil, settings: settings) == "(NULL)-(NULL)-")
        settings.usePatientBirthDateForUID = false
        settings.usePatientNameForUID = false
        #expect(PatientUIDRule.uid(name: "X", patientID: NSNumber(value: 12), birthDate: "1", settings: settings) == "-12-")
    }

    /// Files keep the patient they had when the database alone took another
    /// one: a document made from them is filed by its patient, and must be of
    /// the study it is made for.
    @Test func aDocumentIsOfThePatientItsStudyIsFiledUnder() {
        typealias Patient = PatientUIDRule.Patient
        var settings = ImportSettings()
        func uid(_ patient: Patient) -> String { patient.uid(settings: settings) }
        func document(_ file: Patient, _ study: Patient, _ studyUID: String?) -> Patient? {
            PatientUIDRule.documentPatient(inFile: file, ofStudy: study, studyUID: studyUID, settings: settings)
        }
        let file = Patient(name: "SILVA^JOAO^^DR=X", patientID: "123", birthDate: "19600101")
        let study = Patient(name: "Silva Joao  Dr", patientID: "123", birthDate: "19600101")
        // The same patient, as the browser may capitalize it: the file's spelling stays.
        #expect(document(file, study, "SILVA JOAO DR-123-19600101") == nil)
        #expect(document(file, study, nil) == nil && document(file, study, "") == nil)
        for other in [Patient(name: "SILVA^JOAO CARLOS", patientID: "123", birthDate: "19600101"),
                      Patient(name: "SILVA^JOAO^^DR", patientID: "124", birthDate: "19600101"),
                      Patient(name: "SILVA^JOAO^^DR", patientID: "123", birthDate: "19610101"),
                      Patient(name: "SILVA^JOAO^^DR", patientID: "123", birthDate: nil),
                      Patient(name: "SILVA^JOAO^^DR", patientID: nil, birthDate: "19600101")] {
            let taken = document(file, other, uid(other))
            #expect(taken == other && taken.map(uid) == uid(other))
            // And the other way round.
            let back = document(other, file, uid(file))
            #expect(back == file && back.map(uid) == uid(file))
        }
        // The day of birth is the one the identifier keeps, not a stored one read elsewhere or not corrected.
        let stale = Patient(name: "SILVA^JOAO CARLOS", patientID: "123", birthDate: "19591231")
        #expect(document(file, stale, "SILVA JOAO CARLOS-123-19600101")?.birthDate == "19600101")
        #expect(document(file, stale, "SILVA JOAO CARLOS-123-")?.birthDate == nil)
        // A file without a name is of the patient "No name".
        #expect(document(Patient(name: nil, patientID: "1", birthDate: nil), Patient(name: "No name", patientID: "1", birthDate: nil), "NO NAME-1-") == nil)
        // Identified under other preferences, which the file and the record do not match but agree on.
        #expect(document(file, Patient(name: "SILVA JOAO DR", patientID: "123", birthDate: "19600101"), "SILVA JOAO DR--") == nil)
        settings.usePatientBirthDateForUID = false
        #expect(document(file, Patient(name: "SILVA JOAO DR", patientID: "123", birthDate: "19610101"), "SILVA JOAO DR-123-") == nil)
        #expect(document(file, Patient(name: "SILVA", patientID: "123", birthDate: "19610101"), "SILVA-123-")?.birthDate == "19610101")
    }

    @Test func aMergeWritesThePatientOfTheRecordWhateverTheIdentifierIsMadeOf() {
        typealias Patient = PatientUIDRule.Patient
        var settings = ImportSettings()
        let file = Patient(name: "SILVA^JOAO", patientID: "123", birthDate: "19600101"), record = Patient(name: "Silva Joao", patientID: "123", birthDate: "19600101")
        #expect(file.isSame(as: record))
        let others = [Patient(name: "SOUZA^JOAO", patientID: "123", birthDate: "19600101"), Patient(name: "SILVA^JOAO", patientID: "124", birthDate: "19600101"),
                      Patient(name: "SILVA^JOAO", patientID: "123", birthDate: "19610101"), Patient(name: "SILVA^JOAO", patientID: "123", birthDate: nil)]
        func merged(_ study: Patient) -> Patient? {
            PatientUIDRule.mergedPatient(inFile: file, ofStudy: study, studyUID: study.uid(settings: settings), settings: settings)
        }
        for other in others { #expect(!file.isSame(as: other) && !other.isSame(as: file) && merged(other) == other) }
        #expect(merged(record) == nil)
        // By the ID alone.
        settings.usePatientNameForUID = false
        settings.usePatientBirthDateForUID = false
        for other in others { #expect(merged(other) == other) }
        #expect(merged(record) == nil)
        // The day the identifier keeps, not a stored one read elsewhere; and one filed under other preferences keeps its date.
        settings = ImportSettings()
        let stale = Patient(name: "SILVA JOAO", patientID: "123", birthDate: "19591231")
        #expect(PatientUIDRule.mergedPatient(inFile: file, ofStudy: stale, studyUID: "SILVA JOAO-123-19600101", settings: settings) == nil)
        #expect(PatientUIDRule.mergedPatient(inFile: file, ofStudy: record, studyUID: "-123-", settings: settings) == nil)
    }

    @Test func aDocumentOfAStudyKeepsTheDayOfBirthTheStudyIsFiledUnder() {
        // Midnight of the day of birth where the study was imported, read
        // four hours west of Greenwich: the day before.
        let imported = TimeZone(identifier: "America/Sao_Paulo")!, now = TimeZone(identifier: "America/Manaus")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = imported
        let instant = calendar.date(from: DateComponents(year: 1970, month: 1, day: 1))!
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = now
        formatter.dateFormat = "yyyyMMdd"
        let stored = formatter.string(from: instant)
        #expect(stored == "19691231")

        let uid = PatientUIDRule.uid(name: "Doe^John", patientID: "id-1", birthDate: "19700101", settings: ImportSettings())
        #expect(PatientUIDRule.birthDate(inUID: uid) == "19700101")
        // The file's own date first, then the identifier's, the stored instant last.
        #expect(PatientUIDRule.documentBirthDate(inFile: "19700101 ", studyUID: uid) { stored } == "19700101")
        #expect(PatientUIDRule.documentBirthDate(inFile: nil, studyUID: uid) { stored } == "19700101")
        #expect(PatientUIDRule.documentBirthDate(inFile: "1970.01.01", studyUID: uid) { stored } == "19700101")
        #expect(PatientUIDRule.documentBirthDate(inFile: "", studyUID: "DOE JOHN-ID-1-") { stored } == stored)
        #expect(PatientUIDRule.documentBirthDate(inFile: nil, studyUID: nil) { nil } == nil)

        // An identifier without a date ends with its hyphen, whatever its other parts are.
        #expect(PatientUIDRule.birthDate(inUID: "DOE JOHN-19700101-") == nil)
        #expect(PatientUIDRule.birthDate(inUID: "NO NAME-(NULL)-") == nil)
        #expect(PatientUIDRule.birthDate(inUID: "DOE-ID-1970010") == nil)
        #expect(PatientUIDRule.birthDate(inUID: "DOE-ID-1970010A") == nil)
        #expect(PatientUIDRule.birthDate(inUID: "19700101") == nil)
        #expect(PatientUIDRule.birthDate(inUID: nil) == nil)
    }

    @Test func settingsAreReadAsTheApplicationReadsThem() {
        // The user's values over the factory ones, in memory: what the
        // application and a tool that has not registered the defaults read.
        let preferences = MemoryPreferences(["NOLOCALIZER": 0, "splitMultiEchoMR": "1", "COMMENTSGROUP": 16,
                                             "COMMENTSELEMENT": "0x10", "combineProjectionSeriesMode": 2,
                                             "UsePatientIDForUID": "NO"],
                                            registered: DefaultPreferences.defaults(in: testEnvironment)
                                                as? [String: Any] ?? [:])
        #expect(ImportSettings.defaultsAreRegistered(in: preferences))
        #expect(!ImportSettings.defaultsAreRegistered(in: MemoryPreferences()))
        let settings = ImportSettings(preferences: preferences)
        #expect(settings.noLocalizer == false)
        #expect(settings.splitMultiEchoMR == true)
        #expect(settings.commentsGroup == 16 && settings.commentsElement == 0)
        #expect(settings.combineProjectionSeriesMode == 1)
        #expect(settings.usePatientIDForUID == false && settings.usePatientNameForUID == true)
        #expect(settings.commentsFromDICOMFiles && !settings.commentsAutoFill && !settings.oneFileOnSeriesForUS)
        #expect(ImportSettings(preferences: MemoryPreferences()) == ImportSettings(preferences: MemoryPreferences([:])))
        #expect(ImportSettings(preferences: MemoryPreferences()).usePatientIDForUID == false)
        let store = ImportSettingsStore()
        #expect(store.settings == ImportSettings())
        store.load { settings }
        store.load { ImportSettings() }
        #expect(store.settings == settings)
        store.reset()
        #expect(store.settings == settings)
        store.load { ImportSettings() }
        #expect(store.settings == ImportSettings())
    }

    @Test func headersOfTheOtherFormats() {
        var analyze = Data(count: 348)
        analyze.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for (i, c) in "brain".utf8.enumerated() { bytes[14 + i] = c }
            for (i, c) in "20240102".utf8.enumerated() { bytes[293 + i] = c }
            let shorts: [(Int, Int16)] = [(40, 3), (42, 4), (44, 5), (46, 6), (70, 4)]
            for (offset, value) in shorts { raw.storeBytes(of: value.littleEndian, toByteOffset: offset, as: Int16.self) }
        }
        let header = AnalyzeImportHeader(analyze)!
        #expect(header.height == 4 && header.width == 5 && header.frames == 6)
        #expect(header.imageBytes == 4 * 5 * 6 * 2)
        #expect(String(decoding: header.databaseName, as: UTF8.self) == "brain")
        #expect(String(decoding: header.experimentDate, as: UTF8.self) == "20240102")
        #expect(AnalyzeImportHeader(Data(count: 10)) == nil)

        var biorad = Data(count: 76)
        biorad.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: UInt16(64).littleEndian, toByteOffset: 0, as: UInt16.self)
            raw.storeBytes(of: UInt16(32).littleEndian, toByteOffset: 2, as: UInt16.self)
            raw.storeBytes(of: UInt16(40000).littleEndian, toByteOffset: 4, as: UInt16.self)
        }
        let pic = BioradImportHeader(biorad)
        #expect(pic.width == 64 && pic.height == 32 && pic.frames == 40000)

        #expect(NIfTIImportRules.voxelBytes(dimensions: [3, 4, 5, 0, 1, 1, 1, 1], bytesPerVoxel: 2) == 40)
        #expect(NIfTIImportRules.voxelBytes(dimensions: [8, 4, 5, 6, 1, 1, 1, 1], bytesPerVoxel: 2) == 0)
        #expect(NIfTIImportRules.voxelOffset(0, singleFile: true) == 348)
        #expect(NIfTIImportRules.voxelOffset(-5, singleFile: false) == 0)
        #expect(NIfTIImportRules.voxelOffset(.nan, singleFile: false) == 0)
    }

    @Test func fluoViewSeriesAreNamedByTheirPositions() {
        let dimensions = [FluoViewSeries.Dimension(name: "X", size: 512), .init(name: "Y", size: 512),
                          .init(name: "Z", size: 10), .init(name: "Ch", size: 2), .init(name: "T", size: 3)]
        #expect(FluoViewSeries.counts(dimensions, pages: 60) == (10, 6))
        #expect(FluoViewSeries.description(ofSeries: 0, dimensions) == "FV T 0, Ch 0")
        #expect(FluoViewSeries.description(ofSeries: 5, dimensions) == "FV T 2, Ch 1")
    }

    @Test func unusedFluoViewDimensionsOfSizeZeroLeaveTheSeries() {
        let unused = [FluoViewSeries.Dimension(name: "", size: 0), .init(name: "T", size: 0)]
        let stack = [FluoViewSeries.Dimension(name: "X", size: 6), .init(name: "Y", size: 4),
                     .init(name: "Z", size: 3), .init(name: "Ch", size: 2)] + unused
        #expect(FluoViewSeries.counts(stack, pages: 6) == (3, 2))
        #expect(FluoViewSeries.description(ofSeries: 0, stack) == "FV Ch 0")
        #expect(FluoViewSeries.description(ofSeries: 1, stack) == "FV Ch 1")
        let flat = [FluoViewSeries.Dimension(name: "X", size: 6), .init(name: "Y", size: 4),
                    .init(name: "Z", size: 0), .init(name: "Ch", size: 3)] + unused
        #expect(FluoViewSeries.counts(flat, pages: 3) == (1, 3))
        #expect(FluoViewSeries.description(ofSeries: 2, flat) == "FV Ch 2")
    }

    @Test func fluoViewSeriesStopAtThePagesOfTheFile() {
        let stack = [FluoViewSeries.Dimension(name: "X", size: 512), .init(name: "Y", size: 512),
                     .init(name: "Z", size: 20), .init(name: "Ch", size: 3)]
        #expect(FluoViewSeries.counts(stack, pages: 60) == (20, 3))
        #expect(FluoViewSeries.counts(stack, pages: 100) == (20, 3))
        // An acquisition stopped in its second channel, and in its first.
        #expect(FluoViewSeries.counts(stack, pages: 21) == (20, 2))
        #expect(FluoViewSeries.counts(stack, pages: 20) == (20, 1))
        #expect(FluoViewSeries.counts(stack, pages: 7) == (7, 1))
        #expect(FluoViewSeries.counts(stack, pages: 0) == (1, 1))
        // Sizes of a damaged header, whose product is past any integer.
        let damaged = stack + [.init(name: "a", size: 0xFFFF_FFFF), .init(name: "b", size: 0x8000_0000),
                               .init(name: "c", size: 0xFFFF_FFFF), .init(name: "d", size: 0xFFFF_FFFF)]
        #expect(FluoViewSeries.counts(damaged, pages: 60) == (20, 3))
        for series in 0..<3 { #expect(FluoViewSeries.description(ofSeries: series, damaged).hasPrefix("FV ")) }
    }
}

/// An environment that does not depend on this computer.
private let testEnvironment = PreferenceEnvironment(viewer: true, appStore: false, hostName: "reading-room", graphicsMemory: 1 << 30)
