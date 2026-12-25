//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation

/// Where a file that is not DICOM came from: the name it had and the folder it
/// was in.
///
/// Such a file has no identity of its own, and the database makes one of its
/// name: `scan001.jpg`, `scan002.jpg`... are one series. The name alone is not
/// enough, since the `1.jpg` of one patient's folder and the `1.jpg` of another's
/// were one image. The key of the folder tells them apart, and keeps the files
/// of one folder, imported together, in one study.
///
/// The data folder gives the file a number for a name. The origin is therefore
/// written in the copy, in an extended attribute, which goes with it to another
/// database and is there when the index is rebuilt.
public struct ImportedFileOrigin: Equatable, Sendable, Codable {
    /// The name the file arrived with, its extension included.
    public let name: String
    /// Sixteen hexadecimal digits of the folder, and of the import when it brings a copy.
    public let folderKey: String

    public init(name: String, folderKey: String) {
        self.name = name
        self.folderKey = folderKey
    }

    private init(path: String, telling token: String?) {
        let folder = ((path as NSString).deletingLastPathComponent as NSString).standardizingPath
        let digest = SHA256.hash(data: Data((token.map { folder + "\n" + $0 } ?? folder).utf8))
        name = (path as NSString).lastPathComponent
        folderKey = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The origin of a file indexed where it is: the same each time it is read.
    public init(inPlace path: String) {
        self.init(path: path, telling: nil)
    }

    /// The origin of a file that is copied, or moved, into the database by the
    /// import `importIdentifier`. A folder emptied and filled again, as that of a
    /// scanner is, brings other files under the same names another day.
    public init(path: String, importedBy importIdentifier: String) {
        self.init(path: path, telling: importIdentifier)
    }

    /// The origin of a file of the incoming folder `incoming`. In a folder of
    /// its own there, which an archive or a person put whole, it is that folder,
    /// told from another of the same name by what the disk says of it: the scans
    /// that take its files may be far apart. Loose files are those of the import
    /// `importIdentifier`.
    ///
    /// A file the import gave back to the folder, or that comes from the data
    /// folder under its number, keeps the origin `written` in it.
    public init(incomingFile path: String, in incoming: String, importedBy importIdentifier: String, written: ImportedFileOrigin?) {
        let folder = (path as NSString).deletingLastPathComponent
        guard (folder as NSString).standardizingPath != (incoming as NSString).standardizingPath else {
            let name = (path as NSString).lastPathComponent
            let stem = (name as NSString).deletingPathExtension
            if let written, written.name == name || stem.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
                self = written
            } else {
                self.init(path: path, telling: importIdentifier)
            }
            return
        }
        var info = stat()
        let found = lstat(folder, &info) == 0
        self.init(path: path, telling: found
            ? "\(info.st_dev) \(info.st_ino) \(info.st_birthtimespec.tv_sec) \(info.st_birthtimespec.tv_nsec)" : importIdentifier)
    }

    // MARK: - In the file

    private static let attribute = "isix.imported-file.origin"

    /// The origin written in the file at `path`; nil for a file without one.
    public static func written(at path: String) -> ImportedFileOrigin? {
        let size = getxattr(path, attribute, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard getxattr(path, attribute, &bytes, size, 0, 0) == size, let text = String(validating: bytes, as: UTF8.self),
              let slash = text.firstIndex(of: "/") else { return nil }
        let key = text[..<slash], name = text[text.index(after: slash)...]
        guard !key.isEmpty, !name.isEmpty, !name.contains("/") else { return nil }
        return ImportedFileOrigin(name: String(name), folderKey: String(key))
    }

    /// Writes the origin in the file at `path`, a copy the database owns; false
    /// when the volume does not take it. A copy made from a read-only medium is
    /// read-only too, and stays so.
    @discardableResult
    public func write(at path: String) -> Bool {
        let bytes = Array((folderKey + "/" + name).utf8)
        func set() -> Bool { setxattr(path, Self.attribute, bytes, bytes.count, 0, 0) == 0 }
        if set() { return true }
        var info = stat()
        guard errno == EACCES || errno == EPERM, lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              chmod(path, info.st_mode & 0o7777 | S_IWUSR) == 0 else { return false }
        defer { chmod(path, info.st_mode & 0o7777) }
        return set()
    }
}
