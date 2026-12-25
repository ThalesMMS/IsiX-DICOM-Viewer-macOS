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

/// The files a try is done with whatever comes after it, when the user has to
/// be told of them: some failed in a way that a new try would repeat, or
/// arrived with a warning. No later try sends them, so none can tell of them.
public struct DICOMSettledFiles: Sendable, Equatable {
    /// How many did not arrive, and would not on a new try either; none when
    /// all of them arrived, with a warning.
    public var failed: Int
    /// What the user is shown: a line on all of them, then one for each file
    /// to tell of.
    public var detail: String

    public init(failed: Int, detail: String) {
        self.failed = failed
        self.detail = detail
    }

    /// The first line of the detail, on all the files.
    public var summary: String { String(detail.prefix { $0 != "\n" }) }
}

/// One try of a send, or of a part of it: how it ended, the files a new try
/// would send, and what tells the user how it went, which the queue runs once
/// no try follows it. When one follows, the user is told of `settled` alone.
public struct DICOMSendTry: Sendable {
    public var outcome: DICOMSendOutcome
    /// The files that did not arrive and may arrive on a new try, in the
    /// order they were sent; none unless the try failed.
    public var unsent: [String]
    /// Tells the user what went wrong; nil when there is nothing to tell, or
    /// the try told it already.
    public var report: (@Sendable () -> Void)?
    /// What `report` tells of the files that are not `unsent`; nil when there
    /// is nothing to tell of them.
    public var settled: DICOMSettledFiles?

    public init(outcome: DICOMSendOutcome, unsent: [String] = [], settled: DICOMSettledFiles? = nil,
                report: (@Sendable () -> Void)? = nil) {
        self.outcome = outcome
        self.unsent = unsent
        self.settled = settled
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

    /// Tells the user, at once and together, of files that tries of `request`
    /// were done with while the send goes on with others. By default nothing,
    /// for a transport whose tries leave none.
    func tell(_ settled: [DICOMSettledFiles], of request: DICOMSendRequest) async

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

    public func tell(_ settled: [DICOMSettledFiles], of request: DICOMSendRequest) async {}

    public func waitBeforeTry(_ number: Int, of request: DICOMSendRequest, seconds: TimeInterval) async -> Bool {
        do {
            try await Task.sleep(for: .seconds(seconds))
            return true
        } catch {
            return false
        }
    }
}

/// A send that is not over: queued, running, or waiting for another try.
public struct DICOMUnfinishedSend: Sendable, Equatable {
    /// The destination, by the description of its node, or else its AE title or address.
    public let destination: String
    /// The files it has yet to send, by path. Those of a batch, or of a send
    /// that is not made by patient, count until all of it was tried.
    public internal(set) var files: Set<String>

    init(_ request: DICOMSendRequest) {
        let node = request.destination
        destination = [node.nodeDescription, node.aeTitle, node.address].lazy.compactMap { $0 }.first { !$0.isEmpty } ?? ""
        files = Set(request.batches.flatMap(\.files))
    }

    /// How many of `files` have yet to go to each destination, in the order the
    /// sends were asked for; the destinations that lack none are left out.
    public static func missing(of files: Set<String>, in sends: [DICOMUnfinishedSend]) -> [(destination: String, count: Int)] {
        var order: [String] = [], missing: [String: Set<String>] = [:]
        for send in sends {
            let found = send.files.intersection(files)
            if found.isEmpty { continue }
            if missing[send.destination] == nil { order.append(send.destination) }
            missing[send.destination, default: []].formUnion(found)
        }
        return order.map { ($0, missing[$0]?.count ?? 0) }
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
/// arrive, and without a slot while it waits. Each file is told of once: those
/// a new try sends, by the last try; those a try found that no try would
/// deliver, when it ends, as the user has to act on them, and the send then
/// ends as failed even if the rest arrives. Files that only arrived with a
/// warning wait for the next notice, or for the end.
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
        var settled: [DICOMSettledFiles] = []

        init(outcome: DICOMSendOutcome) {
            self.outcome = outcome
        }

        init(_ single: DICOMSendTry) {
            outcome = single.outcome
            unsent = single.unsent
            reports = single.report.map { [$0] } ?? []
            settled = single.settled.map { [$0] } ?? []
        }
    }

    private var running = 0
    private var waiting: [Waiter] = []
    /// The sends queued, running or waiting for another try, by the number each
    /// was given, for any thread to read at once.
    private nonisolated let pending = Mutex<(sends: [UInt64: DICOMUnfinishedSend], last: UInt64)>(([:], 0))
    /// The time, in seconds, that the periods of `DICOMSendRetry` count.
    private let now: @Sendable () -> TimeInterval

    public init(now: @escaping @Sendable () -> TimeInterval = { Date.timeIntervalSinceReferenceDate }) {
        self.now = now
    }

    /// The sends queued or running: those still waiting for a slot count, so
    /// that quitting can warn about them as well.
    public nonisolated var pendingSends: Int {
        pending.withLock { $0.sends.count }
    }

    /// The sends that are not over, in the order they were asked for, with the
    /// files each has yet to send: a send opens a file when its turn comes, so
    /// one of these that leaves the disk is not sent.
    public nonisolated var unfinishedSends: [DICOMUnfinishedSend] {
        pending.withLock { $0.sends }.sorted { $0.key < $1.key }.map(\.value)
    }

    private nonisolated func begin(_ request: DICOMSendRequest) -> UInt64 {
        let send = DICOMUnfinishedSend(request)
        return pending.withLock {
            $0.last += 1
            $0.sends[$0.last] = send
            return $0.last
        }
    }

    private nonisolated func end(_ number: UInt64) {
        pending.withLock { _ = $0.sends.removeValue(forKey: number) }
    }

    /// `tried` are files the send is done with, but for those it left `unsent`.
    private nonisolated func settle(_ number: UInt64, tried: [String], unsent: [String]) {
        let done = Set(tried).subtracting(unsent)
        pending.withLock { $0.sends[number]?.files.subtract(done) }
    }

    /// Queues the send and returns at once; it counts as pending from now.
    @discardableResult
    public nonisolated func enqueue(_ request: DICOMSendRequest,
                                    through transport: any DICOMSendTransport) -> Task<DICOMSendOutcome, Never> {
        let number = begin(request)
        return Task {
            let outcome = await self.perform(request, number, through: transport)
            self.end(number)
            return outcome
        }
    }

    /// Sends after the sends that hold the slots, and returns once it is done.
    public func send(_ request: DICOMSendRequest, through transport: any DICOMSendTransport) async -> DICOMSendOutcome {
        let number = begin(request)
        defer { end(number) }
        return await perform(request, number, through: transport)
    }

    /// The tries of the send: another after a failure while its retry allows
    /// one, of the files the last left; the last try tells the user how it
    /// went. What the tries before it settled is told as the queue says.
    /// Cancelled while it waits, it tells nothing of the files left.
    private func perform(_ request: DICOMSendRequest, _ number: UInt64, through transport: any DICOMSendTransport) async -> DICOMSendOutcome {
        var current = request
        var tries = 1
        var firstFailure: TimeInterval?
        // Of the tries before the last: what is not told yet, and whether
        // files failed for good.
        var untold: [DICOMSettledFiles] = []
        var lostFiles = false
        while true {
            let attempt = await performTry(current, number, through: transport)
            settle(number, tried: current.allFiles, unsent: attempt.unsent)
            if attempt.outcome == .failed, !attempt.unsent.isEmpty, !Task.isCancelled {
                let failedAt = now()
                let first = firstFailure ?? failedAt
                firstFailure = first
                if request.options.retry.allowsAnotherTry(after: tries, firstFailure: first, now: failedAt) {
                    tries += 1
                    untold += attempt.settled
                    if untold.contains(where: { $0.failed > 0 }) {
                        lostFiles = true
                        await transport.tell(untold, of: request)
                        untold = []
                    }
                    guard await transport.waitBeforeTry(tries, of: current, seconds: DICOMSendRetry.interval),
                          !Task.isCancelled else {
                        if !untold.isEmpty { await transport.tell(untold, of: request) }
                        return .cancelled
                    }
                    current = current.keeping(attempt.unsent)
                    continue
                }
            }
            for report in attempt.reports { report() }
            if !untold.isEmpty { await transport.tell(untold, of: request) }
            return lostFiles && attempt.outcome == .sent ? .failed : attempt.outcome
        }
    }

    /// One try of every file of `request`, on a slot of its own.
    private func performTry(_ request: DICOMSendRequest, _ number: UInt64, through transport: any DICOMSendTransport) async -> Attempt {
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
            settle(number, tried: batch.files, unsent: stored.unsent)
            result.reports += stored.reports
            result.settled += stored.settled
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
                if let settled = single.settled { combined.settled.append(settled) }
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
