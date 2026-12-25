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
@testable import IsiXDatabase

@Suite struct StudyIdentityTransactionTests {
    private func checkFiles(success: Bool = false, run: ([String]) -> Bool) throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let paths = ["B", "C"].map { folder.appendingPathComponent($0 + ".dcm").path }
        let originals = [Data("Patient B,1.2.3".utf8), Data("Patient C,1.2.4".utf8)]
        for (index, path) in paths.enumerated() {
            try originals[index].write(to: URL(fileURLWithPath: path))
        }
        let backup = URL(fileURLWithPath: paths[0] + ".bak")
        let backupFolder = URL(fileURLWithPath: paths[1] + ".bak", isDirectory: true)
        try manager.createDirectory(at: backupFolder, withIntermediateDirectories: false)
        let child = backupFolder.appendingPathComponent("keep")
        let sentinel = Data("unrelated".utf8)
        try sentinel.write(to: backup)
        try sentinel.write(to: child)
        let entries = try manager.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(run(paths) == success)
        for (index, path) in paths.enumerated() {
            let expected = success ? replacement : originals[index]
            #expect(manager.contents(atPath: path) == expected)
        }
        #expect(try Data(contentsOf: backup) == sentinel)
        #expect(try Data(contentsOf: child) == sentinel)
        #expect(try manager.contentsOfDirectory(atPath: folder.path).sorted() == entries)
    }

    private let replacement = Data("Patient A,1.2.2".utf8)

    private func rewrite(_ copies: [String]) -> Bool {
        for copy in copies {
            do {
                try replacement.write(to: URL(fileURLWithPath: copy), options: .atomic)
            } catch {
                Issue.record("Could not write a test copy")
                return false
            }
        }
        return true
    }

    @Test func lastEditorRefusesAfterWriting() throws {
        var calls = 0
        try checkFiles { paths in
            StudyIdentityTransaction.run(groups: paths.map { [$0] }, edit: { index, copies in
                calls += 1
                #expect(!paths.contains(copies[0]))
                return rewrite(copies) && index == 0
            }, commit: { Issue.record("Partial edits reached the index"); return true })
        }
        #expect(calls == 2)
    }

    @Test(arguments: [false, true]) func failedSecondSwapRestoresFirstOriginal(stepped: Bool) throws {
        try checkFiles { paths in
            StudyIdentityTransaction.run(groups: [paths], rename: stepped ? .stepped() : .system, edit: { _, copies in
                guard rewrite(copies) else { return false }
                do {
                    try FileManager.default.removeItem(atPath: copies[1])
                } catch {
                    Issue.record("Could not simulate a missing edited file")
                }
                return true
            }, commit: { Issue.record("An incomplete publication reached the index"); return true })
        }
    }

    /// `stepped` is a volume that cannot exchange two files in one step.
    @Test(arguments: [false, true], [false, true]) func originalsSurviveUntilIndexCommit(saves: Bool, stepped: Bool) throws {
        var commits = 0
        try checkFiles(success: saves) { paths in
            StudyIdentityTransaction.run(groups: paths.map { [$0] }, rename: stepped ? .stepped() : .system, edit: { _, copies in
                #expect(paths.allSatisfy { FileManager.default.contents(atPath: $0) != replacement })
                return rewrite(copies)
            }, commit: {
                commits += 1
                #expect(paths.allSatisfy { FileManager.default.contents(atPath: $0) == replacement })
                return saves
            })
        }
        #expect(commits == 1)
    }

    @Test func anOriginalThatCannotGoBackIsKept() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let path = folder.appendingPathComponent("B.dcm").path
        // Refused while publishing, then only while undoing a refused commit.
        for publishes in [false, true] {
            let original = Data("original \(publishes)".utf8)
            try original.write(to: URL(fileURLWithPath: path))
            let refuses = Mutex(!publishes)
            let saved = StudyIdentityTransaction.run(groups: [[path]], rename: .stepped { _, to in
                refuses.withLock { $0 } && to.hasSuffix("/B.dcm")
            }, edit: { _, copies in rewrite(copies) }, commit: {
                refuses.withLock { $0 = true }
                return false
            })
            #expect(!saved)
            let kept = try manager.subpathsOfDirectory(atPath: folder.path).filter { $0.contains(".dcm") }
            #expect(kept.contains { manager.contents(atPath: folder.appendingPathComponent($0).path) == original })
            for name in try manager.contentsOfDirectory(atPath: folder.path) { try manager.removeItem(at: folder.appendingPathComponent(name)) }
        }
    }

    @Test func emptyStudyAndDuplicatePathsDoNotCommit() throws {
        try checkFiles { paths in
            for groups in [[[paths[0]], []], [[paths[0]], [paths[0]]]] {
                let saved = StudyIdentityTransaction.run(groups: groups, edit: { _, copies in rewrite(copies) },
                                                         commit: { Issue.record("Invalid input reached the index"); return true })
                #expect(!saved)
            }
            return false
        }
    }

    @Test func databaseOnlyNeverRequestsFiles() {
        var commits = 0
        let saved = StudyIdentityTransaction.run(groups: [], edit: { _, _ in
            Issue.record("Database-only operation attempted to edit a file")
            return false
        }, commit: { commits += 1; return true })
        #expect(saved)
        #expect(commits == 1)
    }
}
