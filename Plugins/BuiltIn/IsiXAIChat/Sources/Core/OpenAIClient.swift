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

struct ToolCall: Equatable {
    var id: String
    var name: String
    /// JSON text exactly as the model produced it.
    var arguments: String
}

struct ChatMessage: Equatable {
    enum Role: String { case system, user, assistant, tool }

    var role: Role
    var content: String?
    var toolCalls: [ToolCall] = []
    var toolCallID: String?

    static func system(_ text: String) -> ChatMessage { ChatMessage(role: .system, content: text) }
    static func user(_ text: String) -> ChatMessage { ChatMessage(role: .user, content: text) }
    static func tool(id: String, content: String) -> ChatMessage { ChatMessage(role: .tool, content: content, toolCallID: id) }

    var json: JSONValue {
        var object: [String: JSONValue] = ["role": .string(role.rawValue)]
        object["content"] = .string(content ?? "")
        if !toolCalls.isEmpty {
            object["tool_calls"] = .array(toolCalls.map { call in
                ["id": .string(call.id), "type": "function",
                 "function": ["name": .string(call.name), "arguments": .string(call.arguments)]]
            })
        }
        if let toolCallID { object["tool_call_id"] = .string(toolCallID) }
        return .object(object)
    }
}

struct LLMConfiguration: Equatable {
    var baseURL: String
    var model: String
    var apiKey: String
    var temperature: Double?
    /// Sends `chat_template_kwargs.enable_thinking = false`, understood by Qwen templates on sglang and vLLM.
    var disableThinking: Bool = false
    var timeout: TimeInterval = 300
    /// Tokens the model accepts per request (prompt and answer). Sets how much history is kept.
    var contextWindow: Int = LLMConfiguration.defaultContextWindow

    static let defaultContextWindow = 32_768

    var isComplete: Bool {
        !baseURL.trimmingCharacters(in: .whitespaces).isEmpty && !model.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

enum LLMError: LocalizedError {
    case notConfigured
    case invalidURL(String)
    case insecureURL(String)
    case redirect
    case http(status: Int, body: String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return L10n.format("The LLM endpoint is not configured. Open %@ Settings and fill in the endpoint URL and model.", ProductName.current)
        case .invalidURL(let url):
            return L10n.format("Invalid endpoint URL: %@. Use https:// with a host, e.g. https://llm.example.org/v1, or http:// for a server on this Mac, e.g. http://localhost:8000/v1.", url)
        case .insecureURL(let url):
            return L10n.format("The endpoint %@ uses http://, which would send your messages and the study data unencrypted. Use https://. Only a server on this Mac (localhost, 127.0.0.1 or ::1) may be reached with http://.", url)
        case .redirect:
            return L10n.string("The server requested a redirect. No data was forwarded. Enter the direct endpoint URL in Settings.")
        case .http(let status, let body):
            return L10n.format("The LLM endpoint answered HTTP %ld: %@", status, body)
        case .invalidResponse(let detail):
            return L10n.format("Unexpected response from the LLM endpoint: %@", detail)
        }
    }
}

struct ModelInfo: Equatable {
    var id: String
    /// Context length, for servers that report it (`max_model_len` in vLLM, `context_length` in OpenRouter).
    var contextWindow: Int?
}

/// Even a different path on the same server may route to a different provider.
private final class DirectEndpointOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Minimal client for the OpenAI-compatible `/chat/completions` and `/models` endpoints.
final class OpenAIClient {
    let configuration: LLMConfiguration
    private let session: URLSession

    init(configuration: LLMConfiguration, session: URLSession? = nil) {
        self.configuration = configuration
        if let session {
            self.session = session
        } else {
            let sessionConfiguration = URLSessionConfiguration.ephemeral
            sessionConfiguration.timeoutIntervalForRequest = configuration.timeout
            sessionConfiguration.timeoutIntervalForResource = configuration.timeout * 2
            self.session = URLSession(configuration: sessionConfiguration)
        }
    }

    // MARK: Endpoints

    /// Accepts `https://host/v1`, `https://host/v1/` or the full `.../chat/completions` URL.
    /// A bare host gets `/v1`, which is where every common server puts the API.
    ///
    /// Every request and the Settings check go through here, so this is where plain HTTP is
    /// refused: the messages and the study data the tools read would cross the network in clear
    /// text. A loopback host is the one exception, because the connection never leaves the Mac.
    static func endpoint(base: String, path: String) throws -> URL {
        var text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["/chat/completions", "/completions", "/models"] where text.hasSuffix(suffix) {
            text.removeLast(suffix.count)
        }
        while text.hasSuffix("/") { text.removeLast() }
        guard var components = URLComponents(string: text), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty else {
            throw LLMError.invalidURL(base)
        }
        if scheme == "http" && !isLoopback(host: host) {
            throw LLMError.insecureURL(base.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if components.path.isEmpty { components.path = "/v1" }
        components.path += path
        guard let url = components.url else { throw LLMError.invalidURL(base) }
        return url
    }

    /// The hosts that name this Mac itself: `localhost`, `127.0.0.1` and `::1` (written `[::1]` in a URL).
    static func isLoopback(host: String) -> Bool {
        let bare = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return bare == "localhost" || bare == "127.0.0.1" || bare == "::1"
    }

    private func request(path: String, body: JSONValue?) throws -> URLRequest {
        let url = try Self.endpoint(base: configuration.baseURL, path: path)
        var request = URLRequest(url: url, timeoutInterval: configuration.timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let key = configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(body.serialized().utf8)
        }
        return request
    }

    private func perform(_ request: URLRequest) async throws -> JSONValue {
        let (data, response) = try await session.data(for: request, delegate: DirectEndpointOnly())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (300..<400).contains(status) { throw LLMError.redirect }
        let text = String(decoding: data, as: UTF8.self)
        guard (200..<300).contains(status) else {
            throw LLMError.http(status: status, body: String(text.prefix(600)))
        }
        do {
            return try JSONValue.parse(text)
        } catch {
            throw LLMError.invalidResponse(String(text.prefix(300)))
        }
    }

    // MARK: API

    func listModels() async throws -> [ModelInfo] {
        let response = try await perform(try request(path: "/models", body: nil))
        return (response["data"]?.arrayValue ?? []).compactMap { entry in
            entry["id"]?.stringValue.map { id in
                let length = entry["max_model_len"] ?? entry["context_length"] ?? entry["context_window"] ?? entry["max_context_length"]
                return ModelInfo(id: id, contextWindow: length?.intValue.flatMap { $0 > 0 ? $0 : nil })
            }
        }.sorted { $0.id < $1.id }
    }

    func complete(messages: [ChatMessage], tools: [JSONValue]) async throws -> ChatMessage {
        guard configuration.isComplete else { throw LLMError.notConfigured }
        var body: [String: JSONValue] = [
            "model": .string(configuration.model.trimmingCharacters(in: .whitespaces)),
            "messages": .array(messages.map(\.json)),
            "stream": false,
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools)
            body["tool_choice"] = "auto"
        }
        if let temperature = configuration.temperature { body["temperature"] = .number(temperature) }
        if configuration.disableThinking { body["chat_template_kwargs"] = ["enable_thinking": false] }

        let response = try await perform(try request(path: "/chat/completions", body: .object(body)))
        guard let message = response["choices"]?.arrayValue?.first?["message"] else {
            if let error = response["error"] {
                throw LLMError.invalidResponse(error["message"]?.stringValue ?? error.serialized())
            }
            throw LLMError.invalidResponse(String(response.serialized().prefix(300)))
        }
        return Self.parseAssistantMessage(message)
    }

    // MARK: Response parsing

    static func parseAssistantMessage(_ message: JSONValue) -> ChatMessage {
        var content = message["content"]?.stringValue ?? ""
        var calls: [ToolCall] = []
        for (index, call) in (message["tool_calls"]?.arrayValue ?? []).enumerated() {
            guard let function = call["function"], let name = function["name"]?.stringValue else { continue }
            // Some servers send the arguments as an object instead of a JSON string.
            let arguments: String
            switch function["arguments"] {
            case .string(let text)?: arguments = text
            case let value?: arguments = value.serialized()
            case nil: arguments = "{}"
            }
            calls.append(ToolCall(id: call["id"]?.stringValue ?? "call_\(index)", name: name, arguments: arguments))
        }
        content = stripThinking(content)
        if calls.isEmpty {
            let recovered = extractInlineToolCalls(content)
            calls = recovered.calls
            content = recovered.remainder
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return ChatMessage(role: .assistant, content: trimmed.isEmpty ? nil : trimmed, toolCalls: calls)
    }

    /// Removes `<think>…</think>` blocks that some servers leave in the content.
    static func stripThinking(_ text: String) -> String {
        var result = text
        while let start = result.range(of: "<think>") {
            if let end = result.range(of: "</think>", range: start.upperBound..<result.endIndex) {
                result.removeSubrange(start.lowerBound..<end.upperBound)
            } else {
                result.removeSubrange(start.lowerBound..<result.endIndex)
            }
        }
        // A server that strips the opening tag leaves only the closing one.
        if let end = result.range(of: "</think>") {
            result.removeSubrange(result.startIndex..<end.upperBound)
        }
        return result
    }

    /// Servers without a tool-call parser return Hermes/Qwen style `<tool_call>{json}</tool_call>` text.
    static func extractInlineToolCalls(_ text: String) -> (calls: [ToolCall], remainder: String) {
        var calls: [ToolCall] = []
        var remainder = text
        while let start = remainder.range(of: "<tool_call>") {
            let end = remainder.range(of: "</tool_call>", range: start.upperBound..<remainder.endIndex)
            let body = String(remainder[start.upperBound..<(end?.lowerBound ?? remainder.endIndex)])
            remainder.removeSubrange(start.lowerBound..<(end?.upperBound ?? remainder.endIndex))
            guard let json = try? JSONValue.parse(body.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let name = json["name"]?.stringValue else { continue }
            let arguments: String
            switch json["arguments"] ?? json["parameters"] {
            case .string(let text)?: arguments = text
            case let value?: arguments = value.serialized()
            case nil: arguments = "{}"
            }
            calls.append(ToolCall(id: "inline_\(calls.count)_\(UUID().uuidString.prefix(8))", name: name, arguments: arguments))
        }
        return (calls, remainder)
    }
}
