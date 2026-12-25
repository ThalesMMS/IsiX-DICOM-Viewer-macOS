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
import IsiXPreferences

/// Which local databases the rules of the automatic cleanup delete studies
/// from: the default one, and those of the list of local databases that the
/// user chose.
///
/// The cleanup is asked about every local database that is open, also one opened
/// to look at an old study, to search it or to copy studies into it. The rules
/// are about the disk and the age of the studies of every day; in an archive or a
/// backup, which is old and fills its disk, they would delete what it is there to
/// keep. So a database that nobody chose loses nothing, listed or not.
public struct AutoCleanupScope {
    /// A local database of the list, besides the default one.
    public struct OtherDatabase: Equatable, Sendable {
        /// Its path, as the list has it.
        public let path: String
        /// Its name, when the list has one.
        public let name: String?
        /// Whether the rules apply to it.
        public let isCleaned: Bool
    }

    private let defaultFolder: String?
    private let stored: LocalDatabaseSources?
    private let dataFolder: (String) -> String?

    /// `defaultDatabase` and the paths of `sources` may be the folder a user
    /// chose. `dataFolder` answers the data folder of the database that opens
    /// there, with the path an open database says it is at, or nil.
    public init(defaultDatabase: String?, sources: LocalDatabaseSources?, dataFolder: @escaping (String) -> String?) {
        self.dataFolder = dataFolder
        stored = sources
        defaultFolder = Self.folder(defaultDatabase, dataFolder)
    }

    /// Whether the rules apply to the open database whose data folder is `database`.
    public func includes(_ database: String?) -> Bool {
        guard let folder = Self.standardized(database) else { return false }
        // Only the databases chosen are looked for on their volumes, which may be
        // slow to answer: an import asks before each batch.
        return folder == defaultFolder
            || stored?.sources.contains { $0.isCleanedAutomatically && self.folder(of: $0) == folder } == true
    }

    /// The databases the user can choose, once each, in the order of the list.
    public var otherDatabases: [OtherDatabase] {
        let sources = (stored?.sources ?? []).compactMap { source in folder(of: source).map { (source: source, folder: $0) } }
        let cleaned = Set(sources.filter { $0.source.isCleanedAutomatically }.map(\.folder))
        var seen = Set([defaultFolder].compactMap { $0 })
        return sources.compactMap { source, folder in
            guard let path = source.path, seen.insert(folder).inserted else { return nil }
            return OtherDatabase(path: path, name: source.name, isCleaned: cleaned.contains(folder))
        }
    }

    /// The list once the rules apply, or no longer apply, to the database at
    /// `path`, in every entry that is that database. The rest stays as stored.
    public func sources(cleaning path: String, _ isCleaned: Bool) -> LocalDatabaseSources? {
        guard case .array(let entries)? = stored?.propertyList, let folder = Self.folder(path, dataFolder) else { return stored }
        return LocalDatabaseSources(propertyList: .array(entries.map { entry in
            guard var source = LocalDatabaseSource(propertyList: entry), self.folder(of: source) == folder else { return entry }
            source.isCleanedAutomatically = isCleaned
            return source.propertyList
        }))
    }

    private func folder(of source: LocalDatabaseSource) -> String? {
        Self.folder(source.path, dataFolder)
    }

    private static func folder(_ path: String?, _ dataFolder: (String) -> String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return standardized(dataFolder(path))
    }

    /// The path without a slash at its end, among others. Two that differ in case
    /// stay two: on some volumes they are two databases.
    private static func standardized(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return (path as NSString).standardizingPath
    }
}
