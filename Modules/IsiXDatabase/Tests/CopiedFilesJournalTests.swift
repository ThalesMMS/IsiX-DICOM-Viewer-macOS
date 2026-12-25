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

@Suite struct CopiedFilesJournalTests {

    /// A database folder with a data folder and `count` files copied into it.
    private func database(files count: Int) throws -> (folder: String, journal: CopiedFilesJournal, files: [String]) {
        let folder = (NSTemporaryDirectory() as NSString).appendingPathComponent("copied-journal-" + UUID().uuidString)
        let data = (folder as NSString).appendingPathComponent("DATABASE.noindex")
        let numbered = (data as NSString).appendingPathComponent("10000")
        try FileManager.default.createDirectory(atPath: numbered, withIntermediateDirectories: true)
        var files: [String] = []
        for number in 1...max(count, 1) where count > 0 {
            let path = (numbered as NSString).appendingPathComponent("\(number).dcm")
            try Data("copy \(number)".utf8).write(to: URL(fileURLWithPath: path))
            files.append(path)
        }
        return (folder, CopiedFilesJournal(databaseFolder: folder, dataFolder: data), files)
    }

    /// The same folder as another run of the application sees it: the batches
    /// a run wrote are its own only while it runs, so a batch is written by
    /// hand, as that run left it.
    private func leave(_ files: [String], preset: String, in journal: CopiedFilesJournal) throws -> CopiedFilesJournal.Entry {
        try FileManager.default.createDirectory(atPath: journal.folder, withIntermediateDirectories: true)
        let path = (journal.folder as NSString).appendingPathComponent(UUID().uuidString + ".plist")
        let content: [String: Any] = ["preset": preset, "files": files.map(journal.kept)]
        try PropertyListSerialization.data(fromPropertyList: content, format: .binary, options: 0).write(to: URL(fileURLWithPath: path))
        return CopiedFilesJournal.Entry(path: path)
    }

    @Test func aBatchOfThisRunIsNotLeftByAnEarlierOne() throws {
        let (folder, journal, files) = try database(files: 3)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let entry = try #require(journal.record(files, preset: "dragAndDropDICOM"))
        #expect(FileManager.default.fileExists(atPath: entry.path))
        #expect(journal.entriesLeftByEarlierRuns().isEmpty)
        #expect(journal.read(entry) == CopiedFilesJournal.Batch(preset: "dragAndDropDICOM", files: files))
    }

    @Test func aBatchIndexedIsStruckOutAndTheFolderGoesWithTheLast() throws {
        let (folder, journal, files) = try database(files: 4)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let first = try #require(journal.record(Array(files.prefix(2)), preset: "mediaCopyDICOM"))
        let second = try #require(journal.record(Array(files.suffix(2)), preset: "mediaCopyDICOM"))
        journal.clear(first)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: journal.folder))
        journal.clear(second)
        #expect(!FileManager.default.fileExists(atPath: journal.folder))
        // The copies are not the journal's to remove.
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0) })
    }

    @Test func whatARunLeftIsFoundWithItsFilesAndItsOptions() throws {
        let (folder, journal, files) = try database(files: 3)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let left = try leave(files, preset: "dragAndDropAnything", in: journal)
        let own = try #require(journal.record(files, preset: "dragAndDropDICOM"))
        #expect(journal.entriesLeftByEarlierRuns() == [left])
        #expect(journal.read(left) == CopiedFilesJournal.Batch(preset: "dragAndDropAnything", files: files))
        journal.clear(left)
        #expect(journal.entriesLeftByEarlierRuns().isEmpty)
        #expect(FileManager.default.fileExists(atPath: own.path))
        journal.clear(own)
    }

    @Test func aBatchLeftIsTriedOnceInARun() throws {
        let (folder, journal, files) = try database(files: 2)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let left = try leave(files, preset: "dragAndDropDICOM", in: journal)
        journal.adopt(left)
        // Its indexing raised, or quitting cut it short: still written down, and not found again by this run.
        #expect(journal.entriesLeftByEarlierRuns().isEmpty)
        #expect(FileManager.default.fileExists(atPath: left.path))
        journal.clear(left)
    }

    @Test func anAttemptTheProcessDidNotSurviveIsKnownToTheNextLaunch() throws {
        let (folder, journal, files) = try database(files: 2)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let left = try leave(files, preset: "incoming", in: journal)
        #expect(!journal.wasInterruptedInAttempt(left))
        journal.beginAttempt(left)
        // The process ends here: the batch is still found, once, with its files.
        #expect(journal.wasInterruptedInAttempt(left))
        #expect(journal.entriesLeftByEarlierRuns() == [left])
        #expect(journal.read(left)?.files == files)
        // Quitting cut the attempt short: it ended, and the next launch may try.
        journal.endAttempt(left)
        #expect(!journal.wasInterruptedInAttempt(left))
        journal.beginAttempt(left)
        journal.clear(left)
        #expect(!FileManager.default.fileExists(atPath: journal.folder))
    }

    @Test func aDatabaseFolderThatMovedIsStillReadRight() throws {
        let (folder, journal, files) = try database(files: 2)
        let moved = folder + "-moved"
        defer {
            try? FileManager.default.removeItem(atPath: folder)
            try? FileManager.default.removeItem(atPath: moved)
        }
        _ = try leave(files, preset: "mediaCopyAnything", in: journal)
        try FileManager.default.moveItem(atPath: folder, toPath: moved)
        let there = CopiedFilesJournal(databaseFolder: moved, dataFolder: (moved as NSString).appendingPathComponent("DATABASE.noindex"))
        let entry = try #require(there.entriesLeftByEarlierRuns().first)
        let expected = files.map { $0.replacingOccurrences(of: folder, with: moved) }
        #expect(there.read(entry)?.files == expected)
    }

    @Test func filesThatAreGoneAndFilesTheIndexHasAreNotIndexedAgain() throws {
        let (folder, journal, files) = try database(files: 4)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let left = try leave(files, preset: "dragAndDropDICOM", in: journal)
        // Refused by the validation, or a duplicate the import deleted.
        try FileManager.default.removeItem(atPath: files[0])
        let batch = try #require(journal.read(left))
        #expect(batch.files == Array(files.dropFirst()))
        // The run saved the index with this one and ended before striking the batch out.
        #expect(CopiedFilesJournal.toIndex(batch, indexed: [files[1]]) == [files[2], files[3]])
        #expect(CopiedFilesJournal.toIndex(batch, indexed: Set(files)).isEmpty)
    }

    @Test func aBatchThatCannotBeReadSaysSo() throws {
        let (folder, journal, _) = try database(files: 0)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try FileManager.default.createDirectory(atPath: journal.folder, withIntermediateDirectories: true)
        let path = (journal.folder as NSString).appendingPathComponent("broken.plist")
        try Data("not a property list".utf8).write(to: URL(fileURLWithPath: path))
        let entry = try #require(journal.entriesLeftByEarlierRuns().first)
        #expect(journal.read(entry) == nil)
        journal.clear(entry)
        #expect(!FileManager.default.fileExists(atPath: journal.folder))
    }

    @Test func nothingIsWrittenForNothingAndNothingIsFoundWithoutTheFolder() throws {
        let (folder, journal, _) = try database(files: 0)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        #expect(journal.record([], preset: "dragAndDropDICOM") == nil)
        #expect(!FileManager.default.fileExists(atPath: journal.folder))
        #expect(journal.entriesLeftByEarlierRuns().isEmpty)
    }

    @Test func filesAreReadBackUnderTheDataFolderAsTheDatabaseSpellsIt() throws {
        // A temporary folder is under /var, which is /private/var: the database may give either.
        let (folder, _, files) = try database(files: 2)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        // The database spells its folder the way standardizing does not.
        let spelled = { (path: String) in path.hasPrefix("/private/") ? path : "/private" + path }
        let other = { (path: String) in path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path }
        try #require(FileManager.default.fileExists(atPath: spelled(folder)) && FileManager.default.fileExists(atPath: other(folder)))
        let data = (spelled(folder) as NSString).appendingPathComponent("DATABASE.noindex")
        let journal = CopiedFilesJournal(databaseFolder: spelled(folder), dataFolder: data)
        // Copied under the database's spelling, and under the other one: both are kept inside the data folder.
        #expect(journal.kept(spelled(files[0])) == "10000/1.dcm")
        #expect(journal.kept(other(files[1])) == "10000/2.dcm")
        let left = try leave([spelled(files[0]), other(files[1])], preset: "sourceCopy", in: journal)
        // The index keeps by its number only a file under the data folder it names: the same spelling.
        #expect(journal.read(left)?.files == files.map(spelled))
        #expect(journal.read(left)?.files.allSatisfy { $0.hasPrefix(data + "/") } == true)
        journal.clear(left)
    }

    @Test func aGrowingBatchHasEachFileAsSoonAsItIsAdded() throws {
        let (folder, journal, files) = try database(files: 4)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let batch = try #require(journal.begin(preset: "sourceCopy"))
        #expect(FileManager.default.fileExists(atPath: batch.entry.path))
        #expect(journal.read(batch.entry) == CopiedFilesJournal.Batch(preset: "sourceCopy", files: []))
        #expect(batch.add([files[0]]))
        // Read while the batch is still open, as a launch after a crash reads it.
        #expect(journal.read(batch.entry)?.files == [files[0]])
        #expect(batch.add([files[1], files[2]]))
        // A file written down twice is indexed once.
        #expect(batch.add([files[1], files[3]]))
        #expect(journal.read(batch.entry) == CopiedFilesJournal.Batch(preset: "sourceCopy", files: files))
        // Of this run: not left by an earlier one, open or closed.
        #expect(journal.entriesLeftByEarlierRuns().isEmpty)
        batch.close()
        #expect(journal.entriesLeftByEarlierRuns().isEmpty)
        #expect(!batch.add([files[0]]))
        journal.clear(batch.entry)
        #expect(!FileManager.default.fileExists(atPath: journal.folder))
    }

    @Test func aGrowingBatchARunLeftIsFoundAndALineCutShortNamesNoFile() throws {
        let (folder, journal, files) = try database(files: 2)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        // As a run that crashed while writing its third line left it.
        try FileManager.default.createDirectory(atPath: journal.folder, withIntermediateDirectories: true)
        let path = (journal.folder as NSString).appendingPathComponent(UUID().uuidString + ".copied")
        try Data("sourceCopy\n10000/1.dcm\n10000/2.dcm\n10000/2".utf8).write(to: URL(fileURLWithPath: path))
        let entry = try #require(journal.entriesLeftByEarlierRuns().first)
        #expect(entry.path == path)
        #expect(journal.read(entry) == CopiedFilesJournal.Batch(preset: "sourceCopy", files: files))
        journal.clear(entry)
        #expect(!FileManager.default.fileExists(atPath: journal.folder))
    }

    @Test func aBatchIsStruckOutOnlyWhenItsIndexingRanToTheEnd() {
        #expect(CopiedFilesJournal.isIndexed(ran: true, cancelled: false))
        // Quitting cancelled the indexing part way.
        #expect(!CopiedFilesJournal.isIndexed(ran: true, cancelled: true))
        // No context to index on.
        #expect(!CopiedFilesJournal.isIndexed(ran: false, cancelled: false))
    }
}
