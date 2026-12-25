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
@testable import IsiXDatabase

@Suite struct InterruptedRebuildTests {
    /// A database folder with an incomplete index and the recovery folders "first" and "second".
    private final class Database {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        var index: String { folder + "/Database.sql" }

        init() throws {
            for (name, contents) in ["Database.sql": "incomplete", "Database.sql-journal": "log", "DB_VERSION": "2.6",
                                     "Index Backups/first/Database.sql": "former", "Index Backups/first/DB_VERSION": "2.5",
                                     "Index Backups/second/Database.sql": "incomplete too"] {
                try write(contents, name)
            }
        }
        deinit { try? FileManager.default.removeItem(atPath: folder) }

        func write(_ text: String, _ name: String) throws {
            let url = URL(fileURLWithPath: folder + "/" + name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func text(_ name: String) -> String? { try? String(contentsOfFile: folder + "/" + name, encoding: .utf8) }
        func names(in folder: String = "") -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: self.folder + "/" + folder)) ?? []).sorted()
        }
    }

    private func interrupted(_ recoveries: (String, Bool)...) -> InterruptedRebuild {
        InterruptedRebuild(recoveries: recoveries.map { .init(folder: $0.0, hasIndex: $0.1) }, started: Date(timeIntervalSince1970: 1_790_000_000))
    }

    @Test func theFileLastsUntilItIsRemoved() throws {
        let database = try Database()
        #expect(InterruptedRebuild.read(besideIndexAt: database.index) == nil)
        let rebuild = interrupted(("first", true))
        try rebuild.write(besideIndexAt: database.index)
        #expect(InterruptedRebuild.read(besideIndexAt: database.index) == rebuild)
        #expect(rebuild.folders(besideIndexAt: database.index) == [database.folder + "/Index Backups/first"])
        InterruptedRebuild.remove(besideIndexAt: database.index)
        #expect(InterruptedRebuild.read(besideIndexAt: database.index) == nil)
    }

    @Test func aFileThatCannotBeReadStillLetsTheRebuildGoOn() throws {
        let database = try Database()
        try database.write("not a property list", InterruptedRebuild.fileName)
        let rebuild = try #require(InterruptedRebuild.read(besideIndexAt: database.index))
        #expect(rebuild.choices(besideIndexAt: database.index) == [.goOn, .later])
    }

    @Test func restoringIsOfferedOnlyWithACopyOfAnIndex() throws {
        let database = try Database()
        #expect(interrupted(("first", true)).choices(besideIndexAt: database.index) == [.goOn, .restore, .later])
        #expect(interrupted(("first", false)).choices(besideIndexAt: database.index) == [.goOn, .later])
        #expect(interrupted(("gone", true)).choices(besideIndexAt: database.index) == [.goOn, .later])
        try FileManager.default.removeItem(atPath: database.index)
        #expect(interrupted(("first", true)).choices(besideIndexAt: database.index) == [.goOn, .restore])
    }

    @Test func theLastWholeIndexComesBackAndTheIncompleteOneIsKept() throws {
        let database = try Database()
        let rebuild = interrupted(("first", true), ("second", true))
        try rebuild.write(besideIndexAt: database.index)
        try rebuild.restoreIndex(at: database.index, versionFile: database.folder + "/DB_VERSION")
        #expect(database.text("Database.sql") == "former" && database.text("DB_VERSION") == "2.5")
        #expect(database.names() == ["DB_VERSION", "Database.sql", "Index Backups"], "no marker, no log of the other index")
        let kept = database.names(in: "Index Backups/first").filter { $0.hasPrefix("IncompleteDatabase-") }
        #expect(kept.count == 2 && kept.first.flatMap { database.text("Index Backups/first/" + $0) } == "incomplete")
        #expect(database.text("Index Backups/first/Database.sql") == "former")
    }

    @Test func aRestorationThatFailsLeavesTheIndexAndTheQuestion() throws {
        let database = try Database()
        let rebuild = interrupted(("first", true))
        try rebuild.write(besideIndexAt: database.index)
        let recovery = database.folder + "/Index Backups/first"
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: recovery)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recovery) }
        #expect(throws: (any Error).self) { try rebuild.restoreIndex(at: database.index, versionFile: nil) }
        #expect(database.text("Database.sql") == "incomplete" && database.text("Database.sql-journal") == "log")
        #expect(database.names() == ["DB_VERSION", "Database.sql", "Database.sql-journal", "Index Backups", InterruptedRebuild.fileName])
    }
}
