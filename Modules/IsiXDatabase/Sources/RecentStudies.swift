//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The studies opened last, the latest first, for the Recent Studies menu:
/// each with the database it belongs to and the album it was opened from.
///
/// The list is one for every database, and the menu shows the studies of the
/// database the window shows. A study of another database stays in the list,
/// hidden, and is shown again with its database: switching database loses
/// none, and a study opened from a row another database lent to the list is
/// kept for when its own database is shown. Only a study its own database no
/// longer has leaves the list.
///
/// A study is named by the URI of its row and its database by its folder,
/// not by their objects: a database closed and opened again is another
/// object with another store, which finds the row of the URI again.
public struct RecentStudies: Equatable, Sendable {

    /// A study of the list.
    public struct Entry: Equatable, Sendable {
        /// The URI of the study's row in its database.
        public let study: String
        /// The folder of the database the study belongs to.
        public let database: String
        /// The album the study was opened from; nil when it was opened from none.
        public let album: String?

        public init(study: String, database: String, album: String?) {
            self.study = study
            self.database = database
            self.album = album
        }
    }

    /// The studies of every database, the latest first.
    public private(set) var entries: [Entry] = []

    public init() {}

    /// Puts the study first, once. `album` is the album it is opened from;
    /// opened again from none, the study keeps the album it had. Then the
    /// list loses its oldest studies while it holds more than `limit` (a
    /// limit lowered since the last study shortens it at once), the hidden
    /// ones of other databases counted with the others.
    public mutating func add(study: String, database: String, album: String?, limit: UInt) {
        let former = entries.first { $0.study == study && $0.database == database }
        entries.removeAll { $0.study == study && $0.database == database }
        entries.insert(Entry(study: study, database: database, album: album ?? former?.album), at: 0)
        while UInt(entries.count) > limit {
            entries.removeLast()
        }
    }

    /// The studies of the menu while `database` is shown, in the order of the
    /// list: what `study` finds for each entry of `database`. An entry for
    /// which it finds nothing leaves the list: its own database no longer has
    /// the study. The entries of the other databases are not asked about and
    /// stay. While no database is shown (nil) the menu has no study and the
    /// list loses none.
    public mutating func shown<Study>(in database: String?, study: (Entry) -> Study?) -> [Study] {
        guard let database else { return [] }
        var shown: [Study] = []
        var kept: [Entry] = []
        for entry in entries {
            if entry.database != database {
                kept.append(entry)
            } else if let found = study(entry) {
                kept.append(entry)
                shown.append(found)
            }
        }
        entries = kept
        return shown
    }

    /// The album the study of `database` was opened from; nil for a study
    /// opened from none or that the list does not hold.
    public func album(ofStudy study: String, in database: String?) -> String? {
        entries.first { $0.study == study && $0.database == database }?.album
    }
}
