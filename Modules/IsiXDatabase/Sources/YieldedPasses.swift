//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The passes over the incoming folder that gave way to something the user
/// waits for, each to be asked again a moment later.
///
/// A pass that gives way is not forgotten: the files it was asked for are
/// already in the queue, and nothing says another request will come before the
/// timer's. One retry is kept per database, however many requests gave way
/// meanwhile, since one pass takes everything that is queued.
///
/// Nor does it give way for ever: a load of a series can take hours when the
/// server of its images stops answering, and what this Mac receives meanwhile
/// would reach no database.
public struct YieldedPasses: Sendable {
    /// How long, in seconds, the passes over a database go on giving way.
    public static let longestWait: Double = 60

    private var waiting = Set<String>()
    /// When the passes over each database began to give way.
    private var since: [String: Double] = [:]

    public init() {}

    /// Notes that the pass over the database named `identifier` gave way.
    /// True when none was waiting for it: the caller arranges to ask again.
    public mutating func yield(_ identifier: String) -> Bool {
        waiting.insert(identifier).inserted
    }

    /// Whether the pass over the database named `identifier` still gives way, at
    /// `now`, in seconds of a clock that only goes forward. False once its passes
    /// have done so for `longestWait`: this one runs, and the next that finds a
    /// viewer loading begins a wait of its own.
    public mutating func mayYield(_ identifier: String, at now: Double) -> Bool {
        if now - since[identifier, default: now] >= Self.longestWait {
            since[identifier] = nil
            return false
        }
        if since[identifier] == nil { since[identifier] = now }
        return true
    }

    /// Nothing is in the way of the pass over the database named `identifier`:
    /// it runs, and its wait is over.
    public mutating func ran(_ identifier: String) {
        since[identifier] = nil
    }

    /// The moment to ask again came: the next pass that gives way waits anew.
    public mutating func askAgain(_ identifier: String) {
        waiting.remove(identifier)
    }

    /// Whether a retry is arranged for the database named `identifier`.
    public func isWaiting(_ identifier: String) -> Bool {
        waiting.contains(identifier)
    }
}
