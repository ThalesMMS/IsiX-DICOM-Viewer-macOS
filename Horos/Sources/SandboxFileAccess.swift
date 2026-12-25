//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXPreferences
import Synchronization

/// Retains the grants for selected database and import folders, and for the
/// files a database links to, across launches.
@objc(IsisSandboxFileAccess)
public final class SandboxFileAccess: NSObject {
    private struct Grant: Sendable {
        let url: URL
        let started: Bool
    }
    private static let activeURLs = Mutex<[String: Grant]>([:])

    @objc(rememberURL:)
    @discardableResult public static func remember(_ url: URL) -> Bool {
        do {
            try retain(url)
            return true
        } catch {
            NSLog("Unable to retain folder access: %@", error.localizedDescription)
            return false
        }
    }

    /// Keeps the access the user gave to all of `urls`, with one write of the
    /// preferences. One that cannot be kept is logged and does not hold the others.
    static func remember(_ urls: [URL]) {
        #if MACAPPSTORE
        activeURLs.withLock { active in
            var bookmarks: [String: Data] = [:]
            for url in urls {
                do {
                    bookmarks[url.standardizedFileURL.path] = try grant(url, in: &active)
                } catch {
                    NSLog("Unable to retain folder access: %@", error.localizedDescription)
                }
            }
            SandboxBookmarks(preferences: PreferencesSource.process.preferences).add(bookmarks)
        }
        #endif
    }

    /// Keeps the access the user gave to `url` for this run and for the next
    /// launches, and throws the reason when it cannot be kept, for the caller
    /// that says it. Outside the App Sandbox there is nothing to keep.
    ///
    /// For what is read again where it is: a database, an import folder, files
    /// a database links to. What is copied needs only the access of this run,
    /// which the panel, the drop or the Finder gave.
    public static func retain(_ url: URL) throws {
        #if MACAPPSTORE
        try activeURLs.withLock { active in
            let bookmark = try grant(url, in: &active)
            SandboxBookmarks(preferences: PreferencesSource.process.preferences).add([url.standardizedFileURL.path: bookmark])
        }
        #endif
    }

    #if MACAPPSTORE
    /// Starts the access to `url`, in place of the one there was, and answers
    /// the bookmark that gives it back in the next launches.
    private static func grant(_ url: URL, in active: inout [String: Grant]) throws -> Data {
        let path = url.standardizedFileURL.path
        let started = url.startAccessingSecurityScopedResource()
        do {
            let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            if let previous = active[path], previous.started {
                previous.url.stopAccessingSecurityScopedResource()
            }
            active[path] = Grant(url: url, started: started)
            return bookmark
        } catch {
            if started { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }
    #endif

    /// Gives back at launch the access kept, and forgets what was deleted since.
    /// Only the database in use may have its volume mounted, or ask for it.
    @objc public static func restore() {
        #if MACAPPSTORE
        restore(under: nil)
        #endif
    }

    /// Gives back the access kept to what is on the volume at `path`, mounted
    /// after the launch: until then its bookmarks led nowhere. Resolving them
    /// takes time, and is done off the main thread but for the launch.
    static func restore(onVolume path: String) {
        #if MACAPPSTORE
        restore(under: path)
        #endif
    }

    /// The same for the launch, which waited for the volume until its folder was
    /// there. The system makes the folder a moment before it mounts the volume
    /// on it, and only then do the bookmarks lead somewhere.
    static func restore(onVolumeJustMounted path: String) {
        #if MACAPPSTORE
        let deadline = Date(timeIntervalSinceNow: 10)
        while FileManager.default.fileExists(atPath: path), !isMountPoint(path), Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        restore(under: path)
        #endif
    }

    /// The volume at `path` is gone, and with it the access to what was on it:
    /// it is given back when the volume returns.
    static func forget(onVolume path: String) {
        #if MACAPPSTORE
        activeURLs.withLock { active in
            for (key, grant) in active where SandboxBookmarks.isPath(key, in: path) {
                if grant.started { grant.url.stopAccessingSecurityScopedResource() }
                active[key] = nil
            }
        }
        #endif
    }

    /// Whether the App Sandbox keeps the folder at `path` from the application:
    /// it says that the folder is there, and refuses to open it until the user
    /// chooses it in a panel. Always false outside the sandbox.
    static func isKept(_ path: String) -> Bool {
        guard isSandboxed else { return false }
        guard let folder = opendir(path) else { return errno == EPERM }
        closedir(folder)
        return false
    }

    /// Whether the application runs in the App Sandbox, which lets it read and
    /// write only where the user pointed in a panel.
    static let isSandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

    /// Asks the user for the volume at `path` in an open panel, and answers what
    /// was chosen, nil when it is cancelled. The access lasts for this run, or
    /// until the volume leaves.
    @MainActor static func ask(forVolume path: String, message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        panel.message = message
        panel.prompt = NSLocalizedString("Allow", comment: "")
        guard panel.runModal() == .OK else { return nil }
        // Reading the answer is what gives the access: the panel is another
        // process, and AppKit takes the extension it sends with the URLs only
        // when they are asked for.
        return panel.urls.first
    }

    #if MACAPPSTORE
    private static func isMountPoint(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true
    }

    private static func restore(under volume: String?) {
        activeURLs.withLock { active in
            let bookmarks = SandboxBookmarks(preferences: PreferencesSource.process.preferences)
            bookmarks.restore(under: volume, except: Set(active.keys)) { path, bookmark in
                var stale = false
                let url = try URL(resolvingBookmarkData: bookmark,
                                  options: volume == nil && bookmarks.leadsToDatabase(path) ? .withSecurityScope : [.withSecurityScope, .withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
                guard url.startAccessingSecurityScopedResource() else { return nil }
                active[path] = Grant(url: url, started: true)
                return stale ? try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) : nil
            }
        }
    }
    #endif
}
