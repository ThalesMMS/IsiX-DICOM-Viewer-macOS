//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import Synchronization

/// The changes a client makes in a shared database, on their way to the
/// computer that shares it: one at a time, in the order they were made, off the
/// thread that made them, which is the main one.
///
/// A server that does not answer keeps each request for its whole time limit.
/// What was changed before it failed is not sent to it any more: hundreds of
/// images are marked at once, and each would wait as long.
public final class SharedEditQueue: Sendable {
    public enum Outcome: Sendable, Equatable {
        case taken
        /// The server does not have the change. `isFirst` is of the first the
        /// person is to know of since the server last took one.
        case failed(isFirst: Bool)
    }

    private struct State {
        /// How many changes were made.
        var made = 0
        /// The last change made before the server last failed.
        var failed = 0
        /// Whether the person knows that the server fails.
        var told = false
    }

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "org.horosproject.shared-database-changes", qos: .userInitiated)

    private static let underWay = DispatchGroup()
    private static let quits = Mutex(false)

    public init() {}

    /// Sends a change in its turn with `send`, which says whether the server
    /// took it, and then calls `ended`, both off the main thread. `tells` is
    /// whether the person is to know of its failure.
    public func add(tells: Bool = true, _ send: @escaping @Sendable () -> Bool, ended: @escaping @Sendable (Outcome) -> Void) {
        let number = state.withLock { state in
            state.made += 1
            return state.made
        }
        let work = { @Sendable [self] in
            let isAsked = state.withLock { number > $0.failed }
            let taken = isAsked && send()
            ended(state.withLock { state in
                if taken {
                    state.told = false
                    return .taken
                }
                if isAsked { state.failed = state.made }
                defer { if tells { state.told = true } }
                return .failed(isFirst: tells && !state.told)
            })
        }
        if Self.quits.withLock({ $0 }) {
            // Nothing runs after the caller: a note is saved as its window closes.
            Self.finish()
            work()
        } else {
            queue.async(group: Self.underWay) { autoreleasepool(invoking: work) }
        }
    }

    /// Returns once the changes made before have ended. Not for the main thread.
    public func wait() {
        queue.sync {}
    }

    /// The application quits: what is on its way has ten seconds to end, and
    /// what is changed from now on is sent before `add` returns.
    public static func finish() {
        quits.withLock { $0 = true }
        _ = underWay.wait(timeout: .now() + 10)
    }
}

/// What the server holds of the values being changed here, so that a change it
/// does not take is undone here to that, and not under a later change.
public final class SharedEditJournal: Sendable {
    private struct Entry: Sendable {
        var server: SharedRowEdit.Value
        var last = 0
    }

    private let entries = SharedIndexRows<[String: Entry]>()

    public init() {}

    /// `key` of `row` is being changed. `former` is its value before, unless an
    /// earlier change says what the server has. Answers which change this is.
    public func begin(_ row: NSManagedObjectID, _ key: String, former: SharedRowEdit.Value) -> Int {
        entries.update(row) { entries in
            var entry = entries?[key] ?? Entry(server: former)
            entry.last += 1
            entries = (entries ?? [:]).merging([key: entry]) { $1 }
            return entry.last
        } ?? 0
    }

    /// The server took a change to `value`.
    public func taken(_ row: NSManagedObjectID, _ key: String, _ value: SharedRowEdit.Value) {
        _ = entries.update(row) { $0?[key]?.server = value }
    }

    /// The server did not take `change`: the value to go back to, nil when a
    /// later one says what the value is.
    public func refused(_ row: NSManagedObjectID, _ key: String, change: Int) -> SharedRowEdit.Value? {
        entries.update(row) { entries in
            guard let entry = entries?[key], entry.last == change else { return nil }
            return entry.server
        } ?? nil
    }
}
