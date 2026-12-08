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
public struct YieldedPasses: Sendable {
    private var waiting = Set<String>()

    public init() {}

    /// Notes that the pass over the database named `identifier` gave way.
    /// True when none was waiting for it: the caller arranges to ask again.
    public mutating func yield(_ identifier: String) -> Bool {
        waiting.insert(identifier).inserted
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
