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

/// Renames within one volume that replace nothing, or that exchange two items.
///
/// The system does both in one step where the file system can. exFAT and FAT
/// can do neither, and Mac OS Extended cannot exchange: there the same result
/// is reached in steps, which leave the original where it was when one fails.
public struct VolumeRename: Sendable {
    public enum Exchange: Equatable, Sendable {
        case exchanged
        /// Nothing changed; the error number.
        case unchanged(Int32)
        /// The original could not be put back: the only copy of it is at
        /// `original`, beside the prepared item. Never delete that folder.
        case displaced(original: String, Int32)
    }

    public static let system = VolumeRename(
        flagged: { renamex_np($0, $1, $2) == 0 ? 0 : errno },
        plain: { rename($0, $1) == 0 ? 0 : errno })

    /// Both answer zero, or the error number.
    let flagged: @Sendable (String, String, UInt32) -> Int32
    let plain: @Sendable (String, String) -> Int32

    private static func isUnsupported(_ code: Int32) -> Bool {
        code == ENOTSUP || code == EOPNOTSUPP || code == EINVAL
    }

    /// Renames `source` to `destination` unless something is there: zero, or
    /// the error number, EEXIST for a name that is taken. Without the
    /// exclusive rename the name is looked at just before.
    public func withoutReplacing(_ source: String, _ destination: String) -> Int32 {
        let code = flagged(source, destination, UInt32(RENAME_EXCL))
        guard Self.isUnsupported(code) else { return code }
        var existing = stat()
        if lstat(destination, &existing) == 0 { return EEXIST }
        guard errno == ENOENT else { return errno }
        return plain(source, destination)
    }

    /// Exchanges `prepared`, in a folder of the caller's own, with `original`,
    /// files or folders, one of each included.
    public func exchange(_ prepared: String, with original: String) -> Exchange {
        let code = flagged(prepared, original, UInt32(RENAME_SWAP))
        if code == 0 { return .exchanged }
        guard Self.isUnsupported(code) else { return .unchanged(code) }
        let aside = prepared + ".original"
        var failure = withoutReplacing(original, aside)
        guard failure == 0 else { return .unchanged(failure) }
        failure = withoutReplacing(prepared, original)
        if failure == 0 {
            failure = plain(aside, prepared)
            if failure == 0 { return .exchanged }
            guard plain(original, prepared) == 0 else { return .displaced(original: aside, failure) }
        }
        return withoutReplacing(aside, original) == 0 ? .unchanged(failure) : .displaced(original: aside, failure)
    }
}
