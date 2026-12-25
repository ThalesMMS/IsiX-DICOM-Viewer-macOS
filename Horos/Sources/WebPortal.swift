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
import IsiXHTTPServer
import IsiXKeychain
import IsiXPreferences
import IsiXStorage
import Security
import Synchronization

/// What a caught NSException (or another error) prints as with %@.
fileprivate func webPortalCaught(_ error: Error) -> NSObject {
    return ((error as NSError).userInfo[HorosObjCExceptionKey] as? NSObject) ?? (error as NSError)
}

extension PortalCertificateManager.Problem {
    var notice: String {
        switch self {
        case .unavailable:
            return NSLocalizedString("Check the Keychain label and permission to use the private key.", comment: "Portal HTTPS")
        case .invalid:
            return NSLocalizedString("Check the portal hostname, TLS server usage and certificate chain.", comment: "Portal HTTPS")
        case .clock:
            return NSLocalizedString("Check the clock and the certificate validity dates.", comment: "Portal HTTPS")
        case .renewal:
            return NSLocalizedString("Renew the portal certificate. It expires within 30 days or has expired.", comment: "Portal HTTPS")
        case .activation:
            return NSLocalizedString("Check the HTTPS port. The new certificate could not be activated.", comment: "Portal HTTPS")
        }
    }
}

/// The HTTP server of a portal: the SDK's HTTPServer, which listens through
/// SwiftNIO, in HTTP or HTTPS, and publishes the portal with Bonjour. It makes
/// WebPortalConnections and hands each new one to the run loop of the
/// portal's thread pool that has the fewest.
///
/// Implemented in Swift: the Objective-C name is that of the former class,
/// and its superclass is again the one the SDK gave it.
@objc(WebPortalServer)
public final class WebPortalServer: HTTPServer, @unchecked Sendable {
    /// `assign` in the former header: the portal owns the server and outlives
    /// it. Weak here, so a reference never dangles.
    @objc public internal(set) weak var portal: WebPortal!

    /// The run loops of its connection threads and how many connections each
    /// has, read and changed inside `withRunLoops`: the portal's arrays while
    /// this is its server, and still this server's once there is another.
    let runLoops = NSMutableArray(capacity: Int(THREAD_POOL_SIZE))
    let runLoopsLoad = NSMutableArray(capacity: Int(THREAD_POOL_SIZE))

    #if DEBUG
    /// Loopback acceptance uses a disposable database, issuer and file Keychain
    /// together. An invalid fixture must never fall through to the login Keychain.
    private final class Fixture: @unchecked Sendable {
        let keychain: SecKeychain
        let anchor: SecCertificate
        init?(folder: String) {
            typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<SecKeychain?>) -> OSStatus
            let open = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainOpen"), to: Open.self)
            var kc: SecKeychain?
            guard open(folder + "/portal.keychain-db", &kc) == errSecSuccess, let kc,
                  let data = FileManager.default.contents(atPath: folder + "/issuer.der"),
                  let root = SecCertificateCreateWithData(nil, data as CFData) else { return nil }
            keychain = kc
            anchor = root
        }
    }
    private static let fixture: Fixture? = {
        guard Bundle.main.bundleIdentifier?.hasSuffix(".local-development") == true,
              let directory = ProcessInfo.processInfo.environment["ISIX_PORTAL_TEST_DIRECTORY"] else { return nil }
        guard let fixture = Fixture(folder: directory) else { fatalError("Missing isolated portal credentials") }
        return fixture
    }()
    #endif

    static let secondFactor: PortalSecondFactor = {
        #if DEBUG
        if let fixture { return PortalSecondFactor(keychain: fixture.keychain) }
        #endif
        return PortalSecondFactor.shared
    }()

    private let certificateCheck = Mutex(false)
    private var lastProblem: PortalCertificateManager.Problem?
    func requestCertificateCheck() { certificateCheck.withLock { $0 = true } }

    private lazy var certificates: PortalCertificateManager = {
        #if DEBUG
        if let fixture = Self.fixture {
            return PortalCertificateManager(keychain: fixture.keychain, anchors: [fixture.anchor])
        }
        #endif
        return PortalCertificateManager(requestRenewal: {
            DistributedNotificationCenter.default().postNotificationName(Notification.Name("org.isix.WebPortal.renew"),
                                                                        object: nil, userInfo: nil, deliverImmediately: true)
        })
    }()

    /// The web server thread is the only writer of the listener. Periodic
    /// checks use wall time, including the time spent asleep.
    func refreshCertificate() -> Bool {
        if certificateCheck.withLock({ flag in defer { flag = false }; return flag }) { certificates.invalidate() }
        let preferences = PreferencesSource.process.preferences
        let label = preferences[WebPortalPreferences.managedCertificateLabel] ?? ""
        let address = preferences[WebPortalPreferences.address] ?? ""
        let host = URLComponents(string: address.contains("://") ? address : "https://" + address)?.host ?? ""
        let ready = certificates.refresh(label: label, host: host, manual: {
            #if DEBUG
            if Self.fixture != nil { return nil }
            #endif
            return KeychainIdentities.preferredIdentity(forName: KeychainIdentities.portalName)
                ?? WebServerIdentity.identityAndChain(createIfMissing: label.isEmpty)?.identity
        }) { identity, chain in
            let current = HTTPServerTLSIdentity(identity: identity, chain: chain)
            if let listener = self.listener {
                try listener.replaceIdentity(current)
            } else {
                self.tlsIdentity = current
            }
        }
        let problem = PortalCertificateManager.status.problem
        if let problem, lastProblem != problem {
            ApplicationNetworkNotices.process.notify(title: "IsiX · HTTPS", description: problem.notice, name: "PortalCertificate")
        }
        lastProblem = problem
        return ready
    }

    public override init() {
        super.init()
        setConnectionClass(WebPortalConnection.self)
    }

    /// Nobody reads the portal once it is switched off: a connection still
    /// open is closed at once, a download under way included.
    @discardableResult
    public override func stop() -> Bool {
        super.stop()
        dropConnections()
        return true
    }

    /// The run loop of a new connection, which the server is asked for as the
    /// delegate of the SDK's listening socket was: the one of the portal's
    /// thread pool with the fewest connections. Nil refuses the connection.
    @objc(onSocket:wantsRunLoopForNewSocket:)
    public func onSocket(_ sock: AsyncSocket?, wantsRunLoopForNewSocket newSocket: AsyncSocket?) -> RunLoop? {
        // The pool's threads start with the listener; a connection that comes
        // in the first instants waits for their run loops, up to two seconds.
        var waited = 0
        var full = false
        func choose() -> RunLoop? {
            var candidate: RunLoop?
            withRunLoops {
                let loads = self.runLoopsLoad as? [NSNumber] ?? []
                full = loads.reduce(0) { $0 + $1.intValue } >= HTTPServerLimits.portalConnectionLimit
                if !full { candidate = self.runLoopForNewConnection() }
            }
            return candidate
        }
        var candidate = choose()
        while !full && candidate == nil && waited < 200 {
            usleep(10_000)
            waited += 1
            candidate = choose()
        }
        return candidate
    }

    /// Runs `body` with the lock of the server's thread pool, which is on the
    /// array of its run loops.
    func withRunLoops(_ body: () -> Void) {
        HorosObjCException.synchronized(runLoops, body)
    }

    /// The run loop a new connection runs on: the one of the portal's thread
    /// pool with the fewest connections.
    public func runLoopForNewConnection() -> RunLoop? {
        var m: UInt32 = 0
        var mLoop: RunLoop? = nil
        var mLoad: UInt32 = 0

        withRunLoops {
            let count = min(Int(THREAD_POOL_SIZE), self.runLoops.count)
            guard count > 0 else { return }
            mLoop = self.runLoops.object(at: 0) as? RunLoop
            mLoad = (self.runLoopsLoad.object(at: 0) as? NSNumber)?.uint32Value ?? 0

            var i: UInt32 = 1
            while i < UInt32(count) {
                let iLoad = (self.runLoopsLoad.object(at: Int(i)) as? NSNumber)?.uint32Value ?? 0

                if iLoad < mLoad {
                    m = i
                    mLoop = self.runLoops.object(at: Int(i)) as? RunLoop
                    mLoad = iLoad
                }
                i += 1
            }

            self.runLoopsLoad.replaceObject(at: Int(m), with: NSNumber(value: mLoad &+ 1))
        }
        return mLoop
    }

    /// A connection closed: if it is one of this server's, the number of
    /// connections of its thread goes down. Called on that thread.
    public override func connectionDidDie(_ notification: Notification!) {
        if let connection = notification?.object as? HTTPConnection, holds(connection),
           let runLoop = connection.socket?.runLoop {
            withRunLoops {
                let runLoopIndex = self.runLoops.index(of: runLoop)

                if runLoopIndex != NSNotFound && runLoopIndex < self.runLoopsLoad.count {
                    let runLoopLoad = (self.runLoopsLoad.object(at: runLoopIndex) as? NSNumber)?.uint32Value ?? 0
                    self.runLoopsLoad.replaceObject(at: runLoopIndex, with: NSNumber(value: runLoopLoad &- 1))
                }
            }
        }
        super.connectionDidDie(notification)
    }
}

/// The web portal: its HTTP server and thread pool, its sessions, and the
/// files of its pages.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/WebPortal.h> are those of the former class. +initialize stays in
/// WebPortal+CAPI.m, and runs for WebPortal only, not for the subclass KVO
/// makes; the class methods are `dynamic`, so a call from Swift is a message
/// to the class, as from Objective-C, and runs +initialize first.
@objc(WebPortal)
public final class WebPortal: NSObject {
    /// The path of the portals' accounts and the two portals of the class:
    /// the portal's connection threads ask for the portals while the main
    /// thread makes or finalizes them. A portal is made holding the lock, so
    /// that two threads never make one each; making it reads nothing of these.
    private struct Instances {
        var databasePath: String?
        var defaultPortal: SharedPortal?
        var wadoOnlyPortal: SharedPortal?
    }
    private static let instances = Mutex(Instances())

    /// What the former +initialize did, called by it (WebPortal+CAPI.m).
    @objc(horosInitializeWebPortalClass)
    public dynamic class func horosInitializeWebPortalClass() {
        var databasePath = StorageLocations.webPortalAccountsPath(for: .running)
        // The accounts of the Web Portal live outside the DICOM database, so a build
        // pointed at an isolated database still read and wrote the accounts of the
        // installed application. An explicit path keeps a development or test run
        // from touching them; unset, the location is the one above.
        let configuredPath = (PreferencesSource.process.preferences[DatabasePreferences.webPortalDatabasePath] as NSString?)?.expandingTildeInPath
        if let configuredPath = configuredPath, (configuredPath as NSString).length != 0 {
            databasePath = configuredPath
            NSLog("---- Web Portal accounts: %@", configuredPath as NSString)
        }
        instances.withLock { $0.databasePath = databasePath }
        NSUserDefaultsController.shared.addObserver(classObserver(self), forValuesKey: OsirixWadoServiceEnabledDefaultsKey, options: .initial, context: nil)
    }

    /// The class object a class method runs on, which observes the defaults
    /// (the former `(id)self` of a class method).
    private class func classObserver(_ cls: AnyClass) -> NSObject {
        return unsafeBitCast(cls as AnyObject, to: NSObject.self)
    }

    /// The portal passed as the context of the class's observations.
    private static func observationContext(_ portal: WebPortal?) -> UnsafeMutableRawPointer? {
        return portal.map { Unmanaged.passUnretained($0).toOpaque() }
    }

    // called from AppController
    @objc(initializeWebPortalClass)
    public dynamic class func initializeWebPortalClass() {
        #if !OSIRIX_LIGHT
        let defaults = NSUserDefaultsController.shared
        let observer = classObserver(self)
        defaults.addObserver(observer, forValuesKey: OsirixWebPortalPortNumberDefaultsKey, options: .initial, context: observationContext(self.default()))
        defaults.addObserver(observer, forValuesKey: OsirixWebPortalAddressDefaultsKey, options: .initial, context: observationContext(self.default()))
        defaults.addObserver(observer, forValuesKey: OsirixWebPortalUsesSSLDefaultsKey, options: .initial, context: observationContext(self.default()))
        defaults.addObserver(observer, forValuesKey: OsirixWebPortalPrefersCustomWebPagesKey, options: .initial, context: observationContext(self.default()))
        defaults.addObserver(observer, forValuesKey: OsirixWebPortalRequiresAuthenticationDefaultsKey, options: .initial, context: observationContext(self.default()))
        defaults.addObserver(observer, forValuesKey: OsirixWebPortalUsersCanRestorePasswordDefaultsKey, options: .initial, context: observationContext(self.default()))
        defaults.addObserver(observer, forValuesKey: OsirixWebPortalUsesWeasisDefaultsKey, options: .initial, context: observationContext(self.default()))
        defaults.addObserver(observer, forValuesKey: OsirixWebPortalPrefersFlashDefaultsKey, options: .initial, context: observationContext(self.default()))
        defaults.addObserver(observer, forValuesKey: OsirixWadoServiceEnabledDefaultsKey, options: .initial, context: observationContext(self.default()))

        // last because this starts the listener
        defaults.addObserver(observer, forValuesKey: OsirixWebPortalEnabledDefaultsKey, options: .initial, context: observationContext(self.default()))

        defaults.addObserver(observer, forValuesKey: OsirixWebPortalNotificationsIntervalDefaultsKey, options: .initial, context: observationContext(self.default()))
        defaults.addObserver(observer, forValuesKey: OsirixWebPortalNotificationsEnabledDefaultsKey, options: .initial, context: observationContext(self.default()))

        let preferences = PreferencesSource.process.preferences
        if preferences[WebPortalPreferences.wadoOnlyServer] && ProtectedMode.isActive {
            ProtectedMode.skip("WADO server")
        } else if preferences[WebPortalPreferences.wadoOnlyServer] {
            let w: WebPortal! = self.wadoOnly()

            w?.usesSSL = false
            w?.portNumber = preferences[WebPortalPreferences.wadoOnlyServerPort]
            w?.address = preferences[WebPortalPreferences.wadoOnlyServerURL]
            w?.authenticationRequired = false
            w?.weasisEnabled = false
            w?.flashEnabled = false
            w?.wadoEnabled = true
            w?.notificationsEnabled = false
            w?.startAcceptingConnections()
        }
        #endif
    }

    @objc(observeValueForKeyPath:ofObject:change:context:)
    public dynamic override class func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard let context = context else {
            if keyPath == valuesKeyPath(OsirixWadoServiceEnabledDefaultsKey) {
                if !UserDefaults.wadoServiceEnabled() {
                    NSUserDefaultsController.shared.setBool(false, forKey: OsirixWebPortalUsesWeasisDefaultsKey)
                }
            }
            return
        }

        let webPortal = Unmanaged<WebPortal>.fromOpaque(context).takeUnretainedValue()

        if keyPath == valuesKeyPath(OsirixWebPortalEnabledDefaultsKey) {
            if UserDefaults.webPortalEnabled() && ProtectedMode.isActive {
                ProtectedMode.skip("Web Portal")
            } else if UserDefaults.webPortalEnabled() {
                webPortal.startAcceptingConnections()
            } else {
                webPortal.stopAcceptingConnections()
            }
        } else if keyPath == valuesKeyPath(OsirixWebPortalUsesSSLDefaultsKey) {
            webPortal.usesSSL = UserDefaults.webPortalUsesSSL()
        } else if keyPath == valuesKeyPath(OsirixWebPortalPortNumberDefaultsKey) {
            webPortal.portNumber = UserDefaults.webPortalPortNumber()
        } else if keyPath == valuesKeyPath(OsirixWebPortalAddressDefaultsKey) {
            webPortal.address = UserDefaults.webPortalAddress()
        } else if keyPath == valuesKeyPath(OsirixWebPortalPrefersCustomWebPagesKey) {
            let dirsToScanForFiles = NSMutableArray(capacity: 2)
            if UserDefaults.webPortalPrefersCustomWebPages() { dirsToScanForFiles.add(StorageLocations.customWebPagesPath(for: .running)) }
            dirsToScanForFiles.add(((Bundle.main.resourcePath ?? "") as NSString).appendingPathComponent("WebServicesHTML"))
            let dirs = dirsToScanForFiles as! [Any]
            webPortal.dirsToScanForFiles = dirs
        } else if keyPath == valuesKeyPath(OsirixWebPortalRequiresAuthenticationDefaultsKey) {
            webPortal.authenticationRequired = UserDefaults.webPortalRequiresAuthentication()
        } else if keyPath == valuesKeyPath(OsirixWebPortalUsersCanRestorePasswordDefaultsKey) {
            webPortal.passwordRestoreAllowed = UserDefaults.webPortalUsersCanRestorePassword()
        } else if keyPath == valuesKeyPath(OsirixWebPortalUsesWeasisDefaultsKey) {
            webPortal.weasisEnabled = UserDefaults.webPortalUsesWeasis()
        } else if keyPath == valuesKeyPath(OsirixWebPortalPrefersFlashDefaultsKey) {
            webPortal.flashEnabled = UserDefaults.webPortalPrefersFlash()
        } else if keyPath == valuesKeyPath(OsirixWadoServiceEnabledDefaultsKey) {
            webPortal.wadoEnabled = UserDefaults.wadoServiceEnabled()
        } else if keyPath == valuesKeyPath(OsirixWebPortalNotificationsIntervalDefaultsKey) {
            webPortal.notificationsInterval = UserDefaults.webPortalNotificationsInterval()
        } else if keyPath == valuesKeyPath(OsirixWebPortalNotificationsEnabledDefaultsKey) {
            webPortal.notificationsEnabled = UserDefaults.webPortalNotificationsEnabled()
        }
    }

    @objc(finalizeWebPortalClass)
    public dynamic class func finalizeWebPortalClass() {
        //	[NSUserDefaultsController.sharedUserDefaultsController removeObserver:self forValuesKey:OsirixWebPortalNotificationsIntervalDefaultsKey];
        // This used to release the portal once more than anything retained
        // it, and to make one first to do so. The static reference stays: the
        // observations of the defaults carry the portal, unretained, as their
        // context. What its deallocation would have ended ends here: its
        // timers, which call it back.
        instances.withLock { $0.defaultPortal }?.portal.invalidateTimers()
    }

    @objc(defaultWebPortal)
    public dynamic class func `default`() -> WebPortal! {
        if let made = instances.withLock({ $0.defaultPortal }) { return made.portal }
        // Asked for before the lock: opening the database may notify observers
        // that ask for the portals.
        let dicomDatabase = DicomDatabase.default()
        let portal = instances.withLock { instances -> SharedPortal? in
            guard let path = instances.databasePath else { return nil }

            if instances.defaultPortal == nil {
                instances.defaultPortal = SharedPortal(portal: self.init(databaseAtPath: path, dicomDatabase: dicomDatabase))
            }

            return instances.defaultPortal
        }
        if let portal {
            // The accounts of former versions, once each. Every one takes a
            // tenth of a second, which the launch does not wait for.
            ActivityThread.startUnlisted(name: "WebPortal account passwords") { _ in
                let accounts = portal.portal.database?.privateQueueIndependentDatabase() as? WebPortalDatabase
                if let context = accounts?.managedObjectContext { WebPortalUser.convertFormerPasswords(in: context) }
                withExtendedLifetime(accounts) {}
            }
        }
        return portal?.portal
    }

    /// A nib binding can make the default portal while the first-use choice
    /// still holds the database back. The portal is kept, so it is handed the
    /// database once that opens.
    @MainActor static func adoptOpenedDatabase() {
        let portals = instances.withLock { [$0.defaultPortal, $0.wadoOnlyPortal] }.compactMap { $0?.portal }
        for portal in portals where portal.dicomDatabase == nil {
            portal.dicomDatabase = DicomDatabase.default()
        }
    }

    @objc(wadoOnlyWebPortal)
    public dynamic class func wadoOnly() -> WebPortal! {
        if let made = instances.withLock({ $0.wadoOnlyPortal }) { return made.portal }
        let dicomDatabase = DicomDatabase.default()
        return instances.withLock { instances -> SharedPortal? in
            guard let path = instances.databasePath else { return nil }

            if instances.wadoOnlyPortal == nil {
                instances.wadoOnlyPortal = SharedPortal(portal: self.init(databaseAtPath: path, dicomDatabase: dicomDatabase))
            }

            return instances.wadoOnlyPortal
        }?.portal
    }

    /// The accounts, to be read and changed on this thread, and the database
    /// their portal shows, when there is a portal. None is made for this: the
    /// file is opened alone, or nothing is, when no account was ever made.
    class func accountsInUse() -> (accounts: WebPortalDatabase, served: DicomDatabase?)? {
        if let portal = instances.withLock({ $0.defaultPortal })?.portal, let database = portal.database {
            return (database.privateQueueIndependentDatabase() as? WebPortalDatabase).map { ($0, portal.dicomDatabase) }
        }
        guard let path = self.accountsPath(), FileManager.default.fileExists(atPath: path) else { return nil }
        return WebPortalDatabase(path: path).map { ($0, nil) }
    }

    /// The file of the accounts. A message to the class, which +initialize gives
    /// the path before the first one: a database that opens may ask for it first.
    @objc dynamic class func accountsPath() -> String? {
        instances.withLock { $0.databasePath }
    }

    /// Whether this is the portal that only answers WADO: nobody signs in to
    /// it, and it knows no session of the other one.
    var isWADOOnly: Bool { WebPortal.instances.withLock { $0.wadoOnlyPortal?.portal === self } }

    // MARK: Instance

    // The header of an older Horos and OsiriX plugin SDK declared the portal's
    // instance variables, which a plugin built with it binds by name when it
    // loads: each is a stored field of this class with the type the C
    // declaration has in memory, never private, constant or observed. The
    // properties below that are stored are those fields under the same names;
    // usesSSL, portNumber, notificationsEnabled and notificationsInterval are
    // the fields their setters write (_usesSSL and the like); address and
    // dirsToScanForFiles, which answer Swift values, have theirs under another
    // name. A direct write by a plugin calls no setter.
    @objc public private(set) var database: WebPortalDatabase!
    @objc public private(set) var dicomDatabase: DicomDatabase!
    @objc public private(set) var cache: NSMutableDictionary!
    /// The images drawn for WADO requests, shared by the connections.
    let wadoImages = WADOImageCache()

    /// The DICOM database to read on this thread: the portal's own on the main
    /// thread; the web connection's, inside its queue, while a connection
    /// answers a request on this thread; otherwise a new private-queue
    /// database, whose caller wraps its reads in -performBlockAndWait:.
    @objc public func threadDicomDatabase() -> DicomDatabase? {
        if Thread.isMainThread {
            return dicomDatabase
        }
        if let database = Thread.current.threadDictionary[WebPortalConnection.threadDicomDatabaseKey] as? DicomDatabase,
           (database.mainDatabase as AnyObject?) === dicomDatabase {
            return Self.isIndexReplaced(under: database) ? nil : database
        }
        return dicomDatabase?.privateQueueIndependentDatabase() as? DicomDatabase
    }

    /// Whether a rebuild replaced the index `database` has open. Nothing is read
    /// from it then: it opens the new file by its path, where the identifiers of
    /// the pages already sent name the studies of other patients.
    static func isIndexReplaced(under database: DicomDatabase) -> Bool {
        database.databaseWriterGate.isRetired(database.managedObjectContext?.persistentStoreCoordinator)
    }

    /// The portal database to read on this thread, as `threadDicomDatabase()`.
    @objc public func threadWebDatabase() -> WebPortalDatabase? {
        if Thread.isMainThread {
            return database
        }
        if let database = Thread.current.threadDictionary[WebPortalConnection.threadWebDatabaseKey] as? WebPortalDatabase,
           (database.mainDatabase as AnyObject?) === self.database {
            return database
        }
        return database?.privateQueueIndependentDatabase() as? WebPortalDatabase
    }
    @objc public private(set) var locks: NSMutableDictionary!
    @objc public private(set) var sessions: NSMutableArray!

    /// Atomic in the former header; a BOOL is read and written as one word.
    @objc public private(set) var isAcceptingConnections: Bool = false

    @objc public private(set) var runLoops: NSMutableArray!
    @objc public private(set) var runLoopsLoad: NSMutableArray!

    var _usesSSL: Bool = false
    @objc public dynamic var usesSSL: Bool {
        get { return _usesSSL }
        set {
            if newValue != _usesSSL {
                _usesSSL = newValue
                self.restartIfRunning()
            }
        }
    }

    var _portNumber: Int = 0
    @objc public dynamic var portNumber: Int {
        get { return _portNumber }
        set {
            if newValue != _portNumber {
                _portNumber = newValue
                self.restartIfRunning()
            }
        }
    }

    /// Atomic and retained in the former header; an object reference is read
    /// and written as one word.
    @objc public dynamic var address: String! {
        get { horos_address as String? }
        set { horos_address = newValue as NSString? }
    }
    var horos_address: NSString?

    /// Atomic and retained in the former header, as address.
    @objc public dynamic var dirsToScanForFiles: [Any]! {
        get { horos_dirsToScanForFiles as? [Any] }
        set { horos_dirsToScanForFiles = newValue as NSArray? }
    }
    var horos_dirsToScanForFiles: NSArray?

    // Atomic in the former header, as isAcceptingConnections.
    @objc public dynamic var authenticationRequired: Bool = false
    @objc public dynamic var passwordRestoreAllowed: Bool = false

    @objc public dynamic var wadoEnabled: Bool = false
    @objc public dynamic var weasisEnabled: Bool = false
    @objc public dynamic var flashEnabled: Bool = false

    var _notificationsEnabled: Bool = false
    @objc public dynamic var notificationsEnabled: Bool {
        get { return _notificationsEnabled }
        set { setNotificationsEnabledValue(newValue) }
    }

    var _notificationsInterval: Int = 0
    @objc public dynamic var notificationsInterval: Int {
        get { return _notificationsInterval }
        set { setNotificationsIntervalValue(newValue) }
    }

    /// Never nil unless a plugin made them so, which leaves the sessions
    /// unguarded, as a message to nil did.
    var sessionsArrayLock: NSLock?
    var sessionCreateLock: NSLock?
    var notificationsTimer: Timer? = nil
    var temporaryUsersTimer: Timer? = nil
    var preferredLocalizations: NSArray? = nil
    var httpThreads: NSMutableArray? = nil
    var server: WebPortalServer? = nil
    var serverThread: Thread? = nil
    /// seriesForUsersCache of that header: a cache of series by user, which
    /// the header that followed no longer declared and the portal does not
    /// keep. Nil.
    var seriesForUsersCache: NSMutableDictionary?
    /// Guards the starts and the stops: a server is being started and none of
    /// its connection threads has yet marked the portal as accepting.
    private let startLock = NSRecursiveLock()
    private var serverStarting = false
    /// The last run started, which may have ended.
    private var run: ServerRun?

    @objc(initWithDatabase:dicomDatabase:)
    public init(database db: WebPortalDatabase!, dicomDatabase dd: DicomDatabase!) {
        sessions = NSMutableArray(capacity: 64)
        sessionsArrayLock = NSLock()
        sessionCreateLock = NSLock()

        super.init()

        // Nothing observes the portal while it is being made: the properties
        // are set directly, as the former setters would have.
        self.database = db
        self.dicomDatabase = dd
        self.cache = NSMutableDictionary()
        self.locks = NSMutableDictionary()

        startTimers()

        preferredLocalizations = Bundle.main.preferredLocalizations as NSArray

        NotificationCenter.default.addObserver(self, selector: #selector(accountsDidSave(_:)), name: .NSManagedObjectContextDidSave, object: nil)
    }

    @objc(initWithDatabaseAtPath:dicomDatabase:)
    public convenience init(databaseAtPath sqlFilePath: String!, dicomDatabase dd: DicomDatabase!) {
        // The database at the path given; it used to be the default one
        // whatever the path. Both portals of the class pass the default path.
        self.init(database: WebPortalDatabase(path: sqlFilePath ?? WebPortal.instances.withLock { $0.databasePath }), dicomDatabase: dd)
    }

    @objc(threadForRunLoopRef:)
    public func thread(forRunLoopRef runloopref: CFRunLoop!) -> Thread! {
        var index = NSNotFound

        if let runLoops = runLoops {
            for rl in runLoops {
                if let rl = rl as? RunLoop, rl.getCFRunLoop() === runloopref {
                    index = runLoops.index(of: rl)
                    break
                }
            }
        }

        if index != NSNotFound {
            return httpThreads?.object(at: index) as? Thread
        }

        NSLog("******* threadForRunLoop runloop not found !")

        return nil
    }

    @objc(invalidate)
    public func invalidate() {
        self.stopAcceptingConnections()
    }

    deinit {
        self.invalidate()

        notificationsTimer?.invalidate()
        notificationsTimer = nil

        temporaryUsersTimer?.invalidate()
        temporaryUsersTimer = nil

        setNotificationsEnabledValue(false)
    }

    /// Stops the timers that call the portal back: its notifications and the
    /// deletion of its temporary users.
    private func invalidateTimers() {
        notificationsTimer?.invalidate()
        notificationsTimer = nil

        temporaryUsersTimer?.invalidate()
        temporaryUsersTimer = nil
    }

    /// Starts the timers a stop ended: the deletion of the temporary users and
    /// the notifications.
    private func startTimers() {
        if temporaryUsersTimer == nil {
            // -deleteTemporaryUsers: is in WebPortal+Email+Log.
            temporaryUsersTimer = Timer.scheduledTimer(timeInterval: 60, target: self, selector: #selector(WebPortal.deleteTemporaryUsers(_:)), userInfo: nil, repeats: true)
        }
        if notificationsTimer == nil {
            scheduleNotifications()
        }
    }

    /// One run of the server, from a start to the stop that ends it. Its
    /// threads work on it: the portal's `server`, `runLoops` and the like are
    /// those of the next run as soon as there is one.
    ///
    /// `@unchecked Sendable`: what changes is behind its lock; the threads are
    /// added inside the server's `withRunLoops`.
    final class ServerRun: @unchecked Sendable {
        let server: WebPortalServer
        let usesSSL: Bool
        let httpThreads = NSMutableArray(capacity: Int(THREAD_POOL_SIZE))
        /// The port of the run before this one: empty once that run has closed it.
        let previousPort: DispatchGroup?
        /// Holds one entry until this run closes its port.
        let port = DispatchGroup()

        private let lock = NSLock()
        private var isOver = false
        private var isPoolOver = false
        private var hasLeftPort = false
        private var serverLoop: CFRunLoop?

        init(server: WebPortalServer, usesSSL: Bool, after previousPort: DispatchGroup?) {
            self.server = server
            self.usesSSL = usesSSL
            self.previousPort = previousPort
            port.enter()
        }

        var isEnding: Bool { lock.withLock { isOver } }
        var isPoolEnding: Bool { lock.withLock { isPoolOver } }

        /// The current thread is the one that opens and closes the port.
        func adoptServerThread() {
            let loop = CFRunLoopGetCurrent()
            lock.withLock { serverLoop = loop }
        }

        /// Asks the run to end and does not wait: its server thread closes the
        /// port and the connections.
        func end() {
            let loop = lock.withLock { () -> CFRunLoop? in
                isOver = true
                return serverLoop
            }
            if let loop { HTTPServerWorker(runLoop: loop).finish() }
        }

        /// The port is closed, or will not be opened: the next run may open it.
        func leavePort() {
            let leaves = lock.withLock { () -> Bool in
                defer { hasLeftPort = true }
                return !hasLeftPort
            }
            if leaves { port.leave() }
        }

        /// Ends the connection threads. One that has yet to join the pool
        /// finds it over.
        func endPool() {
            server.withRunLoops {
                lock.withLock { isPoolOver = true }
                for case let loop as RunLoop in server.runLoops {
                    HTTPServerWorker(runLoop: loop.getCFRunLoop()).finish()
                }
            }
        }
    }

    /// Closes the server and opens another with the port and the protocol of
    /// the links as they are now. The new one waits for the port on its own thread.
    @objc(restartIfRunning)
    public func restartIfRunning() {
        startLock.lock()
        defer { startLock.unlock() }
        guard isAcceptingConnections || serverStarting else { return }
        stopAcceptingConnections()
        startAcceptingConnections()
    }

    /// This is the main thread for the socket connections, then, the
    /// connections are distributed in our thread pool.
    @objc(startServerThread)
    public func startServerThread() {
        if let run { serve(run) }
    }

    /// The server thread of `run`, for as long as the run lasts.
    private func serve(_ run: ServerRun) {
        autoreleasepool {
            Thread.current.name = "WebPortal server thread"
            run.adoptServerThread()
            // Keeps the run loop waiting, whatever else it has.
            RunLoop.current.add(Timer(fire: Date.distantFuture, interval: 0, repeats: false) { _ in }, forMode: .default)

            // The run before this one may still have the port.
            run.previousPort?.wait()

            if !run.isEnding {
                // Start threads
                // Each connection thread runs a run loop of its own, which serves
                // the connections handed to it: real threads.
                let portal = SharedPortal(portal: self)
                for _ in 0..<THREAD_POOL_SIZE {
                    ActivityThread.startUnlisted(name: "WebPortal connection thread") { _ in
                        portal.portal.connectionsThread(run)
                    }
                }
                openPort(of: run)

                let checkTimer = run.server.tlsIdentity == nil ? nil :
                    Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
                        _ = run.server.refreshCertificate()
                    }
                defer { checkTimer?.invalidate() }
                while !run.isEnding && !Thread.current.isCancelled {
                    autoreleasepool {
                        do {
                            try HorosObjCException.perform {
                                _ = RunLoop.current.run(mode: .default, before: Date.distantFuture)
                            }
                        } catch {
                            if let e = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException {
                                _N2LogExceptionImpl(e, true, "-[WebPortal startServerThread]")
                            }
                        }
                    }
                }
            }

            _ = run.server.stop()
            run.leavePort()

            // Each connection ends on its own thread, after the page it may be
            // making; the threads end after the last one.
            while run.server.numberOfHTTPConnections() > 0 {
                Thread.sleep(forTimeInterval: 0.1)
            }
            run.endPool()

            NSLog("[WebPortal startServerThread:] finishing")
        }
    }

    /// Opens the port of `run`, or says why it did not open.
    private func openPort(of run: ServerRun) {
        if run.usesSSL {
            // Wait for provisioning without ever binding in HTTP.
            while !run.server.refreshCertificate() {
                if run.isEnding || Thread.current.isCancelled { return }
                _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 5))
            }
        }
        // The system may take a moment to give up the port the run before
        // this one has just closed.
        let patience = Date(timeIntervalSinceNow: run.previousPort == nil ? 0 : 5)
        while !run.isEnding {
            do {
                try run.server.start()
                return
            } catch {
                var bindErrno = (error as? HTTPServerListener.BindFailure)?.errnoCode ?? 0
                if bindErrno == EADDRINUSE && Date() < patience {
                    Thread.sleep(forTimeInterval: 0.1)
                    continue
                }
                if bindErrno == 0 {
                    bindErrno = errno
                }
                NSLog("Exception: [WebPortal startAcceptingConnectionsThread:] %@", String(describing: error) as NSString)
                ApplicationNetworkNotices.process.listenBindFailed(service: ListenBindFailure.webPortalService,
                                                                    port: Int(run.server.port()), errno: bindErrno)
                return
            }
        }
    }

    @objc(startAcceptingConnections)
    public func startAcceptingConnections() {
        // The portal accepts connections once one of the connection threads
        // has started. A second start before that used to make a second
        // server, which took the arrays of the first and could not bind its
        // port: one start at a time, until a thread marks the portal.
        startLock.lock()
        defer { startLock.unlock() }
        guard !isAcceptingConnections && !serverStarting else { return }
        serverStarting = true

        do {
            try HorosObjCException.perform {
                let server = WebPortalServer()
                server.portal = self

                let usesSSL = self.usesSSL
                if usesSSL {
                    server.setType("_https._tcp.")
                } else {
                    server.setType("_http._tcp.")
                }

                server.setTXTRecord(["ServerType": "OsiriX"])
                #if DEBUG
                // The loopback-only validation listener has no network service.
                if Bundle.main.bundleIdentifier?.hasSuffix(".local-development") == true,
                   ProcessInfo.processInfo.environment["ISIX_PORTAL_TEST_DIRECTORY"] != nil {
                    server.setType(nil)
                }
                #endif
                server.setPort(UInt16(truncatingIfNeeded: self.portNumber))

                let run = ServerRun(server: server, usesSSL: usesSSL, after: self.run?.port)
                self.server = server
                self.runLoops = server.runLoops
                self.runLoopsLoad = server.runLoopsLoad
                self.httpThreads = run.httpThreads
                self.run = run

                // The server's run loop serves its listener: a thread of its own.
                let portal = SharedPortal(portal: self)
                self.serverThread = ActivityThread.startUnlisted(name: "WebPortal server thread") { _ in
                    portal.portal.serve(run)
                }
                self.startTimers()
            }
        } catch {
            NSLog("Exception: [WebPortal startAcceptingConnections] %@", webPortalCaught(error))
            // No thread will mark the portal: a later start may try again.
            serverStarting = false
        }
    }

    /// One thread of the pool of a run of the server, `obj`; of the last one
    /// started when it is anything else.
    @objc(connectionsThread:)
    public func connectionsThread(_ obj: Any?) {
        guard let run = (obj as? ServerRun) ?? self.run else { return }
        autoreleasepool {
            Thread.current.name = "WebPortal connection thread"

            do {
                try HorosObjCException.perform {
                    run.server.withRunLoops {
                        run.server.runLoops.add(RunLoop.current)
                        run.server.runLoopsLoad.add(NSNumber(value: UInt32(0)))
                        run.httpThreads.add(Thread.current)
                    }

                    self.startLock.lock()
                    // Not once a stop, or another start, came first.
                    if self.run === run && self.serverStarting {
                        self.isAcceptingConnections = true
                        self.serverStarting = false
                    }
                    self.startLock.unlock()
                    // A timer that never fires keeps the run loop running. It
                    // used to target -ignore:, which nobody implements; it has
                    // nothing to call now.
                    RunLoop.current.add(Timer(fire: Date.distantFuture, interval: 0, repeats: false) { _ in }, forMode: .default)
                    while !run.isPoolEnding && !Thread.current.isCancelled {
                        autoreleasepool {
                            _ = RunLoop.current.run(mode: .default, before: Date.distantFuture)
                        }
                    }
                    NSLog("[WebPortal connectionsThread:] finishing")
                }
            } catch {
                NSLog("Warning: [WebPortal connetionsThread] %@", webPortalCaught(error))
            }
        }
    }

    /// Closes the port, withdraws the Bonjour service and closes the
    /// connections, on the server's thread: the caller does not wait.
    @objc(stopAcceptingConnections)
    public func stopAcceptingConnections() {
        startLock.lock()
        defer { startLock.unlock() }
        guard isAcceptingConnections || serverStarting else { return }
        isAcceptingConnections = false
        serverStarting = false
        invalidateTimers()
        run?.end()
    }

    @objc(dataForPath:)
    public func data(forPath file: String!) -> Data! {
        let dirsToScanForFile = (self.dirsToScanForFiles as NSArray?)?.mutableCopy() as? NSMutableArray

        let DefaultLanguage = "English"
        var isDirectory: ObjCBool = false

        if let dirsToScanForFile = dirsToScanForFile {
            var i = 0
            while i < dirsToScanForFile.count {
                let path = (dirsToScanForFile.object(at: i) as! NSString).resolvingSymlinksAndAliases() as NSString?

                // path not on disk, ignore
                guard let path = path, FileManager.default.fileExists(atPath: path as String, isDirectory: &isDirectory), isDirectory.boolValue else {
                    dirsToScanForFile.removeObject(at: i)
                    continue
                }

                // path exists, look for a localized subdir first, otherwise in the dir itself

                for lang in preferredLocalizations?.adding(DefaultLanguage) ?? [] {
                    let langPath = path.appendingPathComponent(lang as! String) as NSString
                    let resolvedLanguagePath = langPath.resolvingSymlinksInPath as NSString
                    let rootPrefix = path.hasSuffix("/") ? path as String : path.appending("/")
                    if resolvedLanguagePath.hasPrefix(rootPrefix) && FileManager.default.fileExists(atPath: langPath as String, isDirectory: &isDirectory) && isDirectory.boolValue {
                        dirsToScanForFile.insert(langPath, at: i)
                        i += 1
                        break
                    }
                }
                i += 1
            }

            for dirToScanForFile in dirsToScanForFile {
                guard let path = HorosWebFilePath(dirToScanForFile as? String, file) else { continue }
                var data: Data? = nil
                do {
                    try HorosObjCException.perform {
                        data = NSData(contentsOfFile: path) as Data?
                    }
                } catch {
                    // do nothing, just try next
                }
                if let data = data { return data }
            }
        }

        //	NSLog( @"****** File not found: %@", file);

        return nil
    }

    @objc(stringForPath:)
    public func string(forPath file: String!) -> String! {
        // Once, with the includes in place: a form may begin in one file and
        // have its fields in another.
        return template(forPath: file).map(PortalFormFields.completing)
    }

    private func template(forPath file: String!) -> String? {
        guard let data = self.data(forPath: file) else {
            NSLog("Warning: [WebPortal stringForPath] is returning NULL for %@", file.map { $0 as NSString } ?? "(null)")
            return nil
        }

        guard let html = NSMutableString(data: data, encoding: String.Encoding.utf8.rawValue) else {
            return nil
        }

        var range: NSRange
        while true {
            range = html.range(of: "%INCLUDE:")
            if range.length == 0 { break }
            let rangeEnd = html.range(of: "%", options: .literal, range: NSRange(location: range.location + range.length, length: html.length - (range.location + range.length)))
            let replaceFilename = html.substring(with: NSRange(location: range.location + range.length, length: rangeEnd.location - (range.location + range.length)))
            let replaceFilepath = (file as NSString?)?.stringByComposingPath(with: replaceFilename as NSString)
            html.replaceCharacters(in: NSRange(location: range.location, length: rangeEnd.location + rangeEnd.length - range.location), with: self.template(forPath: replaceFilepath.map { $0 as String }) ?? "")
        }

        return html as String
    }

    /// This is the public URL (see OSIWebPreferences) - it can be different of
    /// the real address.
    @objc(URL)
    public func url() -> String! {
        var add = self.address as NSString?
        var `protocol`: String? = nil

        //The user can "force" to have a different public address, compared to the 'real' address (usefull for port forwarding)
        //Search if the protocol and port are specified

        if add?.hasPrefix("http://") ?? false {
            `protocol` = "http://"
            add = add?.substring(from: ("http://" as NSString).length) as NSString?
        }

        if add?.hasPrefix("https://") ?? false {
            `protocol` = "https://"
            add = add?.substring(from: ("https://" as NSString).length) as NSString?
        }

        if `protocol` == nil {
            if self.usesSSL {
                `protocol` = "https://"
            } else {
                `protocol` = "http://"
            }
        }

        if !(add?.n2Contains(":") ?? false) {
            var isDefaultPort = false
            if `protocol` == "http://" && self.portNumber == 80 { isDefaultPort = true }
            if `protocol` == "https://" && self.portNumber == 443 { isDefaultPort = true }

            if !isDefaultPort {
                add = add?.appendingFormat(":%d", Int32(truncatingIfNeeded: self.portNumber))
            }
        } else {
            if `protocol` == "http://" && (add?.hasSuffix(":80") ?? false) {
                add = add?.substring(with: NSRange(location: 0, length: add!.length - 3)) as NSString?
            }

            if `protocol` == "https://" && (add?.hasSuffix(":443") ?? false) {
                add = add?.substring(with: NSRange(location: 0, length: add!.length - 4)) as NSString?
            }
        }

        return String(format: "%@%@", `protocol`! as NSString, add ?? "(null)")
    }

    // MARK: Sessions

    let passwordResetLinks = PortalResetLinks()
    // The SDK still exposes the array. Cookie lookup uses this index under
    // the same lock, without scanning the whole array for every request.
    private var sessionsByID: [String: WebPortalSession] = [:]
    private var nextSessionSweep = Date.distantPast

    private func expired(_ session: WebPortalSession, at now: Date, timeout: TimeInterval) -> Bool {
        guard let last = session.object(forKey: SessionLastActivityDateKey) as? Date else { return false }
        let elapsed = now.timeIntervalSince(last)
        return elapsed < 0 || elapsed > timeout
    }

    /// Caller holds sessionsArrayLock. Remove idle anonymous sessions too.
    private func sweepSessions(at now: Date, timeout: TimeInterval) {
        guard !(now < nextSessionSweep) || nextSessionSweep.timeIntervalSince(now) > 60 else { return }
        nextSessionSweep = now.addingTimeInterval(60)
        let stale = NSMutableIndexSet()
        for (index, value) in sessions.enumerated() {
            guard let session = value as? WebPortalSession, expired(session, at: now, timeout: timeout) else { continue }
            if let sid = session.sid { sessionsByID[sid] = nil }
            stale.add(index)
        }
        sessions.removeObjects(at: stale as IndexSet)
    }

    private var sessionTimeout: TimeInterval {
        Double(PreferencesSource.process.preferences[NetworkPreferences.webServerTimeOut])
    }

    func retireSession(_ session: WebPortalSession?) {
        guard let session else { return }
        sessionsArrayLock?.lock()
        defer { sessionsArrayLock?.unlock() }
        if let sid = session.sid { sessionsByID[sid] = nil }
        sessions.removeObject(identicalTo: session)
    }

    /// The session a WADO request belongs to, by the token of its address. To
    /// ask for images is to use the session, as a click in a page is.
    func session(forWADOToken token: String?) -> WebPortalSession? {
        guard let token, !token.isEmpty else { return nil }
        let timeout = sessionTimeout
        sessionsArrayLock?.lock()
        defer { sessionsArrayLock?.unlock() }
        let now = Date()
        sweepSessions(at: now, timeout: timeout)
        let session = sessionsByID.values.first {
            !expired($0, at: now, timeout: timeout) && ($0.wadoToken == token || $0.containsToken(token))
        }
        session?.setObject(now, forKey: SessionLastActivityDateKey)
        return session
    }

    /// Recovery also retires browser cookies and link tokens issued before
    /// enrollment. They must stay unusable if policy later returns to a
    /// password-only login, where there is no second factor to validate.
    func revokeSessions(forAccount account: URL) {
        sessionsArrayLock?.lock()
        defer { sessionsArrayLock?.unlock() }
        for index in (0..<sessions.count).reversed() {
            guard let session = sessions[index] as? WebPortalSession,
                  let id = session.object(forKey: SessionUserIDKey) as? NSManagedObjectID,
                  id.uriRepresentation() == account else { continue }
            if let sid = session.sid { sessionsByID[sid] = nil }
            sessions.removeObject(at: index)
        }
    }

    /// A context was saved, on any thread. An account whose deletion it saved
    /// (the administration page, the end of a temporary account, the
    /// Web Server settings) loses its sessions and their link tokens.
    @objc func accountsDidSave(_ notification: Notification) {
        guard let deleted = notification.userInfo?[NSDeletedObjectsKey] as? Set<NSManagedObject> else { return }
        for case let account as WebPortalUser in deleted {
            revokeSessions(forAccount: account.objectID.uriRepresentation())
        }
    }

    @objc(sessionForId:)
    public func session(forId sid: String!) -> WebPortalSession! {
        guard let sid else { return nil }
        let timeout = sessionTimeout
        sessionsArrayLock?.lock()
        defer { sessionsArrayLock?.unlock() }
        // A simultaneous reader may have advanced the last activity while
        // we waited. Take all registry timestamps under the same lock.
        let now = Date()
        sweepSessions(at: now, timeout: timeout)
        guard let session = sessionsByID[sid] else { return nil }
        if expired(session, at: now, timeout: timeout) {
            sessionsByID[sid] = nil
            sessions.removeObject(identicalTo: session)
            return nil
        }
        session.setObject(now, forKey: SessionLastActivityDateKey)
        return session
    }

    @objc(sessionForUsername:token:)
    public func session(forUsername username: String!, token: String!) -> WebPortalSession! {
        return self.session(forUsername: username, token: token, doConsume: true) as? WebPortalSession
    }

    @objc(sessionForUsername:token:doConsume:)
    public func session(forUsername username: String!, token: String!, doConsume: Bool) -> Any! {
        let timeout = sessionTimeout
        sessionsArrayLock?.lock()
        defer { sessionsArrayLock?.unlock() }
        let now = Date()
        sweepSessions(at: now, timeout: timeout)
        var session: WebPortalSession? = nil

        for isession in sessions {
            guard let isession = isession as? WebPortalSession, !expired(isession, at: now, timeout: timeout) else { continue }
            let sameName = username.map { ((isession.object(forKey: SessionUsernameKey) as? NSString)?.isEqual(to: $0)) ?? false } ?? false
            if doConsume {
                if sameName && isession.consumeToken(token) {
                    session = isession
                    break
                }
            } else {
                if sameName && isession.containsToken(token) {
                    session = isession
                    break
                }
            }
        }
        session?.setObject(now, forKey: SessionLastActivityDateKey)
        return session
    }

    @objc(addSession:)
    public func addSession(_ sid: String!) -> WebPortalSession! {
        let session: WebPortalSession = WebPortalSession(id: sid)
        let timeout = sessionTimeout
        sessionsArrayLock?.lock()
        defer { sessionsArrayLock?.unlock() }
        let now = Date()
        session.setObject(now, forKey: SessionLastActivityDateKey)
        sweepSessions(at: now, timeout: timeout)
        if let sid {
            if let existing = sessionsByID[sid] { return existing }
            sessionsByID[sid] = session
        }
        sessions.add(session)
        return session
    }

    /// -newSession. Swift returns it retained (+1), as the "new" family says;
    /// the former implementation returned it autoreleased.
    @objc(newSession)
    public func newSession() -> WebPortalSession! {
        sessionCreateLock?.lock()

        // The sid is the session: whoever presents it is the person who logged in. It
        // used to be the MD5 of random(), whose generator this application seeds once
        // from time(NULL) - at most 31 bits, and replayable in order by anyone who
        // knows the second the application started.
        var sid: String
        repeat {
            sid = WebPortalIdentifier.unguessable()
        } while self.session(forId: sid) != nil

        let session = self.addSession(sid)

        sessionCreateLock?.unlock()

        return session
    }

    // MARK: Notifications

    private func setNotificationsEnabledValue(_ flag: Bool) {
        if self.notificationsEnabled != flag {
            _notificationsEnabled = flag
            scheduleNotifications()
        }
    }

    private func setNotificationsIntervalValue(_ value: Int) {
        if self.notificationsInterval != value {
            _notificationsInterval = value
            scheduleNotifications()
        }
    }

    /// The timer of the notifications as their switch and interval are now:
    /// none when they are off.
    private func scheduleNotifications() {
        notificationsTimer?.invalidate()
        notificationsTimer = nil
        if notificationsEnabled && notificationsInterval > 0 {
            notificationsTimer = Timer.scheduledTimer(timeInterval: TimeInterval(self.notificationsInterval * 60), target: self, selector: #selector(notificationsTimerCallback(_:)), userInfo: nil, repeats: true)
        }
    }

    @objc(notificationsTimerCallback:)
    public func notificationsTimerCallback(_ timer: Timer?) {
        if self.isAcceptingConnections {
            // -emailNotifications is in WebPortal+Email+Log.
            self.emailNotifications()
        }
    }
}

/// A portal shared by threads: the two of the class, which any thread asks
/// for, and the one the server thread and its connection threads serve.
///
/// `@unchecked Sendable`: WebPortal is not Sendable. Its threads share it as
/// they always have: what they change of it, the run loops and their loads,
/// they change under the portal's own locks.
private struct SharedPortal: @unchecked Sendable {
    let portal: WebPortal
}
