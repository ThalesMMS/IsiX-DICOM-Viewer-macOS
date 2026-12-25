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

/// Whether a file of the incoming folder is whole.
///
/// The Finder, `scp`, `mv` between volumes and a network share write a file
/// there under its own name, for as long as the copy takes. Taken meanwhile,
/// a ZIP file or a DICOM file is damaged: the import refuses it and deletes it,
/// and of a file that was moved nothing may be left. Nothing on disk says that a
/// copy is going on, so a file is left alone while it changes: until some seconds
/// after its last change, and until it is as the scan before found it.
///
/// What the application puts there it writes elsewhere and renames into place.
/// It says so with `published`, and the scan takes such a file at once. The file
/// is known by its number on its volume, which a rename keeps: it is said before
/// the rename, whatever name the file ends with, and never of another file that
/// has the name.
///
/// It also keeps which files that cannot be read were told of: such a file stays
/// in the folder and is met by every scan. Any thread.
public final class IncomingArrivals: Sendable {
    /// One for the process: the listener, the downloads and the conversion
    /// publish, and the scan of each database looks.
    public static let shared = IncomingArrivals()

    /// How long a file must have been left unchanged, in seconds. A copy
    /// that goes on writes many times in it.
    public static let quietPeriod: TimeInterval = 5

    /// What a scan sees of a file that a copy changes.
    public struct State: Equatable, Sendable {
        public let size: Int64
        public let modified: Date

        public init(size: Int64, modified: Date) {
            self.size = size
            self.modified = modified
        }
    }

    /// Whether a file is whole. `before` is how the scans before found it, and
    /// since when, nil for one never seen. A file dated in the future, as a clock
    /// of another computer or a copy that keeps dates may leave it, is whole
    /// once it has been seen unchanged for the quiet period.
    public static func isWhole(_ state: State, before: (state: State, since: Date)?, now: Date) -> Bool {
        if let before {
            guard before.state == state else { return false }
            if now.timeIntervalSince(before.since) >= quietPeriod { return true }
        }
        return now.timeIntervalSince(state.modified) >= quietPeriod
    }

    private struct FileNumber: Hashable {
        let volume: UInt64
        let file: UInt64
    }

    private struct Known {
        var published: Set<FileNumber> = []
        /// The files left to a later scan, by path.
        var waiting: [String: (state: State, since: Date)] = [:]
        /// The files the person was told of, by path.
        var told: [String: FileNumber] = [:]
    }
    private let known = Mutex(Known())
    /// Past it the files said are forgotten, and wait as any other: one that is
    /// deleted before a scan finds it would stay here for good.
    static let capacity = 200_000

    public init() {}

    /// The file at `path` is whole, and is about to be renamed into the
    /// incoming folder, or is already there.
    public func published(_ path: String) {
        guard let number = Self.number(ofFileAt: path) else { return }
        known.withLock {
            if $0.published.count >= Self.capacity { $0.published.removeAll() }
            $0.published.insert(number)
        }
    }

    /// Whether the scan may take the file at `path`, whose attributes are
    /// `attributes`, or are read when it has none at hand. One it may not take is
    /// remembered as it is now. `isExpanded` says whether the application put
    /// it there with the folder an archive was expanded into, and is asked only
    /// of a file that would wait.
    public func isWhole(_ path: String, attributes: [FileAttributeKey: Any]? = nil, now: Date = Date(),
                        isExpanded: () -> Bool = { false }) -> Bool {
        guard let attributes = attributes ?? (try? FileManager.default.attributesOfItem(atPath: path)) else { return true }
        let number = FileNumber(volume: (attributes[.systemNumber] as? NSNumber)?.uint64Value ?? 0,
                                file: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
        let state = State(size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                          modified: attributes[.modificationDate] as? Date ?? .distantPast)
        let whole = known.withLock { known in
            let before = known.waiting.removeValue(forKey: path)
            if known.published.remove(number) != nil || Self.isWhole(state, before: before, now: now) { return true }
            known.waiting[path] = before?.state == state ? before : (state, now)
            return false
        }
        guard !whole, isExpanded() else { return whole }
        known.withLock { _ = $0.waiting.removeValue(forKey: path) }
        return true
    }

    private static func number(ofFileAt path: String) -> FileNumber? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return FileNumber(volume: UInt64(bitPattern: Int64(info.st_dev)), file: info.st_ino)
    }

    /// Runs `tell` for the file at `path`, which stays in the folder, unless
    /// it told of it before. `tell` says whether it had something to tell.
    /// Another file that takes the name is told of again.
    public func tellOnce(of path: String, _ tell: () -> Bool) {
        guard let number = Self.number(ofFileAt: path), known.withLock({ $0.told[path] }) != number, tell() else { return }
        known.withLock { $0.told[path] = number }
    }

    /// Forgets the files of `folder` that are no longer there.
    public func forgetMissing(in folder: String) {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        let left = known.withLock { known in Set(known.waiting.keys).union(known.told.keys).filter { $0.hasPrefix(prefix) } }
        let missing = left.filter { !FileManager.default.fileExists(atPath: $0) }
        guard !missing.isEmpty else { return }
        known.withLock { known in
            for path in missing {
                known.waiting[path] = nil
                known.told[path] = nil
            }
        }
    }
}
