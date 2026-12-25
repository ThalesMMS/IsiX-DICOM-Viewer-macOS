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

/// A complete rebuild that did not reach its end, as the next opening of the
/// database finds it.
///
/// The rebuild takes the index away and fills another in its place, for hours
/// in a large database. A process that ends meanwhile leaves the index with part
/// of the studies and none of the albums, and nothing in it says so. The rebuild
/// therefore writes this file beside the index before it takes it away, and
/// removes it once the new one is saved whole.
public struct InterruptedRebuild: Codable, Equatable, Sendable {
    /// The file, in the folder of the index.
    public static let fileName = "RebuildUnderWay.plist"

    /// A recovery folder of `Index Backups`.
    public struct Recovery: Codable, Equatable, Sendable {
        public let folder: String
        /// Whether it has a verified copy of an index with studies: a damaged
        /// index gives none, and an opening that found no index made an empty one.
        public let hasIndex: Bool
        /// Whether the albums, or some notes and locks, of its index could not be
        /// read: the end of the rebuild says so, whichever run reaches it.
        public let lostAlbums: Bool
        public let lostMarks: Bool

        public init(folder: String, hasIndex: Bool, lostAlbums: Bool = false, lostMarks: Bool = false) {
            self.folder = folder
            self.hasIndex = hasIndex
            self.lostAlbums = lostAlbums
            self.lostMarks = lostMarks
        }
    }

    /// The folder of the rebuild that did not end, after those of the ones that
    /// had not ended before it: their albums, notes and locks are not back yet.
    public let recoveries: [Recovery]
    public let started: Date

    public init(recoveries: [Recovery], started: Date) {
        self.recoveries = recoveries
        self.started = started
    }

    // MARK: The file

    private static func path(besideIndexAt index: String) -> String {
        ((index as NSString).deletingLastPathComponent as NSString).appendingPathComponent(fileName)
    }

    /// Nil when no rebuild was interrupted. A file that cannot be read still says
    /// that one was: it can go on, with nothing to bring back.
    public static func read(besideIndexAt index: String) -> InterruptedRebuild? {
        let path = path(besideIndexAt: index)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let read = try? PropertyListDecoder().decode(Self.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        return read ?? InterruptedRebuild(recoveries: [], started: .distantPast)
    }

    public func write(besideIndexAt index: String) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        try encoder.encode(self).write(to: URL(fileURLWithPath: Self.path(besideIndexAt: index)), options: .atomic)
    }

    public static func remove(besideIndexAt index: String) {
        try? FileManager.default.removeItem(atPath: path(besideIndexAt: index))
    }

    /// The recovery folders of the index, complete paths, in their order.
    public func folders(besideIndexAt index: String) -> [String] {
        let backups = ((index as NSString).deletingLastPathComponent as NSString).appendingPathComponent("Index Backups") as NSString
        return recoveries.map { backups.appendingPathComponent($0.folder) }
    }

    // MARK: The decision

    public enum Choice: Equatable, Sendable {
        /// Index the files that are missing and bring the albums back.
        case goOn
        /// Put the index from before the rebuild back.
        case restore
        /// Open the index as it is, and ask again the next time.
        case later
    }

    /// What the person can choose. Restoring needs the verified copy. Without an
    /// index in its place there is nothing to open meanwhile: the opening rebuilds
    /// it, whatever is chosen but its restoration.
    public func choices(besideIndexAt index: String) -> [Choice] {
        let exists = FileManager.default.fileExists(atPath:)
        return [.goOn] + (indexToRestore(besideIndexAt: index) != nil ? [.restore] : []) + (exists(index) ? [.later] : [])
    }

    /// The verified copy of the last whole index: the oldest, since those after
    /// it are of an index a rebuild had left incomplete.
    private func indexToRestore(besideIndexAt index: String) -> (file: String, folder: String)? {
        for (recovery, folder) in zip(recoveries, folders(besideIndexAt: index)) where recovery.hasIndex {
            let file = (folder as NSString).appendingPathComponent((index as NSString).lastPathComponent)
            if FileManager.default.fileExists(atPath: file) { return (file, folder) }
        }
        return nil
    }

    /// Puts the verified copy in the place of the incomplete index, which goes to
    /// the recovery folder, and the file that says its model (`versionFile`) with
    /// it. The copy stays there too. A failure leaves everything as it was.
    public func restoreIndex(at index: String, versionFile: String?) throws {
        let manager = FileManager.default
        guard let source = indexToRestore(besideIndexAt: index) else { throw CocoaError(.fileNoSuchFile) }

        let arriving = index + ".restoring"
        try? manager.removeItem(atPath: arriving)
        do {
            try manager.copyItem(atPath: source.file, toPath: arriving)
            let aside = (source.folder as NSString).appendingPathComponent("IncompleteDatabase-\(UUID().uuidString).sql")
            var moved: [String] = []
            do {
                for suffix in [""] + IndexRepairRules.companionSuffixes where manager.fileExists(atPath: index + suffix) {
                    try manager.moveItem(atPath: index + suffix, toPath: aside + suffix)
                    moved.append(suffix)
                }
                try manager.moveItem(atPath: arriving, toPath: index)
            } catch {
                for suffix in moved { try? manager.moveItem(atPath: aside + suffix, toPath: index + suffix) }
                throw error
            }
        } catch {
            try? manager.removeItem(atPath: arriving)
            throw error
        }
        if let versionFile {
            let version = (source.folder as NSString).appendingPathComponent((versionFile as NSString).lastPathComponent)
            if let recorded = manager.contents(atPath: version) {
                try? recorded.write(to: URL(fileURLWithPath: versionFile), options: .atomic)
            }
        }
        Self.remove(besideIndexAt: index)
    }
}
