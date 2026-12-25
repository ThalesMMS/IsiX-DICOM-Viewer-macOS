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
@testable import IsiXDICOMFile
import Testing

struct StructuredReportConversionTests {
    typealias Conversion = StructuredReportConversion

    /// An element of explicit (or, without `vr`, implicit) little endian.
    func element(_ group: UInt8, _ number: UInt8, _ vr: String?, _ value: String) -> Data {
        let count = UInt8(value.utf8.count)
        return Data([group, 0, number, 0]) + (vr.map { Data($0.utf8) + [count, 0] } ?? Data([count, 0, 0, 0])) + Data(value.utf8)
    }

    /// A file that declares `characterSet` in `syntax`, nil for a data set alone.
    func file(_ characterSet: String?, syntax: String? = "1.2.840.10008.1.2.1\0", explicit: Bool = true) -> Data {
        var data = Data()
        if let syntax { data = Data(count: 128) + Data("DICM".utf8) + element(2, 0x10, "UI", syntax) }
        data += element(8, 1, explicit ? "UI" : nil, "1.2.")
        if let characterSet { data += element(8, 5, explicit ? "CS" : nil, characterSet) }
        return data + element(8, 0x60, explicit ? "CS" : nil, "SR") + element(0x10, 0x10, explicit ? "PN" : nil, "ISO 2022 IR 100 ")
    }

    @Test func textThatLacksTheEscapesIsDeclaredAsWhatItIs() {
        let latin = "ISO_IR 100", assumed = "ISO_IR 101"
        for declared in ["\\ISO 2022 IR 100", "ISO 2022 IR 6\\ISO 2022 IR 100", "ISO 2022 IR 100 "] {
            #expect(Conversion.plainCharacterSet(for: declared, assumed: assumed) == latin)
            #expect(Conversion.declaringPlainCharacterSet(file(declared), assumed: assumed) == file(latin))
        }
        #expect(Conversion.plainCharacterSet(for: "\\ISO 2022 IR 144", assumed: assumed) == "ISO_IR 144")
        for declared in ["", "ISO_IR 6", "ISO 2022 IR 6 "] {
            #expect(Conversion.declaringPlainCharacterSet(file(declared), assumed: assumed) == file(assumed))
        }
        // An odd length is padded, and an implicit data set has another header.
        #expect(Conversion.declaringPlainCharacterSet(file("ISO 2022 IR 13"), assumed: assumed) == file("ISO_IR 13 "))
        let implicit = "1.2.840.10008.1.2\0"
        #expect(Conversion.declaringPlainCharacterSet(file("\\ISO 2022 IR 100", syntax: implicit, explicit: false), assumed: assumed)
                == file(latin, syntax: implicit, explicit: false))
        #expect(Conversion.declaringPlainCharacterSet(file("\\ISO 2022 IR 100", syntax: nil), assumed: assumed) == file(latin, syntax: nil))
    }

    @Test func thereIsNothingElseToDeclareForTheOthers() {
        for declared in ["ISO_IR 100", "ISO_IR 192", "GB18030 ", "\\ISO 2022 IR 87", "\\ISO 2022 IR 149", "\\ISO 2022 IR 100\\ISO 2022 IR 144", "ISO-8859-1"] {
            #expect(Conversion.declaringPlainCharacterSet(file(declared), assumed: "ISO_IR 100") == nil, "\(declared)")
        }
        // Without the element, dsr2html is told; a compressed or big endian data set is not read.
        #expect(Conversion.declaringPlainCharacterSet(file(nil), assumed: "ISO_IR 100") == nil)
        for syntax in ["1.2.840.10008.1.2.1.99", "1.2.840.10008.1.2.2\0"] {
            #expect(Conversion.declaringPlainCharacterSet(file("\\ISO 2022 IR 100", syntax: syntax), assumed: "ISO_IR 100") == nil)
        }
        for length in [0, 3, 131, 140, 165, 175] {
            #expect(Conversion.declaringPlainCharacterSet(file("\\ISO 2022 IR 100").prefix(length), assumed: "ISO_IR 100") == nil)
        }
    }

    @Test func theCharacterSetOfThePreferenceIsAssumedWhenTheConverterTakesIt() {
        for term in ["ISO_IR 144", "GB18030", "ISO_IR 192"] { #expect(Conversion.assumedCharacterSet(term) == term) }
        for other in [nil, "", "WINDOWS-1251", "ISO 2022 IR 87"] { #expect(Conversion.assumedCharacterSet(other) == "ISO_IR 100") }
        #expect(Conversion.arguments(input: "in", output: "out", assumed: "ISO_IR 144").suffix(5) == ["+Ca", "ISO_IR 144", "+U8", "in", "out"])
    }

    @Test func aPageIsTakenOnlyWhole() {
        let whole = "<?xml version=\"1.0\"?><html><body>Finding: %@</body></html>"
        func page(_ text: String) -> Data { Data(whole.replacing("%@", with: text).utf8) }
        #expect(Conversion.isWholeXML(page("\u{80F8}\u{90E8}")))
        #expect(!Conversion.isWholeXML(page("\u{1B}$B1&\u{1B}(B")) && !Conversion.isWholeXML(page("text").dropLast(8)) && !Conversion.isWholeXML(Data()))
        #expect(!Conversion.isWholeXML(page("Jos").dropLast(14) + [0xE9] + Data("</body></html>".utf8)))
        // A form feed is text in DICOM, and not in XML.
        #expect(!Conversion.isWholeXML(page("a\u{0C}b")))
        #expect(Conversion.withoutControlCharacters(page("a\u{0C}b")) == page("a b") && Conversion.withoutControlCharacters(page("a\tb\n\u{1B}")) == nil)
    }

    /// The attempts: what is run, in order, for the statuses the converter answers.
    @Test func aReportThatFailsIsTriedAsWhatItIsAndThenAsItWas() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("report.dcm").path, output = folder.appendingPathComponent("report.xml").path
        func attempts(_ characterSet: String, _ statuses: [Int32?], page: String = "<html/>") throws -> (made: Bool, runs: [String]) {
            try file(characterSet).write(to: URL(fileURLWithPath: source))
            var runs: [String] = []
            let made = Conversion.convert(source, to: output, whenAbsent: nil) { arguments in
                let input = arguments[arguments.count - 2]
                runs.append((input == source ? "source" : "copy") + (arguments.contains("+U8") ? " utf8" : ""))
                #expect(FileManager.default.contents(atPath: input) == (input == source ? file(characterSet) : file("ISO_IR 100")))
                #expect(!FileManager.default.fileExists(atPath: output))
                try? Data(page.utf8).write(to: URL(fileURLWithPath: output))
                return statuses[runs.count - 1]
            }
            #expect(FileManager.default.fileExists(atPath: output) == made)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == (made ? 2 : 1))
            return (made, runs)
        }
        #expect(try attempts("ISO_IR 192", [0]) == (true, ["source utf8"]))
        #expect(try attempts("ISO_IR 192", [0], page: "<html>") == (false, ["source utf8"]))
        #expect(try attempts("\\ISO 2022 IR 100", [4, 0]) == (true, ["source utf8", "copy utf8"]))
        #expect(try attempts("\\ISO 2022 IR 100", [4, 4, 4]) == (false, ["source utf8", "copy utf8", "source"]))
        #expect(try attempts("ISO-8859-1", [4, 0]) == (true, ["source utf8", "source"]))
        // Stopped, or out of time: no more attempts.
        #expect(try attempts("\\ISO 2022 IR 100", [nil]) == (false, ["source utf8"]))
        #expect(try attempts("\\ISO 2022 IR 100", [4, nil]) == (false, ["source utf8", "copy utf8"]))
    }
}
