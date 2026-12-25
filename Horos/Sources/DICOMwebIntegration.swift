//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import IsiXDICOMNetwork

// MARK: - Sources and destinations

/// DICOMweb nodes where the Query/Retrieve window and the Send sheet list
/// DICOM nodes.
///
/// Those windows work with server dictionaries, as `DICOMNodeService`
/// gives them for the DIMSE nodes in `SERVERS`. A DICOMweb node is given to
/// them as a dictionary of the same shape, made here from `DICOMWEB_SERVERS`
/// and never stored in `SERVERS`: `DICOMwebNode` names the node by its
/// identifier, `Description` is its name, `Address` its address, `AETitle`
/// says "DICOMweb" in the AE Title column, and `retrieveMode` is the former
/// DICOMweb mode, which needs no listener. Everything else a request needs,
/// paths, syntaxes and credential, is read from the node when the request is
/// made, so an edit in Locations applies to the next one.
@objc(HorosDICOMwebSources)
public final class DICOMwebSources: NSObject {
    /// The key that marks a server dictionary as a DICOMweb node's.
    @objc public static let nodeKey = "DICOMwebNode"
    /// What the AE Title column and the Send sheet show for a DICOMweb node.
    @objc public static let title = "DICOMweb"
    /// The retrieve mode a DICOMweb node is given.
    static let retrieveMode = DICOMRetrieveMode.dicomWeb.rawValue

    /// The server dictionary of a node.
    @objc(serverForNode:)
    public static func server(for node: DICOMwebNode) -> [String: Any] {
        [nodeKey: node.identifier, "Description": node.name, "AETitle": title, "Address": node.address,
         "QR": node.queryRetrieve, "Send": node.send, "Activated": true, "retrieveMode": retrieveMode]
    }

    /// The valid nodes with Q&R on, as the Query/Retrieve window lists its sources.
    public static func queryRetrieveServers(in defaults: UserDefaults) -> [[String: Any]] {
        DICOMwebNode.queryRetrieveNodes(in: defaults).map(server(for:))
    }

    @objc public static func queryRetrieveServers() -> [[String: Any]] { queryRetrieveServers(in: .standard) }

    /// The valid nodes with Send on, as the Send sheet lists its destinations.
    public static func sendDestinations(in defaults: UserDefaults) -> [[String: Any]] {
        DICOMwebNode.sendNodes(in: defaults).map(server(for:))
    }

    @objc public static func sendDestinations() -> [[String: Any]] { sendDestinations(in: .standard) }

    /// Whether a server dictionary is a DICOMweb node's. A `SERVERS` entry
    /// is never one, whatever its retrieve mode says.
    @objc(isDICOMwebServer:)
    public static func isDICOMwebServer(_ server: [AnyHashable: Any]?) -> Bool {
        guard let identifier = server?[nodeKey] as? String else { return false }
        return !identifier.isEmpty
    }

    /// The node a server dictionary names, as it is stored now.
    public static func node(forServer server: [AnyHashable: Any]?, in defaults: UserDefaults) -> DICOMwebNode? {
        guard isDICOMwebServer(server), let identifier = server?[nodeKey] as? String else { return nil }
        return DICOMwebNode.node(withIdentifier: identifier, in: defaults)
    }

    @objc(nodeForServer:)
    public static func node(forServer server: [AnyHashable: Any]?) -> DICOMwebNode? { node(forServer: server, in: .standard) }

    /// Where the client sends a node's requests: its address, QIDO and WADO
    /// paths, credential or OpenID Connect sign-in, client certificate and
    /// Retrieve Syntax.
    @objc(configurationForNode:error:)
    public static func configuration(for node: DICOMwebNode) throws -> DICOMwebNodeConfiguration {
        do { try node.validate() } catch {
            throw DICOMwebClient.failure(1, (error as NSError).localizedDescription, kind: .configuration)
        }
        // A node that signs in sends its tokens, never a stored credential.
        let signIn = node.usesOIDC ? try DICOMwebOIDC.authorization(for: node) : nil
        return try DICOMwebNodeConfiguration(address: node.address, qidoPath: node.qidoPath, wadoPath: node.wadoPath,
                                             credentialIdentifier: signIn == nil ? node.credentialIdentifier : "",
                                             retrieveTransferSyntax: node.retrieveSyntax, allowInsecureHTTP: node.allowInsecureHTTP,
                                             trustedCertificateSHA256: node.trustedCertificateSHA256,
                                             clientIdentityReference: node.clientIdentityReference, authorization: signIn)
    }

    /// A client for the node a server dictionary names.
    public static func client(forServer server: [AnyHashable: Any]?, timeout: TimeInterval,
                              in defaults: UserDefaults) throws -> DICOMwebClient {
        guard let node = node(forServer: server, in: defaults) else {
            throw DICOMwebClient.failure(1, NSLocalizedString("This DICOMweb node is no longer in Locations.", comment: ""),
                                         kind: .configuration)
        }
        return DICOMwebClient(node: try configuration(for: node), timeout: timeout)
    }

    @objc(clientForServer:timeout:error:)
    public static func client(forServer server: [AnyHashable: Any]?, timeout: TimeInterval) throws -> DICOMwebClient {
        try client(forServer: server, timeout: timeout, in: .standard)
    }

    /// What the Query/Retrieve window shows in its Address column: the node's address.
    @objc(addressForServer:)
    public static func address(forServer server: [AnyHashable: Any]?) -> String {
        (server?["Address"] as? String) ?? title
    }

    /// The endpoint a retrieve inventory is kept under: the WADO-RS base URL,
    /// the node's address for a node without a WADO path, as the pilot kept it.
    public static func inventoryEndpoint(forServer server: [AnyHashable: Any]?, in defaults: UserDefaults) -> String {
        if let node = node(forServer: server, in: defaults), !node.wadoEndpoint.isEmpty { return node.wadoEndpoint }
        return address(forServer: server)
    }

    @objc(inventoryEndpointForServer:)
    public static func inventoryEndpoint(forServer server: [AnyHashable: Any]?) -> String {
        inventoryEndpoint(forServer: server, in: .standard)
    }

    /// Where the Send sheet says the files go: the node's store URL.
    public static func storeURL(forServer server: [AnyHashable: Any]?, in defaults: UserDefaults) -> String {
        guard let node = node(forServer: server, in: defaults), !node.stowEndpoint.isEmpty else { return address(forServer: server) }
        return node.stowEndpoint + "/studies"
    }

    @objc(storeURLForServer:)
    public static func storeURL(forServer server: [AnyHashable: Any]?) -> String { storeURL(forServer: server, in: .standard) }
}

// MARK: - Verification messages

/// What Locations' Test says when a DICOMweb node does not answer: a
/// message per kind of failure, so a wrong path, a refused credential, a
/// certificate and a network problem are told apart.
@objc(HorosDICOMwebVerification)
public final class DICOMwebVerification: NSObject {
    @objc(messageForError:)
    public static func message(for error: NSError?) -> String {
        guard let error else { return "" }
        // The node was not asked, or its answer is not what failed: what
        // failed is the sign-in at its identity provider.
        if DICOMwebOIDC.isSignInFailure(error) { return error.localizedDescription }
        switch DICOMwebClient.errorKind(for: error) {
        case .none:
            return ""
        case .network:
            return NSLocalizedString("The DICOMweb node could not be reached. Check the address, that the server is running and the network.", comment: "")
        case .authentication:
            return String(format: NSLocalizedString("The DICOMweb node refused the credentials (HTTP %ld). Check the node's authentication.", comment: ""),
                          error.code == 403 ? 403 : 401)
        case .notFound:
            return NSLocalizedString("The DICOMweb node has nothing at the QIDO path (HTTP 404). Check the address and the QIDO path.", comment: "")
        case .tls:
            return NSLocalizedString("The secure connection to the DICOMweb node failed. Check its HTTPS certificate.", comment: "")
        case .timeout:
            return NSLocalizedString("The DICOMweb node did not answer in time.", comment: "")
        case .redirect:
            return NSLocalizedString("The DICOMweb node answered with a redirect, which is not followed. Enter the address it redirects to.", comment: "")
        case .credentials:
            return NSLocalizedString("The node's credential could not be read from the Keychain. Set its authentication again.", comment: "")
        case .http:
            return String(format: NSLocalizedString("The DICOMweb node answered HTTP %ld to the test query.", comment: ""), error.code)
        case .invalidResponse:
            return NSLocalizedString("The DICOMweb node did not answer as a QIDO-RS service. Check the address and the QIDO path.", comment: "")
        case .configuration, .diskFull:
            return error.localizedDescription
        case .cancelled:
            return NSLocalizedString("The test was cancelled.", comment: "")
        }
    }
}

// MARK: - Send

extension DICOMwebClient {
    /// Whether what failed a request may have passed when it is made again:
    /// the network, a node that did not answer in time, was busy or failed
    /// (HTTP 408, 425, 429 and 5xx), or an answer that made no sense. The
    /// settings of the node, its credential, its certificate and its address
    /// stay as they are until the user changes them.
    static func mayPass(_ error: NSError) -> Bool {
        switch errorKind(for: error) {
        case .none, .configuration, .credentials, .tls, .authentication, .notFound, .redirect:
            return false
        case .http:
            return [408, 425, 429].contains(error.code) || (500..<600).contains(error.code)
        default:
            return true
        }
    }

    /// Whether what failed a request of a store stops the files after it, as
    /// within one call of `store(files:)`: they would meet it as well.
    static func stopsStore(_ error: NSError) -> Bool {
        switch errorKind(for: error) {
        case .network, .timeout, .tls, .authentication, .notFound, .credentials, .configuration, .cancelled:
            return true
        case .http:
            return error.code == 429 || error.code == 503
        default:
            return false
        }
    }
}

extension DICOMwebStoreResult {
    /// Whether the file was not stored and a new try may store it, as
    /// `StoreReport` has it for a C-STORE: its request failed for a reason
    /// that may pass, or the node refused or did not report the instance,
    /// which one short of room or busy does. A node that does not support the
    /// SOP class (0x0122) or the transfer syntax (0xC122) of the instance will
    /// not on a new try, as with a presentation context it does not accept; and
    /// a file that no request was made for is not DICOM or was not converted.
    var mayBeStoredOnANewTry: Bool {
        guard status == .failure else { return false }
        if let requestError { return DICOMwebClient.mayPass(requestError) }
        return httpStatus != 0 && reasonCode != 0x0122 && reasonCode != 0xC122
    }
}

/// What a STOW-RS send did, per instance.
@objc(HorosDICOMwebSendReport)
public final class DICOMwebSendReport: NSObject {
    /// One per file given to the send, in its order, with the file's own path.
    @objc public let results: [DICOMwebStoreResult]
    /// The send stopped because it was cancelled.
    @objc public let cancelled: Bool

    init(results: [DICOMwebStoreResult], cancelled: Bool) {
        self.results = results
        self.cancelled = cancelled
        super.init()
    }

    @objc public var sentCount: Int { results.filter { $0.status != .failure }.count }
    @objc public var warningCount: Int { results.filter { $0.status == .warning }.count }
    @objc public var failedCount: Int { results.filter { $0.status == .failure }.count }
    @objc public var isComplete: Bool { !cancelled && failedCount == 0 }

    /// The files a new try of the send may store, in their order.
    var filesToTryAgain: [String] { results.filter(\.mayBeStoredOnANewTry).map(\.path) }

    /// The report of the files a new try leaves out; nil when there is
    /// nothing to tell of them.
    var settled: DICOMwebSendReport? {
        let settled = DICOMwebSendReport(results: results.filter { !$0.mayBeStoredOnANewTry }, cancelled: false)
        return settled.isComplete && settled.warningCount == 0 ? nil : settled
    }

    /// One line: how many were stored, with warnings, and not stored.
    @objc public var summary: String {
        var text = String(format: NSLocalizedString("%ld of %ld instances stored.", comment: "DICOMweb send"), sentCount, results.count)
        if warningCount > 0 {
            text += " " + String(format: NSLocalizedString("%ld with warnings.", comment: "DICOMweb send"), warningCount)
        }
        if failedCount > 0 {
            text += " " + String(format: NSLocalizedString("%ld not stored.", comment: "DICOMweb send"), failedCount)
        }
        if cancelled { text += " " + NSLocalizedString("The send was cancelled.", comment: "") }
        return text
    }

    /// The summary in English, for the log, which is read in one language
    /// whatever the user's.
    @objc public var logSummary: String {
        var text = String(format: "%ld of %ld instances stored.", sentCount, results.count)
        if warningCount > 0 { text += " " + String(format: "%ld with warnings.", warningCount) }
        if failedCount > 0 { text += " " + String(format: "%ld not stored.", failedCount) }
        if cancelled { text += " The send was cancelled." }
        return text
    }

    /// The summary, then why the first instance not stored was not: the
    /// activity panel's status line, which has no room for more.
    @objc public var statusLine: String {
        guard let first = results.first(where: { $0.status == .failure && !$0.reason.isEmpty }) else { return summary }
        return summary + " " + first.reason
    }

    /// The summary, then a line per instance that was not stored or was
    /// stored with a warning: its SOP Instance UID (or file name) and why.
    @objc(detailWithLimit:)
    public func detail(limit: Int) -> String {
        detail(limit: limit) { _, result in
            (result.sopInstanceUID.isEmpty ? (result.path as NSString).lastPathComponent : result.sopInstanceUID,
             result.reason.isEmpty ? NSLocalizedString("stored with a warning", comment: "DICOMweb send") : result.reason)
        }
    }

    /// `detail(limit:)` as the log may write it: an instance without a SOP
    /// Instance UID told by its place among the files of the send and the
    /// shape of its name, and each reason as `logReason` has it.
    ///
    /// The system log is readable by every process of the user and travels in
    /// sysdiagnose reports. The instances told by a file name are the files
    /// that are not DICOM, or name no instance, and the files a cancelled
    /// send never read; a file the database copied is named by a number, but
    /// one it indexed where it lies keeps the name its owner gave it, and
    /// people name files after patients. The reason the user is shown may
    /// end with what the node said about a refused request.
    @objc(logDetailWithLimit:)
    public func logDetail(limit: Int) -> String {
        detail(limit: limit) { position, result in
            (Self.hasFormOfUID(result.sopInstanceUID) ? result.sopInstanceUID
                : "file \(position) " + StoreReport.logName(ofFileAtPath: result.path),
             result.logReason.isEmpty ? "stored with a warning" : result.logReason)
        }
    }

    /// Whether `text` is written as a UID is, in digits and dots, 64 at most:
    /// what a file gives as its SOP Instance UID is whatever it holds there.
    static func hasFormOfUID(_ text: String) -> Bool {
        let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
        return !text.isEmpty && text.utf8.count <= 64 && text.utf8.allSatisfy { $0 == UInt8(ascii: ".") || digits.contains($0) }
    }

    /// The summary and a line per instance not stored, or stored with a
    /// warning, each told by `telling` from its place among the files of the
    /// send, from 1, as a name and a reason.
    private func detail(limit: Int, telling: (Int, DICOMwebStoreResult) -> (name: String, reason: String)) -> String {
        let notable = results.enumerated().filter { $0.element.status != .success }
        let shown = notable.prefix(max(limit, 0))
        var lines = [summary]
        for (index, result) in shown {
            let told = telling(index + 1, result)
            lines.append("  " + told.name + ": " + told.reason)
        }
        if notable.count > shown.count {
            lines.append("  " + String(format: NSLocalizedString("… and %ld more", comment: "DICOMweb send"), notable.count - shown.count))
        }
        return lines.joined(separator: "\n")
    }
}

/// Sends files to a DICOMweb node by STOW-RS, off the main thread.
///
/// With a Send Syntax other than "As stored", each file whose transfer syntax
/// differs is first written in that syntax by `transcoder` (DCMTK in the
/// application) into a temporary folder of this send's own, removed when it
/// ends whatever happened. A segmentation is written uncompressed instead when
/// the Send Syntax would change its values. A file that cannot be converted is
/// not sent and is reported as not stored; the others go on. The client sends in batches
/// streamed from disk, and reports each instance. The files to convert are
/// taken a batch at a time: converted, sent and their copies removed before the
/// next, so that the node receives the first at once and the disk never holds
/// a copy of the whole send.
@objc(HorosDICOMwebSender)
public final class DICOMwebSender: NSObject {
    /// Writes `source` in `transferSyntax` at `destination`, or throws.
    public typealias Transcoder = (_ source: String, _ destination: String, _ transferSyntax: String) throws -> Void

    @objc public let node: DICOMwebNode
    private let transcoder: Transcoder
    /// Called on the sending thread with a status line and the fraction done.
    public var progress: ((String, Double) -> Void)?
    /// The seconds a request may wait for an answer.
    public var timeout: TimeInterval = 60
    /// Where the temporary folders go; the system's temporary folder by default.
    var temporaryRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    /// The most files of a batch; the client's own limit by default.
    var batchMaximumCount: Int?

    public init(node: DICOMwebNode, transcoder: @escaping Transcoder) {
        self.node = node
        self.transcoder = transcoder
        super.init()
    }

    /// Whether a file in `original` must be converted before it is sent to a
    /// node whose Send Syntax is `target`. "As stored" never converts; a file
    /// whose syntax cannot be read is converted, and DCMTK decides.
    @objc(needsTranscodingFromSyntax:toSyntax:)
    public static func needsTranscoding(from original: String?, to target: String) -> Bool {
        let wanted = target.trimmingCharacters(in: .whitespaces)
        if wanted.isEmpty || wanted == DICOMwebNode.asStored { return false }
        guard let original, !original.isEmpty else { return true }
        return original != wanted
    }

    /// Sends `files` and reports every one of them. Throws only when nothing
    /// could be tried: an invalid node, or no files.
    public func send(files: [String], cancelled: () -> Bool) throws -> DICOMwebSendReport {
        let configuration = try DICOMwebSources.configuration(for: node)
        let signIn = configuration.authorization as? DICOMwebOIDCRequestAuthorization
        let client = DICOMwebClient(node: configuration, timeout: timeout)
        guard !files.isEmpty else { throw DICOMwebClient.failure(1, "No files to send.", kind: .configuration) }
        let syntax = node.sendSyntax
        let converting = syntax != DICOMwebNode.asStored
        var results = [DICOMwebStoreResult?](repeating: nil, count: files.count)
        if let batchMaximumCount { client.storeBatchMaximumCount = batchMaximumCount }

        var folder: URL?
        defer { if let folder { try? FileManager.default.removeItem(at: folder) } }
        if converting {
            let made = temporaryRoot.appendingPathComponent("horos-dicomweb-send-" + UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                throw DICOMwebClient.failure(5, NSLocalizedString("A temporary folder for the converted files could not be created.", comment: ""),
                                             kind: .configuration)
            }
            folder = made
        }

        // The files that go together next, and the bytes they take.
        var batch: [(index: Int, path: String)] = []
        var batchBytes = 0
        // Converted, or found to need no conversion: half of a file's progress.
        var prepared = 0
        // What stopped the send: the files after it are neither converted nor sent.
        var stop: NSError?
        func sendBatch() throws {
            guard !batch.isEmpty, !cancelled() else { return }
            let total = files.count, before = results.count { $0 != nil }, ready = prepared
            let tell = { [weak self] (done: Int) in
                let fraction = converting ? Double(ready + done) / Double(2 * total) : Double(done) / Double(total)
                self?.progress?(String(format: NSLocalizedString("DICOMweb: %ld of %ld instances sent", comment: ""), done, total), fraction)
            }
            client.storeProgress = { done, _ in tell(before + done) }
            tell(before)
            let answered = try client.store(files: batch.map(\.path), cancelled: cancelled), refusal = signIn?.failure
            let stored = answered.map { DICOMwebSender.naming(refusal, in: $0) }
            for (item, result) in zip(batch, stored) {
                results[item.index] = DICOMwebStoreResult(path: files[item.index], sopInstanceUID: result.sopInstanceUID,
                    status: result.status, reason: result.reason, logReason: result.logReason,
                    reasonCode: result.reasonCode, httpStatus: result.httpStatus, requestError: result.requestError)
                if item.path != files[item.index] { try? FileManager.default.removeItem(atPath: item.path) }
            }
            stop = stored.lazy.compactMap(\.requestError).first(where: DICOMwebClient.stopsStore)
            batch = []
            batchBytes = 0
        }
        /// Sends the batch if it is full, or `bytes` more do not fit in it.
        func makeRoom(for bytes: Int) throws {
            if batch.count >= client.storeBatchMaximumCount || bytes > client.storeBatchMaximumBytes - batchBytes { try sendBatch() }
        }

        let chosen = StoreNetworkSyntax(transferSyntax: syntax, quality: 0)
        for (index, path) in files.enumerated() {
            if cancelled() || stop != nil { break }
            guard let folder else { batch.append((index, path)); continue }
            let found = DICOMwebClient.fileMeta(URL(fileURLWithPath: path)), meta = found?.meta
            var size = found?.size ?? 0
            // Before the conversion as well: the copy of a large file is then
            // made when no other takes room on the disk.
            try makeRoom(for: size)
            if cancelled() || stop != nil { break }
            // As a C-STORE: a lossy Send Syntax is not for segment numbers.
            let syntax = chosen.forFile(ofSOPClass: meta?.mediaStorageSOPClassUID ?? "", in: meta?.transferSyntaxUID ?? "").transferSyntax
            var outgoing = path
            if DICOMwebSender.needsTranscoding(from: meta?.transferSyntaxUID, to: syntax) {
                progress?(String(format: NSLocalizedString("Converting to %@: %ld of %ld", comment: "DICOMweb send"),
                                 DICOMwebNode.title(forTransferSyntax: syntax), index + 1, files.count),
                          Double(prepared + results.count { $0 != nil }) / Double(2 * files.count))
                outgoing = folder.appendingPathComponent("\(index).dcm").path
                do {
                    try autoreleasepool { try transcoder(path, outgoing, syntax) }
                    guard let copy = DICOMwebClient.fileMeta(URL(fileURLWithPath: outgoing)), copy.meta.transferSyntaxUID == syntax else {
                        throw DICOMwebClient.failure(4, "The converted file does not declare the Send Syntax.")
                    }
                    size = copy.size
                } catch {
                    try? FileManager.default.removeItem(atPath: outgoing)
                    results[index] = DICOMwebSender.notConverted(path, uid: meta?.mediaStorageSOPInstanceUID ?? "", to: syntax, error: error as NSError)
                    prepared += 1
                    continue
                }
            }
            prepared += 1
            try makeRoom(for: size)
            if cancelled() || stop != nil { break }
            batch.append((index, outgoing))
            batchBytes += size
        }
        if stop == nil { try sendBatch() }
        let stopped = cancelled()
        // Whatever was not tried, because of what stopped the send or because it was cancelled.
        for index in files.indices where results[index] == nil {
            if let error = stop {
                let uid = DICOMwebClient.inspect(URL(fileURLWithPath: files[index]))?.uid ?? ""
                results[index] = DICOMwebStoreResult(path: files[index], sopInstanceUID: uid, status: .failure,
                                                     reason: "Not sent. " + error.localizedDescription,
                                                     logReason: "Not sent. " + DICOMwebClient.logSentence(for: error), requestError: error)
            } else {
                results[index] = DICOMwebStoreResult(path: files[index], sopInstanceUID: "", status: .failure,
                                                     reason: NSLocalizedString("Not sent: the send was cancelled.", comment: ""),
                                                     logReason: "Not sent: the send was cancelled.")
            }
        }
        return DICOMwebSendReport(results: results.map { $0! }, cancelled: stopped)
    }

    /// `result`, with the failure of the node's sign-in when that kept its
    /// request from being made, which the client tells as an answer that made
    /// no sense. One that only the user can mend is then not tried again.
    private static func naming(_ refusal: NSError?, in result: DICOMwebStoreResult) -> DICOMwebStoreResult {
        guard let error = refusal, let told = result.requestError, DICOMwebClient.errorKind(for: told) == .invalidResponse else { return result }
        return DICOMwebStoreResult(path: result.path, sopInstanceUID: result.sopInstanceUID, status: .failure,
            reason: error.localizedDescription, logReason: DICOMwebClient.logSentence(for: error), requestError: error)
    }

    /// The result of a file whose copy in `syntax` was not made. A disk
    /// without room for it is told as such, and may have some on a new try;
    /// anything else is the file's own.
    private static func notConverted(_ path: String, uid: String, to syntax: String, error: NSError) -> DICOMwebStoreResult {
        let target = DICOMwebNode.title(forTransferSyntax: syntax)
        if DiskSpaceShortage.explains(error) {
            return DICOMwebStoreResult(path: path, sopInstanceUID: uid, status: .failure,
                reason: String(format: NSLocalizedString("Not sent: there is not enough free disk space to convert it to %@.", comment: "DICOMweb send"), target),
                logReason: "Not sent: there is not enough free disk space to convert it to the Send Syntax \(syntax).", requestError: error)
        }
        return DICOMwebStoreResult(path: path, sopInstanceUID: uid, status: .failure,
            reason: String(format: NSLocalizedString("Not sent: it could not be converted to %@.", comment: "DICOMweb send"), target),
            logReason: "Not sent: it could not be converted to the Send Syntax \(syntax).")
    }
}
