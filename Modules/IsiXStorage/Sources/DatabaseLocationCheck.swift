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

/// Whether a folder can keep a database, asked before it is stored as the
/// database location: a location that takes no files is refused while the
/// user is choosing, instead of at every launch after it.
public enum DatabaseLocationCheck {
    public enum Refusal: Equatable, Sendable {
        /// A file is at this path, where a folder is needed.
        case occupied(String)
        /// This folder takes no new files; the reason is the system's own.
        case notWritable(String, reason: String)
    }

    /// Why no database can be kept in `directory`, its own folder, which may
    /// not be there yet; nil when one can. A folder is made with a file in it,
    /// and both are removed: permissions alone do not say that a volume is
    /// mounted read-only or that a server refuses. In a `directory` that is
    /// not there, this is done in the nearest folder above it: `directory`
    /// itself is not made.
    public static func refusal(ofDatabaseIn directory: String, fileManager: FileManager = .default) -> Refusal? {
        var place = (directory as NSString).resolvingSymlinksAndAliases() ?? directory
        var isDirectory: ObjCBool = false
        while !fileManager.fileExists(atPath: place, isDirectory: &isDirectory) {
            let parent = (place as NSString).deletingLastPathComponent
            guard !parent.isEmpty, parent != place else { return .notWritable(directory, reason: CocoaError(.fileNoSuchFile).localizedDescription) }
            place = parent
        }
        guard isDirectory.boolValue else { return .occupied(place) }

        let trial = URL(fileURLWithPath: place).appendingPathComponent(".isix-\(UUID().uuidString)")
        do {
            // Also after a failure halfway: the folder made and its file refused.
            defer { try? fileManager.removeItem(at: trial) }
            try fileManager.createDirectory(at: trial, withIntermediateDirectories: false)
            try Data([0]).write(to: trial.appendingPathComponent("file"))
            try fileManager.removeItem(at: trial)
        } catch {
            // The description names the trial folder, which means nothing to the user.
            let failure = error as NSError
            return .notWritable(place, reason: failure.localizedFailureReason ?? failure.localizedDescription)
        }
        return nil
    }
}
