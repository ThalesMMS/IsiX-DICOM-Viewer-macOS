// Copyright (c) 2026 Thales Matheus M Santos. LGPL-3.0-only.
import Foundation

@main
struct AIReportTests {
    @MainActor
    static func main() async throws {
        try ReportModelTests.run()
        try await VolumeExportTests.run()
        try await ClientTests.run()
        print("IsiXAIReport: all offline tests passed")
    }
}
