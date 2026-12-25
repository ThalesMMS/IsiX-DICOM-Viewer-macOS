//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import IsiXDatabase
import IsiXDICOMNetwork

/// What the server of a shared database has now as the report of a study, which
/// this copy of its index may not know yet: a version another client sends there
/// has a file of its own, and the file of the former one goes.
extension RemoteDicomDatabase {
    /// A report SR brought from the server, for the caller to remove.
    struct ServerReportFile: Sendable {
        /// Its path there, and the temporary file here.
        let path: String, file: String
    }

    /// The path the server has the report SR `image` at; nil when it is not
    /// known here: the SR was written here and the server has not named it, or
    /// `isReplaced`, this index being from before it came.
    func pathOnServer(ofReport image: DicomImage, unless isReplaced: Bool) -> String? {
        isReplaced && !self.hasNewName(image) ? nil : self.serverPath(of: image)
    }

    /// What the server has at `path`. Not on the main thread.
    func report(onServerAt path: String) -> ServerReport {
        switch self.fetchFile(at: path) {
        case nil: return .unknown
        case .missing?: return .missing
        case .file(let contents)?:
            guard let file = self.temporaryCopy(of: contents) else { return .unknown }
            defer { try? FileManager.default.removeItem(atPath: file) }
            return .holds(Self.contents(ofReportSR: file))
        }
    }

    /// The report SR the server has now for the study of `identity`, by a copy of
    /// its index of now, which goes then: the one in use stays, for the viewers
    /// that read it. Nil when it has none, or does not answer. Not on the main thread.
    func currentReport(of identity: OpenReportIdentity) -> ServerReportFile? {
        var index: String?
        if let raised = HorosObjCException.caught({ index = self.fetchDatabaseIndex() }) {
            NSLog("---- shared database: the report of now could not be looked for: %@", LogText.exception(raised))
        }
        guard let index else { return nil }
        defer { try? FileManager.default.removeItem(atPath: index) }
        guard let path = self.reportPath(of: identity, inIndexAt: index), case .file(let contents)? = self.fetchFile(at: path),
              let file = self.temporaryCopy(of: contents) else { return nil }
        return ServerReportFile(path: path, file: file)
    }

    /// Makes the report brought from the server the copy here of `image`, the
    /// report SR of the study in this index, which has the server's path too: the
    /// next version goes on from it. Answers where the copy is.
    func take(_ report: ServerReportFile, for image: DicomImage) -> String? {
        guard let copy = self.localPath(for: image),
              rename((report.file as NSString).fileSystemRepresentation, (copy as NSString).fileSystemRepresentation) == 0 else { return nil }
        self.give(image, name: report.path)
        return copy
    }

    private func reportPath(of identity: OpenReportIdentity, inIndexAt index: String) -> String? {
        guard let model = self.managedObjectModel, let uid = identity.studyInstanceUID else { return nil }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        do {
            try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: index),
                                               options: ManagedStoreRules.storeOptions(migratingAutomatically: true))
        } catch {
            NSLog("---- shared database: the index of now could not be read: %@", LogText.error(error))
            return nil
        }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return context.performAndWait {
            let request = NSFetchRequest<DicomStudy>(entityName: "Study")
            request.predicate = NSPredicate(format: "studyInstanceUID == %@", uid)
            let studies = (try? context.fetch(request)) ?? []
            let report: DicomImage? = identity.index(among: studies.map { OpenReportIdentity(of: $0) }).flatMap { studies[$0].reportImage() }
            return report?.path()
        }
    }

    /// The answer of the server for the file at `path`; nil without one.
    private func fetchFile(at path: String) -> SharedDatabaseFileReply? {
        let destination = "report.dcm", request = NSMutableData(bytes: "DICOM", length: 6)
        RemoteDicomDatabase._data(request, appendInt: 1)
        RemoteDicomDatabase._data(request, appendStringUTF8: path)
        RemoteDicomDatabase._data(request, appendStringUTF8: destination)
        var reply: NSData?
        if let raised = HorosObjCException.caught({ reply = self.synchronousRequest(request, urgent: true) }) {
            NSLog("---- shared database: a report could not be asked for: %@", LogText.exception(raised))
        }
        return reply.flatMap { SharedDatabaseFileReply($0 as Data, destination: destination) }
    }

    /// Beside the copies of the images, on their volume.
    private func temporaryCopy(of contents: Data) -> String? {
        guard let folder = self.tempDirPath() else { return nil }
        let file = (folder as NSString).appendingPathComponent(UUID().uuidString)
        do {
            try contents.write(to: URL(fileURLWithPath: file))
            return file
        } catch {
            NSLog("---- shared database: a report could not be written: %@", LogText.error(error))
            return nil
        }
    }

    /// The digest of the report the SR at `path` holds; nil when it holds none.
    private static func contents(ofReportSR path: String) -> String? {
        let extracted: String? = DicomDatabase.extractReportSR(path, contentDate: nil, error: nil)
        guard let extracted, extracted.hasPrefix("/") else { return nil }
        defer {
            try? FileManager.default.removeItem(atPath: extracted)
            HorosCleanReportExtractionParent(extracted)
        }
        return ReportContents.digest(ofPath: extracted)
    }
}
