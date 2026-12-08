import Foundation

/// How the plugin decides what the destination still needs.
public enum VerificationMode: String, Codable, Sendable, CaseIterable {
    /// Sends every study, without asking the destination first.
    case none
    /// Asks the destination for the study (C-FIND, study level) and skips it when
    /// the destination already holds at least as many instances as the local study.
    case studyLevel
    /// Asks the destination for the study's series (C-FIND, series level) and
    /// sends only the series it lacks or holds fewer instances of.
    case seriesLevel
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
    /// Incremental backup: a study whose local instance count has not changed
    /// since it was last backed up to the destination is skipped without
    /// asking the destination.
    public var skipUnchangedStudies: Bool
    /// The daily automatic backup of all studies.
    public var schedule: BackupSchedule

    public static let attemptsRange = 1...10
    public static let concurrencyRange = 1...4

    public init(
        destinationNodeID: String? = nil,
        verification: VerificationMode = .studyLevel,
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
        self.skipUnchangedStudies = skipUnchangedStudies
        self.schedule = schedule
    }

    /// Whether these settings need the destination to answer C-FIND queries.
    public var needsQuery: Bool {
        verification != .none || verifyAfterSending
    }

    private enum CodingKeys: String, CodingKey {
        case destinationNodeID, verification, verifyAfterSending, maxAttempts, maxConcurrentStudies
        case skipUnchangedStudies, schedule
    }

    /// Reads settings written by any version of the plugin: a missing or unknown
    /// value takes its default, and numbers are brought back into their range.
    public init(from decoder: Decoder) throws {
        let defaults = BackupSettings()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let destination = try container.decodeIfPresent(String.self, forKey: .destinationNodeID)
        let verificationName = try container.decodeIfPresent(String.self, forKey: .verification)
        self.init(
            destinationNodeID: destination?.isEmpty == false ? destination : nil,
            verification: verificationName.flatMap(VerificationMode.init(rawValue:)) ?? defaults.verification,
            verifyAfterSending: try container.decodeIfPresent(Bool.self, forKey: .verifyAfterSending) ?? defaults.verifyAfterSending,
            maxAttempts: try container.decodeIfPresent(Int.self, forKey: .maxAttempts) ?? defaults.maxAttempts,
            maxConcurrentStudies: try container.decodeIfPresent(Int.self, forKey: .maxConcurrentStudies) ?? defaults.maxConcurrentStudies,
            skipUnchangedStudies: try container.decodeIfPresent(Bool.self, forKey: .skipUnchangedStudies) ?? defaults.skipUnchangedStudies,
            schedule: (try? container.decodeIfPresent(BackupSchedule.self, forKey: .schedule)) ?? defaults.schedule
        )
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
