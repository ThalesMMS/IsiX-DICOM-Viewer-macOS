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

/// What each node last answered to a query that is repeated: that of an
/// instance of the automatic query, or the refresh of the Query window.
///
/// A node that is silent in one cycle, off or too slow, says nothing of its
/// studies: the list keeps what it answered last, with when that was. One that
/// answers with no study has none, and one that is not asked any more leaves.
/// The answers only stand for the question they answered: when the filters
/// change, what a silent node answered to the former ones is dropped.
public struct QueryNodeAnswers<Study> {
    /// What came of asking one node in one cycle.
    public struct Reply {
        public var node: QueryNodeReference
        public var studies: [Study]
        /// False when the query failed, was given up or was not made;
        /// `studies` are then what had come before that.
        public var answered: Bool
        /// The most studies taken of the node, when it had more: `studies` is
        /// then not all it found.
        public var cutAt: Int?

        public init(node: QueryNodeReference, studies: [Study], answered: Bool, cutAt: Int? = nil) {
            self.node = node
            self.studies = studies
            self.answered = answered
            self.cutAt = cutAt
        }
    }

    /// A node of which the list does not have all the studies it found.
    public struct Cut: Equatable, Sendable {
        public var name: String
        /// The most studies taken of it.
        public var limit: Int
    }

    /// A node that did not answer in the last cycle.
    public struct Silent: Equatable, Sendable {
        public var name: String
        /// When it gave the studies the list still has; nil when it has none.
        public var lastAnswer: Date?
    }

    private struct Kept {
        var node: QueryNodeReference
        var studies: [Study]
        var date: Date
        var cutAt: Int?
    }

    private var question: QueryWindowFilters?
    private var kept: [Kept] = []
    /// The nodes that did not answer in the last cycle, in the order asked.
    public private(set) var silent: [Silent] = []
    /// The nodes that had more studies than the list has of them, in the order
    /// asked.
    public private(set) var cut: [Cut] = []

    public init() {}

    /// Takes the replies of one cycle, asked with `filters` and ended at
    /// `date`: the lists of studies to show, to be merged in this order.
    public mutating func take(_ replies: [Reply], to filters: QueryWindowFilters, at date: Date) -> [[Study]] {
        let former = question == filters.question ? kept : []
        question = filters.question
        kept = []
        silent = []
        cut = []
        var lists: [[Study]] = []
        for reply in replies {
            let name = reply.node.name ?? reply.node.aeTitle ?? reply.node.address ?? ""
            lists.append(reply.studies)
            if reply.answered {
                kept.append(Kept(node: reply.node, studies: reply.studies, date: date, cutAt: reply.cutAt))
                if let limit = reply.cutAt { cut.append(Cut(name: name, limit: limit)) }
                continue
            }
            let last = former.first { $0.node == reply.node }
            if let last {
                lists.append(last.studies)
                kept.append(last)
            }
            silent.append(Silent(name: name, lastAnswer: last?.date))
            if let limit = reply.cutAt ?? last?.cutAt { cut.append(Cut(name: name, limit: limit)) }
        }
        return lists
    }
}

extension QueryWindowFilters {
    /// The filters without what does not change the answers of a node: which
    /// nodes are asked, how often, and what is retrieved.
    var question: QueryWindowFilters {
        var filters = self
        filters.nodes = nil
        filters.nodeAETitles = nil
        filters.savedReferences = nil
        filters.refreshSetting = nil
        filters.retrieveSettings = [:]
        return filters
    }
}
