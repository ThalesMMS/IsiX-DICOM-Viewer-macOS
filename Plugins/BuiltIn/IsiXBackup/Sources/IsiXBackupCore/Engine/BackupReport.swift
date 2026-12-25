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
    /// False when the run ended before the study could be tried: it counts as
    /// not processed.
    public var failsStudy: Bool
    /// The destination could not be reached or did not answer: it may be so
    /// for the other studies too.
    public var isNetwork: Bool

    public init(stage: Stage, message: String, sentInstances: Int = 0, failedInstances: Int = 0,
                isRetryable: Bool = true, stopsRun: Bool = false, failsStudy: Bool = true, isNetwork: Bool = false) {
        self.stage = stage
        self.message = message
        self.sentInstances = sentInstances
        self.failedInstances = failedInstances
        self.isRetryable = isRetryable
        self.stopsRun = stopsRun
        self.failsStudy = failsStudy
        self.isNetwork = isNetwork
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
    public var manifest: InstanceManifest?
    /// Series the destination counts lower than the local database, though it
    /// accepted every file (`BackupPlanner.acceptedCounts`).
    public var acceptedCounts: [String: Int] = [:]
    public var sentBytes: Int64 = 0
    /// The destination accepted every file and lists the study, but does not
    /// say how many instances it has.
    public var isUncounted = false
    /// A send of the study stopped halfway, and none completed it since.
    public var isIncomplete = false
    /// Studies of the run with the UIDs of this one, which was taken in their
    /// place (`LocalStudyContents.init(joining:)`).
    public var leftOut: [BackupStudy] = []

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
    public var sentBytes: Int64 = 0
    public var sentInstances = 0
    public var startedAt = Date()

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
    /// The name of the local database the studies were read from.
    public var databaseName: String?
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
    /// Studies accepted in full whose count the destination did not give.
    public var uncountedCount: Int { results.filter(\.isUncounted).count }
    /// Studies not backed up because another one of the run has their UIDs.
    public var leftOutCount: Int { results.reduce(0) { $0 + $1.leftOut.count } }
    public var failures: [StudyResult] { results.filter { $0.failure != nil } }
    /// Studies the run never finished, because it was cancelled or stopped.
    public var notProcessedCount: Int { max(0, totalStudies - results.count) }

    public var status: Status {
        if stopReason != nil { return .stopped }
        if wasCancelled { return .cancelled }
        return failures.isEmpty ? .succeeded : .finishedWithFailures
    }
}
