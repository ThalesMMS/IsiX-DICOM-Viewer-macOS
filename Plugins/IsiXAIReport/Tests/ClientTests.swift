// Copyright (c) 2026 Thales Matheus M Santos. LGPL-3.0-only.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// No network, secrets, patient data or paid API calls are used by these tests.
enum ClientTests {
    static func run() async throws {
        try testMultipart()
        try await testHappyPath()
        try await testNullableLocation()
        for scenario in [Scenario.incomplete, .failed, .remoteCancelled, .errorField, .refusal, .noInterpreter, .invalidBox,
                         .wrongVolume, .extraKey, .missingNullableLocation, .malformedResponse] {
            try await testRejectedOutput(scenario)
        }
        try await testCleanupContinuesAfterFailure()
        try await testCancellation()
        try await testCancelledCleanupContinuesAfterFailure()
        try await testFailedCreationIsNotRetried()
        print("ClientTests: multipart, strict output, terminal states, cancellation and independent cleanup passed")
    }

    private static let volume = CTVolumeDescriptor(
        volumeID: "test-volume", columns: 10, rows: 8, slices: 6,
        spacing: [0.8, 0.8, 2],
        voxelToRAS: [-0.8, 0, 0, 0, 0, -0.8, 0, 0, 0, 0, -2, 0, 0, 0, 0, 1],
        windowCenter: 40, windowWidth: 400)

    private static func fixtureDocument(location: AIReportLocation? = .init(z: 2, x: 2, y: 2, w: 3, h: 3),
                                         volumeID: String = "test-volume") -> AIReportDocument {
        AIReportDocument(schemaVersion: 1, volumeID: volumeID,
                         technique: "Fixture sintética; não é um caso clínico.", coverage: "Fixture.",
                         checklist: [.init(system: "Teste", status: "abnormal", note: "Fixture.")],
                         findings: [.init(id: "finding-1", severity: 2, title: "Achado sintético",
                                          description: "Somente teste.", confidence: "low", location: location)],
                         impression: ["Fixture sintética."], limitations: "Sem imagens clínicas.",
                         inspection: .init(reviewedSlices: [2], windows: ["soft tissue"], mprUsed: false, notes: "Fixture."))
    }

    private enum Scenario: String, Sendable {
        case success, nullLocation, incomplete, failed, remoteCancelled, errorField, refusal, noInterpreter, invalidBox, wrongVolume,
             extraKey, missingNullableLocation, malformedResponse,
             cleanupFailure, waiting, cancelCleanupFailure, creationFailure
    }

    private static func testMultipart() throws {
        let fixture = try makeFile()
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
        let body = try OpenAIReportClient.makeMultipartBody(fileURL: fixture,
                                                          deadline: ProcessInfo.processInfo.systemUptime + 10)
        defer { try? FileManager.default.removeItem(at: body.directory) }
        let data = try Data(contentsOf: body.file)
        let text = String(decoding: data, as: UTF8.self)
        try require(text.contains("name=\"purpose\"\r\n\r\nuser_data\r\n"), "Missing upload purpose")
        try require(text.contains("name=\"expires_after[seconds]\"\r\n\r\n3600\r\n"), "Missing one-hour expiry")
        try require(text.contains("name=\"expires_after[anchor]\"\r\n\r\ncreated_at\r\n"), "Missing expiry anchor")
        try require(text.contains("filename=\"volume.nii.gz\""), "Upload filename must be generic")
        try require(!text.contains(fixture.lastPathComponent), "Source filename leaked into upload")
        try require(!text.contains("test-key"), "Credential appeared in multipart body")
        try require(text.hasSuffix("--\(body.boundary)--\r\n"), "Multipart closing boundary is missing")
        let source = try Data(contentsOf: fixture)
        try require(data.range(of: source) != nil, "Multipart changed volume bytes")
        let attributes = try FileManager.default.attributesOfItem(atPath: body.file.path)
        try require((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "Multipart permissions are too broad")
    }

    private static func testHappyPath() async throws {
        let setup = try prepare(.success)
        defer { setup.finish() }
        let result = try await analyze(setup)
        try require(result.document == fixtureDocument(), "Decoded report differs from fixture")
        try require(result.inputTokens == 123 && result.outputTokens == 45, "Token counts were not parsed")
        try require(result.codeInterpreterCalls == 1 && result.cleanupWarnings.isEmpty, "Interpreter or cleanup count is wrong")
        let requests = MockURLProtocol.router.requests
        try require(requests.allSatisfy { $0.url?.scheme == "https" && $0.url?.host == "api.openai.com" }, "Unexpected endpoint")
        try require(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer test-key" }, "Authorization missing")
        let container = try body(of: request("POST", "/v1/containers", in: requests))
        try require(container["memory_limit"] as? String == "4g", "Container memory is incorrect")
        try require(container["file_ids"] as? [String] == ["file_test"], "Container does not reference uploaded volume")
        let networkPolicy = container["network_policy"] as? [String: Any]
        try require(networkPolicy?["type"] as? String == "disabled", "Container networking must be disabled")
        let expires = container["expires_after"] as? [String: Any]
        try require(expires?["minutes"] as? Int == 20 && expires?["anchor"] as? String == "last_active_at", "Container expiry is incorrect")
        let response = try body(of: request("POST", "/v1/responses", in: requests))
        try require(response["background"] as? Bool == true && response["store"] as? Bool == true, "Background persistence is missing")
        try require(response["tool_choice"] as? String == "required", "Image analysis tool must be required")
        let tools = response["tools"] as? [[String: Any]]
        try require(tools?.count == 1 && tools?.first?["type"] as? String == "code_interpreter" &&
                    tools?.first?["container"] as? String == "cntr_test", "Wrong interpreter container")
        let text = response["text"] as? [String: Any]
        let format = text?["format"] as? [String: Any]
        try require(format?["strict"] as? Bool == true && format?["type"] as? String == "json_schema", "Strict schema missing")
        let schema = format?["schema"] as? [String: Any]
        try require(schema?["additionalProperties"] as? Bool == false, "Schema allows additional properties")
        let properties = schema?["properties"] as? [String: Any]
        let volumeID = properties?["volumeID"] as? [String: Any]
        try require(volumeID?["enum"] as? [String] == [volume.volumeID], "Schema must bind the exact volume")
        let input = response["input"] as? String ?? ""
        try require(input.contains("test-volume") && !input.contains("test-key"), "Input descriptor or key isolation failed")
        try assertAllDeletes(requests)
        try require(!requests.contains { $0.url?.path.hasSuffix("/cancel") == true }, "Completed jobs must not be cancelled")
    }

    private static func testRejectedOutput(_ scenario: Scenario) async throws {
        let setup = try prepare(scenario)
        defer { setup.finish() }
        var failure: (any Error)?
        do { _ = try await analyze(setup) } catch { failure = error }
        try require(failure != nil, "Rejected-output scenario \(scenario.rawValue) was accepted")
        try assertAllDeletes(MockURLProtocol.router.requests)
        if scenario == .malformedResponse {
            _ = try request("POST", "/v1/responses/resp_test/cancel", in: MockURLProtocol.router.requests)
        }
    }

    private static func testNullableLocation() async throws {
        let setup = try prepare(.nullLocation)
        defer { setup.finish() }
        let result = try await analyze(setup)
        try require(result.document.findings.first?.location == nil, "Explicit nullable location was rejected or invented")
        try assertAllDeletes(MockURLProtocol.router.requests)
    }

    private static func testCleanupContinuesAfterFailure() async throws {
        let setup = try prepare(.cleanupFailure)
        defer { setup.finish() }
        let result = try await analyze(setup)
        try require(result.cleanupWarnings.count == 1 && result.cleanupWarnings[0].contains("container"), "Cleanup failure was not surfaced")
        try assertAllDeletes(MockURLProtocol.router.requests)
    }

    private static func testCancellation() async throws {
        let setup = try prepare(.waiting, pollInterval: 0.02)
        defer { setup.finish() }
        let task = Task { try await analyze(setup) }
        try await waitForPoll()
        task.cancel()
        var cancelled = false
        do { _ = try await task.value }
        catch { cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled }
        try require(cancelled, "Cancellation did not propagate")
        let requests = MockURLProtocol.router.requests
        _ = try request("POST", "/v1/responses/resp_test/cancel", in: requests)
        try assertAllDeletes(requests)
    }

    private static func testCancelledCleanupContinuesAfterFailure() async throws {
        let setup = try prepare(.cancelCleanupFailure, pollInterval: 0.02)
        defer { setup.finish() }
        let task = Task { try await analyze(setup) }
        try await waitForPoll()
        task.cancel()
        var message = ""
        do { _ = try await task.value } catch { message = error.localizedDescription }
        try require(message.contains("cancelada") && message.contains("cancelamento remoto"), "Cancellation and cleanup warning were not both preserved")
        try assertAllDeletes(MockURLProtocol.router.requests)
    }

    private static func testFailedCreationIsNotRetried() async throws {
        let setup = try prepare(.creationFailure)
        defer { setup.finish() }
        var failed = false
        do { _ = try await analyze(setup) } catch { failed = true }
        let requests = MockURLProtocol.router.requests
        try require(failed, "HTTP failure was accepted")
        try require(requests.filter { $0.httpMethod == "POST" && $0.url?.path == "/v1/responses" }.count == 1,
                    "POST creation was retried")
        _ = try request("DELETE", "/v1/containers/cntr_test", in: requests)
        _ = try request("DELETE", "/v1/files/file_test", in: requests)
    }

    private struct Setup: Sendable {
        let client: OpenAIReportClient
        let session: URLSession
        let file: URL
        func finish() {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
    }

    private static func prepare(_ scenario: Scenario, pollInterval: TimeInterval = 0.01) throws -> Setup {
        let response = try completedResponse(scenario)
        MockURLProtocol.router.configure { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            switch (method, path) {
            case ("POST", "/v1/files"):
                return .json(#"{"id":"file_test"}"#)
            case ("POST", "/v1/containers"):
                return .json(#"{"id":"cntr_test"}"#)
            case ("POST", "/v1/responses"):
                if scenario == .creationFailure { return .json("{}", status: 500) }
                if scenario == .malformedResponse { return .json(#"{"id":"resp_test","status":7}"#) }
                return .json(#"{"id":"resp_test","status":"queued"}"#)
            case ("GET", "/v1/responses/resp_test"):
                if scenario == .waiting || scenario == .cancelCleanupFailure {
                    return .json(#"{"id":"resp_test","status":"in_progress"}"#)
                }
                return MockReply(status: 200, data: response)
            case ("POST", "/v1/responses/resp_test/cancel"):
                return .json(#"{"id":"resp_test","status":"cancelled"}"#,
                             status: scenario == .cancelCleanupFailure ? 500 : 200)
            case ("DELETE", "/v1/containers/cntr_test"):
                return .json("{}", status: scenario == .cleanupFailure ? 500 : 200)
            case ("DELETE", "/v1/responses/resp_test"), ("DELETE", "/v1/files/file_test"):
                return .json("{}")
            default:
                return .json("{}", status: 418)
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        return Setup(client: OpenAIReportClient(session: session, pollInterval: pollInterval), session: session, file: try makeFile())
    }

    private static func analyze(_ setup: Setup) async throws -> AIReportRun {
        try await setup.client.analyze(fileURL: setup.file, volume: volume, clinicalContext: "Fixture sintética.",
                                       apiKey: "test-key", configuration: AIReportConfiguration(), progress: { _ in })
    }

    private static func completedResponse(_ scenario: Scenario) throws -> Data {
        let document: AIReportDocument
        if scenario == .invalidBox {
            document = fixtureDocument(location: .init(z: 2, x: 8, y: 2, w: 3, h: 3))
        } else if scenario == .wrongVolume {
            document = fixtureDocument(volumeID: "another-volume")
        } else {
            document = fixtureDocument()
        }
        var report = try JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as! [String: Any]
        if scenario == .extraKey { report["unexpected"] = "must reject" }
        if scenario == .missingNullableLocation {
            var findings = report["findings"] as! [[String: Any]]
            findings[0].removeValue(forKey: "location")
            report["findings"] = findings
        }
        if scenario == .nullLocation {
            var findings = report["findings"] as! [[String: Any]]
            findings[0]["location"] = NSNull()
            report["findings"] = findings
        }
        let reportText = String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self)
        var output: [[String: Any]] = []
        if scenario != .noInterpreter {
            output.append(["type": "code_interpreter_call", "id": "ci_test", "status": "completed"])
        }
        let content: [[String: Any]] = scenario == .refusal ?
            [["type": "refusal", "refusal": "Fixture de recusa."]] : [["type": "output_text", "text": reportText]]
        output.append(["type": "message", "id": "msg_test", "status": "completed", "role": "assistant", "content": content])
        let status: String
        switch scenario {
        case .incomplete: status = "incomplete"
        case .failed: status = "failed"
        case .remoteCancelled: status = "cancelled"
        default: status = "completed"
        }
        var response: [String: Any] = [
            "id": "resp_test", "status": status,
            "model": "test-model", "output": output, "usage": ["input_tokens": 123, "output_tokens": 45]
        ]
        if scenario == .errorField { response["error"] = ["code": "server_error"] }
        return try JSONSerialization.data(withJSONObject: response)
    }

    private static func waitForPoll() async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !MockURLProtocol.router.requests.contains(where: { $0.httpMethod == "GET" && $0.url?.path == "/v1/responses/resp_test" }) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw AIReportError("Mock did not reach polling") }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private static func makeFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("isix-client-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = directory.appendingPathComponent("private-source-name.nii.gz")
        // Transport fixture only: no image decoding occurs inside this client.
        try Data("synthetic-fixture-only\u{0}\u{1}\u{2}".utf8).write(to: file)
        return file
    }

    private static func body(of request: URLRequest) throws -> [String: Any] {
        guard let body = request.httpBody,
              let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw AIReportError("Expected JSON request body")
        }
        return object
    }

    private static func request(_ method: String, _ path: String, in requests: [URLRequest]) throws -> URLRequest {
        guard let value = requests.first(where: { $0.httpMethod == method && $0.url?.path == path }) else {
            throw AIReportError("Missing request \(method) \(path)")
        }
        return value
    }

    private static func assertAllDeletes(_ requests: [URLRequest]) throws {
        _ = try request("DELETE", "/v1/responses/resp_test", in: requests)
        _ = try request("DELETE", "/v1/containers/cntr_test", in: requests)
        _ = try request("DELETE", "/v1/files/file_test", in: requests)
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw AIReportError("Client test failed: \(message)") }
    }
}

private struct MockReply: Sendable {
    let status: Int
    let data: Data
    static func json(_ text: String, status: Int = 200) -> MockReply {
        MockReply(status: status, data: Data(text.utf8))
    }
}

/// Lock-protected rather than actor-isolated because URLProtocol callbacks are
/// synchronous and Foundation decides their queue.
private final class MockRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (URLRequest) -> MockReply)?
    private var recorded: [URLRequest] = []

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func configure(_ handler: @escaping @Sendable (URLRequest) -> MockReply) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
        recorded = []
    }

    func reply(to request: URLRequest) -> MockReply {
        lock.lock()
        recorded.append(request)
        let handler = self.handler
        lock.unlock()
        return handler?(request) ?? .json("{}", status: 500)
    }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    static let router = MockRouter()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recordedRequest = request
        // Foundation may turn a supplied Data body into an InputStream before
        // handing a request to URLProtocol. Capture either representation.
        if recordedRequest.httpBody == nil, let stream = recordedRequest.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var body = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
            recordedRequest.httpBodyStream = nil
            recordedRequest.httpBody = body
        }
        let reply = Self.router.reply(to: recordedRequest)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
