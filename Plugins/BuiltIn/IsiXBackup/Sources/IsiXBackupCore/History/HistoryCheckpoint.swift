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
import Synchronization

/// When a run saves what it has recorded of its studies so far, so that a run
/// that ends with the application does not take hours of sending with it: after
/// 50 studies, or 30 seconds. One write at a time, and for a history that takes
/// long to write, no more than about a tenth of the time writing.
public struct HistoryCheckpoint: Sendable {
    public static let studies = 50
    public static let interval = Duration.seconds(30)

    private var unsaved = 0
    private var lastEnd: ContinuousClock.Instant
    private var rest = Duration.zero
    private var writing: (studies: Int, since: ContinuousClock.Instant)?

    public init(now: ContinuousClock.Instant = .now) {
        lastEnd = now
    }

    /// The history learnt something from a study that finished.
    public mutating func studyRecorded() {
        unsaved += 1
    }

    /// Whether the history is to be written now; when it is, `end` must follow.
    public mutating func begin(now: ContinuousClock.Instant = .now) -> Bool {
        let elapsed = now - lastEnd
        guard writing == nil, unsaved > 0, elapsed >= rest,
              unsaved >= Self.studies || elapsed >= Self.interval else { return false }
        writing = (unsaved, now)
        return true
    }

    /// The write ended. One that failed is tried again after the interval.
    public mutating func end(saved: Bool, now: ContinuousClock.Instant = .now) {
        guard let writing else { return }
        self.writing = nil
        if saved { unsaved -= writing.studies }
        rest = saved ? (now - writing.since) * 10 : Self.interval
        lastEnd = now
    }
}

/// Writes the history from any thread, one write at a time, and never an older
/// history over a newer one: a write a run started may still be waiting when
/// the application quits and the last one is made.
public final class BackupHistoryWriter: Sendable {
    private let store: BackupHistoryStore
    private let written = Mutex(0)

    public init(store: BackupHistoryStore) {
        self.store = store
    }

    /// Writes `history`, which is newer the higher its `revision`.
    public func write(_ history: BackupHistory, revision: Int) throws {
        try written.withLock { last in
            guard revision > last else { return }
            try store.save(history)
            last = revision
        }
    }
}
