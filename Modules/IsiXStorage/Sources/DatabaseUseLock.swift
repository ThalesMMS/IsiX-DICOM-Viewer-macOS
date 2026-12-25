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
import Synchronization

/// The hold a process has on its database folder, so that a second copy of the
/// application does not open the same database: its start and its quit clear the
/// folders the first one is receiving into, and both would write in one index.
///
/// An exclusive `flock` on a file of the folder, kept while an object lives:
/// this process shares one among all it takes for a folder, which may be open
/// more than once, and lets it go with the last. The system does so when the
/// process ends, however it ends, so the file stays and says nothing by itself.
public final class DatabaseUseLock: Sendable {
    /// The file, in the folder of the index.
    public static let fileName = ".DatabaseInUse"

    public enum Outcome: Sendable {
        case taken(DatabaseUseLock)
        /// Another process has it: its identifier, when it is one of this Mac.
        case inUse(by: pid_t?)
        /// The folder cannot be written in, or its volume has no such locks, as
        /// some network ones: nobody can be told apart there.
        case unavailable(POSIXError)
    }

    /// A folder by what it is, however its path is written.
    private struct Folder: Hashable {
        let device: dev_t
        let file: ino_t
    }

    /// The open file of each folder this process has, and how many objects keep it.
    private static let taken = Mutex<[Folder: (descriptor: Int32, count: Int)]>([:])

    private let folder: Folder

    private init(folder: Folder) {
        self.folder = folder
    }

    deinit {
        Self.taken.withLock { taken in
            guard let mine = taken[folder] else { return }
            taken[folder] = mine.count > 1 ? (mine.descriptor, mine.count - 1) : nil
            if mine.count == 1 { close(mine.descriptor) }
        }
    }

    /// Never waits for another process.
    public static func take(inFolder path: String) -> Outcome {
        var status = stat()
        guard stat(path, &status) == 0 else { return .unavailable(lastError()) }
        let folder = Folder(device: status.st_dev, file: status.st_ino)
        return taken.withLock { taken in
            if let mine = taken[folder] {
                taken[folder] = (mine.descriptor, mine.count + 1)
                return .taken(DatabaseUseLock(folder: folder))
            }
            switch lockFile(inFolder: path) {
            case .success(let descriptor):
                taken[folder] = (descriptor, 1)
                return .taken(DatabaseUseLock(folder: folder))
            case .failure(.inUse(let holder)): return .inUse(by: holder)
            case .failure(.unavailable(let error)): return .unavailable(error)
            }
        }
    }

    private enum Refusal: Error {
        case inUse(by: pid_t?)
        case unavailable(POSIXError)
    }

    /// The file opened and locked, with who has it written in it.
    private static func lockFile(inFolder folder: String) -> Result<Int32, Refusal> {
        let path = (folder as NSString).appendingPathComponent(fileName)
        // Not inherited by the tools the application runs, which may outlive it.
        var descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o666)
        if descriptor < 0, errno == EACCES {
            // Made by another user of a shared folder: enough to ask.
            descriptor = open(path, O_RDONLY | O_CLOEXEC)
        }
        guard descriptor >= 0 else { return .failure(.unavailable(lastError())) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = lastError()
            defer { close(descriptor) }
            return .failure(error.code == .EWOULDBLOCK ? .inUse(by: holder(in: descriptor)) : .unavailable(error))
        }
        let record = Array("\(getpid()) \(bootSession())\n".utf8)
        if ftruncate(descriptor, 0) == 0 { _ = pwrite(descriptor, record, record.count, 0) }
        return .success(descriptor)
    }

    private static func lastError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    /// Who wrote its identifier in the file. On a folder two Macs share it may be
    /// a process of the other one, which means nothing here.
    private static func holder(in descriptor: Int32) -> pid_t? {
        var bytes = [UInt8](repeating: 0, count: 128)
        let count = pread(descriptor, &bytes, bytes.count, 0)
        guard count > 0 else { return nil }
        let fields = String(decoding: bytes[..<count], as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, fields[1] == bootSession() else { return nil }
        return pid_t(fields[0])
    }

    /// Names this Mac since it started, which is as far as a process identifier goes.
    private static func bootSession() -> String {
        var bytes = [UInt8](repeating: 0, count: 64)
        var size = bytes.count
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return "unknown-\(getpid())" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}
