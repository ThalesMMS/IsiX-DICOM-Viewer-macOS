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

/// What was backed up where: per destination, the studies the destination was
/// last known to hold completely, and a summary of the recent runs.
///
/// Stored as JSON (`BackupHistoryStore`): plain `Codable` values, no keyed
/// archiving, so reading a tampered file can only fail to decode, never
/// instantiate unexpected classes.
public struct BackupHistory: Codable, Equatable, Sendable {
    /// A study the destination held completely at `date`.
    public struct StudyRecord: Codable, Equatable, Sendable {
        public var date: Date
        /// The local instances the study had then.
        public var instanceCount: Int
        public var manifest: InstanceManifest?
        /// Whether each series was found on the destination, or sent to it.
        /// Earlier versions recorded a study as soon as the destination had as
        /// many images of it, whichever they were, and leave this out. False
        /// after a send that stopped halfway: the manifest is then the last one
        /// the destination had whole, which still tells the files changed since.
        public var isConfirmed: Bool?
        /// Series the destination counts lower than the local database, though
        /// it accepted every file.
        public var acceptedCounts: [String: Int]?

        public init(date: Date, instanceCount: Int) {
            self.date = date
            self.instanceCount = instanceCount
        }
    }

    /// The summary of one run.
    public struct RunRecord: Codable, Equatable, Sendable {
        public var destinationNodeID: String
        /// The local database it was of; earlier versions did not say.
        public var databaseName: String?
        public var startedAt: Date
        public var finishedAt: Date
        public var status: String
        public var totalStudies: Int
        public var sent: Int
        public var skipped: Int
        public var failed: Int
        public var wasScheduled: Bool
    }

    public static let maximumRuns = 50

    /// Destination id → Study Instance UID → record.
    public var studies: [String: [String: StudyRecord]]
    public var fullBackups: [String: [String: StudyRecord]] = [:]
    /// The most recent runs, newest last.
    public var runs: [RunRecord]

    public init(studies: [String: [String: StudyRecord]] = [:], runs: [RunRecord] = []) {
        self.studies = studies
        self.runs = runs
    }

    private enum CodingKeys: String, CodingKey { case studies, runs, fullBackups }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        studies = try container.decodeIfPresent([String: [String: StudyRecord]].self, forKey: .studies) ?? [:]
        fullBackups = try container.decodeIfPresent([String: [String: StudyRecord]].self, forKey: .fullBackups) ?? [:]
        runs = try container.decodeIfPresent([RunRecord].self, forKey: .runs) ?? []
    }

    /// The instance counts of the studies confirmed on `destinationNodeID`, by Study Instance UID.
    public func knownInstanceCounts(for destinationNodeID: String) -> [String: Int] {
        (studies[destinationNodeID] ?? [:]).filter { $0.value.isConfirmed == true }.mapValues(\.instanceCount)
    }

    public func lastRun(to destinationNodeID: String? = nil) -> RunRecord? {
        guard let destinationNodeID else { return runs.last }
        return runs.last { $0.destinationNodeID == destinationNodeID }
    }

    /// Adds what the backup of one study learnt: a study sent or found complete
    /// on the destination is recorded with its local instance count; a study
    /// left halfway is no longer confirmed, so the next run looks at it again. A
    /// failure that sent nothing changes nothing. Recording a result again
    /// changes nothing either. Answers whether there was something to record.
    @discardableResult
    public mutating func record(_ result: StudyResult, to destinationNodeID: String) -> Bool {
        let uid = result.study.studyInstanceUID
        switch result.outcome {
        case .sent, .skipped(.alreadyOnDestination):
            guard let count = result.localInstanceCount else { return false }
            var record = StudyRecord(date: result.finishedAt, instanceCount: count)
            record.manifest = result.manifest
            record.isConfirmed = true
            record.acceptedCounts = result.acceptedCounts.isEmpty ? nil : result.acceptedCounts
            studies[destinationNodeID, default: [:]][uid] = record
        case .skipped(.nothingToSend):
            studies[destinationNodeID]?[uid] = nil
        case .failed where result.isIncomplete:
            studies[destinationNodeID]?[uid]?.isConfirmed = false
        case .skipped(.unchangedSinceLastBackup), .failed:
            return false
        }
        return true
    }

    /// Adds what `report` learnt, of each study and as a run. The studies may
    /// have been recorded already, as they finished.
    public mutating func record(_ report: BackupReport, scheduled: Bool, fullDatabaseBackup: Bool = false) {
        for result in report.results { record(result, to: report.destinationNodeID) }
        let known = studies[report.destinationNodeID] ?? [:]
        studies[report.destinationNodeID] = known
        if fullDatabaseBackup, report.status == .succeeded, report.notProcessedCount == 0 {
            let included = Set(report.results.map { $0.study.studyInstanceUID })
            fullBackups[report.destinationNodeID] = known.filter { included.contains($0.key) }
        }
        runs.append(RunRecord(
            destinationNodeID: report.destinationNodeID, databaseName: report.databaseName, startedAt: report.startedAt, finishedAt: report.finishedAt,
            status: report.status.rawValue, totalStudies: report.totalStudies, sent: report.sentCount,
            skipped: report.skippedCount, failed: report.failures.count, wasScheduled: scheduled
        ))
        if runs.count > Self.maximumRuns {
            runs.removeFirst(runs.count - Self.maximumRuns)
        }
    }

    /// Forgets what was recorded for `destinationNodeID`: the next incremental
    /// run checks every study again.
    public mutating func forget(destinationNodeID: String) {
        studies[destinationNodeID] = nil
        fullBackups[destinationNodeID] = nil
    }
}
