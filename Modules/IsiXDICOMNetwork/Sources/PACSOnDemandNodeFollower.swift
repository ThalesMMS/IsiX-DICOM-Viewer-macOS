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
import IsiXPreferences
import Synchronization

/// The DICOM nodes chosen for PACS On-Demand, kept in step with Locations.
///
/// A chosen node is saved as a copy of it, and a DIMSE node has no identifier:
/// it is found again by its name and address. So when the user edits its name,
/// address, port or AE title in Locations the copy takes the new value, or the
/// searches would lose the node without a word. Who edits the list tells each
/// change of it here (`nodesChanged`).
///
/// Only an edit is followed: one value of one node, the others as they were.
/// A list that was replaced, by an import or from its URL, may have another
/// node at that place, and a node that was removed is not another one.
public final class PACSOnDemandNodeFollower: Sendable {
    /// What designates a node.
    private static let fields = [DICOMNode.Key.description, DICOMNode.Key.address, DICOMNode.Key.port, DICOMNode.Key.aeTitle]

    private let preferences: any PreferenceStore
    /// The list as it was at the last change.
    private let nodes: Mutex<[PropertyListValue]>

    public init(preferences: any PreferenceStore) {
        self.preferences = preferences
        nodes = Mutex(preferences[NetworkPreferences.dicomNodes] ?? [])
    }

    /// Follows the changes from the list as it is now.
    public func restart() {
        let now = preferences[NetworkPreferences.dicomNodes] ?? []
        nodes.withLock { $0 = now }
    }

    /// The list of Locations was written. Answers whether a chosen node was
    /// saved again with what changed.
    @discardableResult
    public func nodesChanged() -> Bool {
        let now = preferences[NetworkPreferences.dicomNodes] ?? []
        let before = nodes.withLock { nodes in
            defer { nodes = now }
            return nodes
        }
        guard let chosen = preferences[NetworkPreferences.pacsOnDemandNodes] else { return false }
        let followed = Self.following(from: before, to: now, chosen: chosen)
        guard followed != chosen else { return false }
        preferences.set(followed, for: NetworkPreferences.pacsOnDemandNodes)
        return true
    }

    /// The `chosen` entries once the list `before` became `after`.
    static func following(from before: [PropertyListValue], to after: [PropertyListValue], chosen: [PropertyListValue]) -> [PropertyListValue] {
        guard before.count == after.count else { return chosen }
        let (former, current) = (before.map(designation), after.map(designation))
        let changed = former.indices.filter { former[$0] != current[$0] }
        guard changed.count == 1, let place = changed.first, case .dictionary(let node) = after[place] else { return chosen }
        let (old, new) = (former[place], current[place])
        // Another node of the list is the same: the choice still finds it.
        guard zip(old, new).count(where: { $0 != $1 }) == 1, !current.contains(old) else { return chosen }

        // The searches find a node by its name and address alone. An entry
        // whose port or AE title is an earlier one is of this node too, when no
        // other has that name and address.
        let isAlone = former.count { $0.prefix(2) == old.prefix(2) } == 1
        var followed: [PropertyListValue] = []
        for element in chosen {
            guard case .dictionary(var entry) = element, case .dictionary(var server)? = entry["server"],
                  case let saved = designation(.dictionary(server)), saved == old || (isAlone && saved.prefix(2) == old.prefix(2)) else {
                followed.append(element)
                continue
            }
            if saved == new { followed.append(element); continue }
            // What was edited is now a node that is chosen too: one entry is enough.
            if chosen.contains(where: { designation(serverOf: $0) == new }) { continue }
            for field in fields { server[field] = node[field] ?? .string("") }
            entry["server"] = .dictionary(server)
            entry["name"] = server[DICOMNode.Key.description]
            entry["AETitle"] = server[DICOMNode.Key.aeTitle]
            entry["AddressAndPort"] = .string(text(server[DICOMNode.Key.address]) + ":" + text(server[DICOMNode.Key.port]))
            followed.append(.dictionary(entry))
        }
        return followed
    }

    private static func designation(_ node: PropertyListValue) -> [String] {
        guard case .dictionary(let node) = node else { return [] }
        return fields.map { text(node[$0]) }
    }

    private static func designation(serverOf entry: PropertyListValue) -> [String]? {
        guard case .dictionary(let entry) = entry, let server = entry["server"] else { return nil }
        return designation(server)
    }

    /// A port may be saved as text or as a number.
    private static func text(_ value: PropertyListValue?) -> String {
        value.map { String(describing: $0.object as AnyObject) } ?? ""
    }
}

/// Whether to say that a PACS On-Demand search has none of the chosen nodes to
/// ask: once until the application quits, however many searches follow.
public struct PACSOnDemandMissingNodes: Sendable {
    /// How long nodes the local network announces may take to be found.
    static let grace: TimeInterval = 60

    private var hasSaid = false
    private var firstMissing: Date?

    public init() {}

    /// A search was made with `available` of the `chosen` nodes.
    /// `mayStillAppear` when nodes are also looked for on the network, where a
    /// chosen one may be found a little after the application opens.
    public mutating func says(chosen: Int, available: Int, mayStillAppear: Bool, now: Date = Date()) -> Bool {
        guard chosen > 0, available == 0, !hasSaid else { return false }
        let first = firstMissing ?? now
        firstMissing = first
        guard !mayStillAppear || now.timeIntervalSince(first) >= Self.grace else { return false }
        hasSaid = true
        return true
    }
}
