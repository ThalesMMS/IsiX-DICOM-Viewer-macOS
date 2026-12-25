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

/// Publishes a plugin in a plugins folder, or takes one out of it to the Trash,
/// also in the folder of all users, which the user cannot write.
///
/// That folder is made by the plugin manager with the administrator's
/// authorization, under /Library, and belongs to root. Activating a plugin
/// there or moving it already asks for the password; replacing or deleting one
/// did not, and failed. Here everything that can fail without the password
/// comes first: the new bundle is copied and checked in a temporary folder of
/// the user, on the volume of the plugins folder. The password is asked for
/// once, and only renames are run with it, never one that overwrites. The
/// replaced or deleted bundle comes out to the temporary folder and goes to the
/// Trash from there, as any item of the user, so that it never takes the place
/// of another one there. What cannot be finished is put back.
///
/// In a folder the user can write, nothing here asks for a password.
public struct PluginFolderChange {
    public enum Failure: LocalizedError, Equatable {
        /// The administrator's password was not given: nothing changed.
        case authorizationRefused
        /// A bundle did not move, and the folder is as it was.
        case notMoved(String)
        /// A bundle could not be put back in its folder, and where it is.
        case notPutBack(String, at: String)

        public var errorDescription: String? {
            switch self {
            case .authorizationRefused:
                return NSLocalizedString("The plugin is installed for all users, and changing it needs an administrator password, which was not given. No installation was changed.", comment: "")
            case .notMoved(let name):
                return String(format: NSLocalizedString("%@ could not be moved. No installation was changed.", comment: "The name of a plugin"), name)
            case .notPutBack(let name, let path):
                return String(format: NSLocalizedString("The change was not completed, and %1$@ could not be put back in its plugins folder. It is at %2$@.", comment: "The name of a plugin, and the path it was left at"), name, path)
            }
        }
    }

    private static let mv = "/bin/mv"
    private static let chown = "/usr/sbin/chown"

    private let authorize: ([String]) -> Bool
    private let run: (String, [String]) -> Void
    private let publishing: (URL, URL) throws -> Void
    private let trashing: (URL) throws -> Void
    private let user: uid_t

    /// `authorize` asks for the right to run the commands at some paths as the
    /// administrator, at once, and answers whether it was given; `run` runs one
    /// with its arguments, and what it did is judged by the files. `publishing`
    /// copies the bundle at the first URL, checks the copy and puts it at the
    /// second in one step, in a folder the user can write; `trashing` moves an
    /// item to the Trash.
    public init(authorize: @escaping ([String]) -> Bool, run: @escaping (String, [String]) -> Void,
                publishing: @escaping (URL, URL) throws -> Void, trashing: @escaping (URL) throws -> Void) {
        self.init(authorize: authorize, run: run, publishing: publishing, trashing: trashing, user: getuid())
    }

    init(authorize: @escaping ([String]) -> Bool, run: @escaping (String, [String]) -> Void,
         publishing: @escaping (URL, URL) throws -> Void, trashing: @escaping (URL) throws -> Void, user: uid_t) {
        self.authorize = authorize
        self.run = run
        self.publishing = publishing
        self.trashing = trashing
        self.user = user
    }

    /// Puts the bundle at `source` at `destination`, in the place of what is
    /// there. In a folder that needs the password the replaced bundle goes to
    /// the Trash: the copy kept beside the plugins until the new one has loaded
    /// could be neither restored nor removed there without it.
    public func publish(_ source: URL, at destination: URL) throws {
        let folder = destination.deletingLastPathComponent()
        guard isLocked(folder) else { return try publishing(source, destination) }
        let work = try temporaryFolder(for: destination)
        let candidate = work.appendingPathComponent("New/" + destination.lastPathComponent)
        let replaced = work.appendingPathComponent("Replaced/" + destination.lastPathComponent)
        // A replaced bundle that is still here was not put back, or the Trash refused it.
        defer { if self.owner(of: replaced) == nil { try? FileManager.default.removeItem(at: work) } }
        try FileManager.default.createDirectory(at: replaced.deletingLastPathComponent(), withIntermediateDirectories: true)
        try publishing(source, candidate)

        let owner = self.owner(of: destination)
        try askForPassword(owner: owner)
        if owner != nil { try move(destination, to: replaced) }
        do {
            try move(candidate, to: destination)
        } catch {
            if owner != nil { try putBack(replaced, at: destination) }
            throw error
        }
        // The new bundle is in: what happens to the one it replaced does not undo that.
        if let owner { try? trash(replaced, owner: owner) }
    }

    /// Moves the item at `item` to the Trash.
    public func moveToTrash(_ item: URL) throws {
        guard isLocked(item.deletingLastPathComponent()), let owner = self.owner(of: item) else { return try trashing(item) }
        let work = try temporaryFolder(for: item)
        let taken = work.appendingPathComponent(item.lastPathComponent)
        defer { if self.owner(of: taken) == nil { try? FileManager.default.removeItem(at: work) } }
        try askForPassword(owner: owner)
        try move(item, to: taken)
        do {
            try trash(taken, owner: owner)
        } catch {
            try putBack(taken, at: item)
            throw error
        }
    }

    // MARK: steps

    private struct Owner {
        let user: uid_t
        let group: gid_t
    }

    /// Whose the entry itself is, also a symbolic link's; nil when there is none.
    private func owner(of url: URL) -> Owner? {
        var status = stat()
        return lstat(url.path, &status) == 0 ? Owner(user: status.st_uid, group: status.st_gid) : nil
    }

    private func isLocked(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.path) && !FileManager.default.isWritableFile(atPath: folder.path)
    }

    /// A new folder of the user's on the volume of `url`, where a bundle is moved and not copied.
    private func temporaryFolder(for url: URL) throws -> URL {
        try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
    }

    /// Every command the change may need is asked for at once: one password.
    private func askForPassword(owner: Owner?) throws {
        let isForeign = owner.map { $0.user != user } ?? false
        guard authorize(isForeign ? [Self.mv, Self.chown] : [Self.mv]) else { throw Failure.authorizationRefused }
    }

    /// Moves a bundle, keeping its name, and judges by the files whether it did:
    /// the exit status of an authorized command is not known. The folder is the
    /// target, so that -n refuses an item that took the name meanwhile instead
    /// of moving into it; one that is gone would become the bundle's new name.
    private func move(_ item: URL, to destination: URL) throws {
        let folder = destination.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue {
            run(Self.mv, ["-n", item.path, folder.path])
        }
        guard self.owner(of: item) == nil, self.owner(of: destination) != nil else { throw Failure.notMoved(item.lastPathComponent) }
    }

    private func putBack(_ item: URL, at place: URL) throws {
        do { try move(item, to: place) } catch { throw Failure.notPutBack(item.lastPathComponent, at: item.path) }
    }

    /// Another user's bundle, as one another administrator installed, is made
    /// this user's first: a folder can only be moved elsewhere, and the Trash
    /// emptied, by who may write in it. It goes back to its owner when the
    /// Trash refuses it.
    private func trash(_ item: URL, owner: Owner) throws {
        let isForeign = owner.user != user
        if isForeign { run(Self.chown, ["-RP", "\(user):\(getgid())", item.path]) }
        do {
            try trashing(item)
        } catch {
            if isForeign { run(Self.chown, ["-RP", "\(owner.user):\(owner.group)", item.path]) }
            throw error
        }
    }
}
