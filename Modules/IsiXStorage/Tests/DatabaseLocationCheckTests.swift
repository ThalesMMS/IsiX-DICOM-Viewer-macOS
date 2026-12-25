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
import IsiXStorage
import Testing

@Suite struct DatabaseLocationCheckTests {

    /// A folder of its own, by its resolved path, removed after the test.
    private func withFolder(_ body: (String) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("location-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        try body((folder.path as NSString).resolvingSymlinksAndAliases() ?? folder.path)
    }

    private func names(in folder: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder).sorted()
    }

    @Test func aFolderThatTakesFilesIsAcceptedAndLeftAsItWas() throws {
        try withFolder { folder in
            #expect(DatabaseLocationCheck.refusal(ofDatabaseIn: folder) == nil)
            // Not there yet, as at a first use: it is not made.
            #expect(DatabaseLocationCheck.refusal(ofDatabaseIn: folder + "/IsiX Data") == nil)
            #expect(DatabaseLocationCheck.refusal(ofDatabaseIn: folder + "/New/IsiX Data") == nil)
            let folderNames = try names(in: folder)
            #expect(folderNames.isEmpty)
        }
    }

    @Test func aFolderThatTakesNoFilesIsRefusedWithTheReason() throws {
        try withFolder { folder in
            let database = folder + "/IsiX Data"
            try FileManager.default.createDirectory(atPath: database, withIntermediateDirectories: false)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: database)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: database) }
            guard case .notWritable(let place, let reason) = DatabaseLocationCheck.refusal(ofDatabaseIn: database) else {
                Issue.record("a database that is there and takes no files is accepted")
                return
            }
            #expect(place == database)
            #expect(!reason.isEmpty && !reason.contains(".isix-"))
            let databaseNames = try names(in: database)
            #expect(databaseNames.isEmpty)

            // The folder that would hold a new one.
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
            guard case .notWritable(folder, _) = DatabaseLocationCheck.refusal(ofDatabaseIn: folder + "/Other") else {
                Issue.record("a folder that takes no files is accepted for a new database")
                return
            }
            let folderNames = try names(in: folder)
            #expect(folderNames == ["IsiX Data"])
        }
    }

    @Test func aFileInThePlaceOfTheFolderIsRefusedAndKept() throws {
        try withFolder { folder in
            let taken = folder + "/IsiX Data"
            try Data("kept".utf8).write(to: URL(fileURLWithPath: taken))
            #expect(DatabaseLocationCheck.refusal(ofDatabaseIn: taken) == .occupied(taken))
            #expect(DatabaseLocationCheck.refusal(ofDatabaseIn: taken + "/Inside") == .occupied(taken))
            #expect(FileManager.default.contents(atPath: taken) == Data("kept".utf8))
            let folderNames = try names(in: folder)
            #expect(folderNames == ["IsiX Data"])
        }
    }
}
