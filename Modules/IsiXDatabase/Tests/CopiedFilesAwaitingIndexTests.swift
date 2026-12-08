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

@Suite struct CopiedFilesAwaitingIndexTests {

    /// A database folder with a data folder and `count` files copied into it.
    private func database(files count: Int) throws -> (folder: String, journal: CopiedFilesJournal, files: [String]) {
        let folder = (NSTemporaryDirectory() as NSString).appendingPathComponent("copied-awaiting-" + UUID().uuidString)
        let data = (folder as NSString).appendingPathComponent("DATABASE.noindex")
        let numbered = (data as NSString).appendingPathComponent("10000")
        try FileManager.default.createDirectory(atPath: numbered, withIntermediateDirectories: true)
        var files: [String] = []
        for number in 0..<count {
            let path = (numbered as NSString).appendingPathComponent("\(number).dcm")
            try Data("copy \(number)".utf8).write(to: URL(fileURLWithPath: path))
            files.append(path)
        }
        return (folder, CopiedFilesJournal(databaseFolder: folder, dataFolder: data), files)
    }

    /// The batches in the folder of the journal.
    private func written(_ journal: CopiedFilesJournal) -> [CopiedFilesJournal.Entry] {
        ((try? FileManager.default.contentsOfDirectory(atPath: journal.folder)) ?? []).sorted()
            .map { CopiedFilesJournal.Entry(path: (journal.folder as NSString).appendingPathComponent($0)) }
    }

    @Test func eachFileIsWrittenDownAsSoonAsItIsCopied() throws {
        let (folder, journal, files) = try database(files: 5)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let copied = CopiedFilesAwaitingIndex(journal: journal, preset: "sourceCopy")
        #expect(written(journal).isEmpty)
        for (index, file) in files.enumerated() {
            copied.add(file)
            // What a launch after a crash here would read: every file copied so far, in one batch.
            let entries = written(journal)
            #expect(entries.count == 1)
            #expect(journal.read(entries[0]) == CopiedFilesJournal.Batch(preset: "sourceCopy", files: Array(files.prefix(index + 1))))
            #expect(copied.isWrittenDown)
        }
        #expect(copied.files == files)
        #expect(copied.count == 5)
        // Nothing waits: writing down again writes nothing more.
        copied.writeDown()
        #expect(written(journal).count == 1)
        copied.settle(ran: true, cancelled: false)
    }

    @Test func writingDownCostsLittleBesideACopy() throws {
        let (folder, journal, _) = try database(files: 0)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let copied = CopiedFilesAwaitingIndex(journal: journal, preset: "sourceCopy")
        let data = (journal.dataFolder as NSString).appendingPathComponent("10000")
        let paths = (0..<3_000).map { (data as NSString).appendingPathComponent("\($0).dcm") }
        let clock = ContinuousClock()
        let spent = clock.measure { paths.forEach(copied.add) }
        // Copying 3,000 files takes seconds; writing them down, a few hundredths.
        #expect(spent < .seconds(1), "3,000 files written down in \(spent)")
        let entries = written(journal)
        #expect(entries.count == 1)
        let size = (try? FileManager.default.attributesOfItem(atPath: entries[0].path)[.size] as? Int) ?? 0
        #expect(size > 3_000 * 10)
        copied.settle(ran: true, cancelled: false)
        #expect(!FileManager.default.fileExists(atPath: journal.folder))
    }

    @Test func anIndexingThatRanToTheEndStrikesEverythingOut() throws {
        let (folder, journal, files) = try database(files: 3)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let copied = CopiedFilesAwaitingIndex(journal: journal, preset: "sourceCopy")
        files.forEach(copied.add)
        copied.writeDown()
        #expect(written(journal).count == 1)
        copied.settle(ran: true, cancelled: false)
        #expect(!FileManager.default.fileExists(atPath: journal.folder))
        #expect(copied.files.isEmpty)
        // The copies are not the journal's to remove.
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0) })
    }

    @Test func anIndexingCutShortOrNotRunLeavesTheFilesWrittenDown() throws {
        for (ran, cancelled) in [(true, true), (false, false)] {
            let (folder, journal, files) = try database(files: 2)
            defer { try? FileManager.default.removeItem(atPath: folder) }
            let copied = CopiedFilesAwaitingIndex(journal: journal, preset: "sourceCopy")
            files.forEach(copied.add)
            copied.writeDown()
            copied.settle(ran: ran, cancelled: cancelled)
            let entries = written(journal)
            #expect(entries.count == 1)
            #expect(journal.read(entries[0])?.files == files)
            // No longer this copy's: a later indexing of the same copy does not strike them out.
            #expect(copied.files.isEmpty)
            copied.settle(ran: true, cancelled: false)
            #expect(written(journal).count == 1)
        }
    }

    @Test func theNextFilesOfTheSameCopyGoToABatchOfTheirOwn() throws {
        let (folder, journal, files) = try database(files: 3)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let copied = CopiedFilesAwaitingIndex(journal: journal, preset: "sourceCopy")
        copied.add(files[0])
        copied.settle(ran: false, cancelled: false)
        let left = try #require(written(journal).first)
        copied.add(files[1])
        copied.add(files[2])
        let entries = written(journal)
        #expect(entries.count == 2)
        let next = try #require(entries.first { $0 != left })
        #expect(journal.read(left)?.files == [files[0]])
        #expect(journal.read(next)?.files == [files[1], files[2]])
        copied.settle(ran: true, cancelled: false)
        #expect(written(journal) == [left])
    }

    @Test func withoutAJournalTheFilesAreOnlyCounted() throws {
        let copied = CopiedFilesAwaitingIndex(journal: nil, preset: "sourceCopy")
        copied.add("/nowhere/1.dcm")
        copied.add("/nowhere/2.dcm")
        copied.writeDown()
        #expect(copied.files == ["/nowhere/1.dcm", "/nowhere/2.dcm"])
        #expect(!copied.isWrittenDown)
        copied.settle(ran: true, cancelled: false)
        #expect(copied.count == 0)
    }

    @Test func aJournalThatCannotBeWrittenLeavesTheFilesToTheCopy() throws {
        let (folder, _, files) = try database(files: 2)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        // The folder of the batches cannot be made: a file has its name.
        let journal = CopiedFilesJournal(databaseFolder: folder, dataFolder: (folder as NSString).appendingPathComponent("DATABASE.noindex"))
        try Data().write(to: URL(fileURLWithPath: journal.folder))
        let copied = CopiedFilesAwaitingIndex(journal: journal, preset: "sourceCopy")
        files.forEach(copied.add)
        copied.writeDown()
        #expect(!copied.isWrittenDown)
        #expect(copied.files == files)
        copied.settle(ran: true, cancelled: false)
        #expect(copied.count == 0)
    }
}
