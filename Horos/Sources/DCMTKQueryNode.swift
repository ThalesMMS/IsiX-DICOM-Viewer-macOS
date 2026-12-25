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
import IsiXDICOMNetwork
import IsiXKeychain
import Synchronization
import IsiXDICOMFile
import IsiXPreferences

/// A value the threads of one operation share, read and changed under its own lock.
final class QueryNodeShared<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func read<T>(_ body: (Value) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body(value)
    }

    @discardableResult
    func modify<T>(_ body: (inout Value) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body(&value)
    }

    var current: Value { read { $0 } }
}

/// A node of the Query window's results: the root of a search, a study, a
/// series or an image of a DICOM or DICOMweb node, and what it takes to list
/// its children and to retrieve it.
///
/// What it was is split by responsibility: this file holds the node itself
/// (its attributes, children and settings); +Query the searches,
/// +Network the DIMSE associations, +Retrieve the retrieves,
/// +RetrieveInventory the record of what a retrieve expects, +WADO the
/// WADO-URI retrieve and +DICOMweb the DICOMweb one. DCMTK is reached only
/// through Adapters/DCMTK, and what does not depend on the app (the
/// identifiers, the DICOMweb search, the progress) is in IsiXDICOMNetwork.
///
/// The selectors and KVC keys are the Objective-C class's: the Query window,
/// the browser's comparative studies, the probes in tools/ and Locations
/// reach them by name.
/// @usableFromInline because its subclasses are, so that a Release build exports
/// their Objective-C classes for plugins built against the former SDK: Swift asks
/// the superclass of such a class to have it too.
///
/// Its superclass is the one that SDK gave it, DCMTKServiceClassUser, which
/// keeps the peer (the AE titles, _hostname, _port, the transfer syntax, the
/// compression and the other settings) and _abortAssociation, set to give up
/// the association in progress, as the Query window's Stop does.
@objc(DCMTKQueryNode) @usableFromInline
class DCMTKQueryNode: DCMTKServiceClassUser, @unchecked Sendable {

    // MARK: The peer

    @objc var transferSyntax: Int32 { givenTransferSyntax }
    @objc var compression: Float { givenCompression }
    /// Replaced, never changed in place: a study adds its UID for its series.
    var extraParametersStorage: NSDictionary? {
        get { givenExtraParameters.map { NSDictionary(dictionary: $0) } }
        set { givenExtraParameters = newValue as? [AnyHashable: Any] }
    }
    let association: DICOMAssociationSettings

    // MARK: Attributes, as the response gave them

    var uidValue: String? { didSet { _uid = uidValue as NSString? } }
    var descriptionValue: String? { didSet { _theDescription = descriptionValue as NSString? } }
    var nameValue: String? { didSet { _name = nameValue as NSString? } }
    var patientIDValue: String? { didSet { _patientID = patientIDValue as NSString? } }
    var referringPhysicianValue: String? { didSet { _referringPhysician = referringPhysicianValue as NSString? } }
    var performingPhysicianValue: String? { didSet { _performingPhysician = performingPhysicianValue as NSString? } }
    var institutionNameValue: String? { didSet { _institutionName = institutionNameValue as NSString? } }
    var commentsValue: String? { didSet { _comments = commentsValue as NSString? } }
    var interpretationStatusIDValue: String? { didSet { _interpretationStatusID = interpretationStatusIDValue as NSString? } }
    var accessionNumberValue: String? { didSet { _accessionNumber = accessionNumberValue as NSString? } }
    var dateValue: DICOMCalendarDate?
    var birthdateValue: DICOMCalendarDate?
    var timeValue: DICOMCalendarDate?
    var modalityValue: String? { didSet { _modality = modalityValue as NSString? } }
    var numberImagesValue: NSNumber?
    var specificCharacterSet: String? { didSet { _specificCharacterSet = specificCharacterSet as NSString? } }
    final var logEntryValue: NSManagedObject?

    // MARK: Instance variables of the former plugin SDK

    // Plugins built for the former Horos or OsiriX SDK read and write the
    // node's instance variables at the offset the application exports for
    // each, so each is a stored field of this class with the type the C
    // declaration has in memory, never private, lazy, weak or observed: the
    // dates, the number of images, the children, the log entry, the flags, the
    // counts, the dictionaries of the series and the retrieve's plan are the
    // node's own fields. The texts of the response are Swift strings above,
    // which the node reads; these are their copies, written whenever one is
    // set and never read here.
    final var _uid: NSString?, _theDescription: NSString?, _name: NSString?, _patientID: NSString?
    final var _referringPhysician: NSString?, _performingPhysician: NSString?, _institutionName: NSString?
    final var _comments: NSString?, _interpretationStatusID: NSString?, _accessionNumber: NSString?
    final var _modality: NSString?, _specificCharacterSet: NSString?, _retrievePatient: NSString?
    // Without state in the node: it keeps no flag of a first WADO error, the
    // condition of the last DCMTK call, one pointer in the SDK's class, is
    // the adapter's, and the inventory of a retrieve is kept behind a lock,
    // where no plain field can stand for it. False and nil.
    final var firstWadoErrorDisplayed = false
    final var globalCondition: UnsafeMutableRawPointer?
    final var _retrieveInventory: AnyObject?
    // Declared only by the header of an older SDK, whose node downloaded the
    // images of a WADO retrieve itself: the count of the requests still
    // running, their lock and what each had received. The download is a
    // WADODownload's now, one object for each retrieve, which keeps the three
    // under the same names; the node has none of them. Zero and nil.
    final var WADOThreads: Int32 = 0
    final var WADODownloadLock: NSRecursiveLock?
    final var WADODownloadDictionary: NSMutableDictionary?

    // MARK: Children

    /// nil until a search ran: a series' images are searched for when it is nil.
    var childrenStorage: NSMutableArray?
    /// Guards childrenStorage, and keeps a level's own work on it in one piece.
    let childrenLock = NSRecursiveLock()
    /// The keys of the children (`duplicateKey`), under the same lock: a
    /// response is looked for among them all at once. Nil when the children
    /// changed otherwise than by `insert`, which then reads them again.
    private var childKeys: Set<[NSObject]>?

    // MARK: Operation state

    var showErrorMessageValue = true
    @objc var dontCatchExceptions = false
    @objc var isAutoRetrieve = false
    @objc var noSmartMode = false
    @objc var countOfSuboperations: UInt = 0
    @objc var countOfSuccessfulSuboperations: UInt = 0
    var lastQuerySucceededValue = false
    /// Why the last search was not sent, for the user: the value of a filter
    /// that cannot be asked for. Nil when it was sent.
    var lastQueryRefusal: String?
    var imageInventoryConfirmedValue = false
    var lastQueryNotImplementedValue = false
    var listingNotImplemented = false
    var listingFailedOtherwise = false
    /// The status the peer ended the last C-FIND with, when it was neither
    /// success nor pending; nil when it answered none, or the search failed
    /// before any answer.
    var lastQueryStatus: UInt16?
    /// The status of the first C-FIND of a hierarchical walk the peer refused.
    var listingRefusalStatus: UInt16?
    /// What the last verification of this node stopped on; nil when it was
    /// not asked for, or the node answered.
    var verificationEvidence: NodeVerificationEvidence?
    /// Set on the node a retrieve lists a study's instances with, for the time
    /// of that listing: a C-FIND the peer refuses or aborts is then logged and
    /// not told. The retrieve says what it makes of the listing once it has
    /// ended; told here, a node that answers the STUDY level alone had a notice
    /// of a failed query on every retrieve that arrived whole.
    var listsForRetrieve = false
    var seriesInstanceCountsStorage: NSMutableDictionary?
    var seriesNumbersStorage: NSMutableDictionary?
    var seriesDescriptionsStorage: NSMutableDictionary?
    var seriesDetailsStorage: NSMutableDictionary?
    /// Set by a retrieve of several studies, which tells their failures in one
    /// notice once all have ended, rather than one notice each.
    @objc var deferFailureNotice = false
    /// How the last retrieve ended: whether something is missing, and how many
    /// instances when that is known (-1 otherwise).
    @objc var lastRetrieveIncomplete = false
    @objc var lastRetrieveMissing: Int = -1
    /// Whether a C-MOVE or C-GET of the retrieve under way already had a
    /// notice of its failure. The retrieve is then not told incomplete as
    /// well: one notice for one failure, the one that says why.
    var retrieveFailureTold = false
    /// Set, for its time, by a retrieve nobody asked for by hand: what fails in
    /// it, in its listing too, is not told as it happens. The last failure is
    /// kept here for the one system notification that says how it ended.
    var quietFailure: QueryNodeShared<String?>?
    /// What the retrieve by C-GET under way knows of the Storage contexts of
    /// its node; nil outside one, where each C-GET is asked for itself.
    var getRetrieveRefusal: GetRetrieveRefusal?
    /// What the retrieve of several studies this node's retrieve is part of
    /// knows of the nodes that refused every form; nil outside one. Set by
    /// that retrieve for the time of the node's own.
    var getBatchRefusal: GetBatchRefusal?
    /// The credentials refused to the WADO-URI requests of the retrieve of
    /// several studies this node's retrieve is part of; nil outside one. Set
    /// by that retrieve for the time of the node's own.
    var refusedCredentials: WADORefusedCredentials?
    @objc var retrievePlan: RetrievePlan?
    /// The retrieve thread replaces the inventory while the main thread paints
    /// it and the refresh queue reconciles it: a reader takes its own reference
    /// under this lock, so an inventory replaced meanwhile lives until the
    /// reader is done.
    let retrieveInventoryStorage = QueryNodeShared<RetrieveInventory?>(nil)
    /// The folder of the local database the retrieve of this node under way
    /// began in (`retrieveDatabase`); nil without one, or when it goes elsewhere.
    let retrieveDatabaseFolder = QueryNodeShared<String?>(nil)
    /// Under a lock of its own: the main thread asks for it to paint a row, and
    /// the node's is held for as long as a search on the network takes.
    var retrieveInventoryRefreshQueued = false
    let retrieveInventoryRefreshLock = NSLock()
    var retrieveInventoryMissGeneration: UInt = 0
    var reportedDICOMwebError: NSError?
    var retrievePatient: String? { didSet { _retrievePatient = retrievePatient as NSString? } }

    // MARK: Making a node

    @objc(initWithDataset:callingAET:calledAET:hostname:port:transferSyntax:compression:extraParameters:)
    required init(dataset: IsiXDCMTKDataset?, callingAET: String?, calledAET: String?, hostname: String?, port: Int32,
                  transferSyntax: Int32, compression: Float, extraParameters: [AnyHashable: Any]?) {
        association = DICOMAssociationSettings(extraParameters: extraParameters)
        super.init(callingAET: callingAET, calledAET: calledAET, hostname: hostname, port: port, transferSyntax: transferSyntax,
                   compression: compression, extraParameters: extraParameters)
    }

    /// -initWithCallingAET:calledAET:hostname:port:transferSyntax:compression:extraParameters:,
    /// the superclass's initializer: a node of no dataset.
    override convenience init(callingAET: String?, calledAET: String?, hostname: String?, port: Int32, transferSyntax: Int32,
                              compression: Float, extraParameters: [AnyHashable: Any]?) {
        self.init(dataset: nil, callingAET: callingAET, calledAET: calledAET, hostname: hostname, port: port,
                  transferSyntax: transferSyntax, compression: compression, extraParameters: extraParameters)
    }

    @objc(queryNodeWithDataset:callingAET:calledAET:hostname:port:transferSyntax:compression:extraParameters:)
    class func queryNode(dataset: IsiXDCMTKDataset?, callingAET: String?, calledAET: String?, hostname: String?, port: Int32,
                         transferSyntax: Int32, compression: Float, extraParameters: [AnyHashable: Any]?) -> Self {
        self.init(dataset: dataset, callingAET: callingAET, calledAET: calledAET, hostname: hostname, port: port,
                  transferSyntax: transferSyntax, compression: compression, extraParameters: extraParameters)
    }

    /// A node of this node's peer, made from `identifier`.
    func sibling<Node: DCMTKQueryNode>(_ type: Node.Type, from identifier: DICOMQueryIdentifier) -> Node {
        let node = type.init(dataset: identifier.dataset(), callingAET: callingAETitle, calledAET: calledAETitle, hostname: _hostname,
                             port: _port, transferSyntax: transferSyntax, compression: compression,
                             extraParameters: extraParametersStorage as? [AnyHashable: Any])
        node.quietFailure = quietFailure
        return node
    }

    /// A node of this node's peer, made from a response.
    func child<Node: DCMTKQueryNode>(_ type: Node.Type, from response: IsiXDCMTKDataset) -> Node {
        type.init(dataset: response, callingAET: callingAETitle, calledAET: calledAETitle, hostname: _hostname,
                  port: _port, transferSyntax: transferSyntax, compression: compression,
                  extraParameters: extraParametersStorage as? [AnyHashable: Any])
    }

    // MARK: The association settings a node reports

    // -calledAET, -callingAET and -extraParameters are the superclass's.
    /// KVC: the Query window reads the node's peer by these keys.
    @objc var hostname: String! { _hostname }
    @objc var port: Int32 { _port }

    // MARK: Attributes

    private static var capitalized: Bool { PreferencesSource.process.preferences[DatabasePreferences.capitalizedString] }

    /// The value as shown: capitalized when the preference asks for it.
    static func displayed(_ value: String?) -> String? {
        capitalized ? value.map { ($0 as NSString).capitalized } : value
    }

    @objc func isDistant() -> Bool { true }
    @objc func comment() -> String! { "" }
    @objc func stateText() -> NSNumber! { nil }
    @objc func uid() -> String! { uidValue ?? "" }
    @objc func theDescription() -> String! { Self.displayed(descriptionValue) }
    @objc func name() -> String! { Self.displayed(nameValue) }
    @objc func accessionNumber() -> String! { accessionNumberValue }
    @objc func referringPhysician() -> String! { Self.displayed(referringPhysicianValue) }
    @objc func performingPhysician() -> String! { Self.displayed(performingPhysicianValue) }
    @objc func institutionName() -> String! { Self.displayed(institutionNameValue) }
    @objc func comments() -> String! { commentsValue }
    func interpretationStatusID() -> String! { interpretationStatusIDValue }
    @objc func patientID() -> String! { patientIDValue }
    @objc func date() -> DICOMCalendarDate! { dateValue }
    @objc func birthdate() -> DICOMCalendarDate! { birthdateValue }
    @objc func yearOld() -> String! { DicomStudy.yearOld(fromDateOfBirth: birthdateValue as Date?) }
    @objc func yearOldAcquisition() -> String! {
        DicomStudy.yearOldAcquisition(dateValue as Date?, fromDateOfBirth: birthdateValue as Date?)
    }
    @objc func intervalSinceBirth() -> NSNumber! {
        guard let birth = birthdateValue as Date? else { return NSNumber(value: 0.0) }
        if PreferencesSource.process.preferences[DatabasePreferences.yearOldDatabaseDisplay] == 0 {
            return NSNumber(value: Date().timeIntervalSince(birth))
        }
        guard let date = self.date() as Date? else { return NSNumber(value: 0.0) }
        return NSNumber(value: date.timeIntervalSince(birth))
    }
    @objc func time() -> DICOMCalendarDate! { timeValue }
    @objc func modality() -> String! { modalityValue }
    @objc func numberImages() -> NSNumber! { numberImagesValue }

    @objc func logEntry() -> NSManagedObject! { logEntryValue }
    @objc func setLogEntry(_ logEntry: NSManagedObject!) { logEntryValue = logEntry }

    @objc func setShowErrorMessage(_ show: Bool) { showErrorMessageValue = show }
    @objc func showErrorMessage() -> Bool { showErrorMessageValue }

    /// No patient name or accession number: this is what a node looks like in the log.
    override var description: String {
        "QueryNode: \(uidValue ?? "(null)") \(modalityValue ?? "(null)") \(calledAETitle ?? "(null)")"
    }

    // MARK: Children

    @objc func children() -> [Any]! {
        childrenLock.lock(); defer { childrenLock.unlock() }
        return childrenStorage.map { $0.mutableCopy() as? [Any] ?? [] }
    }

    @objc func setChildren(_ children: [Any]!) {
        childrenLock.lock(); defer { childrenLock.unlock() }
        childrenStorage = children.map { NSMutableArray(array: $0) }
        childKeys = nil
    }

    @objc func purgeChildren() {
        childrenLock.lock(); defer { childrenLock.unlock() }
        childrenStorage = nil
        childKeys = nil
    }

    func childrenCount() -> UInt {
        childrenLock.lock(); defer { childrenLock.unlock() }
        return UInt(childrenStorage?.count ?? 0)
    }

    /// Adds `objects` to the children, making the list if there is none yet.
    func appendChildren(_ objects: [Any]) {
        guard !objects.isEmpty else { return }
        childrenLock.lock(); defer { childrenLock.unlock() }
        if childrenStorage == nil { childrenStorage = NSMutableArray() }
        childrenStorage?.addObjects(from: objects)
        childKeys = nil
    }

    /// What tells this node, a response, from the others of its search: two
    /// with the same key are the same one sent twice. Nil when it lacks what
    /// would tell: it is never taken for another.
    var duplicateKey: [NSObject]? { nil }

    /// Adds a node made from a response to the children, unless they have it
    /// already and the preference leaves repeated entries out.
    func insert(_ node: DCMTKQueryNode) {
        childrenLock.lock(); defer { childrenLock.unlock() }
        guard let children = childrenStorage else { return }
        guard PreferencesSource.process.preferences[NetworkPreferences.qrRemoveDuplicateEntries] else {
            childKeys = nil
            children.add(node)
            return
        }
        if let key = node.duplicateKey {
            if childKeys == nil { childKeys = Set(children.compactMap { ($0 as? DCMTKQueryNode)?.duplicateKey }) }
            if childKeys?.insert(key).inserted == false { return }
        }
        children.add(node)
    }

    /// The most children a search lists, when it had more to give and the list
    /// was cut there; nil for a whole list.
    var cutAt: Int? { nil }

    /// Takes the children a listing has added so far, emptying them.
    func drainChildren() -> [Any] {
        childrenLock.lock(); defer { childrenLock.unlock() }
        guard let storage = childrenStorage else { return [] }
        let taken = storage.copy() as? [Any] ?? []
        storage.removeAllObjects()
        childKeys = nil
        return taken
    }

    /// A response of a search of this node, as a child of the level below.
    /// The root makes studies, a study series or images, a series images.
    func addChild(_ response: IsiXDCMTKDataset?) {}

    /// What a search of this node's children asks for.
    func queryPrototype() -> DICOMQueryIdentifier? { nil }

    /// What a retrieve of this node names.
    func moveIdentifier() -> DICOMQueryIdentifier? { nil }

    // MARK: Results of the last search and listing

    @objc var lastQuerySucceeded: Bool { lastQuerySucceededValue }
    @objc var imageInventoryConfirmed: Bool { imageInventoryConfirmedValue }
    @objc var lastQueryNotImplemented: Bool { lastQueryNotImplementedValue }
    @objc var imageListingNotImplemented: Bool {
        !imageInventoryConfirmedValue && listingNotImplemented && !listingFailedOtherwise
    }
    @objc var seriesInstanceCounts: [AnyHashable: Any] { seriesInstanceCountsStorage?.copy() as? [AnyHashable: Any] ?? [:] }
    @objc var seriesNumbers: [AnyHashable: Any] { seriesNumbersStorage?.copy() as? [AnyHashable: Any] ?? [:] }
    @objc var seriesDescriptions: [AnyHashable: Any] { seriesDescriptionsStorage?.copy() as? [AnyHashable: Any] ?? [:] }
    @objc var seriesDetails: [AnyHashable: Any] { seriesDetailsStorage?.copy() as? [AnyHashable: Any] ?? [:] }

    /// Sorts a failed search of a hierarchical walk: one the node said it does
    /// not implement, or any other failure, cancellation included. `status`
    /// is what a DIMSE peer refused the search with.
    func noteFailedListing(notImplemented: Bool, status: UInt16? = nil) {
        if notImplemented {
            listingNotImplemented = true
            if listingRefusalStatus == nil { listingRefusalStatus = status }
        } else {
            listingFailedOtherwise = true
        }
    }

    // MARK: Locking as @synchronized did

    /// Runs `body` holding the node's own lock, the one `@synchronized(node)`
    /// takes in Objective-C.
    @discardableResult
    func synchronized<T>(_ body: () throws -> T) rethrows -> T {
        objc_sync_enter(self)
        defer { objc_sync_exit(self) }
        return try body()
    }

    // MARK: Notices

    /// A network failure is said in the notices panel. A modal alert held the
    /// main run loop in its modal mode until it was dismissed, and with it
    /// everything the import hands to the main thread.
    ///
    /// The log is told the title and how long the text is. The text is what
    /// the person reads: it can end with what a node said of a request, name
    /// the studies that did not arrive whole, or give the path of a manifest.
    /// Whoever posts a notice logs what failed in its own terms.
    @objc(errorMessage:)
    class func errorMessage(_ message: [Any]) {
        let title = message.first.map { "\($0)" } ?? ""
        let text = message.count > 1 ? "\(message[1])" : ""
        NSLog("*** listener error: %@", LogText.notice(title: title, text: text))
        if !PreferencesSource.process.preferences[NetworkPreferences.hidesListenerErrors] {
            NetworkNotices.post(title: title, message: text)
        }
    }

    /// Posts a notice on the main thread through +errorMessage:, which the
    /// probes in tools/ replace to count the notices.
    static func postNotice(_ title: String, _ message: String) {
        let parts: NSArray = [title, message, NSLocalizedString("Continue", comment: "")]
        DCMTKQueryNode.performSelector(onMainThread: #selector(errorMessage(_:)), with: parts, waitUntilDone: false)
    }

    // MARK: Concurrent auto-retrieves of a node

    private static let semaphores = Mutex<[String: (semaphore: DispatchSemaphore, count: UInt)]>([:])

    /// The semaphore that limits the auto-retrieves of one node to
    /// MaxConcurrentPODRetrieves. If the limit fell, retire available slots
    /// now and the rest when a waiter next checks. Never block other nodes.
    @objc(semaphoreForServerHostAndPort:)
    class func semaphore(forServerHostAndPort key: String) -> DispatchSemaphore {
        let limit = UInt(max(1, PreferencesSource.process.preferences[NetworkPreferences.maxConcurrentPODRetrieves]))
        return semaphores.withLock { table in
            guard var entry = table[key] else {
                let semaphore = DispatchSemaphore(value: Int(limit))
                table[key] = (semaphore, limit)
                return semaphore
            }
            while entry.count > limit && entry.semaphore.wait(timeout: .now()) == .success {
                entry.count -= 1
            }
            while entry.count < limit {
                entry.semaphore.signal()
                entry.count += 1
            }
            table[key] = entry
            return entry.semaphore
        }
    }

    // MARK: Inventory notification

    /// Posted on the main thread when a node's retrieve inventory changed.
    static let retrieveInventoryDidRefreshNotification = "HorosRetrieveInventoryDidRefresh"
}

/// What an association of a query node is made with, from the node's entry in
/// Locations and the preferences.
struct DICOMAssociationSettings: Sendable {
    var acseTimeout: Int32
    var dimseTimeout: Int32
    var secureConnection = false
    var authenticate = false
    var certificateVerification: Int32 = 2
    var cipherSuites: [String] = []
    var dhParameterFile: String?
    var seedFile: String?

    /// TLS_SEED_FILE: the seed DCMTK's TLS layer reads, written again before each use.
    static var seedFilePath: String { (DICOMTLS.temporaryFolder() as NSString).appendingPathComponent("OsiriXTLSSeed") }

    init(extraParameters: [AnyHashable: Any]?) {
        let preferences = PreferencesSource.process.preferences
        if preferences[NetworkPreferences.dicomTimeout] <= 0 { preferences.set(20, for: NetworkPreferences.dicomTimeout) }
        acseTimeout = Int32(truncatingIfNeeded: preferences[NetworkPreferences.dicomTimeout])
        dimseTimeout = acseTimeout
        let parameters = extraParameters ?? [:]
        secureConnection = (parameters["TLSEnabled"] as AnyObject?)?.boolValue ?? false
        guard secureConnection else { return }
        authenticate = (parameters["TLSAuthenticated"] as AnyObject?)?.boolValue ?? false
        // An unrecognised value must not mean "do not check the peer".
        certificateVerification = Int32(TLSVerificationPolicy.normalise((parameters["TLSCertificateVerification"] as AnyObject?)?.intValue ?? 0))
        for suite in parameters["TLSCipherSuites"] as? [[String: Any]] ?? [] {
            if (suite["Supported"] as AnyObject?)?.boolValue == true, let cipher = suite["Cipher"] as? String { cipherSuites.append(cipher) }
        }
        if (parameters["TLSUseDHParameterFileURL"] as AnyObject?)?.boolValue == true {
            dhParameterFile = parameters["TLSDHParameterFileURL"] as? String
        }
        DICOMTLS.writePseudoRandomSeed(toPath: DICOMAssociationSettings.seedFilePath)
        seedFile = DICOMTLS.seedFilePath().map { String(cString: $0) }
    }

    /// Writes what DCMTK's TLS layer reads: the random seed, the trusted
    /// certificates of the Keychain and, to authenticate this end, its key and
    /// certificate, each under a name of this association; shared by the query
    /// nodes and the C-FINDs of plugins.
    func prepareSecureTransport(_ parameters: IsiXDCMTKAssociationParameters, host: String?, port: Int32, aeTitle: String?,
                                uniqueStringID: String) {
        parameters.secureConnection = true
        DICOMTLS.writePseudoRandomSeed(toPath: DICOMAssociationSettings.seedFilePath)
        parameters.seedFile = seedFile
        parameters.certificateVerification = certificateVerification
        parameters.cipherSuites = cipherSuites
        parameters.dhParameterFile = dhParameterFile
        if certificateVerification == 0 || certificateVerification == 1 {
            let directory = DICOMTLS.trustedCertificatesFolder(withStringID: uniqueStringID)
            KeychainExport.exportTrustedCertificates(toDirectory: directory)
            let certificates = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            parameters.trustedCertificateFiles = certificates.map { (directory as NSString).appendingPathComponent($0) }
        }
        if authenticate {
            parameters.privateKeyPassword = DICOMTLS.privateKeyPassword()
            // Exported from the Keychain to the disk for DCMTK.
            DICOMTLS.generateCertificateAndKey(forServerAddress: host, port: port, aeTitle: aeTitle, withStringID: uniqueStringID)
            parameters.privateKeyFile = DICOMTLS.keyPath(forServerAddress: host, port: port, aeTitle: aeTitle, withStringID: uniqueStringID)
            parameters.certificateFile = DICOMTLS.certificatePath(forServerAddress: host, port: port, aeTitle: aeTitle, withStringID: uniqueStringID)
        }
    }

    /// Removes what prepareSecureTransport wrote.
    static func removeSecureTransportFiles(host: String?, port: Int32, aeTitle: String?, uniqueStringID: String) {
        let files = FileManager.default
        try? files.removeItem(atPath: DICOMTLS.keyPath(forServerAddress: host, port: port, aeTitle: aeTitle, withStringID: uniqueStringID))
        try? files.removeItem(atPath: DICOMTLS.certificatePath(forServerAddress: host, port: port, aeTitle: aeTitle, withStringID: uniqueStringID))
        try? files.removeItem(atPath: DICOMTLS.trustedCertificatesFolder(withStringID: uniqueStringID))
    }
}

extension DICOMQueryIdentifier {
    /// The DCMTK dataset this identifier is sent as.
    func dataset() -> IsiXDCMTKDataset {
        let dataset = IsiXDCMTKDataset()
        for (tag, value) in elements {
            if value.isEmpty { try? dataset.insertEmptyElement(withTag: tag.rawValue) }
            else { try? dataset.putValue(Data(value), forTag: tag.rawValue) }
        }
        return dataset
    }
}

extension IsiXDCMTKDataset {
    /// The first value of `tag` read as UTF-8, as the code reading OFStrings did; nil when absent.
    func utf8Value(_ tag: DICOMTag) -> String? {
        stringValue(forTag: tag.rawValue).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Every value of `tag` read as UTF-8, separated by backslashes; nil when absent.
    func utf8Values(_ tag: DICOMTag) -> String? {
        stringArrayValue(forTag: tag.rawValue).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The value of `tag` as it is held, read as ISO Latin 1, as the levels
    /// read UIDs, dates and codes.
    func latin1Value(_ tag: DICOMTag) -> String? {
        rawValue(forTag: tag.rawValue).flatMap { String(data: $0, encoding: .isoLatin1) }
    }

    /// The value of `tag` read in the response's character sets, as
    /// +[DicomFile stringWithBytes:encodings:] reads a file's.
    func text(_ tag: DICOMTag, encodings: [UInt], replaceBadCharacters: Bool = true) -> String? {
        guard let value = rawValue(forTag: tag.rawValue) else { return nil }
        var bytes = [CChar](repeating: 0, count: value.count + 1)
        value.withUnsafeBytes { raw in
            for (index, byte) in raw.enumerated() { bytes[index] = CChar(bitPattern: byte) }
        }
        var table = encodings
        return bytes.withUnsafeMutableBufferPointer { text in
            table.withUnsafeMutableBufferPointer { list in
                DicomFile.string(withBytes: text.baseAddress, encodings: list.baseAddress,
                                 replaceBadCharacters: replaceBadCharacters).map { $0 as String }
            }
        }
    }

    func comparativePatientIdentity(encodings: [UInt], birthDate: Date?) -> ComparativePatientIdentity? {
        let sequence = DICOMTag(0x0010, 0x0024).rawValue
        func qualifier(_ element: UInt16) -> String? {
            stringValues(forTag: DICOMTag(0x0040, element).rawValue, inItemsOfSequence: sequence)
                .first.flatMap { String(data: $0, encoding: .isoLatin1) }
        }
        let universalIssuer: String?
        if let id = qualifier(0x0032), let type = qualifier(0x0033), !id.isEmpty, !type.isEmpty {
            universalIssuer = "\(type):\(id)"
        } else {
            universalIssuer = nil
        }
        return ComparativePatientIdentity(
            patientID: text(.patientID, encodings: encodings, replaceBadCharacters: false),
            issuer: text(.issuerOfPatientID, encodings: encodings, replaceBadCharacters: false),
            universalIssuer: universalIssuer, name: text(.patientName, encodings: encodings, replaceBadCharacters: false),
            birthDate: birthDate)
    }

    /// The ten encodings of a response's Specific Character Set: the first is
    /// ISO Latin 1 when it names none, and a list shorter than ten repeats its last.
    func characterSetEncodings() -> (characterSet: String?, encodings: [UInt]) {
        var encodings = [UInt](repeating: 0, count: 10)
        encodings[0] = String.Encoding.isoLatin1.rawValue
        guard let characterSet = latin1Value(.specificCharacterSet) else { return (nil, encodings) }
        let names = characterSet.components(separatedBy: "\\")
        if names.count >= 10 { NSLog("Encoding number >= 10 ???") }
        if names.count < 10 {
            for index in 0..<10 {
                encodings[index] = NSString.encoding(forDICOMCharacterSet: index < names.count ? names[index] : names.last)
            }
        }
        return (characterSet, encodings)
    }
}
