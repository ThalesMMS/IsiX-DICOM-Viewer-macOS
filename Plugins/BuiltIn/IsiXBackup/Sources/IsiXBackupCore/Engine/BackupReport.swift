import Foundation

/// Why a study could not be backed up.
public struct BackupFailure: Error, Sendable, Equatable {
    public enum Stage: String, Sendable, Equatable, Codable {
        case readingDatabase
        case queryingDestination
        case sending
        case verifying
    }

    public var stage: Stage
    /// What went wrong, as the database or the destination said it.
    public var message: String
    /// Instances the destination accepted before the failure.
    public var sentInstances: Int
    /// Instances the destination refused or that could not be sent.
    public var failedInstances: Int
    /// Whether trying again may succeed.
    public var isRetryable: Bool
    /// Whether the run must stop: no other study can succeed either.
    public var stopsRun: Bool

    public init(stage: Stage, message: String, sentInstances: Int = 0, failedInstances: Int = 0,
                isRetryable: Bool = true, stopsRun: Bool = false) {
        self.stage = stage
        self.message = message
        self.sentInstances = sentInstances
        self.failedInstances = failedInstances
        self.isRetryable = isRetryable
        self.stopsRun = stopsRun
    }
}

/// How one study ended.
public enum StudyOutcome: Sendable, Equatable {
    /// Sent; `instances` is how many the destination accepted.
    case sent(instances: Int)
    case skipped(SkipReason)
    case failed(BackupFailure)
}

public struct StudyResult: Sendable, Equatable {
    public var study: BackupStudy
    public var outcome: StudyOutcome
    /// How many times the study was tried.
    public var attempts: Int
    public var finishedAt: Date
    /// The local instances of the study, when the database could be read.
    public var localInstanceCount: Int?

    public init(study: BackupStudy, outcome: StudyOutcome, attempts: Int, finishedAt: Date = Date(),
                localInstanceCount: Int? = nil) {
        self.study = study
        self.outcome = outcome
        self.attempts = attempts
        self.finishedAt = finishedAt
        self.localInstanceCount = localInstanceCount
    }

    public var failure: BackupFailure? {
        if case .failed(let failure) = outcome { return failure }
        return nil
    }
}

/// Where a run stands, sent with each change.
public struct BackupProgress: Sendable, Equatable {
    public var total: Int
    public var sent: Int = 0
    public var skipped: Int = 0
    public var failed: Int = 0
    /// The studies being processed now.
    public var inProgress: [BackupStudy] = []
    public var isPaused = false

    public init(total: Int) {
        self.total = total
    }

    public var finished: Int { sent + skipped + failed }

    public var fractionCompleted: Double {
        total == 0 ? 1 : Double(finished) / Double(total)
    }
}

/// The end of a run: what happened to each study it processed.
public struct BackupReport: Sendable, Equatable {
    public enum Status: String, Sendable, Equatable {
        case succeeded
        case finishedWithFailures
        case cancelled
        /// The run stopped early because no study could succeed (see `stopReason`).
        case stopped
    }

    public var destinationNodeID: String
    public var startedAt: Date
    public var finishedAt: Date
    public var totalStudies: Int
    public var results: [StudyResult]
    public var wasCancelled: Bool
    /// Why the run stopped early, when it did.
    public var stopReason: String?

    public init(destinationNodeID: String, startedAt: Date, finishedAt: Date, totalStudies: Int,
                results: [StudyResult], wasCancelled: Bool, stopReason: String? = nil) {
        self.destinationNodeID = destinationNodeID
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.totalStudies = totalStudies
        self.results = results
        self.wasCancelled = wasCancelled
        self.stopReason = stopReason
    }

    public var sentCount: Int { results.filter { if case .sent = $0.outcome { true } else { false } }.count }
    public var skippedCount: Int { results.filter { if case .skipped = $0.outcome { true } else { false } }.count }
    public var failures: [StudyResult] { results.filter { $0.failure != nil } }
    /// Studies the run never finished, because it was cancelled or stopped.
    public var notProcessedCount: Int { max(0, totalStudies - results.count) }

    public var status: Status {
        if stopReason != nil { return .stopped }
        if wasCancelled { return .cancelled }
        return failures.isEmpty ? .succeeded : .finishedWithFailures
    }
}
