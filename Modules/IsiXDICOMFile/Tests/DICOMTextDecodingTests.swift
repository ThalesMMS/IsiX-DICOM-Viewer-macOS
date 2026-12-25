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

/// The text of a file in the character sets it declares, through the table of
/// the application, by the reader of the import and by that of the viewer.
@Suite struct DICOMTextDecodingTests {
    static let toChinese: [UInt8] = [0x1B, 0x24, 0x29, 0x41], toKorean: [UInt8] = [0x1B, 0x24, 0x29, 0x43]
    static let toKanji: [UInt8] = [0x1B, 0x24, 0x42], toMoreKanji: [UInt8] = [0x1B, 0x24, 0x28, 0x44], toASCII: [UInt8] = [0x1B, 0x28, 0x42]

    /// The import's reading of `bytes`, which the viewer's has to equal.
    func read(_ bytes: [UInt8], _ declared: String, sourceLocation: SourceLocation = #_sourceLocation) -> String {
        let imported = DICOMCharacterSet.decoded(bytes, declaring: declared)
        let set = DICOMCharacterSet(code: declared)
        let viewed = withExtendedLifetime(set) {
            bytes.map { CChar(bitPattern: $0) }.withUnsafeBufferPointer {
                DICOMCharacterSet.string(withBytes: $0.baseAddress, length: UInt32(bytes.count), encodings: set.encodings)
            }
        }
        #expect(viewed == imported, sourceLocation: sourceLocation)
        return imported
    }

    /// The examples of PS3.5, annexes H, I and K, and the terms beside them.
    @Test func eastAsianNamesAreReadInTheirCharacterSets() {
        let chinese = Array("Zhang^XiaoDong=".utf8) + Self.toChinese + [0xD5, 0xC5, 0x5E] + Self.toChinese + [0xD0, 0xA1, 0xB6, 0xAB, 0x3D]
        #expect(read(chinese, "\\ISO 2022 IR 58") == "Zhang^XiaoDong=张^小东=")
        #expect(read([0xB3, 0xC2, 0x5E, 0xC7, 0xBF], "GBK") == "陈^强")
        #expect(read([0xD5, 0xC5, 0x5E, 0xD0, 0xA1, 0xB6, 0xAB], "GBK") == "张^小东")

        // JIS X 0212 alone, and after JIS X 0208.
        for declared in ["\\ISO 2022 IR 159", "\\ISO 2022 IR 87\\ISO 2022 IR 159", "ISO 2022 IR 87\\ISO 2022 IR 159"] {
            #expect(read(Array("Name=".utf8) + Self.toMoreKanji + [0x30, 0x21] + Self.toASCII + Array("^x".utf8), declared) == "Name=丂^x")
        }
        let japanese = Array("Yamada^Tarou=".utf8) + Self.toKanji + [0x3B, 0x33, 0x45, 0x44] + Self.toASCII + [0x5E]
            + Self.toKanji + [0x42, 0x40, 0x4F, 0x3A] + Self.toASCII
        #expect(read(japanese, "\\ISO 2022 IR 87") == "Yamada^Tarou=山田^太郎")
        // As a C-FIND asks for it, with its wildcards.
        #expect(read([0x2A] + Self.toKanji + [0x3B, 0x33, 0x45, 0x44] + Self.toASCII + [0x2A], "\\ISO 2022 IR 87") == "*山田*")
        #expect(read([0x2A] + Self.toKorean + [0xFB, 0xF3, 0x3F, 0x2A], "\\ISO 2022 IR 149") == "*洪?*")
        let korean = Array("Hong^Gildong=".utf8) + Self.toKorean + [0xFB, 0xF3, 0x5E] + Self.toKorean + [0xD1, 0xCE, 0xD4, 0xD7]
        #expect(read(korean, "\\ISO 2022 IR 149") == "Hong^Gildong=洪^吉洞")
    }

    /// The byte of the backslash is also the second one of 顎 in JIS X 0208 and of 乗 in GB18030.
    @Test func theFirstValueEndsAtASeparatorAndNotInsideACharacter() {
        let jaw = Self.toKanji + [0x33, 0x5C, 0x34, 0x58] + Self.toASCII, second = Array("\\CT2".utf8)
        for declared in ["\\ISO 2022 IR 87", "ISO 2022 IR 6\\ISO 2022 IR 87", "ISO 2022 IR 13\\ISO 2022 IR 87"] {
            #expect(DICOMTextDecoding.firstValue(jaw + second, declaring: declared) == jaw)
            #expect(read(jaw, declared) == "顎関")
        }
        let chinese: [UInt8] = [0x81, 0x5C, 0x78]
        #expect(read(chinese, "GB18030") == "乗x")
        #expect(DICOMTextDecoding.firstValue(chinese + second, declaring: "GB18030") == chinese)
        #expect(DICOMTextDecoding.firstValue(chinese + second, declaring: "ISO_IR 100") == [chinese[0]])
        for declared in ["ISO_IR 192", "ISO_IR 100", "ISO 2022 IR 13\\ISO 2022 IR 87", nil] {
            #expect(DICOMTextDecoding.firstValue(Array("CT1".utf8) + second, declaring: declared) == Array("CT1".utf8))
        }
        #expect(DICOMTextDecoding.firstValue([], declaring: nil) == [])
    }

    @Test func latin9HasTheEuroSign() {
        #expect(read([0x35, 0xA4], "ISO_IR 203") == "5€")
        #expect(read([0x35, 0x1B, 0x2D, 0x62, 0xA4], "\\ISO 2022 IR 203") == "5€")
        #expect(read([0x35, 0xA4], "ISO_IR 100") == "5¤")
    }

    /// 0x5E, the code of `^`, is the second byte of 126 of its characters.
    @Test(arguments: ["GB18030", "GBK"]) func aCharacterOfGB18030IsNotCutAtADelimiter(declared: String) {
        let encoding = String.Encoding(rawValue: DICOMCharacterSet.encoding(forDICOMCharacterSet: declared))
        for text in ["陈^繼强", "王璣", "張觀^明", "Wang^Ji=王^璣", "過敏 觀察", "王^小东", "繼^繼=觀", "a\\觀\r\n^璣"] {
            #expect(read([UInt8](text.data(using: encoding)!), declared) == text)
        }
        // Four bytes a character, in GB18030 alone; found under the other name, it is read too.
        let four: [UInt8] = [0x95, 0x32, 0x82, 0x36]
        #expect(read(four + [0x5E] + four + [0xB3, 0xC2], declared) == "𠀀^𠀀陈")
    }

    @Test func aTextCutInACharacterKeepsTheOthers() {
        let description = "CRÂNIO E CORAÇÃO"
        #expect(read(Array(description.utf8.dropLast(2)), "ISO_IR 192") == "CRÂNIO E CORAÇ")
        #expect(read(Array("SILVA^JO".utf8) + [0xC3], "ISO_IR 192") == "SILVA^JO")
        #expect(read(Array("SILVA^JO".utf8) + [0xC3, 0x20], "ISO_IR 192") == "SILVA^JO") // of an even length
        #expect(read(Array("山田".utf8.dropLast()), "ISO_IR 192") == "山")
        #expect(read([0xB3, 0xC2, 0xC7], "GB18030") == "陈")
        #expect(read([0xB3, 0xC2, 0x95, 0x32, 0x82], "GB18030") == "陈")
        #expect(read(Self.toKorean + [0xFB, 0xF3, 0xD1], "\\ISO 2022 IR 149") == "洪")
        #expect(read(Self.toKanji + [0x3B, 0x33, 0x45], "\\ISO 2022 IR 87") == "山")
        #expect(read(Self.toKanji + [0x3B, 0x33, 0x45, 0x20], "\\ISO 2022 IR 87") == "山")
    }

    @Test func aTextInAnotherCharacterSetThanDeclaredIsReadAsLatin1() {
        for text in ["GONÇALVES^JOSÉ", "JOSÉ", "SILVA^INÊS", "JOSÉ^MARIA", "CRÂNIO E PÉ", "André"] {
            #expect(read([UInt8](text.data(using: .isoLatin1)!), "ISO_IR 192") == text)
        }
        #expect(read(Self.toKanji + [0x7E, 0x7E], "\\ISO 2022 IR 87") == "~~") // no such character
    }

    /// A text goes in GBK only when it has all its characters, and in a set of
    /// escape sequences only when they can be written.
    @Test func whatIsWrittenStaysInTheCharacterSetDeclared() {
        func document(_ text: String, _ declared: String) -> (String?, [UInt8]?) {
            let made = DICOMCharacterSet.document(with: [.ofStudy(text)], ofFileDeclaring: declared)
            return (made.characterSet, made.values[0])
        }
        #expect(document("陈强", "GBK") == ("GBK", [0xB3, 0xC2, 0xC7, 0xBF]))
        for (text, declared) in [("Paweł", "GBK"), ("陈强", "ISO 2022 IR 58"), ("山", "\\ISO 2022 IR 159")] {
            #expect(document(text, declared) == ("ISO_IR 192", Array(text.utf8)))
        }
    }
}
