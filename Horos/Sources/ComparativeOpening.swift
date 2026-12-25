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

/// The prior studies one opening asked for, found on other threads, and its
/// work and deadline.
final class ComparativeOpening: Sendable {
    private let studies = Mutex<[Int: NSManagedObjectID]>([:])
    @MainActor var work: Task<Void, Never>?
    @MainActor var deadline: Task<Void, Never>?

    func record(_ study: NSManagedObjectID, at index: Int) {
        studies.withLock { $0[index] = study }
    }

    func orderedIDs() -> [NSManagedObjectID] {
        studies.withLock { $0.sorted { $0.key < $1.key }.map(\.value) }
    }
}
