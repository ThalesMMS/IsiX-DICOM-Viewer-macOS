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

/// What became of the files of an archive the user gave to the import.
public struct ImportedArchiveOutcome: Equatable, Sendable {
    /// How many of its files the database took.
    public var accepted: Int
    /// The files it did not take, by their path inside the archive, sorted.
    public var refused: [String]

    public init(accepted: Int, refused: [String]) {
        self.accepted = accepted
        self.refused = refused
    }

    /// Whether the archive holds nothing that is not in the database.
    public var isWhole: Bool { refused.isEmpty && accepted > 0 }

    /// The files refused, one a line: the first `limit`, then how many are left.
    public func refusedNames(limit: Int = 10) -> (names: [String], others: Int) {
        // One name more than the limit takes the line that would count it.
        guard refused.count > limit + 1 else { return (refused, 0) }
        return (Array(refused.prefix(limit)), refused.count - limit)
    }
}

/// Follows each file of an archive the user gave, from the import folder to the
/// database, and says once, when none is left on its way, what became of them.
///
/// The archive is the only other copy of a file the import refuses, and the
/// import deletes what it refuses: nobody may offer to delete the archive before
/// this has answered. The import takes several scans, renames what it takes, and
/// sends some files to be converted, which come back later under another name. So
/// a file is known by the path it is at now: who moves it says so with `moved`,
/// and only a file somebody said was accepted counts as such. A path this does
/// not follow is ignored, so the import says everything it does. Any thread.
public final class ImportedArchiveTracker: Sendable {
    /// One for the process: the scan, the indexer and the conversion of a
    /// database run on instances and threads of their own.
    public static let shared = ImportedArchiveTracker()

    /// A file of an archive on its way to another computer, which has to
    /// confirm it: whoever sends it holds this until then, since what is sent
    /// has a path of its own, and two files may be sent from the same one.
    public struct SentFile: Sendable {
        fileprivate let file: File
    }

    fileprivate struct File: Sendable {
        var archive: Int
        /// Its path inside the archive.
        var name: String
    }
    private struct Archive: Sendable {
        var onTheirWay = 0
        var accepted = 0
        var refused: Set<String> = []
        let finish: @Sendable (ImportedArchiveOutcome) -> Void
    }
    private struct State: Sendable {
        var files: [String: File] = [:]
        var archives: [Int: Archive] = [:]
        var serial = 0

        mutating func add(_ file: File, at path: String) {
            files[path] = file
            archives[file.archive]?.onTheirWay += 1
        }
    }
    private let state = Mutex(State())

    public init() {}

    // MARK: The contents

    /// The files below `folder` the user would miss, by their path in it. Left
    /// out: what the scan of the import folder removes as litter or hidden, a
    /// DICOMDIR, which indexes a medium and is no part of the exam, and a file
    /// of no bytes.
    public static func contents(of folder: String) -> [String] {
        guard let items = FileManager.default.enumerator(atPath: folder) else { return [] }
        var files: [String] = []
        while let item = items.nextObject() as? String {
            let attributes = items.fileAttributes
            let type = attributes?[.type] as? FileAttributeType
            guard IncomingScanRules.entry(named: (item as NSString).lastPathComponent) == .candidate else {
                // After a file, this would skip the rest of the folder it is in.
                if type == .typeDirectory { items.skipDescendants() }
                continue
            }
            if type == .typeDirectory || MediaScanRules.dicomdir(in: [item]) != nil { continue }
            if type == .typeRegular, (attributes?[.size] as? NSNumber)?.int64Value == 0 { continue }
            files.append(item)
        }
        return files
    }

    /// Follows `files`, which an archive was expanded to in `folder`. Called
    /// before the folder is where the import finds it. `finish` gets the
    /// outcome, on the thread that settles the last file. False when there is
    /// nothing to follow, and `finish` is never called.
    @discardableResult
    public func follow(_ files: [String], in folder: String, finish: @escaping @Sendable (ImportedArchiveOutcome) -> Void) -> Bool {
        guard !files.isEmpty else { return false }
        state.withLock { state in
            state.serial += 1
            state.archives[state.serial] = Archive(finish: finish)
            for name in files {
                state.add(File(archive: state.serial, name: name), at: (folder as NSString).appendingPathComponent(name))
            }
        }
        return true
    }

    /// The folder `follow` was told of was not published: its files are forgotten.
    public func forget(_ files: [String], in folder: String) {
        state.withLock { state in
            for name in files {
                guard let file = state.files.removeValue(forKey: (folder as NSString).appendingPathComponent(name)) else { continue }
                state.archives[file.archive] = nil
            }
        }
    }

    /// Whether the file at `path` is of an archive and not settled yet.
    public func follows(_ path: String) -> Bool {
        state.withLock { $0.files[path] != nil }
    }

    // MARK: On the way

    public func moved(_ source: String, to destination: String) {
        guard source != destination else { return }
        state.withLock { state in
            if let file = state.files.removeValue(forKey: source) { state.files[destination] = file }
        }
    }

    /// The file at `path` shares what becomes of the one at `other`: the image
    /// of a header, which goes into the database with it.
    public func attached(_ path: String, to other: String) {
        state.withLock { state in
            guard let file = state.files[path], path != other, state.files[other]?.archive == file.archive else { return }
            state.files[path] = nil
            state.archives[file.archive]?.onTheirWay -= 1
        }
    }

    /// The file at `path` goes to the database of another computer: it is no
    /// longer followed by its path, and is settled by `accepted` or `refused`
    /// with what this answers. Nil when it is not of an archive.
    public func sent(_ path: String) -> SentFile? {
        state.withLock { $0.files.removeValue(forKey: path).map(SentFile.init) }
    }

    /// The file at `path` was replaced by `parts`, which are followed instead of it.
    public func split(_ path: String, into parts: [String]) {
        replace(path) { name in parts.map { ($0, name) } }
    }

    /// The archive at `path`, found inside the one followed, was expanded to
    /// `files` in `folder`.
    public func expanded(_ path: String, to files: [String], in folder: String) {
        replace(path) { name in
            files.map { ((folder as NSString).appendingPathComponent($0), (name as NSString).appendingPathComponent($0)) }
        }
    }

    private func replace(_ path: String, with parts: (String) -> [(path: String, name: String)]) {
        settle { state in
            guard let file = state.files.removeValue(forKey: path) else { return [] }
            for part in parts(file.name) { state.add(File(archive: file.archive, name: part.name), at: part.path) }
            state.archives[file.archive]?.onTheirWay -= 1
            return [file.archive]
        }
    }

    // MARK: Settled

    /// The database has what the files at `paths` hold.
    public func accepted(_ paths: [String]) {
        settled({ state in paths.compactMap { state.files.removeValue(forKey: $0) } }) { archive, _ in archive.accepted += 1 }
    }

    /// The other computer has these files.
    public func accepted(_ sent: [SentFile]) {
        settled({ _ in sent.map(\.file) }) { archive, _ in archive.accepted += 1 }
    }

    /// The database does not have what the files at `paths` hold, wherever
    /// they went.
    public func refused(_ paths: [String]) {
        settled({ state in paths.compactMap { state.files.removeValue(forKey: $0) } }) { archive, name in archive.refused.insert(name) }
    }

    /// The other computer did not confirm these files.
    public func refused(_ sent: [SentFile]) {
        settled({ _ in sent.map(\.file) }) { archive, name in archive.refused.insert(name) }
    }

    private func settled(_ files: (inout State) -> [File], _ record: (inout Archive, String) -> Void) {
        settle { state in
            var touched = Set<Int>()
            for file in files(&state) where state.archives[file.archive] != nil {
                state.archives[file.archive]!.onTheirWay -= 1
                record(&state.archives[file.archive]!, file.name)
                touched.insert(file.archive)
            }
            return touched
        }
    }

    /// Makes `change`, which answers the archives it touched, and tells those
    /// with no file left on its way, outside the lock.
    private func settle(_ change: (inout State) -> Set<Int>) {
        let done = state.withLock { state in
            change(&state).compactMap { serial -> Archive? in
                guard state.archives[serial]?.onTheirWay == 0 else { return nil }
                return state.archives.removeValue(forKey: serial)
            }
        }
        for archive in done {
            archive.finish(ImportedArchiveOutcome(accepted: archive.accepted, refused: archive.refused.sorted()))
        }
    }
}
