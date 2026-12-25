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

import Foundation
import IsiXHTTPServer
import ObjectiveC

/// DLog of N2Debug.h: NSLog in a DEBUG build, otherwise only while N2Debug is
/// active.
private func debugLog(_ format: StaticString, _ arguments: CVarArg...) {
    #if DEBUG
    unifiedLogv(format, arguments)
    #else
    if N2Debug.isActive() { unifiedLogv(format, arguments) }
    #endif
}

/// What the XML-RPC connection asks the object that answers its calls.
@objc(N2XMLRPCConnectionDelegate)
public protocol N2XMLRPCConnectionDelegate: NSObjectProtocol {
    /// The selector that answers a method name, or nil for a name the
    /// delegate does not publish.
    @objc(selectorStringForXMLRPCRequestMethodName:)
    optional func selectorString(forXMLRPCRequestMethodName name: String) -> String?
    /// Whether a selector the delegate does not publish may be called anyway.
    @objc(isSelectorAvailableToXMLRPC:)
    optional func isSelectorAvailable(toXMLRPC selectorString: String) -> Bool
}

/// One connection of the XML-RPC interface: it reads a request from the bytes
/// received so far, calls the delegate's method and writes the answer, then
/// closes after the answer has left. The request has 10 seconds to arrive, and
/// the answer 10 more to leave; the method in between takes the time it needs.
///
/// The connection does not touch the network: a subclass carries the bytes
/// (XMLRPCInterfaceConnection, over the interface's listener) and names the
/// peer. Made without one, it runs the calls made in this process, and what
/// it writes goes nowhere.
///
/// It descends from N2Connection, as it did in the plugin SDK of Horos and
/// OsiriX: the status, the options and the messages every connection has
/// (-writeData:, -address, -open, -close) are the base class's, and this class
/// overrides what the XML-RPC exchange adds to them.
///
/// The request's HTTP framing, the reading of the method call, the values and
/// the dispatch rules are in IsiXHTTPServer (XMLRPCHTTPRequest,
/// XMLRPCMethodCall, XMLRPCValueCoder, XMLRPCDispatch); this class holds the
/// connection's state and calls the delegate.
@objc(N2XMLRPCConnection)
open class N2XMLRPCConnection: N2Connection {
    // The instance variables of the former Horos and OsiriX plugin SDK
    // (_delegate, _executed, _waitingToClose, _dontSpecifyStringType, _timeout
    // and _doc): a plugin reads and writes each at the offset the application
    // exports for it, so each is a stored field of this class with the type
    // the C declaration has in memory, never private, lazy, weak or observed.
    final var _delegate: NSObject?

    /// Answers the calls; retained, as the former property was.
    @objc public var delegate: N2XMLRPCConnectionDelegate? {
        get { _delegate as? N2XMLRPCConnectionDelegate }
        set { _delegate = newValue as? NSObject }
    }
    /// Strings go out without `<string>`, as the interface's clients expect.
    @objc public var dontSpecifyStringType = false
    /// The request document being handled, once its body has been parsed.
    @objc public internal(set) var requestDocument: XMLDocument?

    final var executed = false
    final var waitingToClose = false
    /// The deadline's timer; set and cleared under `lock`, as the former
    /// @synchronized blocks did, since close() may come from another thread.
    final var timeout: Timer?
    private let lock = NSLock()
    /// Whether the deadline waits for the method to end; under `lock`, and
    /// cleared by close(), after which no deadline starts again.
    private var deadlineSuspended = false

    /// How long the request may take to arrive, from open(), and then the
    /// answer to leave.
    static let deadline: TimeInterval = 10

    public override init() {
        super.init()
    }

    /// The initializer the SDK's listener made a connection with, and the one
    /// its other initializers come to. The base class has no streams to open
    /// and leaves the connection closed.
    public override init!(address: Any!, port: Int, tls tlsFlag: Bool, is: InputStream!, os: OutputStream!) {
        super.init(address: address, port: port, tls: tlsFlag, is: `is`, os: os)
        closeOnRemoteClose = true
    }

    @objc(N2XMLRPCOptions)
    public func xmlrpcOptions() -> UInt {
        dontSpecifyStringType ? XMLRPCFormatOptions.dontSpecifyStringType.rawValue : 0
    }

    private var formatOptions: XMLRPCFormatOptions {
        XMLRPCFormatOptions(rawValue: xmlrpcOptions())
    }

    // MARK: Lifetime

    /// Starts the deadline, on the current thread's run loop.
    open override func open() {
        lock.withLock { startDeadline() }

        super.open()
    }

    /// With `lock` held.
    private func startDeadline() {
        timeout?.invalidate()
        timeout = Timer.scheduledTimer(timeInterval: Self.deadline, target: self,
                                       selector: #selector(timeoutDidFire(_:)), userInfo: nil, repeats: false)
    }

    /// Runs `body`, which carries out a request that has arrived whole, with
    /// the deadline stopped, and starts a new one for the answer. Left running,
    /// a deadline that passed during the method would fire as soon as this
    /// thread is back in its run loop, and close the connection on an answer
    /// that has only been queued. A connection never opened has none.
    private func withDeadlineSuspended(_ body: () -> Void) {
        lock.withLock {
            deadlineSuspended = timeout != nil
            timeout?.invalidate()
            timeout = nil
        }
        body()
        lock.withLock {
            if deadlineSuspended { startDeadline() }
            deadlineSuspended = false
        }
    }

    open override func close() {
        lock.withLock {
            timeout?.invalidate()
            timeout = nil
            deadlineSuspended = false
        }

        super.close()
    }

    @objc(timeout:)
    private func timeoutDidFire(_ timer: Timer) {
        lock.withLock {
            timeout = nil
        }
        close()
    }

    // MARK: Transport

    // -writeData: is N2Connection's: the connection itself has no peer to send
    // to, and a subclass that carries the bytes overrides it.

    /// What was written has left: the connection closes after its answer.
    open override func connectionFinishedSendingData() {
        if waitingToClose {
            close()
        }
    }

    // MARK: Request

    /// Everything received so far, each time more arrives. The request is
    /// handled once: as soon as its header is complete it is judged, and once
    /// the body Content-Length announces is there it is answered.
    open override func handle(_ data: NSMutableData) {
        if executed { return }

        guard let request = XMLRPCHTTPRequest(received: data as Data) else { return }

        // Before the body is read, and so before anything in it is parsed or
        // dispatched. A refused request costs one response and nothing else.
        if !shouldHandleRequest(request.message, version: request.version) {
            executed = true
            return
        }

        // A body longer than a call can be is refused as soon as it is
        // announced, or once that much of it has arrived, and never kept.
        if XMLRPCRequestLimits.bodyIsTooLong(contentLengthField: request.contentLengthField, received: request.body?.count ?? 0) {
            executed = true
            NSLog("--- XML-RPC request from %@ refused: its body is longer than a call's may be", (address ?? "(null)") as NSString)
            writeStatus(413, headers: nil, version: request.version)
            return
        }

        if !request.isComplete { return }

        executed = true
        withDeadlineSuspended { handleRequest(request) }
    }

    /// Asked once per request, as soon as the headers are complete and before
    /// the body is read. A subclass that authenticates answers the request
    /// itself and returns false; the default accepts everything, which is what
    /// the calls made in this process expect.
    @objc(shouldHandleRequest:version:)
    dynamic open func shouldHandleRequest(_ request: CFHTTPMessage, version: String) -> Bool {
        true
    }

    private func handleRequest(_ request: XMLRPCHTTPRequest) {
        let version = request.version
        let content = request.content

        // NSXMLDocument refused a missing body by raising, which was answered
        // as an unreadable request.
        guard let content else {
            let reason = "*** -[NSXMLDocument initWithData:options:error:]: nil argument"
            NSLog("Warning: [N2XMLRPCConnection handleRequest:] the request has no body")
            writeDocument(XMLRPCRequestContract.fault(forUnparsableRequest: reason).document, version: version)
            return
        }

        let document: XMLDocument
        do {
            document = try XMLRPCRequestDocument.document(of: content)
        } catch let refusal as XMLRPCCodingError {
            // Whole or not, the request is answered: more of it changes nothing.
            NSLog("--- XML-RPC request refused: it has a document type, or its values are nested too deep")
            writeDocument(XMLRPCRequestContract.fault(forUnparsableRequest: refusal.reason).document, version: version)
            return
        } catch {
            if !content.isEmpty {
                // The parser's description quotes the place of the document it stopped at.
                NSLog("--- incomplete/corrupted XML document: %@", LogText.error(error))
            }
            // A Content-Length that has been satisfied means the body is all
            // there, so it is malformed rather than incomplete. Saying so beats
            // waiting for the rest of a request that has already arrived and
            // then closing the connection without a word.
            if request.contentLengthField != nil {
                writeDocument(XMLRPCRequestContract.fault(forUnparsableRequest: error.localizedDescription).document, version: version)
            }
            return
        }
        requestDocument = document

        do {
            let methodCall = try XMLRPCMethodCall.element(in: document)
            // A subclass may raise while it answers early; that is an
            // unreadable request too.
            if let raised = HorosObjCException.caught({ self.handleXmlrpcMethodCall([methodCall, version]) }) {
                throw XMLRPCCodingError(name: raised.name.rawValue, reason: raised.reason ?? "(null)")
            }
        } catch {
            // What could not be decoded, or what a subclass raised over it, is
            // answered to the caller; it quotes the request, so the log is told its length.
            let reason = Self.reason(of: error)
            NSLog("Warning: [N2XMLRPCConnection handleRequest:] %@", LogText.shape(of: reason))
            writeDocument(XMLRPCRequestContract.fault(forUnparsableRequest: reason).document, version: version)
        }
    }

    // MARK: Call

    /// Runs one decoded call: `args` holds the method call element and the
    /// HTTP version, and the response is written when it returns. A subclass
    /// that answers before the call runs overrides it and calls super on
    /// another thread.
    @objc(handleXmlrpcMethodCall:)
    dynamic open func handleXmlrpcMethodCall(_ args: [Any]) {
        autoreleasepool {
            let version = (args[1] as? String) ?? XMLRPCHTTPRequest.defaultVersion
            var methodName: String?
            var failure: String?

            let raised = HorosObjCException.caught {
                do {
                    let methodCall = args[0] as! XMLNode
                    methodName = try XMLRPCMethodCall.methodName(of: methodCall)
                    debugLog("XMLRPC call: %@", methodName! as NSString)
                    let params = try XMLRPCMethodCall.parameters(of: methodCall)

                    var error: NSError?
                    let dateBeforeCall = Date()
                    let result = self.methodCall(methodName, params: params, error: &error)

                    if let error {
                        // Its description is the fault document the caller is answered.
                        NSLog("Warning: [N2XMLRPCConnection handleRequest:] %@", LogText.error(error))
                        self.writeDocument(XMLRPCRequestContract.responseDocument(for: error), version: version)
                        return
                    }

                    debugLog("\tXMLRPC done, took %f seconds.", -dateBeforeCall.timeIntervalSinceNow)

                    let responseData = try XMLRPCValueCoder.response(value: result, options: self.formatOptions)
                        .data(using: String.Encoding.utf8.rawValue) ?? Data()
                    self.writeResponse(XMLRPCHTTPResponse.methodResponse(responseData, version: version))
                } catch {
                    failure = Self.reason(of: error)
                }
            }
            if let raised {
                failure = raised.reason ?? "(null)"
            }
            if let failure {
                // What the method raised, over the values of the request: the
                // caller is answered it, the log is told the method and its length.
                NSLog("Warning: [N2XMLRPCConnection handleRequest:] %@ failed: %@", methodName ?? "(null)", LogText.shape(of: failure))
                writeDocument(XMLRPCRequestContract.fault(forFailedMethodName: methodName, reason: failure).document, version: version)
            }
        }
    }

    /// Calls the method the delegate publishes for `methodName` with `params`
    /// and answers what it returned. A request that cannot be carried out is
    /// reported in `error`, with a fault document as its description, and
    /// answers nil; so does a method that answers nothing.
    @objc(methodCall:params:error:)
    dynamic open func methodCall(_ methodName: String?, params: [Any]?, error: NSErrorPointer) -> Any? {
        guard let delegate else {
            return fail(XMLRPCRequestContract.fault(forUnknownMethodName: methodName ?? ""), error)
        }
        let target = delegate as AnyObject
        let published = delegate.selectorString?(forXMLRPCRequestMethodName: methodName ?? "")
        let (selectorString, isPublished) = XMLRPCDispatch.selector(
            forMethodName: methodName, published: published,
            respondsTo: { delegate.responds(to: NSSelectorFromString($0)) })
        let selector = NSSelectorFromString(selectorString)

        // Only a method the delegate publishes is callable. Dispatching to
        // whatever selector the delegate happened to respond to made every
        // inherited one-argument method reachable from a socket that asks for
        // no credentials: -isEqualTo: answered, -valueForKey: was invoked with
        // a dictionary as its key, and -performSelector: would have been
        // handed one as a SEL. A delegate that wants a name outside its own
        // list dispatched has to say so through -isSelectorAvailableToXMLRPC:.
        var allowed = isPublished
        if !allowed, let available = delegate.isSelectorAvailable?(toXMLRPC: selectorString) {
            allowed = available
        }
        guard allowed, delegate.responds(to: selector),
              let method = class_getInstanceMethod(object_getClass(target), selector),
              let call = XMLRPCMethodInvocation(method: method, selector: selector) else {
            return fail(XMLRPCRequestContract.fault(forUnknownMethodName: methodName ?? ""), error)
        }

        let params = XMLRPCDispatch.parameters(params)

        // One parameter too many used to walk off the end of the method
        // signature: the extra object went into the slot reserved for the
        // NSError**, and the error pointer then went one past the last
        // argument.
        if let fault = XMLRPCRequestContract.fault(forParameters: params, methodName: methodName ?? "",
                                                   acceptedCount: call.acceptedCount) {
            return fail(fault, error)
        }

        return call.invoke(on: target, parameters: params, error: error)
    }

    /// Reports a fault to the caller instead of raising. The in-process
    /// callers - the horos:// URL handler and the AppleScript bridge - pass no
    /// exception handler, so a raise there took the application down over a
    /// mistyped URL.
    private func fail(_ fault: XMLRPCFault, _ error: NSErrorPointer) -> Any? {
        NSLog("Warning: [N2XMLRPCConnection methodCall:] %@", fault.string)
        error?.pointee = NSError(domain: NSCocoaErrorDomain, code: fault.code,
                                 userInfo: [NSLocalizedDescriptionKey: fault.document])
        return nil
    }

    // MARK: Response

    /// A bare status line with the header fields a client needs to act on it,
    /// and no body: used for the responses that are not XML-RPC documents, such
    /// as the 401 that carries the authentication challenge.
    @objc(writeStatus:headers:version:)
    public func writeStatus(_ status: Int, headers: [String: String]?, version: String) {
        writeResponse(XMLRPCHTTPResponse.status(status, headers: headers ?? [:], version: version))
    }

    /// A response an XML-RPC client can read: the document in the body, with
    /// its length, under the 200 the specification asks for even when the
    /// document is a fault.
    private func writeDocument(_ document: String, version: String) {
        writeResponse(XMLRPCHTTPResponse.document(document, version: version))
    }

    /// The two selectors of the plugin SDK of Horos and OsiriX around a
    /// request already parsed by the caller: the request is handled as the
    /// bytes it is, and the response sent as -writeResponse: sends it, taking
    /// the reference the caller hands over.
    @objc(handleRequest:)
    public func legacyHandleRequest(_ request: CFHTTPMessage?) {
        guard let request, let serialized = CFHTTPMessageCopySerializedMessage(request)?.takeRetainedValue() else { return }
        handle(NSMutableData(data: serialized as Data))
    }

    @objc(writeAndReleaseResponse:)
    public func legacyWriteAndReleaseResponse(_ response: CFHTTPMessage?) {
        guard let response else { return }
        writeResponse(response)
        // The caller hands its reference over, as the selector's name says. The
        // parameter is a plain reference, not an Unmanaged one, which the
        // generated Objective-C interface would qualify with an ownership a
        // Core Foundation type does not take.
        Unmanaged.passUnretained(response).release()
    }

    /// Sends the response and closes once it has left.
    @objc(writeResponse:)
    dynamic open func writeResponse(_ response: CFHTTPMessage) {
        write(XMLRPCHTTPResponse.serialized(response))
        waitingToClose = true
    }

    private static func reason(of error: Error) -> String {
        if let coding = error as? XMLRPCCodingError {
            return coding.reason
        }
        return error.localizedDescription
    }
}

/// A call of one Objective-C method whose parameters and answer are objects,
/// with the NSError of the call last when its selector ends with `error:`:
/// the methods the XML-RPC interface publishes. A method of any other shape
/// is not called.
private struct XMLRPCMethodInvocation {
    private let implementation: IMP
    private let selector: Selector
    private let takesError: Bool
    private let returnsObject: Bool
    /// Object arguments before the error.
    let acceptedCount: Int

    private static let maximumParameters = 4

    init?(method: Method, selector: Selector) {
        let selectorString = NSStringFromSelector(selector)
        let argumentCount = Int(method_getNumberOfArguments(method))
        takesError = XMLRPCDispatch.takesError(selectorString)
        acceptedCount = XMLRPCDispatch.acceptedParameterCount(argumentCount: argumentCount, selector: selectorString)
        guard acceptedCount <= Self.maximumParameters else { return nil }

        func type(_ copy: UnsafeMutablePointer<CChar>) -> String {
            defer { free(copy) }
            return String(cString: copy)
        }
        // Qualifiers such as `r` (const) or `n` (in) precede the type itself.
        func stripped(_ encoding: String) -> String {
            String(encoding.drop(while: { "rnNoORV".contains($0) }))
        }
        for index in 2..<(2 + acceptedCount) {
            guard stripped(type(method_copyArgumentType(method, UInt32(index))!)).hasPrefix("@") else { return nil }
        }
        if takesError {
            guard stripped(type(method_copyArgumentType(method, UInt32(argumentCount - 1))!)).hasPrefix("^@") else { return nil }
        }
        let returnType = stripped(type(method_copyReturnType(method)))
        guard returnType.hasPrefix("@") || returnType == "v" else { return nil }
        returnsObject = returnType.hasPrefix("@")

        implementation = method_getImplementation(method)
        self.selector = selector
    }

    func invoke(on target: AnyObject, parameters: [Any], error: NSErrorPointer) -> Any? {
        // Missing parameters are nil, as the slots NSInvocation left empty.
        let arguments: [AnyObject?] = (0..<acceptedCount).map { $0 < parameters.count ? parameters[$0] as AnyObject : nil }
        let answer: Unmanaged<AnyObject>?
        switch (acceptedCount, takesError) {
        case (0, false):
            typealias F = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
            answer = unsafeBitCast(implementation, to: F.self)(target, selector)
        case (0, true):
            typealias F = @convention(c) (AnyObject, Selector, NSErrorPointer) -> Unmanaged<AnyObject>?
            answer = unsafeBitCast(implementation, to: F.self)(target, selector, error)
        case (1, false):
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?) -> Unmanaged<AnyObject>?
            answer = unsafeBitCast(implementation, to: F.self)(target, selector, arguments[0])
        case (1, true):
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, NSErrorPointer) -> Unmanaged<AnyObject>?
            answer = unsafeBitCast(implementation, to: F.self)(target, selector, arguments[0], error)
        case (2, false):
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Unmanaged<AnyObject>?
            answer = unsafeBitCast(implementation, to: F.self)(target, selector, arguments[0], arguments[1])
        case (2, true):
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, NSErrorPointer) -> Unmanaged<AnyObject>?
            answer = unsafeBitCast(implementation, to: F.self)(target, selector, arguments[0], arguments[1], error)
        case (3, false):
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?) -> Unmanaged<AnyObject>?
            answer = unsafeBitCast(implementation, to: F.self)(target, selector, arguments[0], arguments[1], arguments[2])
        case (3, true):
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?, NSErrorPointer) -> Unmanaged<AnyObject>?
            answer = unsafeBitCast(implementation, to: F.self)(target, selector, arguments[0], arguments[1], arguments[2], error)
        case (4, false):
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?, AnyObject?) -> Unmanaged<AnyObject>?
            answer = unsafeBitCast(implementation, to: F.self)(target, selector, arguments[0], arguments[1], arguments[2], arguments[3])
        default:
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?, AnyObject?, NSErrorPointer) -> Unmanaged<AnyObject>?
            answer = unsafeBitCast(implementation, to: F.self)(target, selector, arguments[0], arguments[1], arguments[2], arguments[3], error)
        }
        // A void method leaves the return register as it found it.
        return returnsObject ? answer?.takeUnretainedValue() : nil
    }
}
