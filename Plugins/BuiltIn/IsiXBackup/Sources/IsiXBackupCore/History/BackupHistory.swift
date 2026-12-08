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

        public init(date: Date, instanceCount: Int) {
            self.date = date
            self.instanceCount = instanceCount
        }
    }

    /// The summary of one run.
    public struct RunRecord: Codable, Equatable, Sendable {
        public var destinationNodeID: String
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
    /// The most recent runs, newest last.
    public var runs: [RunRecord]

    public init(studies: [String: [String: StudyRecord]] = [:], runs: [RunRecord] = []) {
        self.studies = studies
        self.runs = runs
    }

    private enum CodingKeys: String, CodingKey { case studies, runs }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        studies = try container.decodeIfPresent([String: [String: StudyRecord]].self, forKey: .studies) ?? [:]
        runs = try container.decodeIfPresent([RunRecord].self, forKey: .runs) ?? []
    }

    /// The instance counts recorded for `destinationNodeID`, by Study Instance UID.
    public func knownInstanceCounts(for destinationNodeID: String) -> [String: Int] {
        (studies[destinationNodeID] ?? [:]).mapValues(\.instanceCount)
    }

    public func lastRun(to destinationNodeID: String? = nil) -> RunRecord? {
        guard let destinationNodeID else { return runs.last }
        return runs.last { $0.destinationNodeID == destinationNodeID }
    }

    /// Adds what `report` learnt: studies sent or found complete on the
    /// destination are recorded with their local instance count; a study that
    /// failed is forgotten, so the next incremental run looks at it again.
    public mutating func record(_ report: BackupReport, scheduled: Bool) {
        var known = studies[report.destinationNodeID] ?? [:]
        for result in report.results {
            let uid = result.study.studyInstanceUID
            switch result.outcome {
            case .sent, .skipped(.alreadyOnDestination):
                if let count = result.localInstanceCount {
                    known[uid] = StudyRecord(date: result.finishedAt, instanceCount: count)
                }
            case .skipped(.unchangedSinceLastBackup):
                break
            case .skipped(.nothingToSend):
                known[uid] = nil
            case .failed:
                known[uid] = nil
            }
        }
        studies[report.destinationNodeID] = known
        runs.append(RunRecord(
            destinationNodeID: report.destinationNodeID, startedAt: report.startedAt, finishedAt: report.finishedAt,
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
    }
}
