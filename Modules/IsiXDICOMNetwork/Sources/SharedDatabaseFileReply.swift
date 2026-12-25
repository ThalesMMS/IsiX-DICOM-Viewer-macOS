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

/// The server's answer to `DICOM` for one file, whole, as a client reads it that
/// has to tell a file the server no longer has from a server that did not answer.
public enum SharedDatabaseFileReply: Sendable, Equatable {
    case file(Data)
    /// The server answered, and has nothing at that path.
    case missing

    /// nil for an answer that is not whole, or is of another number of files or
    /// for another `destination`: empty is how a refused request reads.
    public init?(_ reply: Data, destination: String) {
        var rest = reply[...]
        func integer() -> Int? {
            guard rest.count >= 4 else { return nil }
            defer { rest = rest.dropFirst(4) }
            return Int(rest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        }
        guard integer() == 1, let length = integer(), rest.count >= length else { return nil }
        let contents = Data(rest.prefix(length))
        rest = rest.dropFirst(length)
        let name = Data(destination.utf8) + [0]
        guard integer() == name.count, Data(rest) == name else { return nil }
        self = length == 0 ? .missing : .file(contents)
    }
}
