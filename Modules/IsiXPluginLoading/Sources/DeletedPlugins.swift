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

/// The plugins that were deleted after this session loaded them. Their code
/// stays in memory until the application quits, so a copy installed again
/// cannot load beside it: it waits for the next launch, and is no duplicate,
/// as it is the only one in the plugins folders.
public struct DeletedPlugins: Sendable {
    private struct Entry: Sendable {
        let nameKey: String
        let identifier: String?
    }
    private var entries: [Entry] = []

    public init() {}

    /// Notes the deletion of the bundle that was at `path` and declared `identifier`.
    public mutating func add(path: String, identifier: String?) {
        entries.append(Entry(nameKey: SameNamePlugins.nameKey(path), identifier: identifier))
    }

    /// Whether the bundle at `path` is one of them installed again, by its name
    /// or by its identifier, which another file name keeps. The answer is given
    /// once: another bundle of that name is then a second copy.
    public mutating func takeReinstallation(path: String, identifier: String?) -> Bool {
        let nameKey = SameNamePlugins.nameKey(path)
        let others = entries.filter { $0.nameKey != nameKey && ($0.identifier == nil || $0.identifier != identifier) }
        defer { entries = others }
        return others.count != entries.count
    }

    /// The identifier the bundle at `url` declares, read as a file: the bundle is not opened.
    public static func identifier(ofBundleAt url: URL) -> String? {
        for name in ["Contents/Info.plist", "Info.plist"] {
            guard let data = try? Data(contentsOf: url.appendingPathComponent(name)),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
            return info["CFBundleIdentifier"] as? String
        }
        return nil
    }
}
