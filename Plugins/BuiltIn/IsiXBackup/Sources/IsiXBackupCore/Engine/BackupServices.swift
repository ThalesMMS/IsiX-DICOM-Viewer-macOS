import Foundation

/// Reads what the local database holds of a study.
///
/// The plugin implements it with `IsiXDatabase` (`database.read`); tests with a fake.
public protocol BackupCatalog: Sendable {
    func contents(ofStudy studyInstanceUID: String) async throws -> LocalStudyContents
}

/// Sends to and queries the destination node.
///
/// The plugin implements it with `IsiXNetwork` (`network.send`, `network.query`):
/// the application opens the associations with the node's own settings.
public protocol BackupTransport: Sendable {
    func send(_ request: SendRequest, to nodeID: String) async throws -> SendOutcome
    /// C-FIND at the study level for one Study Instance UID.
    func findStudies(studyInstanceUID: String, on nodeID: String) async throws -> [QueryMatch]
    /// C-FIND at the series level for the series of one study.
    func findSeries(studyInstanceUID: String, on nodeID: String) async throws -> [QueryMatch]
}

/// The errors a `BackupCatalog` or `BackupTransport` throws.
public enum BackupServiceError: Error, Sendable, Equatable {
    /// The destination is not configured, is turned off, or lacks Send or
    /// Query/Retrieve. Every following study would fail the same way.
    case destinationUnavailable(String)
    /// The plugin is not allowed to do this (a capability is missing) or was
    /// deactivated. Every following study would fail the same way.
    case notPermitted(String)
    /// A study, series or image is not in the local database.
    case notFound(String)
    /// The local database could not be read.
    case database(String)
    /// The association or the transfer failed; trying again may succeed.
    case network(String)
    /// The request was refused as invalid.
    case invalid(String)

    /// Whether the run should stop: nothing that follows can succeed.
    public var stopsRun: Bool {
        switch self {
        case .destinationUnavailable, .notPermitted: true
        case .notFound, .database, .network, .invalid: false
        }
    }

    /// Whether trying the same study again may succeed.
    public var isRetryable: Bool {
        switch self {
        case .network, .database: true
        case .destinationUnavailable, .notPermitted, .notFound, .invalid: false
        }
    }

    public var detail: String {
        switch self {
        case .destinationUnavailable(let text), .notPermitted(let text), .notFound(let text),
             .database(let text), .network(let text), .invalid(let text):
            text
        }
    }
}
