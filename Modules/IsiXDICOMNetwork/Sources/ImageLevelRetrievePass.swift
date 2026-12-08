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

/// The requests a retrieve asks at the IMAGE level for what a study is
/// missing: one for each series, one after the other, by one worker.
///
/// The worker tells its retrieve that the level failed by cancelling its own
/// thread, and a request asked on a cancelled thread is given up before the
/// node answers it. Cancelled at the first failure, the worker went on to ask
/// the following series that way: none of them could arrive, each cost the
/// node an association that was dropped, and what one series failed on
/// decided for all the others.
///
/// What a failure says of the requests that follow depends on who gave it:
///
/// - the node answered the request and it failed: the failure is of what
///   that request asked for. A series the node cannot send says nothing of
///   the next one, which is asked all the same; what the others bring can
///   leave nothing to ask another level for;
/// - no association carried the request (the node was not reached, rejected
///   it, offered no context for the service, or the listener it needs is
///   off): the following requests share the cause, and each would wait for
///   the same answer. The worker stops there.
///
/// In both the level failed, and the worker says so once, after its last
/// request, so that none is asked on a cancelled thread.
public struct ImageLevelRetrievePass: Sendable, Equatable {
    /// How one request ended.
    public enum Answer: Sendable, Equatable {
        /// Everything it asked for was sent, or what was not is repaired otherwise.
        case delivered
        /// The node answered the request, and it failed.
        case failed
        /// No association carried the request to the node, or the node gave
        /// no answer to it: it aborted the association, or the time ran out.
        case notCarried

        /// `succeeded` is what the request returned; `answered`, whether the
        /// node's answer to it was recorded.
        public init(succeeded: Bool, answered: Bool) {
            self = succeeded ? .delivered : answered ? .failed : .notCarried
        }
    }

    /// Whether a request of the pass failed: the level did not bring
    /// everything, and the worker reports it when it ends.
    public private(set) var failed = false

    /// Whether the worker asks the next series.
    public private(set) var asksNext = true

    /// Whether a request went without an answer of the node: none carried
    /// it, or the node aborted the association or let the time run out before
    /// it answered. Asking the node again at once, as the rounds that recover
    /// omissions would, gets the same.
    public private(set) var unanswered = false

    public init() {}

    /// Takes how a request ended. `retrieveGivenUp` is the cancellation of
    /// the retrieve itself, and `refusedInEveryForm` what a C-GET learned of
    /// the Storage contexts of the node: after either, nothing else is asked.
    public mutating func record(_ answer: Answer, retrieveGivenUp: Bool = false, refusedInEveryForm: Bool = false) {
        switch answer {
        case .delivered:
            break
        case .failed:
            failed = true
        case .notCarried:
            failed = true
            asksNext = false
            unanswered = true
        }
        if retrieveGivenUp || refusedInEveryForm { asksNext = false }
    }
}
