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

@Suite struct SharedUploadQueueTests {

    private func file(_ name: String) -> SharedUpload {
        SharedUpload(path: "/tmp/" + name, generatedByViewer: true)
    }

    @Test func aFileWithoutAnAnswerIsSentAgainAndToldOnce() {
        let queue = SharedUploadQueue(folder: nil), roi = file("roi.dcm")
        #expect(queue.keep(unanswered: [roi], refused: []) == .sentAgain)
        for _ in 0..<5 {
            #expect(queue.takeAll() == [roi])
            #expect(queue.takeAll().isEmpty, "two attempts sent the same file")
            #expect(queue.keep(unanswered: [roi], refused: []) == nil)
        }
        // Another sending arrives while this file still waits: the server is known to be away for it.
        queue.arrived()
        #expect(queue.keep(unanswered: [file("next.dcm")], refused: []) == nil)
        #expect(queue.takeAll().count == 2)
        queue.arrived()
        #expect(queue.keep(unanswered: [roi], refused: []) == .sentAgain)
    }

    @Test func aFileTheServerNeverFilesIsNotSentForEver() {
        let queue = SharedUploadQueue(folder: nil)
        #expect(queue.keep(unanswered: [], refused: [file("roi.dcm")]) == .sentAgain)
        var attempts = 1
        var last: SharedUploadQueue.Notice?
        while case let waiting = queue.takeAll(), !waiting.isEmpty {
            attempts += 1
            last = queue.keep(unanswered: [], refused: waiting)
        }
        #expect(attempts == SharedUploadQueue.attempts && last == .notTaken)
        #expect(queue.keep(unanswered: [file("next.dcm")], refused: []) == .sentAgain, "the next failure is not told")
    }

    @Test func anAttemptWithoutAnAnswerIsNoRefusal() {
        let queue = SharedUploadQueue(folder: nil)
        _ = queue.keep(unanswered: [], refused: [file("roi.dcm")])
        for _ in 0..<10 { _ = queue.keep(unanswered: queue.takeAll(), refused: []) }
        #expect(queue.takeAll().map(\.refusals) == [1])
    }

    @Test func aFileIsPendingUntilTheServerHasIt() {
        let queue = SharedUploadQueue(folder: nil), roi = file("roi.dcm"), other = file("other.dcm")
        #expect(!queue.isPending(fileAt: roi.path))
        // The sending under way, another of the same file beside it, and both over.
        queue.began([roi, other])
        queue.began([roi])
        queue.ended([roi])
        #expect(queue.isPending(fileAt: roi.path) && queue.isPending(fileAt: other.path))
        // One was delivered, the other waits, is sent again and arrives.
        _ = queue.keep(unanswered: [roi], refused: [])
        queue.ended([roi, other])
        #expect(queue.isPending(fileAt: roi.path) && !queue.isPending(fileAt: other.path))
        let again = queue.takeAll()
        queue.began(again)
        #expect(queue.isPending(fileAt: roi.path))
        queue.forget(again)
        queue.ended(again)
        #expect(!queue.isPending(fileAt: roi.path))
        // One the server does not take is only here.
        var refused = [roi]
        while !refused.isEmpty { _ = queue.keep(unanswered: [], refused: refused); refused = queue.takeAll() }
        #expect(queue.isPending(fileAt: roi.path))
    }

    // MARK: On disk

    /// A folder for one test: the folders of the servers, the temporary folder
    /// of a database, and one of the person.
    private struct Place {
        let root = URL.temporaryDirectory.appending(path: "shared-uploads-" + UUID().uuidString)
        var servers: URL { root.appending(path: "servers") }
        var temporary: URL { root.appending(path: "db") }

        init() throws { try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true) }

        func write(_ name: String, in folder: URL? = nil) throws -> String {
            let url = (folder ?? temporary).appending(path: name)
            try Data(name.utf8).write(to: url)
            return url.path
        }

        /// The queue of a server as another run of the application opens it.
        func nextRun(_ address: String = "10.0.0.1", port: Int = 8780) -> SharedUploadQueue {
            SharedUploadQueue(folder: SharedUploadsFolder(root: servers, address: address, port: port))
        }

        var left: [String] { FileManager.default.enumerator(atPath: servers.path)?.compactMap { $0 as? String }.filter { $0.contains(".") && $0.contains("/") } ?? [] }
    }

    private func contents(_ uploads: [SharedUpload]) -> [String] {
        uploads.map { (try? String(contentsOfFile: $0.path, encoding: .utf8)) ?? "none" }
    }

    @Test func whatWaitsOutlivesTheDatabaseAndTheRun() throws {
        let place = try Place()
        defer { try? FileManager.default.removeItem(at: place.root) }
        let sent = try ["b-roi.dcm", "a-capture.dcm"].map { SharedUpload(path: try place.write($0), generatedByViewer: $0 == "b-roi.dcm", images: 60, isTemporary: true) }
        let queue = SharedUploadQueue.opened(address: "10.0.0.1", port: 8780, root: place.servers)
        #expect(queue.keep(unanswered: sent, refused: []) == .sentAgain)
        // The database is released, and its folder with it.
        try FileManager.default.removeItem(at: place.temporary)
        let opened = SharedUploadQueue.opened(address: "10.0.0.1", port: 8780, root: place.servers)
        #expect(opened === queue)
        let waiting = opened.takeAll()
        #expect(contents(waiting) == ["b-roi.dcm", "a-capture.dcm"] && waiting.allSatisfy(\.isStillThere))
        #expect(waiting.map(\.generatedByViewer) == [true, false] && waiting.map(\.images) == [60, 60] && waiting.map(\.origin) == sent.map(\.path))
        #expect(SharedUploadQueue.opened(address: "10.0.0.1", port: 8780, root: place.servers).takeAll().isEmpty, "a file being sent is sent again by another opening")
        // The run ends before the server answers: the next one finds them, once.
        let next = place.nextRun()
        let left = next.takeAll()
        #expect(contents(left) == ["b-roi.dcm", "a-capture.dcm"] && left.map(\.images) == [60, 60])
        #expect(next.takeAll().isEmpty)
        // One fails again, and stays the same file; the other arrived.
        _ = next.keep(unanswered: Array(left.prefix(1)), refused: [])
        next.forget(Array(left.suffix(1)))
        let last = place.nextRun().takeAll()
        #expect(contents(last) == ["b-roi.dcm"])
        next.forget(last)
        #expect(place.nextRun().takeAll().isEmpty && place.left.isEmpty, "the folder keeps \(place.left)")
    }

    /// What else waits for a file, or reads it, is told by these at the next run.
    @Test func aFileThatWaitsKeepsWhereItWasAndItsName() throws {
        let place = try Place()
        defer { try? FileManager.default.removeItem(at: place.root) }
        let edited = try place.write("edited.dcm"), photo = try place.write("57.jpg"), scan = try place.write("58.png")
        ImportedFileOrigin(name: "wound 2.JPG", folderKey: "0a1b").write(at: photo)
        ImportedFileOrigin(name: "scan.tif", folderKey: "0a1b").write(at: scan)
        #expect(SharedUpload.name(ofFileAt: photo) == ImportedFileOrigin(name: "wound 2.JPG", folderKey: "0a1b"))
        #expect(SharedUpload.name(ofFileAt: scan).name == "58.png", "a name of another format says how to read the file")
        let uploads = [SharedUpload(path: edited, generatedByViewer: false, isTemporary: true),
                       SharedUpload(path: photo, generatedByViewer: false, isTemporary: true, name: SharedUpload.name(ofFileAt: photo))]
        #expect(place.nextRun().keep(unanswered: uploads, refused: []) == .sentAgain)
        try FileManager.default.removeItem(at: place.temporary)
        let next = place.nextRun()
        #expect(next.origins == [edited, photo] && next.directory?.path.hasPrefix(place.servers.path) == true)
        let waiting = next.takeAll()
        #expect(waiting.map(\.origin) == [edited, photo] && waiting.map(\.name) == [nil, ImportedFileOrigin(name: "wound 2.JPG", folderKey: "0a1b")])
        #expect(next.origins.isEmpty && SharedUploadQueue(folder: nil).directory == nil)
    }

    @Test func whatWaitsForAServerIsForNoOther() throws {
        let place = try Place()
        defer { try? FileManager.default.removeItem(at: place.root) }
        let upload = SharedUpload(path: try place.write("roi.dcm"), generatedByViewer: true, isTemporary: true)
        _ = SharedUploadQueue.opened(address: "10.0.0.1", port: 8780, root: place.servers).keep(unanswered: [upload], refused: [])
        for (address, port) in [("10.0.0.2", 8780), ("10.0.0.1", 8781), ("10.0.0.18780", 0), ("fe80::1%en0", 8780), ("../10.0.0.1", 8780)] {
            #expect(SharedUploadQueue.opened(address: address, port: port, root: place.servers).takeAll().isEmpty, "\(address):\(port)")
            #expect(place.nextRun(address, port: port).takeAll().isEmpty)
        }
        #expect(place.nextRun().takeAll().count == 1)
    }

    @Test func aFileOfThePersonIsSentAsItWasOrNotAtAll() throws {
        let place = try Place()
        defer { try? FileManager.default.removeItem(at: place.root) }
        let mine = place.root.appending(path: "disk")
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        let kept = SharedUpload(path: try place.write("IM0001", in: mine), generatedByViewer: false)
        let changed = SharedUpload(path: try place.write("IM0002", in: mine), generatedByViewer: false)
        _ = place.nextRun().keep(unanswered: [kept, changed], refused: [])
        // Another disk is mounted there, with a file of the same name.
        try Data("another patient".utf8).write(to: URL(filePath: changed.path))
        let next = place.nextRun(), waiting = next.takeAll()
        #expect(waiting.map(\.path) == [kept.path, changed.path] && waiting.map(\.isStillThere) == [true, false])
        next.forget(waiting)
        #expect(FileManager.default.fileExists(atPath: kept.path) && FileManager.default.fileExists(atPath: changed.path), "a file of the person was removed")
        #expect(place.left.isEmpty)
    }

    @Test func whatTheServerDidNotTakeIsOfferedOnceAtEachOpening() throws {
        let place = try Place()
        defer { try? FileManager.default.removeItem(at: place.root) }
        func open() -> SharedUploadQueue { .opened(address: "10.0.0.9", port: 8780, root: place.servers) }
        let queue = open()
        #expect(queue.keep(unanswered: [], refused: [SharedUpload(path: try place.write("roi.dcm"), generatedByViewer: true, isTemporary: true)]) == .sentAgain)
        var notices: [SharedUploadQueue.Notice?] = []
        for _ in 0..<5 { notices.append(queue.keep(unanswered: [], refused: queue.takeAll())) }
        #expect(notices == [nil, .notTaken, nil, nil, nil] && queue.takeAll().isEmpty)
        for queue in [open(), place.nextRun("10.0.0.9")] {
            let again = queue.takeAll()
            #expect(contents(again) == ["roi.dcm"], "the file was lost")
            #expect(queue.keep(unanswered: [], refused: again) == nil && queue.takeAll().isEmpty)
        }
    }
}
