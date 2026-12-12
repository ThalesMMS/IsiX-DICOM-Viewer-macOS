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

/// How a send, or one association of it, ended.
public enum DICOMSendOutcome: Sendable, Hashable {
    case sent
    /// Files were not sent; the transport has told the user why.
    case failed
    /// Cancelled, from the activity that showed it or by the task.
    case cancelled
}

/// One try of a send, or of a part of it: how it ended, the files a new try
/// would send, and what tells the user how it went, which the queue runs once
/// no try follows it.
public struct DICOMSendTry: Sendable {
    public var outcome: DICOMSendOutcome
    /// The files that did not arrive and may arrive on a new try, in the
    /// order they were sent; none unless the try failed.
    public var unsent: [String]
    /// Tells the user what went wrong; nil when there is nothing to tell, or
    /// the try told it already.
    public var report: (@Sendable () -> Void)?

    public init(outcome: DICOMSendOutcome, unsent: [String] = [], report: (@Sendable () -> Void)? = nil) {
        self.outcome = outcome
        self.unsent = unsent
        self.report = report
    }
}

/// What carries the files of a send. Declared here so that the queue does not
/// reach the app; the app implements it over its DICOM toolkit, on threads
/// the activity window lists and cancels. A stand-in records what it is given.
public protocol DICOMSendTransport: Sendable {
    /// Sends one part of a batch over one association by C-STORE. Cancelling
    /// the task stops it.
    func store(_ part: DICOMStorePart) async -> DICOMSendOutcome

    /// Sends every file of the request to its DICOMweb node by STOW-RS.
    func sendByDICOMweb(_ request: DICOMSendRequest) async -> DICOMSendOutcome

    /// Sends every file of the request by the direct transfer of a Horos
    /// peer; `.failed` when the peer could not be reached that way and the
    /// files are to go by C-STORE.
    func sendByDirectTransfer(_ request: DICOMSendRequest) async -> DICOMSendOutcome

    /// `store(_:)`, holding back what it tells the user, with the files of the
    /// part that did not arrive. By default, `store(_:)` and every file of a
    /// part that failed.
    func tryStore(_ part: DICOMStorePart) async -> DICOMSendTry

    /// `sendByDICOMweb(_:)`, holding back what it tells the user, with the
    /// files that were not stored. By default, `sendByDICOMweb(_:)` and every
    /// file of a send that failed.
    func trySendByDICOMweb(_ request: DICOMSendRequest) async -> DICOMSendTry

    /// Waits `seconds` before the try `number` of `request`, where the user
    /// sees it and can cancel it: false when it was cancelled. By default, a
    /// sleep the task's cancellation ends.
    func waitBeforeTry(_ number: Int, of request: DICOMSendRequest, seconds: TimeInterval) async -> Bool
}

extension DICOMSendTransport {
    public func tryStore(_ part: DICOMStorePart) async -> DICOMSendTry {
        let outcome = await store(part)
        return DICOMSendTry(outcome: outcome, unsent: outcome == .failed ? part.files : [])
    }

    public func trySendByDICOMweb(_ request: DICOMSendRequest) async -> DICOMSendTry {
        let outcome = await sendByDICOMweb(request)
        return DICOMSendTry(outcome: outcome, unsent: outcome == .failed ? request.allFiles : [])
    }

    public func waitBeforeTry(_ number: Int, of request: DICOMSendRequest, seconds: TimeInterval) async -> Bool {
        do {
            try await Task.sleep(for: .seconds(seconds))
            return true
        } catch {
            return false
        }
    }
}

/// The DICOM sends of the process.
///
/// A send waits for a slot: it starts when none runs, or when it makes fewer
/// than the `mostConcurrentSends` of its options; the sends waiting start in
/// the order they came, as slots come back. Once started it goes by its
/// route; by C-STORE, its batches go one after the other, and the parts of a
/// batch at the same time. A part cancelled cancels the other parts of its
/// batch and the batches after it, as a send stopped from its activity did.
///
/// A send that failed is tried again as its options' `retry` chose: after
/// `DICOMSendRetry.interval` seconds, with only the files that did not
/// arrive, and without a slot while it waits. What the tries that failed
/// would tell the user is told once, by the last one.
///
/// The work itself is the transport's; the queue only waits for it, and
/// holds no thread meanwhile.
public actor DICOMSendQueue {
    private struct Waiter {
        let mostConcurrentSends: Int
        let start: CheckedContinuation<Void, Never>
    }

    /// A try of the whole send: its outcome, the files it left, and what
    /// each part that went wrong would tell the user.
    private struct Attempt {
        var outcome: DICOMSendOutcome
        var unsent: [String] = []
        var reports: [@Sendable () -> Void] = []

        init(outcome: DICOMSendOutcome) {
            self.outcome = outcome
        }

        init(_ single: DICOMSendTry) {
            outcome = single.outcome
            unsent = single.unsent
            reports = single.report.map { [$0] } ?? []
        }
    }

    private var running = 0
    private var waiting: [Waiter] = []
    /// The sends queued or running, for any thread to read at once.
    private nonisolated let pending = Mutex(0)
    /// The time, in seconds, that the periods of `DICOMSendRetry` count.
    private let now: @Sendable () -> TimeInterval

    public init(now: @escaping @Sendable () -> TimeInterval = { Date.timeIntervalSinceReferenceDate }) {
        self.now = now
    }

    /// The sends queued or running: those still waiting for a slot count, so
    /// that quitting can warn about them as well.
    public nonisolated var pendingSends: Int {
        pending.withLock { $0 }
    }

    /// Queues the send and returns at once; it counts as pending from now.
    @discardableResult
    public nonisolated func enqueue(_ request: DICOMSendRequest,
                                    through transport: any DICOMSendTransport) -> Task<DICOMSendOutcome, Never> {
        pending.withLock { $0 += 1 }
        return Task {
            let outcome = await self.perform(request, through: transport)
            self.pending.withLock { $0 -= 1 }
            return outcome
        }
    }

    /// Sends after the sends that hold the slots, and returns once it is done.
    public func send(_ request: DICOMSendRequest, through transport: any DICOMSendTransport) async -> DICOMSendOutcome {
        pending.withLock { $0 += 1 }
        defer { pending.withLock { $0 -= 1 } }
        return await perform(request, through: transport)
    }

    /// The tries of the send: another after a failure while its retry allows
    /// one, of the files the last left; the last try tells the user how it
    /// went. Cancelled while it waits, it tells nothing more.
    private func perform(_ request: DICOMSendRequest, through transport: any DICOMSendTransport) async -> DICOMSendOutcome {
        var current = request
        var tries = 1
        var firstFailure: TimeInterval?
        while true {
            let attempt = await performTry(current, through: transport)
            if attempt.outcome == .failed, !attempt.unsent.isEmpty, !Task.isCancelled {
                let failedAt = now()
                let first = firstFailure ?? failedAt
                firstFailure = first
                if request.options.retry.allowsAnotherTry(after: tries, firstFailure: first, now: failedAt) {
                    tries += 1
                    guard await transport.waitBeforeTry(tries, of: current, seconds: DICOMSendRetry.interval),
                          !Task.isCancelled else { return .cancelled }
                    current = current.keeping(attempt.unsent)
                    continue
                }
            }
            for report in attempt.reports { report() }
            return attempt.outcome
        }
    }

    /// One try of every file of `request`, on a slot of its own.
    private func performTry(_ request: DICOMSendRequest, through transport: any DICOMSendTransport) async -> Attempt {
        await takeSlot(mostConcurrentSends: request.options.mostConcurrentSends)
        defer { giveBackSlot() }

        switch request.route {
        case .dicomweb:
            return Attempt(await transport.trySendByDICOMweb(request))
        case .directTransferFirst:
            let outcome = await transport.sendByDirectTransfer(request)
            if outcome != .failed { return Attempt(outcome: outcome) }
        case .cStore:
            break
        }

        var result = Attempt(outcome: .sent)
        for batch in request.batches {
            if Task.isCancelled {
                result.outcome = .cancelled
                return result
            }
            let stored = await store(request.parts(of: batch), through: transport)
            result.reports += stored.reports
            switch stored.outcome {
            case .cancelled:
                result.outcome = .cancelled
                return result
            case .failed:
                result.outcome = .failed
                result.unsent += stored.unsent
            case .sent:
                break
            }
        }
        return result
    }

    /// The parts of one batch, at the same time; the first one cancelled
    /// cancels the others. The files left keep the order of the parts.
    private nonisolated func store(_ parts: [DICOMStorePart], through transport: any DICOMSendTransport) async -> Attempt {
        await withTaskGroup(of: (Int, DICOMSendTry).self) { group in
            for (index, part) in parts.enumerated() {
                group.addTask { (index, await transport.tryStore(part)) }
            }
            var combined = Attempt(outcome: .sent)
            var tries: [(Int, DICOMSendTry)] = []
            for await (index, single) in group {
                switch single.outcome {
                case .cancelled:
                    if combined.outcome != .cancelled { group.cancelAll() }
                    combined.outcome = .cancelled
                case .failed:
                    if combined.outcome == .sent { combined.outcome = .failed }
                case .sent:
                    break
                }
                tries.append((index, single))
            }
            for (_, single) in tries.sorted(by: { $0.0 < $1.0 }) {
                combined.unsent += single.unsent
                if let report = single.report { combined.reports.append(report) }
            }
            return combined
        }
    }

    private func fits(_ mostConcurrentSends: Int) -> Bool {
        running == 0 || running + 1 < mostConcurrentSends
    }

    private func takeSlot(mostConcurrentSends: Int) async {
        if waiting.isEmpty && fits(mostConcurrentSends) {
            running += 1
            return
        }
        // The slot is taken for it by giveBackSlot(), before it resumes.
        await withCheckedContinuation { start in
            waiting.append(Waiter(mostConcurrentSends: mostConcurrentSends, start: start))
        }
    }

    private func giveBackSlot() {
        running -= 1
        var index = 0
        while index < waiting.count {
            if fits(waiting[index].mostConcurrentSends) {
                running += 1
                waiting.remove(at: index).start.resume()
            } else {
                index += 1
            }
        }
    }
}
