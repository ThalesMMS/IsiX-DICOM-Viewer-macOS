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

import Foundation

/// The identity of a file's *contents* at the moment they were read.
///
/// A database path can be reused after a deletion, a re-import can replace a
/// file in place, and an external tool can rewrite the bytes under an open
/// viewer. Every cache that was keyed by the pathname alone then answers for
/// the wrong file. This type is the key those caches use instead: the path
/// plus what `stat` says about the inode and its last change. It never reads
/// the file, so it costs one system call, and it is deliberately not a hash of
/// the bytes: hashing on every redraw would cost far more, when the file
/// system already records the change.
///
/// Both the modification and the change time are kept. A same-size rewrite
/// that preserves `mtime` (a copy tool restoring dates) still moves `ctime`;
/// a rename over the path changes the inode. Sub-second precision comes from
/// the file system, so two rewrites inside the same second are only told
/// apart by their inode or size — that limit is recorded, not hidden.
@objc(HorosFileRevision)
public final class FileRevision: NSObject, Sendable {
    @objc public let path: String
    @objc public let device: Int
    @objc public let inode: UInt64
    @objc public let size: Int64
    @objc public let modificationSeconds: Int64
    @objc public let modificationNanoseconds: Int64
    @objc public let changeSeconds: Int64
    @objc public let changeNanoseconds: Int64

    /// nil when the file cannot be inspected (missing, unreadable directory).
    @objc public init?(path: String) {
        var status = stat()
        guard !path.isEmpty, path.withCString({ Darwin.fstatat(AT_FDCWD, $0, &status, 0) }) == 0,
              (status.st_mode & S_IFMT) == S_IFREG else { return nil }
        self.path = path
        device = Int(status.st_dev)
        inode = UInt64(status.st_ino)
        size = Int64(status.st_size)
        modificationSeconds = Int64(status.st_mtimespec.tv_sec)
        modificationNanoseconds = Int64(status.st_mtimespec.tv_nsec)
        changeSeconds = Int64(status.st_ctimespec.tv_sec)
        changeNanoseconds = Int64(status.st_ctimespec.tv_nsec)
        super.init()
    }

    /// Path-keyed caches switch to this string: the same path names a
    /// different key as soon as the file underneath it is another file.
    @objc public var cacheKey: String {
        "\(path)|dev=\(device):ino=\(inode):size=\(size)"
            + ":mtime=\(modificationSeconds).\(modificationNanoseconds)"
            + ":ctime=\(changeSeconds).\(changeNanoseconds)"
    }

    /// The key for a path right now, or nil when there is no regular file.
    @objc public static func cacheKey(forPath path: String) -> String? {
        FileRevision(path: path)?.cacheKey
    }

    /// Whether the file on disk still holds what this revision describes: it
    /// is the same file, or one that only annotations written by this process
    /// (`OwnFileRewrites`) separate from it.
    @objc public func matchesDisk() -> Bool {
        guard let current = FileRevision(path: path) else { return false }
        return isEqual(current) || OwnFileRewrites.shared.connects(self, to: current)
    }

    /// Why pixels or geometry loaded from `loaded` must not stand for the file
    /// as it is now, or nil when they may. `current` nil means the file is gone.
    @objc public static func refusalForReusingFile(loaded: FileRevision?, current: FileRevision?) -> String? {
        guard let loaded else { return "Nothing is recorded about the file that was loaded; it cannot be reused." }
        guard let current else { return "The file at \(loaded.path) is no longer there; what was loaded from it cannot stand for it." }
        if loaded.path != current.path {
            return "What was loaded from \(loaded.path) cannot stand for \(current.path)."
        }
        if loaded.device != current.device || loaded.inode != current.inode {
            return "The file at \(loaded.path) was replaced (inode \(loaded.inode) is now \(current.inode)); reload it."
        }
        if loaded.size != current.size {
            return "The file at \(loaded.path) changed size (\(loaded.size) bytes is now \(current.size)); reload it."
        }
        if loaded.modificationSeconds != current.modificationSeconds
            || loaded.modificationNanoseconds != current.modificationNanoseconds
            || loaded.changeSeconds != current.changeSeconds
            || loaded.changeNanoseconds != current.changeNanoseconds {
            return "The file at \(loaded.path) was rewritten since it was loaded; reload it."
        }
        return nil
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? FileRevision else { return false }
        return path == other.path && device == other.device && inode == other.inode && size == other.size
            && modificationSeconds == other.modificationSeconds
            && modificationNanoseconds == other.modificationNanoseconds
            && changeSeconds == other.changeSeconds && changeNanoseconds == other.changeNanoseconds
    }

    public override var hash: Int { cacheKey.hashValue }

    public override var description: String { cacheKey }
}

/// The files of a mounted volume, told by their `FileRevision.cacheKey`: by the
/// path, and by the device for a file reached through a link that leads to the
/// volume.
struct VolumeFiles {
    private let folder: String
    private let device: String?

    init(ofVolumeAt path: String) {
        folder = path.hasSuffix("/") ? path : path + "/"
        // The folder of a volume that is out is one of the disk it is on.
        var volume = stat(), parent = stat()
        let isMounted = stat(path, &volume) == 0 && stat((path as NSString).deletingLastPathComponent, &parent) == 0
            && volume.st_dev != parent.st_dev
        device = isMounted ? "|dev=\(Int(volume.st_dev)):" : nil
    }

    func contains(_ key: String) -> Bool {
        key.hasPrefix(folder) || device.map { key.contains($0) } == true
    }
}

/// The rewrites this process made of files it may have open, to put into them
/// what the database says of them: a key image's mark, a comment, a study's
/// state. Each publishes a new file over the path, with the pixels and the
/// geometry of the one before, so what was loaded from that one still stands
/// for it.
///
/// Every recorded revision answers the revision its series of rewrites began
/// from: two with the same origin hold the same image. A file somebody else
/// wrote, before, between or after them, is an origin of its own and connects
/// to nothing that was loaded earlier. The record lasts as long as the
/// process, as a viewer may still show the first of them.
final class OwnFileRewrites: @unchecked Sendable { // `condition` guards both collections
    static let shared = OwnFileRewrites()

    /// What `stat` says of a file, without its path.
    private struct Identity: Hashable {
        let device: Int, inode: UInt64, size: Int64
        let modificationSeconds, modificationNanoseconds, changeSeconds, changeNanoseconds: Int64

        init(_ revision: FileRevision) {
            device = revision.device
            inode = revision.inode
            size = revision.size
            modificationSeconds = revision.modificationSeconds
            modificationNanoseconds = revision.modificationNanoseconds
            changeSeconds = revision.changeSeconds
            changeNanoseconds = revision.changeNanoseconds
        }
    }

    private let condition = NSCondition()
    private var origins: [Identity: Identity] = [:]
    private var pathsBeingWritten: Set<String> = []

    /// Runs `write`, which rewrites the file at `path` and answers whether it
    /// succeeded, and records the file it published. The caller lets one write
    /// of a path run at a time.
    @discardableResult
    func record(path: String, _ write: () -> Bool) -> Bool {
        condition.lock()
        pathsBeingWritten.insert(path)
        condition.unlock()

        let before = FileRevision(path: path)
        let written = write()
        let after = written ? FileRevision(path: path) : nil

        condition.lock()
        if let before, let after, before != after {
            let previous = Identity(before)
            origins[Identity(after)] = origins[previous] ?? previous
        }
        pathsBeingWritten.remove(path)
        condition.broadcast()
        condition.unlock()
        return written
    }

    /// Whether only recorded rewrites separate the two revisions of a file.
    /// Between the publication of a file and its record the answer is not
    /// known yet: a revision found there waits for the end of that write.
    func connects(_ loaded: FileRevision, to current: FileRevision) -> Bool {
        let from = Identity(loaded), to = Identity(current)
        let limit = Date(timeIntervalSinceNow: 10)
        condition.lock()
        defer { condition.unlock() }
        while true {
            if (origins[from] ?? from) == (origins[to] ?? to) { return true }
            guard pathsBeingWritten.contains(current.path), condition.wait(until: limit) else { return false }
        }
    }
}
