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
import Testing
@testable import IsiXDatabase

/// ZIP archives with the names in any bytes, as Windows writes them: zip makes
/// the archive with ASCII names of the same length, and the bytes of the names
/// are put in their place.
enum CodePageZip {
    /// `text` in a code page, or in UTF-8 when none is given.
    static func bytes(_ text: String, _ codePage: CFStringEncodings? = nil) -> [UInt8] {
        guard let codePage else { return Array(text.utf8) }
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(codePage.rawValue)))
        return [UInt8](text.data(using: encoding) ?? Data())
    }

    /// Writes `archive` with `entries`, made by `system` (0 FAT, 3 Unix, 11
    /// NTFS), the names marked as UTF-8 when `marked`.
    static func make(_ archive: String, _ entries: [(name: [UInt8], contents: Data)], system: UInt8 = 0, marked: Bool = false,
                     password: String? = nil) throws {
        let files = FileManager.default
        let folder = archive + ".source"
        try files.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(atPath: folder) }
        var placeholders: [String] = []
        for (index, entry) in entries.enumerated() {
            let number = "\(index)q"
            let placeholder = number + String(repeating: "Z", count: entry.name.count - number.utf8.count)
            try entry.contents.write(to: URL(fileURLWithPath: folder + "/" + placeholder))
            placeholders.append(placeholder)
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: ProtectedZipArchiver.systemZip)
        task.arguments = ["-q", "-X"] + (password.map { ["-P", $0] } ?? []) + [archive] + placeholders
        task.currentDirectoryURL = URL(fileURLWithPath: folder)
        try task.run()
        task.waitUntilExit()
        #expect(task.terminationStatus == 0)

        var zip = try Data(contentsOf: URL(fileURLWithPath: archive))
        for (placeholder, entry) in Swift.zip(placeholders, entries) {
            // Once before the file and once in the directory.
            for (signature, name, flags, madeBy) in [([0x50, 0x4b, 3, 4], 30, 7, nil), ([0x50, 0x4b, 1, 2], 46, 9, 5)] as [([UInt8], Int, Int, Int?)] {
                let header = try #require(headers(signature, in: zip).first { zip[($0 + name)...].starts(with: placeholder.utf8) })
                zip.replaceSubrange((header + name) ..< (header + name + entry.name.count), with: entry.name)
                if marked { zip[header + flags] |= 0x08 }
                if let madeBy { zip[header + madeBy] = system }
            }
        }
        try zip.write(to: URL(fileURLWithPath: archive))
    }

    private static func headers(_ signature: [UInt8], in zip: Data) -> [Int] {
        var found: [Int] = []
        var start = zip.startIndex
        while let range = zip.range(of: Data(signature), in: start ..< zip.endIndex) {
            found.append(range.lowerBound)
            start = range.upperBound
        }
        return found
    }

    /// What unzip itself ends with on `archive`.
    static func unzipStatus(_ archive: String) throws -> Int32 {
        let folder = archive + ".unzip"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: ProtectedZipArchiver.systemUnzip)
        task.arguments = ProtectedZipArchiver.extractionArguments(archive: archive, destination: folder)
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus
    }

    /// The files below `folder`, by their path in it.
    static func contents(of folder: String) -> [String: Data] {
        var found: [String: Data] = [:]
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: folder)) ?? [] {
            var isDirectory: ObjCBool = false
            let whole = folder + "/" + path
            if FileManager.default.fileExists(atPath: whole, isDirectory: &isDirectory), !isDirectory.boolValue {
                found[path] = FileManager.default.contents(atPath: whole)
            }
        }
        return found
    }

    /// Bytes no two of which are the same file, larger than one read when
    /// `count` says so, and not all compressible.
    static func synthetic(_ seed: UInt8, _ count: Int = 5000) -> Data {
        var state = UInt32(seed) + 1
        return Data((0 ..< count).map { index in
            state = state &* 1_664_525 &+ 1_013_904_223
            return index % 3 == 0 ? UInt8(truncatingIfNeeded: state >> 24) : seed
        })
    }
}
