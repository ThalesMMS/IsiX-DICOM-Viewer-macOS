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

/// When the timer of a shared database's client downloads the server's index
/// again: once the server gives it another date than that of the index in use.
///
/// The date of an index is asked for before its download, so that a change made
/// during the transfer has a later one. It becomes that of the index in use only
/// when the index is opened: one that open viewers had dropped is downloaded
/// again. What this computer sends to the server does not touch it.
public struct SharedIndexDates: Sendable {
    /// Of so many updates in a row one downloads the index, whatever the date:
    /// a server of an earlier version gives the date of its last import, which
    /// comments, states, albums and deletions leave as it was.
    public static let updatesPerDownload = 5

    private var downloaded: (path: String, date: TimeInterval)?
    private var inUse: TimeInterval?
    private var updates = 0

    public init() {}

    /// The index the server gave `date` for is in the file at `path`.
    public mutating func downloaded(to path: String, dated date: TimeInterval) { downloaded = (path, date) }

    /// The index at `path` is the one in use now.
    public mutating func opened(_ path: String?) {
        inUse = downloaded.flatMap { $0.path == path ? $0.date : nil }
        updates = 0
    }

    /// Whether an update of the timer downloads the index, for which the server
    /// gives `date` now. `editsWait` is for edits that only a new index sends.
    public mutating func needsDownload(serverDate date: TimeInterval, editsWait: Bool) -> Bool {
        updates += 1
        return editsWait || date != inUse || updates >= Self.updatesPerDownload
    }

    /// The date a server gives its index: the later of its last import and the
    /// last save of the index at `path`, which has no write-ahead log beside it.
    public static func date(lastImport: TimeInterval, indexAt path: String?) -> TimeInterval {
        let saved = path.flatMap { try? FileManager.default.attributesOfItem(atPath: $0) }?[.modificationDate] as? Date
        return max(lastImport, saved?.timeIntervalSinceReferenceDate ?? lastImport)
    }
}
