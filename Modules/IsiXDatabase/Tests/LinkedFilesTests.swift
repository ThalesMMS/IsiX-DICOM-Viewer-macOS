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
import SQLite3
import Testing
@testable import IsiXDatabase

/// A database in a temporary folder, with the recovery folder of a complete rebuild.
private final class RebuiltDatabase {
    let base: String
    var data: String { path("DATABASE.noindex") }
    var rois: String { path("ROIs") }
    var recovery: String { path("Index Backups/A") }

    init() throws {
        base = (NSTemporaryDirectory() as NSString).appendingPathComponent("linked-\(UUID().uuidString)")
        for folder in ["DATABASE.noindex/10000", "ROIs", "Index Backups/A", "NAS"] {
            try FileManager.default.createDirectory(atPath: path(folder), withIntermediateDirectories: true)
        }
    }

    deinit { try? FileManager.default.removeItem(atPath: base) }

    func path(_ name: String) -> String { (base as NSString).appendingPathComponent(name) }

    @discardableResult func write(_ name: String) -> String {
        FileManager.default.createFile(atPath: path(name), contents: Data("synthetic".utf8))
        return path(name)
    }

    /// An index as Core Data stores it: an image names a file of the data folder by its number, any other by its path.
    func index(_ name: String, _ images: [(number: Int?, string: String?)], column: String = "ZPATHSTRING") {
        run(name, "CREATE TABLE ZIMAGE (Z_PK INTEGER PRIMARY KEY, ZPATHNUMBER INTEGER, \(column) VARCHAR);"
            + images.map { "INSERT INTO ZIMAGE (ZPATHNUMBER, \(column)) VALUES (\($0.number.map(String.init) ?? "NULL"), \($0.string.map { "'\($0)'" } ?? "NULL"));" }.joined())
    }

    func run(_ name: String, _ sql: String) {
        var handle: OpaquePointer?
        #expect(sqlite3_open(path(name), &handle) == SQLITE_OK)
        #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)
    }

    func linked(_ folders: [String]? = nil) -> LinkedFiles {
        RebuildScan.linkedFiles(inRecoveryFolders: folders ?? [recovery], indexName: "Database.sql", dataFolder: data, roisFolder: rois)
    }
}

@Suite struct LinkedFilesTests {
    /// A file of the database, a linked one that is there, with three frames, and a linked one on a
    /// disk that is out: a complete rebuild indexes the first two again and counts the third.
    @Test func aCompleteRebuildIndexesTheLinkedFilesInReachAndCountsTheOthers() throws {
        let database = try RebuiltDatabase()
        let own = database.write("DATABASE.noindex/10000/1.dcm"), there = database.write("NAS/there.dcm")
        let out = "/Volumes/isix-test-volume-that-is-out/out.dcm"
        database.index("Index Backups/A/Database.sql", [(1, nil), (nil, there), (nil, there), (nil, there), (nil, out), (nil, "2.hdr")])
        database.write("Index Backups/A/RetiredDatabase.sql")

        let linked = database.linked()
        #expect(linked == LinkedFiles(paths: [there, out]))

        let files = RebuildScan.files(dataFolder: database.data, roisFolder: database.rois) { try? FileManager.default.contentsOfDirectory(atPath: $0) }
            + linked.paths.filter(FileManager.default.isReadableFile(atPath:))
        #expect(files == [own, there])

        database.index("Database.sql", [(1, nil), (nil, there)])
        let indexed = IndexFileProbe.linkedFiles(ofIndexAtPath: database.path("Database.sql"))
        #expect(RebuildScan.leftOut(of: linked.paths, indexed: indexed, isReadable: FileManager.default.isReadableFile(atPath:)) == 1)
        // A linked file that reads and that the indexing refused is out too, and one the index does not say is not.
        #expect(RebuildScan.leftOut(of: linked.paths, indexed: LinkedFiles(), isReadable: { _ in true }) == 2)
        #expect(RebuildScan.leftOut(of: linked.paths, indexed: LinkedFiles(isWhole: false), isReadable: { $0 == there }) == 1)
    }

    @Test func whatTheScanFindsIsNotALinkedFile() throws {
        let database = try RebuiltDatabase()
        database.write("ROIs/1.dcm")
        database.index("Index Backups/A/Database.sql", [(nil, database.data + "/10000/gone.dcm"), (nil, database.rois + "/gone.dcm"),
                                                        (nil, "/Volumes/Former/IsiX Data/ROIs/1.dcm"), (nil, "/Volumes/Research/ROIs/2.dcm")])
        #expect(database.linked() == LinkedFiles(paths: ["/Volumes/Research/ROIs/2.dcm"]))
    }

    /// Of the rebuilds that did not end, each folder gives its own; a damaged index has no copy, and is read where it was set aside.
    @Test func everyRecoveryFolderIsReadAndSaysWhenItIsNotWhole() throws {
        let database = try RebuiltDatabase()
        for folder in ["B", "C", "D"] { try FileManager.default.createDirectory(atPath: database.path("Index Backups/\(folder)"), withIntermediateDirectories: true) }
        database.index("Index Backups/A/Database.sql", [(nil, "/a/1.dcm"), (nil, "/a/2.dcm")])
        database.index("Index Backups/B/RetiredDatabase.sql", [(nil, "/a/2.dcm"), (nil, "/b/3.dcm")])
        let backups = ["A", "B", "C"].map { database.path("Index Backups/\($0)") }
        #expect(database.linked(backups) == LinkedFiles(paths: ["/a/1.dcm", "/a/2.dcm", "/b/3.dcm"]))
        #expect(database.linked([]) == LinkedFiles())

        // An index that does not say where its files are, and what is not an index.
        database.index("Index Backups/C/Database.sql", [(nil, "/c/4.dcm")], column: "ZELSEWHERE")
        #expect(database.linked(backups) == LinkedFiles(paths: ["/a/1.dcm", "/a/2.dcm", "/b/3.dcm"], isWhole: false))
        database.write("Index Backups/D/Database.sql")
        #expect(database.linked([database.path("Index Backups/D")]) == LinkedFiles(isWhole: false))
    }

    /// The new index is read while it is open, with its last changes in a log.
    @Test func anOpenIndexIsReadWithItsLog() throws {
        let database = try RebuiltDatabase()
        database.index("Database.sql", [(nil, "/a/1.dcm")])
        var handle: OpaquePointer?
        #expect(sqlite3_open(database.path("Database.sql"), &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        #expect(sqlite3_exec(handle, "PRAGMA journal_mode=WAL; INSERT INTO ZIMAGE (ZPATHSTRING) VALUES ('/a/2.dcm');", nil, nil, nil) == SQLITE_OK)
        #expect(IndexFileProbe.linkedFiles(ofIndexAtPath: database.path("Database.sql")) == LinkedFiles(paths: ["/a/1.dcm", "/a/2.dcm"]))
    }
}
