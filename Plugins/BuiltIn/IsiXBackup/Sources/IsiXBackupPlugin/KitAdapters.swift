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
import IsiXPluginKit

/// The local database, through `IsiXDatabase` (`database.read`).
///
/// `IsiXDatabase` lives on the main actor: each read hops there and returns
/// copies, so the engine never holds a database object. `database` is pinned:
/// once the user selects another one, a read throws in place of looking for
/// the study there.
///
/// A study is read by its record, not by its UID: an exam and its anonymized
/// copy can have the same UIDs, and each has its own files.
struct KitBackupCatalog: BackupCatalog {
    let database: IsiXDatabase
    /// The studies of the run, once per UID, in the order given.
    let studies: [BackupStudy]
    /// By UID, the first added to the database first: of studies with the same
    /// instances the first is taken, the same one in every run. The order is
    /// that of the records: `dateAdded` changes when a study gets another file.
    private let records: [String: [IsiXStudy]]

    init(database: IsiXDatabase, studies found: [IsiXStudy]) {
        self.database = database
        let records = Dictionary(grouping: found, by: \.studyInstanceUID).mapValues { studies in
            studies.sorted { one, other in
                guard let first = one.databaseID, let second = other.databaseID else { return one.databaseID != nil && other.databaseID == nil }
                return first < second
            }
        }
        self.records = records
        var seen = Set<String>()
        studies = found.compactMap { seen.insert($0.studyInstanceUID).inserted ? records[$0.studyInstanceUID]?.first.map(BackupStudy.init) : nil }
    }

    func contents(ofStudy studyInstanceUID: String) async throws -> LocalStudyContents {
        var parts: [(study: BackupStudy, contents: LocalStudyContents)] = []
        for study in records[studyInstanceUID] ?? [] {
            do {
                parts.append((BackupStudy(study), try await contents(of: study)))
            } catch BackupServiceError.notFound {
                // Deleted since the run started: the others of its UID are still there.
            }
        }
        guard parts.contains(where: { !$0.contents.series.isEmpty }) else {
            throw BackupServiceError.notFound(L10n.format("failure.studyNotInDatabase", studyInstanceUID))
        }
        return LocalStudyContents(joining: parts)
    }

    private func contents(of study: IsiXStudy) async throws -> LocalStudyContents {
        try await MainActor.run {
            do {
                let series: [IsiXSeries] = try database.series(of: study)
                var files = Set<InstanceFile>()
                // The database may keep one DICOM series of the study in several, all
                // with its UID, and gives the images of all of them for each.
                var read = Set<String>()
                let local = try series.filter { read.insert($0.seriesInstanceUID).inserted }.map { series -> LocalSeries in
                    let images = try database.images(of: series)
                    // One entry per frame: count instances, and only those whose file
                    // is in the database, since only those can be sent.
                    var instances = Set<String>()
                    for image in images {
                        guard let url = image.file else {
                            throw BackupServiceError.invalid(L10n.string("failure.invalidInstance"))
                        }
                        instances.insert(image.sopInstanceUID)
                        files.insert(InstanceFile(series: series.seriesInstanceUID, sop: image.sopInstanceUID, url: url))
                    }
                    return LocalSeries(seriesInstanceUID: series.seriesInstanceUID, instanceCount: instances.count)
                }
                var contents = LocalStudyContents(studyInstanceUID: study.studyInstanceUID, series: local)
                contents.files = Array(files)
                return contents
            } catch IsiXPluginError.notFound {
                throw BackupServiceError.notFound(L10n.format("failure.studyNotInDatabase", study.studyInstanceUID))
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
                IsiXSendRequest(studyInstanceUIDs: request.studyInstanceUIDs, seriesInstanceUIDs: request.seriesInstanceUIDs,
                                files: request.files),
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

extension BackupSource {
    init(_ info: IsiXDatabaseInfo) {
        self.init(id: info.identifier, name: info.name)
    }
}

extension BackupStudy {
    init(_ study: IsiXStudy) {
        self.init(studyInstanceUID: study.studyInstanceUID, studyDescription: study.studyDescription,
                  studyDate: study.studyDate, imageCount: study.imageCount, dateAdded: study.dateAdded)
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
        case .capabilityNotDeclared, .pluginInactive, .sendingDisabled:
            return BackupServiceError.notPermitted(text)
        case .databaseChanged(let name):
            return BackupServiceError.databaseChanged(L10n.format("failure.databaseChanged", name))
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
