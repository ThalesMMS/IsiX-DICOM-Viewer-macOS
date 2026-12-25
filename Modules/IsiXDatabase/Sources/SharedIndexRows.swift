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
import Synchronization

/// What a client of a shared database knows of rows of its copy of the server's
/// index, by the identifier of each.
///
/// Every update replaces the copy, and the same identifier then names another
/// row: what is known here is of the copy the row is in, and goes with it.
public final class SharedIndexRows<Value: Sendable>: Sendable {
    private struct Copy {
        weak var coordinator: NSPersistentStoreCoordinator?
        var values: [NSManagedObjectID: Value] = [:]
    }

    private let copies = Mutex<[ObjectIdentifier: Copy]>([:])

    public init() {}

    /// Notes `value` of `rows`, which are saved in a store.
    public func set(_ value: Value, of rows: some Sequence<NSManagedObjectID>) {
        copies.withLock { copies in
            copies = copies.filter { $0.value.coordinator != nil }
            for row in rows {
                guard let coordinator = row.persistentStore?.persistentStoreCoordinator else { continue }
                copies[ObjectIdentifier(coordinator), default: Copy(coordinator: coordinator)].values[row] = value
            }
        }
    }

    /// Reads and changes what is known of `row`, saved in a store.
    public func update<Result: Sendable>(_ row: NSManagedObjectID, _ body: @Sendable (inout Value?) -> Result) -> Result? {
        guard let coordinator = row.persistentStore?.persistentStoreCoordinator else { return nil }
        return copies.withLock { copies in
            copies = copies.filter { $0.value.coordinator != nil }
            return body(&copies[ObjectIdentifier(coordinator), default: Copy(coordinator: coordinator)].values[row])
        }
    }

    public subscript(row: NSManagedObjectID) -> Value? {
        guard let coordinator = row.persistentStore?.persistentStoreCoordinator else { return nil }
        return copies.withLock { copies in
            guard let copy = copies[ObjectIdentifier(coordinator)], copy.coordinator === coordinator else { return nil }
            return copy.values[row]
        }
    }
}
