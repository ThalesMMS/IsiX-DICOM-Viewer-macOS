//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// The Specific Character Set (0008,0005) of a dataset the kit reads: the
// single-byte sets, the multi-byte ones without code extensions, and the
// escape sequences of ISO 2022 (PS3.3, C.12.1.1.2 and PS3.5, 6.1.2.5).

import Foundation

struct IsiXLegacyCharacterSet {
    /// A set in one half of the code table. Text below 0x80 is ASCII in all of
    /// the single-byte ones, JIS X 0201 included: 0x5C is DICOM's delimiter.
    private enum Repertoire {
        case ascii
        case singleByte(CFStringEncoding)
        /// Half-width katakana of JIS X 0201.
        case katakana
        /// Two bytes a character, in an EUC encoding whose bytes have the high bit set.
        case pairs(CFStringEncoding)
        /// The supplementary kanji of JIS X 0212, two bytes each. The system's
        /// EUC-JP does not have them; its ISO-2022-JP-2 does.
        case supplementaryKanji

        var bytesPerCharacter: Int {
            switch self {
            case .pairs, .supplementaryKanji: return 2
            case .ascii, .singleByte, .katakana: return 1
            }
        }
    }

    private static let latin1 = Repertoire.singleByte(CFStringBuiltInEncodings.isoLatin1.rawValue)

    private static func code(_ encoding: CFStringEncodings) -> CFStringEncoding { CFStringEncoding(encoding.rawValue) }

    /// The upper half of the table for a defined term, by its ISO-IR number.
    private static func upperHalf(_ registration: Int) -> Repertoire? {
        switch registration {
        case 100: return latin1
        case 101: return .singleByte(code(.isoLatin2))
        case 109: return .singleByte(code(.isoLatin3))
        case 110: return .singleByte(code(.isoLatin4))
        case 144: return .singleByte(code(.isoLatinCyrillic))
        case 127: return .singleByte(code(.isoLatinArabic))
        case 126: return .singleByte(code(.isoLatinGreek))
        case 138: return .singleByte(code(.isoLatinHebrew))
        case 148: return .singleByte(code(.isoLatin5))
        case 203: return .singleByte(code(.isoLatin9))
        case 166: return .singleByte(code(.isoLatinThai))
        case 13: return .katakana
        case 149: return .pairs(code(.EUC_KR))
        case 58: return .pairs(code(.EUC_CN))
        default: return nil
        }
    }

    /// What follows ESC, the half it changes (the lower one or not) and to what.
    private static let escapes: [(sequence: [UInt8], lower: Bool, repertoire: Repertoire)] = {
        func upper(_ sequence: String, _ registration: Int) -> ([UInt8], Bool, Repertoire) {
            (Array(sequence.utf8), false, upperHalf(registration)!)
        }
        return [(Array("(B".utf8), true, .ascii), (Array("(J".utf8), true, .ascii),
                (Array("$B".utf8), true, .pairs(code(.EUC_JP))), (Array("$(D".utf8), true, .supplementaryKanji),
                upper(")I", 13), upper("-A", 100), upper("-B", 101), upper("-C", 109), upper("-D", 110), upper("-L", 144),
                upper("-G", 127), upper("-F", 126), upper("-H", 138), upper("-M", 148), upper("-b", 203), upper("-T", 166),
                upper("$)C", 149), upper("$)A", 58)]
    }()

    /// The one encoding of the whole text, for the sets without code extensions.
    private let whole: CFStringEncoding?
    /// The upper half a value starts with; nil when only an escape sequence gives it one.
    private let initialUpper: Repertoire?
    /// Whether the terms name a set besides ASCII, Latin-1 and UTF-8.
    private let isOther: Bool
    private let usesEscapes: Bool

    /// `terms` are the values of (0008,0005); none, without a declaration.
    init(terms: [String]) {
        whole = terms.contains("GB18030") ? Self.code(.GB_18030_2000) : terms.contains("GBK") ? Self.code(.GBK_95) : nil
        // "ISO_IR 144" and "ISO 2022 IR 144" name the same set.
        let registrations = terms.map { term in
            term.hasPrefix("ISO") ? term.split(whereSeparator: { $0 == " " || $0 == "_" }).last.flatMap { Int($0) } ?? 6 : 6
        }
        initialUpper = registrations.first.flatMap(Self.upperHalf)
        isOther = registrations.contains { [87, 159].contains($0) || ($0 != 100 && Self.upperHalf($0) != nil) }
        usesEscapes = terms.contains { $0.hasPrefix("ISO 2022") }
    }

    /// The text of a value; nil when the terms add nothing to ASCII, UTF-8 and
    /// Latin-1, which the caller tells apart by itself.
    func text(of bytes: Data) -> String? {
        guard bytes.contains(where: { $0 >= 0x80 || $0 == 0x1B }) else { return nil }
        if let whole { return String(data: bytes, encoding: Self.encoding(whole)) }
        return isOther || (usesEscapes && bytes.contains(0x1B)) ? extended([UInt8](bytes)) : nil
    }

    private static func encoding(_ code: CFStringEncoding) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(code))
    }

    private func extended(_ bytes: [UInt8]) -> String {
        var text = ""
        var lower = Repertoire.ascii
        var upper = initialUpper
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x1B, let escape = Self.escapes.first(where: { bytes[(index + 1)...].starts(with: $0.sequence) }) {
                if escape.lower { lower = escape.repertoire } else { upper = escape.repertoire }
                index += 1 + escape.sequence.count
                continue
            }
            let isUpper = byte >= 0x80
            let current = isUpper ? upper ?? Self.latin1 : lower
            if byte <= 0x20 || (!isUpper && current.bytesPerCharacter == 1) {
                text.unicodeScalars.append(Unicode.Scalar(byte))
                index += 1
                // A new line, a new value and a new part of a name start with the
                // sets of the first value. One that has no upper half keeps the
                // last: some writers do not repeat its escape sequence.
                if [0x09, 0x0A, 0x0C, 0x0D, 0x3D, 0x5C, 0x5E].contains(byte) {
                    lower = .ascii
                    upper = initialUpper ?? upper
                }
                continue
            }
            let count = min(current.bytesPerCharacter, bytes.count - index)
            text += Self.character(Array(bytes[index..<(index + count)]), in: current)
            index += count
        }
        return text
    }

    /// One character; U+FFFD for a code the set does not have.
    private static func character(_ code: [UInt8], in repertoire: Repertoire) -> String {
        let decoded: String?
        switch repertoire {
        case .ascii: decoded = nil
        case .katakana: decoded = (0xA1...0xDF).contains(code[0]) ? String(Unicode.Scalar(0xFF61 + UInt32(code[0]) - 0xA1)!) : nil
        case .singleByte(let set): decoded = String(data: Data(code), encoding: encoding(set))
        case .pairs(let set):
            decoded = code.count == 2 ? String(data: Data(code.map { $0 | 0x80 }), encoding: encoding(set)) : nil
        case .supplementaryKanji:
            let escaped = [0x1B] + Array("$(D".utf8) + code + [0x1B] + Array("(B".utf8)
            decoded = code.count == 2 ? String(data: Data(escaped), encoding: encoding(Self.code(.ISO_2022_JP_2))) : nil
        }
        return decoded.flatMap { $0.isEmpty ? nil : $0 } ?? "\u{FFFD}"
    }
}
