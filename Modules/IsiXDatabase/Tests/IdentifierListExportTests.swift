//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation
import Testing
import IsiXDatabase

@Suite struct IdentifierListExportTests {

    @Test func theListIsReadOneIdentifierPerLineEachOnce() {
        let identifiers = IdentifierListExport.identifiers(fromText: """
        MRN-1
          MRN-2  # the second

        MRN-1
        # a whole line
        "MRN-3",Silva Maria,2026
        """)
        #expect(identifiers == ["MRN-1", "MRN-2", "MRN-3"])
        #expect(IdentifierListExport.identifiers(fromText: "").isEmpty)
    }

    @Test func theFirstCSVFieldIsAnExactIdentifier() {
        let ids = ["A,B", "A#B", "A\"B", "A #B", "#A", "A,\"#B", "É"]
        let exported = StudyMetadataCSV.csv(fromRows: ids.map { [$0, "notes\r\nA\r\nmore, \"notes\""] })
        #expect(IdentifierListExport.identifiers(fromText: "\u{FEFF}" + exported) == ids)
        let mixed = " # ignore \"quotes\"\r\nA#B,notes\r\"A,B\",notes\nA#B\nA #B,notes\n\"A\"\"B\" # comment\nC  # note"
        #expect(IdentifierListExport.identifiers(fromText: mixed) == ["A#B", "A,B", "A #B", "A\"B", "C"])
    }

    @Test func theEndOfARunCountsTheIdentifiersOfEachStatus() {
        func row(_ identifier: String, _ status: IdentifierListExport.Status) -> [String] { IdentifierListExport.row(identifier: identifier, status: status) }
        let run = IdentifierListExport.Summary(rows: [IdentifierListExport.header, row("A", .exported), row("B", .notFound), row("C", .failed),
                                                      row("D", .exported), row("failed", .cancelled), row("F", .cancelled), row("G", .cancelled)])
        #expect(IdentifierListExport.Status.allCases.map { run[$0] } == [2, 0, 1, 1, 3])
        let preview = IdentifierListExport.Summary(rows: [IdentifierListExport.header, row("A", .dryRun), row("B", .notFound)])
        #expect(IdentifierListExport.Status.allCases.map { preview[$0] } == [0, 1, 0, 1, 0])
        #expect(IdentifierListExport.Status.allCases.allSatisfy { IdentifierListExport.Summary(rows: [IdentifierListExport.header])[$0] == 0 })
    }

    @Test func invalidCSVNeverSelectsAnIdentifierPrefix() {
        for malformed in ["\"A,B", "\"A\"B,notes", "A\"B", "A,\"notes\r\nB", "\"A\"\"B", "\"A\"#B", "\"A\" #B,notes"] {
            #expect(IdentifierListExport.identifiers(fromText: malformed).isEmpty)
        }
    }

    @Test func eachPhysicalSourceHasOneCopyEvenWithRepeatedNamesAndFrames() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let destination = root.appendingPathComponent("out")
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        var inputs: [String?] = []
        for part in ["one", "two", "three"] {
            let folder = root.appendingPathComponent(part)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            let url = folder.appendingPathComponent("image.dcm")
            try Data((part == "two" ? "second" : "first").utf8).write(to: url)
            inputs += Array(repeating: url.path, count: 4)
        }
        let patient = destination.appendingPathComponent("A")
        var preview = IdentifierListExport.StudyFiles(directory: destination.path, identifier: "A", dryRun: true)
        preview.add(paths: inputs, studyInstanceUID: "123", fallbackID: "")
        #expect(preview.trouble.isEmpty)
        #expect(!files.fileExists(atPath: patient.path))
        #expect(preview.digest.fileCount == 3 && preview.digest.byteCount == 16)

        let folder = patient.appendingPathComponent("123")
        for order in [inputs, Array(inputs.reversed())] {
            var run = IdentifierListExport.StudyFiles(directory: destination.path, identifier: "A", dryRun: false)
            run.add(paths: order, studyInstanceUID: "123", fallbackID: "")
            #expect(run.trouble.isEmpty)
            #expect(run.digest.fileCount == 3 && run.digest.byteCount == 16)
            #expect(run.digest.hexDigest == preview.digest.hexDigest)
            let output = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            let values = try output.map { try String(contentsOf: $0, encoding: .utf8) }
            #expect(values.sorted() == ["first", "first", "second"])
        }

        let existing = folder.appendingPathComponent("image.dcm")
        let other = Data("alien".utf8)
        try other.write(to: existing)
        var retry = IdentifierListExport.StudyFiles(directory: destination.path, identifier: "A", dryRun: false)
        retry.add(paths: inputs, studyInstanceUID: "123", fallbackID: "")
        #expect(retry.trouble.count == 1 && retry.trouble[0].contains("image.dcm"))
        #expect(retry.digest.fileCount == 2 && retry.digest.byteCount == 11)
        #expect(try Data(contentsOf: existing) == other)
    }

    @Test func distinctPatientAndStudyFoldersSurviveReexport() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let output = root.appendingPathComponent("out")
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let input = root.appendingPathComponent("image.dcm")
        let identifiers = ["A-B", "AB", "aB", "A/B", "A%2FB", "..", String(repeating: "東京", count: 32)]
        let studies = ["1.23", "12.3"]
        for ids in [identifiers, Array(identifiers.reversed())] {
            for id in ids {
                var run = IdentifierListExport.StudyFiles(directory: output.path, identifier: id, dryRun: false)
                for uid in studies {
                    let source = root.appendingPathComponent(uid)
                    try files.createDirectory(at: source, withIntermediateDirectories: true)
                    let path = source.appendingPathComponent(input.lastPathComponent)
                    try Data("\(id):\(uid)".utf8).write(to: path)
                    run.add(paths: [path.path], studyInstanceUID: uid, fallbackID: "")
                }
                #expect(run.trouble.isEmpty)
                #expect(run.digest.fileCount == 2)
            }
            let patients = try files.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
            #expect(patients.count == identifiers.count)
            #expect(patients.contains(where: { $0.lastPathComponent == "AB" }))
            for patient in patients {
                let folders = try files.contentsOfDirectory(at: patient, includingPropertiesForKeys: nil)
                #expect(folders.count == 2)
                let values = try folders.map { try String(contentsOf: $0.appendingPathComponent("image.dcm"), encoding: .utf8) }
                #expect(identifiers.contains { id in values.sorted() == studies.map { "\(id):\($0)" } })
            }
        }
    }

    @Test func aRowSaysAllOfItInTheHeadersOrder() {
        let row = IdentifierListExport.row(identifier: "MRN-1", status: "exported", names: ["A", "B"],
                                           studies: 2, files: 5, bytes: 1234, digest: "abc", detail: "")
        #expect(row.count == IdentifierListExport.header.count)
        #expect(row == ["MRN-1", "exported", "A; B", "2", "5", "1234", "abc", ""])
        #expect(IdentifierListExport.row(identifier: "MRN-9", status: .notFound)
                == ["MRN-9", "not found", "", "0", "0", "0", "", ""])
    }

    @Test func theStatusSaysCancelledThenFailedThenTheKindOfRun() {
        typealias Status = IdentifierListExport.Status
        #expect(Status.ofFoundStudies(cancelled: true, troubled: true, dryRun: true) == .cancelled)
        #expect(Status.ofFoundStudies(cancelled: false, troubled: true, dryRun: true) == .failed)
        #expect(Status.ofFoundStudies(cancelled: false, troubled: false, dryRun: true) == .dryRun)
        #expect(Status.ofFoundStudies(cancelled: false, troubled: false, dryRun: false) == .exported)
        #expect(Status.ofRun(cancelled: true, dryRun: true).rawValue == "cancelled")
        #expect(Status.ofRun(cancelled: false, dryRun: true).rawValue == "dry run")
        #expect(Status.ofRun(cancelled: false, dryRun: false).rawValue == "exported")
        #expect(Status.notFound.rawValue == "not found")
    }

    @Test func theNamesAreEachOnceInOrderWithoutEmptyOnes() {
        #expect(IdentifierListExport.names(["Silva^Maria", nil, "", "Souza^Ana", "Silva^Maria"]) == ["Silva^Maria", "Souza^Ana"])
    }

    @Test func theDetailsNameTheStudyOrTheFile() {
        #expect(IdentifierListExport.missingFile(studyInstanceUID: "1.2.3") == "missing file for 1.2.3")
        #expect(IdentifierListExport.missingFile(studyInstanceUID: nil) == "missing file for (null)")
        #expect(IdentifierListExport.unreadable(path: "/tmp/a/IM-1.dcm") == "unreadable IM-1.dcm")
        #expect(IdentifierListExport.reportFileName == "horos-export-manifest.csv")
        #expect(IdentifierListExport.report(rows: [IdentifierListExport.header]).hasSuffix("Detail\r\n"))
    }

    @Test func theDigestIsOverTheFilesNotTheirOrder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("isix-digest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let contents = ["first", "second", "third"].map { Data($0.utf8) }
        var paths: [String] = []
        for (index, data) in contents.enumerated() {
            let url = folder.appendingPathComponent("file-\(index).bin")
            try data.write(to: url)
            paths.append(url.path)
        }
        // Computed apart: SHA-256 over the sorted hexadecimal digests of the files.
        var expected = SHA256()
        for digest in contents.map({ SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }).sorted() {
            expected.update(data: Data(digest.utf8))
        }
        let expectedHex = expected.finalize().map { String(format: "%02x", $0) }.joined()

        var digest = IdentifierListExport.FileSetDigest()
        for path in paths {
            let added = digest.add(path: path)
            #expect(added)
        }
        #expect(digest.fileCount == 3)
        #expect(digest.byteCount == Int64(contents.map(\.count).reduce(0, +)))
        #expect(digest.unreadable.isEmpty)
        #expect(digest.hexDigest == expectedHex)

        var reversed = IdentifierListExport.FileSetDigest()
        for path in paths.reversed() { reversed.add(path: path) }
        #expect(reversed.hexDigest == digest.hexDigest)

        var fewer = IdentifierListExport.FileSetDigest()
        for path in paths.dropLast() { fewer.add(path: path) }
        #expect(fewer.hexDigest != digest.hexDigest)
        #expect(IdentifierListExport.FileSetDigest().hexDigest == "")

        var missing = IdentifierListExport.FileSetDigest()
        let added = missing.add(path: paths[0] + "-not-here")
        #expect(!added)
        #expect(missing.unreadable.count == 1 && missing.fileCount == 0)
    }
}
