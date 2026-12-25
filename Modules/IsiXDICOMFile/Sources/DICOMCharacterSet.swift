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
import IsiXPreferences

/// A Specific Character Set (0008,0005) and the string encodings it names.
///
/// The table is the one the app has always read text with: the DICOM terms,
/// written with spaces, hyphens or underscores and in any case, and the
/// Windows code page names some equipment writes instead. A value with several
/// terms gives one encoding per term, ten at most, the first being the one the
/// text starts in.
@objc(DCMCharacterSet)
public final class DICOMCharacterSet: NSObject, NSCopying {
    /// The value as the file states it.
    @objc public let characterSet: String
    // The instance variables of the former Horos and OsiriX plugin SDK
    // (encoding, encodings and _characterSet), which a plugin reads at the
    // offset the application exports for each: stored fields with the type the
    // C declaration has in memory, public so that the application's link
    // reaches them, never constant, lazy or observed. The text of the value is
    // a copy of the one above, written when the set is made.
    /// The encoding of the first term.
    @objc public internal(set) var encoding: UInt = 0
    public var storage: UnsafeMutablePointer<UInt>?
    public var _characterSet: NSString?

    /// The encodings of the terms, in order, ten slots, zero after the last.
    @objc public var encodings: UnsafeMutablePointer<UInt> { storage! }

    /// A copy of `other`, as the plugin SDK of Horos and OsiriX made one.
    @objc(initWithCharacterSet:)
    public convenience init(characterSet other: DICOMCharacterSet?) {
        self.init(code: other?.characterSet ?? "")
    }

    @objc(initWithCode:)
    public init(code characterSet: String) {
        self.characterSet = characterSet
        _characterSet = characterSet as NSString
        let storage = UnsafeMutablePointer<UInt>.allocate(capacity: 10)
        self.storage = storage
        storage.initialize(repeating: 0, count: 10)
        storage[0] = String.Encoding.isoLatin1.rawValue
        for (index, term) in characterSet.components(separatedBy: "\\").enumerated() {
            if index < 10 {
                storage[index] = Self.encoding(forDICOMCharacterSet: term)
            } else {
                NSLog("Encoding number >= 10 ???")
            }
        }
        encoding = storage[0]
        super.init()
    }

    deinit { storage?.deallocate() }

    public func copy(with zone: NSZone? = nil) -> Any { DICOMCharacterSet(code: characterSet) }

    public override var description: String { characterSet }

    /// What to read a file's text as when it does not say.
    ///
    /// The standard's default is the ASCII repertoire, which this reads as
    /// Latin-1; equipment that predates Specific Character Set writes the bytes
    /// of whatever code page the operating system had, and in Russia that is
    /// Windows-1251. Nothing in such a file tells one from the other, so the
    /// choice is the reader's, made once in the preferences:
    /// `DefaultCharacterSetWhenAbsent` holds a DICOM term or a code page name and
    /// is empty by default. It applies only when the attribute is absent.
    @objc public static func characterSetWhenAbsent() -> String? {
        characterSetWhenAbsent(in: UserDefaults.standard)
    }

    /// The choice as `preferences` hold it; nil when empty.
    public static func characterSetWhenAbsent(in preferences: any PreferenceStore) -> String? {
        let chosen = preferences[DatabasePreferences.defaultCharacterSetWhenAbsent] ?? ""
        return chosen.isEmpty ? nil : chosen
    }

    /// What a document is to declare as its Specific Character Set for text it
    /// carries byte for byte from a file that declares `declared`, so that the
    /// text reads there as it reads in the file.
    ///
    /// That is what the file declares. A file that declares nothing, or the
    /// ASCII repertoire, and has other characters all the same is read as
    /// `whenAbsent` or Latin-1, and the document says so: another system has no
    /// way to know. Nil when there is nothing to say, the file declaring
    /// nothing and the text being ASCII.
    public static func declaration(forTextOfFileDeclaring declared: String?, isASCII: Bool,
                                   whenAbsent: String? = characterSetWhenAbsent()) -> String? {
        let stated = declared.flatMap { $0.isEmpty ? nil : $0 }
        if isASCII { return stated }
        let read = stated ?? whenAbsent ?? "ISO_IR 100"
        return normalized(read) == "ISO IR 6" ? "ISO_IR 100" : read
    }

    /// A text of a document about a study, one of whose files the document is made from.
    public enum DocumentText: Equatable, Sendable {
        /// The bytes of the file.
        case ofFile([UInt8])
        /// A text the study has in the index.
        case ofStudy(String)

        var isASCII: Bool {
            switch self {
            case .ofFile(let bytes): bytes.allSatisfy { $0 < 0x80 }
            case .ofStudy(let text): text.utf8.allSatisfy { $0 < 0x80 }
            }
        }
    }

    /// What a document made from a file that declares `declared` is to declare,
    /// nil for nothing, and the bytes of its `texts` in that, nil for those
    /// there are not.
    ///
    /// The bytes of the file stay as they are, and the texts of the study go in
    /// what the file declares. When one of them does not fit there, the
    /// document is in UTF-8 and all its texts are converted.
    public static func document(with texts: [DocumentText?], ofFileDeclaring declared: String?,
                                whenAbsent: String? = characterSetWhenAbsent()) -> (characterSet: String?, values: [[UInt8]?]) {
        let characterSet = declaration(forTextOfFileDeclaring: declared, isASCII: texts.allSatisfy { $0?.isASCII ?? true },
                                       whenAbsent: whenAbsent)
        var values: [[UInt8]?] = []
        for text in texts {
            switch text {
            case nil: values.append(nil)
            case .ofFile(let bytes)?: values.append(bytes)
            case .ofStudy(let text)?:
                guard let bytes = encoded(text, forReadersOf: characterSet) else {
                    let converted = texts.map { text -> [UInt8]? in
                        switch text {
                        case nil: nil
                        case .ofFile(let bytes)?: Array(decoded(bytes, declaring: characterSet).utf8)
                        case .ofStudy(let text)?: Array(text.utf8)
                        }
                    }
                    return ("ISO_IR 192", converted)
                }
                values.append(bytes)
            }
        }
        return (characterSet, values)
    }

    /// The text of the bytes of a file that declares `characterSet`, as the import reads it.
    public static func decoded(_ bytes: [UInt8], declaring characterSet: String?) -> String {
        let encodings = encodings(forSpecificCharacterSet: characterSet)
        return (bytes.map { CChar(bitPattern: $0) } + [0]).withUnsafeBufferPointer { bytes in
            DICOMTextDecoding.decode(bytes.baseAddress!, encodings: encodings) { encoding(forDICOMCharacterSet: $0) } as String
        }
    }

    /// The bytes of `text` in a term of `characterSet` that has its characters,
    /// which read as `text` there; nil when there is no such term.
    private static func encoded(_ text: String, forReadersOf characterSet: String?) -> [UInt8]? {
        if DocumentText.ofStudy(text).isASCII { return Array(text.utf8) }
        guard let characterSet else { return nil }
        let terms = characterSet.components(separatedBy: "\\")
        for (index, term) in terms.enumerated() {
            let name = normalized(term)
            // Before other terms, an empty one is ASCII; this table reads it, and IR 6, as more.
            if terms.count > 1, name.isEmpty || name == "ISO IR 6" { continue }
            // The encodings that read these write no escape sequence, or that of another term too.
            if name == "ISO IR 58" || name == "ISO IR 159" { continue }
            guard let data = text.data(using: String.Encoding(rawValue: encoding(forDICOMCharacterSet: term))) else { continue }
            let bytes = [UInt8](data)
            // Text starts in the first term: another takes over at an escape sequence, which only the
            // seven-bit encodings of this table write.
            if index > 0, bytes.contains(where: { $0 >= 0x80 }) { continue }
            // Half-width katakana alone, of what the encoding this table has for it can write.
            if name == "ISO IR 13", bytes.count != text.utf16.count { continue }
            if decoded(bytes, declaring: characterSet) == text { return bytes }
        }
        return nil
    }

    /// The ASCII closest to `text`, for a file no character set of which has
    /// it and whose own texts cannot change theirs: other scripts in Latin
    /// letters, letters without their accents, a dash as a hyphen. What has no
    /// ASCII is left out, which may be all of it.
    public static func asciiVersion(of text: String) -> String {
        let latin = text.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"), reverse: false) ?? text
        // A backslash would be the end of one value and the start of another.
        let printable = latin.unicodeScalars.map { $0 == "\\" ? "/" : $0 }.filter { (0x20...0x7e).contains($0.value) }
        return String(String.UnicodeScalarView(printable)).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Writing into text of a declared character set

    /// Whether a value written into text that declares `declared` may only be
    /// ASCII: there is no encoder here for code extensions (as
    /// SelectedFieldAnonymization has it) nor for JIS X 0201.
    @objc(writesOnlyASCIIDeclaring:)
    public static func writesOnlyASCII(declaring declared: String) -> Bool {
        let name = spelled(declared)
        return SelectedFieldAnonymization.usesCodeExtensions(Array(name.utf8)) || name == "ISO IR 13"
    }

    /// Whether `text` is ASCII that reads the same in text declaring `declared`,
    /// whose terms write more only after an escape sequence or in bytes above
    /// it. An ESC would switch the repertoire. In JIS X 0201, when the text
    /// starts in it, two codes of ASCII are the yen sign and the overline.
    @objc(isASCII:inTextDeclaring:)
    public static func isASCII(_ text: String, inTextDeclaring declared: String) -> Bool {
        guard text.utf8.allSatisfy({ $0 < 0x80 && $0 != 0x1b }) else { return false }
        let first = spelled(declared).components(separatedBy: "\\")[0].trimmingCharacters(in: .whitespaces)
        return !["ISO IR 13", "ISO 2022 IR 13"].contains(first) || !text.contains { $0 == "\\" || $0 == "~" }
    }

    /// A value with spaces and in capitals, however the file spells it.
    private static func spelled(_ value: String) -> String {
        value.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ").uppercased()
    }

    /// A term as the table below has it: with spaces, in capitals and without
    /// the mark of code extensions.
    private static func normalized(_ term: String) -> String {
        term.replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "ISO 2022", with: "ISO")
            // Every term below is written in capitals; a file that writes its own in
            // lower case is naming the same thing.
            .uppercased()
    }

    private static func cf(_ encoding: CFStringEncodings) -> UInt {
        CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue))
    }

    /// The ten encodings a text value is decoded with (stringWithBytes:...),
    /// for a Specific Character Set (0008,0005) as stated, nil when absent:
    /// one per term, the slots after the last term in the last term's
    /// encoding; without a value, or with ten terms or more, the encoding of
    /// an absent character set first and nothing after it.
    public static func encodings(forSpecificCharacterSet value: String?) -> [UInt] {
        var encodings = [UInt](repeating: 0, count: 10)
        encodings[0] = encoding(forDICOMCharacterSet: nil)
        guard let value else { return encodings }
        let terms = value.components(separatedBy: "\\")
        if terms.count >= 10 {
            NSLog("Encoding number >= 10 ???")
            return encodings
        }
        for (index, term) in terms.enumerated() { encodings[index] = encoding(forDICOMCharacterSet: term) }
        for index in terms.count..<10 { encodings[index] = encoding(forDICOMCharacterSet: terms.last) }
        return encodings
    }

    /// The encoding of one term; Latin-1 for an empty one (or the preference's
    /// choice) and for a term this does not know. Of a value with several
    /// terms, the first.
    @objc(encodingForDICOMCharacterSet:)
    public static func encoding(forDICOMCharacterSet value: String?) -> UInt {
        let latin1 = String.Encoding.isoLatin1.rawValue
        var term = value ?? ""
        if term.isEmpty {
            guard let chosen = characterSetWhenAbsent() else { return latin1 }
            term = chosen
        }
        term = normalized(term)
        switch term {
        case "ISO IR 100", "ISO IR 6": return latin1
        case "ISO IR 127": return cf(.isoLatinArabic)
        case "ISO IR 148": return cf(.isoLatin5)
        case "ISO IR 101": return String.Encoding.isoLatin2.rawValue
        case "ISO IR 109": return cf(.isoLatin3)
        case "ISO IR 110": return cf(.isoLatin4)
        case "ISO IR 144": return cf(.isoLatinCyrillic)
        case "ISO IR 126": return cf(.isoLatinGreek)
        case "ISO IR 138": return cf(.isoLatinHebrew)
        case "ISO IR 166": return cf(.isoLatinThai)
        case "ISO IR 203": return cf(.isoLatin9)
        case "GB18030": return cf(.GB_18030_2000)
        // Not GB18030, which has these characters and more: what is written in
        // GBK is to stay in it.
        case "GBK": return cf(.GBK_95)
        case "ISO IR 192", "UTF 8": return String.Encoding.utf8.rawValue
        case "ISO IR 13": return cf(.macJapanese)
        // The bytes after the escape sequence of GB 2312 are those of EUC-CN,
        // which GB18030 has; ISO-2022-CN is a seven-bit encoding of its own.
        case "ISO IR 58": return cf(.GB_18030_2000)
        case "ISO IR 87": return String.Encoding.iso2022JP.rawValue
        // JIS X 0212, which ISO-2022-JP does not have.
        case "ISO IR 159": return cf(.ISO_2022_JP_1)
        case "ISO IR 149": return cf(.EUC_KR)
        // Not DICOM terms. Equipment writes them anyway, and a file that names
        // its code page is telling the truth about its bytes even when it names
        // it in the wrong vocabulary.
        case "WINDOWS 1250", "CP1250": return cf(.windowsLatin2)
        case "WINDOWS 1251", "CP1251": return cf(.windowsCyrillic)
        case "WINDOWS 1252", "CP1252": return CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringBuiltInEncodings.windowsLatin1.rawValue))
        case "WINDOWS 1253", "CP1253": return cf(.windowsGreek)
        case "WINDOWS 1254", "CP1254": return cf(.windowsLatin5)
        case "WINDOWS 1255", "CP1255": return cf(.windowsHebrew)
        case "WINDOWS 1256", "CP1256": return cf(.windowsArabic)
        case "WINDOWS 1257", "CP1257": return cf(.windowsBalticRim)
        case "WINDOWS 1258", "CP1258": return cf(.windowsVietnamese)
        default:
            NSLog("** DICOMTONSString encoding not found: %@", term)
            if (term as NSString).length < 50 {
                let terms = term.components(separatedBy: "\\")
                if terms.count > 1 {
                    NSLog("**** error: multiple encoding in +[DCMCharacterSet encodingForDICOMCharacterSet:] : %@", term)
                    return encoding(forDICOMCharacterSet: terms[0])
                }
            }
            return latin1
        }
    }

    /// Text of `length` bytes in the encodings of a value's terms, as the
    /// import reads it (DICOMTextDecoding): the selector plugins call.
    @objc(stringWithBytes:length:encodings:)
    public static func string(withBytes bytes: UnsafePointer<CChar>?, length: UInt32,
                              encodings: UnsafePointer<UInt>) -> String? {
        guard let bytes else { return nil }
        if length == 0 { NSLog("***** warning DCMCharacterSet stringWithBytes, length == 0, use C String length") }
        return DICOMTextDecoding.decode(bytes, length: length > 0 ? Int(length) : nil, encodings: encodings) { term in
            let encoding = encoding(forDICOMCharacterSet: term)
            if !(0..<10).contains(where: { encodings[$0] == encoding }) {
                NSLog("*** encoding not found in declared SpecificCharacterSet (0008,0005)")
            }
            return encoding
        } as String
    }
}
