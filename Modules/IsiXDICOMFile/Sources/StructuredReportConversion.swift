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

/// The conversion of a structured report to XHTML with dsr2html, whatever
/// character set the report declares.
///
/// dsr2html writes the bytes of the report as they are, which XML has an
/// encoding for only when the character set is a plain one: with those of ISO
/// 2022, whose text has escape sequences, the page ends at the first of them.
/// So the text is asked for in UTF-8.
public enum StructuredReportConversion {
    /// How dsr2html ended: its exit status, or nil when it did not run or did not end.
    public typealias Run = (_ arguments: [String]) -> Int32?

    /// Writes the XHTML of the report `source` to `output`: false, with nothing
    /// there, when it cannot be made whole. `whenAbsent` is the character set
    /// to read a report in that declares none.
    ///
    /// A report whose text is not in the character set it declares is
    /// converted once more from a copy, beside `output`, that declares the one
    /// it is in. One that declares a character set DCMTK does not know is
    /// converted without UTF-8, which is right when its text is ASCII and is
    /// not XML otherwise.
    public static func convert(_ source: String, to output: String, whenAbsent: String?, run: Run) -> Bool {
        let assumed = assumedCharacterSet(whenAbsent)
        func attempt(_ input: String, inUTF8: Bool = true) -> (made: Bool, status: Int32?) {
            try? FileManager.default.removeItem(atPath: output)
            let status = run(arguments(input: input, output: output, assumed: assumed, inUTF8: inUTF8))
            guard status == 0, var page = FileManager.default.contents(atPath: output) else {
                try? FileManager.default.removeItem(atPath: output)
                return (false, status)
            }
            var isWritten = true
            if inUTF8, let printable = withoutControlCharacters(page) {
                page = printable
                isWritten = (try? page.write(to: URL(fileURLWithPath: output))) != nil
            }
            guard isWritten, isWholeXML(page) else {
                try? FileManager.default.removeItem(atPath: output)
                return (false, status)
            }
            return (true, status)
        }
        let first = attempt(source)
        // One that could not run, or was stopped, would not do better again.
        guard !first.made, let status = first.status, status != 0 else { return first.made }
        if let report = FileManager.default.contents(atPath: source), let corrected = declaringPlainCharacterSet(report, assumed: assumed) {
            let copy = output + ".dcm"
            defer { try? FileManager.default.removeItem(atPath: copy) }
            if FileManager.default.createFile(atPath: copy, contents: corrected, attributes: [.posixPermissions: 0o600]) {
                let second = attempt(copy)
                if second.made || second.status == nil { return second.made }
            }
        }
        return attempt(source, inUTF8: false).made
    }

    static func arguments(input: String, output: String, assumed: String, inUTF8: Bool = true) -> [String] {
        ["+X1", "--unknown-relationship", "--ignore-constraints", "--ignore-item-errors", "--skip-invalid-items",
         "+Ca", assumed] + (inUTF8 ? ["+U8"] : []) + [input, output]
    }

    /// The character sets dsr2html takes for a report that declares none.
    private static let assumable: Set<String> = [
        "ISO_IR 100", "ISO_IR 101", "ISO_IR 109", "ISO_IR 110", "ISO_IR 126", "ISO_IR 127", "ISO_IR 138", "ISO_IR 144", "ISO_IR 148",
        "ISO_IR 166", "ISO_IR 192", "ISO_IR 203", "GB18030", "GBK", "ISO 2022 IR 13\\ISO 2022 IR 87", "ISO 2022 IR 6\\ISO 2022 IR 149",
        "ISO 2022 IR 6\\ISO 2022 IR 58",
    ]

    /// `preference` when dsr2html takes it, or Latin-1: it can also name a code
    /// page that is not DICOM's.
    static func assumedCharacterSet(_ preference: String?) -> String {
        guard let preference, assumable.contains(preference) else { return "ISO_IR 100" }
        return preference
    }

    /// Whether `data` is a complete XML document. A page cut short, or with
    /// bytes that are not of its encoding, is shown up to there as if it were all.
    static func isWholeXML(_ data: Data) -> Bool {
        !data.isEmpty && XMLParser(data: data).parse()
    }

    /// `page` with a space for each control character that DICOM text may have
    /// and XML may not, such as the form feed; nil when it has none. The escape
    /// stays, and makes the page invalid: it is of text that was not converted.
    static func withoutControlCharacters(_ page: Data) -> Data? {
        func isForbidden(_ byte: UInt8) -> Bool { byte < 0x20 && ![0x09, 0x0A, 0x0D, 0x1B].contains(byte) }
        return page.contains(where: isForbidden) ? Data(page.map { isForbidden($0) ? 0x20 : $0 }) : nil
    }

    // MARK: The declaration

    /// The character set the text of a report is in, when it is not as the
    /// report's `declared` says: for one of ISO 2022, whose text has to have
    /// escape sequences and lacks them, the same without code extensions; for
    /// none, or ASCII alone, `assumed`. Nil when there is no other to try.
    static func plainCharacterSet(for declared: String, assumed: String) -> String? {
        let ascii: Set<String> = ["", "ISO_IR 6", "ISO 2022 IR 6"]
        let terms = declared.split(separator: "\\").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \0")) }
            .filter { !ascii.contains($0) }
        guard let term = terms.first else { return assumed }
        let extended = "ISO 2022 IR "
        guard terms.count == 1, term.hasPrefix(extended) else { return nil }
        let registration = String(term.dropFirst(extended.count))
        // The multi-byte character sets have no form without code extensions.
        guard ["13", "100", "101", "109", "110", "126", "127", "138", "144", "148", "166", "203"].contains(registration) else { return nil }
        return "ISO_IR " + registration
    }

    /// `file` with its Specific Character Set replaced as above. Nil when it
    /// has none, when there is no other to try, and for a file whose data set
    /// is compressed or big endian.
    static func declaringPlainCharacterSet(_ file: Data, assumed: String) -> Data? {
        let bytes = [UInt8](file)
        func number(_ offset: Int, _ count: Int) -> Int? {
            guard offset >= 0, offset + count <= bytes.count else { return nil }
            return (0..<count).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
        }
        struct Element { var group: Int, element: Int, lengthAt: Int, lengthSize: Int, value: Range<Int> }
        func element(at offset: Int, explicit: Bool) -> Element? {
            guard let group = number(offset, 2), let element = number(offset + 2, 2), offset + 8 <= bytes.count else { return nil }
            var lengthAt = offset + 4, lengthSize = 4
            if explicit {
                let isLong = ["OB", "OD", "OF", "OL", "OV", "OW", "SQ", "SV", "UC", "UN", "UR", "UT", "UV"]
                    .contains(String(decoding: bytes[offset + 4..<offset + 6], as: UTF8.self))
                (lengthAt, lengthSize) = isLong ? (offset + 8, 4) : (offset + 6, 2)
            }
            guard let length = number(lengthAt, lengthSize), length != 0xFFFF_FFFF, lengthAt + lengthSize + length <= bytes.count else { return nil }
            return Element(group: group, element: element, lengthAt: lengthAt, lengthSize: lengthSize,
                           value: lengthAt + lengthSize..<lengthAt + lengthSize + length)
        }
        func text(_ element: Element) -> String { String(decoding: bytes[element.value], as: UTF8.self) }

        var offset = 0
        var explicit = bytes.count >= 6 && bytes[4..<6].allSatisfy { (0x41...0x5A).contains($0) }
        if bytes.count >= 132, bytes[128..<132].elementsEqual("DICM".utf8) {
            offset = 132
            var syntax = ""
            while let header = element(at: offset, explicit: true), header.group == 2 {
                if header.element == 0x10 { syntax = text(header).trimmingCharacters(in: CharacterSet(charactersIn: " \0")) }
                offset = header.value.upperBound
            }
            guard !["", "1.2.840.10008.1.2.1.99", "1.2.840.10008.1.2.2"].contains(syntax) else { return nil }
            explicit = syntax != "1.2.840.10008.1.2"
        }
        while let current = element(at: offset, explicit: explicit), (current.group, current.element) <= (8, 5) {
            guard (current.group, current.element) == (8, 5) else { offset = current.value.upperBound; continue }
            let declared = text(current)
            guard var term = plainCharacterSet(for: declared, assumed: assumed) else { return nil }
            if term.utf8.count % 2 != 0 { term += " " }
            let length = (0..<current.lengthSize).map { UInt8(truncatingIfNeeded: term.utf8.count >> (8 * $0)) }
            return Data(bytes[..<current.lengthAt] + length + Array(term.utf8) + bytes[current.value.upperBound...])
        }
        return nil
    }
}
