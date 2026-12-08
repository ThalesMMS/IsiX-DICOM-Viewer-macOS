import Foundation

/// Why a study was not sent.
public enum SkipReason: String, Sendable, Equatable, Codable {
    /// The destination already holds every instance of the study.
    case alreadyOnDestination
    /// The local study has no instance whose file is in the database.
    case nothingToSend
    /// The study has as many instances as when it was last backed up to this
    /// destination (incremental backup): the destination is not asked again.
    case unchangedSinceLastBackup
}

/// What to do with a study.
public enum StudyPlan: Sendable, Equatable {
    case skip(SkipReason)
    case sendStudy
    /// Send only these series: the destination lacks them or some of their instances.
    case sendSeries([String])
}

/// Decides what to send, and whether a send is complete, from the local
/// contents of a study and the answers of the destination.
///
/// A node that answers without instance counts is trusted on presence alone:
/// the study (or series) is considered complete, as the count cannot be
/// compared.
public enum BackupPlanner {
    public static func plan(local: LocalStudyContents, studyPresence presence: RemotePresence) -> StudyPlan {
        guard local.instanceCount > 0 else { return .skip(.nothingToSend) }
        return isComplete(local: local, studyPresence: presence) ? .skip(.alreadyOnDestination) : .sendStudy
    }

    public static func plan(local: LocalStudyContents, seriesPresence remote: [String: RemotePresence]) -> StudyPlan {
        guard local.instanceCount > 0 else { return .skip(.nothingToSend) }
        let missing = missingSeries(local: local, seriesPresence: remote)
        let sendable = local.series.filter { $0.instanceCount > 0 }
        if missing.isEmpty { return .skip(.alreadyOnDestination) }
        if missing.count == sendable.count { return .sendStudy }
        return .sendSeries(missing)
    }

    /// Whether the destination holds the whole study.
    public static func isComplete(local: LocalStudyContents, studyPresence presence: RemotePresence) -> Bool {
        switch presence {
        case .absent: false
        case .present(nil): true
        case .present(let remote?): remote >= local.instanceCount
        }
    }

    /// The local series, with instances to send, that the destination lacks
    /// or holds fewer instances of, in local order.
    public static func missingSeries(local: LocalStudyContents, seriesPresence remote: [String: RemotePresence]) -> [String] {
        local.series.compactMap { series in
            guard series.instanceCount > 0 else { return nil }
            switch remote[series.seriesInstanceUID] ?? .absent {
            case .absent: return series.seriesInstanceUID
            case .present(nil): return nil
            case .present(let count?): return count >= series.instanceCount ? nil : series.seriesInstanceUID
            }
        }
    }
}
