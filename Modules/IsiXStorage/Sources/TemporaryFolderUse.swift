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

/// The hold a copy of the application has on the temporary folder it shares with
/// the other copies the user has open, whatever database each one shows: a start
/// and a quit empty it, which only the last copy may do.
///
/// A shared `flock` kept while the object lives, exclusive while the folder is
/// emptied. The system lets it go when the process ends, however it ends. It is
/// on the user's temporary directory, which holds the shared folder, is there
/// before the first copy and is not deleted with what they write.
public final class TemporaryFolderUse: Sendable {
    /// Negative when the directory does not open.
    private let descriptor: Int32

    /// `directory` is the one that holds the shared folder, which need not be
    /// there yet. Waits while another copy, alone until now, empties the folder.
    public init(in directory: String) {
        // Not inherited by the tools the application runs, which may outlive it.
        descriptor = open(directory, O_RDONLY | O_CLOEXEC)
        hold()
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    /// Runs `body` when no other copy uses the folder, and none can begin to
    /// until it returns. False, with nothing done, when one does or when that
    /// cannot be known.
    @discardableResult
    public func whileAlone(_ body: () -> Void) -> Bool {
        defer { hold() }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
        body()
        return true
    }

    private func hold() {
        while flock(descriptor, LOCK_SH) != 0, errno == EINTR {}
    }
}
