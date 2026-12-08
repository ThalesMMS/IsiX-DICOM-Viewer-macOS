import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    public func check() throws { if isCancelled { throw FinderError.message(L10n.string("error.cancelled")) } }
}

public struct FileStamp: Equatable {
    public let size: UInt64
    public let modified: Date
    public let device: UInt64
    public let inode: UInt64
    public let links: UInt64
    public var identity: String { "\(device):\(inode)" }
    public static func read(_ url: URL) throws -> FileStamp {
        let a = try FileManager.default.attributesOfItem(atPath: url.path)
        guard a[.type] as? FileAttributeType == .typeRegular,
              let size = a[.size] as? NSNumber, let date = a[.modificationDate] as? Date,
              let device = a[.systemNumber] as? NSNumber, let inode = a[.systemFileNumber] as? NSNumber else {
            throw FinderError.message(L10n.string("error.notRegularFile"))
        }
        return FileStamp(size: size.uint64Value, modified: date, device: device.uint64Value,
                         inode: inode.uint64Value, links: (a[.referenceCount] as? NSNumber)?.uint64Value ?? 1)
    }
}

public enum SafeFiles {
    public static func isInside(_ url: URL, directory: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let root = directory.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasPrefix(root.hasSuffix("/") ? root : root + "/") && path != root
    }
    public static func privateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    public static func sync(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw FinderError.message(L10n.string("error.syncOpen")) }
        defer { _ = close(fd) }
        guard fsync(fd) == 0 else { throw FinderError.message(L10n.string("error.sync")) }
    }
    public static func equal(_ a: URL, _ b: URL) throws -> Bool {
        let x = try FileStamp.read(a), y = try FileStamp.read(b)
        guard x.size == y.size else { return false }
        return try DICOMReader.compareBytes(a, range: 0..<x.size, b, range: 0..<y.size)
    }
    public static func checkedCopy(_ source: URL, to destination: URL) throws {
        let before = try FileStamp.read(source)
        try FileManager.default.copyItem(at: source, to: destination)
        guard before == (try FileStamp.read(source)), try equal(source, destination) else {
            try? FileManager.default.removeItem(at: destination)
            throw FinderError.message(L10n.string("error.changedWhileCopying"))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }
    /// The converted file is first copied to the same directory/volume as the source.
    /// Caller must persist a 'prepared' journal entry first, and a verified backup unless the user waived it
    /// (`backup == nil`: the original cannot be restored afterwards).
    /// Requires a quiescent database; it cannot lock unrelated host processes.
    public static func replace(_ original: URL, with converted: URL, expected: FileStamp, pristine: URL, backup: URL?, databaseRoot: URL) throws {
        guard isInside(original, directory: databaseRoot), expected.links == 1,
              try FileStamp.read(original) == expected,
              try equal(original, pristine), try backup.map({ try equal($0, pristine) }) ?? true else {
            throw FinderError.message(L10n.string("error.replaceBlocked"))
        }
        let temp = original.deletingLastPathComponent().appendingPathComponent(".tsfinder-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temp) }
        try checkedCopy(converted, to: temp)
        let attrs = try FileManager.default.attributesOfItem(atPath: original.path)
        if let mode = attrs[.posixPermissions] { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: temp.path) }
        try sync(temp); if let backup { try sync(backup) }
        guard try FileStamp.read(original) == expected, try equal(original, pristine) else {
            throw FinderError.message(L10n.string("error.changedBeforeReplace"))
        }
        guard rename(temp.path, original.path) == 0 else { throw FinderError.message(L10n.format("error.atomicReplaceFailed", errno)) }
        // A failure here is reported as a commit error, not as an automatic rollback.
        // The durable journal remains 'prepared' and the backup must be inspected.
        try sync(original.deletingLastPathComponent())
    }
}

public struct CompressionPolicy: Equatable {
    public let codec: Int
    public let quality: Int
    public init(codec: Int, quality: Int) { self.codec = codec; self.quality = quality }
    public var isLossy: Bool { (codec == 3 || codec == 4) && quality != 0 }
    public var isSupported: Bool { [2, 3, 4].contains(codec) && quality >= 0 }
    /// For the operation's journal (`records/*.json`), which is written in English whatever the window's language.
    public var description: String {
        let name = [2: "JPEG Lossless", 3: "JPEG 2000", 4: "JPEG-LS"][codec] ?? "No compression / not supported"
        return "\(name) · \(isLossy ? "lossy" : "lossless") · quality=\(quality)"
    }
    public func accepts(_ uid: String) -> Bool {
        switch codec {
        case 2: return ["1.2.840.10008.1.2.4.57", "1.2.840.10008.1.2.4.70"].contains(uid)
        case 3: return ["1.2.840.10008.1.2.4.90", "1.2.840.10008.1.2.4.91"].contains(uid)
        case 4: return ["1.2.840.10008.1.2.4.80", "1.2.840.10008.1.2.4.81"].contains(uid)
        default: return false
        }
    }
}
