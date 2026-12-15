// Copyright (c) 2026 Thales Matheus M Santos. LGPL-3.0-only.
import Foundation

struct AIReportError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct AIReportConfiguration: Sendable {
    var model = "gpt-6.3-astra"
    var reasoningEffort = "medium"
    var maximumOutputTokens = 32_768
    var timeoutSeconds: TimeInterval = 1_200

    func validate() throws {
        guard !model.isEmpty, model.count <= 100,
              model.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }),
              ["low", "medium", "high", "xhigh", "max"].contains(reasoningEffort),
              (4_096...128_000).contains(maximumOutputTokens),
              timeoutSeconds.isFinite, (60...3_600).contains(timeoutSeconds) else {
            throw AIReportError("Confira o modelo, o esforço de raciocínio e os limites da análise.")
        }
    }
}

/// Only this descriptor and the pixel volume may leave the machine. DICOM
/// identifiers and the original patient-space origin stay in the source binding.
struct CTVolumeDescriptor: Codable, Sendable {
    let volumeID: String
    let columns: Int
    let rows: Int
    let slices: Int
    let spacing: [Double]
    /// Row-major 4 x 4 affine, NIfTI voxel coordinates -> relative RAS millimetres.
    let voxelToRAS: [Double]
    let windowCenter: Double
    let windowWidth: Double
}

struct AIReportLocation: Codable, Equatable, Sendable {
    /// Zero-based source slice. x/y are original column/row voxel coordinates.
    let z: Int
    let x: Double
    let y: Double
    let w: Double
    let h: Double
}

struct AIReportFinding: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let severity: Int
    let title: String
    let description: String
    let confidence: String
    let location: AIReportLocation?

    private enum CodingKeys: String, CodingKey {
        case id, severity, title, description, confidence, location
    }

    // Keep the exported JSON compatible with the response schema, including
    // the required explicit null for an unlocalized finding.
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(severity, forKey: .severity)
        try values.encode(title, forKey: .title)
        try values.encode(description, forKey: .description)
        try values.encode(confidence, forKey: .confidence)
        if let location { try values.encode(location, forKey: .location) }
        else { try values.encodeNil(forKey: .location) }
    }

    var severityTitle: String {
        switch severity {
        case 4: "Importante"
        case 3: "Moderado"
        case 2: "Menor"
        default: "Incidental"
        }
    }
}

struct AIReportChecklistItem: Codable, Equatable, Sendable {
    let system: String
    let status: String
    let note: String
}

/// This is the model's account of its review, not a verified image-access log.
struct AIReportInspection: Codable, Equatable, Sendable {
    let reviewedSlices: [Int]
    let windows: [String]
    let mprUsed: Bool
    let notes: String
}

struct AIReportDocument: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let volumeID: String
    let technique: String
    let coverage: String
    let checklist: [AIReportChecklistItem]
    let findings: [AIReportFinding]
    let impression: [String]
    let limitations: String
    let inspection: AIReportInspection

    func validate(for volume: CTVolumeDescriptor) throws {
        guard schemaVersion == 1, volumeID == volume.volumeID else {
            throw AIReportError("A resposta não corresponde ao volume enviado.")
        }
        guard volume.columns > 0, volume.rows > 0, volume.slices > 0,
              findings.count <= 200, checklist.count <= 100, impression.count <= 100,
              inspection.reviewedSlices.count <= volume.slices,
              Set(inspection.reviewedSlices).count == inspection.reviewedSlices.count,
              inspection.reviewedSlices.allSatisfy({ (0..<volume.slices).contains($0) }),
              inspection.windows.count <= 30 else {
            throw AIReportError("A resposta contém uma lista ou referência de corte inválida.")
        }
        let text = [technique, coverage, limitations, inspection.notes] + impression + inspection.windows
        guard text.allSatisfy({ $0.utf8.count <= 100_000 }),
              Set(findings.map(\.id)).count == findings.count else {
            throw AIReportError("A resposta contém texto excessivo ou identificadores repetidos.")
        }
        for item in checklist {
            guard ["normal", "abnormal", "not_assessable"].contains(item.status),
                  !item.system.isEmpty, item.system.utf8.count <= 1_000,
                  item.note.utf8.count <= 20_000 else {
                throw AIReportError("A revisão por sistema está em um formato inválido.")
            }
        }
        for finding in findings {
            guard !finding.id.isEmpty, finding.id.utf8.count <= 100,
                  (1...4).contains(finding.severity), !finding.title.isEmpty,
                  finding.title.utf8.count <= 1_000, finding.description.utf8.count <= 20_000,
                  ["low", "medium", "high"].contains(finding.confidence) else {
                throw AIReportError("Um achado contém campos inválidos.")
            }
            if let box = finding.location {
                // Coordinates denote pixel centres. Refuse rather than silently
                // clamp or relocate a box produced in the wrong coordinate system.
                guard [box.x, box.y, box.w, box.h].allSatisfy(\.isFinite),
                      (0..<volume.slices).contains(box.z), box.x >= 0, box.y >= 0,
                      box.w > 0, box.h > 0,
                      box.x + box.w <= Double(volume.columns - 1),
                      box.y + box.h <= Double(volume.rows - 1) else {
                    throw AIReportError("A localização de “\(finding.title)” está fora do volume. Nenhuma ROI foi aplicada.")
                }
            }
        }
    }

    func markdown(model: String) -> String {
        var lines = ["# Rascunho por IA — revisão necessária", "", "Modelo: \(model)", "",
                     "## Técnica", technique, "", "## Cobertura", coverage, "", "## Achados"]
        for finding in findings.sorted(by: { $0.severity > $1.severity }) {
            let position = finding.location.map { " · corte \($0.z + 1)" } ?? " · sem localização"
            lines += ["", "### \(finding.title)",
                      "\(finding.severityTitle)\(position)", finding.description]
        }
        lines += ["", "## Impressão"] + impression.map { "- \($0)" }
        lines += ["", "## Revisão por sistema"]
        for item in checklist {
            let status = ["normal": "sem alteração descrita", "abnormal": "alteração descrita",
                          "not_assessable": "não avaliável"][item.status] ?? item.status
            lines.append("- \(item.system) (\(status)): \(item.note)")
        }
        lines += ["", "## Limitações", limitations, "", "## Inspeção declarada pelo modelo",
                  "\(inspection.reviewedSlices.count) cortes; janelas: \(inspection.windows.joined(separator: ", ")).",
                  inspection.notes,
                  "Este resumo de inspeção é declarado pelo modelo; não comprova cobertura integral do exame."]
        return lines.joined(separator: "\n") + "\n"
    }
}

struct AIReportRun: Sendable {
    let document: AIReportDocument
    let model: String
    let elapsedSeconds: TimeInterval
    let inputTokens: Int?
    let outputTokens: Int?
    let codeInterpreterCalls: Int
    let cleanupWarnings: [String]
}
