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

/// Why a study was not sent.
public enum SkipReason: String, Sendable, Equatable, Codable {
    /// The destination counts as many instances as the local study, or more,
    /// and nothing changed here since they were last backed up. Its answers
    /// give counts only, which is what the exported report says.
    case alreadyOnDestination = "destinationHasAsManyImages"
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
/// Some nodes answer without instance counts. Presence alone cannot establish
/// completeness then: a send that stopped halfway leaves the study present too.
/// `trustingPresence` takes it as complete, for a study the node is recorded to
/// have accepted in full, or has just accepted.
public enum BackupPlanner {
    public static func plan(local: LocalStudyContents, studyPresence presence: RemotePresence,
                            trustingPresence: Bool = false) -> StudyPlan {
        guard local.instanceCount > 0 else { return .skip(.nothingToSend) }
        return isComplete(local: local, studyPresence: presence, trustingPresence: trustingPresence)
            ? .skip(.alreadyOnDestination) : .sendStudy
    }

    public static func plan(local: LocalStudyContents, seriesPresence remote: [String: RemotePresence],
                            accepted: [String: Int] = [:], trustingPresence: Bool = false) -> StudyPlan {
        guard local.instanceCount > 0 else { return .skip(.nothingToSend) }
        let missing = missingSeries(local: local, seriesPresence: remote, accepted: accepted, trustingPresence: trustingPresence)
        let sendable = local.series.filter { $0.instanceCount > 0 }
        if missing.isEmpty { return .skip(.alreadyOnDestination) }
        if missing.count == sendable.count { return .sendStudy }
        return .sendSeries(missing)
    }

    /// Whether the destination holds the whole study.
    public static func isComplete(local: LocalStudyContents, studyPresence presence: RemotePresence,
                                  trustingPresence: Bool = false) -> Bool {
        switch presence {
        case .absent: false
        case .present(nil): trustingPresence
        case .present(let remote?): remote >= local.instanceCount
        }
    }

    /// The local series, with instances to send, that the destination lacks
    /// or holds fewer instances of, in local order. `accepted` has the lower
    /// counts the destination gave for some series once it had accepted every
    /// file (see `acceptedCounts`): those series lack nothing at that count.
    public static func missingSeries(local: LocalStudyContents, seriesPresence remote: [String: RemotePresence],
                                     accepted: [String: Int] = [:], trustingPresence: Bool = false) -> [String] {
        local.series.compactMap { series in
            guard series.instanceCount > 0 else { return nil }
            switch remote[series.seriesInstanceUID] ?? .absent {
            case .absent: return series.seriesInstanceUID
            case .present(nil): return trustingPresence ? nil : series.seriesInstanceUID
            case .present(let count?):
                let expected = min(series.instanceCount, accepted[series.seriesInstanceUID] ?? series.instanceCount)
                return count >= expected ? nil : series.seriesInstanceUID
            }
        }
    }

    /// The counts of the `short` series, when they are explained by how the
    /// local database groups images: it may keep the localizers of several
    /// DICOM series as one, which the destination counts under their own
    /// UIDs. Only for a study whose files the destination has just accepted;
    /// nil when a series is absent, or the destination counts fewer instances
    /// in all its series than the local study has.
    static func acceptedCounts(of short: [String], local: LocalStudyContents, seriesPresence remote: [String: RemotePresence]) -> [String: Int]? {
        var counts: [String: Int] = [:], total = 0
        for (uid, presence) in remote {
            guard case .present(let count?) = presence else { continue }
            counts[uid] = count
            total += count
        }
        let accepted = counts.filter { short.contains($0.key) && $0.value > 0 }
        return accepted.count == short.count && total >= local.instanceCount ? accepted : nil
    }
}
