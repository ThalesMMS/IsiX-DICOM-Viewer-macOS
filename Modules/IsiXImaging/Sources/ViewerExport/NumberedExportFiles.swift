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

/// The files an export of several images writes in a folder the user chose:
/// name.1.jpg, name.2.jpg, … The folder panel asks nothing about them, nor
/// does a save panel, which asks about the name typed and not about the
/// numbered ones: the export looks here for those that exist, and asks before
/// it writes the first.
public struct NumberedExportFiles: Sendable, Equatable {
    public let folder: URL
    /// The name before the number.
    public let name: String
    public let fileExtension: String
    /// How many images there are to write.
    public let count: Int
    /// The digits of a number, padded with zeros: 4 gives name.0001.jpg.
    public let digits: Int
    /// The number of the first image.
    public let firstNumber: Int
    /// What follows the name of a file written beside the images: raw.txt
    /// gives name.raw.txt. Nil without one.
    public let companion: String?

    /// `name` as the user typed it, or as the series has it: a slash, which
    /// would name a folder, becomes a hyphen, and an extension typed with it
    /// goes. So does the padded number of the first image: Series.0001.jpg, the
    /// name of a file of an earlier export, means Series. An empty
    /// `fileExtension` gives name.1.
    public init(folder: URL, name: String, fileExtension: String, count: Int, digits: Int = 1, firstNumber: Int = 1, companion: String? = nil) {
        var name = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        if !fileExtension.isEmpty && name.lowercased().hasSuffix("." + fileExtension.lowercased()) { name.removeLast(fileExtension.count + 1) }
        let first = "." + Self.padded(firstNumber, digits)
        if digits > 1 && name.hasSuffix(first) { name.removeLast(first.count) }
        self.folder = folder
        self.name = name.isEmpty ? "image" : name
        self.fileExtension = fileExtension
        self.count = max(count, 0)
        self.digits = max(digits, 1)
        self.firstNumber = firstNumber
        self.companion = companion
    }

    private static func padded(_ number: Int, _ digits: Int) -> String {
        let text = String(number)
        return String(repeating: "0", count: max(digits - text.count, 0)) + text
    }

    /// What follows the number of an image.
    private var suffix: String { fileExtension.isEmpty ? "" : "." + fileExtension }

    /// The file of the image `number`, the first one's being `firstNumber`.
    public func url(_ number: Int) -> URL {
        folder.appendingPathComponent("\(name).\(Self.padded(number, digits))\(suffix)", isDirectory: false)
    }

    /// The file beside the images.
    public var companionURL: URL? { companion.map { folder.appendingPathComponent("\(name).\($0)", isDirectory: false) } }

    /// Every file the export writes, in order.
    public var urls: [URL] {
        guard count > 0 else { return [] }
        return (firstNumber..<firstNumber + count).map(url) + [companionURL].compactMap(\.self)
    }

    /// Those that something has already: a file, a folder or a link, whether
    /// or not the link leads anywhere.
    public func existing(in fileManager: FileManager = .default) -> [URL] {
        urls.filter { (try? fileManager.attributesOfItem(atPath: $0.path)) != nil }
    }

    /// The images of a longer export of the same name, numbered past the last
    /// one this writes: they stay in the folder when the others are replaced.
    public func leftOver(in fileManager: FileManager = .default) -> [URL] {
        let files = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        let numbers = files.compactMap { file -> Int? in
            guard file.hasPrefix(name + "."), file.hasSuffix(suffix),
                  let number = Int(file.dropFirst(name.count + 1).dropLast(suffix.count)),
                  number >= firstNumber + count, url(number).lastPathComponent == file else { return nil }
            return number
        }
        return numbers.sorted().map(url)
    }

    /// Writes the image `number`. Without the user's consent to replace files
    /// (`replacing`), one that appeared after they were looked for stays, and
    /// the write fails.
    public func write(_ data: Data, number: Int, replacing: Bool) throws {
        try write(data, to: url(number), replacing: replacing)
    }

    /// Writes the file beside the images, on the same terms.
    public func writeCompanion(_ data: Data, replacing: Bool) throws {
        if let companionURL { try write(data, to: companionURL, replacing: replacing) }
    }

    /// Writes every image in order, the one at each index from 0 as `data`
    /// gives it, then the file beside them. The first that cannot be written
    /// ends the export: how many images were written, and why no more were.
    public func writeAll(replacing: Bool, companion: Data? = nil, _ data: (Int) throws -> Data) -> (written: Int, failure: (any Error)?) {
        var written = 0
        do {
            for index in 0..<count {
                try autoreleasepool { try write(data(index), number: firstNumber + index, replacing: replacing) }
                written += 1
            }
            if let companion { try writeCompanion(companion, replacing: replacing) }
            return (written, nil)
        } catch {
            return (written, error)
        }
    }

    private func write(_ data: Data, to url: URL, replacing: Bool) throws {
        try data.write(to: url, options: replacing ? .atomic : .withoutOverwriting)
    }
}
