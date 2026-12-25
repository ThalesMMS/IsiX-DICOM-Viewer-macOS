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

/// Why the albums file was not written or read, beside the errors of the disk
/// and of the save of the database, which are thrown as they are.
public enum AlbumsFileError: LocalizedError, Equatable {
    /// The file opens and is no list of albums.
    case notAnAlbumsFile
    /// The database did not give its albums: the file was not written.
    case albumsNotRead

    public var errorDescription: String? {
        switch self {
        case .notAnAlbumsFile:
            NSLocalizedString("The file is damaged or is not an albums file.", comment: "Reason given when albums are imported from a file")
        case .albumsNotRead:
            NSLocalizedString("The albums could not be read from the database.", comment: "Reason given when the albums of a database are saved to a file")
        }
    }
}

/// What reading an albums file did to the database.
public struct AlbumsFileImport: Sendable, Equatable {
    /// The albums created.
    public var added = 0
    /// Those the database had already, which got the studies of the file.
    public var found = 0

    public init(added: Int = 0, found: Int = 0) {
        self.added = added
        self.found = found
    }
}

extension AlbumsFileEntry {
    /// The entries of the albums file at `path`. Throws the error of a file that
    /// cannot be read, and `notAnAlbumsFile` for one that holds something else.
    public static func entries(ofFileAtPath path: String) throws -> [AlbumsFileEntry] {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let entries = entries(ofPropertyList: try? PropertyListSerialization.propertyList(from: data, format: nil)) else {
            throw AlbumsFileError.notAnAlbumsFile
        }
        return entries
    }

    /// Writes the entries of the albums file, as `propertyList` makes them, as the
    /// XML property list it always was, whole and atomically.
    public static func write(_ entries: [Any], toFile path: String) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: entries, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
