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

/// Whether a file could not be written for want of room: the volume is full,
/// or the user's quota on it. What an HTTP answer cut by it lacks is not the
/// server's doing, and asking for it again cannot help.
public enum DiskSpaceShortage {
    /// The `errno` of a call that failed.
    public static func explains(errorNumber: Int32) -> Bool { errorNumber == ENOSPC || errorNumber == EDQUOT }

    /// An error of Foundation's, or one it holds as its cause.
    public static func explains(_ error: any Error) -> Bool {
        var cause: NSError? = error as NSError
        while let error = cause {
            if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError { return true }
            if error.domain == NSPOSIXErrorDomain, let number = Int32(exactly: error.code), explains(errorNumber: number) { return true }
            cause = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// A new file at `url`, for its owner alone, open for writing. Unlike
    /// `FileManager.createFile`, a failure says why.
    public static func createFile(at url: URL) throws -> FileHandle {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
}
