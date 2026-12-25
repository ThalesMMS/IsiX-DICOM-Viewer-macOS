//
// TagTable.swift
// dcmtag2table
//
// The CSV table: one row per file, a Filename column and one column per
// attribute. The values are written as the former Python pipeline (pydicom
// values in a pandas table, to_csv) wrote them, so that a table made now reads
// the same as one made before: "Not found" for an attribute the file lacks,
// multiple values as a bracketed list, and a numeric column typed by all of
// its rows, as the table did. One thing differs: a text that a spreadsheet
// would take for a formula has an apostrophe before it.
//
// Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
// This file is free software: you can redistribute it and/or modify it under the
// terms of the GNU Lesser General Public License as published by the Free
// Software Foundation, version 3 of the License.
//
// It is distributed in the hope that it will be useful, but WITHOUT ANY
// WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
// A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.
//

import Foundation

/// One column: the attribute's DICOM keyword (the column's title), its tag
/// and its VR in the DICOM dictionary (PS3.6), used when the file does not say.
struct TagColumn: Sendable, Equatable {
    let keyword: String
    let tag: UInt32
    let vr: String
}

enum TagTable {
    /// The columns of the table, in order, after Filename.
    static let columns: [TagColumn] = [
        TagColumn(keyword: "StudyInstanceUID", tag: 0x0020_000D, vr: "UI"),
        TagColumn(keyword: "StudyDescription", tag: 0x0008_1030, vr: "LO"),
        TagColumn(keyword: "StudyDate", tag: 0x0008_0020, vr: "DA"),
        TagColumn(keyword: "StudyTime", tag: 0x0008_0030, vr: "TM"),
        TagColumn(keyword: "AccessionNumber", tag: 0x0008_0050, vr: "SH"),
        TagColumn(keyword: "PatientID", tag: 0x0010_0020, vr: "LO"),
        TagColumn(keyword: "PatientName", tag: 0x0010_0010, vr: "PN"),
        TagColumn(keyword: "PatientSex", tag: 0x0010_0040, vr: "CS"),
        TagColumn(keyword: "PatientAge", tag: 0x0010_1010, vr: "AS"),
        TagColumn(keyword: "Modality", tag: 0x0008_0060, vr: "CS"),
        TagColumn(keyword: "SeriesInstanceUID", tag: 0x0020_000E, vr: "UI"),
        TagColumn(keyword: "SeriesDescription", tag: 0x0008_103E, vr: "LO"),
        TagColumn(keyword: "SeriesNumber", tag: 0x0020_0011, vr: "IS"),
        TagColumn(keyword: "ProtocolName", tag: 0x0018_1030, vr: "LO"),
        TagColumn(keyword: "BodyPartExamined", tag: 0x0018_0015, vr: "CS"),
        TagColumn(keyword: "Manufacturer", tag: 0x0008_0070, vr: "LO"),
        TagColumn(keyword: "ManufacturerModelName", tag: 0x0008_1090, vr: "LO"),
        TagColumn(keyword: "StationName", tag: 0x0008_1010, vr: "SH"),
    ]

    static let notFound = "Not found"

    /// The result of an export: the CSV text and what was left out.
    struct Export: Sendable {
        var csv: String
        var rowCount: Int
        /// Files that do not exist.
        var missing: [String] = []
        /// Files that could not be read as DICOM.
        var unreadable: [String] = []
    }

    /// Reads each file's header and makes the table. `shouldStop` is asked
    /// before each file; when it answers true the export throws
    /// `CancellationError`. `progress` gets the number of files done.
    static func export(files: [String], columns: [TagColumn] = TagTable.columns,
                       shouldStop: () -> Bool = { false },
                       progress: (Int) -> Void = { _ in }) throws -> Export {
        let reader = DicomHeaderReader(tags: Set(columns.map(\.tag)))
        var rows: [Row] = []
        var result = Export(csv: "", rowCount: 0)
        for (index, path) in files.enumerated() {
            if shouldStop() { throw CancellationError() }
            progress(index)
            guard FileManager.default.fileExists(atPath: path) else {
                result.missing.append(path)
                continue
            }
            do {
                let values = try reader.read(URL(fileURLWithPath: path))
                rows.append(try row(path: path, values: values, columns: columns))
            } catch {
                result.unreadable.append(path)
            }
        }
        progress(files.count)
        result.csv = csv(rows, columns: columns)
        result.rowCount = rows.count
        return result
    }

    // MARK: - Values

    /// A value as the former pipeline held it.
    enum Cell: Sendable, Equatable {
        /// Text, a person name or a UID.
        case text(String)
        /// An IS value: its number and its text without surrounding spaces.
        case integer(Int64, text: String)
        /// An IS value that is not a whole number.
        case real(Double)
        /// An empty IS value.
        case none
        /// Several values.
        case list([Item])
    }

    enum Item: Sendable, Equatable {
        /// Text, written quoted in the list.
        case text(String)
        /// A person name, written as it is.
        case name(String)
        case integer(text: String)
        case real(Double)
    }

    struct Row: Sendable, Equatable {
        var path: String
        var cells: [Cell]
    }

    /// Thrown for a value the former pipeline could not read at all, which
    /// left the file's row out (an IS value that is infinite).
    struct UnreadableValue: Error {}

    static func row(path: String, values: [UInt32: DicomRawValue], columns: [TagColumn] = TagTable.columns) throws -> Row {
        let encodings = characterSets(values[DicomHeaderReader.specificCharacterSet])
        return Row(path: path, cells: try columns.map { column in
            guard let raw = values[column.tag] else { return .text(notFound) }
            return try cell(raw, dictionaryVR: column.vr, encodings: encodings)
        })
    }

    static func cell(_ raw: DicomRawValue, dictionaryVR: String, encodings: [String.Encoding]) throws -> Cell {
        let vr = raw.vr.flatMap { textVRs.contains($0) ? $0 : nil } ?? dictionaryVR
        if raw.bytes.isEmpty {
            return vr == "IS" || vr == "DS" ? .none : .text("")
        }
        switch vr {
        case "IS":
            return try integerString(raw.bytes, encodings: encodings)
        case "UI":
            return split(latin1(raw.bytes).trimmingSuffix(nulAndSpace), item: { .text($0.pythonStripped) }, single: { .text($0.pythonStripped) })
        case "AE":
            return split(latin1(raw.bytes), item: { .text($0.pythonStripped) }, single: { .text($0.pythonStripped) })
        case "SH", "LO", "UC":
            return textStrings(raw.bytes, encodings: encodings)
        case "ST", "LT", "UT":
            return .text(decode(raw.bytes, encodings, delimiters: lineDelimiters).trimmingSuffix(nulAndSpace))
        case "PN":
            let name = decode(Array(raw.bytes.reversed().drop { $0 == 0 || $0 == 0x20 }.reversed()), encodings, delimiters: nameDelimiters)
            return split(name, item: { .name($0) }, single: { .text($0) })
        default: // AS, CS, DA, DT, TM
            return split(latin1(raw.bytes).trimmingSuffix(nulAndSpace), item: { .text($0) }, single: { .text($0) })
        }
    }

    /// The VRs read from the file as they are; another VR there means the
    /// dictionary's VR is used.
    private static let textVRs: Set<String> = ["AE", "AS", "CS", "DA", "DT", "IS", "LO", "LT", "PN", "SH", "ST", "TM", "UC", "UI", "UT"]
    private static let nulAndSpace: Set<Character> = ["\0", " "]

    private static func split(_ text: String, item: (String) -> Item, single: (String) -> Cell) -> Cell {
        let parts = text.split(separator: "\\", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 1 ? single(parts[0]) : .list(parts.map(item))
    }

    /// SH, LO, UC: decoded with the character set, split, trailing spaces and NULs removed from each value.
    private static func textStrings(_ bytes: [UInt8], encodings: [String.Encoding]) -> Cell {
        let parts = decode(bytes, encodings, delimiters: valueDelimiters).split(separator: "\\", omittingEmptySubsequences: false)
            .map { String($0).trimmingSuffix(nulAndSpace) }
        return parts.count == 1 ? .text(parts[0]) : .list(parts.map(Item.text))
    }

    /// IS: each value a whole number (also when written "1.0" or "1e3"), a
    /// real number, or, when one value is no number at all, the element read as text.
    private static func integerString(_ bytes: [UInt8], encodings: [String.Encoding]) throws -> Cell {
        let parts = latin1(bytes).trimmingSuffix(nulAndSpace).split(separator: "\\", omittingEmptySubsequences: false).map(String.init)
        do {
            if parts.count == 1 {
                let part = parts[0]
                if part.pythonStripped.isEmpty { return .text(part) }
                switch try number(part) {
                case let .integer(value, text): return .integer(value, text: text)
                case let .real(value): return .real(value)
                }
            }
            return .list(try parts.map { part in
                if part.pythonStripped.isEmpty { return .text(part) }
                switch try number(part) {
                case let .integer(_, text): return .integer(text: text)
                case let .real(value): return .real(value)
                }
            })
        } catch is NotANumber {
            return textStrings(bytes, encodings: encodings)
        }
    }

    private struct NotANumber: Error {}
    private enum Number { case integer(Int64, String), real(Double) }

    private static func number(_ text: String) throws -> Number {
        let stripped = text.pythonStripped
        let plain = stripped.replacingOccurrences(of: "_", with: "")
        if stripped.wholeMatch(of: integerPattern) != nil {
            if let value = Int64(plain.hasPrefix("+") ? String(plain.dropFirst()) : plain) {
                return .integer(value, stripped)
            }
            if let value = Double(plain) { return .real(value) }
        }
        guard stripped.wholeMatch(of: realPattern) != nil, let value = Double(plain) else { throw NotANumber() }
        if value.isNaN { throw NotANumber() }
        if value.isInfinite { throw UnreadableValue() }
        if value == value.rounded(.towardZero), let whole = Int64(exactly: value) {
            return .integer(whole, stripped)
        }
        return .real(value)
    }

    nonisolated(unsafe) private static let integerPattern = /[+-]?[0-9]+(_[0-9]+)*/
    nonisolated(unsafe) private static let realPattern =
        /[+-]?(([0-9]+(_[0-9]+)*)?\.?[0-9]+(_[0-9]+)*([eE][+-]?[0-9]+(_[0-9]+)*)?|[0-9]+(_[0-9]+)*\.([eE][+-]?[0-9]+(_[0-9]+)*)?|(?i:inf|infinity|nan))/

    // MARK: - Character sets

    /// The encodings named by Specific Character Set (0008,0005); without it,
    /// or for a term not known, the default repertoire read as ISO 8859-1.
    static func characterSets(_ raw: DicomRawValue?) -> [String.Encoding] {
        guard let raw else { return [.isoLatin1] }
        let terms = latin1(raw.bytes).trimmingSuffix(nulAndSpace).split(separator: "\\", omittingEmptySubsequences: false)
        let encodings = terms.map { encoding(forTerm: String($0).trimmingCharacters(in: .whitespaces)) }
        return encodings.isEmpty ? [.isoLatin1] : encodings
    }

    private static func encoding(forTerm term: String) -> String.Encoding {
        func cf(_ encoding: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
        }
        let normalized = term.uppercased()
            .replacingOccurrences(of: "ISO-IR", with: "ISO_IR").replacingOccurrences(of: "ISO IR", with: "ISO_IR")
            .replacingOccurrences(of: "ISO 2022 IR ", with: "ISO_IR ")
        switch normalized {
        case "ISO_IR 192": return .utf8
        case "ISO_IR 100": return .isoLatin1
        case "ISO_IR 101": return .isoLatin2
        case "ISO_IR 109": return cf(.isoLatin3)
        case "ISO_IR 110": return cf(.isoLatin4)
        case "ISO_IR 144": return cf(.isoLatinCyrillic)
        case "ISO_IR 127": return cf(.isoLatinArabic)
        case "ISO_IR 126": return cf(.isoLatinGreek)
        case "ISO_IR 138": return cf(.isoLatinHebrew)
        case "ISO_IR 148": return cf(.isoLatin5)
        case "ISO_IR 166": return cf(.isoLatinThai)
        case "ISO_IR 13": return .shiftJIS
        case "ISO_IR 87", "ISO_IR 159": return .iso2022JP
        case "ISO_IR 149": return cf(.EUC_KR)
        case "ISO_IR 58", "ISO 2022 58": return cf(.EUC_CN)
        case "GB18030": return cf(.GB_18030_2000)
        case "GBK", "ISO 2022 GBK": return cf(.GBK_95)
        default: return .isoLatin1
        }
    }

    /// What an escape sequence of PS3.3 C.12.1.1.2 designates: a character set
    /// for the bytes below 0x80 (G0) or for those above (G1).
    private enum Designation {
        /// ISO 646 or JIS X 0201 romaji, one byte per character.
        case single
        /// A set of two bytes per character in G0.
        case double(TwoByteSet)
        case high(String.Encoding)
    }

    /// A set of two bytes per character, read by `encoding` between its escape
    /// sequence and the one that goes back to ASCII.
    private struct TwoByteSet {
        let escape: String
        let encoding: String.Encoding

        func decode(_ bytes: [UInt8]) -> String {
            String(bytes: Array(escape.utf8) + bytes + Array("\u{1B}(B".utf8), encoding: encoding) ?? latin1(bytes)
        }
    }

    /// The sequences without their ESC byte.
    private static let designations: [(sequence: String, meaning: Designation)] = [
        ("(B", .single), ("(J", .single),
        ("$B", .double(TwoByteSet(escape: "\u{1B}$B", encoding: .iso2022JP))),
        ("$@", .double(TwoByteSet(escape: "\u{1B}$@", encoding: .iso2022JP))),
        ("$(D", .double(TwoByteSet(escape: "\u{1B}$(D", encoding: iso2022JP2))),
        (")I", .high(encoding(forTerm: "ISO_IR 13"))),
        ("$)C", .high(encoding(forTerm: "ISO_IR 149"))), ("$)A", .high(encoding(forTerm: "ISO_IR 58"))),
        ("-A", .high(encoding(forTerm: "ISO_IR 100"))), ("-B", .high(encoding(forTerm: "ISO_IR 101"))),
        ("-C", .high(encoding(forTerm: "ISO_IR 109"))), ("-D", .high(encoding(forTerm: "ISO_IR 110"))),
        ("-L", .high(encoding(forTerm: "ISO_IR 144"))), ("-G", .high(encoding(forTerm: "ISO_IR 127"))),
        ("-F", .high(encoding(forTerm: "ISO_IR 126"))), ("-H", .high(encoding(forTerm: "ISO_IR 138"))),
        ("-M", .high(encoding(forTerm: "ISO_IR 148"))), ("-T", .high(encoding(forTerm: "ISO_IR 166"))),
    ]

    /// The bytes after which a value is back in its first character set
    /// (PS3.5 6.1.2.5.3): the line breaks and tabs of any text, the separator of
    /// values, and those of the components and groups of a person name.
    private static let lineDelimiters: Set<UInt8> = [0x09, 0x0A, 0x0C, 0x0D]
    private static let valueDelimiters = lineDelimiters.union("\\".utf8)
    private static let nameDelimiters = valueDelimiters.union("^=".utf8)

    /// Text decoded with the first character set. Escape sequences, which are
    /// left out of the text, change the set from there on, up to one of
    /// `delimiters`; an unknown one stays as it is.
    private static func decode(_ bytes: [UInt8], _ encodings: [String.Encoding], delimiters: Set<UInt8>) -> String {
        let first = encodings.first ?? .isoLatin1
        guard bytes.contains(0x1B) else { return decode(bytes, first) }

        var text = "", high = first, double: TwoByteSet?
        // The bytes read since the character set last changed, and whether they are pairs of `double`.
        var run: [UInt8] = [], runIsPairs = false
        func flush() {
            if !run.isEmpty { text += runIsPairs ? double?.decode(run) ?? "" : decode(run, high) }
            run = []
        }
        let pairBytes: ClosedRange<UInt8> = 0x21...0x7E
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x1B, let known = designations.first(where: { bytes[(index + 1)...].starts(with: $0.sequence.utf8) }) {
                flush()
                switch known.meaning {
                case .single: double = nil
                case let .double(set): double = set
                case let .high(encoding): high = encoding
                }
                index += 1 + known.sequence.utf8.count
                continue
            }
            let isPair = double != nil && pairBytes.contains(byte) && index + 1 < bytes.count && pairBytes.contains(bytes[index + 1])
            if isPair != runIsPairs {
                flush()
                runIsPairs = isPair
            }
            if isPair {
                // Both bytes at once: either may be the code of a delimiter.
                run += bytes[index...index + 1]
                index += 2
                continue
            }
            if delimiters.contains(byte), double != nil || high != first {
                flush()
                double = nil
                high = first
            }
            run.append(byte)
            index += 1
        }
        flush()
        return text
    }

    private static let iso2022JP2 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.ISO_2022_JP_2.rawValue)))

    private static func decode(_ bytes: [UInt8], _ encoding: String.Encoding) -> String {
        if encoding == .utf8 { return String(decoding: bytes, as: UTF8.self) }
        return String(bytes: bytes, encoding: encoding) ?? latin1(bytes)
    }

    private static func latin1(_ bytes: [UInt8]) -> String {
        String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
    }

    // MARK: - CSV

    /// The table as CSV: a header line, then the rows sorted by Filename (by
    /// code point), each line ending with a line feed. A field with a comma,
    /// a quote or a line break is quoted, its quotes doubled.
    static func csv(_ rows: [Row], columns: [TagColumn] = TagTable.columns) -> String {
        let sorted = rows.sorted { $0.path.unicodeScalars.lexicographicallyPrecedes($1.path.unicodeScalars) { $0.value < $1.value } }
        let rendered = columns.indices.map { column in render(sorted.map { $0.cells[column] }) }
        var text = (["Filename"] + columns.map(\.keyword)).map(field).joined(separator: ",") + "\n"
        for (index, row) in sorted.enumerated() {
            text += ([row.path] + rendered.map { $0[index] }).map(field).joined(separator: ",") + "\n"
        }
        return text
    }

    /// The column's values as the table wrote them. Whole numbers alone made a
    /// column of integers; numbers with empty values or real numbers, a column
    /// of real numbers (2 is written 2.0, an empty value as nothing); anything
    /// else, a column of text.
    static func render(_ cells: [Cell]) -> [String] {
        func isNumber(_ cell: Cell) -> Bool {
            switch cell { case .integer, .real: true; default: false }
        }
        if !cells.isEmpty, cells.allSatisfy({ if case .integer = $0 { true } else { false } }) {
            return cells.map { if case let .integer(value, _) = $0 { String(value) } else { "" } }
        }
        if cells.contains(where: isNumber), cells.allSatisfy({ isNumber($0) || $0 == .none }) {
            return cells.map {
                switch $0 {
                case let .integer(value, _): pythonRepr(Double(value))
                case let .real(value): pythonRepr(value)
                default: ""
                }
            }
        }
        return cells.map(text)
    }

    private static func text(_ cell: Cell) -> String {
        switch cell {
        case let .text(value): plain(value)
        case let .integer(_, text): text
        case let .real(value): pythonRepr(value)
        case .none: ""
        case let .list(items):
            "[" + items.map { item in
                switch item {
                case let .text(value): pythonRepr(value)
                case let .name(value): value
                case let .integer(text): text
                case let .real(value): pythonRepr(value)
                }
            }.joined(separator: ", ") + "]"
        }
    }

    /// A text as a spreadsheet shows it rather than runs it: the headers come
    /// from outside, and quotes do not keep a field that starts with one of these
    /// from being a formula. Numbers, negative ones too, are not texts here.
    private static func plain(_ value: String) -> String {
        guard let first = value.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) else { return value }
        return "'" + value
    }

    private static func field(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: - Python's spelling of values

    /// A text in a list, written as Python writes a string: in single quotes
    /// (double ones when it holds a single quote and no double quote), with
    /// backslashes, the quote and characters that do not print escaped.
    static func pythonRepr(_ text: String) -> String {
        let quote: Unicode.Scalar = text.contains("'") && !text.contains("\"") ? "\"" : "'"
        var out = String(quote)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case quote: out += "\\" + String(quote)
            case "\t": out += "\\t"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            default:
                if scalar.value >= 0x20 && scalar.value < 0x7F || scalar.value >= 0xA0 && isPrintable(scalar) {
                    out.unicodeScalars.append(scalar)
                } else if scalar.value <= 0xFF {
                    out += String(format: "\\x%02x", scalar.value)
                } else if scalar.value <= 0xFFFF {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out += String(format: "\\U%08x", scalar.value)
                }
            }
        }
        return out + String(quote)
    }

    private static func isPrintable(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator, .spaceSeparator: false
        default: true
        }
    }

    /// A real number as Python writes it: the shortest digits that read back
    /// the same, in positional form from 1e-4 up to 1e16 (2 is "2.0"), in
    /// exponent form otherwise ("1e+16", "1.5e-05").
    static func pythonRepr(_ value: Double) -> String {
        if value.isNaN { return "nan" }
        if value.isInfinite { return value < 0 ? "-inf" : "inf" }
        let sign = value.sign == .minus ? "-" : ""
        var description = abs(value).description
        var exponent = 0
        if let e = description.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exponent = Int(description[description.index(after: e)...]) ?? 0
            description = String(description[..<e])
        }
        let parts = description.split(separator: ".", omittingEmptySubsequences: false)
        var digits = String(parts[0]) + (parts.count > 1 ? String(parts[1]) : "")
        var point = parts[0].count + exponent
        while digits.count > 1, digits.first == "0" { digits.removeFirst(); point -= 1 }
        while digits.count > 1, digits.last == "0" { digits.removeLast() }
        if digits == "0" { return sign + "0.0" }
        let scientific = point - 1
        if (-4..<16).contains(scientific) {
            if point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + digits }
            if point >= digits.count { return sign + digits + String(repeating: "0", count: point - digits.count) + ".0" }
            return sign + digits.prefix(point) + "." + digits.dropFirst(point)
        }
        let mantissa = digits.count > 1 ? digits.prefix(1) + "." + digits.dropFirst() : digits
        return sign + mantissa + "e" + (scientific < 0 ? "-" : "+") + String(format: "%02d", abs(scientific))
    }
}

extension String {
    /// Without the trailing characters of `set`.
    func trimmingSuffix(_ set: Set<Character>) -> String {
        var text = self
        while let last = text.last, set.contains(last) { text.removeLast() }
        return text
    }

    /// Without leading and trailing white space as Python's `str.strip()` sees it.
    var pythonStripped: String {
        let scalars = unicodeScalars
        func isSpace(_ scalar: Unicode.Scalar) -> Bool {
            (0x09...0x0D).contains(scalar.value) || (0x1C...0x20).contains(scalar.value) || scalar.value == 0x85
                || scalar.properties.isWhitespace
        }
        guard let start = scalars.firstIndex(where: { !isSpace($0) }),
              let end = scalars.lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(scalars[start...end])
    }
}
