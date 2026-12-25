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

/// A node listed in the sources of the Query window.
public struct QueryWindowSource: Equatable, Sendable {
    /// "address:port", as presets name the node.
    public var addressAndPort: String?
    public var aeTitle: String?
    /// Whether its box is checked.
    public var activated: Bool
    /// The node's entry, as Locations keeps it; nil when the window has none
    /// for the row.
    public var server: DICOMNode?

    public init(addressAndPort: String?, aeTitle: String?, activated: Bool, server: DICOMNode?) {
        self.addressAndPort = addressAndPort
        self.aeTitle = aeTitle
        self.activated = activated
        self.server = server
    }

    /// The node, as a preset remembers it.
    public var reference: QueryNodeReference {
        QueryNodeReference(address: addressAndPort, aeTitle: aeTitle, server: server)
    }
}

/// What work off the main thread reads of the Query window, copied on the main
/// thread: when the window changes it, before a query or a retrieve starts,
/// and every second by the countdown of the automatic refresh. The window's
/// own state stays on the main actor; a query thread, a retrieve thread or a
/// sort run by one reads this copy instead.
public struct QueryWindowState: Equatable, Sendable {
    /// A sort descriptor of the results list, by its parts.
    public struct SortKey: Equatable, Sendable {
        public var key: String?
        public var ascending: Bool
        /// The name of the comparison selector; nil for `compare:`.
        public var selector: String?

        public init(key: String?, ascending: Bool, selector: String?) {
            self.key = key
            self.ascending = ascending
            self.selector = selector
        }
    }

    /// The order of the results list.
    public var sortKeys: [SortKey] = []
    /// Whether the window is on screen.
    public var visible = false
    /// The node the "retrieve to" menu shows, nil for this computer: the node
    /// itself, as its place in the menu moves with the nodes of Locations.
    public var sendToNode: DICOMNode?
    /// The row selected in the sources, -1 for none.
    public var selectedSourceRow = -1
    /// The two date pickers, which every query of the window reads.
    public var fromDate = Date()
    public var toDate = Date()
    /// The sources, in the order of the table.
    public var sources: [QueryWindowSource] = []

    public init() {}

    /// The row of each node a preset names, in its order, nil for a node no
    /// source lists (`QueryNodeReference.rows(of:among:)`).
    public func rows(for nodes: [QueryNodeReference]) -> [Int?] {
        QueryNodeReference.rows(of: nodes, among: sources.map(\.reference))
    }

    /// The entry of each node a preset names, in its order. A node no source
    /// lists is left out.
    public func servers(for nodes: [QueryNodeReference]) -> [DICOMNode] {
        rows(for: nodes).compactMap { $0.flatMap { sources[$0].server } }
    }

    /// The sources a query of one patient asks, by their row: the checked
    /// ones, or the selected row when none is checked.
    public func sourcesForPatientQuery() -> [QueryWindowSource] {
        let anyChecked = sources.contains { $0.activated }
        return sources.enumerated().filter { $0.element.activated || (!anyChecked && $0.offset == selectedSourceRow) }
            .map(\.element)
    }

    /// The nodes a preset saves: the checked ones, or the selected row when
    /// none is checked.
    ///
    /// Not so for an instance of the automatic query, which saves itself before
    /// every run (`selectedCounts` false): the table always has a row
    /// selected, and the instance would go over to a node nobody chose when
    /// its own leaves the list.
    public func chosenNodes(selectedCounts: Bool) -> [QueryNodeReference] {
        (selectedCounts ? sourcesForPatientQuery() : sources.filter(\.activated)).map(\.reference)
    }
}

/// One query of the Query window, as the thread that runs it receives it: the
/// filters, the keyword of the custom field's attribute, and the sources as
/// they were when it started. Made on the main thread.
public struct QueryWindowRun: Equatable, Sendable {
    public var filters: QueryWindowFilters
    public var customFieldKeyword: String?
    public var sources: QueryWindowState
    /// The sources to ask when the query is the window's own: those checked in
    /// it, which need not be found again by what the filters say of them. Nil
    /// for a query of a preset or of an instance.
    public var checkedSources: [QueryWindowSource]?

    public init(filters: QueryWindowFilters, customFieldKeyword: String?, sources: QueryWindowState) {
        self.filters = filters
        self.customFieldKeyword = customFieldKeyword
        self.sources = sources
    }

    /// The sources to ask, each with an entry, in the order the filters name them.
    public var asked: [QueryWindowSource] {
        let listed = sources.sources
        return (checkedSources ?? sources.rows(for: filters.nodeReferences).compactMap { row in row.map { listed[$0] } })
            .filter { $0.server != nil }
    }

    /// The entries of the nodes to ask, in the same order.
    public var servers: [DICOMNode] { asked.compactMap(\.server) }
}
