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

/// An entry of the incoming folder that is itself a symbolic link or a Finder
/// alias.
///
/// Every way out of the incoming scan moves the entry, keeps it aside or
/// deletes it. Done to the path a link resolves to, that moved or deleted a
/// file of the user's outside the folder, and a whole folder for a link to
/// one. So a link is replaced at the door by a copy of the file it points at,
/// and what follows only ever handles files of the incoming folder. A link to
/// anything else goes away on its own and leaves its target as it is.
enum IncomingLinkEntry {
    enum Outcome: Equatable {
        /// Not a link nor an alias: taken as it is.
        case notALink
        /// The link is gone and a copy of the file it pointed at is at `path`:
        /// the link's name, with the target's extension when the link's name
        /// does not end with it, as the readers of a picture, a PDF or a
        /// NIfTI volume go by the extension.
        case replacedByCopy(at: String)
        /// The link was removed and its target left as it is.
        case removed(Reason)
    }

    enum Reason: Equatable {
        /// A folder, a device, a link to nothing, or links that lead back to one another.
        case notAFile
        /// A file whose copy failed: unreadable, or a medium that went away.
        case cannotBeRead
        /// A link that is not followed: one inside a folder of the incoming
        /// folder, where archives are expanded. An archive brings files, not
        /// pointers to the files of this computer.
        case notFollowed
    }

    /// Replaces the entry at `path` by a copy of what it points at when it is
    /// a link or an alias to a file, or removes it when it points at
    /// anything else. `follow` false removes any link without reading its
    /// target.
    ///
    /// Half of a header and image pair (Analyze 7.5, two-file NIfTI-1) brings
    /// the other half beside it, as the database stores them together; an
    /// entry that is a header has a linked image beside it replaced too, as
    /// the header carries its image into the database.
    static func takeIn(_ path: String, follow: Bool = true) -> Outcome {
        guard let target = target(ofEntry: path) else {
            if let image = HeaderImagePair.imagePath(forHeader: path), self.target(ofEntry: image) != nil {
                replaceInPlace(image, follow: follow)
            }
            return .notALink
        }
        guard follow else {
            removeLink(path)
            return .removed(.notFollowed)
        }
        guard let file = target, isRegularFile(file) else {
            removeLink(path)
            return .removed(.notAFile)
        }
        guard let placed = place(copyOf: file, for: path) else {
            removeLink(path)
            return .removed(.cannotBeRead)
        }
        let stem = (placed as NSString).deletingPathExtension as NSString
        if let image = HeaderImagePair.imagePath(forHeader: file) {
            bringPartner(image, to: HeaderImagePair.imagePath(besideStoredHeader: placed))
        } else if let header = HeaderImagePair.headerPath(forImage: file) {
            bringPartner(header, to: stem.appendingPathExtension("hdr") ?? placed)
        }
        return .replacedByCopy(at: placed)
    }

    /// nil when the entry is neither a link nor an alias; otherwise its
    /// target, which is nil for a link that cannot be followed.
    private static func target(ofEntry path: String) -> String?? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let resolved = (path as NSString).byIterativelyResolvingSymlinkOrAlias()
        if (info.st_mode & S_IFMT) == S_IFLNK {
            return .some(resolved)
        }
        // A file that is not an alias resolves to itself.
        guard let resolved, resolved != path else { return nil }
        return .some(resolved)
    }

    /// The file at the end of `path`, following links and aliases, when it is
    /// a regular file.
    private static func regularFile(at path: String) -> String? {
        guard let resolved = (path as NSString).byIterativelyResolvingSymlinkOrAlias(), isRegularFile(resolved) else { return nil }
        return resolved
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// Where the copy for the link at `link` goes, and puts it there: the
    /// link's place, or beside it under the link's name with the target's
    /// extension, made unique.
    private static func place(copyOf file: String, for link: String) -> String? {
        let directory = (link as NSString).deletingLastPathComponent as NSString
        let name = (link as NSString).lastPathComponent
        let wanted = (file as NSString).pathExtension
        guard !wanted.isEmpty, (name as NSString).pathExtension.lowercased() != wanted.lowercased() else {
            return copy(file, over: link) ? link : nil
        }
        let stem = (name as NSString).appendingPathExtension(wanted) ?? name
        var destination = directory.appendingPathComponent(stem)
        var attempt = 1
        while exists(destination) && attempt < 1000 {
            destination = directory.appendingPathComponent("\(name)-\(attempt).\(wanted)")
            attempt += 1
        }
        guard !exists(destination), copy(file, over: destination) else { return nil }
        removeLink(link)
        return destination
    }

    /// The bytes of `file` at `destination`, replacing what is there. Only
    /// the data is copied: a copy that kept the file's locked flag or a
    /// deny-delete ACL could be neither renamed into place nor deleted. The
    /// copy is made under a hidden name, which the scan does not take, and
    /// renamed over the destination: rename(2) replaces a link itself and
    /// never what it points at, and the scan never sees half a copy.
    private static func copy(_ file: String, over destination: String) -> Bool {
        let directory = (destination as NSString).deletingLastPathComponent as NSString
        let staging = directory.appendingPathComponent("." + UUID().uuidString)
        guard copyfile(file, staging, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL)) == 0 else {
            unlink(staging)
            return false
        }
        chmod(staging, 0o644)
        guard rename(staging, destination) == 0 else {
            unlink(staging)
            return false
        }
        return true
    }

    /// A link that is the other half of a pair, replaced by a copy under its
    /// own name, which is what pairs it; removed when it leads to no file or
    /// is not followed.
    private static func replaceInPlace(_ link: String, follow: Bool) {
        guard follow, let file = regularFile(at: link), copy(file, over: link) else {
            removeLink(link)
            return
        }
    }

    /// The other half of a pair, copied to `destination` unless a file is
    /// already there; a link there is replaced like any other.
    private static func bringPartner(_ partner: String, to destination: String) {
        if exists(destination) && target(ofEntry: destination) == nil { return }
        guard let file = regularFile(at: partner) else { return }
        _ = copy(file, over: destination)
    }

    /// unlink(2) on the entry: the link goes, its target stays.
    private static func removeLink(_ path: String) {
        unlink(path)
    }
}
