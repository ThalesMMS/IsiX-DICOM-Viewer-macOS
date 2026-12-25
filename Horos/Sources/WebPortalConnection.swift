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

import CFNetwork
import CoreData
import Foundation
import IsiXPreferences
import IsiXKeychain
import OSLog
import Synchronization
import IsiXHTTPServer
import IsiXDICOMFile
import IsiXDatabase
import IsiXDICOMNetwork


/// The plugins that answer -httpResponseForPath:forConnection:, gathered by
/// the first request that needs them, for the life of the application.
/// Requests run on several connection threads, so the list is gathered and
/// read under the Mutex, and published only once full.
private let pluginWithHTTPResponses = Mutex<NSArray?>(nil)

private let SessionDicomCStorePortKey = "DicomCStorePort" // NSNumber (int)

/// DLog of N2Debug.h: NSLog in a DEBUG build, otherwise only while N2Debug is
/// active.
private func webPortalConnectionDLog(_ format: StaticString, _ arguments: CVarArg...) {
    #if DEBUG
    unifiedLogv(format, arguments)
    #else
    if N2Debug.isActive() { unifiedLogv(format, arguments) }
    #endif
}

/// The NSException an HorosObjCException error carries.
private func caughtException(_ error: Error) -> NSException? {
    return (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException
}

/// Why a page of the portal failed: an exception that Core Data, KVC or
/// Foundation raised under a guard, or an argument the page's own code refuses
/// where the Foundation method it replaced raised. The connection answers 500.
/// It is thrown and caught on the connection's own thread, and an exception is
/// not changed once raised, hence the unchecked conformance.
enum WebPortalPageError: Error, @unchecked Sendable, CustomStringConvertible {
    case raised(NSException)
    case invalidArgument(String)

    /// The exception the page raised before its failures were thrown: what the
    /// log shows, and what an Objective-C caller of the page receives.
    var exception: NSException {
        switch self {
        case .raised(let exception): return exception
        case .invalidArgument(let reason): return NSException(name: .invalidArgumentException, reason: reason, userInfo: nil)
        }
    }

    var description: String { exception.description }

    static func exception(for error: Error) -> NSException {
        return (error as? WebPortalPageError)?.exception
            ?? NSException(name: .genericException, reason: (error as NSError).localizedDescription, userInfo: nil)
    }
}

// MARK: - Objective-C messaging

// The former code sent messages to whatever the request's parameters held: a
// value is a string, an NSNull (a name without "=") or an array (a name given
// twice). These helpers answer as those messages did, including the exception
// an object that does not implement the message raised.

/// -length of a parameter value.
private func messageLength(_ object: Any?) -> Int {
    guard let object = object else { return 0 }
    if let string = object as? NSString { return string.length }
    if let data = object as? NSData { return data.length }
    (object as AnyObject as? NSObject)?.doesNotRecognizeSelector(#selector(getter: NSString.length))
    return 0
}

/// One query/form name or value; delimiters and literal '+' are encoded.
private func messagePercentEscaped(_ object: Any) -> String {
    if let string = object as? NSString {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? "(null)"
    }
    (object as AnyObject as? NSObject)?.doesNotRecognizeSelector(#selector(NSString.addingPercentEncoding(withAllowedCharacters:)))
    return "(null)"
}

/// -setObject:forKey:, which raised NSInvalidArgumentException on a nil object.
private func setObject(_ object: Any?, forKey key: Any, in dictionary: NSMutableDictionary) {
    guard let object else { raiseInvalidArgument("*** -[__NSDictionaryM setObject:forKey:]: object cannot be nil (key: \(key))") }
    guard let key = key as AnyObject as? NSCopying else { raiseInvalidArgument("*** -[__NSDictionaryM setObject:forKey:]: key cannot be nil") }
    dictionary.setObject(object, forKey: key)
}

/// -addObject:, which raised NSInvalidArgumentException on a nil object.
private func addObject(_ object: Any?, to array: NSMutableArray) {
    guard let object else { raiseInvalidArgument("*** -[__NSArrayM insertObject:atIndex:]: object cannot be nil") }
    array.add(object)
}

/// The exception a Foundation method raises for an argument it refuses, such
/// as nil, which the request's caller catches: the web portal's connections
/// keep the Objective-C semantics their code was written for.
func raiseInvalidArgument(_ reason: String, name: NSExceptionName = .invalidArgumentException) -> Never {
    NSException(name: name, reason: reason, userInfo: nil).raise()
    fatalError(reason)
}

/// A connection of the web portal: it reads the request, finds the session and
/// the user, routes the path to the page, the JSON, WADO or file that answers
/// it, and receives uploads.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/WebPortalConnection.h> are those of the former class, and its
/// superclass is again the SDK's HTTPConnection. The pages themselves are in
/// the (Data) extension. The HTTP exchange itself (reading the request, its
/// body in pieces, ranges, keep-alive) is the HTTPConnectionEngine the server
/// gives a connection, over SwiftNIO; it asks the connection, by the selectors
/// of HTTPConnection that this class overrides, for each step of a request, on
/// the connection's worker thread.
///
/// The properties were atomic and are not: they are written and read on the
/// connection's own thread; the threads the connection starts only use
/// -portal.
@objc(WebPortalConnection)
public final class WebPortalConnection: HTTPConnection {
    private let sendLock = NSLock()
    let templateLock = NSRecursiveLock()
    private var sessionValue: WebPortalSession?

    // POST / PUT support
    private var multipartData: NSMutableArray?
    private var postBoundary: NSData?
    private var POSTfilename: String?
    private var uploadFile: PortalUploadFile?
    /// The status that answers a body of which the rest is not read.
    private var bodyRefusal: Int?
    private var receivedPiece = false

    private var independentDicomDatabaseValue: DicomDatabase?
    private var independentDicomDatabaseThread: Thread?
    private var independentWebDatabaseValue: WebPortalDatabase?
    private var federatedDatabases: [String: DicomDatabase] = [:]

    // The databases of the request this thread is answering.
    static let threadDicomDatabaseKey = "WebPortalConnectionDicomDatabase"
    static let threadWebDatabaseKey = "WebPortalConnectionWebPortalDatabase"
    static let threadFederatedDatabasesKey = "WebPortalConnectionFederatedDatabases"

    /// The other local databases the federated search includes, one
    /// private-queue database each for this connection, keyed by path.
    private func connectionFederatedDatabases() -> [String: DicomDatabase] {
        var databases: [String: DicomDatabase] = [:]
        for path in FederatedStudySearch(source: .process).includedPaths() where !FederatedSearch.pathsEqual(path, portal?.dicomDatabase?.baseDirPath) {
            if let held = federatedDatabases[path], WebPortal.isIndexReplaced(under: held) { federatedDatabases[path] = nil }
            if federatedDatabases[path] == nil, !DatabaseHold.isInUseElsewhere(path),
               let database = DicomDatabase(atPath: path)?.privateQueueIndependentDatabase() as? DicomDatabase {
                federatedDatabases[path] = database
            }
            databases[path] = federatedDatabases[path]
        }
        return databases
    }

    @objc public private(set) var response: WebPortalResponse!
    @objc public var user: WebPortalUser!
    // GET and POST params. NSDictionary, as FormatParams: and ExtractParams:
    // take and answer: a Swift dictionary would enumerate in another order,
    // and the parameters the pages write back into links with it.
    @objc public var parameters: NSDictionary!
    @objc public var GETParams: String!
    @objc public var requestedPath: String! {
        get { horos_requestedPath as String? }
        set { horos_requestedPath = newValue as NSString? }
    }
    /// requestedPath of the header of an older Horos and OsiriX plugin SDK,
    /// which a plugin built with it binds by name when it loads: the path of
    /// the request, a stored field with the type the C declaration has in
    /// memory. Its name here is another because the property of that name
    /// answers a Swift string.
    var horos_requestedPath: NSString?

    /// A connection of `myServer`, a WebPortalServer, on the socket the server
    /// made for it. It starts with no upload under way.
    public override init!(asyncSocket newSocket: AsyncSocket!, for myServer: HTTPServer!) {
        super.init(asyncSocket: newSocket, for: myServer)
        resetPOST()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        sendLock.lock()
        sendLock.unlock()

        user = nil

        multipartData = nil
        postBoundary = nil
        POSTfilename = nil

        response = nil
        GETParams = nil
        parameters = nil
        sessionValue = nil

        requestedPath = nil

        if let database = independentDicomDatabaseValue {
            var changed = false
            database.performBlockAndWait { changed = database.managedObjectContext.hasChanges }
            if changed {
                database.save()
            }
        }
    }

    @objc public var session: WebPortalSession! {
        get {
            if sessionValue == nil {
                self.session = portal?.newSession()
                // The page's templates read the session from the response's
                // tokens, filled before the page is prepared: a session made
                // while preparing it (a first request, without a cookie) was
                // left out, and the values just stored in it rendered empty.
                if let made = sessionValue {
                    response?.tokens.setObject(made, forKey: "Session" as NSString)
                }
            }
            response?.setSessionId(sessionValue?.sid)
            return sessionValue
        }
        set {
            sessionValue = newValue
        }
    }

    private func requestHeader(_ name: String) -> NSString? {
        guard let request = request() else { return nil }
        return CFHTTPMessageCopyHeaderFieldValue(request, name as CFString)?.takeRetainedValue()
    }

    private func requestURL() -> String? {
        guard let request = request() else { return nil }
        return (CFHTTPMessageCopyRequestURL(request)?.takeRetainedValue() as NSURL?)?.relativeString
    }

    /// The path of the request as the router serves it.
    private func routedPath() -> String? {
        HorosWebRequestPath(requestURL()?.components(separatedBy: "?").first)
    }

    @objc public func requestIsIPhone() -> Bool {
        return requestHeader("User-Agent")?.n2Contains("iPhone") ?? false
    }

    @objc public func requestIsIPad() -> Bool {
        return requestHeader("User-Agent")?.n2Contains("iPad") ?? false
    }

    @objc public func requestIsIPod() -> Bool {
        return requestHeader("User-Agent")?.n2Contains("iPod") ?? false
    }

    @objc public func requestIsIOS() -> Bool {
        return requestHeader("User-Agent")?.n2Contains("like Mac OS X") ?? false
    }

    @objc public func requestIsMacOS() -> Bool {
        return requestHeader("User-Agent")?.n2Contains("Mac OS X") ?? false
    }

    @objc(managedObjectContextDidSaveNotification:)
    public func managedObjectContextDidSaveNotification(_ n: NSNotification!) {
        let moc = n?.object as AnyObject?
        let context = independentDicomDatabaseValue?.managedObjectContext

        if context === moc {
            return
        }

        if context?.persistentStoreCoordinator !== (moc as? NSManagedObjectContext)?.persistentStoreCoordinator {
            return
        }

        do {
            try HorosObjCException.perform {
                // On the context's own queue, between the requests' blocks.
                if let context = context, let n = n {
                    let merge = WebPortalConnectionMerge(context: context, notification: n)
                    context.perform { merge.run() }
                }
            }
        } catch {
            if let exception = caughtException(error) {
                _N2LogExceptionImpl(exception, false, "-[WebPortalConnection managedObjectContextDidSaveNotification:]")
            }
        }
    }

    @objc public var independentDicomDatabase: DicomDatabase! {
        if Thread.isMainThread {
            return portal?.dicomDatabase
        }

        if let database = independentDicomDatabaseValue {
            if Thread.current !== independentDicomDatabaseThread {
                N2LogStackTraceMessage("***************** [NSThread currentThread] != _independentDicomDatabaseThread")
            }

            // Not replaced here: the request is inside the queue of this one.
            return WebPortal.isIndexReplaced(under: database) ? nil : database
        }

        NotificationCenter.default.removeObserver(self, name: .NSManagedObjectContextDidSave, object: nil)

        // Its context has a private queue; the connection works on it inside
        // -performBlockAndWait: (see -replyToHTTPRequest).
        independentDicomDatabaseValue = portal?.dicomDatabase?.privateQueueIndependentDatabase() as? DicomDatabase

        independentDicomDatabaseThread = Thread.current

        NotificationCenter.default.addObserver(self, selector: #selector(managedObjectContextDidSaveNotification(_:)),
                                               name: .NSManagedObjectContextDidSave, object: nil)

        return independentDicomDatabaseValue
    }

    /// The portal database of this connection: users, sessions' users,
    /// sharing. A context of its own with a private queue, like the DICOM one.
    @objc public var independentWebDatabase: WebPortalDatabase! {
        if Thread.isMainThread {
            return portal?.database
        }
        if independentWebDatabaseValue == nil {
            independentWebDatabaseValue = portal?.database?.privateQueueIndependentDatabase() as? WebPortalDatabase
        }
        return independentWebDatabaseValue
    }

    /// Runs `body` inside the queues of this connection's two databases, and
    /// names them for the portal code it calls (`WebPortal.threadDicomDatabase`,
    /// `WebPortal.threadWebDatabase`): the objects of a request belong to them
    /// and are read and changed only in here.
    func withConnectionDatabases(_ body: () -> Void) {
        if Thread.isMainThread {
            body()
            return
        }
        // A connection outlives its requests, and maybe a rebuild: the next one has the index in place, or none yet.
        if let held = independentDicomDatabaseValue, WebPortal.isIndexReplaced(under: held) { independentDicomDatabaseValue = nil }
        let dicom = independentDicomDatabase
        let web = independentWebDatabase
        let federated = connectionFederatedDatabases()
        let dictionary = Thread.current.threadDictionary
        let keys = [WebPortalConnection.threadDicomDatabaseKey, WebPortalConnection.threadWebDatabaseKey,
                    WebPortalConnection.threadFederatedDatabasesKey]
        let previous = keys.map { dictionary[$0] }
        dictionary[keys[0]] = dicom
        dictionary[keys[1]] = web
        dictionary[keys[2]] = federated
        defer {
            for (key, value) in zip(keys, previous) { dictionary[key] = value }
        }
        // Each context's queue in turn, the request inside all of them.
        var contexts = [dicom?.managedObjectContext, web?.managedObjectContext]
        contexts += federated.keys.sorted().map { federated[$0]?.managedObjectContext }
        func enter(_ index: Int) {
            if index == contexts.count {
                body()
                return
            }
            N2ManagedObjectContextPerformAndWait(contexts[index]) { enter(index + 1) }
        }
        enter(0)
    }

    /// The database of `path` for the federated search of the request this
    /// thread answers, inside its queue; nil outside a request.
    @objc public class func threadFederatedDatabase(atPath path: String?) -> DicomDatabase? {
        guard let path, Thread.isMainThread == false,
              let databases = Thread.current.threadDictionary[threadFederatedDatabasesKey] as? [String: DicomDatabase] else {
            return nil
        }
        for (key, database) in databases where FederatedSearch.pathsEqual(key, path) {
            return database
        }
        return nil
    }

    @objc public var portal: WebPortal! {
        return server?.portal
    }

    @objc public var server: WebPortalServer! {
        return owningServer as? WebPortalServer
    }

    /// The IP address of the peer, as the log shows it.
    @objc public var peerAddress: String! {
        return engine?.remoteHost
    }

    /// The header of the request being answered.
    @objc public func request() -> CFHTTPMessage! {
        return engine?.request
    }

    @objc public func portalURL() -> String! {
        var requestedHost = requestHeader("Host")
        let usesSSL = portal?.usesSSL ?? false
        if !usesSSL, let host = requestedHost, host.hasSuffix(":80") {
            requestedHost = host.substring(with: NSRange(location: 0, length: host.length - 3)) as NSString
        }
        if usesSSL, let host = requestedHost, host.hasSuffix(":443") {
            requestedHost = host.substring(with: NSRange(location: 0, length: host.length - 4)) as NSString
        }

        if let requestedHost = requestedHost {
            return String(format: "%@://%@", usesSSL ? "https" : "http", requestedHost)
        } else {
            return portal?.url()
        }
    }

    @objc public func guessDicomCStorePort() -> Int32 {
        webPortalConnectionDLog("Trying to guess DICOM C-Store Port...")

        for node in DICOMNodeService.dicomNodes(sendOnly: true, queryRetrieveOnly: false) {
            let dicomNodePort = node.associationPort

            var service = sockaddr_in()
            let hostName = (node.address as NSString?)?.utf8String

            service.sin_family = sa_family_t(AF_INET)

            if let hostName = hostName {
                if isalpha(Int32(hostName[0])) != 0 {
                    if let hp = gethostbyname(hostName), let address = hp.pointee.h_addr_list[0] {
                        withUnsafeMutableBytes(of: &service.sin_addr) {
                            $0.copyMemory(from: UnsafeRawBufferPointer(start: address, count: min(Int(hp.pointee.h_length), $0.count)))
                        }
                    } else {
                        service.sin_addr.s_addr = inet_addr(hostName)
                    }
                } else {
                    service.sin_addr.s_addr = inet_addr(hostName)
                }

                var buffer = [CChar](repeating: 0, count: 256)
                if inet_ntop(AF_INET, &service.sin_addr, &buffer, socklen_t(buffer.count)) != nil {
                    // TODO: this may fail because of comparaisons between ipv6 and ipv4 addys
                    if let connectedHost = peerAddress,
                       NSString(utf8String: buffer)?.isEqual(to: connectedHost) == true {
                        webPortalConnectionDLog("\tFound! %@:%d", connectedHost, dicomNodePort)
                        return dicomNodePort
                    }
                }
            }
        }

        webPortalConnectionDLog("\tNot found, will use 11112")
        return 11112
    }

    @objc public func dicomCStorePortString() -> String! {
        var n = self.session.object(forKey: SessionDicomCStorePortKey) as AnyObject?
        if n == nil {
            n = NSNumber(value: guessDicomCStorePort())
            self.session.setObject(n, forKey: SessionDicomCStorePortKey)
        }
        return (n as? NSNumber)?.stringValue
    }

    public override func isPasswordProtected(_ path: String!) -> Bool {
        if requiresSecondFactor {
            // Only the exact assets used by the login form are public. In
            // particular a plugin, WADO or a URL suffix is no exemption.
            return !["/sha1-min.js", "/functions.js", "/style.css", "/style+iOS.css", "/slider/slider.css"].contains(path ?? "")
        }
        // It has no accounts; what it does not serve, it does not have.
        if portal?.isWADOOnly == true { return false }
        // The path the router serves, not the query the engine gives with it.
        if let page = HorosWebRequestPath(path?.components(separatedBy: "?").first), PortalPublicPaths.contains(page) {
            return false
        }

        let selector = NSSelectorFromString("isPasswordProtected:forConnection:")
        for case let (key, _) in PluginManager.plugins() ?? NSMutableDictionary() {
            let plugin = PluginManager.plugins()?.object(forKey: key) as? NSObject

            if plugin?.responds(to: selector) == true {
                let v = plugin?.perform(selector, with: path, with: self)?.takeUnretainedValue()

                if let v = v {
                    return (v as? NSNumber)?.boolValue ?? (v as? NSString)?.boolValue ?? false
                }
            }
        }

        return portal?.authenticationRequired ?? false
    }

    public override func useDigestAccessAuthentication() -> Bool {
        return false
    }

    public override func realm() -> String! {
        return "Enter your username and password."
    }

    /// The pieces an upload is handed over in (HTTPConnectionEngine).
    @objc public func requestBodyChunkSize() -> UInt32 {
        return UInt32(HTTPServerLimits.portalRequestBodyPiece)
    }

    /// How long a response header, or an error response, may take to be
    /// written before the connection is closed; body writes have no deadline.
    @objc public func responseHeaderTimeout() -> TimeInterval {
        return HTTPServerLimits.portalHeaderWriteDeadline
    }

    @objc public func errorResponseTimeout() -> TimeInterval {
        return HTTPServerLimits.portalHeaderWriteDeadline
    }

    public override func isSecureServer() -> Bool {
        return portal?.usesSSL ?? false
    }

    @objc(FormatParams:)
    public class func FormatParams(_ dict: NSDictionary!) -> String! {
        let str = NSMutableString()
        for case let (key, value) in dict ?? NSDictionary() {
            if let values = value as? NSArray {
                for v2 in values {
                    str.append("\(str.length != 0 ? "&" : "")\(messagePercentEscaped(key))=\(messagePercentEscaped(v2))")
                }
            } else {
                str.append("\(str.length != 0 ? "&" : "")\(messagePercentEscaped(key))=\(messagePercentEscaped(value))")
            }
        }
        return str as String
    }

    @objc(ExtractParams:)
    public class func ExtractParams(_ paramsString: String!) -> NSDictionary! {
        guard let paramsString = paramsString as NSString?, paramsString.length != 0 else {
            return NSDictionary()
        }

        let paramsArray = paramsString.components(separatedBy: "&")
        let params = NSMutableDictionary(capacity: paramsArray.count)

        for param in paramsArray {
            // Only the first '=' separates a name from its value.
            let paramArray = param.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)

            let paramName = (paramArray[0] as NSString).replacingOccurrences(of: "+", with: " ")
            guard let name = paramName.removingPercentEncoding,
                  (name as NSString).length != 0 else {
                continue
            }

            let paramValue: Any? = paramArray.count > 1
                ? paramArray[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding
                : NSNull()

            var prevVal = params.object(forKey: name)
            if let previous = prevVal, !(previous is NSMutableArray) {
                let values = NSMutableArray(object: previous)
                params.setObject(values, forKey: name as NSString)
                prevVal = values
            }

            // A value whose escapes do not decode is nil, and raised
            // NSInvalidArgumentException here.
            if let values = prevVal as? NSMutableArray {
                addObject(paramValue, to: values)
            } else {
                setObject(paramValue, forKey: name, in: params)
            }
        }

        return params
    }

    @objc(alive:)
    public func alive(_ sender: Any!) {
        let context = portal?.dicomDatabase?.managedObjectContext
        N2ManagedObjectContextPerformAndWait(context) {
            _ = context?.registeredObjects.count // Check that the context queue responds.
        }
    }

    /// The portal's response to the request, nil when there is none; the
    /// engine reads it as the HTTPDataResponse it is.
    public override func httpResponse(forMethod method: String!, uri path: String!) -> (any NSObjectProtocol & HTTPResponse)! {
        let url = requestURL()
        // Before the plugins are asked for a page too.
        if portal?.isWADOOnly == true, let refusal = PortalWADOOnlyRules.refusal(path: routedPath()) {
            response?.setStatusCode(Int32(refusal))
            return nil
        }
        let urlComponents = url.flatMap { URLComponents(string: $0) }

        // Keep the encoded query; ExtractParams owns the single form decode.
        // A '?' inside a value is part of the query, not another URL boundary.
        self.GETParams = urlComponents?.percentEncodedQuery

        // Keep reset codes and new passwords out of templates and plugins.
        if HorosWebRequestPath(url?.components(separatedBy: "?").first) == "/password_reset" {
            guard !requiresSecondFactor, portal?.passwordRestoreAllowed == true else {
                response?.setStatusCode(404)
                return nil
            }
            let form = (multipartData?.lastObject as? Data).flatMap { String(data: $0, encoding: .utf8) }
            passwordResetPage(method: method, fields: Self.ExtractParams(method == "POST" ? form : GETParams) as? [AnyHashable: Any] ?? [:])
            return response
        }

        let params = NSMutableDictionary()
        // GET params
        // -addEntriesFromDictionary: of the dictionary itself, so the entries go in
        // in the same order, and the parameters enumerate in the same order.
        WebPortalConnection.ExtractParams(self.GETParams).map { params.addEntries(from: $0 as? [AnyHashable: Any] ?? [:]) }
        let queryNames = Set(params.allKeys.compactMap { $0 as? String })
        var form: [AnyHashable: Any] = [:]
        // POST params
        if (method as NSString?)?.isEqual(to: "POST") == true, multipartData?.count == 1 {
            let data = multipartData?.lastObject as? NSData
            let POSTParams = data.flatMap { NSString(bytes: $0.bytes, length: $0.length, encoding: String.Encoding.utf8.rawValue) }
            form = WebPortalConnection.ExtractParams(POSTParams as String?) as? [AnyHashable: Any] ?? [:]
            params.addEntries(from: form)
        }
        params.removeObject(forKey: "formToken")
        self.parameters = params
        if let parameters = parameters {
            response?.tokens.setObject(parameters, forKey: "Request" as NSString)
        }

        // find the name of the requested file
        // Validate the original encoded path: URLComponents repairs invalid escapes.
        guard let requestedPath = HorosWebRequestPath(url?.components(separatedBy: "?").first) else {
            response?.setStatusCode(404)
            return nil
        }

        self.requestedPath = requestedPath

        if let refusal = PortalFormRules.refusal(path: requestedPath, method: method, query: queryNames,
                                                  form: Set(form.keys.compactMap { $0 as? String }),
                                                  submitted: form["formToken"] as? String, expected: sessionValue?.formToken) {
            response?.setStatusCode(Int32(refusal))
            if refusal == 403 { response?.data = Data(PortalFormRules.staleFormExplanation.utf8) }
            return nil
        }

        // The path as it is now: a plugin or a page may change it.
        func currentPath() -> NSString? {
            return self.requestedPath as NSString?
        }

        let ext = currentPath()?.pathExtension as NSString?
        if ext?.compare("jar", options: [.caseInsensitive, .literal]) == .orderedSame {
            response?.mimeType = "application/java-archive"
        }
        if ext?.compare("css", options: [.caseInsensitive, .literal]) == .orderedSame {
            response?.mimeType = "text/css"
        }
        if ext?.compare("js", options: [.caseInsensitive, .literal]) == .orderedSame {
            response?.mimeType = "application/javascript"
        }

        //    [response.httpHeaders setObject: @"no-cache" forKey: @"Cache-Control"];

        if currentPath()?.hasPrefix("/weasis/") == true {
            var assigned = false
            for dir in Horos.weasisCustomizationPaths() {
                let path = HorosWebFilePath(dir, currentPath()?.substring(from: 8))
                var isDir: ObjCBool = false
                if let path = path, FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue {
                    let data = NSData(contentsOfFile: path)
                    response?.data = data as Data?
                    if data != nil {
                        assigned = true
                        break
                    }
                }
            }
            if !assigned {
                // The bundled distribution contains a weasis/ subdirectory.
                let path = HorosWebFilePath((Bundle.main.resourcePath as NSString?)?.appendingPathComponent("weasis"), self.requestedPath)
                if let path = path {
                    response?.data = NSData(contentsOfFile: path) as Data?
                }
            }
            if response?.data == nil {
                response?.setStatusCode(404)
            }
        } else if currentPath()?.range(of: ".pvt.").length ?? 0 != 0 {
            response?.setStatusCode(404)
        } else {
            var handledByPlugin = false
            do {
                try HorosObjCException.perform {
                    // Maybe a plugin has an answer ?
                    let selector = NSSelectorFromString("httpResponseForPath:forConnection:")
                    let responders = pluginWithHTTPResponses.withLock { gathered -> NSArray in
                        if let gathered { return gathered }
                        let plugins = NSMutableArray()
                        for case let (key, _) in PluginManager.plugins() ?? NSMutableDictionary() {
                            let plugin = PluginManager.plugins()?.object(forKey: key) as? NSObject

                            if plugin?.responds(to: selector) == true {
                                plugins.add(plugin as Any)
                            }
                        }
                        gathered = plugins
                        return plugins
                    }

                    for case let plugin as NSObject in responders {
                        let data = plugin.perform(selector, with: self.requestedPath, with: self)?.takeUnretainedValue() as? NSData

                        if let data = data, data.length != 0 {
                            self.response?.data = data as Data
                            handledByPlugin = true
                            break
                        }
                    }
                }
            } catch {
                if let exception = caughtException(error) {
                    _N2LogExceptionImpl(exception, false, "-[WebPortalConnection httpResponseForMethod:URI:]")
                }
            }

            if !handledByPlugin {
                do {
                    try HorosObjCException.throwing(WebPortalPageError.raised) {
                        try self.route(currentPath)

                        if (self.response?.data?.count ?? 0) == 0 && (self.response?.statusCode() ?? 0) == 0 {
                            self.response?.setStatusCode(404)
                        }
                    }
                } catch {
                    response?.setStatusCode(500)
                    NSLog("Error: [WebPortalConnection httpResponseForMethod:URI:] %@", WebPortalPageError.exception(for: error))
                }
            }
        }

        if let response = response, response.data != nil, response.statusCode() == 0 {
            return response // [[[WebPortalResponse alloc] initWithData:data mime:dataMime sessionId:session.sid] autorelease];*/
        } else {
            return nil
        }
    }

    /// A page called from Objective-C, as a plugin may call it: its failure
    /// reaches the caller as the exception the page raised before it threw.
    func raisingForObjectiveC<T>(_ page: () throws -> T) -> T {
        do {
            return try page()
        } catch {
            WebPortalPageError.exception(for: error).raise()
            fatalError("an exception was raised")
        }
    }

    /// The pages, in the former order; each test reads the path again.
    private func route(_ currentPath: () -> NSString?) throws {
        func equals(_ s: String) -> Bool { return currentPath()?.isEqual(to: s) == true }
        func prefix(_ s: String) -> Bool { return currentPath()?.hasPrefix(s) == true }
        func suffix(_ s: String) -> Bool { return currentPath()?.hasSuffix(s) == true }

        if equals("/") || prefix("/index") {
            processIndexHtml()
        } else if equals("/main") {
            try mainPage()
        } else if equals("/logs") {
            try logsListPage()
        } else if equals("/studyList") {
            try studyListPage()
        } else if equals("/studyList.json") {
            processStudyListJson()
        } else if equals("/study") {
            try studyPage()
        } else if equals("/wado") {
            try wadoPage()
        } else if equals("/thumbnail") {
            try thumbnailPage()
        } else if equals("/series.pdf") {
            try seriesPdfPage()
        } else if equals("/series") {
            try seriesPage()
        } else if equals("/keyroisimages") {
            try keyROIsImagesPage()
        } else if equals("/series.json") {
            processSeriesJson()
        } else if prefix("/report") {
            processReport()
        } else if suffix(".zip") || suffix(".osirixzip") {
            processZip()
        } else if prefix("/image.") {
            try imagePage()
        } else if prefix("/imageAsScreenCapture.") {
            try imageAsScreenCapturePage(true)
        } else if equals("/movie.mov") || equals("/movie.m4v") || equals("/movie.mp4") {
            try moviePage()
        } else if equals("/password_forgotten") {
            processPasswordForgottenHtml()
        } else if equals("/account") {
            processAccountHtml()
        } else if equals("/albums.json") {
            processAlbumsJson()
        } else if equals("/seriesList.json") {
            processSeriesListJson()
        } else if suffix("weasis.jnlp") {
            processWeasisJnlp()
        } else if equals("/weasis.xml") {
            try weasisXmlPage()
        } else if equals("/admin/") || equals("/admin/index") {
            try adminIndexPage()
        } else if equals("/admin/user") {
            processAdminUserHtml()
        } else if equals("/quitOsiriX") && (user?.isAdmin?.boolValue ?? false) {
            // The orderly quit, from the main run loop: exit() on this thread
            // would destroy the static objects of the DICOM library while the
            // listener and the imports still read them.
            onMainRunLoop { PreferencesSource.process.processGraph.appController?.lifecycle.finishTermination(nil) }
        } else if equals("/testdbalive") {
            let dicomContext = portal?.dicomDatabase?.managedObjectContext
            N2ManagedObjectContextPerformAndWait(dicomContext) {
                _ = dicomContext?.registeredObjects.count
            }

            // Probe the coordinator queue without moving the main-thread liveness check.
            dicomContext?.persistentStoreCoordinator?.performAndWait {}

            N2ManagedObjectContextPerformAndWait(portal?.database?.managedObjectContext) {
            _ = portal?.database?.objects(forEntity: portal?.database?.userEntity(),
                                          predicate: NSPredicate(format: "name == %@", "test" as NSString))
            }

            portal?.database?.managedObjectContext.persistentStoreCoordinator?.performAndWait {}

            performSelector(onMainThread: #selector(alive(_:)), with: self, waitUntilDone: true)

            response?.setDataWith("Test DB Alive succeeded")
            response?.mimeType = "text/html"
        } else {
            response?.data = portal?.data(forPath: self.requestedPath)
        }
    }

    public override func supportsMethod(_ method: String!, atPath relativePath: String!) -> Bool {
        return method == "POST" || method == "GET" || method == "HEAD"
    }

    /// Where uploads are written and unzipped: the user's own temporary folder.
    /// They went to /tmp under fixed names, which another user could put in
    /// place first.
    static func uploadFolder() -> String {
        let path = (FileManager.default.tmpDirPath() as NSString).appendingPathComponent("WebPortal Uploads")
        FileManager.default.confirmDirectory(atPath: path)
        return path
    }

    /// Whether whoever sends this request may upload, by the rule the main page
    /// offers the form with. Without a login required, a request without a
    /// user may.
    private func uploadSender() -> PortalUploadSender {
        if requiresSecondFactor && server?.tlsIdentity == nil { return .unknown }
        fillSessionAndUserVariables()
        if isAuthenticated() { return user?.uploadDICOM?.boolValue == true ? .allowed : .forbidden }
        return requiresSecondFactor || portal?.authenticationRequired ?? false ? .unknown : .allowed
    }

    /// Reads no more of this body; the request is answered with `status` once
    /// the body ends.
    private func refuseRestOfBody(_ status: Int) {
        resetPOST()
        bodyRefusal = status
    }

    /// A body starts: what a former request of this connection left is
    /// forgotten, and a body the portal will not take is refused unread.
    public override func prepareForBody(withSize contentLength: UInt64) {
        resetPOST()
        bodyRefusal = nil
        receivedPiece = false
        if portal?.isWADOOnly == true {
            engine?.refuseBody(status: PortalWADOOnlyRules.bodyRefusal(path: routedPath()))
            return
        }
        var refusal: Int? = 400
        guardingBody {
            refusal = PortalBodyRules.refusal(length: contentLength) {
                var sender = PortalUploadSender.unknown
                self.withConnectionDatabases { sender = self.uploadSender() }
                return sender
            }
        }
        if let refusal { engine?.refuseBody(status: refusal) }
    }

    @objc public func resetPOST() {
        uploadFile = nil
        multipartData = NSMutableArray()

        postBoundary = nil

        POSTfilename = nil

        return
    }

    // Integer arithmetic of the former method: an int compared with and
    // subtracted from NSUInteger lengths, as C converts them.
    @objc(checkEOF:range:)
    public func checkEOF(_ postDataChunk: NSData!, range r: UnsafeMutablePointer<NSRange>!) -> Bool {
        let chunk = postDataChunk
        let length = UInt(chunk?.length ?? 0)
        //	BOOL eof = NO;
        let l = Int32(truncatingIfNeeded: postBoundary?.length ?? 0)

        let CHECKLASTPART = 4096

        // The last 4096 bytes, but not before the file's data: in a short chunk that
        // would find the opening boundary. The former unsigned start, length - 4096,
        // wrapped around for a shorter chunk and the search never ran: an upload
        // that fitted in one chunk never ended.
        var x = max(r.pointee.location, Int(length) - CHECKLASTPART)
        while x < Int(length) - Int(l) {
            let searchRange = NSRange(location: x, length: Int(l))

            if let chunk = chunk, let boundary = postBoundary, chunk.subdata(with: searchRange) == boundary as Data {
                let consumed = (length &- UInt(x)) &+ 2 // -2 = 0x0A0D
                r.pointee.length = Int(bitPattern: UInt(bitPattern: r.pointee.length) &- consumed)
                return true
            }
            x += 1
        }
        return false
    }

    @objc public func closeFileHandleAndClean() { _ = importUpload() }

    /// Imports the file received, or what the archive received holds, and
    /// removes what was not imported. Says what became of it; nil when its
    /// sender may not upload any more.
    private func importUpload() -> PortalUploadOutcome? {
        var outcome = PortalUploadOutcome()
        var file: String?
        //	NSString *root = [[BrowserController currentBrowser] INCOMINGPATH];
        let filesArray = NSMutableArray()

        if requiresSecondFactor {
            fillSessionAndUserVariables()
            guard server?.tlsIdentity != nil, isAuthenticated(), user?.uploadDICOM?.boolValue == true else {
                if let name = POSTfilename { try? FileManager.default.removeItem(atPath: name) }
                return nil
            }
        }

        // A folder of this upload's own, in the user's temporary folder: the former
        // /tmp/osirixUnzippedFolder was shared by every upload and could be put in
        // place by another user.
        let unzipFolder = (WebPortalConnection.uploadFolder() as NSString).appendingPathComponent("Unzipped " + UUID().uuidString)

        let fileExtension = (POSTfilename as NSString?)?.pathExtension as NSString?
        if fileExtension?.isEqual(to: "zip") == true || fileExtension?.isEqual(to: "osirixzip") == true {
            // Within what an upload may expand to: its sender is not at this Mac.
            if let name = POSTfilename {
                let share = ArchiveExpansionShare(account: ArchiveExpansionAccount(budget: .uploaded))
                do {
                    switch try ProtectedZipArchiver.extract(name, to: unzipFolder, password: nil, in: nil, share: share, continuing: { true }) {
                    case .failure(let refusal):
                        outcome.obstacle = .tooLarge
                        NSLog("***** the uploaded archive was not expanded: it %@", refusal.logText)
                    case .success(let status) where status != 0 && status != 1: // 1: warnings, with everything expanded
                        outcome.obstacle = ArchivePasswordRule.needsPassword(afterStatus: status) ? .password : .unreadable
                        NSLog("***** the uploaded archive was not wholly expanded: unzip ended with %d", status)
                    case .success:
                        break
                    }
                } catch {
                    outcome.obstacle = .unreadable
                    NSLog("***** unzipFile exception: %@", error as NSError)
                }
            }

            if let name = POSTfilename {
                try? FileManager.default.removeItem(atPath: name)
            }

            let rootDir = unzipFolder as NSString
            var isDirectory: ObjCBool = false

            for file in (try? FileManager.default.subpathsOfDirectory(atPath: rootDir as String)) ?? [] {
                let name = file as NSString
                // The Finder's metadata: the __MACOSX folder and its ._ files.
                if !name.hasSuffix(".DS_Store")
                    && !(name.lastPathComponent as NSString).isEqual(to: "DICOMDIR")
                    && !name.pathComponents.contains("__MACOSX")
                    && !(name.lastPathComponent as NSString).hasPrefix("._")
                    && FileManager.default.fileExists(atPath: rootDir.appendingPathComponent(file), isDirectory: &isDirectory)
                    && !isDirectory.boolValue {
                    filesArray.add(rootDir.appendingPathComponent(file))
                }
            }
        } else {
            addObject(POSTfilename, to: filesArray)
        }

        var previousPatientUID: String?
        var previousStudyInstanceUID: String?

        fillSessionAndUserVariables()

        let idatabase = self.independentDicomDatabase
        let filesAccumulator = NSMutableArray()
        var uploadIsTheOnlyCopy = false
        // We want to find this file after db insert: get studyInstanceUID, patientUID and instanceSOPUID
        for case let oFile as String in filesArray {
            let f = DicomFile(oFile, dicomOnly: true)

            if let f = f {
                // The folder of the database that indexes it; what did not reach
                // that folder is not indexed, or the index would name no file.
                file = idatabase?.uniquePathForNewDataFile(withExtension: "dcm")

                guard let file, (try? FileManager.default.moveItem(atPath: oFile, toPath: file)) != nil else {
                    NSLog("****** the upload %@ could not be moved into the database folder and stays there", oFile)
                    uploadIsTheOnlyCopy = true
                    outcome.notStored += 1
                    continue
                }

                outcome.imported += 1
                addObject(file, to: filesAccumulator)

                let studyInstanceUID = f.element(forKey: "studyID") as? String, patientUID = f.element(forKey: "patientUID") as? String

                // -isEqualToString: of nil, or with a nil argument, answered NO.
                var sameStudy = false
                if let studyInstanceUID = studyInstanceUID as NSString?, let previous = previousStudyInstanceUID {
                    sameStudy = studyInstanceUID.isEqual(to: previous)
                }

                if !sameStudy || messageCompare(patientUID, previousPatientUID) != .orderedSame {
                    if let idatabase { DatabaseIngest.process.index(filesAccumulator as? [Any], preset: .upload, in: idatabase) }

                    filesAccumulator.removeAllObjects()

                    previousStudyInstanceUID = studyInstanceUID
                    previousPatientUID = patientUID

                    if let studyInstanceUID = studyInstanceUID, let patientUID = patientUID {
                        do {
                            try HorosObjCException.perform {
                                self.addUploadedStudy(studyInstanceUID: studyInstanceUID, patientUID: patientUID, database: idatabase)
                            }
                        } catch {
                            N2LogStackTraceMessage(String(format: "********* WebPortalConnection closeFileHandleAndClean exception : %@",
                                                                    caughtException(error) ?? (error as NSError)))
                        }
                        ///
                    } else {
                        NSLog("****** studyInstanceUID && patientUID == nil upload POST")
                    }
                }
            } else {
                outcome.ignored += 1
            }
        }

        if let idatabase { DatabaseIngest.process.index(filesAccumulator as? [Any], preset: .upload, in: idatabase) }

        // What was not imported: the unzipped folder, and an upload that is not
        // DICOM, which used to stay in the temporary folder.
        if !uploadIsTheOnlyCopy {
            try? FileManager.default.removeItem(atPath: unzipFolder)
            if let name = POSTfilename {
                try? FileManager.default.removeItem(atPath: name)
            }
        }

        multipartData = nil
        postBoundary = nil
        POSTfilename = nil
        return outcome
    }

    /// -compare:options: of the patient UIDs: a message to nil answers
    /// NSOrderedSame, and a nil argument NSOrderedDescending.
    private func messageCompare(_ string: String?, _ other: String?) -> ComparisonResult {
        guard let string = string as NSString? else { return .orderedSame }
        guard let other = other else { return .orderedDescending }
        return string.compare(other, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive])
    }

    /// The @try part of -closeFileHandleAndClean for one study just received.
    private func addUploadedStudy(studyInstanceUID: String, patientUID: String, database idatabase: DicomDatabase?) {
        let dbRequest = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
        dbRequest.predicate = NSPredicate(format: "(patientUID BEGINSWITH[cd] %@) AND (studyInstanceUID == %@)", patientUID as NSString, studyInstanceUID as NSString)

        let studies = try? idatabase?.managedObjectContext.fetch(dbRequest)

        if (studies?.count ?? 0) == 0 {
            NSLog("****** [studies count == 0] cannot find the file{s} we just received... upload POST: %@ %@", patientUID as NSString, studyInstanceUID as NSString)
        }

        // Add study to specific study list for this user
        if user?.uploadDICOMAddToSpecificStudies?.boolValue ?? false {
            let studies = idatabase?.objects(forEntity: idatabase?.studyEntity(),
                                             predicate: NSPredicate(format: "(patientUID BEGINSWITH[cd] %@) AND (studyInstanceUID == %@)", patientUID as NSString, studyInstanceUID as NSString))

            if (studies?.count ?? 0) == 0 {
                NSLog("****** [studies count == 0] cannot find the file{s} we just received... upload POST: %@ %@", patientUID as NSString, studyInstanceUID as NSString)
            }

            // Add study to specific study list for this user

            var studiesArrayStudyInstanceUID = ((user?.studies as NSSet?)?.allObjects as NSArray?)?.value(forKey: "studyInstanceUID") as? NSArray
            var studiesArrayPatientUID = ((user?.studies as NSSet?)?.allObjects as NSArray?)?.value(forKey: "patientUID") as? NSArray

            for case var study as NSManagedObject in studies ?? [] {
                if (study.value(forKey: "type") as? NSString)?.isEqual(to: "Series") == true {
                    study = study.value(forKey: "study") as! NSManagedObject
                }

                let studyUID = study.value(forKey: "studyInstanceUID")
                let studyPatientUID = study.value(forKey: "patientUID")
                let uidIndex = studyUID.map { studiesArrayStudyInstanceUID?.index(of: $0) ?? NSNotFound } ?? NSNotFound
                let patientIndex = studiesArrayPatientUID?.indexOfObject(passingTest: { obj, _, _ in
                    guard let obj = obj as? NSString else {
                        (obj as AnyObject as? NSObject)?.doesNotRecognizeSelector(#selector(NSString.compare(_:options:)))
                        return false
                    }
                    return self.messageCompare(obj as String, studyPatientUID as? String) == .orderedSame
                }) ?? NSNotFound
                if uidIndex == NSNotFound || patientIndex == NSNotFound {
                    // +insertNewObjectForEntityForName:inManagedObjectContext: raised on a nil context.
                    guard let context = user?.managedObjectContext else {
                        raiseInvalidArgument("+entityForName: nil is not a legal NSManagedObjectContext parameter searching for entity name 'Study'",
                                             name: .internalInconsistencyException)
                    }
                    let isAdded = context.savePortalChange(to: [user]) {
                        let studyLink = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)

                        studyLink.setValue((studyUID as? NSObject)?.copy(), forKey: "studyInstanceUID")
                        studyLink.setValue((studyPatientUID as? NSObject)?.copy(), forKey: "patientUID")
                        studyLink.setValue(Date(timeIntervalSinceReferenceDate: PreferencesSource.process.preferences[WebPortalPreferences.lastNotificationsDate]), forKey: "dateAdded")

                        studyLink.setValue(user, forKey: "user")
                    }

                    studiesArrayStudyInstanceUID = ((user?.studies as NSSet?)?.allObjects as NSArray?)?.value(forKey: "studyInstanceUID") as? NSArray
                    studiesArrayPatientUID = ((user?.studies as NSSet?)?.allObjects as NSArray?)?.value(forKey: "patientUID") as? NSArray

                    if isAdded { portal?.updateLogEntry(forStudy: study, withMessage: "Add Study to User", forUser: user?.name, ip: nil) }
                }
            }
        }

        markUploaded((studies ?? []).compactMap { $0 as? NSManagedObject })
    }

    /// Says in the comment of the studies just received who sent them, when the
    /// preference asks for it.
    private func markUploaded(_ studies: [NSObject]) {
        guard let name = user?.name, PreferencesSource.process.preferences[NetworkPreferences.webServerTagUploadedStudiesWithUsername] else { return }
        for study in studies {
            if let comment = PortalUploadMark.comment(study.value(forKey: "comment") as? String, adding: NSLocalizedString("Uploaded by ", comment: ""), of: name) {
                study.setValue(comment, forKey: "comment")
            }
        }
    }

    public override func processDataChunk(_ postDataChunk: Data!) {
        guardingBody { self.processDataChunkUnguarded(postDataChunk) }
    }

    // A request body the portal cannot parse must not end the connection thread:
    // only four serve the portal, so four such requests would stop it.
    private func guardingBody(_ step: () -> Void) {
        do {
            try HorosObjCException.perform { step() }
        } catch {
            if let exception = caughtException(error) {
                _N2LogExceptionImpl(exception, false, "-[WebPortalConnection processDataChunk:]")
            }
            resetPOST()
            bodyRefusal = 400
        }
    }

    private func processDataChunkUnguarded(_ postDataChunk: Data!) {
        guard bodyRefusal == nil, let chunk = postDataChunk else { return }
        do {
            if let uploadFile {
                try uploadFile.append(chunk)
                return
            }
            guard !receivedPiece else { refuseRestOfBody(413); return }
            receivedPiece = true

            // The engine hands a complete form to us in one piece. Forms do
            // not carry a multipart header, even when thousands of studies
            // were selected on the administration page.
            let type = requestHeader("Content-Type")?.lowercased ?? ""
            guard type.hasPrefix("multipart/form-data") else {
                guard chunk.count <= HTTPServerLimits.portalFormBody else { refuseRestOfBody(413); return }
                multipartData = NSMutableArray(object: chunk as NSData)
                return
            }
            let separator = Data([13, 10, 13, 10])
            guard let headerEnd = chunk.range(of: separator),
                  let header = String(data: chunk[..<headerEnd.lowerBound], encoding: .utf8) else {
                throw PortalUploadFile.Failure.malformed
            }
            let lines = header.components(separatedBy: "\r\n")
            guard let first = lines.first, let disposition = lines.dropFirst().first(where: { $0.lowercased().hasPrefix("content-disposition:") }),
                  let start = disposition.range(of: "filename=\"", options: .caseInsensitive)?.upperBound,
                  let end = disposition[start...].firstIndex(of: "\""), end > start else {
                throw PortalUploadFile.Failure.malformed
            }
            var refusal: Int? = 401
            self.withConnectionDatabases { refusal = self.uploadSender().refusal }
            if let refusal { refuseRestOfBody(refusal); return }

            try self.createUploadFile(boundary: Data(first.utf8), name: String(disposition[start..<end]))
            try uploadFile?.append(chunk[headerEnd.upperBound...])
        } catch PortalUploadFile.Failure.malformed {
            refuseRestOfBody(400)
        } catch {
            refuseRestOfBody(500)
        }
    }

    private func createUploadFile(boundary: Data, name: String) throws {
        uploadFile = try PortalUploadFile(folder: URL(fileURLWithPath: Self.uploadFolder(), isDirectory: true),
                                          firstLine: boundary, filename: name)
        postBoundary = boundary as NSData
    }

    /// What became of the upload the request brought; nil when it brought none
    /// or it was refused.
    private func finishUpload() -> PortalUploadOutcome? {
        guard let uploadFile else { return nil }
        do {
            POSTfilename = try uploadFile.finish().path
            guard let outcome = importUpload() else {
                refuseRestOfBody(401)
                return nil
            }
            resetPOST()
            return outcome
        } catch PortalUploadFile.Failure.malformed {
            refuseRestOfBody(400)
        } catch {
            refuseRestOfBody(500)
        }
        return nil
    }

    /// Answers an upload with what became of it, as text: the page shows it.
    private func answer(_ upload: PortalUploadOutcome) {
        let body = Data(upload.message.utf8)
        engine?.sendErrorResponse(status: upload.status,
                                  headers: [("Content-Type", "text/plain; charset=utf-8"), ("Content-Length", String(body.count)),
                                            ("Cache-Control", "no-store")],
                                  body: body, closeAfter: false)
    }

    // MARK: Session, custom authentication

    private var requiresSecondFactor: Bool {
        PreferencesSource.process.preferences[WebPortalPreferences.requiresSecondFactor]
    }

    private func passwordResetPage(method: String?, fields: [AnyHashable: Any]) {
        let response = self.response!
        response.mimeType = "text/html; charset=utf-8"
        response.mutableHTTPHeaders["Cache-Control"] = "no-store"
        response.mutableHTTPHeaders["Referrer-Policy"] = "no-referrer"
        response.mutableHTTPHeaders["Content-Security-Policy"] = "default-src 'none'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"
        func page(_ content: String) {
            response.setDataWith("""
                <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
                <title>Reset password</title><main><h1>Reset password</h1>\(content)<p><a href="/">Sign in</a></p></main></html>
                """)
        }
        let unavailable = "<p>This link is invalid or has expired. Request a new link.</p>"
        guard let links = portal?.passwordResetLinks, let code = fields["code"] as? String,
              let identity = links.account(for: code) else { page(unavailable); return }
        // A matching code is a server-generated hexadecimal string.
        let form = """
            <form action="/password_reset" method="post">
            <input name="code" type="hidden" value="\(code)">
            <p><label>New password <input name="password" type="password" autocomplete="new-password" required></label></p>
            <p><label>Repeat password <input name="repeat" type="password" autocomplete="new-password" required></label></p>
            <button type="submit">Save password</button></form>
            """
        guard method == "POST" else { page(form); return }
        guard let db = independentWebDatabase, let context = db.managedObjectContext,
              let id = context.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: identity.id),
              let account = (try? context.existingObject(with: id)) as? WebPortalUser else {
            page(unavailable)
            return
        }
        context.refresh(account, mergeChanges: false)
        guard let value = fields["password"] as? String, value != HASHPASSWORD, value == fields["repeat"] as? String,
              !value.isEmpty, value.utf8.count <= 256 else {
            page("<p>Enter the same new password twice, up to 256 bytes.</p>" + form)
            return
        }
        var password: NSString? = value as NSString
        do { try account.validatePassword(&password) }
        catch {
            page("<p>\((error.localizedDescription as NSString).xmlEscapedString())</p>" + form)
            return
        }
        guard let current = account.resetIdentity, current == identity, links.consume(code, for: current) else {
            page(unavailable)
            return
        }
        account.password = value
        account.convertPasswordToHashIfNeeded()
        guard account.password == HASHPASSWORD, account.passwordHash?.isEmpty == false, db.save() == true else {
            context.rollback()
            page("<p>Unable to save your password. Request a new link.</p>")
            return
        }
        portal?.revokeSessions(forAccount: identity.id)
        portal?.updateLogEntry(forStudy: nil, withMessage: "Password reset completed", forUser: account.name, ip: peerAddress)
        page("<p>Password updated.</p>")
    }

    private struct PendingLogin {
        let id: NSManagedObjectID
        let ticket: PortalSecondFactor.Ticket
    }

    private var answeredFactor = false

    private func auditFactor(_ event: String) {
        Logger(subsystem: "org.isix.WebPortal", category: "Authentication").notice("\(event, privacy: .public)")
        portal?.updateLogEntry(forStudy: nil, withMessage: event, forUser: nil, ip: peerAddress)
    }

    /// These pages never go through the regular templates, custom appearance
    /// or plugins. Neither request parameters nor the setup key are reflected.
    private func factorPage(_ contents: String, status: Int = 200, cookie: String? = nil) {
        answeredFactor = true
        resetPOST()
        user = nil
        let body = Data("""
            <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
            <title>IsiX · Two-step sign-in</title>
            <style>body{font:1rem system-ui;margin:10vh auto;max-width:32em;padding:1em;color-scheme:light dark}
            code{display:block;padding:1em 0;overflow-wrap:anywhere}button,input{font:inherit;padding:.45em;margin:.4em 0}</style>
            <main><h1>Two-step sign-in</h1>\(contents)</main></html>
            """.utf8)
        var headers = [("Content-Type", "text/html; charset=utf-8"), ("Content-Length", String(body.count)),
                       ("Cache-Control", "no-store"), ("Referrer-Policy", "no-referrer"),
                       ("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'")]
        if let cookie { headers.append(("Set-Cookie", "\(SessionCookieName)=\(cookie); Path=/; Secure; HttpOnly; SameSite=Strict")) }
        if status == 303 { headers.append(("Location", "/main")) }
        engine?.sendErrorResponse(status: status, headers: headers, body: body, closeAfter: false)
    }

    private func beginFactor(for account: WebPortalUser, plugin: Bool) {
        guard !account.objectID.isTemporaryID,
              let prompt = WebPortalServer.secondFactor.begin(account: account.objectID.uriRepresentation().absoluteString) else {
            auditFactor("Second factor unavailable or temporarily blocked")
            factorPage("Sign-in is temporarily unavailable. Try again later.", status: 429)
            return
        }
        auditFactor(plugin ? "Second factor requested after plugin login" : "Second factor requested after local login")
        showFactor(prompt, for: account.objectID)
    }

    private func showFactor(_ prompt: PortalSecondFactor.Prompt, for id: NSManagedObjectID) {
        portal?.retireSession(sessionValue)
        guard let pending = portal?.newSession() else { factorPage("Sign-in unavailable.", status: 503); return }
        pending.setObject(PendingLogin(id: id, ticket: prompt.ticket), forKey: "PendingLogin")
        let instructions = prompt.enrollmentKey.map {
            "<p>Enter this setup key in your authenticator app (TOTP, SHA-1, 6 digits, 30 seconds).</p><code>\($0)</code>"
        } ?? "<p>If you lost your device, enter your single-use recovery code to replace it and sign out every session.</p>"
        factorPage("""
            \(instructions)<p>Confirm within three minutes.</p>
            <form action="/second-factor" method="post" autocomplete="off">
            <input type="hidden" name="nonce" value="\(prompt.ticket.nonce)">
            <label>Verification code<br><input required autofocus name="verification" maxlength="32" autocomplete="one-time-code"></label>
            <button type="submit">Verify</button></form><a href="/">Start over</a>
            """, cookie: pending.sid)
    }

    private func confirmFactor(_ params: [AnyHashable: Any]) {
        guard let nonce = params["nonce"] as? String, let code = params["verification"] as? String,
              let pending = sessionValue?.object(forKey: "PendingLogin") as? PendingLogin,
              pending.ticket.nonce == nonce,
              let context = independentWebDatabase?.managedObjectContext,
              let account = (try? context.existingObject(with: pending.id)) as? WebPortalUser,
              !account.isDeleted, let name = account.name, !name.isEmpty else {
            factorPage("Sign in again to continue.", status: 401)
            return
        }
        sessionValue?.setObject(nil, forKey: "PendingLogin")
        portal?.retireSession(sessionValue)
        switch WebPortalServer.secondFactor.verify(pending.ticket, nonce: nonce, code: code) {
        case .verified(let grant, let recovery):
            guard let verified = portal?.newSession() else { factorPage("Sign-in unavailable.", status: 503); return }
            verified.setObject(grant, forKey: "SecondFactorGrant")
            verified.setObject(pending.id, forKey: SessionUserIDKey)
            verified.setObject(name, forKey: SessionUsernameKey)
            if let recovery {
                auditFactor("Second factor enrolled")
                factorPage("""
                    <p>Save this single-use recovery code somewhere safe. It will only be shown once.</p>
                    <code>\(recovery)</code><a href="/main">Continue</a>
                    """, cookie: verified.sid)
            } else {
                auditFactor("Second factor verified")
                factorPage("", status: 303, cookie: verified.sid)
            }
        case .recovered(let prompt):
            portal?.revokeSessions(forAccount: pending.id.uriRepresentation())
            auditFactor("Second factor recovery used; previous key and sessions revoked")
            showFactor(prompt, for: pending.id)
        case .rejected:
            auditFactor("Second factor rejected")
            factorPage("Invalid or expired code. <a href=\"/\">Sign in again</a>.", status: 401)
        case .throttled:
            auditFactor("Second factor temporarily blocked")
            factorPage("Too many attempts. Try again in five minutes.", status: 429)
        case .unavailable:
            auditFactor("Second factor storage unavailable")
            factorPage("Sign-in unavailable.", status: 503)
        }
    }

    /// Neither local nor plugin authentication promotes the anonymous cookie
    /// or any tokens created before sign-in.
    private func beginAuthenticatedSession(for account: WebPortalUser) {
        portal?.retireSession(sessionValue)
        sessionValue = nil
        user = account
        // A password just converted to its hash, or an account a plugin just
        // made: the next request starts from what the file has.
        if let context = account.managedObjectContext, context.hasChanges, context === independentWebDatabase?.managedObjectContext {
            try? context.save()
        }
        session.setObject(account.objectID, forKey: SessionUserIDKey)
        session.setObject(account.name, forKey: SessionUsernameKey)
    }

    /// Shared by every connection, as the attempts come through many.
    private static let signInLimiter = PortalSignInLimiter()

    @objc public func fillSessionAndUserVariables() {
        // Another connection may have changed the account since the last request
        // of this one. The main thread's context is the settings window's.
        if !Thread.isMainThread { independentWebDatabase?.managedObjectContext?.beginPortalRequest() }

        let method = request().flatMap { CFHTTPMessageCopyRequestMethod($0)?.takeRetainedValue() } as NSString?
        webPortalConnectionDLog("HTTP %@", method ?? "(null)")

        //	NSDictionary* headers = [(id)CFHTTPMessageCopyAllHeaderFields(request) autorelease];
        //	NSLog(@"HEADERS: %@", headers);

        let cookies = requestHeader("Cookie")?.components(separatedBy: "; ")
        for cookie in cookies ?? [] {
            // cookie = [cookie stringByTrimmingStartAndEnd];
            let cookieBits = (cookie as NSString).components(separatedBy: "=")
            if cookieBits.count == 2 && (cookieBits[0] as NSString).isEqual(to: SessionCookieName) {
                let temp = portal?.session(forId: cookieBits[1])
                if let temp = temp {
                    self.session = temp
                }
            }
        }

        if !requiresSecondFactor && method?.isEqual(to: "GET") == true { // GET... check for tokens
            let url = requestURL()
            let urlComponenents = (url as NSString?)?.components(separatedBy: "?")
            if let urlComponenents = urlComponenents, urlComponenents.count > 1 {
                let params = WebPortalConnection.ExtractParams(urlComponenents.last)
                let username = params?.object(forKey: "username")
                let token = params?.object(forKey: "token")
                // Session IDs travel only in cookies. Named links carry a
                // separate token, including range requests for the same movie.
                if let username = username, let token = token { // has token, user exists
                    if (url as NSString?)?.hasPrefix("/movie.") == true {
                        self.session = sessionForParameters(username: username, token: token, doConsume: false) //We keep the token valid for video players...iOS uses multiple range GET requests
                    } else {
                        self.session = sessionForParameters(username: username, token: token, doConsume: true)
                    }
                }
            }
        }

        // A cookie minted with a second factor cannot become a regular
        // single-factor link or session when the administrator changes policy.
        if !requiresSecondFactor && sessionValue?.object(forKey: "SecondFactorGrant") != nil {
            self.session = nil
        }

        if method?.isEqual(to: "POST") == true && multipartData?.count == 1 { // POST auth ?
            let data = multipartData?.lastObject as? NSData
            let paramsString = data.flatMap { NSString(bytes: $0.bytes, length: $0.length, encoding: String.Encoding.utf8.rawValue) }
            let params = WebPortalConnection.ExtractParams(paramsString as String?)
            if requiresSecondFactor && (requestURL() == "/second-factor" || params?["verification"] != nil) {
                confirmFactor(params as? [AnyHashable: Any] ?? [:])
                return
            }

            if params?.object(forKey: "login") != nil {
                let username = params?.object(forKey: "username")
                let sha1 = params?.object(forKey: "sha1")

                // Before any password is looked at, a plugin's included, and
                // the same whether anyone has that name.
                let typedName = username as? String ?? "", address = peerAddress ?? ""
                if Self.signInLimiter.refuses(account: typedName, address: address) {
                    refuseRestOfBody(429)
                    response?.setDataWith("<p>Too many failed sign-ins. Try again in 15 minutes.</p>")
                    return
                }

                var authenticatedByPlugin = false, refusedByPlugin = false

                if PreferencesSource.process.preferences[NetworkPreferences.allowPluginAuthenticationForWebPortal] { // Authentication through a plugin? For example, add an LDAP plugin...
                    let selector = NSSelectorFromString("authenticateConnection:parameters:")
                    for case let (key, _) in PluginManager.plugins() ?? NSMutableDictionary() {
                        let plugin = PluginManager.plugins()?.object(forKey: key) as? NSObject

                        if plugin?.responds(to: selector) == true {
                            let u = plugin?.perform(selector, with: self, with: params)?.takeUnretainedValue() as? WebPortalUser

                            if let u = u {
                                if requiresSecondFactor { beginFactor(for: u, plugin: true); return }
                                authenticatedByPlugin = true

                                beginAuthenticatedSession(for: u)
                                portal?.updateLogEntry(forStudy: nil,
                                                       withMessage: String(format: "Successful login (plugin) for user name: %@", self.user.name ?? "(null)"),
                                                       forUser: nil, ip: peerAddress)
                                break
                            }
                            refusedByPlugin = true
                        }
                    }
                }

                if !authenticatedByPlugin && messageLength(username) != 0 && messageLength(sha1) != 0,
                   let username = username as? String, let sha1 = sha1 as? String {
                    let r = NSFetchRequest<NSFetchRequestResult>(entityName: "User")
                    r.predicate = WebPortalUserLookup.predicate(forName: username)
                    // A reset may have committed on another connection since
                    // this context last read the account.
                    r.shouldRefreshRefetchedObjects = true
                    let matches = (try? independentWebDatabase?.managedObjectContext?.fetch(r)) as? [NSManagedObject]
                    self.user = WebPortalUserLookup.user(among: matches ?? [], forName: username) as? WebPortalUser

                    // As long for a name nobody has as for a wrong password.
                    if self.user?.hasPassword(withDigest: sha1) ?? PortalPasswordDigest.matches(sha1, stored: nil) {
                        if requiresSecondFactor { beginFactor(for: self.user, plugin: false); return }
                        beginAuthenticatedSession(for: self.user)
                        portal?.updateLogEntry(forStudy: nil,
                                               withMessage: String(format: "Successful login for user name: %@", username),
                                               forUser: nil, ip: peerAddress)
                    } else {
                        // Counted, not made to wait: this thread serves the
                        // connections of other people too.
                        let isLast = Self.signInLimiter.countFailure(account: typedName, address: address)

                        // The digest the browser sends is taken over the name as it was
                        // typed, and the stored one is taken over the name as it is
                        // registered, so a name typed in another case finds the account
                        // and can never match its password. That reads as a wrong
                        // password to everyone; say what it really is, in the log the
                        // administrator reads. The answer to the client stays the same,
                        // so this does not tell an unauthenticated caller whether an
                        // account exists.
                        var entry = String(format: "Unsuccessful login attempt with invalid password for user name: %@", username)
                        if let name = self.user?.name as NSString?, name.length != 0, !name.isEqual(to: username) {
                            entry = String(format: "Unsuccessful login attempt for user name: %@ - the name is registered as \"%@\", and the password is bound to that spelling, so it has to be typed the same way", username, name)
                        }

                        if requiresSecondFactor { auditFactor("Local login rejected") }
                        else { portal?.updateLogEntry(forStudy: nil, withMessage: entry, forUser: nil, ip: peerAddress) }
                        // Once: a refused attempt is not written, or insisting would fill the log.
                        if isLast {
                            let blocked = "Sign-in blocked for 15 minutes after too many wrong passwords"
                            if requiresSecondFactor { auditFactor(blocked) }
                            else { portal?.updateLogEntry(forStudy: nil, withMessage: "\(blocked), for user name: \(username)", forUser: nil, ip: peerAddress) }
                        }
                    }
                } else if refusedByPlugin && !authenticatedByPlugin && messageLength(username) != 0,
                          Self.signInLimiter.countFailure(account: typedName, address: address) {
                    // Without the digest the page sends no account is looked at
                    // here, but the plugin was given a password to try.
                    NSLog("Web portal: sign-in blocked for 15 minutes after too many attempts refused by a plugin")
                }

                resetPOST()
            }

            if params?.object(forKey: "logout") != nil {
                guard let token = params?["formToken"] as? String, token == sessionValue?.formToken else {
                    refuseRestOfBody(403)
                    response?.data = Data(PortalFormRules.staleFormExplanation.utf8)
                    return
                }
                portal?.retireSession(sessionValue)
                self.session = nil
                self.user = nil

                resetPOST()
            }
        }

        if let session = sessionValue,
           session.object(forKey: SessionUsernameKey) != nil,
           let userID = session.object(forKey: SessionUserIDKey) {
            // -objectWithID: of what the session holds, which raised for
            // anything but an object ID.
            if let context = independentWebDatabase?.managedObjectContext {
                guard let objectID = userID as? NSManagedObjectID else {
                    raiseInvalidArgument("*** -[NSManagedObjectContext objectWithID:]: \(type(of: userID)) is not an object ID")
                }
                // The account may have been deleted, by the administrator or at
                // the end of its term, since the session began: that session
                // is no longer anyone's, and the visitor signs in again.
                var verified = !requiresSecondFactor
                if requiresSecondFactor, let grant = session.object(forKey: "SecondFactorGrant") as? PortalSecondFactor.Grant {
                    verified = WebPortalServer.secondFactor.isCurrent(grant, account: objectID.uriRepresentation().absoluteString)
                }
                self.user = verified ? WebPortalUser.existing(objectID, in: context) : nil
                if self.user == nil {
                    self.session = nil
                }
            } else {
                self.user = nil
            }
        } else {
            self.user = nil
        }
    }

    /// -sessionForUsername:token:(doConsume:) of parameter values. A user name
    /// that is not a string equalled no session's, and a token that is not a
    /// string was no key of a session's tokens: either found no session.
    private func sessionForParameters(username: Any, token: Any, doConsume: Bool) -> WebPortalSession? {
        guard let username = username as? String, let token = token as? String else { return nil }
        if doConsume {
            return portal?.session(forUsername: username, token: token)
        }
        return portal?.session(forUsername: username, token: token, doConsume: false) as? WebPortalSession
    }

    public override func replyToHTTPRequest() {
        // A request the portal cannot parse (invalid UTF-8 in a parameter, a token
        // or username without a value or given twice) used to raise out of here and
        // end the connection thread; four of them stopped the portal. It now
        // gets a generic 400 and the thread goes on serving.
        defer {
            self.answeredFactor = false
            self.bodyRefusal = nil
            self.resetPOST()
            self.response = nil
            self.user = nil
            self.session = nil
        }
        do {
            try HorosObjCException.perform {
                self.withConnectionDatabases {
                    self.replyToHTTPRequestUnguarded()
                }
            }
        } catch {
            if let exception = caughtException(error) {
                _N2LogExceptionImpl(exception, false, "-[WebPortalConnection replyToHTTPRequest]")
            }
            do {
                try HorosObjCException.perform {
                    if self.response == nil {
                        self.response = WebPortalResponse(webPortalConnection: self)
                    }
                    self.response?.data = nil
                    self.response?.setStatusCode(400)
                    self.handleResourceNotFound()
                }
            } catch {
                if let exception = caughtException(error) {
                    _N2LogExceptionImpl(exception, false, "-[WebPortalConnection replyToHTTPRequest]")
                }
                engine?.closeConnection()
            }
        }
    }

    private func replyToHTTPRequestUnguarded() {
        self.response = WebPortalResponse(webPortalConnection: self)
        if requiresSecondFactor && server?.tlsIdentity == nil {
            factorPage("This portal requires HTTPS.", status: 403)
            return
        }

        let upload = finishUpload()
        if let bodyRefusal {
            response?.setStatusCode(Int32(bodyRefusal))
            handleResourceNotFound()
            return
        }
        if let upload {
            answer(upload)
            return
        }

        fillSessionAndUserVariables()
        if answeredFactor { return }
        if let bodyRefusal {
            response?.setStatusCode(Int32(bodyRefusal))
            handleResourceNotFound()
            return
        }

        var webPortalDefaultTitle = PreferencesSource.process.preferences[WebPortalPreferences.title]

        if (webPortalDefaultTitle as NSString?)?.length ?? 0 == 0 {
            webPortalDefaultTitle = NSLocalizedString("IsiX DICOM Viewer Web Portal", comment: "Web Portal, general default title")
        }

        response?.tokens.setObject(webPortalDefaultTitle!, forKey: "PageTitle" as NSString) // the default title
        response?.tokens.setObject(WebPortalProxy.create(with: self, transformer: InfoTransformer.create()) as Any, forKey: "Info" as NSString)
        if let user = user {
            response?.tokens.setObject(WebPortalProxy.create(with: user, transformer: WebPortalUserTransformer.create()) as Any, forKey: "User" as NSString)
        }
        if let session = sessionValue {
            response?.tokens.setObject(session, forKey: "Session" as NSString)
        }
        // The templates read any preference by name through %Defaults.<key>%.
        response?.tokens.setObject(PreferencesSource.process.preferences, forKey: "Defaults" as NSString)

        engine?.replyWithResponse()

        //NSLog(@"User: %X (R: %@)", user, response.httpHeaders);
    }

    public override func isAuthenticated() -> Bool {
        let sessionUser = sessionValue?.object(forKey: SessionUsernameKey)
        if sessionUser != nil {
            if self.user != nil {
                return true
            }
        } else {
            self.user = nil
        }

        return false
    }

    public override func handleAuthenticationFailed() {
        //NSLog(@"handleAuthenticationFailed user %@", user);

        processLoginHtml()

        // Status Code 401 - Unauthorized: the login page, with the headers of
        // the portal's response (its session cookie).
        let bodyData = self.response?.data
        var headers = [("Content-Length", String(Int32(truncatingIfNeeded: bodyData?.count ?? 0)))]
        for case let (key as String, value as String) in response?.mutableHTTPHeaders ?? NSMutableDictionary() {
            headers.append((key, value))
        }
        engine?.sendErrorResponse(status: 401, headers: headers, body: bodyData, closeAfter: false)
    }

    public override func handleResourceNotFound() { // also other errors, actually
        var status = response?.statusCode() ?? 0
        if status == 0 {
            status = 404
        }

        let title = String(format: "HTTP error %d", status)
        let data = response?.data as NSData?
        // -initWithData:encoding: answered nil for bytes that are not UTF-8, which %@ prints as (null).
        let text: String = data.map { NSString(data: $0 as Data, encoding: String.Encoding.utf8.rawValue).map { $0 as String } ?? "(null)" } ?? ""
        let bodyData = String(format: "<html><head><title>%@</title></head><body><h1>%@</h1>%@</body></html>", title, title, text).data(using: .utf8)!

        engine?.sendErrorResponse(status: Int(status), headers: [("Content-Length", String(Int32(truncatingIfNeeded: bodyData.count)))],
                                  body: bodyData, closeAfter: false)
    }
}

/// A save of another context, merged on the queue of the connection's own.
private final class WebPortalConnectionMerge: @unchecked Sendable {
    let context: NSManagedObjectContext
    let notification: NSNotification

    init(context: NSManagedObjectContext, notification: NSNotification) {
        self.context = context
        self.notification = notification
    }

    func run() {
        do {
            try HorosObjCException.perform {
                self.context.mergeChanges(fromContextDidSave: self.notification as Notification)
            }
        } catch {
            if let exception = caughtException(error) {
                _N2LogExceptionImpl(exception, false, "-[WebPortalConnection managedObjectContextDidSaveNotification:]")
            }
        }
    }
}
