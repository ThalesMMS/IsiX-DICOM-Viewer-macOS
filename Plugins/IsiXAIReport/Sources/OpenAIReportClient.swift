// Copyright (c) 2026 Thales Matheus M Santos. LGPL-3.0-only.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Single-use remote resources are removed independently on success, failure or
/// cancellation. Credentials are never persisted; bodies and keys are not logged.
struct OpenAIReportClient: Sendable {
    private let session: URLSession
    private let pollInterval: TimeInterval
    private static let endpoint = URL(string: "https://api.openai.com/v1/")!

    init(session: URLSession? = nil, pollInterval: TimeInterval = 2) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.urlCredentialStorage = nil
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 120
            configuration.timeoutIntervalForResource = 1_200
            self.session = URLSession(configuration: configuration,
                                      delegate: RejectRedirects(), delegateQueue: nil)
        }
        self.pollInterval = pollInterval.isFinite ? max(0.01, min(pollInterval, 30)) : 2
    }

    func analyze(fileURL: URL, volume: CTVolumeDescriptor, clinicalContext: String,
                 apiKey: String, configuration: AIReportConfiguration,
                 progress: @escaping @Sendable (String) -> Void) async throws -> AIReportRun {
        try configuration.validate()
        try Self.validateInput(volume: volume, clinicalContext: clinicalContext, apiKey: apiKey)
        try Task.checkCancellation()
        let started = ProcessInfo.processInfo.systemUptime
        let deadline = started + configuration.timeoutSeconds
        var resources = Resources()
        let result: Result<CompletedReport, any Error>

        do {
            progress("Preparando o envio do volume…")
            let multipart = try Self.makeMultipartBody(fileURL: fileURL, deadline: deadline)
            defer { try? FileManager.default.removeItem(at: multipart.directory) }

            var upload = try request(method: "POST", path: "files", apiKey: apiKey, deadline: deadline)
            upload.setValue("multipart/form-data; boundary=\(multipart.boundary)", forHTTPHeaderField: "Content-Type")
            let uploaded = try await perform(upload, uploadURL: multipart.file, deadline: deadline)
            resources.fileID = try Self.resourceID(from: uploaded.data, prefix: "file")

            progress("Criando o ambiente de análise de 4 GB…")
            let containerBody: [String: Any] = [
                "name": "isix-ai-report-\(UUID().uuidString)",
                "memory_limit": "4g",
                "file_ids": [resources.fileID!],
                "expires_after": ["anchor": "last_active_at", "minutes": 20],
                "network_policy": ["type": "disabled"]
            ]
            let container = try await sendJSON(method: "POST", path: "containers", body: containerBody,
                                               apiKey: apiKey, deadline: deadline)
            resources.containerID = try Self.resourceID(from: container.data, prefix: "cntr")

            progress("Analisando imagens e preparando o rascunho…")
            let responseBody: [String: Any] = [
                "model": configuration.model,
                "background": true,
                "store": true,
                "reasoning": ["effort": configuration.reasoningEffort],
                "max_output_tokens": configuration.maximumOutputTokens,
                "tools": [["type": "code_interpreter", "container": resources.containerID!]],
                "tool_choice": "required",
                "instructions": ReportPrompt.instructions,
                "input": try ReportPrompt.input(volume: volume, clinicalContext: clinicalContext),
                "text": ["format": ["type": "json_schema", "name": "isix_ai_report",
                                     "strict": true, "schema": ReportPrompt.schema(volumeID: volume.volumeID)]]
            ]
            let created = try await sendJSON(method: "POST", path: "responses", body: responseBody,
                                             apiKey: apiKey, deadline: deadline)
            // Record a valid ID before decoding the rest, so even malformed output
            // from a created job can be cancelled and deleted.
            resources.responseID = try Self.resourceID(from: created.data, prefix: "resp")
            var response = try Self.decodeResponse(created.data)
            while true {
                guard response.id == resources.responseID else {
                    throw AIReportError("A API retornou uma identificação de análise inconsistente.")
                }
                if response.error != nil {
                    resources.responseFinished = ["completed", "failed", "cancelled", "incomplete"].contains(response.status)
                    throw AIReportError("O serviço retornou um erro na análise. Nenhum rascunho ou ROI foi aceito.")
                }
                switch response.status {
                case "completed":
                    resources.responseFinished = true
                case "failed", "cancelled", "incomplete":
                    resources.responseFinished = true
                    let reason = response.status == "incomplete" ? "incompleta" :
                        response.status == "cancelled" ? "cancelada pelo serviço" : "com falha no serviço"
                    throw AIReportError("A análise terminou \(reason). Nenhum rascunho ou ROI foi aceito.")
                case "queued", "in_progress":
                    try Task.checkCancellation()
                    let remaining = try Self.remaining(until: deadline)
                    try await Task.sleep(nanoseconds: Self.nanoseconds(min(pollInterval, remaining)))
                    let fetched = try await sendJSON(method: "GET", path: "responses/\(resources.responseID!)",
                                                     body: nil, apiKey: apiKey, deadline: deadline)
                    response = try Self.decodeResponse(fetched.data)
                    continue
                default:
                    throw AIReportError("A API retornou um estado de análise não reconhecido.")
                }
                break
            }
            try Task.checkCancellation()
            result = .success(try Self.completedReport(response, volume: volume, fallbackModel: configuration.model))
        } catch {
            result = .failure(error)
        }

        progress("Removendo os recursos temporários do serviço…")
        let cleanupResources = resources
        // A child Task inherits cancellation. Detached cleanup deliberately does
        // not, and each independent request has its own short deadline.
        let cleanupWarnings = await Task.detached(priority: .utility) {
            await self.cleanup(cleanupResources, apiKey: apiKey)
        }.value

        switch result {
        case .success(let report):
            // Cancellation can arrive during cleanup, after output validation.
            if Task.isCancelled {
                if cleanupWarnings.isEmpty { throw CancellationError() }
                throw AIReportError((["Análise cancelada."] + cleanupWarnings).joined(separator: "\n"))
            }
            return AIReportRun(document: report.document, model: report.model,
                               elapsedSeconds: ProcessInfo.processInfo.systemUptime - started,
                               inputTokens: report.inputTokens, outputTokens: report.outputTokens,
                               codeInterpreterCalls: report.codeInterpreterCalls,
                               cleanupWarnings: cleanupWarnings)
        case .failure(let error):
            if cleanupWarnings.isEmpty {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                throw error
            }
            let message = (error is CancellationError || Task.isCancelled) ? "Análise cancelada." :
                Self.safeErrorDescription(error)
            throw AIReportError(([message] + cleanupWarnings).joined(separator: "\n"))
        }
    }

    private struct Resources: Sendable {
        var fileID: String?
        var containerID: String?
        var responseID: String?
        var responseFinished = false
    }

    private struct HTTPResult: Sendable {
        let data: Data
        let status: Int
    }

    private struct CompletedReport: Sendable {
        let document: AIReportDocument
        let model: String
        let inputTokens: Int?
        let outputTokens: Int?
        let codeInterpreterCalls: Int
    }

    private struct ResponseEnvelope: Decodable {
        let id: String
        let status: String
        let model: String?
        let output: [OutputItem]?
        let usage: Usage?
        let error: ServiceError?

        struct ServiceError: Decodable { let code: String? }

        struct OutputItem: Decodable {
            let type: String
            let status: String?
            let role: String?
            let content: [Content]?
        }
        struct Content: Decodable {
            let type: String
            let text: String?
            let refusal: String?
        }
        struct Usage: Decodable {
            let inputTokens: Int?
            let outputTokens: Int?
            enum CodingKeys: String, CodingKey {
                case inputTokens = "input_tokens", outputTokens = "output_tokens"
            }
        }
    }

    private static func decodeResponse(_ data: Data) throws -> ResponseEnvelope {
        do { return try JSONDecoder().decode(ResponseEnvelope.self, from: data) }
        catch { throw AIReportError("A API retornou uma resposta em formato inválido.") }
    }

    private static func completedReport(_ response: ResponseEnvelope, volume: CTVolumeDescriptor,
                                        fallbackModel: String) throws -> CompletedReport {
        let output = response.output ?? []
        let contents = output.flatMap { $0.content ?? [] }
        guard !contents.contains(where: { $0.type == "refusal" || $0.refusal != nil }) else {
            throw AIReportError("O modelo recusou a solicitação. Nenhum rascunho ou ROI foi aceito.")
        }
        let interpreterCalls = output.filter { $0.type == "code_interpreter_call" && $0.status == "completed" }.count
        guard interpreterCalls > 0 else {
            throw AIReportError("Não houve execução concluída de Code Interpreter. A resposta não foi aceita como análise de imagem.")
        }
        let messages = output.filter { $0.type == "message" && $0.role == "assistant" && $0.status == "completed" }
        let fragments = messages.flatMap { $0.content ?? [] }.filter { $0.type == "output_text" }.compactMap(\.text)
        guard !fragments.isEmpty else {
            throw AIReportError("A análise não retornou um documento estruturado.")
        }
        let text = fragments.joined()
        guard text.utf8.count <= 4_000_000 else {
            throw AIReportError("O documento retornado ultrapassa o limite de tamanho.")
        }
        let data = Data(text.utf8)
        let document: AIReportDocument
        do {
            try validateJSONShape(data)
            document = try JSONDecoder().decode(AIReportDocument.self, from: data)
        } catch {
            throw AIReportError("O documento retornado não corresponde ao formato estruturado exigido.")
        }
        try document.validate(for: volume)
        return CompletedReport(document: document, model: response.model ?? fallbackModel,
                               inputTokens: response.usage?.inputTokens, outputTokens: response.usage?.outputTokens,
                               codeInterpreterCalls: interpreterCalls)
    }

    /// Codable normally ignores unknown keys and accepts missing optional fields.
    /// Enforce the strict shape locally as well as in the API schema.
    private static func validateJSONShape(_ data: Data) throws {
        func object(_ value: Any?, keys: Set<String>) throws -> [String: Any] {
            guard let dictionary = value as? [String: Any], Set(dictionary.keys) == keys else {
                throw AIReportError("Estrutura JSON inválida.")
            }
            return dictionary
        }
        let root = try object(try JSONSerialization.jsonObject(with: data), keys: [
            "schemaVersion", "volumeID", "technique", "coverage", "checklist", "findings",
            "impression", "limitations", "inspection"
        ])
        guard let findings = root["findings"] as? [Any], let checklist = root["checklist"] as? [Any] else {
            throw AIReportError("Listas JSON inválidas.")
        }
        for value in findings {
            let finding = try object(value, keys: ["id", "severity", "title", "description", "confidence", "location"])
            if !(finding["location"] is NSNull) {
                _ = try object(finding["location"], keys: ["z", "x", "y", "w", "h"])
            }
        }
        for item in checklist { _ = try object(item, keys: ["system", "status", "note"]) }
        _ = try object(root["inspection"], keys: ["reviewedSlices", "windows", "mprUsed", "notes"])
    }

    private static func validateInput(volume: CTVolumeDescriptor, clinicalContext: String, apiKey: String) throws {
        guard !apiKey.isEmpty, apiKey.utf8.count <= 512,
              apiKey.unicodeScalars.allSatisfy({ $0.value >= 33 && $0.value <= 126 }) else {
            throw AIReportError("Informe uma chave de API válida, sem espaços ou quebras de linha.")
        }
        guard clinicalContext.utf8.count <= 16_000 else {
            throw AIReportError("O contexto clínico ultrapassa o limite de 16 mil bytes.")
        }
        guard !volume.volumeID.isEmpty, volume.volumeID.utf8.count <= 100,
              volume.columns > 0, volume.rows > 0, volume.slices > 0,
              volume.spacing.count == 3, volume.spacing.allSatisfy({ $0.isFinite && $0 > 0 }),
              volume.voxelToRAS.count == 16, volume.voxelToRAS.allSatisfy(\.isFinite),
              volume.windowCenter.isFinite, volume.windowWidth.isFinite, volume.windowWidth > 0 else {
            throw AIReportError("O descritor de geometria do volume é inválido.")
        }
    }

    private static func resourceID(from data: Data, prefix: String) throws -> String {
        struct Identifier: Decodable { let id: String }
        guard let value = try? JSONDecoder().decode(Identifier.self, from: data),
              value.id.hasPrefix(prefix), value.id.count <= 200,
              value.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }) else {
            throw AIReportError("O serviço retornou um identificador de recurso inválido.")
        }
        return value.id
    }

    private func request(method: String, path: String, apiKey: String, deadline: TimeInterval) throws -> URLRequest {
        let remaining = try Self.remaining(until: deadline)
        var request = URLRequest(url: Self.endpoint.appendingPathComponent(path),
                                 cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: min(120, remaining))
        request.httpMethod = method
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func sendJSON(method: String, path: String, body: [String: Any]?, apiKey: String,
                          deadline: TimeInterval, allowNotFound: Bool = false) async throws -> HTTPResult {
        var request = try request(method: method, path: path, apiKey: apiKey, deadline: deadline)
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await perform(request, uploadURL: nil, deadline: deadline, allowNotFound: allowNotFound)
    }

    private func perform(_ request: URLRequest, uploadURL: URL?, deadline: TimeInterval,
                         allowNotFound: Bool = false) async throws -> HTTPResult {
        let remaining = try Self.remaining(until: deadline)
        let session = self.session
        return try await withThrowingTaskGroup(of: HTTPResult.self) { group in
            group.addTask {
                let data: Data
                let response: URLResponse
                if let uploadURL {
                    (data, response) = try await session.upload(for: request, fromFile: uploadURL)
                } else {
                    (data, response) = try await session.data(for: request)
                }
                guard let http = response as? HTTPURLResponse else {
                    throw AIReportError("O serviço retornou uma resposta HTTP inválida.")
                }
                guard (200..<300).contains(http.statusCode) || (allowNotFound && http.statusCode == 404) else {
                    throw Self.httpError(http.statusCode)
                }
                guard data.count <= 8_000_000 else {
                    throw AIReportError("A resposta do serviço ultrapassa o limite de tamanho.")
                }
                return HTTPResult(data: data, status: http.statusCode)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: Self.nanoseconds(remaining))
                throw AIReportError("O prazo máximo da análise foi atingido.")
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    private static func remaining(until deadline: TimeInterval) throws -> TimeInterval {
        try Task.checkCancellation()
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw AIReportError("O prazo máximo da análise foi atingido.") }
        return remaining
    }

    private static func nanoseconds(_ seconds: TimeInterval) -> UInt64 {
        UInt64(max(0.001, min(seconds, 3_600)) * 1_000_000_000)
    }

    private static func httpError(_ status: Int) -> AIReportError {
        let detail: String
        switch status {
        case 401: detail = "A chave de API não foi aceita."
        case 403: detail = "A conta não tem permissão para este recurso."
        case 404: detail = "O recurso ou modelo solicitado não está disponível para esta conta."
        case 413: detail = "O serviço recusou o tamanho do volume."
        case 429: detail = "O limite de uso, cota ou disponibilidade foi atingido."
        case 500...599: detail = "O serviço apresentou uma falha temporária."
        default: detail = "O serviço recusou a solicitação."
        }
        // Never display an arbitrary response body: it may echo submitted data.
        return AIReportError("\(detail) HTTP \(status). Não houve repetição automática da solicitação.")
    }

    private static func safeErrorDescription(_ error: any Error) -> String {
        if let error = error as? AIReportError { return error.message }
        if error is CancellationError { return "Análise cancelada." }
        if let error = error as? URLError {
            return "Falha de comunicação com o serviço (código \(error.code.rawValue))."
        }
        return "Não foi possível concluir a análise."
    }

    private func cleanup(_ resources: Resources, apiKey: String) async -> [String] {
        var operations: [(method: String, path: String, warning: String)] = []
        if let id = resources.responseID {
            if !resources.responseFinished {
                operations.append(("POST", "responses/\(id)/cancel", "Não foi possível confirmar o cancelamento remoto da análise."))
            }
            operations.append(("DELETE", "responses/\(id)", "Não foi possível confirmar a exclusão da resposta armazenada no serviço."))
        }
        if let id = resources.containerID {
            operations.append(("DELETE", "containers/\(id)", "Não foi possível confirmar a exclusão do container; ele tem expiração por inatividade."))
        }
        if let id = resources.fileID {
            operations.append(("DELETE", "files/\(id)", "Não foi possível confirmar a exclusão do arquivo enviado; sua expiração foi configurada para uma hora."))
        }
        var warnings: [String] = []
        for operation in operations {
            do {
                _ = try await sendJSON(method: operation.method, path: operation.path, body: nil,
                                       apiKey: apiKey, deadline: ProcessInfo.processInfo.systemUptime + 6,
                                       allowNotFound: operation.method == "DELETE")
            } catch { warnings.append(operation.warning) }
        }
        return warnings
    }

    /// Exposed internally for a deterministic multipart fixture test. This file
    /// contains only fixed form fields and the volume, never the credential.
    struct MultipartBody: Sendable {
        let directory: URL
        let file: URL
        let boundary: String
    }

    static func makeMultipartBody(fileURL: URL, deadline: TimeInterval) throws -> MultipartBody {
        let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard fileURL.isFileURL, values.isRegularFile == true,
              let size = values.fileSize, size > 0, size <= 512_000_000 else {
            throw AIReportError("O volume deve ser um arquivo local não vazio de até 512 MB.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("isix-upload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("multipart.bin")
        let boundary = "isix-\(UUID().uuidString)"
        do {
            guard FileManager.default.createFile(atPath: file.path, contents: nil,
                                                  attributes: [.posixPermissions: 0o600]) else {
                throw AIReportError("Não foi possível preparar o envio temporário do volume.")
            }
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            let input = try FileHandle(forReadingFrom: fileURL)
            defer { try? input.close() }
            func write(_ string: String) throws { try output.write(contentsOf: Data(string.utf8)) }
            for (name, value) in [("purpose", "user_data"), ("expires_after[anchor]", "created_at"), ("expires_after[seconds]", "3600")] {
                try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
            }
            try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"volume.nii.gz\"\r\nContent-Type: application/gzip\r\n\r\n")
            var copied = 0
            while true {
                _ = try remaining(until: deadline)
                guard let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty else { break }
                copied += chunk.count
                guard copied <= size else { throw AIReportError("O volume mudou durante a preparação do envio.") }
                try output.write(contentsOf: chunk)
            }
            guard copied == size else { throw AIReportError("O volume mudou durante a preparação do envio.") }
            try write("\r\n--\(boundary)--\r\n")
            return MultipartBody(directory: directory, file: file, boundary: boundary)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
