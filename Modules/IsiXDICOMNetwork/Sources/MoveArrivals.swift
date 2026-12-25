//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Synchronization

/// The database each retrieve by C-MOVE under way goes to, by the node it asks.
///
/// What a C-MOVE asks for comes to the listener on associations the node opens:
/// one for each request, when a retrieve makes several, and some time after the
/// retrieve began. Another database may have been opened meanwhile, and the
/// association says of the retrieve only the AE title of the node.
public final class MoveArrivals: Sendable {
    private struct Move {
        let node: String
        let database: String
    }

    private struct State {
        var next = 0
        var underWay: [Int: Move] = [:]
    }

    private let state = Mutex(State())

    public init() {}

    /// Notes a retrieve of the node with this AE title into `database`, the
    /// path of its folder. Returns what ends it.
    public func begin(node aeTitle: String, database: String) -> Int {
        state.withLock { state in
            state.next += 1
            state.underWay[state.next] = Move(node: Self.trimmed(aeTitle), database: database)
            return state.next
        }
    }

    public func end(_ move: Int) {
        state.withLock { _ = $0.underWay.removeValue(forKey: move) }
    }

    /// The database for an association this AE title calls the listener with;
    /// nil when no retrieve of that node is under way, or when they go to
    /// different databases, which the association does not tell apart.
    public func database(forAssociationFrom aeTitle: String) -> String? {
        let node = Self.trimmed(aeTitle)
        guard !node.isEmpty else { return nil }
        let databases = state.withLock { state in Set(state.underWay.values.filter { $0.node == node }.map(\.database)) }
        return databases.count == 1 ? databases.first : nil
    }

    /// The spaces around an AE title are padding.
    private static func trimmed(_ aeTitle: String) -> String {
        guard let first = aeTitle.firstIndex(where: { $0 != " " }), let last = aeTitle.lastIndex(where: { $0 != " " }) else { return "" }
        return String(aeTitle[first...last])
    }
}
