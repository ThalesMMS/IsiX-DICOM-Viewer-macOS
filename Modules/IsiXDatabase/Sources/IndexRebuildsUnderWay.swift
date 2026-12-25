//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Synchronization

/// The rebuilds of a database index under way, as quitting and the automatic
/// cleanup need to know them.
///
/// A rebuild runs on a thread that neither the thread manager nor the gate of
/// the incoming imports lists, and it cannot be cancelled: the exit of the
/// process stopped it where it was, with DCMTK destroyed under the files it
/// read, and a complete rebuild left a new index half filled, with the former
/// one only in the backups. Quitting waits while one is under way.
///
/// The index a complete rebuild fills has no album and no lock until it ends,
/// and those are what keeps a study from the rules of the cleanup, which delete
/// its files: they delete nothing of an index that is being rebuilt.
public final class IndexRebuildsUnderWay: Sendable {
    public static let shared = IndexRebuildsUnderWay()

    /// How many rebuilds of each index, by its path.
    private let indexes = Mutex<[String: Int]>([:])

    public init() {}

    /// A rebuild of the index at `path` begins; it calls `end(_:)` once it has
    /// ended, however it ended.
    public func begin(_ path: String) {
        indexes.withLock { $0[path, default: 0] += 1 }
    }

    public func end(_ path: String) {
        indexes.withLock { $0[path] = $0[path].flatMap { $0 > 1 ? $0 - 1 : nil } }
    }

    public var isEmpty: Bool {
        indexes.withLock { $0.isEmpty }
    }

    /// Whether the index at `path` is being rebuilt.
    public func contains(_ path: String) -> Bool {
        indexes.withLock { $0[path] != nil }
    }
}
