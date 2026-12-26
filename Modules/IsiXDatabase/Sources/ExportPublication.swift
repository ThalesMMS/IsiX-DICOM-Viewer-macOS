//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation
import Synchronization

/// Stages on the destination filesystem. A batch may cover several patient
/// folders or every entry of a removable medium. Preserve the backup if a
/// disconnected volume also prevents rollback.
///
/// The staging folder is hidden, on a volume that may be handed to someone, and
/// has images of patients: it goes as soon as the publication ends or fails, at
/// the latest when the application quits (`withdrawAll`), and what a process
/// that was killed left goes with the next publication to the same folder.
public final class ExportPublication {
    /// Everything new is in place, but part of what it replaced could not be
    /// deleted, and is still at `folder`, hidden, on the same volume.
    public struct PreviousContentsLeft: LocalizedError {
        public let folder: URL

        public var errorDescription: String? {
            String(format: NSLocalizedString("The new files were written, but part of the previous contents could not be deleted and is still in the hidden folder %@. Delete that folder before giving these files to anyone.", comment: "An export or a USB medium whose replaced files could not all be deleted"), folder.path)
        }
    }

    private let files = FileManager.default
    private let destination: URL
    public let staging: URL
    private var keepBackup = false

    public init(directory: String) throws {
        guard directory.hasPrefix("/"), directory != "/" else { throw CocoaError(.fileWriteInvalidFileName) }
        destination = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL
        Self.recover(in: destination)
        staging = destination.appendingPathComponent(Self.stagingName(), isDirectory: true)
        // Under way before it exists: a folder of this process that is not is a leftover.
        Self.setState(.staging, of: staging)
        do {
            try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            Self.setState(nil, of: staging)
            throw error
        }
    }

    deinit { withdraw() }

    /// Deletes the staging folder now, without waiting for this object to go:
    /// for a caller that has yet to tell the user what failed. After `publish`,
    /// which does it itself, there is nothing left to do.
    public func withdraw() { Self.withdraw(staging, from: .staging) }

    public func destinationForItem(named name: String) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.utf8.contains(0), name != staging.lastPathComponent else { throw CocoaError(.fileWriteInvalidFileName) }
        return destination.appendingPathComponent(name)
    }

    /// A media export replaces only complete top-level entries from its
    /// private staging area. Never follow or replace a symbolic link.
    public func publishMedia(confirm: (String) -> Bool, cancelled: () -> Bool) throws {
        defer { withdraw() }
        var approvals = Set<String>()
        for name in try files.contentsOfDirectory(atPath: staging.path).sorted() {
            guard !cancelled() else { throw CocoaError(.userCancelled) }
            let url = try destinationForItem(named: name)
            guard files.fileExists(atPath: url.path) else { continue }
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
            guard values.isSymbolicLink == false,
                  name == "index.html" ? values.isRegularFile == true : values.isDirectory == true else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            guard confirm(name) else { throw CocoaError(.userCancelled) }
            approvals.insert(name)
        }
        try publish(replacing: approvals, cancelled: cancelled)
    }

    /// Publish a single file only after the writer has closed it successfully.
    /// A cancelled writer returns false. Keep the previous file in place until
    /// the same-volume rename, even when encoding or the rename itself fails.
    public static func writeFile(at destination: URL, rename volume: VolumeRename = .system, write: (URL) throws -> Bool) throws -> Bool {
        let files = FileManager.default
        let replacing = files.fileExists(atPath: destination.path)
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                   appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: folder) }
        let draft = folder.appendingPathComponent(destination.lastPathComponent)
        guard try write(draft) else { return false }
        // An initially free name may have been taken while the writer ran.
        let code = replacing ? volume.plain(draft.path, destination.path)
                             : volume.withoutReplacing(draft.path, destination.path)
        guard code == 0 else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        return true
    }

    /// Call only after the user has confirmed the replacement. Entries created
    /// since that decision must not be overwritten by accident. The staging
    /// folder is gone on return, whatever the outcome, unless it keeps a backup.
    public func publish(replacing approved: Set<String>, cancelled: () -> Bool) throws {
        // The application is quitting and took the folder away.
        guard Self.change(staging, from: .staging, to: .publishing) else { throw CocoaError(.userCancelled) }
        defer {
            if keepBackup { Self.setState(nil, of: staging) } else { Self.withdraw(staging, from: .publishing) }
        }
        let pending = try files.contentsOfDirectory(atPath: staging.path).sorted()
        guard !pending.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        let backup = staging.appendingPathComponent(Self.backupPrefix + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: backup, withIntermediateDirectories: false)
        var moves: [(from: URL, to: URL)] = []
        var unlocked: [(item: URL, flags: UInt32)] = []
        func move(_ from: URL, _ to: URL) throws {
            guard !cancelled() else { throw CocoaError(.userCancelled) }
            try files.moveItem(at: from, to: to)
            moves.append((from, to))
        }
        do {
            for name in approved.sorted() {
                guard !cancelled() else { throw CocoaError(.userCancelled) }
                let item = try destinationForItem(named: name)
                // A locked item cannot be moved, and its replacement was confirmed.
                if let flags = LockedItems.unlock(item) { unlocked.append((item, flags)) }
                try move(item, backup.appendingPathComponent(name))
            }
            for name in pending {
                try move(staging.appendingPathComponent(name), destinationForItem(named: name))
            }
            guard !cancelled() else { throw CocoaError(.userCancelled) }
        } catch {
            for entry in moves.reversed() {
                do { try files.moveItem(at: entry.to, to: entry.from) }
                catch { keepBackup = true }
            }
            for entry in unlocked { _ = lchflags(entry.item.path, entry.flags) }
            if keepBackup {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: backup.path, NSUnderlyingErrorKey: error])
            }
            throw error
        }
        // The previous files may be of another patient: never leave them
        // behind in a hidden folder without a word.
        do { try LockedItems.delete(backup) }
        catch { throw PreviousContentsLeft(folder: backup) }
    }

    public static func writeMedium(from source: URL, to path: String, cancelled: () -> Bool) throws {
        try writeMedium(from: source, to: path, cancelled: cancelled, copy: FileManager.default.copyItem(at:to:))
    }

    static func writeMedium(from source: URL, to path: String, cancelled: () -> Bool, recoveryParent: URL? = nil,
                            copy: (URL, URL) throws -> Void) throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: path).standardizedFileURL
        let resolved = root.resolvingSymlinksInPath().path
        let payload = source.resolvingSymlinksInPath().path
        guard path.hasPrefix("/"), resolved != "/", resolved != "/Volumes", resolved != payload,
              !payload.hasPrefix(resolved + "/"), !resolved.hasPrefix(payload + "/"),
              try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        // Before the list of what is replaced: this deletes from it, or puts back in it.
        recover(in: root)
        let reserved: Set<String> = [".Trashes", ".Spotlight-V100", ".fseventsd", ".TemporaryItems", ".DocumentRevisions-V100"]
        let previous = Set(try files.contentsOfDirectory(atPath: path)).subtracting(reserved)
            .filter { owner(ofStagingNamed: $0) != .running }
        let contents = try files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        guard !contents.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        func prepare() throws -> ExportPublication {
            let batch = try ExportPublication(directory: path)
            for item in contents {
                guard !cancelled() else { throw CocoaError(.userCancelled) }
                try copy(item, batch.staging.appendingPathComponent(item.lastPathComponent))
            }
            return batch
        }
        let batch: ExportPublication
        do {
            batch = try prepare()
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace && !previous.isEmpty {
            // The first staging area has been discarded. Never erase the only
            // copy of the previous contents to make room for a second attempt.
            guard !cancelled() else { throw CocoaError(.userCancelled) }
            let support = try recoveryParent ?? files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
            let location = support.resolvingSymlinksInPath().path
            guard location != resolved, !location.hasPrefix(resolved + "/") else { throw error }
            let backup = support.appendingPathComponent("IsiX-Media-" + UUID().uuidString, isDirectory: true)
            try retryMedium(at: root, previous: previous, recovery: backup, cancelled: cancelled) {
                try prepare().publish(replacing: [], cancelled: cancelled)
            }
            return
        }
        try batch.publish(replacing: previous, cancelled: cancelled)
    }

    /// Only for a confirmed medium whose old and new contents do not fit
    /// together. Keep a private, verified recovery copy off the medium until
    /// publication finishes. A disconnected medium must not lose that copy.
    private static func retryMedium(at root: URL, previous: Set<String>, recovery: URL,
                                    cancelled: () -> Bool, publish: () throws -> Void) throws {
        let files = FileManager.default
        try files.createDirectory(at: recovery, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var keepRecovery = false
        defer { if !keepRecovery { try? LockedItems.delete(recovery) } }
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        var folder = recovery
        try folder.setResourceValues(attributes)
        var displaced: [(original: URL, saved: URL)] = []
        do {
            for name in previous.sorted() {
                guard !cancelled() else { throw CocoaError(.userCancelled) }
                let original = root.appendingPathComponent(name)
                let saved = recovery.appendingPathComponent(name)
                try files.copyItem(at: original, to: saved)
                guard files.contentsEqual(atPath: original.path, andPath: saved.path) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                guard !cancelled() else { throw CocoaError(.userCancelled) }
                displaced.append((original, saved))
                try LockedItems.delete(original)
            }
            try publish()
        } catch {
            for (original, saved) in displaced.reversed() {
                if !files.fileExists(atPath: original.path) {
                    try? files.copyItem(at: saved, to: original)
                }
                if !files.contentsEqual(atPath: original.path, andPath: saved.path) { keepRecovery = true }
            }
            if keepRecovery {
                throw CocoaError(.fileWriteUnknown, userInfo: [
                    NSFilePathErrorKey: recovery.path, NSUnderlyingErrorKey: error,
                    NSLocalizedDescriptionKey: String(format: NSLocalizedString("The previous files could not all be restored. Recovery copies are in %@.", comment: ""), recovery.path)
                ])
            }
            throw error
        }
    }
}

// MARK: - The staging folders under way, and those left behind

extension ExportPublication {
    private enum State { case staging, publishing, withdrawing }

    /// The staging folders of this process.
    private static let underWay = Mutex<[URL: State]>([:])

    private static func setState(_ state: State?, of folder: URL) {
        underWay.withLock { $0[folder] = state }
    }

    /// False, changing nothing, when the folder is not in the state expected.
    private static func change(_ folder: URL, from expected: State, to state: State) -> Bool {
        underWay.withLock {
            guard $0[folder] == expected else { return false }
            $0[folder] = state
            return true
        }
    }

    private static func withdraw(_ folder: URL, from expected: State) {
        guard change(folder, from: expected, to: .withdrawing) else { return }
        try? LockedItems.delete(folder)
        setState(nil, of: folder)
    }

    /// The application is quitting: deletes the staging folders of the exports
    /// still preparing, whose publication then fails, and waits until the
    /// deadline for those publishing, which may hold the only copy of what they
    /// replace. One that does not end is left for `recover`.
    public static func withdrawAll(before deadline: Date) {
        while true {
            let folders = underWay.withLock { $0 }
            if folders.isEmpty { return }
            for (folder, state) in folders where state == .staging { withdraw(folder, from: .staging) }
            guard Date() < deadline else { return }
            if folders.values.contains(where: { $0 != .staging }) { Thread.sleep(forTimeInterval: 0.02) }
        }
    }

    private static let stagingPrefix = ".isix-export-"
    /// No folder of a patient begins like this.
    private static let backupPrefix = ".isix-previous-"

    /// A few digits that tell this Mac from the others a shared folder or a USB
    /// disk goes through, where a process number means nothing, and do not name
    /// it. Nil when the system does not say which Mac this is.
    private static let thisMac: String? = {
        var id = [UInt8](repeating: 0, count: 16)
        var limit = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&id, &limit) == 0 else { return nil }
        return SHA256.hash(data: Data(id)).prefix(4).map { String(format: "%02X", $0) }.joined()
    }()

    /// The second a process started, which tells it from another that is given
    /// its number later, as after a restart of the Mac. Nil when there is none,
    /// or the system does not say.
    private static func start(of process: pid_t) -> Int? {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return Int(info.kp_proc.p_un.__p_starttime.tv_sec)
    }

    /// Names the Mac and the process the folder is of, with the start of the
    /// process when it is known; the UUID alone, as earlier versions named it,
    /// when the Mac is not known.
    static func stagingName(mac: String? = thisMac, process: pid_t = getpid(), started: Int? = nil) -> String {
        let start = (started ?? start(of: process)).map { "." + String($0) } ?? ""
        return stagingPrefix + (mac.map { $0 + "-p" + String(process) + start + "-" } ?? "") + UUID().uuidString
    }

    private enum Owner { case running, ended, unknown }

    /// Whose staging folder has this name; nil when it is none.
    private static func owner(ofStagingNamed name: String) -> Owner? {
        guard name.hasPrefix(stagingPrefix) else { return nil }
        let rest = name.dropFirst(stagingPrefix.count)
        if UUID(uuidString: String(rest)) != nil { return .unknown }
        let fields = rest.split(separator: "-", maxSplits: 2)
        guard fields.count == 3, fields[1].hasPrefix("p"), UUID(uuidString: String(fields[2])) != nil else { return nil }
        let numbers = fields[1].dropFirst().split(separator: ".", maxSplits: 1)
        guard let process = numbers.first.flatMap({ pid_t($0) }), process > 0 else { return nil }
        guard let thisMac, fields[0] == thisMac else { return .unknown }
        if process == getpid() {
            return underWay.withLock { $0.keys.contains { $0.lastPathComponent == name } } ? .running : .ended
        }
        if kill(process, 0) != 0 && errno == ESRCH { return .ended }
        // Another process with the number of the one that ended.
        if numbers.count == 2, let named = Int(numbers[1]), let start = start(of: process), start != named { return .ended }
        return .running
    }

    /// Deletes the staging folders in `destination` whose process ended without
    /// doing it, putting back first what one had moved away and not replaced
    /// yet. One of an earlier version or of another Mac does not say whether
    /// its export goes on: it is a leftover a day after its last change.
    static func recover(in destination: URL, now: Date = Date()) {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: destination.path)) ?? [] {
            guard let owner = owner(ofStagingNamed: name), owner != .running else { continue }
            let folder = destination.appendingPathComponent(name, isDirectory: true)
            guard let attributes = try? files.attributesOfItem(atPath: folder.path),
                  attributes[.type] as? FileAttributeType == .typeDirectory else { continue }
            if owner == .unknown {
                guard let changed = attributes[.modificationDate] as? Date, now.timeIntervalSince(changed) > 86_400 else { continue }
            }
            if restoresPrevious(of: folder, to: destination) { try? LockedItems.delete(folder) }
        }
    }

    /// Undoes a publication cut short. True when `folder` then has nothing that
    /// is the only copy of what the user had, and can be deleted.
    private static func restoresPrevious(of folder: URL, to destination: URL) -> Bool {
        let files = FileManager.default
        // The "._" files go with the items they belong to.
        func names(in folder: URL) -> [String]? {
            (try? files.contentsOfDirectory(atPath: folder.path))?.filter { !$0.hasPrefix("._") }
        }
        guard let entries = names(in: folder) else { return false }
        let new = entries.filter { !$0.hasPrefix(backupPrefix) }
        // Everything new is in place: what is left was replaced, as confirmed.
        if new.isEmpty { return true }
        // Earlier versions named the backup with a UUID alone, as an anonymized
        // patient may be named: not told apart, it stays.
        if UUID(uuidString: String(folder.lastPathComponent.dropFirst(stagingPrefix.count))) != nil,
           new.contains(where: { UUID(uuidString: $0) != nil }) { return false }
        var restored = true
        for backup in entries where backup.hasPrefix(backupPrefix) {
            let backup = folder.appendingPathComponent(backup, isDirectory: true)
            guard let previous = names(in: backup) else { return false }
            for name in previous {
                let original = destination.appendingPathComponent(name)
                if !files.fileExists(atPath: original.path) {
                    do { try files.moveItem(at: backup.appendingPathComponent(name), to: original) } catch { restored = false }
                } else if new.contains(name) {
                    // Not the new one, which is still here: something else took the name.
                    restored = false
                }
            }
        }
        return restored
    }
}

/// Items the Finder locked, or that have the read-only attribute of a FAT
/// volume, which macOS shows as the same flag: they can be neither moved nor
/// deleted, nor can the folder they are in be deleted.
private enum LockedItems {
    private static let locks = UInt32(UF_IMMUTABLE | UF_APPEND)

    /// Takes the lock off `item` itself, never off what a link names. The
    /// flags it had, or nil when it was not locked or stays so.
    static func unlock(_ item: URL) -> UInt32? {
        var info = stat()
        guard lstat(item.path, &info) == 0, info.st_flags & locks != 0,
              lchflags(item.path, info.st_flags & ~locks) == 0 else { return nil }
        return info.st_flags
    }

    /// Deletes `item`, taking the locks off what it has only when they keep
    /// it from being deleted.
    static func delete(_ item: URL) throws {
        let files = FileManager.default
        do { try files.removeItem(at: item) } catch {
            _ = unlock(item)
            // The enumerator does not go through symbolic links.
            let contents = files.enumerator(at: item, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true })
            while let entry = contents?.nextObject() as? URL { _ = unlock(entry) }
            try files.removeItem(at: item)
        }
    }
}

/// Crops are published independently. A later cancellation keeps the
/// completed instances and records how much of the selection was attempted.
public struct CropExportResult {
    public enum State: String {
        case complete, cancelled, cancelledWithFiles, partialFailure, failed
    }

    public let total: Int
    public let destination: URL
    public private(set) var outputs: [URL] = []
    public private(set) var failures = 0
    public private(set) var reasons: [String] = []
    private var nextIndex = 0
    private let volume: VolumeRename

    public init(total: Int, destination: URL, rename volume: VolumeRename = .system) {
        self.volume = volume
        self.total = total
        self.destination = destination
    }

    public var unattempted: Int { total - outputs.count - failures }
    public var state: State {
        if unattempted > 0 { return outputs.isEmpty ? .cancelled : .cancelledWithFiles }
        if outputs.isEmpty { return .failed }
        return failures == 0 ? .complete : .partialFailure
    }

    public mutating func write(_ writer: (URL) throws -> Void) {
        do {
            let files = FileManager.default
            let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                       appropriateFor: destination.appendingPathComponent("crop.dcm"), create: true)
            defer { try? files.removeItem(at: folder) }
            let draft = folder.appendingPathComponent("crop.dcm")
            try writer(draft)
            let metadata = try draft.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard metadata.isRegularFile == true, (metadata.fileSize ?? 0) > 0 else { throw CocoaError(.fileWriteUnknown) }
            while true {
                let name = String(format: "cropped-%04ld.dcm", nextIndex)
                let final = destination.appendingPathComponent(name)
                // Never overwrite a source file or a previous export, even
                // when a second job publishes into this folder concurrently.
                let code = volume.withoutReplacing(draft.path, final.path)
                if code == 0 {
                    outputs.append(final)
                    nextIndex += 1
                    return
                }
                guard code == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
                nextIndex += 1
            }
        } catch {
            failures += 1
            if reasons.count < 4 { reasons.append(error.localizedDescription) }
        }
    }
}

/// A selection may contain several folders for the same patient, or two
/// patients whose folder names needed the same spelling. Use the database
/// identity for grouping and the assigned paths only for naming the archives.
public struct DICOMExportArchives {
    private let perPatient: Bool
    private var indices: [String: Int] = [:]
    private var groups: [[String]] = []

    public init(perPatient: Bool) {
        self.perPatient = perPatient
    }

    /// Called once for each distinct folder in selection order.
    public mutating func add(folder: String, patient: String) {
        let key = perPatient ? patient : ""
        if let index = indices[key] {
            groups[index].append(folder)
        } else {
            indices[key] = groups.count
            groups.append([folder])
        }
    }

    /// Write one archive at a time. The caller publishes the entire batch
    /// only after all archives are complete and no other files are staged.
    public func stage(in publication: ExportPublication, combinedPath: ([String]) -> String,
                      cancelled: () -> Bool, write: ([String], String) throws -> Void) throws {
        let files = FileManager.default
        var outputs = Set<String>()
        for folders in groups {
            guard !cancelled() else { throw CocoaError(.userCancelled) }
            let path = perPatient ? folders[0] + ".zip" : combinedPath(folders)
            let name = (path as NSString).lastPathComponent
            var output = name
            var number = 2
            while try files.fileExists(atPath: publication.destinationForItem(named: output).path)
                || files.fileExists(atPath: publication.staging.appendingPathComponent(output).path) {
                output = (name as NSString).deletingPathExtension + " " + String(number) + ".zip"
                number += 1
            }
            try write(folders, publication.staging.appendingPathComponent(output).path)
            outputs.insert(output)
        }
        guard !outputs.isEmpty, outputs.count == groups.count,
              try Set(files.contentsOfDirectory(atPath: publication.staging.path)) == outputs else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }
}

/// One directory per patient even if two names share a spelling on disk.
/// The key is local to the export and is never written into a path.
public struct MediaPatientFolders {
    private var assigned: [String: String] = [:]
    private var reserved: Set<String> = ["dicom", "dicomdir", "html-extra", "index.html"]

    public init() {}

    public mutating func folder(key: String, sanitizedName: String) -> String {
        if let existing = assigned[key] { return existing }
        let cleaned = sanitizedName.components(separatedBy: .controlCharacters).joined()
        let base = cleaned.isEmpty || cleaned == "." || cleaned == ".." || cleaned.contains("/") ? "AAA" : cleaned
        var candidate = base
        var suffix = 2
        while !reserved.insert(candidate.precomposedStringWithCanonicalMapping.lowercased()).inserted {
            candidate = "\(base)_\(suffix)"
            suffix += 1
        }
        assigned[key] = candidate
        return candidate
    }
}

/// Only copy the portable package shipped as resources, including its
/// licence and launchers. Never resolve a link into another directory.
public enum PortableMedia {
    private static let entries = ["Autorun.inf", "Licence.txt", "Readme.txt", "viewer-linux.sh", "viewer-win32.exe",
                                  "viewer-win32.l4j.ini", "weasis"]
    private static let launcher = "weasis/weasis-launcher.jar"
    private static let required = [launcher, "weasis/felix.jar", "weasis/substance.jar",
                                   "weasis/conf/config.properties", "weasis/bundle/weasis-dicom-codec-3.6.0.jar.xz",
                                   "weasis/bundle/weasis-dicom-explorer-3.6.0.jar.xz"]

    public static func available(in resources: URL?) -> Bool {
        guard let package = resources?.appendingPathComponent("weasis"),
              (try? package.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return false }
        return (entries.dropLast() + required).allSatisfy { name in
            let file = package.appendingPathComponent(name)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path) else { return false }
            return attrs[.type] as? FileAttributeType == .typeRegular && (attrs[.size] as? NSNumber)?.intValue ?? 0 > 0
        }
    }

    public static func packageBytes(in resources: URL?) -> Int {
        guard let resources, available(in: resources) else { return 0 }
        let package = resources.appendingPathComponent("weasis")
        do {
            return try entries.reduce(0) { total, name in
                let url = package.appendingPathComponent(name)
                return total + (try byteCount(url))
            }
        } catch { return 0 }
    }

    private static func byteCount(_ url: URL) throws -> Int {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
        if info.isRegularFile == true, let size = info.fileSize { return size }
        guard info.isDirectory == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey
        ])
        return try files.reduce(0) { total, file in total + (try byteCount(file)) }
    }

    public static func checkTree(_ folder: URL) throws {
        let attrs = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard attrs.isDirectory == true, attrs.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
        _ = try byteCount(folder)
    }

    /// Takes out of `folder` the package an earlier export installed in it,
    /// and answers whether it had one: its files cannot be in a DICOMDIR, and
    /// `install` replaces nothing. Without the launcher nothing is taken, as a
    /// Readme.txt there may be the user's own. For a copy being prepared, never
    /// for the folder the user has.
    public static func removeInstalled(from folder: URL) throws -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: folder.appendingPathComponent(launcher).path) else { return false }
        for name in entries {
            let item = folder.appendingPathComponent(name)
            if files.fileExists(atPath: item.path) { try files.removeItem(at: item) }
        }
        return true
    }

    public static func install(from resources: URL?, into folder: URL, indexed: [String],
                               expected: Set<String>, cancelled: () -> Bool) throws {
        guard let resources, available(in: resources) else { throw CocoaError(.fileReadNoSuchFile) }
        let fm = FileManager.default
        let package = resources.appendingPathComponent("weasis")
        let path = folder.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let resolved = Set(indexed.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path })
        let recorded = Set(expected.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path })
        guard !recorded.isEmpty, recorded.isSubset(of: resolved),
              resolved.allSatisfy({ $0.hasPrefix(path) && fm.isReadableFile(atPath: $0) }),
              fm.isReadableFile(atPath: folder.appendingPathComponent("DICOMDIR").path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try checkTree(package.appendingPathComponent("weasis"))
        for name in entries {
            guard !cancelled() else { throw CocoaError(.userCancelled) }
            try fm.copyItem(at: package.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
    }
}
