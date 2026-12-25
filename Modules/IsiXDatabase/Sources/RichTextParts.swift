//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation

/// The parts of an RTF report that the system's reader leaves out without a
/// word: headers, footers and pictures, which are given back in a form it does
/// read, and those that are not drawn at all, by name.
///
/// A header or a footer is a document of its own here, with the fonts and the
/// colours of the report. In the place of each PNG or JPEG picture there is a
/// mark, a word no report has, for the attachment that takes its place.
public struct RichTextParts: Sendable {

    /// What is in the report and is not drawn.
    public enum Undrawable: Int, Sendable, CaseIterable {
        /// In a format of Windows or of the old Mac OS (WMF, EMF, DIB, PICT).
        case pictures
        /// Drawings and text boxes.
        case shapes
        /// Documents of other applications.
        case objects
        case footnotes
        /// A header or a footer that changes from one section to another: the
        /// reader does not say on which page a section begins.
        case sectionHeaders
    }

    /// A picture in the bytes of its file.
    public struct Picture: Sendable {
        public let data: Data
        /// In points and whole, before the crop; nil when the report gives none.
        public let size: CGSize?
        /// What is cut from each side, in points of that size.
        public let crop: (left: Double, top: Double, right: Double, bottom: Double)
        public let scale: CGSize
    }

    /// RTF the system's reader takes whole, and the pictures by their marks.
    public struct Piece: Sendable {
        public let rtf: Data
        public let pictures: [(mark: String, picture: Picture)]
    }

    public enum Edge: Sendable, CaseIterable { case header, footer }

    public let undrawable: [Undrawable]
    /// The text of the pages; nil when the file as it is says the same.
    public let body: Piece?

    /// From the top of the paper to the header, and from the bottom to the footer, in points.
    public let headerDistance: Double
    public let footerDistance: Double

    private let bytes: [UInt8]
    private let tables: Data
    private let mark: String
    private let all: [Edge: Group], first: [Edge: Group], even: [Edge: Group]
    private let hasTitlePage: Bool, facesPages: Bool
    private let firstPageNumber: Int

    /// Nil for what is not RTF, which the reader is left to refuse.
    public init?(rtf: Data) {
        let bytes = [UInt8](rtf)
        guard rtf.starts(with: Data("{\\rtf".utf8)), let root = Group.parse(bytes) else { return nil }
        let mark = "isixpicture" + UUID().uuidString.replacingOccurrences(of: "-", with: "")

        var content = Content()
        content.collect(root, in: bytes)
        // A group comes after the words around it, whichever is first in the file.
        let breaks = content.sectionBreaks.sorted()
        func section(at position: Int) -> Int { breaks.firstIndex { position < $0 } ?? breaks.count }

        var all: [Edge: Group] = [:], first: [Edge: Group] = [:], even: [Edge: Group] = [:]
        var changes = false
        for (edge, group) in content.edges {
            let destination = group.destination ?? ""
            let isFirstSection = section(at: group.range.lowerBound) == 0
            func set(_ groups: inout [Edge: Group]) {
                if isFirstSection { groups[edge] = group } else if !Self.isSame(groups[edge], group, in: bytes) { changes = true }
            }
            switch destination.dropFirst(6) { // After "header" or "footer".
            case "f": set(&first)
            case "l": set(&even)
            default: set(&all) // Of every page, or of the odd ones.
            }
        }
        let titlePages = content.words.filter { $0.name == "titlepg" }.map { section(at: $0.range.lowerBound) }
        // The first page of a later section would take its own header there.
        if titlePages.contains(where: { $0 > 0 }), !first.isEmpty || !all.isEmpty { changes = true }
        // So would the numbers of the pages, when a later section begins them again.
        let restarts = content.words.filter { $0.name == "pgnrestart" }.map { section(at: $0.range.lowerBound) }
        if restarts.contains(where: { $0 > 0 }), content.edges.contains(where: { Self.hasPageNumber($0.group, in: bytes) }) { changes = true }

        // The fonts, the colours and the character set, for the headers.
        var tables = Data()
        for word in root.words where Self.characterSet.contains(word.name) { tables.append(contentsOf: bytes[word.range]) }
        for group in root.groups where Self.tableNames.contains(group.destination ?? "") { tables.append(contentsOf: bytes[group.range]) }

        // The headers go from the text whether the reader takes them or not.
        var found = content.undrawable
        var edits: [Edit] = content.edges.map { Edit(range: $0.group.range, text: "") }
        let pictures = Self.replace(content.pictures, marking: mark, edits: &edits)
        let words = content.words
        let hasTitlePage = titlePages.contains(0), facesPages = words.contains { $0.name == "facingp" }
        // Those of a first page or of the even ones that the report does not have are not missed.
        for groups in [all, hasTitlePage ? first : [:], facesPages ? even : [:]] {
            for group in groups.values {
                var inside = Content()
                inside.collect(group, in: bytes)
                found.formUnion(inside.undrawable)
            }
        }
        if changes { found.insert(.sectionHeaders) }

        func number(_ name: String) -> Int? { words.first { $0.name == name }?.value }
        self.bytes = bytes
        self.mark = mark
        self.tables = tables
        self.all = all
        self.first = first
        self.even = even
        body = pictures.isEmpty && edits.isEmpty ? nil : Piece(rtf: Self.apply(edits, to: bytes, in: 0..<bytes.count), pictures: pictures)
        undrawable = found.sorted { $0.rawValue < $1.rawValue }
        self.hasTitlePage = hasTitlePage
        self.facesPages = facesPages
        let firstStart = words.first { $0.name == "pgnstarts" && section(at: $0.range.lowerBound) == 0 }?.value
        firstPageNumber = (restarts.contains(0) ? firstStart : nil) ?? number("pgnstart") ?? 1
        headerDistance = Double(number("headery") ?? 720) / 20
        footerDistance = Double(number("footery") ?? 720) / 20
    }

    /// Whether the report has a part the system's reader leaves out.
    public var hasParts: Bool { body != nil || !undrawable.isEmpty }

    /// The header or the footer of page `page`, the first being 0, in a report
    /// of `count` pages, with the numbers of both where it asks for them.
    public func piece(_ edge: Edge, page: Int, of count: Int) -> Piece? {
        let group: Group?
        if page == 0 && hasTitlePage {
            group = first[edge]
        } else if facesPages, (firstPageNumber + page) % 2 == 0 {
            group = even[edge]
        } else {
            group = all[edge]
        }
        guard let group else { return nil }
        var content = Content()
        content.collect(group, in: bytes)
        var edits: [Edit] = []
        let pictures = Self.replace(content.pictures, marking: mark, edits: &edits)
        for field in content.fields {
            switch field.name {
            case "PAGE": Self.set(field.result, to: firstPageNumber + page, edits: &edits)
            case "NUMPAGES", "SECTIONPAGES": Self.set(field.result, to: count, edits: &edits)
            default: break
            }
        }
        for word in content.words where word.name == "chpgn" { edits.append(Edit(range: word.range, text: "{\(firstPageNumber + page)}")) }
        // Without the word that says it is a header, it is a text.
        if let destination = group.words.first { edits.append(Edit(range: destination.range, text: "")) }
        var rtf = Data("{\\rtf1".utf8)
        rtf.append(tables)
        rtf.append(Self.apply(edits, to: bytes, in: group.range))
        rtf.append(contentsOf: Array("}".utf8))
        return Piece(rtf: rtf, pictures: pictures)
    }

    // MARK: The pieces

    private static let characterSet: Set<String> = ["ansi", "mac", "pc", "pca", "ansicpg", "deff", "uc"]
    private static let tableNames: Set<String> = ["fonttbl", "colortbl", "expandedcolortbl", "stylesheet"]

    private struct Edit {
        let range: Range<Int>
        let text: String
    }

    private static func apply(_ edits: [Edit], to bytes: [UInt8], in range: Range<Int>) -> Data {
        var data = Data(), position = range.lowerBound
        // Of two edits one inside the other, the outer one counts.
        for edit in edits.sorted(by: { ($0.range.lowerBound, -$0.range.upperBound) < ($1.range.lowerBound, -$1.range.upperBound) })
        where edit.range.lowerBound >= position && edit.range.upperBound <= range.upperBound {
            data.append(contentsOf: bytes[position..<edit.range.lowerBound])
            data.append(contentsOf: Array(edit.text.utf8))
            position = edit.range.upperBound
        }
        data.append(contentsOf: bytes[position..<range.upperBound])
        return data
    }

    private static func replace(_ pictures: [(range: Range<Int>, picture: Picture?)], marking mark: String,
                                edits: inout [Edit]) -> [(mark: String, picture: Picture)] {
        var marked: [(mark: String, picture: Picture)] = []
        for (range, picture) in pictures {
            guard let picture else { edits.append(Edit(range: range, text: "")); continue }
            let name = "\(mark)n\(marked.count)x"
            marked.append((name, picture))
            edits.append(Edit(range: range, text: "{\(name)}"))
        }
        return marked
    }

    /// The text a field shows, which is the one it had when it was saved.
    private static func set(_ result: Group, to number: Int, edits: inout [Edit]) {
        let text = result.allText
        guard let place = text.first else {
            edits.append(Edit(range: result.range.upperBound - 1..<result.range.upperBound - 1, text: "{\(number)}"))
            return
        }
        // In a group, or the control word before it would take the digits.
        edits.append(Edit(range: place, text: "{\(number)}"))
        for rest in text.dropFirst() { edits.append(Edit(range: rest, text: "")) }
    }

    private static func hasPageNumber(_ group: Group, in bytes: [UInt8]) -> Bool {
        var content = Content()
        content.collect(group, in: bytes)
        return content.fields.contains { $0.name == "PAGE" } || content.words.contains { $0.name == "chpgn" }
    }

    /// An empty one is as good as none.
    private static func isSame(_ one: Group?, _ other: Group, in bytes: [UInt8]) -> Bool {
        if let one { return bytes[one.range] == bytes[other.range] }
        var content = Content()
        content.collect(other, in: bytes)
        return content.pictures.isEmpty && content.undrawable.isEmpty
            && other.allText.allSatisfy { bytes[$0].allSatisfy { $0 == UInt8(ascii: " ") } }
    }

    // MARK: What a group holds

    /// What the reader leaves out of a group, in the order of the text.
    private struct Content {
        var edges: [(edge: Edge, group: Group)] = []
        /// Nil for a picture that is another form of the one before it.
        var pictures: [(range: Range<Int>, picture: Picture?)] = []
        var undrawable: Set<Undrawable> = []
        var fields: [(name: String, result: Group)] = []
        var words: [Group.Word] = []
        var sectionBreaks: [Int] = []

        mutating func collect(_ group: Group, in bytes: [UInt8]) {
            words += group.words
            sectionBreaks += group.words.filter { $0.name == "sect" }.map(\.range.lowerBound)
            var hasPicture = false
            for child in group.groups {
                let wasPicture = hasPicture
                hasPicture = false
                switch child.destination ?? "" {
                case "header", "headerl", "headerr", "headerf": edges.append((.header, child))
                case "footer", "footerl", "footerr", "footerf": edges.append((.footer, child))
                case "pict": take(child, in: child.range, of: bytes)
                case "shppict":
                    // Beside it, in \nonshppict, the same picture for older readers.
                    hasPicture = true
                    for picture in child.groups where picture.destination == "pict" { take(picture, in: child.range, of: bytes) }
                case "nonshppict" where wasPicture: pictures.append((child.range, nil))
                case "shp", "shpgrp", "do", "background": undrawable.insert(.shapes)
                case "object": undrawable.insert(.objects)
                case "footnote": undrawable.insert(.footnotes)
                case "fonttbl", "colortbl", "stylesheet", "info": break
                case _ where child.isIgnorable: break
                case "field":
                    if let instruction = child.groups.first(where: { $0.destination == "fldinst" }),
                       let result = child.groups.first(where: { $0.destination == "fldrslt" }) {
                        let text = instruction.allText.map { String(decoding: bytes[$0], as: UTF8.self) }.joined()
                        fields.append((text.split(separator: " ").first.map { $0.uppercased() } ?? "", result))
                    }
                    collect(child, in: bytes)
                default: collect(child, in: bytes)
                }
            }
        }

        private mutating func take(_ group: Group, in range: Range<Int>, of bytes: [UInt8]) {
            let data = group.data(of: bytes)
            guard !data.isEmpty else { return }
            guard group.words.contains(where: { $0.name == "pngblip" || $0.name == "jpegblip" }) else {
                undrawable.insert(.pictures)
                return
            }
            func value(_ name: String) -> Int? { group.words.last { $0.name == name }?.value }
            func points(_ name: String) -> Double { Double(value(name) ?? 0) / 20 }
            let width = points("picwgoal"), height = points("pichgoal")
            pictures.append((range, Picture(data: data, size: width > 0 && height > 0 ? CGSize(width: width, height: height) : nil,
                                            crop: (points("piccropl"), points("piccropt"), points("piccropr"), points("piccropb")),
                                            scale: CGSize(width: Double(value("picscalex") ?? 100) / 100, height: Double(value("picscaley") ?? 100) / 100))))
        }
    }

    /// A group of the RTF: what is between two braces. Not changed once read.
    private final class Group: @unchecked Sendable {
        struct Word: Sendable {
            let name: String
            let value: Int?
            let range: Range<Int>
        }

        private(set) var range: Range<Int>
        /// Its first word, when nothing is before it.
        private(set) var destination: String?
        /// Whether a reader that does not know the destination is to skip it.
        private(set) var isIgnorable = false
        private(set) var words: [Word] = []
        private(set) var groups: [Group] = []
        private(set) var text: [Range<Int>] = []
        private var binary: Range<Int>?

        private init(at start: Int) { range = start..<start }

        /// The text of the group and of those inside it, in order.
        var allText: [Range<Int>] {
            (text + groups.flatMap(\.allText)).sorted { $0.lowerBound < $1.lowerBound }
        }

        /// The bytes of a picture, written in hexadecimal or as they are.
        func data(of bytes: [UInt8]) -> Data {
            if let binary { return Data(bytes[binary]) }
            var data = Data(), high: UInt8?
            for range in text {
                for byte in bytes[range] {
                    let digit: UInt8
                    switch byte {
                    case 48...57: digit = byte - 48
                    case 65...70: digit = byte - 55
                    case 97...102: digit = byte - 87
                    default: continue
                    }
                    if let value = high { data.append(value << 4 | digit); high = nil } else { high = digit }
                }
            }
            return data
        }

        /// The groups of `bytes`; those not closed go to the end, as for the
        /// reader. Nil when they are inside one another beyond what any writer
        /// makes.
        static func parse(_ bytes: [UInt8]) -> Group? {
            var open: [Group] = []
            var position = 0
            func isLetter(_ index: Int) -> Bool { index < bytes.count && (65...90 ~= bytes[index] || 97...122 ~= bytes[index]) }
            func isDigit(_ index: Int) -> Bool { index < bytes.count && 48...57 ~= bytes[index] }
            while position < bytes.count {
                let start = position
                switch bytes[position] {
                case UInt8(ascii: "{"):
                    guard open.count < 500 else { return nil }
                    open.append(Group(at: start))
                    position += 1
                case UInt8(ascii: "}"):
                    position += 1
                    guard let closed = open.popLast() else { return nil }
                    closed.range = closed.range.lowerBound..<position
                    guard let parent = open.last else { return closed }
                    parent.groups.append(closed)
                case UInt8(ascii: "\\") where isLetter(position + 1):
                    position += 1
                    while isLetter(position) { position += 1 }
                    let name = String(decoding: bytes[start + 1..<position], as: UTF8.self)
                    let sign = position
                    if position < bytes.count, bytes[position] == UInt8(ascii: "-"), isDigit(position + 1) { position += 1 }
                    while isDigit(position) { position += 1 }
                    let value = Int(String(decoding: bytes[sign..<position], as: UTF8.self))
                    if position < bytes.count, bytes[position] == UInt8(ascii: " ") { position += 1 }
                    guard let group = open.last else { return nil }
                    if name == "bin", let value, value > 0 {
                        group.binary = position..<min(value, bytes.count - position) + position
                        position = min(value, bytes.count - position) + position
                    }
                    if group.words.isEmpty && group.groups.isEmpty && group.text.isEmpty { group.destination = name }
                    group.words.append(Word(name: name, value: value, range: start..<position))
                case UInt8(ascii: "\\"):
                    guard let group = open.last else { return nil }
                    let symbol = position + 1 < bytes.count ? bytes[position + 1] : 0
                    position = min(position + (symbol == UInt8(ascii: "'") ? 4 : 2), bytes.count)
                    if symbol == UInt8(ascii: "*") { group.isIgnorable = group.isIgnorable || group.words.isEmpty } else { group.text.append(start..<position) }
                case UInt8(ascii: "\r"), UInt8(ascii: "\n"):
                    position += 1
                default:
                    guard let group = open.last else { return nil }
                    while position < bytes.count, !Self.ends.contains(bytes[position]) { position += 1 }
                    group.text.append(start..<position)
                }
            }
            while let last = open.popLast() {
                last.range = last.range.lowerBound..<bytes.count
                guard let parent = open.last else { return last }
                parent.groups.append(last)
            }
            return nil
        }

        private static let ends = Set("{}\\\r\n".utf8)
    }
}
