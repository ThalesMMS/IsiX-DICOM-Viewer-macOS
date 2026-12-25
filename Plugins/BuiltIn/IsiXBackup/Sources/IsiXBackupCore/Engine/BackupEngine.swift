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

/// The settings of one run.
public struct BackupConfiguration: Sendable {
    public var destinationNodeID: String
    /// The name of the local database, for the report.
    public var databaseName: String?
    public var verification: VerificationMode
    public var verifyAfterSending: Bool
    public var maxAttempts: Int
    public var maxConcurrentStudies: Int
    public var mode: BackupMode
    public var latest: [String: BackupHistory.StudyRecord] = [:]
    public var baseline: [String: BackupHistory.StudyRecord] = [:]
    public var archiveDirectory: URL?
    /// What the history says the destination holds, by Study Instance UID.
    public var knownInstanceCounts: [String: Int]
    /// How long to wait before trying a study again, after its `attempt`-th failure.
    public var retryDelay: @Sendable (_ attempt: Int) -> Duration

    public init(destinationNodeID: String, settings: BackupSettings, knownInstanceCounts: [String: Int] = [:],
                retryDelay: @escaping @Sendable (_ attempt: Int) -> Duration = BackupConfiguration.exponentialDelay) {
        self.mode = settings.mode
        self.knownInstanceCounts = knownInstanceCounts
        self.destinationNodeID = destinationNodeID
        self.verification = settings.verification
        self.verifyAfterSending = settings.verifyAfterSending
        self.maxAttempts = settings.maxAttempts.clamped(to: BackupSettings.attemptsRange)
        self.maxConcurrentStudies = settings.maxConcurrentStudies.clamped(to: BackupSettings.concurrencyRange)
        self.retryDelay = retryDelay
    }

    /// 2, 4, 8, 16, then 30 seconds.
    public static func exponentialDelay(_ attempt: Int) -> Duration {
        .seconds(min(30, 1 << min(max(attempt, 1), 5)))
    }
}

/// What a run reports while it works, in order.
public enum BackupEvent: Sendable, Equatable {
    case progress(BackupProgress)
    case studyFinished(StudyResult)
}

/// Backs up a list of studies to one destination.
///
/// For each study the engine reads what the local database holds, asks the
/// destination what it already has (unless verification is off), sends what is
/// missing or changed, and checks the destination afterwards (when asked to).
/// The destination answers with counts, and may hold series this Mac does not
/// have: until the history confirms every series of a study there, the study is
/// compared by series, whatever the settings say. A study that
/// fails is tried again, up to `maxAttempts` times, after a growing delay;
/// `maxConcurrentStudies` studies are processed at the same time. When the
/// destination does not answer for `silentStudies` studies in a row, the run
/// ends: each of them took all its attempts, and thousands would take days. The
/// studies not tried are left for the next run.
///
/// An engine runs once. Cancel the task that calls `run(studies:)` to stop it:
/// studies in flight finish their current step, and the report counts what was
/// finished. `pause()` holds studies back before their next step.
///
/// Concurrency: the engine is an actor; studies are processed in child tasks
/// that touch only `Sendable` values, and report back through the actor. No
/// lock is held across an `await`, and nothing blocks the main thread.
public actor BackupEngine {
    public nonisolated let events: AsyncStream<BackupEvent>
    private let eventSink: AsyncStream<BackupEvent>.Continuation

    private let catalog: any BackupCatalog
    private let transport: any BackupTransport
    private let configuration: BackupConfiguration
    private let gate = PauseGate()

    /// How many studies in a row the destination may leave without an answer.
    static let silentStudies = 5

    private var progress = BackupProgress(total: 0)
    private var hasRun = false
    private let current = Mutex<BackupReport?>(nil)

    /// The report of the run as it stands, readable from any thread at once:
    /// one that is not over reads as cancelled, with the studies finished until
    /// now. For a run that ends with the application, which waits for nothing.
    public nonisolated var reportSoFar: BackupReport? { current.withLock { $0 } }

    public init(catalog: any BackupCatalog, transport: any BackupTransport, configuration: BackupConfiguration) {
        self.catalog = catalog
        self.transport = transport
        self.configuration = configuration
        (events, eventSink) = AsyncStream.makeStream(of: BackupEvent.self, bufferingPolicy: .unbounded)
    }

    // MARK: control

    public func pause() {
        gate.pause()
        progress.isPaused = gate.isPaused
        eventSink.yield(.progress(progress))
    }

    public func resume() {
        gate.resume()
        progress.isPaused = false
        eventSink.yield(.progress(progress))
    }

    // MARK: running

    public func run(studies: [BackupStudy]) async -> BackupReport {
        let startedAt = Date()
        guard !hasRun else {
            return BackupReport(destinationNodeID: configuration.destinationNodeID, startedAt: startedAt,
                                finishedAt: startedAt, totalStudies: 0, results: [], wasCancelled: false)
        }
        hasRun = true
        progress = BackupProgress(total: studies.count)
        var begun = BackupReport(destinationNodeID: configuration.destinationNodeID, startedAt: startedAt, finishedAt: startedAt,
                                 totalStudies: studies.count, results: [], wasCancelled: true)
        begun.databaseName = configuration.databaseName
        current.withLock { [begun] in $0 = begun }
        eventSink.yield(.progress(progress))

        var results: [StudyResult] = []
        var stopReason: String?
        var silent = 0
        let limit = configuration.maxConcurrentStudies

        await withTaskGroup(of: StudyResult?.self) { group in
            var pending = studies[...]
            for _ in 0..<limit {
                guard let study = pending.popFirst() else { break }
                started(study)
                group.addTask { await self.process(study) }
            }
            while let result = await group.next() {
                if let result {
                    // Part of the study may be there from an earlier attempt.
                    if result.failure?.failsStudy != false || result.isIncomplete {
                        record(result)
                        results.append(result)
                    } else {
                        progress.inProgress.removeAll { $0.studyInstanceUID == result.study.studyInstanceUID }
                    }
                    if let answered = Self.destinationAnswered(result) { silent = answered ? 0 : silent + 1 }
                    if let failure = result.failure, stopReason == nil, failure.stopsRun || silent >= Self.silentStudies {
                        stopReason = failure.stopsRun ? failure.message
                            : L10n.format("failure.destinationSilent", silent, failure.message)
                        group.cancelAll()
                    }
                }
                guard stopReason == nil, !Task.isCancelled, let study = pending.popFirst() else { continue }
                started(study)
                group.addTask { await self.process(study) }
            }
        }

        gate.openForGood()
        var report = BackupReport(
            destinationNodeID: configuration.destinationNodeID,
            startedAt: startedAt,
            finishedAt: Date(),
            totalStudies: studies.count,
            results: results,
            wasCancelled: Task.isCancelled && stopReason == nil,
            stopReason: stopReason
        )
        report.databaseName = configuration.databaseName
        current.withLock { [report] in $0 = report }
        eventSink.finish()
        return report
    }

    /// Whether the destination was there for a study, whatever became of it; nil
    /// when the study says nothing of it: it was not asked, as for a study
    /// unchanged since the last backup, or what failed was on this Mac.
    static func destinationAnswered(_ result: StudyResult) -> Bool? {
        switch result.outcome {
        case .sent, .skipped(.alreadyOnDestination): true
        case .skipped: nil
        case .failed(let failure) where failure.stage == .readingDatabase: nil
        // Checked after the destination accepted every file of the study.
        case .failed(let failure) where failure.stage == .verifying: true
        case .failed(let failure) where failure.isNetwork: false
        // It refused files.
        case .failed(let failure): failure.sentInstances + failure.failedInstances > 0 ? true : nil
        }
    }

    private func started(_ study: BackupStudy) {
        progress.inProgress.append(study)
        eventSink.yield(.progress(progress))
    }

    private func record(_ result: StudyResult) {
        progress.inProgress.removeAll { $0.studyInstanceUID == result.study.studyInstanceUID }
        switch result.outcome {
        case .sent(let count):
            progress.sent += 1
            progress.sentInstances += count
            progress.sentBytes += result.sentBytes
        case .skipped: progress.skipped += 1
        case .failed: progress.failed += 1
        }
        current.withLock {
            $0?.results.append(result)
            $0?.finishedAt = Date()
        }
        eventSink.yield(.studyFinished(result))
        eventSink.yield(.progress(progress))
    }

    // MARK: one study (off the actor)

    /// The result of `study`, or nil when the run was cancelled before the
    /// study finished an attempt. A study the destination has part of is a
    /// failure then too: the history must not keep it as complete.
    nonisolated func process(_ study: BackupStudy) async -> StudyResult? {
        var lastFailure = BackupFailure(stage: .readingDatabase, message: "")
        var attempts = 0
        // The destination has part of what was sent: that it lists the study
        // proves nothing until a later attempt completes it.
        var isIncomplete = false
        var leftOut: [BackupStudy] = []
        func failed() -> StudyResult {
            var result = StudyResult(study: study, outcome: .failed(lastFailure), attempts: attempts)
            result.isIncomplete = isIncomplete
            result.leftOut = leftOut
            return result
        }
        for attempt in 1...configuration.maxAttempts {
            await gate.wait()
            if Task.isCancelled { return isIncomplete ? failed() : nil }
            attempts = attempt
            do {
                return try await backUp(study, attempt: attempt, isIncomplete: isIncomplete, leftOut: &leftOut)
            } catch is CancellationError {
                return isIncomplete ? failed() : nil
            } catch {
                lastFailure = Self.failure(from: error, stage: (error as? BackupFailure)?.stage ?? .sending)
                if lastFailure.sentInstances > 0 { isIncomplete = true }
            }
            guard lastFailure.isRetryable, !lastFailure.stopsRun, attempt < configuration.maxAttempts else { break }
            do {
                try await Task.sleep(for: configuration.retryDelay(attempt))
            } catch {
                return isIncomplete ? failed() : nil
            }
        }
        return failed()
    }

    /// One attempt at `study`: its outcome, and the local instance count it read.
    /// `leftOut` gets the studies left out for it, also when the attempt fails.
    private nonisolated func backUp(_ study: BackupStudy, attempt: Int, isIncomplete: Bool,
                                    leftOut: inout [BackupStudy]) async throws -> StudyResult {
        let uid = study.studyInstanceUID
        let node = configuration.destinationNodeID

        let local = try await step(.readingDatabase) { try await catalog.contents(ofStudy: uid) }
        leftOut = local.leftOut
        let count = local.instanceCount
        let inventory = try await step(.readingDatabase) {
            try Inventory(local.files, archive: configuration.archiveDirectory)
        }
        let manifest = inventory.manifest
        // What was last recorded tells which files changed since; that the
        // destination has the rest is known only from a confirmed record.
        let record = configuration.latest[uid]
        let isConfirmed = record?.isConfirmed == true
        let trustsPresence = isConfirmed && !isIncomplete
        var acceptedCounts = record?.acceptedCounts ?? [:]
        var isUncounted = false
        func result(_ outcome: StudyOutcome, bytes: Int64 = 0) -> StudyResult {
            var result = StudyResult(study: study, outcome: outcome, attempts: attempt, localInstanceCount: count)
            result.manifest = manifest.isEmpty ? nil : manifest
            result.acceptedCounts = acceptedCounts
            result.isUncounted = isUncounted
            result.leftOut = local.leftOut
            result.sentBytes = bytes
            return result
        }
        guard count > 0 else { return result(.skipped(.nothingToSend)) }
        let latest = isConfirmed ? record?.manifest : nil
        let full = configuration.baseline[uid].flatMap { $0.isConfirmed == true ? $0.manifest : nil }
        let baseline = configuration.mode == .differential ? full : latest
        let changes = inventory.changes(since: baseline, latest: latest)
        if !manifest.isEmpty {
            guard manifest.count == count else {
                throw BackupFailure(stage: .readingDatabase, message: L10n.string("failure.conflict"), isRetryable: false)
            }
            if configuration.mode != .full, manifest == baseline, manifest == latest {
                return result(.skipped(.unchangedSinceLastBackup))
            }
        } else if configuration.mode == .incremental, configuration.knownInstanceCounts[uid] == count {
            // Count-only catalogs (never the IsiX adapter).
            return result(.skipped(.unchangedSinceLastBackup))
        }

        var remoteStudy: RemotePresence?
        var remoteSeries: [String: RemotePresence]?
        let plan: StudyPlan
        let level = configuration.verification == .studyLevel && !isConfirmed ? .seriesLevel : configuration.verification
        switch level {
        case .none:
            plan = .sendStudy
        case .studyLevel:
            let matches = try await step(.queryingDestination) { try await transport.findStudies(studyInstanceUID: uid, on: node) }
            let presence = RemoteInventory.studyPresence(of: uid, in: matches)
            remoteStudy = presence
            plan = BackupPlanner.plan(local: local, studyPresence: presence, trustingPresence: trustsPresence)
        case .seriesLevel:
            let matches = try await step(.queryingDestination) { try await transport.findSeries(studyInstanceUID: uid, on: node) }
            let presence = RemoteInventory.seriesPresence(ofStudy: uid, in: matches)
            remoteSeries = presence
            plan = BackupPlanner.plan(local: local, seriesPresence: presence, accepted: acceptedCounts,
                                      trustingPresence: trustsPresence)
        }

        var request = SendRequest()
        var bytes: Int64 = 0
        if manifest.isEmpty {
            switch plan {
            case .skip(let reason): return result(.skipped(reason))
            case .sendStudy: request = SendRequest(studyInstanceUIDs: [uid])
            case .sendSeries(let series): request = SendRequest(seriesInstanceUIDs: series)
            }
        } else {
            let selected: [InstanceFile]
            if configuration.mode == .full {
                // A same-count edit must defeat a remote count match.
                let changed = record?.manifest.map { Set(inventory.changes(since: $0, latest: $0)) } ?? []
                switch plan {
                case .skip: selected = Array(changed)
                case .sendStudy: selected = inventory.files
                case .sendSeries(let ids):
                    let required = Set(ids)
                    selected = inventory.files.filter { required.contains($0.series) || changed.contains($0) }
                }
            } else {
                // If C-FIND no longer covers the last known set, repair that
                // study/series even when only one local file has changed.
                let prior = latest ?? [:]
                let priorCounts = Dictionary(grouping: prior.values, by: \.series).mapValues(\.count)
                let delta = Set(changes)
                selected = inventory.files.filter { file in
                    if delta.contains(file) { return true }
                    if let remoteStudy { return !remoteStudy.covers(prior.count, trustingPresence: trustsPresence) }
                    if let remoteSeries {
                        let expected = priorCounts[file.series] ?? 0
                        return !(remoteSeries[file.series] ?? .absent)
                            .covers(min(expected, acceptedCounts[file.series] ?? expected), trustingPresence: trustsPresence)
                    }
                    return false
                }
            }
            guard !selected.isEmpty else { return result(.skipped(.alreadyOnDestination)) }
            request.files = selected.map(\.url)
            bytes = selected.reduce(0) { $0 + (manifest[$1.sop]?.bytes ?? 0) }
        }
        await gate.wait()
        try Task.checkCancellation()
        let submission = request
        let outcome = try await step(.sending) { try await transport.send(submission, to: node) }
        if outcome.failed > 0 || outcome.sent == 0 || (!request.files.isEmpty && outcome.sent != request.files.count) {
            let expected = max(request.files.count, outcome.sent + outcome.failed)
            let reason = outcome.failureReason.flatMap { $0.isEmpty ? nil : $0 }
            throw BackupFailure(
                stage: .sending,
                message: reason ?? L10n.format("failure.partialSend", outcome.sent, expected),
                sentInstances: outcome.sent,
                failedInstances: expected - outcome.sent
            )
        }

        if configuration.verifyAfterSending {
            (acceptedCounts, isUncounted) = try await verify(local, level: level, sentInstances: outcome.sent)
        }
        if !manifest.isEmpty {
            let after = try await step(.verifying) { try Inventory(local.files) }
            guard after.manifest == manifest else {
                throw BackupFailure(stage: .verifying, message: L10n.string("failure.fileChanged"),
                                    sentInstances: outcome.sent, isRetryable: false)
            }
        }
        return result(.sent(instances: outcome.sent), bytes: bytes)
    }

    /// Checks that the destination holds the study it has just accepted, at the
    /// level it was compared at. Returns the lower counts it gives for some
    /// series, and whether it lists the study without counting its instances:
    /// it accepted every file, and cannot be asked for more.
    private nonisolated func verify(_ local: LocalStudyContents, level: VerificationMode, sentInstances: Int) async throws -> ([String: Int], isUncounted: Bool) {
        let uid = local.studyInstanceUID
        let node = configuration.destinationNodeID
        if level == .seriesLevel {
            let matches = try await step(.verifying) { try await transport.findSeries(studyInstanceUID: uid, on: node) }
            let remote = RemoteInventory.seriesPresence(ofStudy: uid, in: matches)
            let missing = BackupPlanner.missingSeries(local: local, seriesPresence: remote, trustingPresence: true)
            if missing.isEmpty {
                return ([:], local.series.contains { remote[$0.seriesInstanceUID] == .present(instances: nil) })
            }
            guard let accepted = BackupPlanner.acceptedCounts(of: missing, local: local, seriesPresence: remote) else {
                throw BackupFailure(stage: .verifying, message: L10n.format("failure.verifySeries", missing.count),
                                    sentInstances: sentInstances)
            }
            return (accepted, false)
        } else {
            let matches = try await step(.verifying) { try await transport.findStudies(studyInstanceUID: uid, on: node) }
            let presence = RemoteInventory.studyPresence(of: uid, in: matches)
            guard BackupPlanner.isComplete(local: local, studyPresence: presence, trustingPresence: true) else {
                let message: String
                if case .present(let count?) = presence {
                    message = L10n.format("failure.verifyCount", count, local.instanceCount)
                } else {
                    message = L10n.string("failure.verifyAbsent")
                }
                throw BackupFailure(stage: .verifying, message: message, sentInstances: sentInstances)
            }
            return ([:], presence == .present(instances: nil))
        }
    }

    /// Runs one step of a study, turning what it throws into a `BackupFailure` of that stage.
    private nonisolated func step<T: Sendable>(_ stage: BackupFailure.Stage, _ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            throw Self.failure(from: error, stage: stage)
        }
    }

    static func failure(from error: Error, stage: BackupFailure.Stage) -> BackupFailure {
        switch error {
        case let failure as BackupFailure:
            return failure
        case let service as BackupServiceError:
            return BackupFailure(stage: stage, message: service.detail,
                                 isRetryable: service.isRetryable, stopsRun: service.stopsRun, failsStudy: service.failsStudy,
                                 isNetwork: service.isNetwork)
        default:
            return BackupFailure(stage: stage, message: error.localizedDescription)
        }
    }
}

