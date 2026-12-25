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

/// How the plugin decides what the destination still needs.
public enum VerificationMode: String, Codable, Sendable, CaseIterable {
    /// Sends every study, without asking the destination first.
    case none
    /// Asks the destination for the study (C-FIND, study level) and skips it when
    /// the destination holds at least as many instances as the local study. A
    /// study the history does not have as confirmed there is compared by
    /// series first: the count alone cannot tell which series it has.
    case studyLevel
    /// Asks the destination for the study's series (C-FIND, series level) and
    /// sends only the series it lacks or holds fewer instances of. The default.
    case seriesLevel
}

public enum BackupMode: String, CaseIterable, Codable, Sendable {
    case full, incremental, differential
}

/// What the user chooses in the backup window. Stored as JSON in the plugin's
/// own folder (see `BackupSettingsStore`).
public struct BackupSettings: Codable, Equatable, Sendable {
    /// The `id` (`AETITLE@host:port`) of the IsiX Locations node to back up to.
    public var destinationNodeID: String?
    public var verification: VerificationMode
    /// Queries the destination after sending a study and fails the study if
    /// the destination does not hold every instance that was sent.
    public var verifyAfterSending: Bool
    /// How many times a study is tried before it is reported as failed.
    public var maxAttempts: Int
    /// How many studies are sent at the same time.
    public var maxConcurrentStudies: Int
    public var mode: BackupMode = .full
    public var compressedCopies = false
    public var skipUnchangedStudies: Bool {
        get { mode == .incremental }
        set { mode = newValue ? .incremental : .full }
    }
    public var schedule: BackupSchedule
    /// The local database the automatic backup is of: the one selected when it
    /// was turned on.
    public private(set) var scheduledDatabase: BackupSource?
    /// Until when the automatic backup is made; nil until it is first counted.
    public private(set) var scheduleCover: ScheduleCover?

    public static let attemptsRange = 1...10
    public static let concurrencyRange = 1...4

    public init(
        destinationNodeID: String? = nil,
        verification: VerificationMode = .seriesLevel,
        verifyAfterSending: Bool = true,
        maxAttempts: Int = 3,
        maxConcurrentStudies: Int = 2,
        skipUnchangedStudies: Bool = false,
        schedule: BackupSchedule = BackupSchedule()
    ) {
        self.destinationNodeID = destinationNodeID
        self.verification = verification
        self.verifyAfterSending = verifyAfterSending
        self.maxAttempts = maxAttempts.clamped(to: Self.attemptsRange)
        self.maxConcurrentStudies = maxConcurrentStudies.clamped(to: Self.concurrencyRange)
        self.mode = skipUnchangedStudies ? .incremental : .full
        self.schedule = schedule
    }

    /// Whether these settings need the destination to answer C-FIND queries.
    public var needsQuery: Bool {
        verification != .none || verifyAfterSending
    }

    private enum CodingKeys: String, CodingKey {
        case destinationNodeID, verification, verifyAfterSending, maxAttempts, maxConcurrentStudies
        case mode, compressedCopies, schedule, scheduledDatabase, scheduleCover, format
    }

    /// 2 since the default compares series.
    private var format = 2

    /// Ties the automatic backup to `selected`, the local database in use, when
    /// it was just turned on: `former` had it off. An automatic backup set
    /// before there was a database to keep is of the application's own one,
    /// and takes it as soon as that one is selected.
    public mutating func tieSchedule(to selected: BackupSource, isDefault: Bool, former: BackupSettings) {
        guard schedule.isEnabled else { return }
        if !former.schedule.isEnabled || (scheduledDatabase == nil && isDefault) { scheduledDatabase = selected }
    }

    /// The automatic backup started at `date`, or is counted from then on.
    public mutating func coverSchedule(until date: Date, timeZone: TimeZone = .current) {
        scheduleCover = ScheduleCover(until: date, in: timeZone)
    }

    /// The last time the automatic backup was due and did not start, with IsiX
    /// closed or the Mac asleep; nil when it is off or nothing is missing. Of
    /// several times missed it is the last: one backup makes up for them all.
    public func missedRun(at now: Date, calendar: Calendar = .current) -> Date? {
        guard schedule.isEnabled, let cover = scheduleCover?.date(in: calendar.timeZone), cover < now else { return nil }
        return schedule.lastRun(after: cover, upTo: now, calendar: calendar)
    }

    /// Reads settings written by any version of the plugin: a missing or unknown
    /// value takes its default, and numbers are brought back into their range.
    /// Settings of format 1 had the comparison by study as the default, stored
    /// like a choice: they take the present default once.
    public init(from decoder: Decoder) throws {
        enum Legacy: CodingKey { case skipUnchangedStudies }
        let legacy = try decoder.container(keyedBy: Legacy.self)
        let defaults = BackupSettings()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let destination = try container.decodeIfPresent(String.self, forKey: .destinationNodeID)
        let stored = try container.decodeIfPresent(String.self, forKey: .verification).flatMap(VerificationMode.init(rawValue:))
        let isFormer = try container.decodeIfPresent(Int.self, forKey: .format) ?? 1 < 2
        self.init(
            destinationNodeID: destination?.isEmpty == false ? destination : nil,
            verification: isFormer && stored == .studyLevel ? defaults.verification : stored ?? defaults.verification,
            verifyAfterSending: try container.decodeIfPresent(Bool.self, forKey: .verifyAfterSending) ?? defaults.verifyAfterSending,
            maxAttempts: try container.decodeIfPresent(Int.self, forKey: .maxAttempts) ?? defaults.maxAttempts,
            maxConcurrentStudies: try container.decodeIfPresent(Int.self, forKey: .maxConcurrentStudies) ?? defaults.maxConcurrentStudies,
            skipUnchangedStudies: try legacy.decodeIfPresent(Bool.self, forKey: .skipUnchangedStudies) ?? defaults.skipUnchangedStudies,
            schedule: (try? container.decodeIfPresent(BackupSchedule.self, forKey: .schedule)) ?? defaults.schedule
        )
        if let saved = try container.decodeIfPresent(String.self, forKey: .mode) {
            mode = BackupMode(rawValue: saved) ?? .full
        }
        compressedCopies = try container.decodeIfPresent(Bool.self, forKey: .compressedCopies) ?? false
        scheduledDatabase = try? container.decodeIfPresent(BackupSource.self, forKey: .scheduledDatabase)
        scheduleCover = try? container.decodeIfPresent(ScheduleCover.self, forKey: .scheduleCover)
    }
}

/// The saved destination in the menu of the window, which lists the nodes a
/// backup can go to now.
public enum DestinationSelection: Equatable, Sendable {
    /// The node at this position of the list.
    case listed(Int)
    /// A node the list does not have: changed or deleted in Locations, or with
    /// its Send off. The menu shows it as such, and never another in its place.
    case missing(String)
    case nothing

    public init(saved: String?, among destinations: [BackupDestination]) {
        guard let saved else { self = .nothing; return }
        self = destinations.firstIndex { $0.id == saved }.map(Self.listed) ?? .missing(saved)
    }

    /// The destination to save when a control of the window changes: the node
    /// chosen, only when the menu of destinations is the one that changed. Any
    /// other control leaves the saved one, whatever the menu shows.
    public static func saved(_ saved: String?, chosen: String?, inDestinationMenu: Bool) -> String? {
        inDestinationMenu ? chosen ?? saved : saved
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
