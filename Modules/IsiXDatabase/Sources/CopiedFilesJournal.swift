//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Darwin
import Foundation
import Synchronization

/// The files an import copied into the data folder of a database, or moved
/// there from its incoming folder, and has not indexed yet, written down in the
/// database folder.
///
/// An import copies a batch of files and then indexes it. Between the two the
/// files are in the data folder with no row, and whatever ends the process
/// there (quitting, which cancels the indexing and waits for it only so long,
/// a crash, the power) left them so for good: nothing looks in the data folder
/// for files the index does not have unless the user asks. Each batch is
/// therefore written down once it is copied and struck out once it is indexed.
/// What a launch finds written down was left by a run that ended in between,
/// and is indexed then, once: a file that ends the process that reads it would
/// end each launch, so the attempt is marked, and a batch whose attempt never
/// ended is left to the user.
///
/// A batch is a file in a folder of the database folder, beside the data
/// folder: each import writes and removes its own, so that imports running
/// together share nothing. It is a property list written at once, or a list
/// that grows a line at a time as the files are copied (`GrowingBatch`). The
/// files are kept by their path inside the data folder, so that a database
/// folder that was moved or renamed is still read right, and they are read
/// back inside the data folder as the database names it, which is how the
/// index tells a file it keeps by its number from one it only points to.
public struct CopiedFilesJournal: Sendable {
    /// The folder of the database folder that holds the batches.
    public static let folderName = "COPIED.noindex"

    /// The extensions of a batch written at once and of one that grows.
    static let propertyListExtension = "plist"
    static let growingExtension = "copied"
    /// Added to the name of a batch: the mark that indexing it again began.
    static let attemptExtension = "tried"

    /// One batch written down.
    public struct Entry: Hashable, Sendable {
        /// The path of its property list.
        public let path: String
    }

    /// What a batch holds.
    public struct Batch: Equatable, Sendable {
        /// The name of the options the import indexed with.
        public let preset: String
        /// The complete paths of its files that are still there.
        public let files: [String]
    }

    /// The batches this process wrote and has not struck out: an import of
    /// this run still has them, indexed or about to be.
    private static let ofThisRun = Mutex<Set<String>>([])

    public let folder: String
    /// The data folder as the database names it: the index keeps by its
    /// number only a file whose path begins with that very name, so a file is
    /// read back under it, not under another spelling of the same folder
    /// (`/private/var` and `/var`, for one).
    public let dataFolder: String
    /// `dataFolder` and a slash: what a file inside it begins with.
    private let dataPrefix: String

    /// `databaseFolder` holds the data folder `dataFolder`.
    public init(databaseFolder: String, dataFolder: String) {
        folder = (databaseFolder as NSString).appendingPathComponent(Self.folderName)
        self.dataFolder = dataFolder.count > 1 && dataFolder.hasSuffix("/") ? String(dataFolder.dropLast()) : dataFolder
        dataPrefix = self.dataFolder.hasSuffix("/") ? self.dataFolder : self.dataFolder + "/"
    }

    /// The path kept for `file`: inside the data folder when it is there,
    /// under any spelling of it.
    func kept(_ file: String) -> String {
        func inside(_ path: String, _ base: String) -> String? {
            let prefix = base.hasSuffix("/") ? base : base + "/"
            return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
        }
        // The spelling the database gives first, byte by byte, as the copies
        // are named from it: written down at each file copied, it is the
        // common case and must cost little. Standardizing asks the file system.
        let bytes = file.utf8, prefix = dataPrefix.utf8
        if bytes.count > prefix.count, bytes.starts(with: prefix) {
            return String(decoding: bytes.dropFirst(prefix.count), as: UTF8.self)
        }
        if let relative = inside(file, dataFolder) { return relative }
        let standard = (file as NSString).standardizingPath
        return inside(standard, (dataFolder as NSString).standardizingPath) ?? standard
    }

    /// The complete path of a file kept as `kept`.
    func complete(_ kept: String) -> String {
        kept.hasPrefix("/") ? kept : (dataFolder as NSString).appendingPathComponent(kept)
    }

    /// Writes down a batch of copied files, to be indexed with the options
    /// called `preset`. Nil when there is nothing to write or it could not be
    /// written: the import goes on as it did without the journal.
    public func record(_ files: [String], preset: String) -> Entry? {
        guard !files.isEmpty else { return nil }
        let content: [String: Any] = ["preset": preset, "files": files.map(kept)]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: content, format: .binary, options: 0) else { return nil }
        let path = newBatchPath(Self.propertyListExtension)
        // Twice: another import may have removed the folder, empty, between
        // its making and the writing.
        for _ in 0..<2 {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: nil)
            Self.ofThisRun.withLock { _ = $0.insert(path) }
            if (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil {
                return Entry(path: path)
            }
            Self.ofThisRun.withLock { _ = $0.remove(path) }
        }
        return nil
    }

    private func newBatchPath(_ pathExtension: String) -> String {
        (folder as NSString).appendingPathComponent(UUID().uuidString + "." + pathExtension)
    }

    /// Begins a batch that grows as the files are copied, to be indexed with
    /// the options called `preset`. Nil when it could not be written: the
    /// import goes on as it did without the journal.
    public func begin(preset: String) -> GrowingBatch? {
        let path = newBatchPath(Self.growingExtension)
        // Twice, as `record`.
        for _ in 0..<2 {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: nil)
            Self.ofThisRun.withLock { _ = $0.insert(path) }
            let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_APPEND | O_CLOEXEC, 0o644)
            if descriptor >= 0 {
                let batch = GrowingBatch(journal: self, entry: Entry(path: path), descriptor: descriptor)
                if batch.write(preset.replacingOccurrences(of: "\n", with: " ") + "\n") { return batch }
                batch.close()
                try? FileManager.default.removeItem(atPath: path)
            }
            Self.ofThisRun.withLock { _ = $0.remove(path) }
        }
        return nil
    }

    /// A batch written down as its files come: the name of its options on the
    /// first line, then a file a line, each added by one write to a file kept
    /// open. What is written is the system's once the write returns: a crash
    /// of the process loses none of it, and a line it cut short names no file.
    /// For one thread: the import that began it.
    public final class GrowingBatch {
        public let entry: Entry
        private let journal: CopiedFilesJournal
        private var descriptor: Int32

        fileprivate init(journal: CopiedFilesJournal, entry: Entry, descriptor: Int32) {
            self.journal = journal
            self.entry = entry
            self.descriptor = descriptor
        }

        deinit { close() }

        /// Adds `files`; false when they could not all be written, and the
        /// batch is to be closed. A file is written down under one line.
        public func add(_ files: [String]) -> Bool {
            guard !files.isEmpty else { return true }
            var lines = ""
            for file in files {
                let name = journal.kept(file)
                // A new line inside a name would end its line early.
                lines += name.utf8.contains(10) ? name.replacingOccurrences(of: "\n", with: " ") : name
                lines += "\n"
            }
            return write(lines)
        }

        fileprivate func write(_ text: String) -> Bool {
            guard descriptor >= 0 else { return false }
            let bytes = Array(text.utf8)
            var offset = 0
            while offset < bytes.count {
                let written = bytes.withUnsafeBytes { buffer in
                    Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                }
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }

        /// Closes the file; the batch stays written down until it is struck out.
        public func close() {
            guard descriptor >= 0 else { return }
            Darwin.close(descriptor)
            descriptor = -1
        }
    }

    /// Takes a batch an earlier run left as one of this run, which is about
    /// to index it: it is tried once, and stays written down for the next
    /// launch unless it is struck out.
    public func adopt(_ entry: Entry) {
        Self.ofThisRun.withLock { _ = $0.insert(entry.path) }
    }

    private func attemptMark(_ entry: Entry) -> String { entry.path + "." + Self.attemptExtension }

    /// Marks that indexing a batch an earlier run left is about to begin. The
    /// mark stays if the process ends meanwhile.
    public func beginAttempt(_ entry: Entry) {
        FileManager.default.createFile(atPath: attemptMark(entry), contents: nil)
    }

    /// The attempt came to an end, whatever it indexed: the process was not
    /// ended by it.
    public func endAttempt(_ entry: Entry) {
        try? FileManager.default.removeItem(atPath: attemptMark(entry))
    }

    /// Whether an earlier run began to index the batch and ended before it had done.
    public func wasInterruptedInAttempt(_ entry: Entry) -> Bool {
        FileManager.default.fileExists(atPath: attemptMark(entry))
    }

    /// Strikes a batch out: its files are indexed, or were disposed of. The
    /// folder goes with its last batch.
    public func clear(_ entry: Entry) {
        try? FileManager.default.removeItem(atPath: entry.path)
        endAttempt(entry)
        Self.ofThisRun.withLock { _ = $0.remove(entry.path) }
        // Fails, as it should, while the folder holds another batch.
        rmdir(folder)
    }

    /// The batches a run that ended left written down, oldest first: those in
    /// the folder that no import of this run has.
    public func entriesLeftByEarlierRuns() -> [Entry] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        let batches: Set<String> = [Self.propertyListExtension, Self.growingExtension]
        let paths = names.filter { batches.contains(($0 as NSString).pathExtension) }
            .map { (folder as NSString).appendingPathComponent($0) }
        let own = Self.ofThisRun.withLock { $0 }
        return paths.filter { !own.contains($0) }
            .sorted { Self.written($0) < Self.written($1) }
            .map(Entry.init(path:))
    }

    private static func written(_ path: String) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
    }

    /// What `entry` holds, or nil when it cannot be read. A file written
    /// down twice is read once.
    public func read(_ entry: Entry) -> Batch? {
        guard let data = FileManager.default.contents(atPath: entry.path) else { return nil }
        let preset: String
        let files: [String]
        if (entry.path as NSString).pathExtension == Self.growingExtension {
            var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
            guard !lines.isEmpty else { return nil }
            preset = lines.removeFirst()
            files = lines.filter { !$0.isEmpty }
        } else {
            guard let content = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let listed = content["files"] as? [String] else { return nil }
            preset = content["preset"] as? String ?? ""
            files = listed
        }
        var seen = Set<String>()
        let present = files.map(complete).filter { seen.insert($0).inserted && FileManager.default.fileExists(atPath: $0) }
        return Batch(preset: preset, files: present)
    }

    /// The files of `batch` still to index: those the index does not have,
    /// given the complete paths of the files it has. A run can end after
    /// saving the index and before striking the batch out, and a file the
    /// index has is not imported a second time.
    public static func toIndex(_ batch: Batch, indexed: Set<String>) -> [String] {
        UnindexedFileRules.unindexed(batch.files, indexed: indexed)
    }

    /// Whether a batch may be struck out after an attempt to index it: when
    /// the indexing ran and was not cancelled. A cancelled one stopped before
    /// some of its files, which stay written down for the next launch.
    public static func isIndexed(ran: Bool, cancelled: Bool) -> Bool {
        ran && !cancelled
    }
}
