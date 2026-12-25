//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation

/// Whether the index of a database takes what is written in it.
///
/// Core Data opens an index it cannot write without an error, and each save
/// fails afterwards. Its store says so for a file without the permission, not
/// for a folder without it: SQLite makes its journal there, and no save goes
/// without one.
public enum IndexWriteAccess: Equatable, Sendable {
    case writable
    case fileRefusesWrites
    case folderRefusesWrites

    /// Of the index at `path`, open in `store`; an index that did not open has
    /// no store, and that is another trouble.
    public init(ofIndexAt path: String, store: NSPersistentStore?) {
        guard let store else {
            self = .writable
            return
        }
        // The journal goes beside the file itself, wherever a link to it is.
        let folder = ((path as NSString).resolvingSymlinksInPath as NSString).deletingLastPathComponent
        if !Self.takesNewFiles(folder) {
            self = .folderRefusesWrites
        } else {
            self = store.isReadOnly ? .fileRefusesWrites : .writable
        }
    }

    /// Asked of the permissions first. A network volume may answer no for a
    /// folder that does take files, so a no is only believed once a file could
    /// not be made there.
    static func takesNewFiles(_ folder: String) -> Bool {
        if FileManager.default.isWritableFile(atPath: folder) { return true }
        let probe = (folder as NSString).appendingPathComponent(".write-" + UUID().uuidString)
        let file = open(probe, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard file >= 0 else { return false }
        close(file)
        unlink(probe)
        return true
    }
}

/// The indexes whose saves are failing, so that a run of failures is said once:
/// it begins with a save that fails and ends with the first one that writes
/// something. A save with nothing to write succeeds on a full disk too, and
/// says nothing.
public struct SaveFailureRuns: Sendable {
    private var failing: Set<String> = []

    public init() {}

    /// Notes how a save of the index at `path` ended; answers whether this one
    /// begins a run.
    public mutating func beginsRun(at path: String, saved: Bool, hadChanges: Bool) -> Bool {
        if !saved { return failing.insert(path).inserted }
        if hadChanges { failing.remove(path) }
        return false
    }
}
