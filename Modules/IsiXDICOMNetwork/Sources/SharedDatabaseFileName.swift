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

/// What `SENDN` says of each file, before its bytes: the name it arrived with,
/// the key of the folder it was in and when it was created. A file that is not
/// DICOM is read by the extension of its name, and identified by the name and
/// the folder; the date of its study is that of the file.
///
/// The server gives the file a name of its own, so that all it takes from this
/// one is the extension: what could be a path is no name here.
public struct SharedDatabaseFileName: Sendable, Equatable {
    public let name: String
    /// Hexadecimal digits.
    public let folderKey: String
    /// When the file was created; nil when its disk does not say.
    public let created: Date?

    /// nil for what is no file name, or no key.
    public init?(name: String, folderKey: String, created: Date? = nil) {
        guard !name.isEmpty, name.utf8.count <= 1024, name != ".", name != "..", !name.utf8.contains(where: { $0 == 0x2F || $0 == 0 }),
              (1...64).contains(folderKey.utf8.count),
              folderKey.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else { return nil }
        self.name = name
        self.folderKey = folderKey
        self.created = created
    }

    /// From the strings of the request; nil also for a date that is no number of
    /// seconds, or none a disk keeps.
    init?(strings: [String?]) {
        guard strings.count == Self.stringCount, let date = strings[2] else { return nil }
        let seconds = Double(date)
        guard date.isEmpty || seconds.map({ $0.isFinite && abs($0) < 1e11 }) == true else { return nil }
        self.init(name: strings[0] ?? "", folderKey: strings[1] ?? "", created: seconds.map(Date.init(timeIntervalSince1970:)))
    }

    /// How many strings the request carries of each file.
    static let stringCount = 3

    /// In lower case, as the database names its files.
    public var pathExtension: String { (name as NSString).pathExtension.lowercased() }

    /// The strings, as the request carries them: the date in seconds since 1970,
    /// empty without one.
    public var field: Data {
        [name, folderKey, created.map { "\($0.timeIntervalSince1970)" } ?? ""].reduce(into: Data()) { data, text in
            let bytes = Array(text.utf8) + [0]
            data.append(SharedDatabaseReply.integer(UInt32(bytes.count)))
            data.append(contentsOf: bytes)
        }
    }

    /// `SENDN` without files, which only asks whether the server knows it: one
    /// that does answers that it filed none, and another closes the connection.
    public static let question = Data(SharedDatabaseCommand.namedUpload.rawValue.utf8) + [0] + SharedDatabaseReply.integer(0)
}
