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
import Testing
@testable import IsiXDatabase

@Suite struct RichTextPartsTests {

    private func parts(_ content: String) throws -> RichTextParts {
        try #require(RichTextParts(rtf: Data(("{\\rtf1\\ansi\\ansicpg1252\\deff0{\\fonttbl{\\f0 Helvetica;}}" + content + "}").utf8)))
    }

    private func text(_ piece: RichTextParts.Piece?) -> String? {
        piece.map { String(decoding: $0.rtf, as: UTF8.self) }
    }

    @Test func aReportWithNoneOfThemIsReadAsItIs() throws {
        // Braces, a backslash and an accent of the text, and what every reader skips.
        let plain = try parts("{\\*\\generator Msftedit;}{\\info{\\title \\{\\header no\\}}}\\pard A \\'e7 \\\\pict \\{x\\}\\par")
        #expect(plain.body == nil && plain.undrawable.isEmpty && !plain.hasParts)
        #expect(plain.piece(.header, page: 0, of: 1) == nil && plain.piece(.footer, page: 0, of: 1) == nil)
        #expect(RichTextParts(rtf: Data("not RTF".utf8)) == nil)
        // The bullets of a list are not in the text, nor is the preview of the file.
        #expect(try !parts("{\\*\\listpicture{\\pict\\wmetafile8 01}}text").hasParts)
    }

    @Test func aPictureLeavesAMarkInItsPlaceAndIsReadInBothForms() throws {
        let hex = try parts("before {\\*\\shppict{\\pict\\picwgoal200\\pichgoal100\\pngblip{\\*\\blipuid ffff}\n0A0b\nFF}}{\\nonshppict{\\pict\\wmetafile8 0102}} after")
        let picture = try #require(hex.body?.pictures.first)
        #expect(hex.body?.pictures.count == 1 && picture.picture.data == Data([0x0A, 0x0B, 0xFF]) && picture.picture.size == CGSize(width: 10, height: 5))
        #expect(text(hex.body)?.hasSuffix("before {\(picture.mark)} after}") == true)
        #expect(hex.undrawable.isEmpty)
        // As they are, braces among them.
        var bytes = Data("{\\rtf1 a{\\pict\\jpegblip\\bin4 ".utf8)
        bytes.append(contentsOf: [0x7D, 0x7B, 0x5C, 0x00])
        bytes.append(contentsOf: Array("}b}".utf8))
        let binary = try #require(RichTextParts(rtf: bytes)?.body)
        #expect(binary.pictures.first?.picture.data == Data([0x7D, 0x7B, 0x5C, 0x00]) && text(binary)?.hasSuffix("}b}") == true)
        #expect(binary.pictures.first?.picture.size == nil)
    }

    @Test func eachPageHasItsHeaderWithItsNumbers() throws {
        let report = try parts("\\facingp\\titlepg\\headery360{\\headerf first}{\\headerl even}{\\headerr odd {\\field{\\*\\fldinst { PA}{GE }}{\\fldrslt {\\b 1}2}}/\\chpgn}"
                               + "{\\footerr of {\\field{\\*\\fldinst NUMPAGES}{\\fldrslt}}}body\\par")
        #expect(report.headerDistance == 18 && report.footerDistance == 36)
        let headers = (0..<3).map { text(report.piece(.header, page: $0, of: 12)) ?? "" }
        #expect(headers[0].hasSuffix("{first}}") && headers[1].hasSuffix("{even}}") && headers[0].contains("\\ansicpg1252") && headers[0].contains("{\\fonttbl"))
        #expect(headers[2].contains("odd ") && headers[2].contains("{\\fldrslt {\\b {3}}}") && headers[2].hasSuffix("/{3}}}"))
        #expect(report.piece(.footer, page: 0, of: 12) == nil && report.piece(.footer, page: 1, of: 12) == nil)
        #expect(text(report.piece(.footer, page: 2, of: 12))?.contains("{12}") == true)
        #expect(text(report.body)?.contains("first") == false && text(report.body)?.contains("body") == true)
        // Numbered from another page than the first, when the section says to.
        for (section, number) in [("\\pgnrestart\\pgnstarts5", 5), ("\\pgnstarts5", 1)] {
            #expect(try text(parts(section + "{\\footer\\chpgn}a").piece(.footer, page: 0, of: 1))?.hasSuffix("{{\(number)}}}") == true, "\(section)")
        }
    }

    @Test func whatIsNotDrawnIsNamed() throws {
        let cases: [(String, [RichTextParts.Undrawable])] = [
            ("{\\pict\\wmetafile8 0102}", [.pictures]), ("{\\pict\\wmetafile8 }", []),
            ("{\\header{\\shp{\\*\\shpinst{\\sp{\\sn pib}{\\sv{\\pict\\pngblip 01}}}}}}", [.shapes]),
            ("{\\*\\do\\dobxpage}{\\object{\\*\\objdata 00}}{\\footnote n}", [.shapes, .objects, .footnotes]),
            ("{\\header A}a{\\b\\sect}\\sectd{\\header B}b", [.sectionHeaders]),
            ("a\\sect\\sectd{\\footer B}b", [.sectionHeaders]),
            ("{\\header A}a\\sect\\sectd{\\header A}b\\sect c", []),
            ("a\\sect\\sectd{\\footer\\pard {\\b \\par }}b", []), ("{\\footer A}a\\sect\\sectd{\\footer\\pard\\par}b", [.sectionHeaders]),
            // A break in a group, before one that is in none: the header is that of the second section.
            ("{\\header A}a{\\b\\sect}\\sectd{\\header B}b\\sect\\sectd c", [.sectionHeaders]),
            // The pages of a later section are numbered again.
            ("{\\footer\\chpgn}a\\sect\\sectd\\pgnrestart\\pgnstarts1 b", [.sectionHeaders]),
            ("{\\footer A}a\\sect\\sectd\\pgnrestart\\pgnstarts1 b", []),
            // Of a first page the report does not have.
            ("{\\headerf{\\shp{\\*\\shpinst}}}a", []), ("\\titlepg{\\headerf{\\shp{\\*\\shpinst}}}a", [.shapes]),
        ]
        for (content, expected) in cases {
            #expect(try parts(content).undrawable == expected, "\(content)")
        }
    }

    @Test func aFileThatEndsTooSoonIsReadToItsEnd() throws {
        let cut = try #require(RichTextParts(rtf: Data("{\\rtf1{\\header A}{\\b text".utf8)))
        #expect(text(cut.piece(.header, page: 0, of: 1)) == "{\\rtf1{A}}" && cut.body != nil)
        #expect(RichTextParts(rtf: Data("{\\rtf1{\\pict\\pngblip\\bin99 ab".utf8))?.body?.pictures.first?.picture.data == Data("ab".utf8))
        #expect(RichTextParts(rtf: Data(("{\\rtf1" + String(repeating: "{", count: 9999)).utf8)) == nil)
    }
}
