//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXDatabase
import IsiXDICOMNetwork
import IsiXHTTPServer
import IsiXPreferences
@_spi(IsiXHost) import IsiXPluginKit

/// The network of the plugin API version 1, and its XML-RPC methods and
/// database events.
///
/// A plugin names a node by its identifier; the node must be one the user
/// configured in Locations (`SERVERS`), activated, with Send or
/// Query/Retrieve on for what is asked (PluginNetworkAccess). The send goes
/// through DCMTKStoreSCU and the C-FIND through the DCMTK adapter, each with
/// the node's entry, so the node's transfer syntax and TLS settings apply as
/// they do to the application's own sends and queries. Both block the calling
/// thread; the plugin API runs its `async` forms on a thread of their own.
extension IsiXPluginHost: IsiXXMLRPCBackend {

    // MARK: nodes

    /// The nodes of Locations as the preferences hold them: a node Bonjour
    /// found is not among them.
    nonisolated private static var configuredServers: [Any] {
        DICOMNodeService.store.dicomNodes().map(\.propertyList)
    }

    nonisolated func networkNodes() throws -> [IsiXDICOMNode] {
        PluginNetworkAccess.nodes(fromServers: Self.configuredServers).map {
            IsiXDICOMNode(id: $0.identifier, name: $0.name, aeTitle: $0.aeTitle, host: $0.host, port: $0.port, usesTLS: $0.usesTLS,
                          acceptsSend: $0.sends, acceptsQuery: $0.queries)
        }
    }

    nonisolated private static func entry(_ id: String, for service: PluginNetworkAccess.Service) throws -> [String: Any] {
        guard let entry = PluginNetworkAccess.entry(withIdentifier: id, for: service, inServers: configuredServers) else {
            NSLog("IsiX plugin refused: %@ is not a configured node for %@", id, service == .send ? "sending" : "querying")
            throw IsiXPluginError.nodeNotConfigured(id)
        }
        return entry
    }

    nonisolated private static func int(_ value: Any?) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? NSString { return string.integerValue }
        return 0
    }

    // MARK: send

    nonisolated func send(_ request: IsiXSendRequest, toNode id: String) throws -> IsiXSendResult {
        if !NetworkPreferences.isOn(NetworkPreferences.dicomSendAllowed, in: PreferencesSource.process.preferences, whenAbsent: true) {
            // The plugin is told in the user's language; the log, in English.
            NSLog("IsiX plugin send to %@ refused: DICOM sending is not activated", id)
            throw IsiXPluginError.sendingDisabled(NSLocalizedString("DICOM Sending is not activated. Contact your PACS manager for more information about DICOM Send.",
                                                                    comment: ""))
        }
        let entry = try Self.entry(id, for: .send)
        var paths = try onMainActorSync { try self.databaseFilePaths(for: request) }
        for file in request.files {
            guard FileManager.default.isReadableFile(atPath: file.path) else {
                throw IsiXPluginError.invalidValue("The file \(file.path) cannot be read.")
            }
            paths.append(file.path)
        }
        var seen = Set<String>()
        paths = paths.filter { seen.insert($0).inserted }
        guard !paths.isEmpty else { throw IsiXPluginError.notFound("image to send") }

        let syntax = entry["TransferSyntax"] != nil ? Int32(truncatingIfNeeded: Self.int(entry["TransferSyntax"]))
            : Int32(SendExplicitLittleEndian.rawValue)
        let store = DCMTKStoreSCU(callingAET: UserDefaults.defaultAETitle(), calledAET: entry["AETitle"] as? String,
                                  hostname: entry["Address"] as? String, port: Int32(truncatingIfNeeded: Self.int(entry["Port"])),
                                  filesToSend: paths, transferSyntax: syntax, compression: 1.0, extraParameters: entry)
        NSLog("IsiX plugin send: %lu files to %@", UInt(paths.count), id)
        // The plugin is given the reason in the user's language; the log, in English.
        var reason: String?, logReason: String?
        do {
            try store.sendFiles()
        } catch let failure as StoreSendFailure {
            reason = failure.reason
            logReason = failure.logReason
        } catch {
            reason = error.localizedDescription
            logReason = LogText.error(error)
        }
        let sent = store.report.sentCount
        if let logReason {
            NSLog("IsiX plugin send to %@: %ld of %ld files were not sent: %@", id, paths.count - sent, paths.count, logReason)
        }
        // A node that took the association and refused every file answered: the
        // result says how many failed, and why. One that could not be reached,
        // or was lost before it took a file, did not.
        if sent == 0, !store.openedAssociation || !store.report.lastFailureIsFileLevel, let reason { throw IsiXPluginError.networkFailure(reason) }
        return IsiXSendResult(sent: sent, failed: paths.count - sent, failureReason: reason)
    }

    /// The files of the studies, series and images of the request, each once;
    /// one that is not in the database throws `notFound`.
    private func databaseFilePaths(for request: IsiXSendRequest) throws -> [String] {
        var images: [IsiXDatabaseImage] = []
        for study in request.studyInstanceUIDs {
            let series = try seriesRecords(inStudy: study)
            guard !series.isEmpty else { throw IsiXPluginError.notFound("study \(study)") }
            // Several series of the database may share the UID, and its images are read together.
            var read = Set<String>()
            for each in series where read.insert(each.seriesInstanceUID).inserted {
                images += try self.images(inSeries: each.seriesInstanceUID)
            }
        }
        for series in request.seriesInstanceUIDs {
            let found = try self.images(inSeries: series)
            guard !found.isEmpty else { throw IsiXPluginError.notFound("series \(series)") }
            images += found
        }
        let named = try self.images(withSOPInstanceUIDs: request.sopInstanceUIDs)
        for sop in request.sopInstanceUIDs {
            guard let found = named[sop], !found.isEmpty else { throw IsiXPluginError.notFound("image \(sop)") }
            images += found
        }
        var listed = Set<String>()
        return images.compactMap { $0.file?.path }.filter { listed.insert($0).inserted }
    }

    // MARK: C-FIND

    nonisolated func find(_ query: IsiXNetworkQuery, onNode id: String) throws -> [IsiXQueryMatch] {
        let entry = try Self.entry(id, for: .query)
        let level: PluginQueryKeys.Level = switch query.level {
        case .study: .study
        case .series: .series
        case .worklist: .worklist
        @unknown default: throw IsiXPluginError.invalidValue("This application does not know the query level \(query.level.rawValue).")
        }
        let keys: [PluginQueryKeys.Key]
        do {
            keys = try PluginQueryKeys.identifier(level: level, filters: .init(
                patientName: query.patientName, patientID: query.patientID, accessionNumber: query.accessionNumber,
                studyInstanceUID: query.studyInstanceUID, modality: query.modality, description: query.description,
                dateFrom: query.dateFrom, dateTo: query.dateTo, scheduledStationAETitle: query.scheduledStationAETitle))
        } catch .seriesNeedStudy {
            throw IsiXPluginError.invalidValue("A query of series names their study.")
        } catch .invalidFilter(let value) {
            throw IsiXPluginError.invalidValue("\"\(value)\" cannot be a query filter: it holds a backslash or a control character.")
        }
        let identifier: IsiXDCMTKDataset
        do {
            identifier = try CFindKeysCoding.identifier(for: keys)
        } catch {
            throw IsiXPluginError.hostFailure("The query could not be written: \(error.localizedDescription)")
        }
        let matches = try PluginCFind.run(entry: entry, abstractSyntax: PluginQueryKeys.abstractSyntax(for: level), identifier: identifier)
        return matches.map { dataset in
            IsiXQueryMatch(level: query.level, values: CFindKeysCoding.values(of: dataset, keys: keys))
        }
    }

    // MARK: XML-RPC

    func xmlRPCMethodNameIsAvailable(_ name: String) -> Bool {
        guard XMLRPCMethodTable.selector(forMethodName: name) == nil else { return false }
        return !runtimes.contains { $0.xmlRPCMethodNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
    }

    /// What a plugin answered for an XML-RPC call.
    enum XMLRPCOutcome: Sendable {
        case answer(IsiXXMLRPCValue)
        case fault(String)
    }

    /// The answer of the plugin that registered `methodName`, on the main
    /// thread; nil when no plugin did. Called by the XML-RPC interface on its
    /// connection's thread, after the access settings let the request in.
    nonisolated static func answerXMLRPC(_ methodName: String, parameters: [Any]) -> XMLRPCOutcome? {
        let values = parameters.map(IsiXXMLRPCCoding.value(of:))
        return onMainActorSync {
            for runtime in IsiXPluginHost.shared.runtimes where runtime.xmlRPCMethodNames.contains(methodName) {
                // Inside the exception guard, as a command: an exception that
                // escapes the plugin is the caller's fault, not a crash.
                var answer: IsiXXMLRPCValue?
                var thrown: (any Error)?
                do {
                    try IsiXPluginExceptionGuard.perform {
                        do { answer = try runtime.callXMLRPCMethod(named: methodName, parameters: values) } catch { thrown = error }
                    }
                } catch {
                    thrown = IsiXPluginException(error as NSError)
                }
                if let thrown {
                    // What the plugin raised or threw is its own text, over values of the request.
                    NSLog("IsiX plugin %@ XML-RPC method %@ failed: %@", runtime.info.identifier, methodName, LogText.error(thrown))
                    return .fault(thrown is IsiXPluginException
                        ? String(format: NSLocalizedString("The plugin raised %@.", comment: "The exception a plugin raised while it answered an XML-RPC request"),
                                 String(describing: thrown) as NSString)
                        : IsiXUserMessage(for: thrown))
                }
                if let answer { return .answer(answer) }
            }
            return nil
        }
    }

    // MARK: database events

    /// OsirixAddToDB and OsirixAddToDBComplete of the main database, as
    /// `imagesAdded`; the images are copied, never handed out. An independent
    /// database's notifications are posted again by the main one.
    func deliverImagesAdded(_ note: Notification, complete: Bool) {
        guard let database = note.object as? DicomDatabase, database.isMainDatabase() else { return }
        let images = ((note.userInfo?[OsirixAddToDBNotificationImagesArray] as? NSArray) ?? []).compactMap { $0 as? DicomImage }
        guard !images.isEmpty else { return }
        var byTitle: [String: [String]] = [:]
        for case let (title as String, objects as NSArray) in (note.userInfo?[OsirixAddToDBNotificationImagesPerAETDictionary] as? NSDictionary) ?? [:] {
            byTitle[title] = objects.compactMap { ($0 as? DicomImage)?.sopInstanceUID() }
        }
        let added = IsiXImagesAdded(images: images.compactMap(Self.image), sopInstanceUIDsByCallingAETitle: byTitle, isComplete: complete)
        for runtime in runtimes { runtime.deliver(.imagesAdded(added)) }
        if !complete, runtimes.contains(where: { $0.info.capabilities.contains(.databaseArrival) }) {
            studyArrivals.arrived(Set(images.compactMap { $0.series?.study?.objectID.uriRepresentation().absoluteString }))
        }
    }

    /// `studyArrived` for the study the database names `identifier`, unless
    /// it was deleted, or its database closed, since its last images came.
    fileprivate func deliverStudyArrived(_ identifier: String) {
        guard let uri = URL(string: identifier) else { return }
        for case let database as DicomDatabase in DicomDatabase.allDatabases() ?? [] {
            guard let context = database.managedObjectContext,
                  let objectID = context.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: uri),
                  let study = (try? context.existingObject(with: objectID)) as? DicomStudy, let record = Self.study(study) else { continue }
            for runtime in runtimes { runtime.deliver(.studyArrived(IsiXStudyArrival(study: record))) }
            return
        }
    }
}

/// Waits for the studies images arrived for to stop arriving (StudyArrivals),
/// and has the plugins told of each.
@MainActor final class StudyArrivalWatch {
    /// How long until it looks again when an import is under way, in seconds.
    private static let retryInterval: TimeInterval = 5

    private var arrivals = StudyArrivals()
    private var waiting: Task<Void, Never>?

    func arrived(_ studies: Set<String>) {
        arrivals.arrived(studies, at: ProcessInfo.processInfo.systemUptime)
        wait(atLeast: 0)
    }

    private func wait(atLeast shortest: TimeInterval) {
        guard waiting == nil, let end = arrivals.nextEnd(quietPeriod: quietPeriod) else { return }
        let seconds = max(end - ProcessInfo.processInfo.systemUptime, shortest, 0.1)
        waiting = Task {
            try? await Task.sleep(for: .seconds(seconds))
            waiting = nil
            let importing = isImporting
            for study in arrivals.ended(at: ProcessInfo.processInfo.systemUptime, quietPeriod: quietPeriod, importing: importing) {
                IsiXPluginHost.shared.deliverStudyArrived(study)
            }
            wait(atLeast: importing ? Self.retryInterval : 0)
        }
    }

    private var quietPeriod: TimeInterval {
        StudyArrivals.quietPeriod(checkInterval: BrowserDatabaseSource.process.processGraph.preferences[NetworkPreferences.listenerCheckInterval])
    }

    private var isImporting: Bool {
        (DicomDatabase.allDatabases() ?? []).contains { DatabaseIngest.process.isImporting(in: $0 as? DicomDatabase) }
    }
}

/// XML-RPC values between the interface's Cocoa objects and the plugin API.
enum IsiXXMLRPCCoding {
    static func value(of object: Any) -> IsiXXMLRPCValue {
        switch object {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            let type = String(cString: number.objCType)
            return type == "d" || type == "f" ? .double(number.doubleValue) : .int(number.intValue)
        case let string as String: return .string(string)
        case let date as Date: return .date(date)
        case let data as Data: return .data(data)
        case let array as [Any]: return .array(array.map(value(of:)))
        case let dictionary as [AnyHashable: Any]:
            return .structure(Dictionary(dictionary.map { ("\($0.key)", value(of: $0.value)) }, uniquingKeysWith: { first, _ in first }))
        default: return .string(String(describing: object))
        }
    }

    static func object(of value: IsiXXMLRPCValue) -> Any {
        switch value {
        case .string(let string): return string as NSString
        case .int(let int): return NSNumber(value: int)
        case .double(let double): return NSNumber(value: double)
        case .bool(let bool): return NSNumber(value: bool)
        case .date(let date): return date as NSDate
        case .data(let data): return data as NSData
        case .array(let array): return array.map(object(of:)) as NSArray
        case .structure(let members): return members.mapValues(object(of:)) as NSDictionary
        @unknown default: return NSNull()
        }
    }
}

/// One C-FIND of a plugin or of the Modality Worklist window: an association
/// with the node of `entry`, with its TLS settings and timeouts as the Query
/// window's associations have them, the request, and the release. Blocks the
/// calling thread; its failures are IsiXPluginError.networkFailure.
enum PluginCFind {
    /// What the translators are told of the sentences a failed C-FIND gives
    /// the plugin, or the Modality Worklist window, in the user's language;
    /// the log writes the failure in English.
    private static let comment = "a C-FIND of a plug-in or of the Modality Worklist window that failed, as they are told it"

    static func run(entry: [String: Any], abstractSyntax: String, identifier: IsiXDCMTKDataset) throws -> [IsiXDCMTKDataset] {
        let settings = DICOMAssociationSettings(extraParameters: entry)
        let host = (entry["Address"] as? String) ?? ""
        let called = (entry["AETitle"] as? String) ?? ""
        let port = Int32(truncatingIfNeeded: (entry["Port"] as? NSNumber)?.intValue ?? ((entry["Port"] as? NSString)?.integerValue ?? 0))
        let uniqueStringID = "\(getpid()).plugin.\(UUID().uuidString)"
        let parameters = IsiXDCMTKAssociationParameters()
        parameters.callingAETitle = UserDefaults.defaultAETitle()
        parameters.calledAETitle = called
        parameters.peerHost = host
        parameters.peerPort = port
        parameters.abstractSyntax = abstractSyntax
        parameters.acseTimeout = settings.acseTimeout
        parameters.dimseTimeout = settings.dimseTimeout
        parameters.connectionTimeout = PreferencesSource.process.preferences[NetworkPreferences.dicomConnectionTimeout]
        parameters.reportsFailures = true
        if settings.secureConnection {
            settings.prepareSecureTransport(parameters, host: host, port: port, aeTitle: called, uniqueStringID: uniqueStringID)
        }
        defer {
            if settings.secureConnection {
                DICOMAssociationSettings.removeSecureTransportFiles(host: host, port: port, aeTitle: called, uniqueStringID: uniqueStringID)
            }
        }
        let association: IsiXDCMTKAssociation
        do {
            association = try IsiXDCMTKAssociation(parameters: parameters)
        } catch {
            NSLog("C-FIND association with %@ could not be prepared: %@", called, LogText.error(error))
            throw IsiXPluginError.networkFailure(String(format: NSLocalizedString("The association with %@ could not be prepared: %@", comment: comment),
                                                        called, error.localizedDescription))
        }
        defer { _ = association.invalidate() }
        var condition = association.request()
        if condition == nil && !association.hasAssociation { condition = IsiXDCMTKError.error(for: .illegalParameter) }
        if let failure = condition {
            let what = failure.conditionKind == .associationRejected ? "Association Rejected : " : "Association Request Failed : "
            // The plugin and the Modality Worklist window show the reason in
            // the user's language; the log keeps it in English.
            let diagnosis = NetworkDiagnosis.diagnoseFailure(toHost: host, port: Int(port), condition: what + failure.conditionDescription)
            NSLog("C-FIND association with %@ failed: %@", called, diagnosis.sentence)
            throw IsiXPluginError.networkFailure(diagnosis.localizedSentence)
        }
        guard association.acceptsAbstractSyntax(abstractSyntax) else {
            _ = association.releaseAssociation()
            NSLog("C-FIND: %@ accepted no presentation context for %@", called, abstractSyntax)
            let sentence = abstractSyntax == PluginQueryKeys.worklistAbstractSyntax
                ? NSLocalizedString("%@ does not answer the modality worklist: it accepted no presentation context for it.", comment: comment)
                : NSLocalizedString("%@ does not answer queries: it accepted no presentation context for it.", comment: comment)
            throw IsiXPluginError.networkFailure(String(format: sentence, called))
        }
        var matches: [IsiXDCMTKDataset] = []
        let result = association.find(withIdentifier: identifier, abstractSyntax: abstractSyntax) { match in
            matches.append(match)
            return true
        }
        if let failure = result.condition {
            _ = association.closeTransportConnection()
            NSLog("The C-FIND on %@ failed: %@", called, failure.conditionDescription)
            throw IsiXPluginError.networkFailure(String(format: NSLocalizedString("The C-FIND on %@ failed: %@", comment: comment),
                                                        called, failure.conditionDescription))
        }
        _ = association.releaseAssociation()
        guard result.status == 0x0000 else {
            // The log has the status; what the node added to it, only the user.
            NSLog("%@ answered the C-FIND with %@", called, result.statusText)
            throw IsiXPluginError.networkFailure(result.statusDetail.map {
                String(format: NSLocalizedString("%@ answered the C-FIND with %@: %@", comment: comment), called, result.statusText, $0)
            } ?? String(format: NSLocalizedString("%@ answered the C-FIND with %@.", comment: comment), called, result.statusText))
        }
        return matches
    }
}
