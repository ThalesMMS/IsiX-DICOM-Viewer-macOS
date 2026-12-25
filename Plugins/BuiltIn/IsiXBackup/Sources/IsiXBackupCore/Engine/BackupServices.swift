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
    /// The plugin is not allowed to do this (a capability is missing), was
    /// deactivated, or IsiX has DICOM sending turned off. Every following study would fail the same way.
    case notPermitted(String)
    /// The user selected another local database: the studies of the run are not
    /// in it. The run ends, and the studies it did not reach stay as they were.
    case databaseChanged(String)
    /// A study, series or image is not in the local database.
    case notFound(String)
    /// The local database could not be read.
    case database(String)
    /// The association or the transfer failed; trying again may succeed. When
    /// it happens to several studies in a row, the run ends.
    case network(String)
    /// The request was refused as invalid.
    case invalid(String)

    /// Whether the run should stop: nothing that follows can succeed.
    public var stopsRun: Bool {
        switch self {
        case .destinationUnavailable, .notPermitted, .databaseChanged: true
        case .notFound, .database, .network, .invalid: false
        }
    }

    /// Whether the destination could not be reached or did not answer.
    public var isNetwork: Bool {
        if case .network = self { true } else { false }
    }

    /// Whether trying the same study again may succeed.
    public var isRetryable: Bool {
        switch self {
        case .network, .database: true
        case .destinationUnavailable, .notPermitted, .databaseChanged, .notFound, .invalid: false
        }
    }

    /// Whether the study being processed failed. It did not when its database
    /// was put aside: nothing was tried.
    public var failsStudy: Bool {
        if case .databaseChanged = self { false } else { true }
    }

    public var detail: String {
        switch self {
        case .destinationUnavailable(let text), .notPermitted(let text), .databaseChanged(let text), .notFound(let text),
             .database(let text), .network(let text), .invalid(let text):
            text
        }
    }
}
