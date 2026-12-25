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
import Testing
@testable import IsiXDICOMFile

@Suite struct SeriesExportBatchTests {
    @Test func aSeriesStopsAtTheFirstFileNotWritten() {
        let batch = SeriesExportBatch(total: 5)
        var written: [String?] = ["/a.dcm", "/b.dcm", nil, "/d.dcm"]
        while batch.take(written.removeFirst()) {}
        #expect(batch.failed && batch.files == ["/a.dcm", "/b.dcm"] && batch.total == 5)
        #expect(written == ["/d.dcm"])
        #expect(!batch.take("/late.dcm"))
    }

    @Test func aDiscardedSeriesLeavesNoFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("batch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let batch = SeriesExportBatch()
        for name in ["1.dcm", "2.dcm", "other.dcm"] {
            let file = folder.appendingPathComponent(name)
            try Data([1]).write(to: file)
            if name != "other.dcm" { #expect(batch.take(file.path)) }
        }
        batch.discard()
        #expect(batch.files.isEmpty && !batch.failed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["other.dcm"])
    }
}
