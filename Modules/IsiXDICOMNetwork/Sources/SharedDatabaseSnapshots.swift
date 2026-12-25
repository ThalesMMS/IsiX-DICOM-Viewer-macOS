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
import Synchronization

/// Released clients request the size and the index on separate connections
/// without a transaction identifier. Concurrent requests from one address
/// for the same database therefore share an immutable copy.
public final class SharedDatabaseSnapshots: Sendable {
    private struct Key: Hashable {
        let path: String
        let address: String
    }
    private struct Entry {
        let bytes: Data
        let id = UUID()
        var outstanding = 1
    }
    private let pending = Mutex<[Key: Entry]>([:])

    public init() {}

    /// The snapshot is made outside the lock. Only a bounded number of
    /// replies can wait for clients that disconnected after asking the size.
    public func size(path: String, address: String, snapshot: () throws -> Data) throws -> UInt64 {
        let key = Key(path: path, address: address)
        let bytes = try snapshot()
        let entry = try pending.withLock { table -> Entry in
            if var current = table[key] {
                current.outstanding += 1
                table[key] = current
                return current
            }
            guard table.count < 16 else { throw CocoaError(.fileReadTooLarge) }
            let new = Entry(bytes: bytes)
            table[key] = new
            return new
        }
        if entry.outstanding == 1 {
            let id = entry.id
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                self?.pending.withLock { table in
                    if table[key]?.id == id { table[key] = nil }
                }
            }
        }
        return UInt64(entry.bytes.count)
    }

    public func take(path: String, address: String) -> Data? {
        let key = Key(path: path, address: address)
        return pending.withLock { table in
            guard var current = table[key] else { return nil }
            current.outstanding -= 1
            table[key] = current.outstanding > 0 ? current : nil
            return current.bytes
        }
    }
}
