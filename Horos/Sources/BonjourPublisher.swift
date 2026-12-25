/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Cocoa
import CoreData
import IsiXDatabase
import IsiXDICOMFile
import IsiXDICOMNetwork
import IsiXPreferences

// BY DEFAULT OSIRIX USES 8780 PORT

/// Shares DB with Bonjour
///
/// Confined to the main actor, where everything reaches it: the preferences it
/// follows, the listener's reports and the advertisement it publishes. What is
/// announced, and the protocol the shared database speaks, are the rules of
/// IsiXDICOMNetwork; the connections run on the listener's workers and receive
/// what they need from here (`SharedDatabaseServing`).
@MainActor
@objc(BonjourPublisher)
public final class BonjourPublisher: NSObject, @preconcurrency NetServiceDelegate, @preconcurrency HorosDatabaseServerDelegate {
    private let processGraph: ProcessGraph
    private let sender: SharedDatabaseDICOMSender

    private var _listener: HorosDatabaseServer? // the Network.framework listener

    private var _bonjour: NetService?
    private var _advertisement: BonjourAdvertisement?

    // MARK: Instance variables of older headers of the former plugin SDK

    // The headers of older Horos and OsiriX plugin SDKs declared these, and a
    // plugin built with one binds each name when it loads: each is a stored
    // field of this class with the type the C declaration has in memory, never
    // private. None is read here: the publisher reads its listener, its
    // service and the preferences, and writes these copies where they change.
    //
    // The service, under the name it had then, whether there is one and the
    // name it is published under: written with _bonjour (-updateBonjour and
    // where the service is dropped).
    var horos_netService: NetService?
    var dbPublished = false
    var serviceName: NSString?
    /// The port the listener is on, 0 while it is not ready: written by
    /// -updateBonjour, which every change of the listener runs.
    var horos_OsiriXDBCurrentPort: Int32 = 0
    /// The database window, which that class was made with: not retained, as
    /// it was not. Written when the publisher is made and when the window
    /// makes its list of sources.
    unowned(unsafe) var interfaceOsiriX: BrowserController?
    /// The connections being served. Each runs on one of the listener's
    /// workers, which count themselves in and out under the lock.
    nonisolated(unsafe) var numberOfConnectedUsers: Int32 = 0
    private nonisolated let connectedUsersLock = NSLock()
    // The socket that class listened on, as a descriptor and as a file handle,
    // and the lock it took around each connection. The listener is
    // Network.framework's, which has neither a descriptor nor a file handle to
    // give, and a connection reads the index on a context of its own, with no
    // lock of the publisher: 0 and nil.
    var fdForListening: Int32 = 0
    var listeningSocket: FileHandle?
    var connectionLock: NSLock?

    private nonisolated func countConnection(_ change: Int32) {
        connectedUsersLock.withLock { numberOfConnectedUsers &+= change }
    }

    /// Keeps the copies of the service the older headers named.
    private func noteService() {
        horos_netService = _bonjour
        dbPublished = _bonjour != nil
    }

    @available(*, deprecated, message: "use -[[AppController sharedAppController] bonjourPublisher]")
    @objc(currentPublisher)
    public nonisolated class func currentPublisher() -> BonjourPublisher? {
        return ProcessGraph.process.bonjourPublisher
    }

    /// The publisher of the process, which the application controller makes at launch.
    public override convenience init() {
        self.init(processGraph: ProcessGraph.process)
    }

    init(processGraph: ProcessGraph) {
        self.processGraph = processGraph
        sender = SharedDatabaseDICOMSender(processGraph: processGraph)
        super.init()
        // The window's list of sources, when it was made first, is told of
        // the publisher; when it is made later, it tells the publisher.
        interfaceOsiriX = processGraph.currentBrowser
        BonjourBrowser.currentBrowser()?.publisher = self
        let controller = NSUserDefaultsController.shared
        controller.addObserver(self, forValuesKey: OsirixBonjourSharingIsActiveDefaultsKey, options: .initial, context: nil)
        controller.addObserver(self, forValuesKey: OsirixBonjourSharingNameDefaultsKey, options: .initial, context: nil)
        controller.addObserver(self, forValuesKey: OsirixBonjourSharingIsPasswordProtectedDefaultsKey, options: .initial, context: nil)
        controller.addObserver(self, forValuesKey: OsirixBonjourSharingPasswordDefaultsKey, options: .initial, context: nil)
    }

    isolated deinit {
        let controller = NSUserDefaultsController.shared
        controller.removeObserver(self, forValuesKey: OsirixBonjourSharingIsActiveDefaultsKey)
        controller.removeObserver(self, forValuesKey: OsirixBonjourSharingNameDefaultsKey)
        controller.removeObserver(self, forValuesKey: OsirixBonjourSharingIsPasswordProtectedDefaultsKey)
        controller.removeObserver(self, forValuesKey: OsirixBonjourSharingPasswordDefaultsKey)

        _listener?.delegate = nil
        _listener?.stop()
        _listener = nil
        _advertisement?.stop()
        _advertisement = nil
        _bonjour = nil
    }

    // The shared user defaults controller reports a preference on the thread
    // that wrote it: the change is handled on the main actor.
    public nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if object is NSUserDefaultsController {
            let keyPath = keyPath.map { ($0 as NSString).substring(from: 7) }
            if Self.isEqual(keyPath, OsirixBonjourSharingIsActiveDefaultsKey) {
                onMainActor { self.toggleSharing(UserDefaults.bonjourSharingIsActive()) }
                return
            } else if Self.isEqual(keyPath, OsirixBonjourSharingNameDefaultsKey) {
                // The advertisement carries the name: a new one replaces it (-updateBonjour).
                onMainActor { self.updateBonjour() }
                return
            } else if Self.isEqual(keyPath, OsirixBonjourSharingIsPasswordProtectedDefaultsKey) {
                return
            } else if Self.isEqual(keyPath, OsirixBonjourSharingPasswordDefaultsKey) {
                return
            }
        }

        super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
    }

    /// -[NSString isEqualToString:]: a literal comparison, and NO for nil.
    private nonisolated static func isEqual(_ string: String?, _ other: String?) -> Bool {
        guard let string, let other else { return false }
        return (string as NSString).isEqual(to: other)
    }

    @available(*, deprecated, message: "use -[[[AppController sharedAppController] bonjourPublisher] port]")
    @objc(OsiriXDBCurrentPort)
    public nonisolated func osiriXDBCurrentPort() -> Int32 {
        return onMainActorSync { Int32(truncatingIfNeeded: self._listener?.port ?? 0) }
    }

    @objc(toggleSharing:)
    public func toggleSharing(_ activate: Bool) {
        if activate && ProtectedMode.isActive {
            ProtectedMode.skip("Bonjour database sharing")
            return
        }
        // NSNetService and the direct-transfer service, reached by selector, are Objective-C.
        HorosObjCException.logged("-[BonjourPublisher toggleSharing:]", stack: true) {
            if activate && self._listener == nil {
                // The listener reports ready or failed on the main queue; the advertisement is published
                // only once it is ready (-databaseServerDidStart:), never for a port nothing listens on.
                let serving = SharedDatabaseServing(processGraph: self.processGraph, sender: self.sender)
                let listener = HorosDatabaseServer(port: SharedDatabaseAnnouncement.port) { [weak self] peer in
                    self?.countConnection(1)
                    defer { self?.countConnection(-1) }
                    O2DatabaseConnection.serve(peer, serving: serving)
                }
                self._listener = listener
                listener.delegate = self
                listener.start()
            }

            if !activate, let listener = self._listener {
                listener.delegate = nil
                listener.stop()
                self._listener = nil
            }

            self.updateBonjour()
        }
    }

    public func databaseServerDidStart(_ server: HorosDatabaseServer) {
        if server !== _listener { return } // a stopped server's late callback
        NSLog("Horos database shared on port %ld", server.port)
        updateBonjour()
    }

    public func databaseServer(_ server: HorosDatabaseServer, didFailWithPOSIXError posixError: Int32, description: String) {
        if server !== _listener { return }
        NSLog("Warning: unable to share the Horos database on port 8780: %@", description)
        // The server stopped itself. Without a listener the advertisement goes: the
        // user is told why, and turning sharing off and on again tries the port once more.
        processGraph.appController?.reportListenBindFailure(forService: ListenBindFailure.databaseSharingService,
                                                           port: 8780,
                                                           errnoCode: posixError)
        _listener?.delegate = nil
        _listener = nil
        updateBonjour()
    }

    public func databaseServer(_ server: HorosDatabaseServer, isWaitingWithPOSIXError posixError: Int32, description: String) {
        if server !== _listener { return }
        NSLog("Horos database sharing is waiting for the network: %@", description)
        updateBonjour() // port 0: the advertisement is withdrawn until the listener is ready again
    }

    @objc public func updateBonjour() {
        // A service created while sharing is disabled retains port zero forever.
        // Drop inactive/stale advertisements and create one only for a listener that is ready,
        // under the name the preferences hold now.
        let listenerPort = _listener?.port ?? 0
        let name = UserDefaults.bonjourSharingName()
        horos_OsiriXDBCurrentPort = Int32(truncatingIfNeeded: listenerPort)
        serviceName = name as NSString?
        defer { noteService() }
        if SharedDatabaseAnnouncement.mustWithdraw(advertisedPort: _bonjour?.port, advertisedName: _bonjour?.name,
                                                   listenerPort: listenerPort, name: name) {
            _bonjour?.delegate = nil
            _bonjour?.stop()
            _bonjour = nil
            _advertisement?.stop()
            _advertisement = nil
        }
        if listenerPort == 0 { return }
        if _bonjour == nil, let listener = _listener {
            // The advertisement is DNSServiceRegister: it refuses a port no
            // listener is on, takes the name the daemon gives it on a collision, and
            // retries only a transient daemon failure. The deprecated -netService
            // accessor keeps returning an NSNetService for its remaining callers.
            _advertisement = BonjourAdvertisement(name: name ?? "", type: SharedDatabaseAnnouncement.serviceType, port: listener.port)
            _bonjour = NetService(domain: "", type: SharedDatabaseAnnouncement.serviceType, name: name ?? "",
                                  port: Int32(truncatingIfNeeded: listener.port))
            _bonjour?.delegate = self
        }

        let preferences = processGraph.preferences
        let announcement = SharedDatabaseAnnouncement(aeTitle: preferences[NetworkPreferences.aeTitle],
                                                      dicomPort: preferences[NetworkPreferences.aePort],
                                                      uid: AppController.uid())

        let record = announcement.txtRecord
        if _bonjour?.setTXTRecord(Self.dataFromTXTRecordDictionary(record)) != true {
            NSLog("Warning: Horos Bonjour net service setTXTRecordData FAILED")
        }

        _advertisement?.publish(txtRecord: record)
    }

    /// +[NSNetService dataFromTXTRecordDictionary:], given the values as they are
    /// (strings): the Swift overlay takes only Data values.
    private static func dataFromTXTRecordDictionary(_ record: [String: String]) -> Data? {
        return (NetService.self as AnyObject).perform(NSSelectorFromString("dataFromTXTRecordDictionary:"), with: record)?
            .takeUnretainedValue() as? Data
    }

    /** The native DNS-SD advertisement this publisher uses; nil while sharing is off. */
    @objc public var advertisement: BonjourAdvertisement? {
        return _advertisement
    }

    @available(*, deprecated)
    @objc public func netService() -> NetService? {
        return _bonjour
    }

    public func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        if sender !== _bonjour { return } // a delayed callback from an earlier service
        NSLog("Warning: Horos Bonjour net service did not publish, %@", errorDict as NSDictionary)
        _bonjour?.delegate = nil
        _bonjour?.stop()
        _bonjour = nil
        noteService()
    }

    public func netServiceDidStop(_ sender: NetService) {
        NSLog("Horos Bonjour net service did stop")
    }

    /// The TXT record of a shared database Bonjour found, as the Sources list
    /// keeps it (SharedDatabaseServiceRecord). A text key without a value is
    /// empty text; one that is not UTF-8 raises, as it always did.
    @objc(dictionaryFromXTRecordData:)
    public nonisolated class func dictionaryFromXTRecordData(_ data: Data?) -> NSDictionary {
        let d = NSMutableDictionary()
        // The Objective-C method, not the Swift overlay: a key without a value
        // comes as NSNull, which the overlay's [String: Data] cannot hold, and
        // nil raises as it did.
        guard let dict = (NetService.self as AnyObject).perform(NSSelectorFromString("dictionaryFromTXTRecordData:"), with: data)?
                .takeUnretainedValue() as? [String: Any] else { return d }

        let entries = dict.mapValues { ($0 as? Data).map(SharedDatabaseServiceRecord.Value.data) ?? .none }
        do {
            for (key, value) in try SharedDatabaseServiceRecord.decode(entries) {
                switch value {
                case .text(let text): d[key] = text
                case .data(let bytes): d[key] = bytes
                case .none: d[key] = NSNull()
                }
            }
        } catch {
            switch error {
            case .notUTF8(let key):
                NSException(name: .invalidArgumentException,
                            reason: "*** -[__NSDictionaryM setObject:forKey:]: object cannot be nil (key: \(key))", userInfo: nil).raise()
            }
        }

        return d
    }

    /// Sends now, after the sends the clients already ordered, and returns once
    /// it is done.
    @objc(sendDICOMFilesToOsiriXNode:)
    public nonisolated func sendDICOMFiles(toOsiriXNode todo: NSDictionary) {
        sender.sendAndWait(calledAET: todo.object(forKey: "AETitle") as? String,
                           hostname: todo.object(forKey: "Address") as? String,
                           port: (todo.object(forKey: "Port") as? NSString)?.intValue ?? 0,
                           files: todo.object(forKey: "Files") as? [Any],
                           transferSyntax: (todo.object(forKey: "TransferSyntax") as? NSString)?.intValue ?? 0)
    }
}

/// What a connection of the shared database receives from the publisher that
/// serves it, instead of reaching for the application's singletons.
struct SharedDatabaseServing: Sendable {
    let processGraph: ProcessGraph
    let sender: SharedDatabaseDICOMSender

    /// The database this app shares, and the only one a request reaches: the
    /// default database, whichever local database the browser shows.
    ///
    /// A peer reads this database and no other: the index it copies (`DATAB`),
    /// its size (`DBSIZ`) and date (`VERSI`), the files it names (`DICOM`,
    /// `DCMSE`, `MFILE`) and the objects it changes (`SETVA`, `PATNT`,
    /// `ADDAL`, `REMAL`).
    /// The files it sends (`SENDD`, `SENDG`) are therefore written into this
    /// database's folder and indexed in it, where the peer finds them. Writing
    /// them into the folder of the database the browser shows, while the index
    /// is this one, left them in one database and their index in another.
    /// It needs no main actor: the browser is not asked.
    var sharedDatabase: DicomDatabase? {
        processGraph.defaultDatabase
    }
}

/// The DICOM sends that clients of the shared database order (`DCMSE`), one at
/// a time, as the publisher's lock made them.
///
/// The actor runs on a serial queue of its own: a send lasts as long as its
/// transfer, and it does not hold a thread of the shared pool meanwhile. The
/// Objective-C entry, which always returned once its send was done, waits on
/// the same queue.
actor SharedDatabaseDICOMSender {
    private nonisolated let queue = DispatchSerialQueue(label: "org.horosproject.shared-database.dicom-send", qos: .utility)
    private nonisolated let processGraph: ProcessGraph

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    init(processGraph: ProcessGraph) {
        self.processGraph = processGraph
    }

    /// Queues the send a client ordered and returns at once.
    nonisolated func enqueue(_ order: SharedDatabaseSendOrder) {
        Task { await self.send(order) }
    }

    private func send(_ order: SharedDatabaseSendOrder) {
        Self.run(calledAET: order.aeTitle, hostname: order.address, port: order.portNumber, files: order.files,
                 transferSyntax: order.transferSyntaxNumber, processGraph: processGraph)
    }

    /// Sends after the sends already queued, and returns once it is done.
    nonisolated func sendAndWait(calledAET: String?, hostname: String?, port: Int32, files: [Any]?, transferSyntax: Int32) {
        let processGraph = processGraph
        queue.sync {
            Self.run(calledAET: calledAET, hostname: hostname, port: port, files: files,
                     transferSyntax: transferSyntax, processGraph: processGraph)
        }
    }

    private nonisolated static func run(calledAET: String?, hostname: String?, port: Int32, files: [Any]?,
                                        transferSyntax: Int32, processGraph: ProcessGraph) {
        autoreleasepool {
            guard let database = processGraph.defaultDatabase else {
                // +[NSDictionary dictionaryWithObject:forKey:] refused the nil database.
                NSLog("NSInvalidArgumentException (in -[BonjourPublisher sendDICOMFilesToOsiriXNode:]): there is no database to send from")
                return
            }
            let storeSCU = DCMTKStoreSCU(callingAET: processGraph.preferences[NetworkPreferences.aeTitle],
                                         calledAET: calledAET,
                                         hostname: hostname,
                                         port: port,
                                         filesToSend: files,
                                         transferSyntax: transferSyntax,
                                         compression: 1.0,
                                         extraParameters: ["DicomDatabase": database]) // nil == TLS not supported !

            do {
                try storeSCU.sendFiles()
            } catch {
                let failure = error as? StoreSendFailure
                NSLog("Bonjour DICOM Send FAILED")
                NSLog("%@", (failure?.category.rawValue ?? "") as NSString)
                NSLog("%@", (failure?.logReason ?? LogText.error(error)) as NSString)
            }
        }
    }
}

// What the objects of the index answer that the server asks of them: sent as
// Objective-C sent them, by message, without a class check.
@objc private protocol O2SharedDatabaseImage {
    var pathNumber: NSNumber? { get }
    func path() -> String?
}

@objc private protocol O2SharedDatabaseStudy {
    func archiveAnnotationsAsDICOMSR()
}

// How a request of O2DatabaseConnection ends early. The Objective-C class raised
// O2InvalidRequest and let any other exception reach -run.
// @unchecked Sendable, which Error requires: NSException is not declared
// Sendable. The interrupt is thrown and caught on the one worker thread that
// runs the request, and the exception it carries is never changed after it
// was raised.
private enum O2Interrupt: Error, @unchecked Sendable {
    // A request that breaks the protocol: the connection is closed, nothing
    // further of it is read or executed.
    case invalidRequest(String) // O2InvalidRequest
    case exception(NSException)
}

// One request of one client. It runs synchronously on a worker of HorosDatabaseServer: it reads from its
// HorosDatabasePeer until the request is complete, answers, and ends the stream. What the bytes say -
// the command, its parameters, every length, count and string, and the shape of each answer - is read
// and written by IsiXDICOMNetwork (SharedDatabaseRequestParser, SharedDatabaseReply); this class does
// what a request asks of the database and of the files.
@objc(O2DatabaseConnection)
public final class O2DatabaseConnection: NSObject {
    private var _parser = SharedDatabaseRequestParser()
    private var _done = false // the request is complete and answered
    private var _closed = false // the request was refused or broke the protocol: nothing more is read or sent
    private let _readBuffer = NSMutableData()
    private var _readOffset = 0 // bytes of _readBuffer the parser consumed, removed once per pass
    private let _peer: HorosDatabasePeer
    private let _serving: SharedDatabaseServing
    private var _requestPaths: SharedDatabaseRequestPaths? // the folders this request's paths resolve against
    private var _linkedPaths: NSMutableSet? // its absolute paths outside them
    private var _servedPaths: [String] = [] // the files a DICOM or DCMSE request names, resolved as they come
    private var _savedFiles: [String] = [] // the files of an upload, written as they come
    private static let snapshots = SharedDatabaseSnapshots()
    private var _sharedDatabase: DicomDatabase? // the shared database, read once per request
    private var _sharedDatabaseKnown = false
    private var _requestDatabase: DicomDatabase? // its index, a private-queue context of this connection

    /// A connection served with the process's own dependencies, for a caller
    /// that is not the publisher. Its DICOM sends are queued on a queue of its own.
    @objc(servePeer:)
    public class func serve(_ peer: HorosDatabasePeer) {
        let processGraph = ProcessGraph.process
        serve(peer, serving: SharedDatabaseServing(processGraph: processGraph,
                                                   sender: SharedDatabaseDICOMSender(processGraph: processGraph)))
    }

    static func serve(_ peer: HorosDatabasePeer, serving: SharedDatabaseServing) {
        let connection = O2DatabaseConnection(peer: peer, serving: serving)
        connection.run()
    }

    private init(peer: HorosDatabasePeer, serving: SharedDatabaseServing) {
        _peer = peer
        _serving = serving
        super.init()
    }

    private func _rejectRequest(_ reason: String) -> O2Interrupt {
        return .invalidRequest(reason)
    }

    /// Whether the server asks for a password, and which, as the preferences hold them now.
    private static func access() -> SharedDatabaseAccess {
        SharedDatabaseAccess(isPasswordProtected: UserDefaults.bonjourSharingIsPasswordProtected(),
                             password: UserDefaults.bonjourSharingPassword())
    }

    // Everything still unconsumed in the receive buffer for the current request.
    // Reads arrive in blocks, and a block bounds nothing about the request.
    private func _closeIfBufferExceedsLimit() {
        let limit = _parser.maximumBufferedBytes
        if availableSize > limit {
            NSLog("Shared database: request from %@ closed: more than %ld bytes buffered", address, limit)
            close()
        }
    }

    // The request, on this worker, from its first byte to the end of its answer. Every wait for the
    // network ends: the peer times out after its idle limit of monotonic time, fails with the
    // connection, or is cancelled when sharing stops. Nothing thrown here reaches the Swift worker.
    private func run() {
        defer {
            _peer.cancel()
            // Until the complete upload reaches the index these are private
            // to this request, including when its peer disappears mid-file.
            for file in _savedFiles { try? FileManager.default.removeItem(atPath: file) }
        }
        do {
            while !_done && !_closed {
                let ended = try autoreleasepool { () throws -> Bool in
                    let before = _readBuffer.length
                    do {
                        try _peer.appendReceivedData(to: _readBuffer)
                    } catch {
                        NSLog("Shared database: request from %@ ended: %@", address, LogText.error(error))
                        return true
                    }
                    if _readBuffer.length == before {
                        // A client that goes away in the middle of a request never completes it.
                        if !_parser.isAwaitingCommand || availableSize != 0 {
                            NSLog("Shared database: %@ disconnected before completing its request", address)
                        }
                        return true
                    }
                    try handleData()
                    // Consumed bytes go once per pass: removing them read by read moved the
                    // rest of the request every time, which for 2000 paths cost more than
                    // parsing them.
                    if _readOffset != 0 {
                        _readBuffer.replaceBytes(in: NSRange(location: 0, length: _readOffset), withBytes: nil, length: 0)
                        _readOffset = 0
                    }
                    return false
                }
                if ended { return }
            }
            if _closed {
                return
            }
            do {
                try _peer.finish()
            } catch {
                NSLog("Shared database: answer to %@ not completed: %@", address, LogText.error(error))
            }
        } catch O2Interrupt.exception(let exception) {
            LogText.log(exception, stack: true, in: "-[O2DatabaseConnection run]")
        } catch {
            NSLog("Shared database: request from %@ ended: %@", address, LogText.error(error))
        }
    }

    // What the handlers used of N2Connection, over the peer.
    private var address: String { return _peer.address }
    private var availableSize: Int { return _readBuffer.length - _readOffset }

    // Sends before returning, in blocks the peer waits for: a slow reader holds the request back
    // instead of an ever larger buffer. A failed send ends the request.
    private func writeData(_ data: Data?) {
        guard !_closed, let data, data.count > 0 else {
            return
        }
        do {
            try _peer.writeData(data)
        } catch {
            NSLog("Shared database: sending to %@ failed: %@", address, LogText.error(error))
            close()
        }
    }

    // Refuses the request: nothing more of it is read or answered, and the stream is not ended
    // cleanly, so the client sees the connection close without a response.
    private func close() {
        _closed = true
        _peer.cancel()
    }

    // Reads what has arrived, as far as it goes: each uploaded file is written and each requested
    // path resolved as soon as it is complete, and a complete request is executed and answered.
    private func handleData() throws {
        do {
            while !_done && !_closed {
                let unread = UnsafeRawBufferPointer(start: _readBuffer.bytes + _readOffset, count: availableSize)
                let (event, consumed) = _parser.next(unread, access: Self.access)
                _readOffset += consumed
                switch event {
                case .needsMoreData:
                    _closeIfBufferExceedsLimit()
                    return
                case .refused:
                    close()
                    return
                case .rejected(let reason):
                    throw _rejectRequest(reason)
                case .uploadedFile(let range):
                    try _saveUploadedFile(UnsafeRawBufferPointer(rebasing: unread[range]))
                case .namedFile(let range, let name):
                    try _saveUploadedFile(UnsafeRawBufferPointer(rebasing: unread[range]), named: name)
                case .requestedPaths(let paths):
                    for path in paths {
                        _servedPaths.append(try _servedPathForRequestedPath(path))
                    }
                case .complete(let request):
                    // The handlers that read or change the index run inside its
                    // context's queue, the objects of the request never leave it.
                    if _parser.command?.usesIndex == true {
                        try _onRequestDatabaseQueue { try _execute(request) }
                    } else {
                        try _execute(request)
                    }
                    _done = true
                }
            }
        } catch O2Interrupt.invalidRequest(let reason) {
            NSLog("Shared database: request from %@ closed: %@", address, reason)
            close()
        }
        // A complete request is answered by now: -run ends the stream.
    }

    private func _execute(_ request: SharedDatabaseRequest) throws {
        switch request {
        case .authorizationVersion:
            writeData(SharedDatabaseReply.authorizationVersion)
        case .database:
            try DATAB()
        case .databaseSize:
            try DBSIZ()
        case .destinationInfo:
            try GETDI()
        case .modificationTime:
            try VERSI()
        case .databaseVersion:
            writeData(SharedDatabaseReply.databaseVersion(_serving.processGraph.preferences[DatabasePreferences.databaseVersion]))
        case .isPasswordProtected:
            // is this database protected by a password
            writeData(SharedDatabaseReply.answer(UserDefaults.bonjourSharingIsPasswordProtected()))
        case .password(let offered):
            writeData(SharedDatabaseReply.answer(Self.access().accepts(offered)))
        case .upload(let generatedByViewer, _):
            try SEND(generatedByViewer: generatedByViewer)
        case .message:
            break // is this used ? nah
        case .album(let adding, let parameters):
            try ALBUM(adding: adding, parameters: parameters)
        case .setAttribute(let objectID, let value, let key):
            try SETVA(objectID: objectID, value: value, key: key)
        case .patientCorrection(let correction):
            try PATNT(correction)
        case .replacedImages(let replaced):
            try RMIMG(replaced)
        case .fileDate(let path):
            try MFILE(path)
        case .dicomSend(let order):
            try DCMSE(order)
        case .fetch(let destinations):
            try DICOM(destinations: destinations)
        }
    }

    // The database of this request (SharedDatabaseServing.sharedDatabase), read once: the files of
    // an upload are written into its folder and indexed in its index, the paths a request names
    // resolve against its folders, and every answer describes it. Nothing reads another.
    private func _database() throws -> DicomDatabase? {
        if !_sharedDatabaseKnown {
            let serving = _serving
            _sharedDatabase = try HorosObjCException.throwing(O2Interrupt.exception) { serving.sharedDatabase }
            _sharedDatabaseKnown = true
        }
        return _sharedDatabase
    }

    private func _requestIndexDatabase() throws -> DicomDatabase {
        if let database = _requestDatabase {
            return database
        }
        let shared = try _database()
        guard let database = try HorosObjCException.throwing(O2Interrupt.exception, { shared?.privateQueueIndependentDatabase() }) as? DicomDatabase else {
            throw Self.nilObject()
        }
        _requestDatabase = database
        return database
    }

    private func _onRequestDatabaseQueue(_ body: () throws -> Void) throws {
        let database = try _requestIndexDatabase()
        var failure: Error?
        // An exception still goes on to -run, raised again outside the queue.
        N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
            do { try body() } catch { failure = error }
        }
        if let failure {
            throw failure
        }
    }

    /// -[NSMutableArray addObject:] raised on nil.
    private static func nilObject() -> O2Interrupt {
        return .exception(NSException(name: .invalidArgumentException,
                                      reason: "*** -[__NSArrayM insertObject:atIndex:]: object cannot be nil", userInfo: nil))
    }

    // Written from the receive buffer, where the parser found the file, without a copy, into the
    // folder of the database whose index SEND adds it to. One that is not DICOM is read by its
    // extension and identified by the name it arrived with, which is written in it as a local import
    // does, and keeps the date it was created. One of a format that is not read is not kept: the
    // answer has no image of it, by which the client knows.
    private func _saveUploadedFile(_ bytes: UnsafeRawBufferPointer, named name: SharedDatabaseFileName? = nil) throws {
        if let name, !ImportFormats.isTakenFromClient(name.pathExtension) {
            NSLog("Shared database: %@ sent a file of a format that is not taken", address)
            return
        }
        let database = try _database()
        let dstPath = try HorosObjCException.throwing(O2Interrupt.exception) { database?.uniquePathForNewDataFile(withExtension: name?.pathExtension ?? "dcm") }

        let data = bytes.isEmpty ? NSData()
            : NSData(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes.baseAddress!), length: bytes.count, freeWhenDone: false)
        guard let dstPath else { throw Self.nilObject() }
        try data.write(to: URL(fileURLWithPath: dstPath), options: .atomic)
        _savedFiles.append(dstPath)
        if let name {
            ImportedFileNames.remember(ImportedFileOrigin(name: name.name, folderKey: name.folderKey), forPath: dstPath)
            // The date of its study, which would be that of its arrival.
            if let created = name.created { try? FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: dstPath) }
        }
    }

    // Asks the browser, on the main actor, to show what a request changed.
    private func _refreshBrowser() {
        let processGraph = _serving.processGraph
        Task { @MainActor in processGraph.currentBrowser?.refreshDatabase(nil) }
    }

    // The file a request names. A relative path is an image of
    // DATABASE.noindex by its name, or an older client's ROI; an absolute path is
    // used as it is. A path of another shape, or with a `.` or `..` component, closes
    // the request. An absolute path outside the database's folders is kept for
    // -_requireLinkedPaths, which decides once every path of the request is known.
    private func _servedPathForRequestedPath(_ requested: String) throws -> String {
        if _requestPaths == nil {
            // Once per request: a DCMSE names a path per image.
            let database = try _database()
            _requestPaths = try HorosObjCException.throwing(O2Interrupt.exception) {
                SharedDatabaseRequestPaths(databaseDirectory: ((database?.sqlFilePath ?? "") as NSString).deletingLastPathComponent as NSString,
                                           dataDirectory: database?.dataDirPath() as NSString?,
                                           folderSize: Int(BrowserController.defaultFolderSizeForDB()))
            }
        }
        var resolved: NSString?
        let kind = _requestPaths!.kind(ofRequestedPath: requested as NSString, resolvedPath: &resolved)
        guard kind != .refused, let resolved else {
            // The path is what the peer sent: the log is told how long it is.
            throw _rejectRequest("a path of \(LogText.shape(of: requested)) does not name a file of the database")
        }
        if kind == .linked {
            if _linkedPaths == nil {
                _linkedPaths = NSMutableSet()
            }
            _linkedPaths!.add(resolved)
        }
        return resolved as String
    }

    // Absolute paths outside the database's folders are read only for the images
    // the index links in place, by exactly that path (HorosSharedDatabaseLinkedPaths
    // keeps the ones it has confirmed); one unknown path closes the whole request,
    // before any of it is answered.
    private func _requireLinkedPaths() throws {
        guard let linkedPaths = _linkedPaths, linkedPaths.count > 0 else {
            return
        }
        let database = try _database()
        var raised: NSException?
        let known = SharedDatabaseLinkedPaths.shared.containsAll(linkedPaths, indexFile: (database?.sqlFilePath ?? "") as NSString) { paths in
            // Only the paths, as dictionaries: no image is materialized.
            var found: [Any] = []
            // An exception of the lookup ends the request, as it did, once the
            // shared cache is left consistent.
            raised = HorosObjCException.caught {
                // Only values come back: a private-queue context, fetched on its queue.
                let index = database?.privateQueueIndependentDatabase() as? DicomDatabase
                let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Image")
                request.predicate = NSPredicate(format: "pathString IN %@", paths)
                request.resultType = .dictionaryResultType
                request.propertiesToFetch = ["pathString"]
                // -executeFetchRequest:error:, as before (NSManagedObjectContext.fetch
                // sends -executeRequest:error:).
                let rows = (try? index?.managedObjectContext.__execute(request)) as? [[String: Any]]
                found = rows?.compactMap { $0["pathString"] } ?? []
            }
            return found
        }
        if let raised {
            throw O2Interrupt.exception(raised)
        }
        if !known {
            // How many, not which: they are paths of files outside the database.
            throw _rejectRequest(String(format: "a path outside the database that no image links to, among %ld", linkedPaths.count))
        }
    }

    private func indexPath() throws -> String {
        let database = try _requestIndexDatabase()
        let path = try HorosObjCException.throwing(O2Interrupt.exception) {
            database.save()
            return database.sqlFilePath
        }
        guard let path, !path.isEmpty else { throw Self.nilObject() }
        return path
    }

    private func DATAB() throws {
        let path = try indexPath()
        let bytes = try Self.snapshots.take(path: path, address: address) ?? DatabaseIndexBackup.sharedIndex(atPath: path)
        writeData(bytes)
    }

    private func DBSIZ() throws {
        let path = try indexPath()
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        let onDisk = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let fileSize: UInt64
        if SharedDatabaseReply.indexSizeValue(onDisk) == SharedDatabaseReply.indexTooLargeForReply {
            fileSize = onDisk
        } else {
            fileSize = try Self.snapshots.size(path: path, address: address) {
                try DatabaseIndexBackup.sharedIndex(atPath: path)
            }
        }

        // Four bytes, read unsigned by the client: an index of 4 GiB or more is
        // answered with the value that says so, never with its size wrapped.
        if SharedDatabaseReply.indexSizeValue(fileSize) == SharedDatabaseReply.indexTooLargeForReply {
            NSLog("Shared database: the index (%llu bytes) is too large to be shared with %@", fileSize, address)
        }
        writeData(SharedDatabaseReply.indexSize(fileSize))
    }

    private func GETDI() throws {
        let preferences = _serving.processGraph.preferences
        let syntax = DCMTKStoreSCU.sendSyntax(forListenerSyntax: Int32(truncatingIfNeeded: preferences[NetworkPreferences.preferredSyntaxForIncoming]))
        let entries = SharedDatabaseReply.destinationInfo(aeTitle: preferences[NetworkPreferences.aeTitle],
                                                          port: preferences[NetworkPreferences.aePort],
                                                          transferSyntax: syntax)
        let dictionary = NSDictionary(objects: entries.map(\.value), forKeys: entries.map { $0.key as NSString })

        // NSArchiver data, which released clients decode with NSUnarchiver. This
        // client reads it with SharedDatabaseDestinationInfo, which accepts a
        // dictionary of strings and nothing else.
        writeData(try HistoricalArchive.archivedData(withRootObject: dictionary))
    }

    private func VERSI() throws {
        let idatabase = try _requestIndexDatabase()

        // The time of the last import is kept by the main database: the one
        // of this request was made for it and has seen no import. The other
        // changes, a comment or a deletion, only save the index.
        let lastImport = ((idatabase.isMainDatabase() ? idatabase : idatabase.mainDatabase as? DicomDatabase) ?? idatabase).timeOfLastModification

        writeData(SharedDatabaseReply.modificationTime(SharedIndexDates.date(lastImport: lastImport, indexAt: idatabase.sqlFilePath)))
    }

    private func SEND(generatedByViewer: Bool) throws {
        let idatabase = try _requestIndexDatabase()

        let savedFiles = _savedFiles
        // The database now owns the files. Even a failed reply must not
        // remove files it has already indexed.
        _savedFiles.removeAll()
        var added: [Any]?
        let objects = try AnnotationsSRPruning.indexingUpload(generatedByViewer ? savedFiles : []) {
            try HorosObjCException.throwing(O2Interrupt.exception) { () -> [Any]? in
                added = DatabaseIngest.process.index(savedFiles, preset: generatedByViewer ? .sharedDatabaseGenerated : .sharedDatabaseReceived, in: idatabase)
                return idatabase.objects(withIDs: added) as [Any]?
            }
        } ?? []

        var pathNumbers: [Int32] = []
        for image in objects {
            // The index keeps the number alone of a DICOM file, and the name of any other.
            let number = try HorosObjCException.throwing(O2Interrupt.exception) { () -> Int32 in
                let image = unsafeBitCast(image as AnyObject, to: O2SharedDatabaseImage.self)
                return image.pathNumber?.int32Value ?? (image.path() as NSString?)?.intValue ?? 0
            }
            pathNumbers.append(number)
        }

        writeData(SharedDatabaseReply.upload(pathNumbers: pathNumbers))

        // A client writes the annotations SR of a study it shows and sends it here: it takes the place of the
        // study's earlier ones, as one written here does, since the client cannot remove them from this index.
        if generatedByViewer {
            AnnotationsSRPruning.settleUpload(added, in: idatabase)
        }
    }

    /// The album parameters of ADDAL and REMAL: a property list whose albumStudies,
    /// albumUID and albumName are read as -objectForKey: read them. The last is of an
    /// album the client made, which has no identifier here.
    private func _albumParameters(_ object: String) throws -> (studies: Any?, albumUID: Any?, albumName: String?) {
        guard let d = try? PropertyListSerialization.propertyList(from: Data(object.utf8), options: [], format: nil) else {
            throw O2Interrupt.exception(NSException(name: .genericException, reason: "can't parse parameters", userInfo: nil))
        }
        guard let parameters = d as? [String: Any] else {
            // -objectForKey: sent to a property list that is not a dictionary.
            throw O2Interrupt.exception(NSException(name: .invalidArgumentException,
                                                    reason: "-[\(type(of: d as AnyObject)) objectForKey:]: unrecognized selector sent to instance",
                                                    userInfo: nil))
        }
        return (parameters["albumStudies"], parameters["albumUID"], parameters["albumName"] as? String)
    }

    private func ALBUM(adding: Bool, parameters object: String) throws {
        let (studies, albumUID, albumName) = try _albumParameters(object)

        let idatabase = try _requestIndexDatabase()

        var rejection: String?
        HorosObjCException.logged(adding ? "-[O2DatabaseConnection ADDAL]" : "-[O2DatabaseConnection REMAL]", stack: true) {
            // Everything the request names is found before any of it changes: a client names the objects by their
            // numbers in the index it copied, and one this index does not have says that they are no longer those.
            var album = idatabase.object(withID: albumUID) as? NSObject // [context objectWithID: [[context persistentStoreCoordinator] managedObjectIDForURIRepresentation: [NSURL URLWithString: albumUID]]];
            if album == nil, albumUID != nil || albumName == nil {
                rejection = "it names an album the index does not have"
                return
            }
            var named: [AnyObject] = []
            if let studies {
                guard let uris = studies as? [Any] else {
                    // Fast enumeration of a value that is not a collection.
                    NSException(name: .invalidArgumentException,
                                reason: "-[\(type(of: studies as AnyObject)) countByEnumeratingWithState:objects:count:]: unrecognized selector sent to instance",
                                userInfo: nil).raise()
                    return
                }
                for uri in uris {
                    guard let study = idatabase.object(withID: uri) as AnyObject? else { // (DicomStudy*) [context objectWithID: [[context persistentStoreCoordinator] managedObjectIDForURIRepresentation: [NSURL URLWithString: uri]]];
                        rejection = "it names a study the index does not have"
                        return
                    }
                    named.append(study)
                }
            }

            // One the client made is made here too, and has nothing to take out before that.
            if let albumName, albumUID == nil {
                album = CoreDataAlbumStore(database: idatabase).sharedAlbum(named: albumName, creating: adding)
                guard album != nil || !adding else {
                    rejection = "it adds to an album of a name that takes no studies"
                    return
                }
            }
            guard let album else { return }

            let albumStudies = album.mutableSetValue(forKey: "studies")
            for study in named {
                if adding {
                    albumStudies.add(study)
                } else {
                    albumStudies.remove(study)
                }
                unsafeBitCast(study, to: O2SharedDatabaseStudy.self).archiveAnnotationsAsDICOMSR()
            }

            _ = idatabase.save(nil)

            self._refreshBrowser()
        }
        if let rejection {
            throw _rejectRequest(rejection)
        }
    }

    private func SETVA(objectID objectId: String, value: String?, key: String) throws {
        var value = value // nil is a value here: it clears reportURL

        // Only the keys the client sets, each with its type: any other key
        // path closes the request before the database is touched.
        let kind = SharedDatabaseRequests.settableKind(forKey: key)
        if kind == .refused {
            throw _rejectRequest("key \(key) cannot be set remotely")
        }

        let idatabase = try _requestIndexDatabase()

        // The request -_rejectRequest: raised inside the @try, which let it through.
        var rejection: String?
        HorosObjCException.logged("-[O2DatabaseConnection SETVA]", stack: true) {
            guard let item = idatabase.object(withID: objectId) as? NSObject else { // [context objectWithID: [[context persistentStoreCoordinator] managedObjectIDForURIRepresentation: [NSURL URLWithString: object]]];
                rejection = "it names an object the index does not have"
                return
            }

            if kind == .number {
                item.setValue(NSNumber(value: (value as NSString?)?.intValue ?? 0), forKeyPath: key)
            } else if kind == .text {
                item.setValue(value, forKeyPath: key)
            } else { // reportURL
                let reports = idatabase.reportsDirPath() ?? ""
                if value == nil {
                    // The report file goes only if it is one of the database's reports, and of no other study.
                    let current = item.value(forKey: "reportURL") as? String
                    if SharedDatabaseRequests.isPath(current, insideReportsDirectory: reports) {
                        let study = item as? NSManagedObject
                        ReportFileUse.remove(current!, besides: study, in: study?.managedObjectContext)
                    } else if current != nil {
                        NSLog("Shared database: %@ cleared a report outside the reports folder; the file is kept", self.address)
                    }
                } else {
                    value = SharedDatabaseRequests.reportPath(forName: value!, reportsDirectory: reports)
                    if value == nil {
                        rejection = "report name that does not stay in the reports folder"
                        return
                    }
                }

                item.setValue(value, forKey: "reportURL")
            }

            _ = idatabase.save(nil)
        }
        if let rejection {
            throw _rejectRequest(rejection)
        }

        _refreshBrowser()
    }

    private func PATNT(_ correction: SharedDatabasePatientCorrection) throws {
        let idatabase = try _requestIndexDatabase()
        let left = SharedPatientCorrection.apply(correction, in: idatabase) {
            writeData(SharedDatabaseReply.patientCorrection(accepted: true))
        } working: {
            writeData(SharedDatabaseReply.integer(SharedDatabaseReply.patientCorrectionUnderWay))
        }
        guard let left else {
            writeData(SharedDatabaseReply.patientCorrection(accepted: false))
            return
        }
        writeData(SharedDatabaseReply.patientCorrection(filesLeft: left))
        _refreshBrowser()
    }

    private func RMIMG(_ replaced: SharedDatabaseReplacedImages) throws {
        let idatabase = try _requestIndexDatabase()
        // The viewers save their ROIs in the index and may ask about them: nothing waits for the
        // main thread with the queue of the index's context.
        var shown = Set<URL>()
        try _onRequestDatabaseQueue { shown = SharedReplacedImages.series(losing: replaced, in: idatabase) }
        // Without an answer the client asks again later.
        guard shown.isEmpty || onMainRunLoopSync({ [shown] in SharedReplacedImages.closeViewers(of: shown) }) else { return }
        var known: Bool?
        try _onRequestDatabaseQueue { known = SharedReplacedImages.remove(replaced, in: idatabase) }
        guard let known else { return }
        writeData(SharedDatabaseReply.answer(known))
        if known, !replaced.images.isEmpty { _refreshBrowser() }
    }

    private func MFILE(_ requested: String) throws {
        var path = requested

        if (path as NSString).length > 0 {
            if (path as NSString).character(at: 0) != UInt16(UInt8(ascii: "/")) {
                let database = try _database()
                path = ((database?.baseDirPath as NSString?)?.appendingPathComponent(path)) ?? ""
            }
        }
        path = try _servedPathForRequestedPath(path)
        try _requireLinkedPaths()

        let fattrs = try? FileManager.default.attributesOfItem(atPath: path)
        let date = fattrs?[FileAttributeKey.modificationDate] as? NSObject
        let content = SharedDatabaseReply.fileDate(date?.description)

        writeData(content)
    }

    private func DCMSE(_ order: SharedDatabaseSendOrder) throws {
        try _requireLinkedPaths()

        var order = order.resolvingLoopback(peerAddress: address)
        order.files = _servedPaths

        _serving.sender.enqueue(order)
    }

    private func DICOM(destinations: [String]) throws {
        // Nothing is written before every path is known to be served.
        try _requireLinkedPaths()

        writeData(SharedDatabaseReply.fetchCount(_servedPaths.count))
        for (path, destination) in zip(_servedPaths, destinations) {
            let content = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
            writeData(SharedDatabaseReply.fetchedFileLength(content?.count ?? 0))
            writeData(content)

            let frame = SharedDatabaseReply.destinationPath(destination)
            writeData(frame.length)
            writeData(frame.path)
        }
    }
}
