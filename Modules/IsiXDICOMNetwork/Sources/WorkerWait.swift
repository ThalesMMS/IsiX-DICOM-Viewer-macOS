//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Dispatch

/// The wait of a thread for one piece of work of another, as an association or
/// a C-FIND that blocks the thread that asks for it. The worker says when it
/// has ended, and the wait ends then: a retrieve lists a study with two such
/// works for each series, and a pause before the first look at each of them
/// added up to seconds before the first image was asked for.
public final class WorkerWait: Sendable {
    private let end = DispatchSemaphore(value: 0)

    public init() {}

    /// The work ended: called once, by the worker, after its last access to
    /// what it shares with the thread that waits.
    public func ended() { end.signal() }

    /// Waits until the work ends or `givenUp` answers true, which is asked at
    /// once and then every `milliseconds`, after `turn`: what the thread keeps
    /// going meanwhile, as its progress window. Returns whether the work ended.
    @discardableResult
    public func wait(every milliseconds: Int = 50, turn: () -> Void = {}, givenUp: () -> Bool) -> Bool {
        while !givenUp() {
            if end.wait(timeout: .now() + .milliseconds(milliseconds)) == .success { return true }
            turn()
        }
        return false
    }
}
