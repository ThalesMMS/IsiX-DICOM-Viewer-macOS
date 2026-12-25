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
import Synchronization
import IsiXDatabase
import IsiXDICOMFile
import IsiXDICOMNetwork
import IsiXImaging
import IsiXPreferences

/// How many requests that are not urgent may be connected to one remote database at once.
private let MAX_SIMULTANEOUS_NONURGENT_CONNECTIONS = 4

/// What ends a request of the shared-database client. The Swift side throws
/// it; the Objective-C entry points raise it as the exception the former
/// client raised: `failed` with that exception's name and reason, `raised` as
/// the exception Objective-C code raised under a guard.
/// @unchecked Sendable, which Error requires: NSException is not declared
/// Sendable, and the failure is thrown and caught on the thread of its request.
private enum SharedDatabaseClientFailure: Error, @unchecked Sendable {
    case failed(NSExceptionName, String)
    case raised(NSException)

    /// What -addObject: of a mutable array raised on nil.
    static let nilObject = failed(.invalidArgumentException, "*** -[__NSArrayM insertObject:atIndex:]: object cannot be nil")
    static let notConnected = failed(.objectInaccessibleException, NSLocalizedString("Failed to connect to the remote host. Is database sharing activated on the distant computer?", comment: ""))
    static let noFile = failed(.invalidArgumentException, "File not available.")
    static let invalidResponse = failed(.internalInconsistencyException, NSLocalizedString("Invalid response data from remote host.", comment: ""))

    /// The exception an Objective-C caller receives for `error`.
    static func exception(for error: Error) -> NSException {
        switch error as? SharedDatabaseClientFailure {
        case .failed(let name, let reason)?:
            return NSException(name: name, reason: reason, userInfo: nil)
        case .raised(let exception)?:
            return exception
        case nil:
            return NSException(name: .genericException, reason: error.localizedDescription, userInfo: nil)
        }
    }
}

/// An Objective-C entry point of the client: what `body` throws is raised for
/// the caller, as the former client raised it.
private func raisingForObjectiveC<T>(_ body: () throws -> T) -> T {
    do {
        return try body()
    } catch {
        SharedDatabaseClientFailure.exception(for: error).raise()
        preconditionFailure(error.localizedDescription)
    }
}

/// -[NSMutableArray addObject:], which refused nil where Swift would add NSNull.
private func remoteDicomDatabaseAdd(_ array: NSMutableArray, _ object: Any?) throws {
    guard let object else { throw SharedDatabaseClientFailure.nilObject }
    array.add(object)
}

// A retry owns a fresh protocol state and discards only its unfinished file.
private func horosCleanupRemoteDownload(_ context: NSMutableDictionary) {
    let values = context.object(forKey: "state") as? NSMutableArray
    if let values, values.count > 5 { (values.object(at: 5) as? Stream)?.close() }
    if let values, values.count > 4, let path = values.object(at: 4) as? String {
        try? FileManager.default.removeItem(atPath: path)
    }
}

private func horosResetRemoteDownload(_ context: NSMutableDictionary) {
    horosCleanupRemoteDownload(context)
    context.setObject(NSMutableArray(object: N2MutableUInteger.mutableUInteger(with: 0)), forKey: "state" as NSString)
    context.setObject(NSMutableSet(array: (context.object(forKey: "expected") as? [Any]) ?? []), forKey: "remaining" as NSString)
}

// One request on one NWConnection, on the calling thread's terms. The
// six-byte command, the integer order, the archives and the end-of-response by
// close are the protocol's, unchanged; the thread and run loop per request are
// gone, and a partial response is an error rather than a short success.
private func horosSendDatabaseRequest(_ request: NSData, _ address: String?, _ port: Int,
                                      _ handler: ((NSData?) -> Int)?) throws -> NSData {
    let thread = Thread.current
    var receiving: DatabaseTransport.Receiver? = nil
    if let handler {
        receiving = { data, handlerError in
            // The handler is a method of any object, by its selector: an
            // Objective-C exception it raises must not cross into Swift.
            var consumed = 0
            if let exception = HorosObjCException.caught({ consumed = handler(data as NSData?) }) {
                handlerError.pointee = NSError(domain: "HorosDatabaseResponse", code: 1,
                                               userInfo: [NSLocalizedDescriptionKey: exception.reason ?? exception.name.rawValue])
                return -1
            }
            return consumed
        }
    }
    do {
        return try DatabaseTransport.sendRequest(request as Data, toHost: address ?? "", port: port,
                                                 receiving: receiving, cancelled: { thread.isCancelled }) as NSData
    } catch {
        // The transport always describes its failure; "The shared-database
        // request failed." was the Objective-C fallback for an error without one.
        throw SharedDatabaseClientFailure.failed(.objectInaccessibleException, (error as NSError).localizedDescription)
    }
}

/// Removes a directory when it is released. A RemoteDicomDatabase holds one from
/// its -dealloc: Swift releases the ivars after the superclasses' -dealloc, which
/// is where the former -dealloc removed its base directory.
private final class RemoteDicomDatabaseDirectoryRemoval {
    private let path: String

    init(path: String) {
        self.path = path
    }

    deinit {
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// What one upload sends, for the thread that sends: the files, and for each
/// what the archive the user gave waits for, nil when it is of none. Empty
/// for a sending that is repeated.
private final class RemoteDicomDatabaseSentFiles: NSObject {
    let uploads: [SharedUpload]
    let ofArchives: [ImportedArchiveTracker.SentFile?]

    init(uploads: [SharedUpload], ofArchives: [ImportedArchiveTracker.SentFile?]) {
        self.uploads = uploads
        self.ofArchives = ofArchives
    }
}

/// The name on the server of the file of an image added here. The path in the
/// index is not it until the server gives it: the index numbers a new file as
/// this copy of it would, and the server may have given that number to a file
/// of another patient.
private enum RemoteDicomDatabaseFileName: Sendable {
    case awaited
    case given(String)
}

/// An index an update replaced: its file, and the coordinator that opened it,
/// which lives as long as a context uses it.
private struct RemoteDicomDatabaseReplacedIndex {
    weak var coordinator: NSPersistentStoreCoordinator?
    let url: URL
}

@objc(RemoteDicomDatabase)
public final class RemoteDicomDatabase: DicomDatabase {
    // The former ivars. Their zero values are those of an independent database,
    // which -[N2ManagedDatabase independentDatabase] creates with the inherited
    // initializer, as before. The properties are dynamic: Objective-C, key-value
    // coding and observing reach them by message, as they did.
    private var _baseBaseDirPath: String? = nil
    private var _sqlFileName: String? = nil
    private var _address: String? = nil
    private var _port: Int = 0
    private var _host: Host? = nil
    private var _updateLock: NSRecursiveLock? = nil
    private var _updateTimer: Timer? = nil
    // For the database window, which copies them into instance variables an
    // older header of the former plugin SDK declared: the lock and the timer
    // of the updates, and whether the index is being downloaded, observed.
    var updatesOfOlderSDK: (lock: NSRecursiveLock?, timer: Timer?) { (_updateLock, _updateTimer) }
    @objc dynamic var downloadingIndexOfOlderSDK = false
    private var _timestamp: TimeInterval = 0
    private var _connectionsSemaphoreId: DispatchSemaphore? = nil
    private var _password: String? = nil
    /// Of the address and the host, which an update changes from its thread.
    private let addressLock = NSLock()
    private var _requiresAuthenticatedRequests = false
    private var _authenticationKnown = false
    /// Set by deinit for a main database: removes its base directory after the superclasses' -dealloc.
    private var _baseBaseDirRemoval: RemoteDicomDatabaseDirectoryRemoval? = nil
    /// The main database's: the files its server could not be sent yet.
    private(set) var waitingUploads = SharedUploadQueue.opened(address: nil, port: 0)
    /// The main database's: the images of the server that edited ones replace, in another study or with other identifiers, until it takes them out.
    private var replacedImages = SharedDatabaseReplacedImagesStore.opened(in: nil, waiting: [])
    /// The main database's: the requests for the files of the images that load.
    let imageRequests = SharedImageRequests()
    /// The main database's: the names on the server of the files added since the last update.
    private let fileNames = SharedIndexRows<RemoteDicomDatabaseFileName>()
    /// The indexes updates replaced, until nothing uses them. On the main thread.
    private var _replacedIndexes: [RemoteDicomDatabaseReplacedIndex] = []
    /// The main database's: the rows added since the last update.
    private let addedRows = SharedIndexRows<Bool>()
    /// The main database's: the changes on their way to the server, and what it holds of their values.
    private let changes = SharedEditQueue()
    let journal = SharedEditJournal()
    /// The main database's: what one update of its index leaves for the next.
    let updates = SharedDatabaseUpdates()
    /// Whether what went back is about to be shown.
    private let showsWhatWentBack = Atomic(false)
    /// The main database's: what was edited in such rows, until an update brings them.
    let waitingEdits = Mutex(SharedRowEdits())

    @objc public private(set) dynamic var address: String? {
        get { return addressLock.withLock { _address } }
        set { addressLock.withLock { _address = newValue } }
    }

    @objc public private(set) dynamic var port: Int {
        get { return _port }
        set { _port = newValue }
    }

    @objc public private(set) dynamic var host: Host? {
        get { return addressLock.withLock { _host } }
        set { addressLock.withLock { _host = newValue } }
    }

    /// The server is somewhere else now: what is asked from here on goes there.
    func serverMoved(to host: Host, at address: String) { addressLock.withLock { (_host, _address) = (host, address) } }

    /// Private, as before; set by key-value coding by the probes.
    @objc dynamic var password: String? {
        get { return _password }
        set { _password = newValue }
    }

    @objc dynamic var authenticationKnown: Bool {
        get { return _authenticationKnown }
        set { _authenticationKnown = newValue }
    }

    @objc dynamic var requiresAuthenticatedRequests: Bool {
        get { return _requiresAuthenticatedRequests }
        set { _requiresAuthenticatedRequests = newValue }
    }

    @objc(NSManagedObjectContextClass)
    public override func nsManagedObjectContextClass() -> AnyClass! {
        return RemoteDicomDatabaseManagedObjectContext.self
    }

    @objc(databaseForLocation:port:name:update:)
    public class func database(forLocation location: String!, port: UInt, name: String!, update flagUpdate: Bool) -> RemoteDicomDatabase! {
        var host: Host? = nil
        var outputPort: Int = 0
        _ = RemoteDatabaseNodeIdentifier.location(location, port: port, to: &host, port: &outputPort)

        return raisingForObjectiveC {
            if (host?.addresses.count ?? 0) == 0 && (host?.names.count ?? 0) == 0 {
                throw SharedDatabaseClientFailure.failed(.genericException, NSLocalizedString("This remote database is unaccessible because its address could not be resolved.", comment: ""))
            }

            let dbs = DicomDatabase.allDatabases() ?? []
            for case let db as RemoteDicomDatabase in dbs {
                if db.port == outputPort, let dbAddress = db.host?.address, let hostAddress = host?.address,
                   (dbAddress as NSString).isEqual(to: hostAddress) {
                    if flagUpdate {
                        try db.updateIndex()
                    }
                    return db
                }
            }

            NSLog("-- Remote database created")

            // With the port the lookup above compared, the one the location
            // resolves to: the port given is 0 when the default one is meant, and
            // a database created with it was never found again. A database whose
            // first update fails is released, as -initWithHost:port:update: did.
            let db = RemoteDicomDatabase(host: host, port: outputPort, update: false)
            db?.updates.location.withLock { $0 = location }
            if flagUpdate {
                try db?.updateIndex()
            }
            if name != nil {
                db?.name = name
            }

            return db
        }
    }

    // MARK: Instance

    public override func dataNodeIdentifier() -> DataNodeIdentifier! {
        return RemoteDatabaseNodeIdentifier.remoteDatabaseNodeIdentifier(withLocation: self.address, port: UInt(bitPattern: self.port), description: self.description, dictionary: nil) as? DataNodeIdentifier
    }

    public dynamic override var name: String! {
        get {
            let displayedHost: String = self.host?.name ?? self.address ?? "(null)"
            return String(format: NSLocalizedString("%@ database at %@", comment: ""), self.assignedName ?? "IsiX DICOM Viewer", displayedHost)
        }
        set {
            super.name = newValue
        }
    }

    @objc(initWithLocation:port:)
    public convenience init!(location: String!, port: UInt) {
        var host: Host? = nil
        var outputPort: Int = 0
        _ = RemoteDatabaseNodeIdentifier.location(location, port: port, to: &host, port: &outputPort)

        self.init(host: host, port: outputPort, update: true)
    }

    @objc(initWithHost:port:update:)
    public convenience init!(host: Host!, port: Int, update flagUpdate: Bool) {
        let path = FileManager.default.tmpDirectoryPathInTmp()

        self.init(path: path)
        _baseBaseDirPath = path
        _updateLock = NSRecursiveLock()
        _connectionsSemaphoreId = DispatchSemaphore(value: MAX_SIMULTANEOUS_NONURGENT_CONNECTIONS)

        self.host = host
        self.address = host?.address
        self.port = port
        waitingUploads = .opened(address: self.address, port: port)
        replacedImages = .opened(in: waitingUploads.directory, waiting: waitingUploads.origins)
        NotificationCenter.default.addObserver(self, selector: #selector(contextDidSave(_:)), name: .NSManagedObjectContextDidSave, object: nil)
        _ = Self.finishesChangesAtQuit

        if flagUpdate {
            do {
                try self.updateIndex()
            } catch {
                // [self autorelease]; self = nil; @throw;
                _ = Unmanaged.passUnretained(self).autorelease()
                SharedDatabaseClientFailure.exception(for: error).raise()
            }
        }
    }

    /// Quitting waits for the changes made just before it.
    private static let finishesChangesAtQuit: Void = {
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in SharedEditQueue.finish() }
    }()

    deinit {
        // Out of the registry, and its lock left, before waiting for an update:
        // the update may need the main thread, which may be asking the registry.
        DicomDatabaseRegistry.leave(self)

        // The update timer goes on the main thread, whose run loop it was added
        // to, without waiting for it: a timer is invalidated on the thread it
        // was scheduled on, and the last release may come from any thread. The
        // timer holds the database weakly, so a firing before the invalidation
        // finds no database and does nothing.
        if let timer = _updateTimer {
            _updateTimer = nil
            if Thread.isMainThread {
                timer.invalidate()
            } else {
                timer.performSelector(onMainThread: #selector(Timer.invalidate), with: nil, waitUntilDone: false)
            }
        }

        let temp = _updateLock
        temp?.lock() // if currently importing, wait until finished
        _updateLock = nil
        temp?.unlock()

        // The semaphore is released with its property.

        _password = nil
        _address = nil
        _host = nil
        _sqlFileName = nil

        if self.isMainDatabase(), let baseBaseDirPath = _baseBaseDirPath {
            _baseBaseDirRemoval = RemoteDicomDatabaseDirectoryRemoval(path: baseBaseDirPath)
        }
    }

    public override func isLocal() -> Bool {
        return false
    }

    public override func saveModel() -> Bool {
        return false
    }

    @objc func _updateTimerCallback() {
        _ = self.initiateUpdate(ifChanged: true)
        self.requestPassForFilesThatWait()
        self.sendWhatWaits()
        // The end of any upload asks again for what got no answer, one without files too.
        if self.replacedImages.hasArrived { self.send([]) }
    }

    /// The action of the update timer. Its user info holds the database
    /// weakly, so a firing once the database's deallocation has begun finds
    /// none and does nothing.
    @objc(_updateTimerCallbackClass:)
    class func _updateTimerCallbackClass(_ timer: Timer) {
        let database = timer.userInfo as? NSHashTable<RemoteDicomDatabase>
        database?.anyObject?._updateTimerCallback()
    }

    public override var sqlFilePath: String! {
        if let sqlFileName = _sqlFileName {
            return (self.baseDirPath as NSString?)?.appendingPathComponent(sqlFileName)
        } else {
            return super.sqlFilePath
        }
    }

    @objc(localPathForImage:)
    public func localPath(for image: DicomImage?) -> String? {
        // %@ of a nil object is "(null)".
        func described(_ value: Any?) -> CVarArg {
            return (value as? NSObject) ?? ("(null)" as NSString)
        }

        var name: String
        if (image?.numberOfFrames?.intValue ?? 0) > 1 {
            name = String(format: "%@-%@.%@", described(image?.value(forKeyPath: "series.study.patientUID")), described(image?.value(forKey: "sopInstanceUID")), described(image?.value(forKey: "extension")))
        } else {
            name = String(format: "%@-%@-%d.%@", described(image?.value(forKeyPath: "series.study.patientUID")), described(image?.value(forKey: "sopInstanceUID")), (image?.value(forKey: "instanceNumber") as? NSNumber)?.int32Value ?? 0, described(image?.value(forKey: "extension")))
        }

        return (self.tempDirPath() as NSString?)?.appendingPathComponent(DicomFile.nSreplaceBadCharacter(name))
    }

    /// The variant every way into the index ends in: -addFilesAtPaths: calls it,
    /// and the variants with fewer arguments come to it, so overriding one of
    /// those too would send each file twice. The index here is a copy of the
    /// server's, replaced at each update: what is added goes to the server, or
    /// it is gone at the next update and nobody else ever had it.
    public override func addFilesDescribed(inDictionaries dicomFilesArray: [Any]!, postNotifications: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool, importedFiles: Bool, returnArray: Bool) -> [Any]! {

        // The files of an archive the user gave, by their name in the data
        // folder: where the archive is followed is the path of the file that came,
        // also when a repaired copy of it is indexed.
        let archives = ImportedArchiveTracker.shared
        var ofArchives: [String: String] = [:]
        // Those that are not DICOM, by their name too.
        var named = Set<String>()
        for case let fields as NSDictionary in dicomFilesArray ?? [] {
            guard let path = fields["filePath"] as? String else { continue }
            if (fields["fileType"] as? String)?.hasPrefix("DICOM") == false { named.insert((path as NSString).lastPathComponent) }
            let source = fields[DicomFileIndexer.sourceFileKey] as? String ?? path
            if archives.follows(source) { ofArchives[(path as NSString).lastPathComponent] = source }
        }

        let objectIDs = super.addFilesDescribed(inDictionaries: dicomFilesArray, postNotifications: postNotifications, rereadExistingItems: rereadExistingItems, generatedByOsiriX: generatedByOsiriX, importedFiles: importedFiles, returnArray: true)

        let r = (self.objects(withIDs: objectIDs) as NSArray?) ?? NSArray()

        var filesToSend: [String] = []
        // The images of each file, one per frame.
        var imagesToSend: [[NSManagedObjectID]] = []
        var sourcesToSend: [String?] = []
        var namesToSend: [ImportedFileOrigin?] = []
        // The place among the files to send of each path met.
        var pathsToSend: [String: Int] = [:]
        for i in 0..<r.count {
            let image = r.object(at: i) as! DicomImage
            let found = image.completePathOfAddedFile()

            // The frames of a multi-frame object are images of one file, which goes
            // once. The next frame finds it where the first moved it, or, with a path
            // remembered from before the move, where it was: both are known, so it
            // never removes at the destination what the first moved there.
            if let found, let place = pathsToSend[found] {
                imagesToSend[place].append(image.objectID)
                continue
            }
            var path = found
            var source: String?
            let name = found.flatMap { named.contains(($0 as NSString).lastPathComponent) ? SharedUpload.name(ofFileAt: $0) : nil }

            if let imagePath = path, DatabaseCopyRule.isManagedFile(imagePath, in: self.dataDirPath()) {
                source = ofArchives[(imagePath as NSString).lastPathComponent]
                let tpath = self.localPath(for: image)
                if let tpath {
                    try? FileManager.default.removeItem(atPath: tpath)
                    try? FileManager.default.moveItem(atPath: imagePath, toPath: tpath)
                }
                path = tpath
            }
            let place = path.flatMap { pathsToSend[$0] } ?? filesToSend.count
            if let found { pathsToSend[found] = place }
            if let path { pathsToSend[path] = place }
            if place < filesToSend.count {
                imagesToSend[place].append(image.objectID)
                continue
            }

            guard let path else { raisingForObjectiveC { () throws -> Never in throw SharedDatabaseClientFailure.nilObject } }
            filesToSend.append(path)
            sourcesToSend.append(source)
            namesToSend.append(name)
            imagesToSend.append([image.objectID])
        }

        if filesToSend.count > 0 {
            server.fileNames.set(.awaited, of: imagesToSend.joined())
            // The import counts a file as taken once this returns. One of an
            // archive is in the shared database only once the server has it.
            let temporary = (self.tempDirPath() ?? "") + "/"
            let uploads = filesToSend.indices.map {
                SharedUpload(path: filesToSend[$0], generatedByViewer: generatedByOsiriX, images: imagesToSend[$0].count,
                             isTemporary: filesToSend[$0].hasPrefix(temporary), name: namesToSend[$0])
            }
            for isNamed in [false, true] {
                let places = uploads.indices.filter { (uploads[$0].name != nil) == isNamed }
                guard !places.isEmpty else { continue }
                self.send(places.map { uploads[$0] }, images: places.map { imagesToSend[$0] }, ofArchives: places.map { sourcesToSend[$0].flatMap(archives.sent) })
            }
        }
        return returnArray ? objectIDs : nil
    }

    /// The database that knows the server: an independent one, which is what
    /// imports and works off the main thread, has no address.
    var server: RemoteDicomDatabase {
        self.isMainDatabase() ? self : (self.mainDatabase as? RemoteDicomDatabase) ?? self
    }

    /// The path the server is asked for the file of `image` by; nil while the
    /// server has not said how it named a file added here.
    func serverPath(of image: DicomImage) -> String? {
        switch server.fileNames[image.objectID] {
        case .awaited: nil
        case .given(let name): name
        case nil: image.path()
        }
    }

    /// Whether a file of `image` was sent from here since the last update, named or not yet.
    func hasNewName(_ image: DicomImage) -> Bool { server.fileNames[image.objectID] != nil }
    func give(_ image: DicomImage, name: String) { server.fileNames.set(.given(name), of: [image.objectID]) }

    /// Whether the file of `image` was added here since the last update, or is
    /// being sent, or waits, since before it: its sending may not have read it yet.
    func isSentFromHere(_ image: DicomImage) -> Bool {
        server.fileNames[image.objectID] != nil || server.isAddedHere(image)
            || self.localPath(for: image).map(server.waitingUploads.isPending(fileAt:)) == true
    }

    /// Sends `uploads`, of one kind, from a thread of its own, and updates the
    /// images of each, when `objectIDs` has them, with the names the server gave.
    func send(_ uploads: [SharedUpload], images objectIDs: [[NSManagedObjectID]] = [], ofArchives: [ImportedArchiveTracker.SentFile?] = []) {
        server.waitingUploads.began(uploads)
        (RemoteDicomDatabase.self as AnyObject).performSelector(inBackground: #selector(RemoteDicomDatabase._uploadFilesAtPathsGeneratedByOsiriX(_:)),
                                                                with: NSArray(objects: uploads.map(\.path), objectIDs, NSNumber(value: uploads.first?.generatedByViewer ?? false), server,
                                                                              RemoteDicomDatabaseSentFiles(uploads: uploads, ofArchives: ofArchives)))
    }

    @objc(_uploadFilesAtPathsGeneratedByOsiriX:)
    class func _uploadFilesAtPathsGeneratedByOsiriX(_ io: NSArray) {
        autoreleasepool {
            let paths = ((io.object(at: 0) as? [Any]) ?? []).compactMap { $0 as? String }
            let objIDs = (io.object(at: 1) as? [[NSManagedObjectID]]) ?? []
            let byOsiriX = (io.object(at: 2) as? NSNumber)?.boolValue ?? false
            guard let remoteDB = io.object(at: 3) as? RemoteDicomDatabase else { return }
            let sent = io.count > 4 ? io.object(at: 4) as? RemoteDicomDatabaseSentFiles : nil
            let uploads = sent?.uploads ?? paths.map { SharedUpload(path: $0, generatedByViewer: byOsiriX) }
            var tally = SharedUploadTally(images: uploads.map(\.images))
            var failure: Error?
            // Core Data, which raises, reads the images.
            HorosObjCException.logged("+[RemoteDicomDatabase _uploadFilesAtPathsGeneratedByOsiriX:]", stack: true) {
                // A private-queue context: the images are read and sent from
                // inside its queue.
                let iContext = remoteDB.privateQueueIndependentContext()

                let thread = Thread.current
                thread.name = NSLocalizedString("Remote DICOM add...", comment: "name of thread that sends dicom files to the remote database after local addFiles")
                thread.status = NSLocalizedString("Sending data...", comment: "")
                ThreadsManager.default().addThreadAndStart(thread)

                N2ManagedObjectContextPerformAndWait(iContext) {
                    var images: [[NSObject]] = []
                    // Identifiers of an index an update has replaced since the addition
                    // are not looked up in the new one, which Core Data refuses by raising.
                    let sameIndex = objIDs.first?.first?.persistentStore?.persistentStoreCoordinator === iContext?.persistentStoreCoordinator
                    for ofFile in objIDs where sameIndex {
                        // A file with an object that cannot be read keeps no name; it goes all the same.
                        images.append([])
                        HorosObjCException.caught {
                            if let iContext { images[images.count - 1] = ofFile.map(iContext.object(with:)) }
                        }
                    }

                    // An update of the index since the addition leaves the identifiers
                    // without their images; the files go all the same.
                    do {
                        try remoteDB.uploadFiles(atPaths: paths, imageObjects: images.count == paths.count ? images : nil, generatedByOsiriX: byOsiriX,
                                                 separately: uploads.contains { $0.refusals > 0 }, names: uploads.compactMap(\.name), tally: &tally)
                    } catch {
                        failure = error
                    }
                }
            }
            if let failure {
                LogText.log(SharedDatabaseClientFailure.exception(for: failure), stack: true, in: "+[RemoteDicomDatabase _uploadFilesAtPathsGeneratedByOsiriX:]")
            }
            remoteDB.removeReplacedImages(filed: tally.confirmed.map { uploads[$0].origin })
            remoteDB.waitingUploads.forget(tally.confirmed.map { uploads[$0] })
            remoteDB.recordUpload(of: uploads, tally)
            if sent != nil { remoteDB.waitingUploads.ended(uploads) }
            Self.settle(sent?.ofArchives ?? [], confirmed: tally.confirmed)
        }
    }

    /// After an upload: the archives the user gave learn which of their files
    /// the server has, the ones at `confirmed`. A file sent again later, by an
    /// update, is one its archive no longer waits for: the archive is kept.
    /// Quitting cuts the sending short: the archive stays, and nobody is asked.
    private class func settle(_ archived: [ImportedArchiveTracker.SentFile?], confirmed: IndexSet) {
        guard !IncomingImportGate.shared.isStopped else { return }
        let archives = ImportedArchiveTracker.shared
        archives.refused(archived.enumerated().compactMap { confirmed.contains($0.offset) ? nil : $0.element })
        archives.accepted(archived.enumerated().compactMap { confirmed.contains($0.offset) ? $0.element : nil })
    }

    /// After an upload: the files the server does not have wait for the next
    /// update, which sends them again, and the person learns that they have not
    /// arrived yet, or that the server does not take one.
    private func recordUpload(of uploads: [SharedUpload], _ tally: SharedUploadTally) {
        // An upload without files (_updateTimerCallback) says nothing of whether the server is there: taken for one
        // that arrived, it had the person told at each update of the files that still wait.
        guard !uploads.isEmpty else { return }
        let missing = IndexSet(integersIn: uploads.indices).subtracting(tally.confirmed)
        guard !missing.isEmpty else {
            waitingUploads.arrived()
            return
        }
        let notice = waitingUploads.keep(unanswered: missing.subtracting(tally.refused).map { uploads[$0] }, refused: tally.refused.map { uploads[$0] })
        let thread = Thread.current
        let failed = NSLocalizedString("Sending failed. Will re-try later...", comment: "")
        thread.status = failed
        // Quitting cancels the sending: the next opening tries again.
        guard let notice, !thread.isCancelled else { return }
        let title = self.name ?? ""
        let message = notice == .sentAgain ? failed
            : NSLocalizedString("The files were not sent to the shared database. Check the other computer and send them again.", comment: "")
        onMainRunLoop {
            _ = HorosAlertPanel.run(title: title, message: message, defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    /// Sends again what the server has not received, as it was added, when its
    /// index opens and at each turn of the update timer, without the files that
    /// are gone since. Those it did not
    /// file go one by one, or one it never takes would hold the others back.
    private func sendWhatWaits() {
        let all = waitingUploads.takeAll()
        let waiting = all.filter(\.isStillThere), gone = all.filter { !$0.isStillThere }
        if !gone.isEmpty {
            NSLog("---- shared database: %lu file(s) waiting to be sent are no longer there", UInt(gone.count))
            waitingUploads.forget(gone)
        }
        for generated in [true, false] {
            for refused in [false, true] {
                for isNamed in [false, true] {
                    let uploads = waiting.filter { $0.generatedByViewer == generated && ($0.refusals > 0) == refused && ($0.name != nil) == isNamed }
                    if !uploads.isEmpty { self.send(uploads) }
                }
            }
        }
    }

    // MARK: Communication

    @objc(synchronousRequest:urgent:dataHandlerTarget:selector:context:)
    func synchronousRequest(_ request: NSData?, urgent: Bool, dataHandlerTarget target: AnyObject?, selector sel: Selector?, context: UnsafeMutableRawPointer?) -> NSData? {
        return raisingForObjectiveC { try self.sendRequest(request, urgent: urgent, dataHandlerTarget: target, selector: sel, context: context) }
    }

    /// The request of -synchronousRequest:urgent:dataHandlerTarget:selector:context:,
    /// which throws what the Objective-C method raises. A request that fails
    /// on every attempt is logged and answers nil. Only the main database
    /// knows the server and is authenticated with it: what an independent one
    /// asks leaves from there, and its answer still goes to `target`.
    private func sendRequest(_ request: NSData?, urgent: Bool, dataHandlerTarget target: AnyObject? = nil, selector sel: Selector? = nil, context: UnsafeMutableRawPointer? = nil) throws -> NSData? {
        if !self.isMainDatabase(), let server = self.mainDatabase as? RemoteDicomDatabase {
            return try server.sendRequest(request, urgent: urgent, dataHandlerTarget: target, selector: sel, context: context)
        }
        var request: NSData = request ?? NSData()
        if request.length >= 6 {
            let command = NSString(bytes: request.bytes, length: 5, encoding: String.Encoding.ascii.rawValue)
            if !SharedDatabaseAuthorization.isPublicCommand((command as String?) ?? "") {
                // Upload-only destinations are created with update:NO and have not
                // downloaded an index, so authentication cannot depend on fetchIndex.
                if !self.authenticationKnown, !(try self.authenticate()) { return nil }
                if self.requiresAuthenticatedRequests {
                    guard let authenticated = SharedDatabaseAuthorization.authenticatedRequest(request as Data, password: self.password ?? "") else {
                        throw SharedDatabaseClientFailure.failed(.invalidArgumentException, NSLocalizedString("Authentication is required for this shared database operation.", comment: ""))
                    }
                    request = authenticated as NSData
                }
            }
        }
        // The number of simultaneous connections to one remote database is still
        // bounded, but waiting for a slot now observes cancellation.
        var acquired = false
        if !urgent, let semaphore = _connectionsSemaphoreId {
            while !acquired {
                if Thread.current.isCancelled {
                    throw SharedDatabaseClientFailure.failed(.genericException, NSLocalizedString("The shared-database request was cancelled.", comment: ""))
                }
                acquired = semaphore.wait(timeout: .now() + .milliseconds(100)) == .success
            }
        }
        defer {
            if acquired {
                _connectionsSemaphoreId?.signal()
            }
        }

        var handler: ((NSData?) -> Int)? = nil
        if let target, let sel {
            let unretainedTarget = Unmanaged.passUnretained(target)
            handler = { data in
                typealias Implementation = @convention(c) (AnyObject, Selector, AnyObject?, NSData?, UnsafeMutableRawPointer?) -> Int
                let object = unretainedTarget.takeUnretainedValue()
                let implementation = unsafeBitCast(class_getMethodImplementation(object_getClass(object), sel), to: Implementation.self)
                return implementation(object, sel, nil, data, context)
            }
        }

        // The old client replayed every failed request up to five times. A read
        // may be sent again once its partial local state is discarded; a command
        // that changes the remote database or uploads files may not, because a
        // repeat can duplicate what it did.
        let attempts = SharedDatabaseCommand.isRetryable(request as Data) ? 3 : 1
        var lastFailure: Error? = nil
        for attempt in 0..<attempts {
            if Thread.current.isCancelled { break }
            do {
                if attempt > 0 {
                    // Never append a second response to a partial first one.
                    if sel == NSSelectorFromString("_connection:handleData_fetchDatabaseIndex:context:") {
                        // The index file starts over, and nothing of it counts as
                        // received. The context is the one downloadDatabaseIndex()
                        // made, which holds the file's stream and path.
                        let indexContext = Unmanaged<NSMutableArray>.fromOpaque(context!).takeUnretainedValue()
                        guard indexContext.count > 4, let path = indexContext.object(at: 4) as? String,
                              let received = indexContext.object(at: 3) as? N2MutableUInteger,
                              let stream = OutputStream(toFileAtPath: path, append: false) else {
                            throw SharedDatabaseClientFailure.failed(.invalidArgumentException, "*** -[__NSArrayM replaceObjectAtIndex:withObject:]: object cannot be nil")
                        }
                        (indexContext.object(at: 2) as? Stream)?.close()
                        stream.open()
                        indexContext.replaceObject(at: 2, with: stream)
                        received.unsignedIntegerValue = 0
                    }
                    if sel == NSSelectorFromString("_connection:handleData_fetchDataForImage:context:") {
                        horosResetRemoteDownload(Unmanaged<NSMutableDictionary>.fromOpaque(context!).takeUnretainedValue())
                    }
                    Thread.sleep(forTimeInterval: 0.1 * Double(attempt) * Double(attempt))
                }
                return try horosSendDatabaseRequest(request, self.address, self.port, handler)
            } catch {
                lastFailure = error
                LogText.log(SharedDatabaseClientFailure.exception(for: error), stack: true, in: "-[RemoteDicomDatabase synchronousRequest:urgent:dataHandlerTarget:selector:context:]")
            }
        }
        if let lastFailure {
            let guidance = SharedDatabaseCommand.actionRequired(for: request as Data)
            if let guidance, !guidance.isEmpty {
                let exception = SharedDatabaseClientFailure.exception(for: lastFailure)
                NSLog("---- shared database: %@ %@", LogText.exception(exception), guidance)
            }
        }
        return nil
    }

    @objc(synchronousRequest:urgent:)
    func synchronousRequest(_ request: NSData?, urgent now: Bool) -> NSData? {
        return self.synchronousRequest(request, urgent: now, dataHandlerTarget: nil, selector: nil, context: nil)
    }

    @objc(_data:appendInt:)
    class func _data(_ data: NSMutableData, appendInt i: UInt32) {
        var big = i.bigEndian
        data.append(&big, length: 4)
    }

    @objc(_data:appendStringUTF8:)
    class func _data(_ data: NSMutableData, appendStringUTF8 str: Any?) {
        // [str UTF8String]: a value that is not a string is refused, as the runtime refused it.
        var string: NSString? = nil
        if let str {
            guard let s = str as? NSString else {
                (str as AnyObject).doesNotRecognizeSelector(NSSelectorFromString("UTF8String"))
                preconditionFailure()
            }
            string = s
        }
        withExtendedLifetime(string) {
            let cstr = string?.utf8String
            let cstrlen: UInt32 = cstr != nil ? UInt32(strlen(cstr!) + 1) : 0
            RemoteDicomDatabase._data(data, appendInt: cstrlen)
            if let cstr { data.append(cstr, length: Int(cstrlen)) }
        }
    }

    @objc func fetchDatabaseVersion() -> String? { raisingForObjectiveC { try self.requestDatabaseVersion() } }

    private func requestDatabaseVersion() throws -> String? {
        let request = NSMutableData(bytes: "DBVER", length: 6)
        guard let response = try self.sendRequest(request, urgent: true), response.length > 0 else { throw SharedDatabaseClientFailure.notConnected }
        return NSString(data: response as Data, encoding: String.Encoding.utf8.rawValue) as String?
    }

    @objc func fetchIsPasswordProtected() -> Bool { raisingForObjectiveC { try self.requestIsPasswordProtected() } }

    private func requestIsPasswordProtected() throws -> Bool {
        let request = NSMutableData(bytes: "ISPWD", length: 6)
        let big: Int32 = try self.requestInteger(request)
        self.requiresAuthenticatedRequests = Int32(bigEndian: big) != 0
        if !self.requiresAuthenticatedRequests { self.password = nil }
        return self.requiresAuthenticatedRequests
    }

    /// The answer to `request` that is one integer of the size of `T`, as the
    /// server wrote its bytes.
    private func requestInteger<T: FixedWidthInteger>(_ request: NSData) throws -> T {
        guard let response = try self.sendRequest(request, urgent: true), response.length > 0 else { throw SharedDatabaseClientFailure.notConnected }
        if response.length != MemoryLayout<T>.size { throw SharedDatabaseClientFailure.invalidResponse }
        var value: T = 0
        response.getBytes(&value, length: MemoryLayout<T>.size)
        return value
    }

    @objc func supportsAuthenticatedRequests() -> Bool {
        return raisingForObjectiveC { try self.requestSupportsAuthentication() }
    }

    private func requestSupportsAuthentication() throws -> Bool {
        let response = try self.sendRequest(NSData(bytes: "AUTHV", length: 6), urgent: true)
        if response?.length != 4 { return false }
        var version: UInt32 = 0
        response!.getBytes(&version, length: 4)
        return UInt32(bigEndian: version) == 1
    }

    @objc(fetchIsRightPassword:)
    func fetchIsRightPassword(_ pwd: String?) -> Bool {
        return raisingForObjectiveC { try self.requestIsRightPassword(pwd) }
    }

    private func requestIsRightPassword(_ pwd: String?) throws -> Bool {
        let request = NSMutableData(bytes: "PASWD", length: 6)
        RemoteDicomDatabase._data(request, appendStringUTF8: pwd)
        let big: Int32 = try self.requestInteger(request)
        return Int32(bigEndian: big) != 0
    }

    @objc func fetchDatabaseIndexSize() -> UInt32 { raisingForObjectiveC { try self.requestDatabaseIndexSize() } }

    private func requestDatabaseIndexSize() throws -> UInt32 {
        let request = NSMutableData(bytes: "DBSIZ", length: 6)
        let big: UInt32 = try self.requestInteger(request)
        let size = UInt32(bigEndian: big)
        // A server that cannot describe its index in four bytes says so.
        if size == SharedDatabaseRequests.indexTooLargeForReply {
            throw SharedDatabaseClientFailure.failed(.objectInaccessibleException, NSLocalizedString("The remote database index is 4 GB or larger and cannot be transferred by database sharing.", comment: ""))
        }
        return size
    }

    @objc func requestDatabasePasswordOnMainThread() {
        precondition(Thread.isMainThread, "The remote database password dialog requires the main thread.")
        self.password = MainActor.assumeIsolated { BrowserDatabaseSource.process.processGraph.currentBrowser?.askPassword() }
    }

    @objc func prepareAuthentication() -> Bool {
        return raisingForObjectiveC { try self.authenticate() }
    }

    /// -prepareAuthentication: whether the requests can go, asking the person
    /// for the password a protected server wants; false when they cancel.
    private func authenticate() throws -> Bool {
        self.authenticationKnown = false
        let isPasswordProtected = try self.requestIsPasswordProtected()

        if isPasswordProtected {
            if !(try self.requestSupportsAuthentication()) {
                throw SharedDatabaseClientFailure.failed(.destinationInvalidException, NSLocalizedString("The protected database server must be updated to support authenticated requests. Unauthenticated fallback is disabled.", comment: ""))
            }
            if self.password == nil {
                if Thread.isMainThread { self.requestDatabasePasswordOnMainThread() }
                else { self.performSelector(onMainThread: #selector(RemoteDicomDatabase.requestDatabasePasswordOnMainThread), with: nil, waitUntilDone: true) }
                if self.password == nil { return false } // the user cancelled the prompt
            }

            let isRightPassword = try self.requestIsRightPassword(self.password)
            if !isRightPassword {
                self.password = nil
                throw SharedDatabaseClientFailure.failed(.invalidArgumentException, NSLocalizedString("Wrong password for remote database.", comment: ""))
            }
        }

        self.authenticationKnown = true
        return true
    }

    @objc func fetchDatabaseIndex() -> String? {
        return raisingForObjectiveC { try self.downloadDatabaseIndex() }
    }

    /// -fetchDatabaseIndex: the path of the server's index, downloaded into the
    /// database's folder, or nil when the person cancelled the password.
    private func downloadDatabaseIndex() throws -> String? {
        let thread = Thread.current
        thread.status = NSLocalizedString("Negotiating...", comment: "")

        let version = try self.requestDatabaseVersion()

        if version != CurrentDatabaseVersion {
            throw SharedDatabaseClientFailure.failed(.destinationInvalidException, String(format: NSLocalizedString("Invalid remote database model %@. When sharing databases, make sure both ends are running the same software versions.", comment: ""), version ?? "(null)"))
        }

        if !(try self.authenticate()) { return nil }

        // Before the index: what changes there while it comes has a later date.
        let date = try self.requestDatabaseTimestamp()
        let databaseIndexSize = UInt(try self.requestDatabaseIndexSize())

        if databaseIndexSize == 0 {
            throw SharedDatabaseClientFailure.failed(.objectInaccessibleException, NSLocalizedString("The remote database index is empty.", comment: ""))
        }

        thread.enterOperation()
        thread.status = NSLocalizedString("Transferring database index...", comment: "")
        let path = self.newIndexFile()
        let fileStream = path.flatMap { OutputStream(toFileAtPath: $0, append: false) }
        var complete = false
        defer {
            fileStream?.close()
            if !complete, let path { try? FileManager.default.removeItem(atPath: path) }
            thread.exitOperation()
        }
        guard let path, let fileStream else {
            throw SharedDatabaseClientFailure.failed(.objectInaccessibleException, NSLocalizedString("The remote database index could not be written to a temporary file.", comment: ""))
        }
        fileStream.open()
        // What the handler reads: the thread, the expected size, the file's
        // stream, the bytes received and the file's path.
        let context = NSMutableArray(array: [thread, NSNumber(value: databaseIndexSize), fileStream, N2MutableUInteger.mutableUInteger(with: 0), path])
        // A retry replaces the stream: the one in the context is the last.
        defer { (context.object(at: 2) as? Stream)?.close() }
        let request = NSData(bytes: "DATAB", length: 6)
        _ = try self.sendRequest(request, urgent: true, dataHandlerTarget: self, selector: NSSelectorFromString("_connection:handleData_fetchDatabaseIndex:context:"), context: Unmanaged.passUnretained(context).toOpaque())
        if thread.isCancelled { return nil }
        let received = (context.object(at: 3) as! N2MutableUInteger).unsignedIntegerValue
        if received != databaseIndexSize {
            throw SharedDatabaseClientFailure.failed(.objectInaccessibleException, String(format: NSLocalizedString("Incomplete remote database index: received %lu of %lu bytes.", comment: ""), received, databaseIndexSize))
        }
        (complete, _timestamp) = (true, date)
        updates.dates.withLock { $0.downloaded(to: path, dated: date) }
        thread.status = NSLocalizedString("Done.", comment: "")
        return path
    }

    @objc(_connection:handleData_fetchDatabaseIndex:context:)
    func _connection(_ connection: AnyObject?, handleData_fetchDatabaseIndex data: NSData?, context: NSArray) -> Int {
        // Writes what arrived of the index to its file; raises what the stream
        // could not write.
        return raisingForObjectiveC { () throws -> Int in
            let thread = context.object(at: 0) as! Thread
            let databaseIndexSize = Int(bitPattern: (context.object(at: 1) as! NSNumber).uintValue)
            let fileStream = context.object(at: 2) as! OutputStream
            let obtainedSize = context.object(at: 3) as! N2MutableUInteger

            var size = data?.length ?? 0, start = 0
            while size > 0 {
                let w = fileStream.write(data!.bytes.assumingMemoryBound(to: UInt8.self) + start, maxLength: size)
                if w > 0 {
                    size -= w
                    start += w
                    obtainedSize.unsignedIntegerValue = obtainedSize.unsignedIntegerValue + UInt(w)
                } else { throw SharedDatabaseClientFailure.failed(.genericException, fileStream.streamError?.localizedDescription ?? "(null)") }
            }

            thread.progress = 1.0 * Double(obtainedSize.unsignedIntegerValue) / Double(databaseIndexSize)
            thread.progressDetails = String(format: NSLocalizedString("Received %lu of %lu bytes", comment: ""), obtainedSize.unsignedIntegerValue, UInt(bitPattern: databaseIndexSize))

            return data?.length ?? 0
        }
    }

    @objc func fetchDatabaseTimestamp() -> TimeInterval { raisingForObjectiveC { try self.requestDatabaseTimestamp() } }

    private func requestDatabaseTimestamp() throws -> TimeInterval {
        let request = NSMutableData(bytes: "VERSI", length: 6)
        let swapped: UInt64 = try self.requestInteger(request)
        return Double(bitPattern: UInt64(bigEndian: swapped))
    }

    @objc(fetchDicomDestinationInfoForAddress:port:)
    public class func fetchDicomDestinationInfo(forAddress address: String?, port: Int) -> NSDictionary? {
        return raisingForObjectiveC { () throws -> NSDictionary? in
            var port = port
            if port == 0 { port = 8780 }
            let request = NSMutableData(bytes: "GETDI", length: 6)
            // Over the shared-database transport (NWConnection), with its 45-second
            // idle limit; a failure raises with its description, as the stream
            // connection that sent it before did.
            let thread = Thread.current
            let response: Data
            do {
                response = try DatabaseTransport.sendRequest(request as Data, toHost: address ?? "", port: port,
                                                             receiving: nil, cancelled: { thread.isCancelled })
            } catch {
                throw SharedDatabaseClientFailure.failed(.genericException, (error as NSError).localizedDescription)
            }
            if response.isEmpty {
                throw SharedDatabaseClientFailure.notConnected
            }
            // The peer's NSArchiver data, read as a dictionary of strings without
            // instantiating any class it names; NSUnarchiver let the peer choose.
            guard let info = SharedDatabaseDestinationInfo.dictionary(fromReply: response) else {
                throw SharedDatabaseClientFailure.invalidResponse
            }
            return info
        }
    }

    @objc public func fetchDicomDestinationInfo() -> NSDictionary? {
        return RemoteDicomDatabase.fetchDicomDestinationInfo(forAddress: self.address, port: self.port)
    }

    @objc(updateOnMainThread:)
    func updateOnMainThread(_ path: String?) {
        _updateLock?.lock()
        defer { _updateLock?.unlock() }

        // An update that started before viewers of this database opened
        // leaves them the index they read (SharedIndexReplacement).
        // -updateOnMainThread: runs where its name says.
        let database = ObjectIdentifier(self)
        let openViewers = MainActor.assumeIsolated { Self.openViewers(of: database) }
        guard SharedIndexReplacement.replacesIndex(openViewersOfDatabase: openViewers) else {
            if let path, path != self.storedSqlFilePath as String? {
                try? FileManager.default.removeItem(atPath: path)
            }
            NSLog("-- Remote database update dropped: %ld viewer(s) show the current index", openViewers)
            return
        }

        // What an earlier opening of this server's database could not send goes now.
        let opens = _updateTimer == nil
        defer { if opens { self.sendWhatWaits() } }

        // Core Data opens the index and its contexts, which raises.
        HorosObjCException.logged("-[RemoteDicomDatabase updateOnMainThread:]", stack: true) {
            let context = self.context(atPath: path)
            // Synchronize with both contexts before publishing the replacement.
            // The coordinators remain owned by their contexts; no stores are
            // mutated here. Keep the UI and its notifications on the main
            // thread rather than entering a coordinator's private queue.
            N2ManagedObjectContextPerformAndWait(self.managedObjectContext) {}
            N2ManagedObjectContextPerformAndWait(context) {}

            self._sqlFileName = (path as NSString?)?.lastPathComponent
            // The path of N2ManagedDatabase, without -setSqlFilePath:.
            self.storedSqlFilePath = path as NSString?
            self.horos_basePath = path as NSString?

            let previousContext = self.managedObjectContext
            if let previousContext { _ = Unmanaged.passRetained(previousContext).autorelease() }

            // A browser that shows another database holds nothing of this one.
            let this = ObjectIdentifier(self)
            MainActor.assumeIsolated {
                if let browser = BrowserDatabaseSource.process.processGraph.currentBrowser, let shown = browser.database,
                   ObjectIdentifier(shown) == this {
                    browser.studyList.holdList()
                    browser.willChangeContext()
                }
            }

            self.managedObjectContext = context
            self.updates.dates.withLock { $0.opened(path) }

            self.sendWaitingEdits(in: context)

            NotificationCenter.default.post(name: .OsirixAddToDB, object: self)
            NotificationCenter.default.post(name: ._O2AddToDBAnyway, object: self)
            NotificationCenter.default.post(name: .OsirixDicomDatabaseDidChangeContext, object: self)

            self.retireIndex(of: previousContext)

            if self._updateTimer == nil {
                // Weakly: the timer neither keeps the database alive nor calls
                // it once its deallocation has begun.
                let weakDatabase = NSHashTable<RemoteDicomDatabase>.weakObjects()
                weakDatabase.add(self)
                let timer = Timer(timeInterval: TimeInterval(PreferencesSource.process.preferences[DatabasePreferences.databaseRefreshInterval]), target: RemoteDicomDatabase.self as AnyObject, selector: #selector(RemoteDicomDatabase._updateTimerCallbackClass(_:)), userInfo: weakDatabase, repeats: true)
                self._updateTimer = timer
                RunLoop.main.add(timer, forMode: .modalPanel)
                RunLoop.main.add(timer, forMode: .default)
            }
        }
    }

    /// The index `previousContext` read goes once no context uses its
    /// coordinator, at a later update: an upload or a pass may still write in it
    /// from a context of its own. Removed when the database let go of the
    /// context, it was gone under them: Core Data could not open it again
    /// ("Error opening store") and their save failed. The indexes replaced
    /// before, which nothing uses any more, go now.
    private func retireIndex(of previousContext: NSManagedObjectContext?) {
        self._replacedIndexes.removeAll { index in
            guard index.coordinator == nil else { return false }
            try? FileManager.default.removeItem(at: index.url)
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: index.url.path + "-shm"))
            return true
        }
        if let coordinator = previousContext?.persistentStoreCoordinator, let url = coordinator.persistentStores.first?.url {
            self._replacedIndexes.append(RemoteDicomDatabaseReplacedIndex(coordinator: coordinator, url: url))
        }
    }

    @objc func update() {
        raisingForObjectiveC { try self.updateIndex() }
    }

    /// -update: downloads the server's index, and has the main thread open it;
    /// throws what the Objective-C method raises. With `ifChanged`, only an index
    /// the server gives another date than that of the one in use.
    private func updateIndex(ifChanged: Bool = false) throws {
        let thread = Thread.current

        // The index the server gives now has what was changed here before.
        if !Thread.isMainThread { changes.wait() }

        thread.enterOperation()
        _updateLock?.lock()
        downloadingIndexOfOlderSDK = true
        defer {
            downloadingIndexOfOlderSDK = false
            _updateLock?.unlock()
            thread.exitOperation()
        }
        if ifChanged, try self.hasIndexOfNow() { return self.record(.succeeded(Date())) }
        NSLog("-- Remote database update")
        thread.status = NSLocalizedString("Downloading index...", comment: "")
        guard let path = try self.downloadDatabaseIndex() else {
            throw SharedDatabaseClientFailure.failed(.genericException, "Cancelled.")
        }

        // Here, off the main thread, and before the opening can make the patient
        // identifiers again from the dates: they keep the day of birth.
        DatabaseStartupRepairs.repairBirthDates(ofDownloadedIndex: path, model: self.managedObjectModel, current: NSTimeZone.default)

        self.performSelector(onMainThread: #selector(RemoteDicomDatabase.updateOnMainThread(_:)), with: path, waitUntilDone: false)
        self.record(.succeeded(Date()))
    }

    @objc(updateThread:)
    func updateThread(_ obj: Any?) {
        autoreleasepool {
            let thread = Thread.current
            thread.name = NSLocalizedString("Updating remote database...", comment: "")
            ThreadsManager.default().addThreadAndStart(thread)
            do {
                try self.updateIndex(ifChanged: obj as? Bool ?? false)
            } catch {
                LogText.log(SharedDatabaseClientFailure.exception(for: error), stack: true, in: "-[RemoteDicomDatabase updateThread:]")
                self.record(.failed(reason: SharedDatabaseClientFailure.exception(for: error).reason ?? ""))
                self.followServer()
            }
        }
    }

    /// The 2D viewers showing the index of `database`; those of another
    /// database, a local one beside it, do not hold its updates back.
    @MainActor
    private static func openViewers(of database: ObjectIdentifier) -> Int {
        (ViewerController.getDisplayed2DViewers() ?? NSMutableArray())
            .filter { ($0 as? ViewerController)?.database.map(ObjectIdentifier.init) == database }.count
    }

    /// Brings the server's index again, on a thread of its own. Not when the
    /// browser shows another database: this one stays open for a report the
    /// editor has, and nobody reads its index; opening it again brings a new one.
    @objc public func initiateUpdate() -> Thread? { self.initiateUpdate(ifChanged: false) }

    /// The timer's turn, with `ifChanged`, asks for the date of the index first.
    private func initiateUpdate(ifChanged: Bool) -> Thread? {
        guard BrowserDatabaseSource.process.browserDatabase === self else { return nil }

        let me = ObjectIdentifier(self)
        if !SharedIndexReplacement.replacesIndex(openViewersOfDatabase: onMainActorSync({ Self.openViewers(of: me) })) {
            self.record(.heldBack)
            return nil
        }

        guard let updateLock = _updateLock, updateLock.try() else {
            return nil
        }
        defer { updateLock.unlock() }
        // The update lists itself in Activity once it runs. The
        // database serializes its updates under its update lock.
        let database = UncheckedSendableBox(self)
        return ActivityThread.startUnlisted(name: NSLocalizedString("Updating remote database...", comment: ""), keepsAwake: false) { _ in
            database.value.updateThread(ifChanged)
        }
    }

    @objc func needsUpdate() -> Bool { self.fetchDatabaseTimestamp() != _timestamp }

    /// Whether the index in use is the server's of now, by the date it gives. One
    /// that has to be asked its password again, or refuses, is left to a whole
    /// update, which says why.
    private func hasIndexOfNow() throws -> Bool {
        guard self.authenticationKnown else { return false }
        guard let answer = try self.sendRequest(NSData(bytes: "VERSI", length: 6), urgent: true) else { throw SharedDatabaseClientFailure.notConnected }
        return SharedDatabaseReply.modificationTime(in: answer as Data).map { self.isIndexOfNow(dated: $0) } ?? false
    }

    @objc(fetchFileModificationDate:)
    func fetchFileModificationDate(_ path: String?) -> String? { // ------------------------------------ this seems to be unused
        return raisingForObjectiveC {
            let request = NSMutableData(bytes: "MFILE", length: 6)
            let pathData = (path as NSString?)?.data(using: String.Encoding.unicode.rawValue)
            RemoteDicomDatabase._data(request, appendInt: UInt32(truncatingIfNeeded: pathData?.count ?? 0))
            if let pathData { request.append(pathData) }
            guard let response = try self.sendRequest(request, urgent: true), response.length > 0 else { throw SharedDatabaseClientFailure.notConnected }
            return NSString(data: response as Data, encoding: String.Encoding.unicode.rawValue) as String?
        }
    }

    /// The shared database of another computer `object` is a row of, which
    /// the browser may not show: a viewer of a shared study stays open beside
    /// a browser showing a local database, and a change the server is not told
    /// of is undone at the next update of the index. The main database for a
    /// context of an independent one, since the request leaves from the main
    /// database, which knows the server; nil for a row of a database of this
    /// computer and for an object of no database.
    static func database(of object: NSManagedObject?) -> RemoteDicomDatabase? {
        guard let database = (object?.managedObjectContext as? N2ManagedObjectContext)?.database as? RemoteDicomDatabase else { return nil }
        return database.isMainDatabase() ? database : database.mainDatabase as? RemoteDicomDatabase
    }

    @objc(object:setValue:forKey:)
    public func object(_ object: NSManagedObject?, setValue value: Any?, forKey key: String?) {
        self.setRemoteValue(value, forKey: key, of: object)
    }

    /// The same, for a value the person typed: one the server does not take is
    /// told by `refused` alone, with the reason, on the main thread and once
    /// the value here is again what it was.
    func object(_ object: NSManagedObject?, setValue value: Any?, forKey key: String?, refused: @escaping @MainActor @Sendable (_ reason: String) -> Void) {
        self.setRemoteValue(value, forKey: key, of: object, refused: refused)
    }

    /// Has the server give `object` a value, from a queue of its own: the caller
    /// is the main thread, and a server that does not answer takes its time. A
    /// value it does not take goes back here to what it was, and the person is
    /// told; with `failed`, that is called instead, and with `refused` the
    /// person is told by it.
    ///
    /// The server finds a row by its identifier in the index it gave: what
    /// is said of an image added here is said of the series or the study it is
    /// in, when the server has that, and waits for the next update otherwise.
    private func setRemoteValue(_ value: Any?, forKey key: String?, of object: NSManagedObject?, failed: (@Sendable () -> Void)? = nil,
                                refused: (@MainActor @Sendable (_ reason: String) -> Void)? = nil) {
        var object = object, key = key
        if let added = object, let path = key, server.isAddedHere(added) {
            let (row, last) = Self.row(of: added, keyPath: path)
            guard let row, !server.isAddedHere(row) else { return server.wait(toSet: .init(value), forKey: last, of: row) }
            (object, key) = (row, last)
        }
        let request = NSMutableData(bytes: "SETVA", length: 6)
        RemoteDicomDatabase._data(request, appendStringUTF8: object?.objectID.uriRepresentation().absoluteString)
        RemoteDicomDatabase._data(request, appendStringUTF8: (value as? NSNumber)?.stringValue ?? value)
        RemoteDicomDatabase._data(request, appendStringUTF8: key)
        let written = object.flatMap { object in key.map { Self.row(of: object, keyPath: $0) } }
        guard failed == nil, let row = written?.row, let key = written?.key, row.entity.attributesByName[Self.stored(key)] != nil else {
            return server.send(change: request as Data, tells: failed == nil, taken: {}, failed: failed ?? {})
        }
        let id = row.objectID, value = SharedRowEdit.Value(value), context = UncheckedSendableBox(row.managedObjectContext), journal = server.journal
        let database = UncheckedSendableBox(server), reason = SharedDatabaseCommand.actionRequired(for: request as Data) ?? ""
        let change = journal.begin(id, key, former: .init(row.committedValues(forKeys: [Self.stored(key)])[Self.stored(key)]))
        server.send(change: request as Data, tells: refused == nil, taken: { journal.taken(id, key, value) }, failed: {
            guard let former = journal.refused(id, key, change: change) else { return }
            context.value?.perform {
                defer { if let refused { onMainRunLoop { refused(reason) } } }
                guard let row = try? context.value?.existingObject(with: id) else { return }
                row.willAccessValue(forKey: nil) // a fault has no stored value
                guard SharedRowEdit.Value(row.primitiveValue(forKey: RemoteDicomDatabase.stored(key))) != former else { return }
                RemoteDicomDatabase.write(former.object, forKey: key, in: row)
                // The annotations SR waits for the server with the value it did not take.
                if key.hasPrefix("comment") || key == "stateText" || key == "isKeyImage" {
                    let series = row as? DicomSeries ?? (row as? DicomImage)?.series
                    (row as? DicomStudy ?? series?.study)?.archiveAnnotationsAsDICOMSR()
                }
                _ = (context.value as? N2ManagedObjectContext)?.database?.save(nil)
                database.value.showWhatWentBack()
            }
        })
    }

    /// Sends `request`, a change of the server's index, in its turn. The person
    /// learns of the first of a run of failures, when `tells`.
    func send(change request: Data, tells: Bool = true, taken: @escaping @Sendable () -> Void, failed: @escaping @Sendable () -> Void) {
        let database = UncheckedSendableBox(self), title = self.name ?? ""
        changes.add(tells: tells, { database.value.isTaken(request) }, ended: { outcome in
            guard case .failed(let isFirst) = outcome else { return taken() }
            failed()
            guard isFirst, let message = SharedDatabaseCommand.actionRequired(for: request) else { return }
            let tell: @MainActor @Sendable () -> Void = {
                _ = HorosAlertPanel.run(title: title, message: message, defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            }
            // On the main thread only as the application quits, whose run loop ends.
            if Thread.isMainThread { MainActor.assumeIsolated(tell) } else { onMainRunLoop(tell) }
        })
    }

    /// Shows in the list and in the viewers the values that went back, after
    /// each change the server did not take, also when the person knows already
    /// that it takes none: the controls stay as the person left them otherwise.
    /// Once for the values that go back together, as of all the images marked at
    /// once.
    func showWhatWentBack() {
        guard !showsWhatWentBack.exchange(true, ordering: .relaxed) else { return }
        let database = UncheckedSendableBox(self)
        onMainRunLoop {
            database.value.showsWhatWentBack.store(false, ordering: .relaxed)
            BrowserDatabaseSource.process.processGraph.currentBrowser?.refreshDatabase(nil)
            for case let viewer as ViewerController in ViewerController.getDisplayed2DViewers() ?? [] { viewer.studyAnnotations.showStored() }
        }
    }

    /// Whether the server took `request`, which it says with an empty answer.
    private func isTaken(_ request: Data) -> Bool {
        guard self.answer(to: request, for: "-[RemoteDicomDatabase object:setValue:forKey:]") != nil else { return false }
        do {
            _timestamp = try self.requestDatabaseTimestamp()
        } catch {
            // Without the date of the index the change is made all the same.
            LogText.log(SharedDatabaseClientFailure.exception(for: error), stack: false, in: "-[RemoteDicomDatabase object:setValue:forKey:]")
        }
        return true
    }

    /// Whether `row` was added to this copy of the index: the server does not
    /// know it by its identifier, which may name a row of its own.
    func isAddedHere(_ row: NSManagedObject) -> Bool {
        row.objectID.isTemporaryID || addedRows[row.objectID] == true
    }

    /// What a context of this database saves: the rows it inserts are of this copy alone.
    @objc private func contextDidSave(_ notification: Notification) {
        guard let context = notification.object as? N2ManagedObjectContext, (context.database as? RemoteDicomDatabase)?.server === self,
              let inserted = notification.userInfo?[NSInsertedObjectsKey] as? Set<NSManagedObject> else { return }
        addedRows.set(true, of: inserted.map(\.objectID))
    }

    /// The row the last key of `keyPath` is of, and that key.
    private static func row(of object: NSManagedObject, keyPath: String) -> (row: NSManagedObject?, key: String) {
        guard let image = object as? DicomImage, keyPath.hasPrefix("series.") else { return (object, keyPath) }
        return (row(keyPath.hasPrefix("series.study.") ? .study : .series, of: image), (keyPath as NSString).pathExtension)
    }

    private static func row(_ kind: SharedRowEdit.Row, of image: DicomImage) -> NSManagedObject? {
        switch kind {
        case .image: image
        case .series: image.series
        case .study: image.series?.study
        }
    }

    /// `value` of a row added here waits for the update that brings the row.
    func wait(toSet value: SharedRowEdit.Value, forKey key: String, of row: NSManagedObject?) {
        var kind = SharedRowEdit.Row.image, images = [row as? DicomImage]
        if let series = row as? DicomSeries {
            (kind, images) = (.series, (series.images ?? []).map { $0 as? DicomImage })
        } else if let study = row as? DicomStudy {
            (kind, images) = (.study, (study.series ?? []).flatMap { (($0 as? DicomSeries)?.images ?? []).map { $0 as? DicomImage } })
        }
        guard let image = images.lazy.compactMap({ $0 }).first(where: { $0.compressedSopInstanceUID != nil }) else {
            NSLog("---- shared database: a value of a new row without an image is not sent to the server")
            return
        }
        waitingEdits.withLock { $0.add(.init(instance: image.compressedSopInstanceUID, frame: image.frameID, row: kind, key: key, value: value)) }
    }

    /// What the server did not take waits for the next update.
    func keepWaiting(_ edit: SharedRowEdit) { waitingEdits.withLock { $0.keep(edit) } }

    /// After an update: what was edited in rows the new index has now is
    /// written in it, as the server will hold it, and on the server, which can
    /// be told their identifiers now. The others, and what the server did not
    /// take, wait for a next update. The local value is the stored one alone:
    /// the edit itself did already what setting it does besides. On the main
    /// thread, before the browser is told of the new index.
    private func sendWaitingEdits(in context: NSManagedObjectContext?) {
        guard let context else { return }
        for edit in waitingEdits.withLock({ $0.take() }) {
            let album = SharedAlbum(key: edit.key)
            var rows: [NSManagedObject] = []
            N2ManagedObjectContextPerformAndWait(context) {
                let request = NSFetchRequest<DicomImage>(entityName: DicomDatabaseImageEntityName)
                request.predicate = NSPredicate(format: "compressedSopInstanceUID == %@", edit.instance as NSData)
                let images = (try? context.fetch(request)) ?? []
                rows = edit.row == .image ? images.filter { $0.frameID == edit.frame } : images.prefix(1).compactMap { Self.row(edit.row, of: $0) }
                for row in rows where album == nil { Self.write(edit.value.object, forKey: edit.key, in: row) }
            }
            let database = UncheckedSendableBox(self)
            for row in rows {
                if let album {
                    (row as? DicomStudy).map { self.setMembership(edit, of: $0, in: album) }
                } else {
                    self.setRemoteValue(edit.value.object, forKey: edit.key, of: row, failed: { database.value.keepWaiting(edit) })
                }
            }
            if rows.isEmpty { self.keepWaiting(edit) }
        }
    }

    /// The attribute the index keeps `key` in.
    private static func stored(_ key: String) -> String { key == "isKeyImage" ? "storedIsKeyImage" : key }

    /// The stored value alone.
    private static func write(_ value: Any?, forKey key: String, in row: NSManagedObject) {
        if key == "isKeyImage", let image = row as? DicomImage { return image.takeKeyImageAnnotation(value as? NSNumber ?? false) }
        guard row.entity.attributesByName[key] != nil else { return }
        row.willChangeValue(forKey: key)
        row.setPrimitiveValue(value, forKey: key)
        row.didChangeValue(forKey: key)
    }

    /// Has the server give a study of its index another patient, and the files
    /// it keeps of it, before the edited images are sent there.
    func correctPatient(_ correction: SharedDatabasePatientCorrection) -> SharedDatabasePatientCorrection.Answer {
        .init(self.answer(to: correction.request, for: "-[RemoteDicomDatabase correctPatient:]"))
    }

    /// The server's answer to `request`; nil, and a line in the log, without one.
    private func answer(to request: Data, for method: String) -> Data? {
        do {
            // The request logs a failure and answers nil.
            return try self.sendRequest(request as NSData, urgent: true) as Data?
        } catch {
            LogText.log(SharedDatabaseClientFailure.exception(for: error), stack: true, in: method)
            return nil
        }
    }

    /// An edited file is about to be sent, which the import files under
    /// `identity`: once the server has it, `image` is to leave its place there.
    func replace(_ image: SharedDatabaseReplacedImagesQueue.Image, with identity: EditedStudyRule.Identity) {
        replacedImages.add(image, goingTo: identity.studyInstanceUID, patientUID: identity.patientUID)
    }

    /// Has the server take images out of a study, which an upload brought in
    /// another or with other identifiers; without images, asks whether it can.
    func removeReplacedImages(_ replaced: SharedDatabaseReplacedImages) -> SharedDatabaseReplacedImages.Answer {
        .init(self.answer(to: replaced.request, for: "-[RemoteDicomDatabase removeReplacedImages:]"))
    }

    /// Has the server take out the images that the files at `paths`, which it
    /// filed, replace, and those of an earlier request it did not answer. What
    /// it does not answer now waits for the next update, or the next opening.
    func removeReplacedImages(filed paths: [String]) {
        for (request, images) in SharedDatabaseReplacedImagesQueue.requests(for: replacedImages.filed(paths)) {
            replacedImages.ended(images, answered: self.removeReplacedImages(request) != .unanswered)
        }
    }

    public override func addStudies(_ dicomStudies: [Any]!, to dicomAlbum: DicomAlbum!) {
        let members = (dicomAlbum?.studies ?? []).compactMap { ($0 as? NSManagedObject)?.objectID }
        super.addStudies(dicomStudies, to: dicomAlbum)
        self.tellServer(.add, of: dicomStudies, in: dicomAlbum, members: members)
    }

    @objc(uploadFilesAtPaths:imageObjects:)
    public func uploadFiles(atPaths paths: [Any]?, imageObjects images: [Any]?) {
        return self.uploadFiles(atPaths: paths, imageObjects: images, generatedByOsiriX: false)
    }

    @objc(uploadFilesAtPaths:imageObjects:generatedByOsiriX:)
    public func uploadFiles(atPaths paths: [Any]?, imageObjects images: [Any]?, generatedByOsiriX: Bool) {
        _ = self.upload(filesAt: paths, imageObjects: images, generatedByOsiriX: generatedByOsiriX)
    }

    /// Sends files now, and answers how many the server does not have for all
    /// that: those it gave no answer to, and those that are not DICOM and that it
    /// did not file. The latter go in requests of their own, with their name and
    /// date, once the server said that it takes such files; one of a format it
    /// does not take stays here. A cancelled sending leaves out what it had not
    /// come to. Raises as the Objective-C method does.
    func upload(filesAt paths: [Any]?, imageObjects images: [Any]?, generatedByOsiriX: Bool) -> Int {
        let paths = paths ?? [], answer = NamedFilesAnswer()
        var places: [Bool: [Int]] = [:], missing = 0
        for (place, path) in paths.enumerated() {
            // A file that is not there fails the upload, as before.
            let path = path as? String ?? "", isNamed = FileManager.default.fileExists(atPath: path) && !DicomFile.isDICOMFile(path)
            if isNamed, let refusal = self.refusalOfNamedFile(path, answer) {
                // Another extension than those the import knows can be a part of a name with a point in it, a patient's.
                let ending = (path as NSString).pathExtension.lowercased(), format = ImportFormats.isTakenFromClient(ending) ? ending : "unknown"
                NSLog("---- shared database: a file of the format %@ %@", format, refusal)
                // The question gets no answer either once the sending is cancelled.
                missing += Thread.current.isCancelled ? 0 : 1
            } else {
                places[isNamed, default: []].append(place)
            }
        }
        for isNamed in [false, true] {
            guard let places = places[isNamed] else { continue }
            let sent = places.map { paths[$0] }
            var tally = SharedUploadTally()
            raisingForObjectiveC {
                try self.uploadFiles(atPaths: sent, imageObjects: images.map { images in places.compactMap { $0 < images.count ? (images[$0] as? NSObject).map { [$0] } : nil } },
                                     generatedByOsiriX: generatedByOsiriX, separately: false,
                                     names: isNamed ? sent.map { SharedUpload.name(ofFileAt: $0 as? String ?? "") } : [], tally: &tally)
            }
            missing += tally.unfiled + (Thread.current.isCancelled ? 0 : sent.count - tally.answered)
        }
        return missing
    }

    /// The upload, which counts in `tally` the files of the requests the
    /// server answered, the first of `paths`. A request that gets no answer, or
    /// a part of one, ends it: the files after it are sent by a next attempt, in
    /// their order, and those before it are not sent twice. `images` are those
    /// of each file; `separately` sends each file in a request of its own.
    /// `names` are those of the files when they are not DICOM, and empty otherwise:
    /// each goes with the date its file was created.
    private func uploadFiles(atPaths paths: [Any]?, imageObjects images: [[NSObject]]?, generatedByOsiriX: Bool, separately: Bool,
                             names: [ImportedFileOrigin] = [], tally: inout SharedUploadTally) throws {
        let paths: NSArray = (paths as NSArray?) ?? NSArray()
        let isNamed = !names.isEmpty && names.count == paths.count
        let thread = Thread.current
        thread.enterOperation()
        defer { thread.exitOperation() }
        for path in paths {
            if !FileManager.default.fileExists(atPath: (path as? String) ?? "") {
                throw SharedDatabaseClientFailure.noFile
            }
        }
        var failure: Error? = nil
        // The images take the names the server gave by KVC, and their context
        // saves: Core Data raises.
        let raised = HorosObjCException.caught {
            do {
                let request = NSMutableData(bytes: isNamed ? "SENDN" : generatedByOsiriX ? "SENDG" : "SENDD", length: 6)
                RemoteDicomDatabase._data(request, appendInt: UInt32(truncatingIfNeeded: paths.count))
                let filesInRequest = NSMutableArray()
                var imagesInRequest: [[NSObject]] = []
                var formatsInRequest: [String] = []

                for i in 0..<paths.count {
                    let path = paths.object(at: i)
                    thread.progress = 1.0 * Double(i - filesInRequest.count / 2) / Double(paths.count)

                    filesInRequest.add(path)
                    if let images, i < images.count { imagesInRequest.append(images[i]) }
                    formatsInRequest.append(isNamed ? (names[i].name as NSString).pathExtension.lowercased() : "dcm")

                    // One that is gone since the sending began fails it: it is no file of no bytes.
                    guard let fileData = NSData(contentsOfFile: (path as? String) ?? "") else { throw SharedDatabaseClientFailure.noFile }
                    if isNamed {
                        let created = (try? FileManager.default.attributesOfItem(atPath: path as? String ?? ""))?[.creationDate] as? Date
                        guard let field = SharedDatabaseFileName(name: names[i].name, folderKey: names[i].folderKey, created: created)?.field else { throw SharedDatabaseClientFailure.noFile }
                        request.append(field)
                    }
                    RemoteDicomDatabase._data(request, appendInt: UInt32(truncatingIfNeeded: fileData.length))
                    request.append(fileData as Data)

                    if separately || request.length > 32 * 1024 * 1024 || i == paths.count - 1 { // we split the send in smaller chunks to avoid allocation problems
                        let count = NSMutableData()
                        RemoteDicomDatabase._data(count, appendInt: UInt32(truncatingIfNeeded: filesInRequest.count))
                        request.replaceBytes(in: NSRange(location: 6, length: count.length), withBytes: count.bytes, length: count.length)

                        // The request logs a failure and answers nil.
                        guard let response = try self.sendRequest(request, urgent: true) else {
                            break
                        }
                        // A server that refuses the request, which one that asks for a
                        // password from now on does, or fails to write a file closes the
                        // connection, which reads as an empty answer.
                        guard let reply = SharedDatabaseUploadReply(response as Data) else {
                            NSLog("---- shared database: the server closed the connection without a whole answer to %ld file(s)", filesInRequest.count)
                            server.authenticationKnown = false
                            break
                        }
                        tally.answered(files: filesInRequest.count, filed: reply.pathNumbers.count, filedFiles: isNamed ? reply.fileCount : nil)
                        self.giveNames(to: imagesInRequest, of: formatsInRequest, from: reply)

                        request.length = 6 + count.length
                        filesInRequest.removeAllObjects()
                        (imagesInRequest, formatsInRequest) = ([], [])
                    }

                    if thread.isCancelled {
                        break
                    }
                }

                try? (images?.joined().first as? NSManagedObject)?.managedObjectContext?.save()
            } catch {
                failure = error
            }
        }
        if let raised { throw SharedDatabaseClientFailure.raised(raised) }
        if let failure { throw failure }
    }

    /// Gives the images of each file of a request the name the server gave the
    /// file, a number and its format. When its answer does not say which name is of which file, they get
    /// none, and wait for the update that brings the server's index.
    private func giveNames(to files: [[NSObject]], of formats: [String], from reply: SharedDatabaseUploadReply) {
        guard !files.isEmpty else { return }
        guard let numbers = reply.fileNumbers(images: files.map(\.count)) else {
            let imageCount = files.joined().count
            NSLog("---- shared database: the server answered %ld name(s) for %ld image(s) of %ld file(s), which are not asked for until the next update",
                  reply.pathNumbers.count, imageCount, files.count)
            return
        }
        for ((images, number), format) in zip(zip(files, numbers), formats) {
            let name = "\(number).\(format)"
            for image in images {
                image.setValue(name, forKey: "path")
                image.setValue(NSNumber(value: true), forKey: "inDatabaseFolder")
            }
            server.fileNames.set(.given(name), of: images.compactMap { ($0 as? NSManagedObject)?.objectID })
        }
    }

    @objc(cacheDataForImage:maxFiles:)
    public func cacheData(for image: DicomImage?, maxFiles: Int) -> String? {
        guard let image else {
            N2LogStackTraceMessage("image == nil")
            return nil
        }

        let localPath = self.localPath(for: image)

        if FileManager.default.fileExists(atPath: localPath ?? "") {
            return localPath
        }
        guard self.serverPath(of: image) != nil else { return nil }

        let localPaths = NSMutableArray()
        let remotePaths = NSMutableArray()

        let seriesImages = (image.series?.images as NSSet?)?.allObjects as NSArray?
        // The files after this image's, in the order of the series: file by
        // file when it is held in several multi-frame files, whose frames the
        // sort descriptors mix, and every file would be fetched at once.
        let images: NSArray = DicomSeries.fileByFile(seriesImages?.sortedArray(using: (image.series?.sortDescriptorsForImages() as? [NSSortDescriptor]) ?? [])) as NSArray? ?? NSArray()

        var size = 0
        var i = images.index(of: image)

        while i < images.count {
            let iImage = images.object(at: i) as! DicomImage
            i += 1
            let iLocalPath = self.localPath(for: iImage)

            if FileManager.default.fileExists(atPath: iLocalPath ?? "") || (iLocalPath.map { localPaths.contains($0) } ?? false) {
                continue
            }
            guard let remotePath = self.serverPath(of: iImage) else { continue }

            raisingForObjectiveC {
                try remoteDicomDatabaseAdd(localPaths, iLocalPath)
                try remoteDicomDatabaseAdd(remotePaths, remotePath)
            }

            let width = iImage.width()?.int32Value ?? 0
            let height = iImage.height()?.int32Value ?? 0
            let frames = iImage.numberOfFrames?.int32Value ?? 0
            size += Int(width &* height &* 2 &* frames)

            if maxFiles == 1 || size >= maxFiles * 512 * 512 * 2 {
                break
            }
        }
        if localPaths.count == 0 {
            return nil
        }

        // The file of this image may have come without some of those fetched with it.
        return raisingForObjectiveC { try self.download(remotePaths as? [Any], to: localPaths as? [Any]) }
            || FileManager.default.fileExists(atPath: localPath ?? "") ? localPath : nil
    }

    /// The copy here of the file of `image`, when it was fetched already.
    func cachedFile(of image: DicomImage) -> String? {
        self.localPath(for: image).flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }

    /// Whether the server takes files that are not DICOM, once it was asked: one
    /// object for all the files of a call of the indexer.
    final class NamedFilesAnswer { var value: Bool? }

    /// Why a file that is not DICOM is not added; nil when it is. It goes to the
    /// server with its name, by which it is read there. One with an earlier
    /// version of the application, which closes the connection at the question,
    /// takes it for a damaged DICOM file, and it was gone here at the next update.
    func refusalOfNamedFile(_ path: String?, _ answer: NamedFilesAnswer) -> String? {
        if ImportFormats.isTakenFromClient(((path ?? "") as NSString).pathExtension) {
            let taken = answer.value ?? (self.answer(to: SharedDatabaseFileName.question, for: "-[RemoteDicomDatabase refusalOfNamedFile:]")
                .flatMap(SharedDatabaseUploadReply.init) != nil)
            answer.value = taken
            if taken { return nil }
        }
        return NSLocalizedString("is not DICOM, and the computer that shares the database cannot take it: it did not answer, or has an earlier version of the application. Import it on that computer",
                                 comment: "Follows the name of a refused file")
    }

    /// Whether the files of `images` are on this computer.
    func hasFiles(of images: [DicomImage]) -> Bool {
        images.allSatisfy { image in (image.completePath() as String?).map(FileManager.default.fileExists(atPath:)) ?? false }
    }

    /// Downloads the files of `images` that are not on this computer, several
    /// in a request as -cacheDataForImage:maxFiles: does; whether it has them
    /// all then.
    func downloadFiles(of images: [DicomImage]) -> Bool {
        var wanted = Set<String>(), remotePaths: [String] = [], localPaths: [String] = [], size = 0
        func request() -> Bool {
            defer { (remotePaths, localPaths, size) = ([], [], 0) }
            do {
                return localPaths.isEmpty ? true : try self.download(remotePaths, to: localPaths)
            } catch {
                LogText.log(SharedDatabaseClientFailure.exception(for: error), stack: true, in: "-[RemoteDicomDatabase downloadFilesOfImages:]")
                return false
            }
        }
        for image in images {
            guard let path = image.completePath() as String?, !FileManager.default.fileExists(atPath: path), wanted.insert(path).inserted else { continue }
            guard path == self.localPath(for: image), let remotePath = self.serverPath(of: image) else { return false }
            remotePaths.append(remotePath)
            localPaths.append(path)
            size += (image.width()?.intValue ?? 0) * (image.height()?.intValue ?? 0) * 2 * max(1, image.numberOfFrames?.intValue ?? 1)
            if size >= 50 * 512 * 512 * 2, !request() { return false }
        }
        return request() && self.hasFiles(of: images)
    }

    @objc(refreshCacheDataForImage:)
    public func refreshCacheData(for image: DicomImage?) -> String? {
        guard let image, let path = self.serverPath(of: image), (path as NSString).length > 0 else { return nil }
        let destination = self.localPath(for: image)
        let remotePaths = NSMutableArray(object: path)
        let localPaths = NSMutableArray()
        return raisingForObjectiveC {
            try remoteDicomDatabaseAdd(localPaths, destination)
            return try self.download(remotePaths as? [Any], to: localPaths as? [Any])
        } ? destination : nil
    }

    @objc(downloadRemotePaths:toLocalPaths:)
    func downloadRemotePaths(_ remotePaths: [Any]?, toLocalPaths localPaths: [Any]?) -> Bool {
        return raisingForObjectiveC { try self.download(remotePaths, to: localPaths) }
    }

    /// -downloadRemotePaths:toLocalPaths:: whether every file arrived, each at
    /// its local path; throws what the Objective-C method raises.
    private func download(_ remotePaths: [Any]?, to localPaths: [Any]?) throws -> Bool {
        let request = NSMutableData(bytes: "DICOM", length: 6)

        RemoteDicomDatabase._data(request, appendInt: UInt32(truncatingIfNeeded: localPaths?.count ?? 0))
        for remotePath in remotePaths ?? [] {
            RemoteDicomDatabase._data(request, appendStringUTF8: remotePath)
        }
        for localPath in localPaths ?? [] {
            RemoteDicomDatabase._data(request, appendStringUTF8: localPath)
        }

        let context = NSMutableDictionary(object: localPaths as Any, forKey: "expected" as NSString)
        // The first attempt needs its protocol state as much as a retry does: without it the
        // handler found no files remaining and refused every download.
        horosResetRemoteDownload(context)
        defer { horosCleanupRemoteDownload(context) }
        _ = try self.sendRequest(request, urgent: true, dataHandlerTarget: self, selector: NSSelectorFromString("_connection:handleData_fetchDataForImage:context:"), context: Unmanaged.passUnretained(context).toOpaque())
        return ((context.object(forKey: "remaining") as? NSSet)?.count ?? 0) == 0 && context.object(forKey: "state") != nil
    }

    @objc(_connection:handleData_fetchDataForImage:context:)
    func _connection(_ connection: AnyObject?, handleData_fetchDataForImage data: NSData?, context: NSMutableDictionary) -> Int {
        // Writes what arrived of the files to temporary files and moves each,
        // once whole, to the local path the server named; raises what breaks
        // the protocol or cannot be written. A file the server cannot read
        // comes without bytes: it stays among those that remain.
        return raisingForObjectiveC { () throws -> Int in
            let values = context.object(forKey: "state") as! NSMutableArray
            let remaining = context.object(forKey: "remaining") as! NSMutableSet
            let state = values.object(at: 0) as! N2MutableUInteger
            var readSize = 0
            let length = data?.length ?? 0

            // context[0] state
            // context[1] number of files in response
            // context[2] number of files done handling
            // context[3] size of file
            // context[4] temporary file path
            // context[5] output stream to temporary file
            // context[6] total size written to temporary file
            // context[7] size of filename

            while length > readSize {
                let bytes = data!.bytes
                switch state.unsignedIntegerValue {
                case 0: // expecting number of files in response
                    if length - readSize >= 4 {
                        var big: UInt32 = 0
                        data!.getBytes(&big, range: NSRange(location: readSize, length: 4))
                        let n = UInt32(bigEndian: big)
                        if n == 0 || Int(n) != remaining.count {
                            throw SharedDatabaseClientFailure.failed(NSExceptionName(rawValue: "RemoteDownload"), "Unexpected file count in remote response.")
                        }
                        values.add(NSNumber(value: n)) // [1]
                        values.add(N2MutableUInteger.mutableUInteger(with: 0)) // [2]
                        readSize += 4
                        state.unsignedIntegerValue = 1
                    } else { return readSize }
                case 1: // expecting size of next file
                    if length - readSize >= 4 {
                        var big: UInt32 = 0
                        data!.getBytes(&big, range: NSRange(location: readSize, length: 4))
                        let l = UInt32(bigEndian: big)
                        values.add(NSNumber(value: l)) // [3]

                        let path: String? = FileManager.default.tmpFilePath(inDir: self.tempDirPath())
                        try remoteDicomDatabaseAdd(values, path) // [4]
                        let stream = path.flatMap { OutputStream(toFileAtPath: $0, append: false) }
                        stream?.open()
                        try remoteDicomDatabaseAdd(values, stream) // [5]
                        values.add(N2MutableUInteger.mutableUInteger(with: 0)) // [6]

                        readSize += 4
                        state.unsignedIntegerValue = 2
                    } else { return readSize }
                case 2: // expecting file data, its length is in context
                    let l = (values.object(at: 3) as! NSNumber).uint32Value
                    let stream = values.object(at: 5) as! OutputStream
                    let streamSize = values.object(at: 6) as! N2MutableUInteger
                    var ll = UInt32(truncatingIfNeeded: min(UInt(length - readSize), UInt(l) &- streamSize.unsignedIntegerValue))
                    while ll > 0 {
                        let w = stream.write(bytes.assumingMemoryBound(to: UInt8.self) + readSize, maxLength: Int(ll))
                        if w > 0 {
                            ll -= UInt32(truncatingIfNeeded: w)
                            readSize += w
                            streamSize.unsignedIntegerValue = streamSize.unsignedIntegerValue + UInt(w)
                        } else { throw SharedDatabaseClientFailure.failed(.genericException, stream.streamError?.localizedDescription ?? "(null)") }
                    }

                    if streamSize.unsignedIntegerValue >= UInt(l) {
                        state.unsignedIntegerValue = 3
                    }
                case 3: // expecting length of name of received file
                    if length - readSize >= 4 {
                        var big: UInt32 = 0
                        data!.getBytes(&big, range: NSRange(location: readSize, length: 4))
                        let l = UInt32(bigEndian: big)
                        var maximum: UInt = 0
                        for expected in remaining { maximum = max(maximum, UInt((expected as! NSString).lengthOfBytes(using: String.Encoding.utf8.rawValue)) + 1) }
                        if l < 2 || UInt(l) > maximum {
                            throw SharedDatabaseClientFailure.failed(NSExceptionName(rawValue: "RemoteDownload"), "Invalid remote filename length.")
                        }
                        values.add(NSNumber(value: l)) // [7]
                        readSize += 4
                        state.unsignedIntegerValue = 4
                    } else { return readSize }
                case 4:
                    let pathSize = Int((values.object(at: 7) as! NSNumber).uint32Value)
                    if length - readSize >= pathSize {
                        let name = (bytes + readSize).assumingMemoryBound(to: CChar.self)
                        if name[pathSize - 1] != 0 || memchr(name, 0, pathSize - 1) != nil {
                            throw SharedDatabaseClientFailure.failed(NSExceptionName(rawValue: "RemoteDownload"), "Invalid remote filename encoding.")
                        }
                        guard let path = NSString(bytes: name, length: pathSize - 1, encoding: String.Encoding.utf8.rawValue), remaining.contains(path) else {
                            throw SharedDatabaseClientFailure.failed(NSExceptionName(rawValue: "RemoteDownload"), "Unexpected remote destination.")
                        }
                        readSize += pathSize
                        //DLog(@"RDD path is %@", path);
                        values.removeLastObject() // rm [7]
                        values.removeLastObject() // rm [6]
                        (values.object(at: 5) as! OutputStream).close()
                        values.removeLastObject() // rm [5]

                        let isLost = (values.object(at: 3) as? NSNumber)?.uint32Value == 0
                        let existing = try? FileManager.default.attributesOfItem(atPath: path as String)
                        if let existing, (existing[.type] as? String) != FileAttributeType.typeRegular.rawValue {
                            throw SharedDatabaseClientFailure.failed(NSExceptionName(rawValue: "RemoteDownload"), "The cache destination is not a regular file.")
                        }
                        let temporary = values.object(at: 4) as! NSString
                        if !isLost, rename(temporary.fileSystemRepresentation, path.fileSystemRepresentation) != 0 {
                            let installationCode = errno
                            var installationError: NSError? = nil
                            // Normally cache and temporary files share a volume. Only
                            // cross-volume installs need another prepared copy.
                            if installationCode != EXDEV || !HorosReplaceReportFile(temporary as String, path as String, &installationError) {
                                throw SharedDatabaseClientFailure.failed(NSExceptionName(rawValue: "RemoteDownload"), String(format: "Remote cache installation failed (%d).", installationCode))
                            }
                        }
                        try? FileManager.default.removeItem(atPath: temporary as String)
                        if !isLost { remaining.remove(path) }

                        values.removeLastObject() // rm [4]
                        values.removeLastObject() // rm [3]
                        state.unsignedIntegerValue = 1

                        let counter = values.object(at: 2) as! N2MutableUInteger
                        // After the last file the response ends with the connection,
                        // which the transport closes; the handler gets no connection.
                        counter.increment()
                    } else { return readSize }
                default:
                    break
                }
            }

            return readSize
        }
    }

    public override func cleanForFreeSpaceMB(_ freeMemoryRequested: Int) {
    }

    public override func cleanOldStuff() {
    }

    public override func initiateCleanUnlessAlreadyCleaning() {
    }

    // MARK: Special

    public override func rebuildAllowed() -> Bool {
        return false
    }

    public override func initiateImportFilesFromIncomingDirUnlessAlreadyImporting() {
        self.requestPassForFilesThatWait()
    }

    /// The folder of a remote database holds only what was put there for it: a
    /// URL, an archive, what a pass gave back or what conversion returned. The
    /// timer of the incoming folders looks at local databases alone, so the
    /// timer of the updates looks here, and a pass that would find nothing is
    /// not asked for. The files then go to the server as any others added.
    private func requestPassForFilesThatWait() {
        if self.hasFilesToImport() {
            DatabaseIngest.process.schedulePass(over: self)
        }
    }

    public override func rebuild(_ complete: Bool) { // do nothing
    }

    public override func addDefaultAlbums() { // do nothing
    }
}

/// @unchecked Sendable, restated from NSManagedObjectContext: the context's
/// own queue contract governs its use, and this subclass adds nothing to it.
/// The class names the contexts of a remote database.
@objc(RemoteDicomDatabaseManagedObjectContext)
final class RemoteDicomDatabaseManagedObjectContext: N2ManagedObjectContext, @unchecked Sendable {
}
