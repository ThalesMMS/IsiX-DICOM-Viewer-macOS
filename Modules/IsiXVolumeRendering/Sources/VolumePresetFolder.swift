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

/// The folder where the 3D presets are saved, a property list each. A preset
/// is its name and its group, both kept inside its file: the name of the file
/// tells nothing and only has to be free. Earlier versions named the file
/// after the preset alone, and those files are read and replaced where they are.
public struct VolumePresetFolder {
    public let path: String

    public init(path: String) { self.path = path }

    /// The file of the preset called `name` in `group`, nil when there is none.
    public func file(named name: String, group: String) -> String? {
        for file in (FileManager.default.subpaths(atPath: path) ?? []).sorted() {
            let filePath = (path as NSString).appendingPathComponent(file)
            guard let data = FileManager.default.contents(atPath: filePath),
                  let preset = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
            if preset["name"] as? String == name, preset["groupName"] as? String == group { return filePath }
        }
        return nil
    }

    /// A file for a new preset called `name`: its name, without the characters
    /// that part folders, and a number when that file is of another preset.
    public func freeFile(named name: String) -> String {
        let base = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var file = base, number = 2
        while true {
            let filePath = (path as NSString).appendingPathComponent(file + ".plist")
            if !FileManager.default.fileExists(atPath: filePath) { return filePath }
            file = "\(base) \(number)"
            number += 1
        }
    }

    /// Writes `settings` as the preset called `name` in `group`, over the one
    /// it replaces if there is one, and never over another.
    public func save(_ settings: [String: Any], named name: String, group: String) throws {
        var preset = settings
        preset["name"] = name
        preset["groupName"] = group
        let data = try PropertyListSerialization.data(fromPropertyList: preset, format: .xml, options: 0)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: file(named: name, group: group) ?? freeFile(named: name)), options: .atomic)
    }
}
