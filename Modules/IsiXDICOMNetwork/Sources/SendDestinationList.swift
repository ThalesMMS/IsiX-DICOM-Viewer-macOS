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

/// The destinations the Send sheet lists and the one chosen among them.
///
/// The list changes under an open sheet: a computer of the network starts or
/// stops announcing itself, or the nodes are edited in the settings. The
/// choice is of a node, not of a place in the list: a new list finds the same
/// node wherever it is now, and one without it leaves nothing chosen, so that
/// images never go to the node that took its place.
public struct SendDestinationList {
    /// The key that names a DICOMweb node's entry, by its identifier.
    static let webNodeKey = "DICOMwebNode"

    /// The entries of the nodes, in the order the sheet lists them.
    public private(set) var destinations: [[String: Any]]
    /// The place of the node chosen; nil when it left the list.
    public private(set) var index: Int?

    /// Chooses the node at `index`, or the first when there is none there.
    public init(_ destinations: [[String: Any]], choosing index: Int) {
        self.destinations = destinations
        choose(index)
        if self.index == nil { choose(0) }
    }

    /// The entry of the node chosen, as last listed.
    public var chosen: [String: Any]? { index.map { destinations[$0] } }

    /// Chooses the node at `index`; none when the list has none there.
    public mutating func choose(_ index: Int) {
        self.index = destinations.indices.contains(index) ? index : nil
    }

    /// Takes the nodes as they are listed now, keeping the one chosen.
    public mutating func replace(with destinations: [[String: Any]]) {
        let node = chosen
        self.destinations = destinations
        index = node.flatMap { node in
            let same = destinations.indices.filter { Self.isSameNode(destinations[$0], node) }
            // Entries of one node differ by what is set for each: the very one
            // first, then the one with its name.
            return same.first { (destinations[$0] as NSObject).isEqual(node) }
                ?? same.first { Self.text(destinations[$0], "Description") == Self.text(node, "Description") } ?? same.first
        }
    }

    /// Whether two entries are of one node: a DICOMweb node by its identifier,
    /// a DIMSE node by its address, port and AE title.
    static func isSameNode(_ left: [String: Any], _ right: [String: Any]) -> Bool {
        if left[webNodeKey] != nil || right[webNodeKey] != nil {
            return text(left, webNodeKey) == text(right, webNodeKey)
        }
        return ["Address", "Port", "AETitle"].allSatisfy { text(left, $0) == text(right, $0) }
    }

    /// The value as text: a port is stored as a number or as a string.
    private static func text(_ entry: [String: Any], _ key: String) -> String? {
        entry[key].map { "\($0)" }
    }
}
