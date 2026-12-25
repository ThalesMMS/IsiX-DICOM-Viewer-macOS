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
import Synchronization
import Testing
@testable import IsiXHTTPServer

/// The HTTP side of an XML-RPC exchange: when a request is complete, what
/// its body is, how a call is read and dispatched, and what the answers look
/// like on the wire. The connection that uses them is checked against the
/// former Objective-C one by tests/test-xmlrpc-connection-equivalence.py.
struct XMLRPCHTTPExchangeTests {

    private func request(_ text: String) -> XMLRPCHTTPRequest? {
        XMLRPCHTTPRequest(received: Data(text.utf8))
    }

    @Test func aRequestWaitsForItsHeader() {
        #expect(request("") == nil)
        #expect(request("POST / HTTP/1.1\r\nContent-Length: 4\r\n") == nil)
        #expect(request("POST / HTTP/1.1\r\nContent-Length: 4\r\n\r\n") != nil)
    }

    @Test func theBodyIsCompleteAtContentLength() throws {
        let partial = try #require(request("POST / HTTP/1.0\r\nContent-Length: 4\r\n\r\nab"))
        #expect(!partial.isComplete)
        #expect(partial.version == "HTTP/1.0")
        let whole = try #require(request("POST / HTTP/1.1\r\ncontent-length: 4\r\n\r\nabcdef"))
        #expect(whole.isComplete)
        #expect(whole.content == Data("abcd".utf8))
        #expect(whole.contentLengthField == "4")
    }

    @Test func contentLengthIsReadAsTheFormerConnectionReadIt() throws {
        // Without Content-Length the request is taken as it is.
        let bare = try #require(request("POST / HTTP/1.1\r\n\r\nabc"))
        #expect(bare.isComplete)
        #expect(bare.content == Data("abc".utf8))
        // A header without a body has none.
        let empty = try #require(request("POST / HTTP/1.1\r\nHost: x\r\n\r\n"))
        #expect(empty.isComplete)
        #expect(empty.content == nil)
        // -intValue: leading digits, and a negative length is never reached.
        let trailing = try #require(request("POST / HTTP/1.1\r\nContent-Length: 3xyz\r\n\r\nabcd"))
        #expect(trailing.isComplete)
        #expect(trailing.content == Data("abc".utf8))
        let negative = try #require(request("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\nabcd"))
        #expect(!negative.isComplete)
        #expect(negative.content == Data("abcd".utf8))
        let zero = try #require(request("POST / HTTP/1.1\r\nContent-Length: 0\r\n\r\nabcd"))
        #expect(zero.isComplete)
        #expect(zero.content == Data())
    }

    @Test func aRequestLineWithoutVersionIsAnsweredInHTTP11() throws {
        let garbage = try #require(request("garbage\r\n\r\n"))
        #expect(garbage.version == "HTTP/1.1")
    }

    @Test func answersAreSerialized() {
        let document = String(decoding: XMLRPCHTTPResponse.serialized(XMLRPCHTTPResponse.document("<x/>é", version: "HTTP/1.0")), as: UTF8.self)
        #expect(document.hasPrefix("HTTP/1.0 200 OK\r\n"))
        #expect(document.contains("Content-Type: text/xml; charset=utf-8\r\n"))
        #expect(document.contains("Content-Length: 6\r\n"))
        #expect(document.hasSuffix("\r\n\r\n<x/>é"))

        let method = String(decoding: XMLRPCHTTPResponse.serialized(XMLRPCHTTPResponse.methodResponse(Data("ab".utf8), version: "HTTP/1.1")), as: UTF8.self)
        #expect(method.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(!method.contains("Content-Type"))
        #expect(method.hasSuffix("Content-Length: 2\r\n\r\nab"))

        let challenge = String(decoding: XMLRPCHTTPResponse.serialized(
            XMLRPCHTTPResponse.status(401, headers: ["WWW-Authenticate": "Basic realm=\"x\""], version: "HTTP/1.1")), as: UTF8.self)
        #expect(challenge.hasPrefix("HTTP/1.1 401 Unauthorized\r\n"))
        // CFNetwork writes field names in its own case; clients read them in any.
        #expect(challenge.lowercased().contains("www-authenticate: basic realm=\"x\"\r\n"))
        #expect(challenge.hasSuffix("Content-Length: 0\r\n\r\n"))
    }

    @Test func theMethodCallIsRead() throws {
        let document = try XMLDocument(xmlString: "<methodCall><methodName>Echo</methodName><params>"
                                       + "<param><value><struct></struct></value></param><param><value>x</value></param>"
                                       + "</params></methodCall>", options: [])
        let call = try XMLRPCMethodCall.element(in: document)
        #expect(try XMLRPCMethodCall.methodName(of: call) == "Echo")
        let parameters = try XMLRPCMethodCall.parameters(of: call)
        #expect(parameters.count == 2)
        #expect(parameters[1] as? String == "x")
    }

    @Test func anUnreadableCallSaysWhy() throws {
        let none = try XMLDocument(xmlString: "<methodResponse/>", options: [])
        #expect(throws: XMLRPCCodingError(name: "NSGenericException", reason: "request contains 0 method calls")) {
            try XMLRPCMethodCall.element(in: none)
        }
        let unnamed = try XMLDocument(xmlString: "<methodCall><methodName>a</methodName><methodName>b</methodName></methodCall>", options: [])
        #expect(throws: XMLRPCCodingError(name: "NSGenericException", reason: "method call contains 2 method names")) {
            try XMLRPCMethodCall.methodName(of: XMLRPCMethodCall.element(in: unnamed))
        }
        let nilParameter = try XMLDocument(xmlString: "<methodCall><methodName>a</methodName><params>"
                                           + "<param><value><nil/></value></param></params></methodCall>", options: [])
        #expect(throws: XMLRPCCodingError(name: "NSInvalidArgumentException",
                                          reason: "*** -[__NSArrayM insertObject:atIndex:]: object cannot be nil")) {
            try XMLRPCMethodCall.parameters(of: XMLRPCMethodCall.element(in: nilParameter))
        }
    }

    /// What `body` answers on a thread with the stack a connection's has.
    private func onAConnectionsStack<T: Sendable>(_ body: @escaping @Sendable () -> T) -> T {
        let answer = Mutex<T?>(nil)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            let value = autoreleasepool { body() }
            answer.withLock { $0 = value }
            done.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        done.wait()
        return answer.withLock { $0! }
    }

    /// The parameter of a call whose document is `body`, or why there is none.
    private static func parameter(of body: String) -> String {
        do {
            let call = try XMLRPCMethodCall.element(in: XMLRPCRequestDocument.document(of: Data(body.utf8)))
            return "\(try XMLRPCMethodCall.parameters(of: call))".filter { !$0.isWhitespace }
        } catch let refusal as XMLRPCCodingError {
            return "refused: " + refusal.reason
        } catch {
            return "unreadable"
        }
    }

    private static func call(_ value: String) -> String {
        "<?xml version=\"1.0\"?><methodCall><methodName>Echo</methodName><params><param>\(value)</param></params></methodCall>"
    }

    private static func nested(_ levels: Int, _ open: String, _ close: String, _ innermost: String) -> String {
        call(String(repeating: open, count: levels) + innermost + String(repeating: close, count: levels))
    }

    /// Released or read, a document of thousands of levels takes the process down.
    @Test func aRequestNestedTooDeepIsRefusedBeforeItHasADocument() {
        let refusal = "refused: the request has more than 64 values one inside another"
        for (open, close) in [("<value>", "</value>"), ("<value><array><data>", "</data></array></value>"),
                              ("<value><struct><member><name>a</name>", "</member></struct></value>")] {
            for levels in [1000, 3000, 20000] {
                let body = Self.nested(levels, open, close, "<value>x</value>")
                #expect(onAConnectionsStack { Self.parameter(of: body) } == refusal, "\(levels) of \(open)")
            }
        }
    }

    @Test func sixtyFourArraysOrStructsAreRead() {
        let arrays = Self.nested(64, "<value><array><data>", "</data></array></value>", "<value><int>7</int></value>")
        let read = onAConnectionsStack { Self.parameter(of: arrays) }
        #expect(read.contains("7") && !read.hasPrefix("refused") && !read.hasPrefix("unreadable"))
        let structs = Self.nested(64, "<value><struct><member><name>a</name>", "</member></struct></value>", "<value><int>7</int></value>")
        #expect(onAConnectionsStack { Self.parameter(of: structs) }.filter { $0 == "a" }.count == 64)
        // One more is refused, where it is read and where it is written.
        let more = Self.nested(65, "<value><array><data>", "</data></array></value>", "<value><int>7</int></value>")
        #expect(Self.parameter(of: more).hasPrefix("refused"))
    }

    /// A plugin's answer, a value or a document.
    @Test func anAnswerNestedTooDeepFails() throws {
        func nested(_ levels: Int) -> NSArray { (1..<levels).reduce(NSArray(object: 7)) { inner, _ in NSArray(object: inner) } }
        let answer = try XMLRPCValueCoder.response(value: nested(64)) as String
        let value = try XMLRPCRequestDocument.document(of: Data(answer.utf8)).nodes(forXPath: "methodResponse/params/param/value").first
        #expect(try XMLRPCValueCoder.parse(value) == nested(64))
        let refused = XMLRPCCodingError(name: "NSGenericException",
                                        reason: "a value has more than 64 arrays and structs one inside another")
        #expect(throws: refused) { try XMLRPCValueCoder.format(nested(65)) }
        #expect(throws: refused) { try XMLRPCValueCoder.format((1...70).reduce(NSDictionary()) { inner, _ in ["a": inner] }) }
        let itself = NSMutableArray()
        itself.add(itself)
        defer { itself.removeAllObjects() }
        #expect(throws: refused) { try XMLRPCValueCoder.format(itself) }
        let document = try XMLDocument(xmlString: String(repeating: "<value>", count: 300) + String(repeating: "</value>", count: 300), options: [])
        #expect(throws: refused) { try XMLRPCValueCoder.parse(document.rootElement()) }
    }

    /// A document type would put a file of this Mac, or gigabytes, in the name
    /// of the method, which the fault quotes.
    @Test func aRequestWithADocumentTypeIsRefused() throws {
        let secret = FileManager.default.temporaryDirectory.appendingPathComponent("xmlrpc-\(UUID().uuidString).txt")
        try "SECRET".write(to: secret, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: secret) }
        let call = "<methodCall><methodName>&x;</methodName><params/></methodCall>"
        let plain = call.replacingOccurrences(of: "&x;", with: "Echo")
        // Ten references a level: 10 to the 12th characters if it were expanded.
        let levels = (1...12).map { "<!ENTITY e\($0) \"\(String(repeating: "&e\($0 - 1);", count: 10))\">" }.joined()
        let external = "<?xml version=\"1.0\"?><!DOCTYPE m [<!ENTITY x SYSTEM \"\(secret.absoluteString)\">]>" + call
        let requests: [(String, Data?)] = [
            ("external", external.data(using: .utf8)),
            ("external in UTF-16", external.data(using: .utf16)),
            ("external subset", "<!DOCTYPE m SYSTEM \"\(secret.absoluteString)\">\(plain)".data(using: .utf8)),
            ("parameter", "<!DOCTYPE m [<!ENTITY % p SYSTEM \"\(secret.absoluteString)\"> %p;]>\(plain)".data(using: .utf8)),
            ("parameter that declares", "<!DOCTYPE m [<!ENTITY % p \"<!ENTITY x 'y'>\"> %p;]>\(call)".data(using: .utf8)),
            ("empty", "<!DOCTYPE methodCall>\(plain)".data(using: .utf8)),
            ("nested", "<!DOCTYPE m [<!ENTITY e0 \"0123456789\">\(levels)<!ENTITY x \"&e12;\">]>\(call)".data(using: .utf8)),
            ("nested in UTF-16", "<!DOCTYPE m [<!ENTITY e0 \"0123456789\">\(levels)<!ENTITY x \"&e12;\">]>\(call)".data(using: .utf16)),
        ]
        for (name, body) in requests {
            #expect(throws: XMLRPCCodingError(name: "NSGenericException", reason: "the request has a document type declaration (DOCTYPE), which XML-RPC does not have"), "\(name)") {
                try XMLRPCRequestDocument.document(of: #require(body))
            }
        }
    }

    @Test func aRequestWithoutADocumentTypeIsReadAsItWas() throws {
        let text = "é João &amp; &lt;b&gt; &#233; &#x1FA7B; &quot;&apos;"
        let call = "<methodCall><methodName>Echo</methodName><params><param><value><string>\(text)</string></value></param></params></methodCall>"
        for body in [Data(call.utf8), Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + call).utf8), try #require(call.data(using: .utf16))] {
            let element = try XMLRPCMethodCall.element(in: XMLRPCRequestDocument.document(of: body))
            #expect(try XMLRPCMethodCall.methodName(of: element) == "Echo")
            #expect(try XMLRPCMethodCall.parameters(of: element) == ["é João & <b> é 🩻 \"'" as NSString])
        }
    }

    /// The parser's own errors are the ones a document always gave.
    @Test func aBodyThatIsNotXMLFailsAsItDid() throws {
        for body in ["not xml", "", "<methodCall><methodName>Ec", "<methodCall/> more", "<a>&nope;</a>", "<x:a/>", "<a>\u{0C}</a>"] {
            var reasons: [String] = []
            for read in [{ try XMLDocument(data: $0, options: []) }, XMLRPCRequestDocument.document] as [(Data) throws -> XMLDocument] {
                do {
                    _ = try read(Data(body.utf8))
                    reasons.append("read")
                } catch {
                    #expect(!(error is XMLRPCCodingError))
                    reasons.append(error.localizedDescription)
                }
            }
            #expect(reasons[0] == reasons[1] && reasons[0] != "read", "\(body)")
        }
    }

    @Test func onlyAPublishedSelectorIsCalledWithoutTheDelegatesSay() {
        let published = XMLRPCDispatch.selector(forMethodName: "displaystudy", published: "DisplayStudy:error:",
                                                respondsTo: { _ in false })
        #expect(published.selector == "DisplayStudy:error:" && published.isPublished)
        let withError = XMLRPCDispatch.selector(forMethodName: "isEqualTo", published: nil,
                                                respondsTo: { $0 == "isEqualTo:error:" })
        #expect(withError.selector == "isEqualTo:error:" && !withError.isPublished)
        let plain = XMLRPCDispatch.selector(forMethodName: "isEqualTo", published: nil, respondsTo: { _ in false })
        #expect(plain.selector == "isEqualTo:" && !plain.isPublished)
    }

    @Test func theParametersFitTheSelector() {
        #expect(XMLRPCDispatch.acceptedParameterCount(argumentCount: 4, selector: "DisplayStudy:error:") == 1)
        #expect(XMLRPCDispatch.acceptedParameterCount(argumentCount: 3, selector: "isEqualTo:") == 1)
        #expect(XMLRPCDispatch.acceptedParameterCount(argumentCount: 2, selector: "a:error:") == 0)
        #expect(XMLRPCDispatch.parameters(nil).count == 1)
        #expect(XMLRPCDispatch.parameters([]).first is NSDictionary)
        #expect(XMLRPCDispatch.parameters(["a", "b"]).count == 2)
    }
}
