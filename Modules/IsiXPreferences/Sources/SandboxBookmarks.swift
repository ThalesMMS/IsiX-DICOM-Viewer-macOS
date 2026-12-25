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

/// The bookmarks of what a sandboxed build was given access to and reads again
/// in the next launches, in the preferences by their path. The preferences
/// keep them in one dictionary, read and written whole: each change here is
/// one read and one write, however many bookmarks it has.
public struct SandboxBookmarks: Sendable {
    /// A volume that is mounted now, by its folder and its identifier.
    public struct Volume: Sendable, Equatable {
        public let path: String
        public let identifier: String?

        public init(path: String, identifier: String?) {
            self.path = path
            self.identifier = identifier
        }

        public static func mounted() -> [Volume] {
            (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey]) ?? []).map { volume in
                Volume(path: volume.path, identifier: (try? volume.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString)
            }
        }
    }

    private let preferences: any PreferenceStore

    public init(preferences: any PreferenceStore) {
        self.preferences = preferences
    }

    /// Adds the bookmarks of `bookmarks`, by path, to those kept.
    public func add(_ bookmarks: [String: Data]) {
        guard !bookmarks.isEmpty else { return }
        var kept = preferences[DatabasePreferences.sandboxFolderBookmarks] ?? [:]
        for (path, bookmark) in bookmarks { kept[path] = .data(bookmark) }
        preferences.set(kept, for: DatabasePreferences.sandboxFolderBookmarks)
    }

    /// Gives each bookmark to `resolve`, which gives the access back, and
    /// answers the bookmark to keep from now on when it is another. One that
    /// does not resolve because what it led to was deleted is taken out; every
    /// other stays, that of a volume not mounted now among them.
    ///
    /// With a `volume`, only the bookmarks of what is on it: for one mounted
    /// after the launch. None of those in `active`, whose access was given back.
    public func restore(under volume: String? = nil, except active: Set<String> = [], mounted: () -> [Volume] = Volume.mounted,
                        resolve: (_ path: String, _ bookmark: Data) throws -> Data?) {
        let stored = preferences[DatabasePreferences.sandboxFolderBookmarks] ?? [:]
        var kept = stored
        var volumes: [Volume]?
        for (path, value) in stored {
            guard case .data(let bookmark) = value, !active.contains(path), volume.map({ Self.isPath(path, in: $0) }) != false else { continue }
            do {
                if let renewed = try resolve(path, bookmark) { kept[path] = .data(renewed) }
            } catch {
                let mountedNow = volumes ?? mounted()
                volumes = mountedNow
                if Self.wasDeleted(path, bookmark: bookmark, error: error, mounted: mountedNow) {
                    kept[path] = nil
                } else {
                    NSLog("Unable to restore folder access: %@", error.localizedDescription)
                }
            }
        }
        if kept != stored { preferences.set(kept, for: DatabasePreferences.sandboxFolderBookmarks) }
    }

    /// Whether what `bookmark` led to is gone for good. A bookmark of a volume
    /// that is not mounted fails as one of a deleted file does: only on the
    /// volume the bookmark names, mounted now, is a missing file a deleted one.
    static func wasDeleted(_ path: String, bookmark: Data, error: any Error, mounted: [Volume]) -> Bool {
        guard saysNoFile(error, bookmark: bookmark), !FileManager.default.fileExists(atPath: path),
              let values = URL.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey], fromBookmarkData: bookmark),
              let volume = values.volume?.path else { return false }
        return mounted.contains { candidate in
            candidate.path == volume && (candidate.identifier == nil || values.volumeUUIDString == nil || candidate.identifier == values.volumeUUIDString)
        }
    }

    /// Whether `error`, which `bookmark` failed with, says that its file is not
    /// there. In the user's home folder one with a security scope fails instead
    /// as a damaged one does; without its scope it says it.
    private static func saysNoFile(_ error: any Error, bookmark: Data) -> Bool {
        switch (error as? CocoaError)?.code {
        case .fileNoSuchFile:
            return true
        case .fileReadCorruptFile:
            var stale = false
            do {
                _ = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
                return false
            } catch {
                return (error as? CocoaError)?.code == .fileNoSuchFile
            }
        default:
            return false
        }
    }

    /// Whether the bookmark of `path` leads to the database the application
    /// opens: its folder, or one that holds it. For that one alone is a volume
    /// that is not there worth mounting, and the user worth asking.
    public func leadsToDatabase(_ path: String) -> Bool {
        guard let folder = preferences[DatabasePreferences.defaultLocation].folder, !folder.isEmpty else { return false }
        return Self.isPath(URL(fileURLWithPath: folder).standardizedFileURL.path, in: path)
    }

    /// Whether `path` is `folder` or something inside it.
    public static func isPath(_ path: String, in folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }
}
