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

/// Why a run cannot start. Shown to the user as it is.
public enum BackupSetupError: LocalizedError, Equatable, Sendable {
    /// No destination was chosen.
    case noDestination
    /// The chosen destination is no longer among the nodes of Locations.
    case destinationNotFound(String)
    /// The destination does not have Send on in Locations.
    case destinationCannotSend(String)
    /// Verification needs Query/Retrieve, which the destination does not have on.
    case destinationCannotQuery(String)
    /// There is nothing to back up.
    case noStudies
    /// A run is already going on.
    case alreadyRunning
    /// The automatic backup is of the first database, and the second one is selected.
    case scheduledForAnotherDatabase(scheduled: String, selected: String)
    /// The automatic backup was set before it was tied to a database, and the
    /// selected one is not the application's own.
    case scheduleHasNoDatabase(selected: String)

    public var errorDescription: String? {
        switch self {
        case .noDestination: L10n.string("setup.noDestination")
        case .destinationNotFound(let id): L10n.format("setup.destinationNotFound", id)
        case .destinationCannotSend(let name): L10n.format("setup.destinationCannotSend", name)
        case .destinationCannotQuery(let name): L10n.format("setup.destinationCannotQuery", name)
        case .noStudies: L10n.string("setup.noStudies")
        case .alreadyRunning: L10n.string("setup.alreadyRunning")
        case .scheduledForAnotherDatabase(let scheduled, let selected): L10n.format("setup.scheduledForAnotherDatabase", scheduled, selected)
        case .scheduleHasNoDatabase(let selected): L10n.format("setup.scheduleHasNoDatabase", selected)
        }
    }

    /// Checks that `selected`, the local database in use, is the one the
    /// automatic backup of `settings` is of.
    public static func validateSchedule(of settings: BackupSettings, selected: BackupSource) throws {
        guard let scheduled = settings.scheduledDatabase else { throw BackupSetupError.scheduleHasNoDatabase(selected: selected.name) }
        guard scheduled.id == selected.id else {
            throw BackupSetupError.scheduledForAnotherDatabase(scheduled: scheduled.name, selected: selected.name)
        }
    }

    /// Checks that `settings` name a destination among `destinations` that can
    /// do what the settings ask for, and returns it.
    public static func validatedDestination(for settings: BackupSettings,
                                            among destinations: [BackupDestination]) throws -> BackupDestination {
        guard let id = settings.destinationNodeID else { throw BackupSetupError.noDestination }
        guard let destination = destinations.first(where: { $0.id == id }) else {
            throw BackupSetupError.destinationNotFound(id)
        }
        guard destination.acceptsSend else { throw BackupSetupError.destinationCannotSend(destination.displayName) }
        if settings.needsQuery, !destination.acceptsQuery {
            throw BackupSetupError.destinationCannotQuery(destination.displayName)
        }
        return destination
    }
}

/// An automatic backup that could not start, which the window keeps saying until
/// that backup is made.
public struct ScheduledRefusal: Equatable, Sendable {
    /// Why it could not start.
    public let reason: String
    private let database: BackupSource?
    private let destinationNodeID: String?

    public init(of settings: BackupSettings, reason: String) {
        self.reason = reason
        database = settings.scheduledDatabase
        destinationNodeID = settings.destinationNodeID
    }

    /// Whether a run that ended with `report`, of `database`, made the backup
    /// that was refused: every study of the database it is of, to its
    /// destination, without a failure. A run of the studies selected, or of
    /// another database, did not.
    public func isMadeUp(by report: BackupReport, of database: BackupSource, everyStudy: Bool) -> Bool {
        everyStudy && report.status == .succeeded && database.id == self.database?.id && report.destinationNodeID == destinationNodeID
    }
}
