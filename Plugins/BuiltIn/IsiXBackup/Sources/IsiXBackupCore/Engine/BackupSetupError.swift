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

    public var errorDescription: String? {
        switch self {
        case .noDestination: L10n.string("setup.noDestination")
        case .destinationNotFound(let id): L10n.format("setup.destinationNotFound", id)
        case .destinationCannotSend(let name): L10n.format("setup.destinationCannotSend", name)
        case .destinationCannotQuery(let name): L10n.format("setup.destinationCannotQuery", name)
        case .noStudies: L10n.string("setup.noStudies")
        case .alreadyRunning: L10n.string("setup.alreadyRunning")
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
