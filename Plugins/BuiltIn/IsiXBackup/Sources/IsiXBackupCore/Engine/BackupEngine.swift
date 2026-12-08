import Foundation

/// The settings of one run.
public struct BackupConfiguration: Sendable {
    public var destinationNodeID: String
    public var verification: VerificationMode
    public var verifyAfterSending: Bool
    public var maxAttempts: Int
    public var maxConcurrentStudies: Int
    /// Incremental backup: skip a study whose local instance count equals the
    /// one in `knownInstanceCounts`.
    public var skipUnchanged: Bool
    /// What the history says the destination holds, by Study Instance UID.
    public var knownInstanceCounts: [String: Int]
    /// How long to wait before trying a study again, after its `attempt`-th failure.
    public var retryDelay: @Sendable (_ attempt: Int) -> Duration

    public init(destinationNodeID: String, settings: BackupSettings, knownInstanceCounts: [String: Int] = [:],
                retryDelay: @escaping @Sendable (_ attempt: Int) -> Duration = BackupConfiguration.exponentialDelay) {
        self.skipUnchanged = settings.skipUnchangedStudies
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
/// missing, and checks the destination afterwards (when asked to). A study that
/// fails is tried again, up to `maxAttempts` times, after a growing delay;
/// `maxConcurrentStudies` studies are processed at the same time.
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

    private var progress = BackupProgress(total: 0)
    private var hasRun = false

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
        eventSink.yield(.progress(progress))

        var results: [StudyResult] = []
        var stopReason: String?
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
                    record(result)
                    results.append(result)
                    if let failure = result.failure, failure.stopsRun, stopReason == nil {
                        stopReason = failure.message
                        group.cancelAll()
                    }
                }
                guard stopReason == nil, !Task.isCancelled, let study = pending.popFirst() else { continue }
                started(study)
                group.addTask { await self.process(study) }
            }
        }

        gate.openForGood()
        let report = BackupReport(
            destinationNodeID: configuration.destinationNodeID,
            startedAt: startedAt,
            finishedAt: Date(),
            totalStudies: studies.count,
            results: results,
            wasCancelled: Task.isCancelled && stopReason == nil,
            stopReason: stopReason
        )
        eventSink.finish()
        return report
    }

    private func started(_ study: BackupStudy) {
        progress.inProgress.append(study)
        eventSink.yield(.progress(progress))
    }

    private func record(_ result: StudyResult) {
        progress.inProgress.removeAll { $0.studyInstanceUID == result.study.studyInstanceUID }
        switch result.outcome {
        case .sent: progress.sent += 1
        case .skipped: progress.skipped += 1
        case .failed: progress.failed += 1
        }
        eventSink.yield(.studyFinished(result))
        eventSink.yield(.progress(progress))
    }

    // MARK: one study (off the actor)

    /// The result of `study`, or nil when the run was cancelled before the
    /// study finished an attempt.
    nonisolated func process(_ study: BackupStudy) async -> StudyResult? {
        var lastFailure = BackupFailure(stage: .readingDatabase, message: "")
        var attempts = 0
        for attempt in 1...configuration.maxAttempts {
            await gate.wait()
            if Task.isCancelled { return nil }
            attempts = attempt
            do {
                let (outcome, localCount) = try await backUp(study)
                return StudyResult(study: study, outcome: outcome, attempts: attempt, localInstanceCount: localCount)
            } catch is CancellationError {
                return nil
            } catch {
                lastFailure = Self.failure(from: error, stage: (error as? BackupFailure)?.stage ?? .sending)
            }
            guard lastFailure.isRetryable, !lastFailure.stopsRun, attempt < configuration.maxAttempts else { break }
            do {
                try await Task.sleep(for: configuration.retryDelay(attempt))
            } catch {
                return nil
            }
        }
        return StudyResult(study: study, outcome: .failed(lastFailure), attempts: attempts)
    }

    /// One attempt at `study`: its outcome, and the local instance count it read.
    private nonisolated func backUp(_ study: BackupStudy) async throws -> (StudyOutcome, Int) {
        let uid = study.studyInstanceUID
        let node = configuration.destinationNodeID

        let local = try await step(.readingDatabase) { try await catalog.contents(ofStudy: uid) }
        let count = local.instanceCount
        guard count > 0 else { return (.skipped(.nothingToSend), count) }
        if configuration.skipUnchanged, configuration.knownInstanceCounts[uid] == count {
            return (.skipped(.unchangedSinceLastBackup), count)
        }

        let plan: StudyPlan
        switch configuration.verification {
        case .none:
            plan = .sendStudy
        case .studyLevel:
            let matches = try await step(.queryingDestination) { try await transport.findStudies(studyInstanceUID: uid, on: node) }
            plan = BackupPlanner.plan(local: local, studyPresence: RemoteInventory.studyPresence(of: uid, in: matches))
        case .seriesLevel:
            let matches = try await step(.queryingDestination) { try await transport.findSeries(studyInstanceUID: uid, on: node) }
            plan = BackupPlanner.plan(local: local, seriesPresence: RemoteInventory.seriesPresence(ofStudy: uid, in: matches))
        }

        let request: SendRequest
        switch plan {
        case .skip(let reason): return (.skipped(reason), count)
        case .sendStudy: request = SendRequest(studyInstanceUIDs: [uid])
        case .sendSeries(let series): request = SendRequest(seriesInstanceUIDs: series)
        }

        let outcome = try await step(.sending) { try await transport.send(request, to: node) }
        if outcome.failed > 0 || outcome.sent == 0 {
            let reason = outcome.failureReason.flatMap { $0.isEmpty ? nil : $0 }
            throw BackupFailure(
                stage: .sending,
                message: reason ?? L10n.format("failure.partialSend", outcome.sent, outcome.sent + outcome.failed),
                sentInstances: outcome.sent,
                failedInstances: outcome.failed
            )
        }

        if configuration.verifyAfterSending {
            try await verify(local, sentInstances: outcome.sent)
        }
        return (.sent(instances: outcome.sent), count)
    }

    private nonisolated func verify(_ local: LocalStudyContents, sentInstances: Int) async throws {
        let uid = local.studyInstanceUID
        let node = configuration.destinationNodeID
        if configuration.verification == .seriesLevel {
            let matches = try await step(.verifying) { try await transport.findSeries(studyInstanceUID: uid, on: node) }
            let missing = BackupPlanner.missingSeries(local: local, seriesPresence: RemoteInventory.seriesPresence(ofStudy: uid, in: matches))
            guard missing.isEmpty else {
                throw BackupFailure(stage: .verifying, message: L10n.format("failure.verifySeries", missing.count),
                                    sentInstances: sentInstances)
            }
        } else {
            let matches = try await step(.verifying) { try await transport.findStudies(studyInstanceUID: uid, on: node) }
            let presence = RemoteInventory.studyPresence(of: uid, in: matches)
            guard BackupPlanner.isComplete(local: local, studyPresence: presence) else {
                let message: String
                if case .present(let count?) = presence {
                    message = L10n.format("failure.verifyCount", count, local.instanceCount)
                } else {
                    message = L10n.string("failure.verifyAbsent")
                }
                throw BackupFailure(stage: .verifying, message: message, sentInstances: sentInstances)
            }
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
                                 isRetryable: service.isRetryable, stopsRun: service.stopsRun)
        default:
            return BackupFailure(stage: stage, message: error.localizedDescription)
        }
    }
}

