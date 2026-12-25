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

/// What the person chose when the start before this one did not finish.
public enum FailedStartChoice: Sendable {
    case continueNormally
    case protectedMode
    case rebuildDatabase
}

/// The index out of its place before the database opens, when opening it may be
/// what ended the last start. The opening finds the data folder without an index
/// and rebuilds it from the files. Nothing is deleted: the index goes as it is,
/// unverified, to a folder of its own in `Index Backups`.
public enum IndexWithdrawal {
    /// The database keeps its data in another folder, which is not there: a
    /// database opened without an index would be taken for a new one, and
    /// nothing would be rebuilt.
    public struct MissingDataFolder: Error, Equatable {
        /// The folder, as `DBFOLDER_LOCATION` names it, or the link or alias
        /// that stands for `DATABASE.noindex`.
        public let folder: String
        /// The volume it is on, when that is what is missing.
        public let volume: String?

        init(folder: String) {
            self.folder = folder
            let components = (folder as NSString).pathComponents
            let volume = folder.hasPrefix("/Volumes/") && components.count > 2 ? components[2] : nil
            self.volume = volume.flatMap { FileManager.default.fileExists(atPath: "/Volumes/" + $0) ? nil : $0 }
        }
    }

    /// Withdraws the index at `index`, what SQLite left beside it and the file
    /// that says its model (`versionFile`), for the choice that asks for it.
    /// Returns the folder they went to; nil, with nothing touched, for the other
    /// choices and without an index. A failure puts everything back. A data
    /// folder kept elsewhere, `dataFolder` named by `DBFOLDER_LOCATION` or by a link
    /// or an alias in its place, is looked for first, as the opening does, with
    /// `resolvingLinks` following links and aliases: without it nothing is
    /// touched and MissingDataFolder is thrown. One that is only not there is
    /// left to the opening.
    @discardableResult
    public static func carryOut(_ choice: FailedStartChoice, index: String, versionFile: String,
                                dataFolder: String?, resolvingLinks: (String) -> String?) throws -> String? {
        let manager = FileManager.default
        guard choice == .rebuildDatabase, manager.fileExists(atPath: index) else { return nil }

        if let elsewhere = dataFolder {
            let files = resolvingLinks((elsewhere as NSString).appendingPathComponent("DATABASE.noindex"))
            guard let files, manager.fileExists(atPath: files) else { throw MissingDataFolder(folder: elsewhere) }
        } else {
            let beside = ((index as NSString).deletingLastPathComponent as NSString).appendingPathComponent("DATABASE.noindex")
            if let elsewhere = target(ofLinkAt: beside), !isDirectory(resolvingLinks(beside)) { throw MissingDataFolder(folder: elsewhere) }
        }

        let backups = ((index as NSString).deletingLastPathComponent as NSString).appendingPathComponent("Index Backups")
        let folder = (backups as NSString).appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        // The companions first: one left beside the place of the index would be
        // applied to the new one.
        let retired = (folder as NSString).appendingPathComponent(IndexRepairRules.retiredName)
        let steps = (IndexRepairRules.companionSuffixes + [""]).map { (from: index + $0, to: retired + $0) }
            + [(from: versionFile, to: (folder as NSString).appendingPathComponent((versionFile as NSString).lastPathComponent))]
        var moved: [(from: String, to: String)] = []
        do {
            for step in steps where manager.fileExists(atPath: step.from) {
                try manager.moveItem(atPath: step.from, toPath: step.to)
                moved.append(step)
            }
        } catch {
            var allBack = true
            for step in moved.reversed() {
                do { try manager.moveItem(atPath: step.to, toPath: step.from) } catch { allBack = false }
            }
            if allBack { try? manager.removeItem(atPath: folder) }
            throw error
        }
        return folder
    }

    /// Where the symbolic link or the alias at `path` leads, whether or not that
    /// is there; nil when `path` is neither. An alias says it without being
    /// followed, which would try to mount its volume.
    private static func target(ofLinkAt path: String) -> String? {
        let manager = FileManager.default
        if let target = try? manager.destinationOfSymbolicLink(atPath: path) {
            guard !target.hasPrefix("/") else { return target }
            return (((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(target) as NSString).standardizingPath
        }
        let url = URL(fileURLWithPath: path)
        guard (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true else { return nil }
        let bookmark = try? URL.bookmarkData(withContentsOf: url)
        return bookmark.flatMap { URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: $0)?.path } ?? path
    }

    /// An alias that cannot be followed answers its own path, that of a file.
    private static func isDirectory(_ path: String?) -> Bool {
        var directory: ObjCBool = false
        guard let path, FileManager.default.fileExists(atPath: path, isDirectory: &directory) else { return false }
        return directory.boolValue
    }
}
