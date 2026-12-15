// Copyright (c) 2026 Thales Matheus M Santos. LGPL-3.0-only.
import Foundation

enum ReportModelTests {
    static func run() throws {
        let volume = CTVolumeDescriptor(volumeID: "test-volume", columns: 512, rows: 320, slices: 499,
            spacing: [0.7, 1.2, 1], voxelToRAS: [-0.7, 0, 0, 0, 0, -1.2, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
            windowCenter: 40, windowWidth: 400)
        let valid = fixture(location: .init(z: 498, x: 480, y: 280, w: 31, h: 39))
        try valid.validate(for: volume)
        let data = try JSONEncoder().encode(valid)
        guard try JSONDecoder().decode(AIReportDocument.self, from: data) == valid else {
            throw AIReportError("Model test: JSON round trip changed coordinates")
        }
        guard valid.markdown(model: "test-model").contains("corte 499") else {
            throw AIReportError("Model test: display must use a one-based slice without changing the stored z")
        }
        try fixture(location: nil).validate(for: volume)
        let unlocalized = try JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture(location: nil))) as? [String: Any]
        let unlocalizedFindings = unlocalized?["findings"] as? [[String: Any]]
        guard unlocalizedFindings?.first?["location"] is NSNull else {
            throw AIReportError("Model test: exported unlocalized findings must retain explicit JSON null")
        }
        for box in [
            AIReportLocation(z: 499, x: 2, y: 2, w: 10, h: 10),
            AIReportLocation(z: -1, x: 2, y: 2, w: 10, h: 10),
            AIReportLocation(z: 4, x: -1, y: 2, w: 10, h: 10),
            AIReportLocation(z: 4, x: 300, y: 300, w: 20, h: 30),
            AIReportLocation(z: 4, x: 500, y: 2, w: 12, h: 10),
            AIReportLocation(z: 4, x: 2, y: 2, w: 0, h: 10),
            AIReportLocation(z: 4, x: .nan, y: 2, w: 10, h: 10),
            AIReportLocation(z: 4, x: 2, y: 2, w: .infinity, h: 10)
        ] {
            try rejected("invalid or montage-space bounding box") { try fixture(location: box).validate(for: volume) }
        }
        try rejected("result from a different job") {
            try fixture(location: nil, volumeID: "another-volume").validate(for: volume)
        }
        try rejected("duplicate finding IDs") {
            try fixture(location: nil, duplicates: true).validate(for: volume)
        }
        try rejected("duplicate inspection slices") {
            try fixture(location: nil, reviewed: [0, 0]).validate(for: volume)
        }
        try rejected("inspection outside the volume") {
            try fixture(location: nil, reviewed: [499]).validate(for: volume)
        }
        try rejected("invalid severity") {
            try fixture(location: nil, severity: 5).validate(for: volume)
        }
        var config = AIReportConfiguration()
        try config.validate()
        config.model = "model\r\nInjected: yes"
        try rejected("invalid model name") { try config.validate() }
        print("ReportModelTests: passed")
    }

    private static func fixture(location: AIReportLocation?, volumeID: String = "test-volume",
                                duplicates: Bool = false, reviewed: [Int] = [0, 498],
                                severity: Int = 4) -> AIReportDocument {
        let finding = AIReportFinding(id: "finding-1", severity: severity, title: "Achado sintético",
                                     description: "Somente para teste", confidence: "medium", location: location)
        return AIReportDocument(schemaVersion: 1, volumeID: volumeID,
            technique: "TC de teste", coverage: "Volume sintético",
            checklist: [.init(system: "Teste", status: "not_assessable", note: "Dados sintéticos")],
            findings: duplicates ? [finding, finding] : [finding], impression: ["Teste"],
            limitations: "Sem interpretação clínica",
            inspection: .init(reviewedSlices: reviewed, windows: ["teste"], mprUsed: false, notes: "Sintético"))
    }

    private static func rejected(_ name: String, operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        throw AIReportError("Model test should reject: \(name)")
    }
}
