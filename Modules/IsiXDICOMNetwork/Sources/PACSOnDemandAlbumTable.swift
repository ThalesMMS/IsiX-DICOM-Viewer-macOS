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

/// The smart album table of the PACS On-Demand settings: the filters that were
/// saved, laid over the smart albums of the database that is open now.
///
/// A saved filter says the name of its album and nothing else: not the
/// database the album is in. The settings are one list for every local
/// database, and they are shown with one of them open. A filter whose album
/// that database does not have may be the filter of an album of another
/// database, or of this one at a moment its albums could not be read. So it is
/// not shown, and it is saved again as it was, in its place: showing the
/// settings forgets no filter. A filter is asked again when a database with an
/// album of its name is open.
public enum PACSOnDemandAlbumTable {
    /// A row of the table, by the position of its saved filter or of its album.
    public enum Row: Equatable, Sendable {
        /// A saved filter of an album the open database has.
        case saved(Int)
        /// An album of the open database no saved filter names: shown with the
        /// filter a new album starts with.
        case offered(album: Int)
    }

    /// What the settings show and what they keep aside.
    public struct Layout: Equatable, Sendable {
        /// The rows: the saved filters of the albums of the open database, in
        /// their order, then its albums no filter names, in theirs.
        public let rows: [Row]
        /// The positions of the saved filters of albums the open database does
        /// not have: not shown, and saved again as they are.
        public let kept: [Int]

        public init(rows: [Row], kept: [Int]) {
            self.rows = rows
            self.kept = kept
        }
    }

    /// The layout for the album names of the `saved` filters and the names of
    /// the smart `albums` of the open database; no album at all when they
    /// could not be read, which keeps every filter aside. Names are compared as
    /// they are stored, as the searches that read the filters compare them. A
    /// filter that names no album is left out: no album could ever match it.
    /// An album without a name is not offered, and albums of one name are
    /// offered once.
    public static func layout(saved: [String?], albums: [String?]) -> Layout {
        let listed = Set(albums.compactMap { $0.map(stored) })
        var named = Set<[UInt16]>()
        var rows: [Row] = []
        var kept: [Int] = []
        for (index, name) in saved.enumerated() {
            guard let name = name.map(stored) else { continue }
            named.insert(name)
            if listed.contains(name) {
                rows.append(.saved(index))
            } else {
                kept.append(index)
            }
        }
        for (index, name) in albums.enumerated() {
            guard let name = name.map(stored), named.insert(name).inserted else { continue }
            rows.append(.offered(album: index))
        }
        return Layout(rows: rows, kept: kept)
    }

    /// What is saved when the settings are left: the `shown` rows, with each
    /// filter kept aside back at the position it was read at. Shown and left
    /// with nothing changed, the saved filters are the ones that were read, in
    /// their order, followed by the albums that were offered.
    public static func saving<Entry>(shown: [Entry], kept: [(position: Int, entry: Entry)]) -> [Entry] {
        var entries = shown
        for (position, entry) in kept.sorted(by: { $0.position < $1.position }) {
            entries.insert(entry, at: min(max(position, 0), entries.count))
        }
        return entries
    }

    /// What was done to a smart album of a local database, by the name its
    /// filter is saved under.
    public enum AlbumChange: Equatable, Sendable {
        /// The smart album of that name was deleted.
        case deleted(String)
        /// The smart album named `from` is now named `to`.
        case renamed(from: String, to: String)

        /// The change the deletion of an album makes: none for an album that
        /// is not smart, which has no filter, or that has no name.
        public static func deletion(ofAlbumNamed name: String?, isSmart: Bool) -> AlbumChange? {
            guard isSmart, let name else { return nil }
            return .deleted(name)
        }

        /// The change the editing of an album makes, `former` being the name
        /// it had and `name` the one it has now: none for an album that was
        /// not smart, that had no name or that keeps its name. A smart album
        /// left without a name can no longer be found by its filter, which
        /// goes as if the album had been deleted.
        public static func renaming(ofAlbumNamed former: String?, isSmart: Bool, to name: String?) -> AlbumChange? {
            guard isSmart, let former else { return nil }
            guard let name else { return .deleted(former) }
            return PACSOnDemandAlbumTable.stored(former) == PACSOnDemandAlbumTable.stored(name) ? nil : .renamed(from: former, to: name)
        }
    }

    /// The saved filters once they have followed `change`, so that a filter
    /// lasts as long as its album and stays with it under a new name.
    ///
    /// A deleted album takes every filter of its name with it: an album
    /// created later under that name starts without one. A renamed album
    /// takes its filter along, at the same place, under the new name; a
    /// filter that was already saved under the new name names no album of
    /// that database, where two albums cannot share a name, and is replaced
    /// by the one that arrives. A renamed album that had no filter changes
    /// nothing: a filter saved under its new name is kept as it is.
    ///
    /// A filter says the name of its album and not its database, so the
    /// filter of an album of the same name in another database is the same
    /// entry and follows this change too.
    public static func following<Entry>(_ change: AlbumChange, entries: [Entry], name: (Entry) -> String?,
                                        renamed: (Entry, String) -> Entry) -> [Entry] {
        switch change {
        case .deleted(let album):
            let deleted = stored(album)
            return entries.filter { name($0).map(stored) != deleted }
        case .renamed(let from, let to):
            let former = stored(from)
            let new = stored(to)
            guard former != new, entries.contains(where: { name($0).map(stored) == former }) else { return entries }
            return entries.compactMap { entry in
                let current = name(entry).map(stored)
                if current == former { return renamed(entry, to) }
                return current == new ? nil : entry
            }
        }
    }

    /// A name as it is stored: two spellings of the same text are two names.
    private static func stored(_ name: String) -> [UInt16] {
        Array(name.utf16)
    }
}
