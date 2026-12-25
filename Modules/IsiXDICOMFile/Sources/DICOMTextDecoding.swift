/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, Êversion 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ÊSee the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ÊIf not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: Ê OsiriX
 ÊCopyright (c) OsiriX Team
 ÊAll rights reserved.
 ÊDistributed under GNU - LGPL
 Ê
 ÊSee http://www.osirix-viewer.com/copyright.html for details.
 Ê Ê This software is distributed WITHOUT ANY WARRANTY; without even
 Ê Ê the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 Ê Ê PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation

/// The bytes of a DICOM text value read into a string, as dcmtk 3.6's
/// convertString reads them and as +[DicomFile stringWithBytes:encodings:]
/// always did: in the value's first character set, switching at each ISO 2022
/// escape sequence, and back to the first one at each delimiter (a line break,
/// a form feed, and, in a person name, `^` and `=`). Those two are no
/// delimiters inside the multi-byte Japanese sets, nor `^` as the second byte
/// of a character of GB18030 or GBK.
///
/// Bytes the character set does not have do not take the text around them
/// away: a character cut at the end of the value is left out, and what is
/// otherwise not in the character set declared is read as Latin-1, which most
/// such text is in. The log is told, of the length and not of the text.
public enum DICOMTextDecoding {

    /// `length` bytes of `bytes`, up to its NUL when nil, read starting in
    /// `encodings[0]`. `encodingForTerm` answers the encoding of an ISO 2022
    /// term ("ISO 2022 IR 100"); it is asked only at an escape sequence.
    public static func decode(_ bytes: UnsafePointer<CChar>, length: Int? = nil, encodings: UnsafePointer<UInt>,
                              encodingForTerm: (String) -> UInt) -> NSMutableString {
        let fromLength = length ?? strlen(bytes)
        let result = NSMutableString()
        var checkPNDelimiters = true
        var currentEncoding = encodings[0]
        var position = 0
        var first = 0        // where the characters not yet converted start
        var current = 0      // the next byte
        var escapeLength = 0
        var isAsDeclared = true   // whether the characters converted so far were in their character set

        func append(from start: Int, length: Int, endsValue: Bool = false) {
            let read = text(bytes + start, length: length, encoding: currentEncoding, mayBeCut: endsValue && isAsDeclared)
            result.append(read.text)
            isAsDeclared = isAsDeclared && read.isAsDeclared
        }

        while position < fromLength {
            let c0 = UInt8(bitPattern: bytes[current])
            current += 1
            if c0 >= 0x81, c0 != 0xFF, current < fromLength, currentEncoding == gb18030 || currentEncoding == gbk {
                // The rest of a character of two bytes, or half of the rest of one of four.
                let c1 = UInt8(bitPattern: bytes[current])
                if c1 >= 0x40 || (0x30...0x39).contains(c1) {
                    current += 1
                    position += 2
                    continue
                }
            }
            let isEscape = c0 == 0x1B
            let isDelimiter = c0 == 0x0A || c0 == 0x0C || c0 == 0x0D
                || ((c0 == 0x5E || c0 == 0x3D) && checkPNDelimiters)

            if isEscape || isDelimiter {
                let convertLength = current - first - 1
                if convertLength - (escapeLength + 1) >= 0 {
                    append(from: first, length: convertLength)
                }
            }

            if isEscape {
                // At least two more characters name the new character set.
                escapeLength = 2
                if position + escapeLength < fromLength {
                    var term: String?
                    let c1 = UInt8(bitPattern: bytes[current])
                    let c2 = UInt8(bitPattern: bytes[current + 1])
                    current += 2
                    switch (c1, c2) {
                    case (0x28, 0x42): term = "ISO 2022 IR 6"       // ASCII
                    case (0x2D, 0x41): term = "ISO 2022 IR 100"     // Latin alphabet No. 1
                    case (0x2D, 0x42): term = "ISO 2022 IR 101"     // Latin alphabet No. 2
                    case (0x2D, 0x43): term = "ISO 2022 IR 109"     // Latin alphabet No. 3
                    case (0x2D, 0x44): term = "ISO 2022 IR 110"     // Latin alphabet No. 4
                    case (0x2D, 0x4C): term = "ISO 2022 IR 144"     // Cyrillic
                    case (0x2D, 0x47): term = "ISO 2022 IR 127"     // Arabic
                    case (0x2D, 0x46): term = "ISO 2022 IR 126"     // Greek
                    case (0x2D, 0x48): term = "ISO 2022 IR 138"     // Hebrew
                    case (0x2D, 0x4D): term = "ISO 2022 IR 148"     // Latin alphabet No. 5
                    case (0x29, 0x49): term = "ISO 2022 IR 13"      // Japanese
                    case (0x28, 0x4A): term = "ISO 2022 IR 13"      // Japanese, as dcmtk reads it
                    case (0x2D, 0x54): term = "ISO 2022 IR 166"     // Thai
                    case (0x2D, 0x62): term = "ISO 2022 IR 203"     // Latin alphabet No. 9
                    case (0x24, 0x42): term = "ISO 2022 IR 87"      // Japanese, multi-byte
                    case (0x24, 0x28):                              // Japanese, multi-byte
                        escapeLength = 3
                        if position + escapeLength < fromLength {
                            let c3 = UInt8(bitPattern: bytes[current])
                            current += 1
                            if c3 == 0x44 { term = "ISO 2022 IR 159" }
                        }
                    case (0x24, 0x29):                              // Korean or simplified Chinese, multi-byte
                        escapeLength = 3
                        if position + escapeLength < fromLength {
                            let c3 = UInt8(bitPattern: bytes[current])
                            current += 1
                            if c3 == 0x43 { term = "ISO 2022 IR 149" } else if c3 == 0x41 { term = "ISO 2022 IR 58" }
                        }
                    default: break
                    }

                    if let term {
                        currentEncoding = encodingForTerm(term)
                        checkPNDelimiters = term != "ISO 2022 IR 87" && term != "ISO 2022 IR 159"
                        // The multi-byte Japanese sets keep their escape sequence in the bytes converted.
                        first = checkPNDelimiters ? current : current - (escapeLength + 1)
                    } else {
                        NSLog("*** key == nil")
                    }
                    position += escapeLength
                    if checkPNDelimiters { escapeLength = 0 }
                }
                if position >= fromLength { NSLog("incomplete sequence") }
            } else if isDelimiter {
                result.append(delimiter(c0))
                if currentEncoding != encodings[0] {
                    currentEncoding = encodings[0]
                    checkPNDelimiters = true
                }
                first = current
            }
            position += 1
        }

        // What is left after the last delimiter or escape sequence.
        let convertLength = current - first
        if convertLength > 0 && first + convertLength <= fromLength && convertLength - (escapeLength + 1) >= 0 {
            append(from: first, length: convertLength, endsValue: true)
        }
        return result
    }

    private static let gb18030 = DICOMCharacterSet.encoding(forDICOMCharacterSet: "GB18030")
    private static let gbk = DICOMCharacterSet.encoding(forDICOMCharacterSet: "GBK")
    private static let korean = DICOMCharacterSet.encoding(forDICOMCharacterSet: "ISO 2022 IR 149")

    /// `length` bytes in one encoding, and whether they are in it, but for a
    /// character cut at the end of a value that `mayBeCut`.
    private static func text(_ bytes: UnsafePointer<CChar>, length: Int, encoding: UInt,
                             mayBeCut: Bool) -> (text: String, isAsDeclared: Bool) {
        func read(_ encoding: UInt, from start: Int = 0, to end: Int) -> String? {
            NSString(bytes: bytes + start, length: end - start, encoding: encoding) as String?
        }
        if let text = read(encoding, to: length) { return (text, true) }
        // GB18030 has the characters of GBK, and more that are found under its name.
        let wider = encoding == gbk ? gb18030 : encoding
        if wider != encoding, let text = read(wider, to: length) { return (text, true) }

        // The multi-byte Japanese sets have two bytes for each character after their escape sequence, ESC $ B or ESC $ ( D.
        var escape = 0
        if length > 3, bytes[0] == 0x1B, bytes[1] == 0x24 {
            if bytes[2] == 0x42 { escape = 3 } else if bytes[2] == 0x28, bytes[3] == 0x44 { escape = 4 }
        }
        let complete: Int?
        if escape > 0 {
            complete = (length - escape) % 2 == 1 ? length - 1 : bytes[length - 1] == 0x20 ? length - 2 : nil
        } else {
            complete = mayBeCut ? lengthBeforeCutCharacter(bytes, length: length, encoding: wider) : nil
        }
        if let complete, complete >= escape, let text = read(wider, to: complete) {
            NSLog("A DICOM text ends inside a character: the last %ld of its %ld bytes are left out", length - complete, length)
            return (text, true)
        }
        NSLog("%ld bytes of a DICOM text are not in the character set it declares: they are read as Latin-1", length)
        return (read(String.Encoding.isoLatin1.rawValue, from: escape, to: length) ?? "", false)
    }

    /// The length of the characters before the one the text is cut in, but for
    /// the spaces that complete a value; nil when it is not cut.
    private static func lengthBeforeCutCharacter(_ bytes: UnsafePointer<CChar>, length: Int, encoding: UInt) -> Int? {
        func byte(_ index: Int) -> UInt8 { UInt8(bitPattern: bytes[index]) }
        var end = length
        while end > 0, byte(end - 1) == 0x20 { end -= 1 }
        let isUTF8 = encoding == String.Encoding.utf8.rawValue
        var start = 0, isASCII = true
        while start < end {
            let lead = byte(start)
            var count = 1
            if isUTF8 {
                switch lead {
                case 0xC2...0xDF: count = 2
                case 0xE0...0xEF: count = 3
                case 0xF0...0xF4: count = 4
                default: break
                }
            } else if encoding == gb18030, (0x81...0xFE).contains(lead) {
                count = start + 1 < end && (0x30...0x39).contains(byte(start + 1)) ? 4 : 2
            } else if encoding == korean, (0x81...0xFE).contains(lead) {
                count = 2
            }
            if start + count > end {
                guard isUTF8 else { return start }
                // One byte after ASCII alone is rather a letter of Latin-1, as the
                // É of JOSÉ, unless it starts the accented letters of UTF-8.
                if isASCII, start + 1 == end, !(0xC2...0xC5).contains(lead) { return nil }
                return (start + 1..<end).allSatisfy { byte($0) & 0xC0 == 0x80 } ? start : nil
            }
            isASCII = isASCII && lead < 0x80
            start += count
        }
        return nil
    }

    /// The first of the values, separated by backslashes, of `bytes` that
    /// declare `characterSet`. The byte of the backslash is no separator as the
    /// second byte of a character: in the multi-byte Japanese sets, after their
    /// escape sequence, and in GB18030 and GBK.
    public static func firstValue(_ bytes: [UInt8], declaring characterSet: String?) -> [UInt8] {
        let encoding = DICOMCharacterSet.encodings(forSpecificCharacterSet: characterSet)[0]
        let isChinese = encoding == gb18030 || encoding == gbk
        var isJapanese = false
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            let next = index + 1 < bytes.count ? bytes[index + 1] : 0
            switch byte {
            case 0x5C where !isJapanese:
                return Array(bytes[..<index])
            case 0x1B:
                let sequence = bytes[(index + 1)...]
                let isShort = sequence.starts(with: [0x24, 0x42])
                isJapanese = isShort || sequence.starts(with: [0x24, 0x28, 0x44])
                index += isJapanese ? (isShort ? 3 : 4) : 1
            case 0x0A, 0x0C, 0x0D:
                isJapanese = false
                index += 1
            case 0x21...0x7E where isJapanese:
                index += 2
            case 0x81...0xFE where isChinese && (next >= 0x40 || (0x30...0x39).contains(next)):
                index += 2
            default:
                index += 1
            }
        }
        return bytes
    }

    /// A comment or another text of no fixed form, NUL-terminated, in the
    /// character sets of its file, with its punctuation and line breaks. Text
    /// that is not in the character set its file declares is read as Latin-1
    /// rather than lost.
    public static func freeText(_ bytes: UnsafePointer<CChar>, encodings: UnsafePointer<UInt>) -> String {
        let length = strlen(bytes)
        if memchr(bytes, 0x1B, length) != nil {
            return decode(bytes, encodings: encodings) { DICOMCharacterSet.encoding(forDICOMCharacterSet: $0) } as String
        }
        // Without an escape sequence all of it is in the first character set.
        return text(bytes, length: length, encoding: encodings[0], mayBeCut: true).text
    }

    private static func delimiter(_ c: UInt8) -> String {
        switch c {
        case 0x0A: return "\n"
        case 0x0C: return "\u{0C}"
        case 0x0D: return "\r"
        case 0x5E: return "^"
        default: return "="
        }
    }
}
