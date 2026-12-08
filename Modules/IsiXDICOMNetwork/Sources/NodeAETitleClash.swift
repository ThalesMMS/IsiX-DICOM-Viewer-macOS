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

/// What the row of a DIMSE node in Locations warns of its AE title. A warning
/// blocks nothing: it says why what a C-MOVE sends may not reach the computer
/// the user expects.
public struct NodeAETitleClash: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Another activated node has the same AE title. A C-MOVE this computer
    /// is asked for names its destination by AE title alone: of the nodes that
    /// share one, it goes to the one at the address of the peer that asked,
    /// or else to the first of them, and the other never receives.
    public static let sharedWithAnotherNode = NodeAETitleClash(rawValue: 1)
    /// The node has the AE title of this computer's listener: the other
    /// computers cannot tell the two apart by their titles.
    public static let listenerAETitle = NodeAETitleClash(rawValue: 2)

    /// The keys of an entry that the warnings read.
    private static let readKeys = [DICOMNode.Key.aeTitle, DICOMNode.Key.activated, DICOMNode.Key.retrieveMode]

    /// What each of `nodes` warns of, in their order. Only the nodes a C-MOVE
    /// can go to are compared, the activated DIMSE nodes; any other, and nil,
    /// warns of nothing. AE titles are compared without their leading and
    /// trailing spaces, which are not significant in one. An empty
    /// `listenerAETitle` is the title of no node.
    public static func clashes(of nodes: [DICOMNode?], listenerAETitle: String?) -> [NodeAETitleClash] {
        let titles = nodes.map { node -> String? in
            guard let node, node.isListed(sendOnly: false, queryRetrieveOnly: false) else { return nil }
            return ListenerAETitleRules.trimmed(node.aeTitle)
        }
        var counts: [String: Int] = [:]
        for case let title? in titles { counts[title, default: 0] += 1 }
        let listener = ListenerAETitleRules.trimmed(listenerAETitle)
        return titles.map { title in
            guard let title else { return [] }
            var clash: NodeAETitleClash = []
            if counts[title, default: 0] > 1 { clash.insert(.sharedWithAnotherNode) }
            if !listener.isEmpty, title == listener { clash.insert(.listenerAETitle) }
            return clash
        }
    }

    /// The same for the rows of a table, the entries of the nodes as their
    /// preference stores them; an element that is not a dictionary warns of
    /// nothing. Only the keys the warnings read are taken from an entry.
    public static func clashes(ofEntries entries: [Any], listenerAETitle: String?) -> [NodeAETitleClash] {
        let nodes = entries.map { element -> DICOMNode? in
            guard let entry = element as? [String: Any] else { return nil }
            var node = DICOMNode()
            for key in readKeys {
                if let value = entry[key] { node[key] = PropertyListValue(value) }
            }
            return node
        }
        return clashes(of: nodes, listenerAETitle: listenerAETitle)
    }

    /// The sentences of the warnings, one for each, as the keys of the catalogs.
    public var textKeys: [String] {
        [Self.sharedWithAnotherNode, Self.listenerAETitle].filter(contains).map(Self.textKey(of:))
    }

    /// What the row says: `localized` gives the sentence of a key in the
    /// user's language; each warning on a line of its own. Empty for none.
    public func text(localized: (String) -> String) -> String {
        textKeys.map(localized).joined(separator: "\n")
    }

    /// The sentence of one warning, as the key of the catalogs.
    private static func textKey(of warning: NodeAETitleClash) -> String {
        if warning == .listenerAETitle {
            return "This node has the AE title of this computer's listener. Other computers cannot tell the two apart, and images sent to this title may reach the wrong one."
        }
        return "Another activated node has the same AE title. When a C-MOVE asks this computer to send to it, only one of them receives: the one at the address of the computer that asked, or else the first in the list."
    }
}
