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

/// The node table of the PACS On-Demand settings: the choice that was saved,
/// laid over the nodes Locations lists now.
///
/// The list of Locations changes without the user touching this choice: a node
/// is turned off there for a while, a node found on the network is away, a
/// node is renamed. Showing the settings must not forget a node chosen before
/// because it is not listed at that moment, so an entry whose node is not
/// listed stays in the table, ticked, as it was saved, and is saved again as
/// it was. The node is asked again when it is back, and unticking the row is
/// what removes it.
public enum PACSOnDemandNodeTable {
    /// A row of the table, by the position of its saved entry and of its node.
    public enum Row: Equatable, Sendable {
        /// A saved entry and the listed node it designates: shown as the node is now.
        case listed(saved: Int, server: Int)
        /// A saved entry whose node is not listed now: shown and saved as it was.
        case unlisted(saved: Int)
        /// A listed node no saved entry designates: offered, not chosen.
        case offered(server: Int)
    }

    /// The rows for the `saved` entries and the listed `servers`: the saved
    /// entries in their order, then the nodes none of them designates, in the
    /// order of the list. A node answers one entry, the first that designates
    /// it. An entry that names no node at all is left out: nothing could ever
    /// match it, and it would be a blank row for good.
    public static func rows(saved: [[String: Any]], servers: [[String: Any]],
                            matches: (_ saved: [String: Any], _ server: [String: Any]) -> Bool) -> [Row] {
        var rows: [Row] = []
        var free = Array(servers.indices)
        for (index, entry) in saved.enumerated() {
            if let position = free.firstIndex(where: { matches(entry, servers[$0]) }) {
                rows.append(.listed(saved: index, server: free.remove(at: position)))
            } else if namesNode(entry) {
                rows.append(.unlisted(saved: index))
            }
        }
        return rows + free.map { .offered(server: $0) }
    }

    /// Where a row that shows an unlisted node keeps the entry it was saved as.
    private static let savedEntryKey = "unlistedEntry"

    /// The row of a saved entry whose node is not listed: the entry, with the
    /// name `naming` gives the node's, which says that it is missing.
    public static func unlistedRow(_ entry: [String: Any], naming: (String) -> String) -> [String: Any] {
        var row = entry
        let name = entry["name"] as? String ?? (entry["server"] as? [String: Any])?["Description"] as? String ?? ""
        row["name"] = naming(name)
        row[savedEntryKey] = entry
        return row
    }

    /// What is saved for a chosen row: the row, or for an unlisted node the
    /// entry it was saved as.
    public static func saving(_ row: [String: Any]) -> [String: Any] {
        guard var entry = row[savedEntryKey] as? [String: Any] else { return row }
        entry["activated"] = row["activated"]
        return entry
    }

    /// Whether a saved entry says which node it is: it holds the node it was
    /// saved with, or the AE title, name and address a node is recognised by.
    public static func namesNode(_ entry: [String: Any]) -> Bool {
        if let server = entry["server"] as? [String: Any], !server.isEmpty { return true }
        return entry["AETitle"] is String && entry["name"] is String && entry["AddressAndPort"] is String
    }
}
