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

/// The outcomes a tracker told, in order.
private final class ToldOutcomes: Sendable {
    private let told = Mutex<[ImportedArchiveOutcome]>([])
    var all: [ImportedArchiveOutcome] { told.withLock { $0 } }
    func add(_ outcome: ImportedArchiveOutcome) { told.withLock { $0.append(outcome) } }
}

@Suite struct ImportedArchiveTrackerTests {
    private let tracker = ImportedArchiveTracker()
    private let told = ToldOutcomes()

    private func follow(_ files: [String], in folder: String = "/in/unzip-1") {
        let told = told
        tracker.follow(files, in: folder) { told.add($0) }
    }

    @Test func tellsOnceAfterTheLastFileWithTheRefusedByName() {
        follow(["IM1", "IM2", "docs/laudo.pdf"])
        tracker.moved("/in/unzip-1/IM1", to: "/data/1.dcm")
        tracker.moved("/in/unzip-1/IM2", to: "/data/2.dcm")
        tracker.refused(["/in/unzip-1/docs/laudo.pdf"])
        // Where a file no longer is, and one of nobody's, settle nothing.
        tracker.accepted(["/in/unzip-1/IM1", "/data/1.dcm", "/data/other.dcm"])
        #expect(told.all.isEmpty)
        // Handed back by a cancelled pass, under a name of its own.
        tracker.moved("/data/2.dcm", to: "/in/IM2-1")
        tracker.refused(["/data/2.dcm"])
        #expect(told.all.isEmpty)
        #expect(tracker.follows("/in/IM2-1"))
        tracker.accepted(["/in/IM2-1"])
        #expect(told.all == [ImportedArchiveOutcome(accepted: 2, refused: ["docs/laudo.pdf"])])
        #expect(told.all.first?.isWhole == false)
        tracker.accepted(["/in/IM2-1"])
        #expect(told.all.count == 1)
    }

    @Test func archivesOfTheSameNamesDoNotMix() {
        follow(["IM1"], in: "/in/unzip-1")
        follow(["IM1"], in: "/in/unzip-2")
        tracker.accepted(["/in/unzip-2/IM1"])
        #expect(told.all == [ImportedArchiveOutcome(accepted: 1, refused: [])])
        #expect(told.all.first?.isWhole == true)
        tracker.refused(["/in/unzip-1/IM1"])
        #expect(told.all.last == ImportedArchiveOutcome(accepted: 0, refused: ["IM1"]))
    }

    @Test func aFileSentToAnotherComputerWaitsForItsAnswer() throws {
        follow(["IM1", "IM2", "IM3"])
        tracker.moved("/in/unzip-1/IM1", to: "/data/1.dcm")
        let first = try #require(tracker.sent("/data/1.dcm"))
        // The import counts what it gave the database as taken; what is sent is not yet.
        tracker.accepted(["/data/1.dcm", "/in/unzip-1/IM2"])
        #expect(!tracker.follows("/data/1.dcm") && tracker.sent("/data/1.dcm") == nil)
        // Another file sent from the same path.
        tracker.moved("/in/unzip-1/IM3", to: "/data/1.dcm")
        let other = try #require(tracker.sent("/data/1.dcm"))
        tracker.accepted([first])
        #expect(told.all.isEmpty)
        tracker.refused([other])
        #expect(told.all == [ImportedArchiveOutcome(accepted: 2, refused: ["IM3"])])
    }

    @Test func anImageFollowsItsHeaderAndPartsFollowTheirFile() {
        follow(["brain.hdr", "brain.img", "response"])
        tracker.attached("/in/unzip-1/brain.img", to: "/in/unzip-1/brain.hdr")
        tracker.accepted(["/in/unzip-1/brain.hdr"])
        tracker.split("/in/unzip-1/response", into: ["/in/a", "/in/b"])
        tracker.accepted(["/in/a"])
        #expect(told.all.isEmpty)
        tracker.refused(["/in/b"])
        #expect(told.all == [ImportedArchiveOutcome(accepted: 2, refused: ["response"])])
    }

    @Test func aFolderThatWasNotPublishedIsForgotten() {
        follow(["IM1", "IM2"])
        tracker.forget(["IM1", "IM2"], in: "/in/unzip-1")
        #expect(!tracker.follows("/in/unzip-1/IM1"))
        tracker.accepted(["/in/unzip-1/IM1", "/in/unzip-1/IM2"])
        #expect(told.all.isEmpty)
        #expect(!tracker.follow([], in: "/in/unzip-1") { _ in })
    }

    @Test func aLongListIsCutAndCounted() {
        let names = (1...12).map { String(format: "%02d.pdf", $0) }
        let cut = ImportedArchiveOutcome(accepted: 0, refused: names).refusedNames(limit: 10)
        #expect(cut.names == Array(names.prefix(10)) && cut.others == 2)
        let whole = ImportedArchiveOutcome(accepted: 0, refused: Array(names.prefix(11))).refusedNames(limit: 10)
        #expect(whole.names.count == 11 && whole.others == 0)
    }

    // MARK: On disk

    private func folder(_ files: [String: String]) throws -> String {
        let root = (NSTemporaryDirectory() as NSString).appendingPathComponent("archive-tracker-" + UUID().uuidString)
        for (name, content) in files {
            let path = (root as NSString).appendingPathComponent(name)
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(content.utf8).write(to: URL(fileURLWithPath: path))
        }
        return root
    }

    @Test func whatIsNoContentOfTheUserIsLeftOut() throws {
        let root = try folder(["DICOMDIR": "d", "ST1/IM1": "i", "ST1/laudo.pdf": "p", ".DS_Store": "s", "ST1/.DS_Store": "s", "ST1/._IM1": "a",
                               "__MACOSX/ST1/._IM1": "a", "__MACOSX/other": "a", ".hidden/IM2": "h", "empty": ""])
        defer { try? FileManager.default.removeItem(atPath: root) }
        #expect(ImportedArchiveTracker.contents(of: root).sorted() == ["ST1/IM1", "ST1/laudo.pdf"])
    }

    /// The conversion expands an archive found inside the one the user gave: the
    /// outer one is not settled before what the inner one held is.
    @Test func whatAnInnerArchiveHeldCountsForTheOuterOne() throws {
        let root = try folder(["exam/IM1": "i", "exam/laudo.pdf": "p", "incoming/kept": "k", "conversion/broken.zip": "not an archive"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        func path(_ name: String) -> String { (root as NSString).appendingPathComponent(name) }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-r", path("conversion/inner.zip"), "."]
        zip.currentDirectoryURL = URL(fileURLWithPath: path("exam"))
        try zip.run()
        zip.waitUntilExit()

        let shared = ImportedArchiveTracker.shared, told = told
        shared.follow(["cd/inner.zip", "broken.zip"], in: path("incoming/unzip-1")) { told.add($0) }
        shared.moved(path("incoming/unzip-1/cd/inner.zip"), to: path("conversion/inner.zip"))
        shared.moved(path("incoming/unzip-1/broken.zip"), to: path("conversion/broken.zip"))
        #expect(DecompressConversion.extractDICOMArchive(path("conversion/inner.zip"), to: path("incoming/inner.zip")) == .extracted)
        #expect(DecompressConversion.extractDICOMArchive(path("conversion/broken.zip"), to: path("incoming/broken.zip")) == .notExpanded)
        #expect(DecompressConversion.surrenderUnreadableArchive(path("conversion/broken.zip"), destination: path("incoming/broken.zip")))
        shared.accepted([path("incoming/inner.zip/IM1")])
        shared.refused([path("incoming/inner.zip/laudo.pdf")])
        #expect(told.all.isEmpty)
        shared.refused([path("incoming/broken.zip.horos-unexpanded")])
        #expect(told.all == [ImportedArchiveOutcome(accepted: 1, refused: ["broken.zip", "cd/inner.zip/laudo.pdf"])])
    }
}
