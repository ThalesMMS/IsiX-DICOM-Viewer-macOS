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

/// The folder where the 16-bit CLUTs of the 3D windows are saved, a property
/// list each, named after its CLUT: the menu lists the CLUTs by the names of
/// their files. Earlier versions saved them as archives without an extension,
/// which are still read, and before a property list of the same name.
public struct SavedCLUTFolder {
    public let path: String

    public init(path: String) { self.path = path }

    /// Whether a CLUT can be saved as `name` and listed by it: «/» parts
    /// folders, the Finder shows «:» as «/», and the menu leaves out the files
    /// whose name starts with a period, as the Finder does.
    public static func accepts(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains { "/:".contains($0) }
    }

    /// Whether a CLUT is saved as `name`, which saving another one replaces.
    public func holds(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: file(named: name)) || archive(named: name) != nil
    }

    /// Writes `clut` as `name`, over the one it replaces if there is one.
    public func save(_ clut: [String: Any], named name: String) throws {
        guard Self.accepts(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        let data = try PropertyListSerialization.data(fromPropertyList: clut, format: .xml, options: 0)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: file(named: name)), options: .atomic)
        // Left there, the archive would be read in place of what was saved.
        if let archive = archive(named: name) { try FileManager.default.removeItem(atPath: archive) }
    }

    /// Deletes the CLUT saved as `name`. The archive of an earlier version goes
    /// too: the menu lists the CLUT while either of the two files is there.
    public func delete(_ name: String) throws {
        for file in [file(named: name), archive(named: name)].compactMap({ $0 }) where FileManager.default.fileExists(atPath: file) {
            try FileManager.default.removeItem(atPath: file)
        }
    }

    private func file(named name: String) -> String {
        (path as NSString).appendingPathComponent(name + ".plist")
    }

    /// The archive an earlier version saved as `name`. A name with an
    /// extension has none: that file is no archive, but maybe another CLUT's.
    private func archive(named name: String) -> String? {
        let file = (path as NSString).appendingPathComponent(name)
        var isFolder: ObjCBool = false
        guard (name as NSString).pathExtension.isEmpty,
              FileManager.default.fileExists(atPath: file, isDirectory: &isFolder), !isFolder.boolValue else { return nil }
        return file
    }
}
