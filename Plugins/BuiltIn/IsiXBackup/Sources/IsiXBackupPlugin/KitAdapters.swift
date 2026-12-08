import Foundation
import IsiXPluginKit

/// The local database, through `IsiXDatabase` (`database.read`).
///
/// `IsiXDatabase` lives on the main actor: each read hops there and returns
/// copies, so the engine never holds a database object.
struct KitBackupCatalog: BackupCatalog {
    let database: IsiXDatabase

    func contents(ofStudy studyInstanceUID: String) async throws -> LocalStudyContents {
        try await MainActor.run {
            do {
                let series: [IsiXSeries] = try database.series(inStudy: studyInstanceUID)
                guard !series.isEmpty else {
                    throw BackupServiceError.notFound(L10n.format("failure.studyNotInDatabase", studyInstanceUID))
                }
                let local = try series.map { series -> LocalSeries in
                    let images = try database.images(inSeries: series.seriesInstanceUID)
                    // One entry per frame: count instances, and only those whose file
                    // is in the database, since only those can be sent.
                    let instances = Set(images.filter { $0.file != nil }.map(\.sopInstanceUID))
                    return LocalSeries(seriesInstanceUID: series.seriesInstanceUID, instanceCount: instances.count)
                }
                return LocalStudyContents(studyInstanceUID: studyInstanceUID, series: local)
            } catch {
                throw KitErrorMapping.map(error)
            }
        }
    }
}

/// The destination, through `IsiXNetwork` (`network.send`, `network.query`).
/// IsiX opens the associations itself, with the node's own settings.
struct KitBackupTransport: BackupTransport {
    let network: IsiXNetwork

    func send(_ request: SendRequest, to nodeID: String) async throws -> SendOutcome {
        do {
            let result = try await network.send(
                IsiXSendRequest(studyInstanceUIDs: request.studyInstanceUIDs, seriesInstanceUIDs: request.seriesInstanceUIDs),
                to: nodeID
            )
            return SendOutcome(sent: result.sent, failed: result.failed, failureReason: result.failureReason)
        } catch {
            throw KitErrorMapping.map(error)
        }
    }

    func findStudies(studyInstanceUID: String, on nodeID: String) async throws -> [QueryMatch] {
        try await find(IsiXNetworkQuery(level: .study, studyInstanceUID: studyInstanceUID), on: nodeID)
    }

    func findSeries(studyInstanceUID: String, on nodeID: String) async throws -> [QueryMatch] {
        try await find(IsiXNetworkQuery(level: .series, studyInstanceUID: studyInstanceUID), on: nodeID)
    }

    private func find(_ query: IsiXNetworkQuery, on nodeID: String) async throws -> [QueryMatch] {
        do {
            let matches: [IsiXQueryMatch] = try await network.find(query, on: nodeID)
            return matches.map(\.values)
        } catch {
            throw KitErrorMapping.map(error)
        }
    }
}

extension BackupDestination {
    init(_ node: IsiXDICOMNode) {
        self.init(id: node.id, name: node.name, aeTitle: node.aeTitle, host: node.host, port: node.port,
                  acceptsSend: node.acceptsSend, acceptsQuery: node.acceptsQuery)
    }
}

extension BackupStudy {
    init(_ study: IsiXStudy) {
        self.init(studyInstanceUID: study.studyInstanceUID, studyDescription: study.studyDescription,
                  studyDate: study.studyDate, imageCount: study.imageCount)
    }
}

/// Turns the kit's errors into the core's, which say whether to retry a study
/// or stop the run.
enum KitErrorMapping {
    static func map(_ error: Error) -> Error {
        if error is CancellationError || error is BackupServiceError { return error }
        guard let kitError = error as? IsiXPluginError else {
            return BackupServiceError.network(error.localizedDescription)
        }
        let text = kitError.localizedDescription
        switch kitError {
        case .nodeNotConfigured:
            return BackupServiceError.destinationUnavailable(text)
        case .capabilityNotDeclared, .pluginInactive:
            return BackupServiceError.notPermitted(text)
        case .notFound:
            return BackupServiceError.notFound(text)
        case .noDatabase:
            return BackupServiceError.database(text)
        case .invalidValue:
            return BackupServiceError.invalid(text)
        case .networkFailure, .hostFailure:
            return BackupServiceError.network(text)
        default:
            return BackupServiceError.network(text)
        }
    }
}
