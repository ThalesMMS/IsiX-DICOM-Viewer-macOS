//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import SQLite3

/// Why an index could not be read or written when the cause is the disk it is
/// on, and nothing it holds: what was being written is not damaged, and trying
/// again once the disk allows it is enough.
public enum IndexStorageFailure: Equatable, Sendable {
    case noSpace
    case noAccess

    /// Nil for an error that says nothing about the disk, as a study that does
    /// not validate. Core Data gives the error of SQLite as it is or under a key
    /// of its own error, and SQLite gives a full disk as SQLITE_FULL or, on APFS,
    /// as an extended code of SQLITE_IOERR, with the errno under another key: all
    /// of them are read, and a lack of space in any is the cause.
    public init?(_ error: any Error) {
        var found: IndexStorageFailure?
        var cause: NSError? = error as NSError
        while let error = cause {
            let failures = [Self.failure(domain: error.domain, code: error.code)] + [NSSQLiteErrorDomain, NSPOSIXErrorDomain].map { domain in
                (error.userInfo[domain] as? NSNumber).flatMap { Self.failure(domain: domain, code: $0.intValue) }
            }
            if failures.contains(.noSpace) {
                self = .noSpace
                return
            }
            found = found ?? failures.compactMap { $0 }.first
            cause = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        guard let found else { return nil }
        self = found
    }

    private static func failure(domain: String, code: Int) -> IndexStorageFailure? {
        switch domain {
        case NSSQLiteErrorDomain:
            // The lower byte of an extended code is the basic one.
            switch Int32(truncatingIfNeeded: code & 0xff) {
            case SQLITE_FULL: return .noSpace
            case SQLITE_IOERR, SQLITE_READONLY, SQLITE_CANTOPEN: return .noAccess
            default: return nil
            }
        case NSPOSIXErrorDomain:
            switch Int32(truncatingIfNeeded: code) {
            case ENOSPC, EDQUOT: return .noSpace
            case EROFS, EIO, EACCES, EPERM, ENXIO, ENODEV: return .noAccess
            default: return nil
            }
        case NSCocoaErrorDomain:
            switch code {
            case NSFileWriteOutOfSpaceError: return .noSpace
            case NSFileWriteVolumeReadOnlyError, NSFileWriteNoPermissionError, NSFileWriteUnknownError, NSFileReadNoPermissionError: return .noAccess
            default: return nil
            }
        default:
            return nil
        }
    }
}
