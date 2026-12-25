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

/// The comments and the Study ID of a file, read as the import reads them.
struct FreeTextDecodingTests {
    func read(_ bytes: [UInt8], declaring characterSet: String?) -> String {
        let encodings = DICOMCharacterSet.encodings(forSpecificCharacterSet: characterSet)
        return (bytes.map { CChar(bitPattern: $0) } + [0]).withUnsafeBufferPointer {
            DICOMTextDecoding.freeText($0.baseAddress!, encodings: encodings)
        }
    }

    /// Commas, slashes, carets and line breaks included.
    static let comment = "Dor torácica prévia, às 10/12\\13; a^b=c.\r\nSegunda linha\nterceira"

    @Test func accentsAreReadInTheCharacterSetOfTheFile() {
        #expect(read(Array(Self.comment.utf8), declaring: "ISO_IR 192") == Self.comment)
        #expect(read([UInt8](Self.comment.data(using: .isoLatin1)!), declaring: "ISO_IR 100") == Self.comment)
        #expect(read(Array("É2".utf8), declaring: "ISO_IR 192") == "É2")
    }

    @Test func otherAlphabetsAreReadInTheirs() {
        let cyrillic = String.Encoding(rawValue: DICOMCharacterSet.encoding(forDICOMCharacterSet: "ISO_IR 144"))
        #expect(read([UInt8]("Боль в груди,\nдавно".data(using: cyrillic)!), declaring: "ISO_IR 144") == "Боль в груди,\nдавно")
        // 山田 in JIS X 0208 between its escape sequences, and ASCII on the next line.
        let japanese: [UInt8] = [0x1B, 0x24, 0x42, 0x3B, 0x33, 0x45, 0x44, 0x1B, 0x28, 0x42] + Array(", ok\nCT 1/2".utf8)
        #expect(read(japanese, declaring: "\\ISO 2022 IR 87") == "山田, ok\nCT 1/2")
        #expect(read(Array("胸の痛み、\n以前".utf8), declaring: "ISO_IR 192") == "胸の痛み、\n以前")
    }

    @Test(arguments: [nil, "ISO_IR 100", "ISO_IR 192", "ISO_IR 144", "\\ISO 2022 IR 87", "GB18030"])
    func asciiStaysTheSame(characterSet: String?) {
        let text = "Chest pain, 10/12\\13; a^b=c.\r\nSecond line"
        #expect(read(Array(text.utf8), declaring: characterSet) == text)
        #expect(read([], declaring: characterSet) == "")
    }

    @Test func textOfAnotherCharacterSetThanDeclaredIsNotLost() {
        #expect(read([UInt8]("Dor torácica\nprévia".data(using: .isoLatin1)!), declaring: "ISO_IR 192") == "Dor torácica\nprévia")
    }
}
