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

/// The volume a launch waits for before it opens the database: an external
/// disk that the system has not mounted yet, or one the data folder was moved
/// to (its documents folder names it in DBFOLDER_LOCATION). The app asks the
/// user while it waits; which volume it watches is decided here.
public enum DatabaseVolume {

    /// How long a launch waits for a volume before it goes on without it.
    public static let waitLimit: TimeInterval = 10 * 60

    /// The volume of a path: its first three components ("/Volumes/Name"),
    /// nil for a path with fewer.
    public static func volume(of path: String) -> String? {
        let components = path.components(separatedBy: "/")
        guard components.count >= 3 else { return nil }
        return components[0 ..< 3].joined(separator: "/")
    }

    /// The volume of the database's documents folder to wait for, when the
    /// folder resolved is on a volume or could not be resolved at all. A folder
    /// on a volume that is not mounted resolves to nil, which is exactly the
    /// case to wait for: the volume then comes from the preference itself, the
    /// folder the user chose (location mode 1), so that plugging the disk back
    /// in ends the wait. Nil when there is nothing to wait for.
    public static func documentsVolume(resolved: String?, locationMode: Int, chosenFolder: String?) -> String? {
        if let resolved, !resolved.hasPrefix("/Volumes/") { return nil }
        let configured = locationMode == 1 ? chosenFolder : nil
        let path = (resolved ?? "").isEmpty ? configured : resolved
        guard let path, let volume = volume(of: path), !volume.isEmpty else { return nil }
        return volume
    }

    /// The folder a database's data was moved to, as the DBFOLDER_LOCATION file
    /// of its documents folder names it; nil when there is no such file, or a
    /// blank one. The file is written by hand, with `echo` or an editor, which
    /// end it with a line break: what surrounds the path is not part of it.
    public static func dataFolder(ofDatabaseIn documentsFolder: String?) -> String? {
        guard let file = (documentsFolder as NSString?)?.appendingPathComponent("DBFOLDER_LOCATION"),
              let path = try? String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else { return nil }
        return path
    }

    /// Whether a folder is there, through its links and aliases.
    public static func isThere(dataFolder: String) -> Bool {
        var directory: ObjCBool = false
        guard let path = (dataFolder as NSString).resolvingSymlinksAndAliases() else { return false }
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    /// The volume the data folder was moved to (`dataFolder(ofDatabaseIn:)`),
    /// when it is on one.
    public static func dataVolume(dataFolderLocation: String?) -> String? {
        guard let location = dataFolderLocation, location.hasPrefix("/Volumes/") else { return nil }
        return volume(of: location)
    }

    /// A missing database folder can be created at open time. A missing
    /// mount point must never be treated as a folder on the startup disk.
    public static func isMounted(for path: String) -> Bool {
        guard let volume = dataVolume(dataFolderLocation: path) else { return true }
        return FileManager.default.fileExists(atPath: volume)
    }

    /// What a launch does while it waits, at each turn of the panel's session.
    public enum WaitStep: Equatable, Sendable {
        /// Quit was chosen.
        case quit
        /// The wait ends: Continue was chosen, the volume appeared, or the time ran out.
        case proceed(timedOut: Bool)
        /// Still waiting.
        case wait
    }

    /// The next step from the panel's answer (`quitResponse`, `continueResponse`
    /// or anything else while it is up), whether the volume is there now, and
    /// the time left.
    public static func step(response: Int, quitResponse: Int, continueResponse: Int, volumeExists: Bool,
                            now: TimeInterval, deadline: TimeInterval) -> WaitStep {
        if response == quitResponse { return .quit }
        if response == continueResponse || volumeExists { return .proceed(timedOut: false) }
        if now > deadline { return .proceed(timedOut: true) }
        return .wait
    }
}
