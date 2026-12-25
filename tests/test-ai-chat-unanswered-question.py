#!/usr/bin/env python3
"""A question the server never answered is asked once when it is tried again.

The question entered the conversation before the request, and stayed there when
the server could not be reached or the user stopped the answer. Try again added
it once more: two messages of the user in a row, which some models refuse, and
the conversation was refused with every message after that.

The bundled chat talks to a stand-in of the server that refuses, does not answer,
asks for a tool or answers, and keeps the messages it received.
"""
import ai_chat_probe

ai_chat_probe.run(r'''
import Foundation

/// The server: what it does with each request, in order, and what it was sent.
final class Server: URLProtocol {
    enum Step { case refuse, wait, tool, answer }
    static var steps: [Step] = []
    static var received: [[String]] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        if let stream = request.httpBodyStream {
            stream.open()
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[0..<count]) }
            stream.close()
        }
        let sent = try! JSONValue.parse(String(decoding: body, as: UTF8.self))
        Self.received.append((sent["messages"]?.arrayValue ?? []).map { message in
            let role = message["role"]?.stringValue ?? "?"
            return role == "user" ? "user: " + (message["content"]?.stringValue ?? "") : role
        })
        let reply: String
        switch Self.steps.removeFirst() {
        case .refuse:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        case .wait: return
        case .tool: reply = #"{"choices":[{"message":{"tool_calls":[{"id":"t1","function":{"name":"list_albums","arguments":"{}"}}]}}]}"#
        case .answer: reply = #"{"choices":[{"message":{"content":"ok"}}]}"#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct Probe {
    @MainActor static func main() async throws {
        let sessions = URLSessionConfiguration.ephemeral
        sessions.protocolClasses = [Server.self]
        let session = URLSession(configuration: sessions)
        let agent = ChatAgent(toolbox: StudyToolbox(database: try MirrorStudyDatabase(source: Host())), configuration: LLMConfiguration(
            baseURL: "http://localhost:1/v1", model: "fixture", apiKey: "", temperature: nil, timeout: 20))
        agent.makeClient = { OpenAIClient(configuration: $0, session: session) }

        /// Sends the text; whether it was answered.
        func send(_ text: String, _ steps: [Server.Step], stopping: Bool = false) async -> Bool {
            Server.steps = steps
            let before = Server.received.count
            let task = Task { try await agent.send(text) }
            if stopping {
                while Server.received.count < before + steps.count { try? await Task.sleep(nanoseconds: 5_000_000) }
                task.cancel()
            }
            if case .success = await task.result { return true }
            return false
        }
        func expect(_ messages: [String], _ what: String) {
            check(Server.received.last == messages, "\(what), the server gets \(Server.received.last ?? [])")
        }

        for _ in 0..<2 { let sent = await send("first", [.refuse]); check(!sent, "a refused request was answered") }
        var sent = await send("first", [.answer])
        check(sent, "the first question was not answered")
        expect(["system", "user: first"], "after two refusals")

        sent = await send("second", [.wait], stopping: true)
        check(!sent, "a stopped request was answered")
        // Stopped before the request leaves, too.
        let early = Task { try await agent.send("second") }
        early.cancel()
        _ = await early.result
        sent = await send("second", [.answer])
        expect(["system", "user: first", "assistant", "user: second"], "after Stop")

        // After a tool ran, the turn is closed and its question stays.
        sent = await send("third", [.tool, .refuse])
        check(!sent && agent.messages.last?.content == "(interrupted)" && agent.messages.last?.role == .assistant,
              "a turn that failed after a tool ends with \(agent.messages.last?.content ?? "nothing")")
        sent = await send("fourth", [.refuse])
        sent = await send("fourth", [.answer])
        expect(["system", "user: first", "assistant", "user: second", "assistant", "user: third", "assistant", "tool", "assistant", "user: fourth"],
               "after a failure in the middle of a turn")
        finish()
    }
}
''')
print('PASS: a question that failed or was stopped before an answer is sent once when it is tried again')
