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

/// Scratch directories named for their owning process. Reused process IDs
/// postpone recovery until a later launch. An unknown owner is never stale.
public enum ExportWorkspace: String, CaseIterable {
    case media = "isix-media-"
    case cleartext = "isix-cleartext-"
    case figures = "horos-report-images-"
    case template = "horos-report-template-"

    private var prefix: String { rawValue + "isix-p" }

    public func location(in parent: URL = FileManager.default.temporaryDirectory) -> URL {
        parent.appendingPathComponent(prefix + String(getpid()) + "-" + UUID().uuidString, isDirectory: true)
    }

    /// The folder, inside the workspace of a burn, that is put on the medium. A
    /// disc, a disc image and a protected ZIP take their name from it, so it has
    /// the one typed for the disc, or "UNTITLED", without what a file name
    /// cannot have or would lead out of the workspace.
    public static func mediaRoot(named name: String?, in workspace: URL) -> URL {
        var root = (name ?? "").components(separatedBy: .controlCharacters).joined()
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        // "." and ".." are the workspace and its parent, and a leading dot hides a volume.
        root = String(root.drop { $0 == "." })
        // File systems keep 255 bytes of a decomposed name; the ZIP adds its extension.
        while root.decomposedStringWithCanonicalMapping.utf8.count > 200 { root.removeLast() }
        return workspace.appendingPathComponent(root.isEmpty ? "UNTITLED" : root, isDirectory: true)
    }

    public static func recover(in parent: URL = FileManager.default.temporaryDirectory) {
        let files = FileManager.default
        guard let entries = try? files.contentsOfDirectory(atPath: parent.path) else { return }
        for name in entries {
            guard let kind = allCases.first(where: { name.hasPrefix($0.prefix) }) else { continue }
            let fields = name.dropFirst(kind.prefix.count).split(separator: "-", maxSplits: 1)
            guard fields.count == 2, let pid = pid_t(fields[0]), pid > 0,
                  kill(pid, 0) != 0, errno == ESRCH else { continue }
            let entry = parent.appendingPathComponent(name)
            guard let attributes = try? files.attributesOfItem(atPath: entry.path),
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
                  let type = attributes[.type] as? FileAttributeType else { continue }
            let suffix = String(fields[1])
            if kind == .media, type == .typeRegular, suffix.hasSuffix(".zip"),
               UUID(uuidString: String(suffix.dropLast(4))) != nil {
                try? files.removeItem(at: entry)
                continue
            }
            guard type == .typeDirectory,
                  (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { continue }
            switch kind {
            case .template:
                guard suffix.count == 6, suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { continue }
                try? files.removeItem(at: entry)
            case .media, .cleartext, .figures:
                let id = kind == .media && suffix.hasSuffix("-anonymous")
                    ? String(suffix.dropLast("-anonymous".count)) : suffix
                guard UUID(uuidString: id) != nil else { continue }
                try? files.removeItem(at: entry)
            }
        }
    }
}
