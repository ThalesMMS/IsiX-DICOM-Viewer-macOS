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
import ImageIO
import Testing
@testable import IsiXDICOMFile

@Suite struct TIFFPagesTests {

    private struct Layout: Sendable, CustomTestStringConvertible {
        var isBig = false, isBigEndian = false
        var testDescription: String { (isBig ? "BigTIFF" : "TIFF") + (isBigEndian ? " MM" : " II") }
    }
    private static let layouts = [false, true].flatMap { big in [false, true].map { Layout(isBig: big, isBigEndian: $0) } }

    /// A grey image of `width` × 2 pixels, all of the value `width`.
    private struct Directory {
        var width: UInt64
        var subfile: UInt64?
        var compression: UInt64 = 1
    }

    /// A TIFF of `directories`; `end` replaces the last link.
    private func tiff(_ directories: [Directory], _ layout: Layout = Layout(), end: UInt64 = 0) -> Data {
        func bytes(_ value: UInt64, _ size: Int) -> Data {
            let little = (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) }
            return Data(layout.isBigEndian ? little.reversed() : little)
        }
        let long = layout.isBig ? 8 : 4
        var data = Data((layout.isBigEndian ? "MM" : "II").utf8) + bytes(layout.isBig ? 43 : 42, 2)
        if layout.isBig { data += bytes(8, 2) + bytes(0, 2) }
        data += bytes(UInt64(data.count + long), long)
        for (index, directory) in directories.enumerated() {
            var entries: [(tag: UInt64, value: UInt64)] = [
                (256, directory.width), (257, 2), (258, 8), (259, directory.compression), (262, 1), (273, 0), (277, 1), (278, 2),
                (279, directory.width * 2),
            ]
            if let subfile = directory.subfile { entries.insert((254, subfile), at: 0) }
            let pixels = UInt64(data.count + (layout.isBig ? 8 : 2) + entries.count * (layout.isBig ? 20 : 12) + long)
            data += bytes(UInt64(entries.count), layout.isBig ? 8 : 2)
            for entry in entries {
                // Every value a LONG of one item, at the start of its field.
                data += bytes(entry.tag, 2) + bytes(4, 2) + bytes(1, long) + bytes(entry.tag == 273 ? pixels : entry.value, 4)
                if layout.isBig { data += Data(count: 4) }
            }
            data += bytes(index == directories.count - 1 ? end : pixels + directory.width * 2, long)
            data += Data(repeating: UInt8(directory.width), count: Int(directory.width) * 2)
        }
        return data
    }

    /// The width and the first pixel of the only image of each page; nil for one ImageIO does not read.
    private func images(_ pages: TIFFPages) -> [[Int]?] {
        (0..<pages.count).map { page in
            guard let file = pages.file(ofPage: page), let source = CGImageSourceCreateWithData(file as CFData, nil),
                  CGImageSourceGetCount(source) == 1, let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let pixels = image.dataProvider?.data as Data?, let first = pixels.first else { return nil }
            return [image.width, Int(first)]
        }
    }

    @Test(arguments: layouts) private func eachPageIsAFileOfItsOwn(_ layout: Layout) throws {
        let pages = try #require(TIFFPages(tiff([Directory(width: 20), Directory(width: 22, subfile: 2), Directory(width: 24)], layout)))
        #expect(images(pages) == [[20, 20], [22, 22], [24, 24]])
        #expect(pages.file(ofPage: 3) == nil && pages.file(ofPage: -1) == nil)
    }

    @Test(arguments: layouts) private func copiesAndMasksAreNoPagesWhereverTheyAre(_ layout: Layout) throws {
        let pages = try #require(TIFFPages(tiff([Directory(width: 8, subfile: 1), Directory(width: 20), Directory(width: 10, subfile: 1),
                                                 Directory(width: 22, subfile: 2), Directory(width: 22, subfile: 4),
                                                 Directory(width: 24)], layout)))
        #expect(images(pages) == [[20, 20], [22, 22], [24, 24]])
    }

    /// A compression that does not exist, and a file cut before its last page.
    @Test(arguments: layouts) private func aPageThatCannotBeReadIsStillAPage(_ layout: Layout) throws {
        let pages = try #require(TIFFPages(tiff([Directory(width: 20), Directory(width: 22, compression: 34999), Directory(width: 24)], layout,
                                                end: 50_000)))
        #expect(images(pages) == [[20, 20], nil, [24, 24], nil])
        #expect(pages.file(ofPage: 3) == nil)
    }

    @Test func aFileOfOnePageIsLeftAsItIs() throws {
        let file = tiff([Directory(width: 20)])
        #expect(try #require(TIFFPages(file)).file(ofPage: 0) == file)
        // Data that does not start at 0.
        let slice = (Data([1, 2, 3]) + tiff([Directory(width: 20), Directory(width: 22)])).dropFirst(3)
        #expect(images(try #require(TIFFPages(slice))) == [[20, 20], [22, 22]])
    }

    @Test func aChainThatTurnsBackEnds() throws {
        #expect(try #require(TIFFPages(tiff([Directory(width: 20), Directory(width: 22)], end: 8))).count == 2)
    }

    @Test func otherFilesHaveNoPages() {
        for other in ["", "II", "II*", "%PDF-1.4", "MMMMMMMM"] {
            #expect(TIFFPages(Data(other.utf8)) == nil, "\(other)")
        }
        #expect(TIFFPages(tiff([Directory(width: 8, subfile: 1)])) == nil, "only a copy")
    }
}
