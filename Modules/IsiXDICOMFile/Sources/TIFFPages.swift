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

/// The pages of a TIFF file, each as a TIFF file of that page alone.
///
/// ImageIO counts the images of a TIFF without those it cannot read, the
/// smaller copies and the masks, but gives the image of an index as if it had
/// counted them: with one of them among the pages, an index gives the copy, or
/// an empty image, and the last page is out of reach. A file with a single
/// directory gives its image or none.
public struct TIFFPages: Sendable {

    private struct Page {
        /// Where the directory of the page is; nil when a cut file ends before it does.
        let directory: Int?
        /// Where the directory has the offset of the next one, when it is not 0.
        let link: Int?
    }

    private let file: Data
    private let isLittleEndian: Bool
    /// Where the header has the offset of the first directory, and the size of an offset.
    private let firstLink: Int
    private let offsetSize: Int
    private var pages: [Page] = []

    public var count: Int { pages.count }

    /// The images of the chain of directories of `file` that are neither a
    /// smaller copy nor the mask of another. A page that ImageIO cannot read
    /// is one too, and so is the one a cut file points to past its end. Nil
    /// when `file` is not a TIFF, or has no page.
    public init?(_ file: Data) {
        self.file = file
        isLittleEndian = file.prefix(2) == Data("II".utf8)
        guard isLittleEndian || file.prefix(2) == Data("MM".utf8) else { return nil }
        // A BigTIFF, 43, has longer counts and offsets.
        let version = Self.number(in: file, at: 2, size: 2, isLittleEndian)
        guard version == 42 || version == 43 else { return nil }
        let isBig = version == 43
        firstLink = isBig ? 8 : 4
        offsetSize = isBig ? 8 : 4
        let countSize = isBig ? 8 : 2, entrySize = isBig ? 20 : 12

        var seen = Set<Int>()
        var next = number(at: firstLink, size: offsetSize)
        while let directory = next, directory != 0, seen.insert(directory).inserted {
            guard let entries = number(at: directory, size: countSize), entries <= file.count / entrySize,
                  directory + countSize + entries * entrySize <= file.count else {
                pages.append(Page(directory: nil, link: nil))
                break
            }
            var isPage = true
            for entry in 0..<entries {
                let start = directory + countSize + entry * entrySize
                let value = start + entrySize - offsetSize
                switch number(at: start, size: 2) {
                case 254: // NewSubfileType: a smaller copy (1), a mask (4)
                    if let type = number(at: value, size: 4), type & 5 != 0 { isPage = false }
                case 255: // SubfileType, the former one: a smaller copy
                    if number(at: value, size: 2) == 2 { isPage = false }
                default: break
                }
            }
            let link = directory + countSize + entries * entrySize
            next = number(at: link, size: offsetSize)
            if isPage { pages.append(Page(directory: directory, link: (next ?? 0) == 0 ? nil : link)) }
        }
        if pages.isEmpty { return nil }
    }

    /// The file with `page`, from 0, as its only directory, everything else in
    /// its place; nil when the file ends before the directory does.
    public func file(ofPage page: Int) -> Data? {
        guard pages.indices.contains(page), let directory = pages[page].directory else { return nil }
        var alone = file
        if number(at: firstLink, size: offsetSize) != directory { put(directory, at: firstLink, in: &alone) }
        if let link = pages[page].link { put(0, at: link, in: &alone) }
        return alone
    }

    private func put(_ offset: Int, at position: Int, in data: inout Data) {
        let little = (0..<offsetSize).map { UInt8(truncatingIfNeeded: offset >> (8 * $0)) }
        let start = data.startIndex + position
        data.replaceSubrange(start..<(start + offsetSize), with: isLittleEndian ? little : little.reversed())
    }

    private func number(at offset: Int, size: Int) -> Int? {
        Self.number(in: file, at: offset, size: size, isLittleEndian)
    }

    /// The number of `size` bytes at `offset`; nil past the end.
    private static func number(in data: Data, at offset: Int, size: Int, _ isLittleEndian: Bool) -> Int? {
        guard offset <= data.count - size else { return nil }
        let start = data.startIndex + offset
        let bytes = data[start..<(start + size)]
        let value = isLittleEndian ? bytes.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                                   : bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return Int(exactly: value)
    }
}
