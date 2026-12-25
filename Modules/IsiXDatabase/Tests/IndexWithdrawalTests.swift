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

@Suite struct IndexWithdrawalTests {
    /// A database folder with an index, its model and an image.
    private final class Database {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        var index: String { folder + "/Database.sql" }
        var versionFile: String { folder + "/DB_VERSION" }

        init(log: Bool) throws {
            var files = ["Database.sql": "index", "DB_VERSION": "2.6", "DATABASE.noindex/10000/1.dcm": "image"]
            if log { files.merge(["Database.sql-wal": "log", "Database.sql-shm": "memory"]) { $1 } }
            for (name, contents) in files {
                let url = URL(fileURLWithPath: folder + "/" + name)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(contents.utf8).write(to: url)
            }
        }
        deinit {
            _ = chflags(versionFile, 0)
            try? FileManager.default.removeItem(atPath: folder)
        }

        /// Every file, by its path in the folder, with its text.
        func files(in folder: String? = nil) -> [String: String] {
            let root = folder ?? self.folder
            var found: [String: String] = [:]
            for name in FileManager.default.subpaths(atPath: root) ?? [] {
                if let text = try? String(contentsOfFile: root + "/" + name, encoding: .utf8) { found[name] = text }
            }
            return found
        }
    }

    @Test(arguments: [true, false]) func rebuildingSetsTheIndexAside(withLog log: Bool) throws {
        let database = try Database(log: log)
        let folder = try #require(try IndexWithdrawal.carryOut(.rebuildDatabase, index: database.index, versionFile: database.versionFile, dataFolder: nil, resolvingLinks: { $0 }))
        #expect((folder as NSString).deletingLastPathComponent == database.folder + "/Index Backups")
        var kept = ["RetiredDatabase.sql": "index", "DB_VERSION": "2.6"]
        if log { kept.merge(["RetiredDatabase.sql-wal": "log", "RetiredDatabase.sql-shm": "memory"]) { $1 } }
        #expect(database.files(in: folder) == kept)
        // What the opening rebuilds from: the data folder, and no index.
        #expect(database.files().filter { !$0.key.hasPrefix("Index Backups/") } == ["DATABASE.noindex/10000/1.dcm": "image"])
    }

    @Test(arguments: [FailedStartChoice.continueNormally, .protectedMode]) func theOtherAnswersTouchNothing(choice: FailedStartChoice) throws {
        let database = try Database(log: true)
        let before = database.files()
        #expect(try IndexWithdrawal.carryOut(choice, index: database.index, versionFile: database.versionFile, dataFolder: nil, resolvingLinks: { $0 }) == nil)
        #expect(database.files() == before)
        #expect(!FileManager.default.fileExists(atPath: database.folder + "/Index Backups"))
    }

    @Test func aDatabaseWithoutAnIndexIsLeftToItsOpening() throws {
        let database = try Database(log: false)
        try FileManager.default.removeItem(atPath: database.index)
        #expect(try IndexWithdrawal.carryOut(.rebuildDatabase, index: database.index, versionFile: database.versionFile, dataFolder: nil, resolvingLinks: { $0 }) == nil)
        #expect(!FileManager.default.fileExists(atPath: database.folder + "/Index Backups"))
    }

    @Test func aFailurePutsEverythingBack() throws {
        let database = try Database(log: true)
        let before = database.files()
        // The last file to go cannot be moved.
        try #require(chflags(database.versionFile, UInt32(UF_IMMUTABLE)) == 0)
        #expect(throws: (any Error).self) {
            try IndexWithdrawal.carryOut(.rebuildDatabase, index: database.index, versionFile: database.versionFile, dataFolder: nil, resolvingLinks: { $0 })
        }
        #expect(database.files() == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: database.folder + "/Index Backups").isEmpty)
    }

    @Test func theIndexStaysWhenTheVolumeOfTheDataIsNotMounted() throws {
        let database = try Database(log: true), volume = "Unplugged-\(UUID().uuidString)"
        let before = database.files()
        let missing = #expect(throws: IndexWithdrawal.MissingDataFolder.self) {
            try IndexWithdrawal.carryOut(.rebuildDatabase, index: database.index, versionFile: database.versionFile, dataFolder: "/Volumes/\(volume)/IsiX Data", resolvingLinks: { $0 })
        }
        #expect(missing?.volume == volume)
        #expect(database.files() == before)
        #expect(!FileManager.default.fileExists(atPath: database.folder + "/Index Backups"))
        // The other answers need no data folder.
        #expect(try IndexWithdrawal.carryOut(.continueNormally, index: database.index, versionFile: database.versionFile, dataFolder: nil, resolvingLinks: { $0 }) == nil)
    }

    @Test func theIndexIsSetAsideWhenTheDataKeptElsewhereIsThere() throws {
        let database = try Database(log: false), data = try Database(log: false)
        #expect(try IndexWithdrawal.carryOut(.rebuildDatabase, index: database.index, versionFile: database.versionFile, dataFolder: data.folder, resolvingLinks: { $0 }) != nil)
        #expect(!FileManager.default.fileExists(atPath: database.index))
        // A folder gone from a volume that is there names no volume.
        let other = try Database(log: false)
        let missing = #expect(throws: IndexWithdrawal.MissingDataFolder.self) {
            try IndexWithdrawal.carryOut(.rebuildDatabase, index: other.index, versionFile: other.versionFile, dataFolder: data.folder + "/gone", resolvingLinks: { $0 })
        }
        #expect(missing?.volume == nil && missing?.folder == data.folder + "/gone")
    }

    /// The data folder on another disk, with a link or an alias in its place.
    @Test(arguments: [true, false]) func theIndexStaysWhenTheDataFolderIsALinkThatLeadsNowhere(symbolic: Bool) throws {
        let database = try Database(log: true), disk = try Database(log: false), manager = FileManager.default
        let place = database.folder + "/DATABASE.noindex", data = disk.folder + "/DATABASE.noindex"
        try manager.removeItem(atPath: place)
        if symbolic {
            try manager.createSymbolicLink(atPath: place, withDestinationPath: data)
        } else {
            let bookmark = try URL(fileURLWithPath: data).bookmarkData(options: .suitableForBookmarkFile)
            try URL.writeBookmarkData(bookmark, to: URL(fileURLWithPath: place))
        }
        /// As the application follows them: what does not lead anywhere is left as it is.
        func follow(_ path: String) -> String? {
            let url = URL(fileURLWithPath: path)
            return symbolic ? url.resolvingSymlinksInPath().path : (try? URL(resolvingAliasFileAt: url))?.path ?? path
        }
        func rebuild() throws -> String? {
            try IndexWithdrawal.carryOut(.rebuildDatabase, index: database.index, versionFile: database.versionFile, dataFolder: nil, resolvingLinks: follow)
        }

        // The disk goes: the folder is no longer where the link says.
        try manager.removeItem(atPath: data)
        let before = database.files()
        let missing = #expect(throws: IndexWithdrawal.MissingDataFolder.self) { try rebuild() }
        #expect(missing.map { ($0.folder as NSString).lastPathComponent } == "DATABASE.noindex")
        #expect(missing?.folder.contains((disk.folder as NSString).lastPathComponent) == true)
        #expect(database.files() == before && before["Database.sql"] == "index")
        #expect(!manager.fileExists(atPath: database.folder + "/Index Backups"))

        // And comes back.
        try manager.createDirectory(atPath: data, withIntermediateDirectories: true)
        #expect(try rebuild() != nil)
        #expect(!manager.fileExists(atPath: database.index))
    }

    @Test func aLinkToAVolumeThatIsNotMountedNamesIt() throws {
        let database = try Database(log: false), volume = "Unplugged-\(UUID().uuidString)"
        try FileManager.default.removeItem(atPath: database.folder + "/DATABASE.noindex")
        try FileManager.default.createSymbolicLink(atPath: database.folder + "/DATABASE.noindex", withDestinationPath: "/Volumes/\(volume)/DATABASE.noindex")
        let missing = #expect(throws: IndexWithdrawal.MissingDataFolder.self) {
            try IndexWithdrawal.carryOut(.rebuildDatabase, index: database.index, versionFile: database.versionFile, dataFolder: nil, resolvingLinks: { $0 })
        }
        #expect(missing?.volume == volume && FileManager.default.fileExists(atPath: database.index))
    }

    /// A folder that is only not there, with no link: the opening makes it, as before.
    @Test func aDataFolderThatIsNotThereIsLeftToTheOpening() throws {
        let database = try Database(log: false)
        try FileManager.default.removeItem(atPath: database.folder + "/DATABASE.noindex")
        #expect(try IndexWithdrawal.carryOut(.rebuildDatabase, index: database.index, versionFile: database.versionFile, dataFolder: nil, resolvingLinks: { $0 }) != nil)
    }
}
