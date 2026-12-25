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

/// What a preset, an instance of the automatic query or the saved list of the
/// Query window remembers of a node, to find it again among the nodes of
/// Locations: its address and AE title, which tell a DIMSE node, and what
/// stays when those change or are not enough, the identifier of a DICOMweb
/// node and the name of a DIMSE one.
///
/// Presets and instances always kept the address and the AE title, in two
/// lists (`DICOMNodes` and `DICOMNodesAETitle`), which are still written. Two
/// DICOMweb nodes of one server have both alike, and a DIMSE node loses them
/// when its server moves: the whole reference is kept beside them.
public struct QueryNodeReference: Hashable, Sendable {
    /// The key of the identifier in the entry of a DICOMweb node, as the
    /// window lists it among the DIMSE nodes.
    public static let identifierKey = "DICOMwebNode"

    /// "address:port", or the address of a DICOMweb node.
    public var address: String?
    public var aeTitle: String?
    /// The identifier of a DICOMweb node; nil for a DIMSE node, or not known.
    public var identifier: String?
    /// The name in Locations; nil when it was not kept.
    public var name: String?

    public init(address: String?, aeTitle: String?, identifier: String? = nil, name: String? = nil) {
        self.address = address
        self.aeTitle = aeTitle
        self.identifier = identifier.flatMap { $0.isEmpty ? nil : $0 }
        self.name = name.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The node whose entry is `server`, listed with this address and AE title.
    public init(address: String?, aeTitle: String?, server: DICOMNode?) {
        self.init(address: address, aeTitle: aeTitle, identifier: server?[Self.identifierKey]?.stringValue,
                  name: server?.nodeDescription)
    }

    /// Whether the reference is known to be of a DIMSE node: the name is only
    /// kept together with the identifier, which a DICOMweb node has.
    private var isDIMSE: Bool { identifier == nil && name != nil }

    // MARK: In the preferences

    private enum Key {
        static let address = "address"
        static let aeTitle = "aeTitle"
        static let identifier = "identifier"
        static let name = "name"
    }

    init?(propertyList object: Any) {
        guard let values = object as? [String: Any] else { return nil }
        self.init(address: values[Key.address] as? String, aeTitle: values[Key.aeTitle] as? String,
                  identifier: values[Key.identifier] as? String, name: values[Key.name] as? String)
    }

    var propertyList: [String: String] {
        var values: [String: String] = [:]
        values[Key.address] = address
        values[Key.aeTitle] = aeTitle
        values[Key.identifier] = identifier
        values[Key.name] = name
        return values
    }

    // MARK: Finding the nodes again

    /// For each node of `saved`, its row in `listed`, nil when it is not
    /// there; a row is given to one saved node only.
    ///
    /// - A node with an identifier is the one with that identifier, whatever
    ///   the rest became.
    /// - Any other is the one with its address and AE title; among several, the
    ///   one with its name too, else the last ones, in their order.
    /// - A DIMSE node whose address and AE title nobody has now is the one
    ///   with its name, when that says which: one node has it, and one saved
    ///   node looks for it.
    public static func rows(of saved: [QueryNodeReference], among listed: [QueryNodeReference]) -> [Int?] {
        var rows = [Int?](repeating: nil, count: saved.count)
        var taken = Set<Int>()
        func assign(_ index: Int, to row: Int?) {
            guard let row else { return }
            rows[index] = row
            taken.insert(row)
        }
        func free(_ matches: (QueryNodeReference) -> Bool) -> Int? {
            listed.indices.last { !taken.contains($0) && matches(listed[$0]) }
        }
        // From the last one, as the last row is taken first: two saved nodes
        // that are alike get two rows that are alike in the same order.
        for index in saved.indices.reversed() {
            guard let identifier = saved[index].identifier else { continue }
            assign(index, to: free { $0.identifier == identifier })
        }
        let others = saved.indices.reversed().filter { saved[$0].identifier == nil }
        func sameAddress(_ node: QueryNodeReference, _ candidate: QueryNodeReference) -> Bool {
            candidate.address == node.address && (node.aeTitle == nil || candidate.aeTitle == node.aeTitle)
                && !(node.isDIMSE && candidate.identifier != nil)
        }
        for index in others where saved[index].name != nil {
            assign(index, to: free { sameAddress(saved[index], $0) && $0.name == saved[index].name })
        }
        for index in others where rows[index] == nil {
            assign(index, to: free { sameAddress(saved[index], $0) })
        }
        let lost = others.filter { rows[$0] == nil && saved[$0].isDIMSE }
        for index in lost where lost.filter({ saved[$0].name == saved[index].name }).count == 1 {
            let named = listed.indices.filter { listed[$0].identifier == nil && listed[$0].name == saved[index].name }
            if named.count == 1, !taken.contains(named[0]) { assign(index, to: named[0]) }
        }
        return rows
    }
}

/// The nodes as the window listed them, and what they are after a change in
/// Locations.
public struct QueryNodeChange: Equatable, Sendable {
    public let former: [QueryNodeReference]
    /// The row of each among the nodes of now, nil for one no longer there.
    public let rows: [Int?]
    /// The same nodes as they are now.
    public let current: [QueryNodeReference?]

    public init(former: [QueryNodeReference], among listed: [QueryNodeReference]) {
        self.former = former
        rows = QueryNodeReference.rows(of: former, among: listed)
        current = rows.map { row in row.map { listed[$0] } }
    }
}

public extension AutoQueryInstance {
    /// This instance with its nodes as `change` left them, so that it goes on
    /// asking a node that got another address, port or AE title. A node that
    /// is no longer there stays as it was saved: its instance finds nobody to
    /// ask, rather than another node.
    func following(_ change: QueryNodeChange) -> AutoQueryInstance {
        var filters = QueryWindowFilters(propertyList: propertyList)
        let saved = filters.nodeReferences
        guard !saved.isEmpty else { return self }
        let rows = QueryNodeReference.rows(of: saved, among: change.former)
        let followed = zip(saved, rows).map { node, row in row.flatMap { change.current[$0] } ?? node }
        guard followed != saved else { return self }
        filters.nodeReferences = followed
        return adding(filters.nodesPropertyList)
    }
}
