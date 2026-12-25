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

/// Work that several threads ask for under one key at the same time, done by
/// the first of them while the others wait for its result: a file that the
/// frames of a series need read, by every thread that decodes them.
///
/// The results of the last `limit` keys are kept for whoever asks later. A
/// result of nil goes to the threads that waited for it and is never kept.
public final class SharedWork<Key: Hashable, Value>: @unchecked Sendable { // `condition` guards every stored property
    private final class Turn {
        var ended = false
        var value: Value?
    }

    private let condition = NSCondition()
    private var turns: [Key: Turn] = [:]
    private var kept: [Key: Value] = [:]
    /// The kept keys, the oldest first.
    private var order: [Key] = []
    private let limit: Int

    public init(keeping limit: Int = 0) {
        self.limit = limit
    }

    /// The result under `key`: the kept one, the one another thread is making,
    /// waited for, or that of `work`, run by this thread. `work` must return:
    /// an NSException that unwinds through it would leave the others waiting.
    /// It must not ask for its own key.
    public func value(for key: Key, _ work: () -> Value?) -> Value? {
        condition.lock()
        if let known = kept[key] {
            condition.unlock()
            return known
        }
        if let turn = turns[key] {
            while !turn.ended { condition.wait() }
            defer { condition.unlock() }
            return turn.value
        }
        let turn = Turn()
        turns[key] = turn
        condition.unlock()

        let value = work()

        condition.lock()
        defer { condition.unlock() }
        turn.value = value
        turn.ended = true
        turns[key] = nil
        if let value, limit > 0 {
            kept[key] = value
            order.append(key)
            if order.count > limit { kept[order.removeFirst()] = nil }
        }
        condition.broadcast()
        return value
    }
}
