//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Darwin
import Foundation

/// The tag editor can accept some fields or files before reporting failure.
/// Give it private copies and keep the originals until the index is saved.
public enum StudyIdentityTransaction {
    private struct File {
        let original: String
        let copy: String
        let before: stat

        func publish(_ volume: VolumeRename) -> VolumeRename.Exchange {
            var current = stat()
            guard lstat(original, &current) == 0, current.st_dev == before.st_dev,
                  current.st_ino == before.st_ino, current.st_size == before.st_size,
                  current.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
                  current.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else { return .unchanged(EBUSY) }
            return volume.exchange(copy, with: original)
        }
    }

    /// One group per study, in selection order. No groups for a database-only
    /// operation. The caller rolls back its index changes on a failed commit.
    public static func run(groups: [[String]], rename volume: VolumeRename = .system, edit: (Int, [String]) -> Bool, commit: () -> Bool) -> Bool {
        let manager = FileManager.default
        var directories: [URL: URL] = [:]
        var files: [File] = []
        var paths = Set<String>()
        var published = 0
        var keep = Set<URL>()
        defer {
            // A swap can fail, for example if the volume has disappeared.
            // Never delete a directory still holding the only original.
            for file in files.prefix(published).reversed() {
                let undone = volume.exchange(file.copy, with: file.original)
                if undone != .exchanged {
                    keep.insert(URL(fileURLWithPath: file.copy).deletingLastPathComponent())
                    NSLog("Study identity rollback failed (%@). Original retained at %@", String(describing: undone), file.copy)
                }
            }
            for directory in directories.values where !keep.contains(directory) {
                try? manager.removeItem(at: directory)
            }
        }

        do {
            for (index, group) in groups.enumerated() {
                guard !group.isEmpty else { return false }
                var copies: [String] = []
                for path in group {
                    var before = stat()
                    guard paths.insert(path).inserted, lstat(path, &before) == 0,
                          before.st_mode & S_IFMT == S_IFREG else { return false }
                    let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
                    let directory: URL
                    if let existing = directories[parent] {
                        directory = existing
                    } else {
                        directory = parent.appendingPathComponent(".isix-identity-" + UUID().uuidString, isDirectory: true)
                        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
                        directories[parent] = directory
                    }
                    let copy = directory.appendingPathComponent("\(files.count).dcm").path
                    try manager.copyItem(atPath: path, toPath: copy)
                    files.append(File(original: path, copy: copy, before: before))
                    copies.append(copy)
                }
                guard edit(index, copies) else { return false }
            }
        } catch {
            return false
        }

        for file in files {
            let outcome = file.publish(volume)
            if case .displaced(let original, _) = outcome {
                keep.insert(URL(fileURLWithPath: original).deletingLastPathComponent())
                NSLog("Study identity publication failed. Original retained at %@", original)
            }
            guard outcome == .exchanged else { return false }
            published += 1
        }
        guard commit() else { return false }
        published = 0
        return true
    }
}
