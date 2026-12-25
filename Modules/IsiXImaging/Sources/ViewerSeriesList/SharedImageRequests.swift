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

/// When a file a shared database's server did not give may be asked for again:
/// some seconds after the failure. Everything that reads an image asks for its
/// file until it has one, and each request to a server out of reach takes a
/// while.
public struct SharedFileRetry: Sendable {
    public static let interval: TimeInterval = 5

    private var failedAt: TimeInterval?

    public init() {}

    /// Whether the last request failed.
    public var hasFailed: Bool { failedAt != nil }

    public func mayAsk(at now: TimeInterval) -> Bool {
        failedAt.map { now - $0 >= Self.interval } ?? true
    }

    public mutating func failed(at now: TimeInterval) { failedAt = now }

    public mutating func succeeded() { failedAt = nil }

    /// The next request goes whenever it comes.
    public mutating func askAtOnce() {
        if hasFailed { failedAt = -.infinity }
    }
}

/// The requests for the files of one shared database's images, from whoever
/// loads them. The server answers a few at a time and closes the connections
/// beyond its limit: several compressed series opening together, each on as
/// many decoders as the processors allow, would lose slices to that alone.
public final class SharedImageRequests: Sendable {
    /// As many as the server answers at a time.
    public static let atOnce = 8

    private let slots = DispatchSemaphore(value: SharedImageRequests.atOnce)
    private let retry = Mutex(SharedFileRetry())

    public init() {}

    /// `request` from a thread that loads images: it waits for its turn.
    /// `request` must not raise, or its turn would never be given back.
    public func load(_ request: () -> String?) -> String? {
        slots.wait()
        defer { slots.signal() }
        return noted(request())
    }

    /// `request` from the main thread, which waits for no turn; nil at once
    /// while the server has just failed to give a file, whichever it was, so
    /// that scrolling through the slices it did not give is not held at each.
    public func display(at now: TimeInterval = ProcessInfo.processInfo.systemUptime, _ request: () -> String?) -> String? {
        guard retry.withLock({ $0.mayAsk(at: now) }) else { return nil }
        return noted(request())
    }

    private func noted(_ file: String?) -> String? {
        let now = ProcessInfo.processInfo.systemUptime
        retry.withLock { if file == nil { $0.failed(at: now) } else { $0.succeeded() } }
        return file
    }
}
