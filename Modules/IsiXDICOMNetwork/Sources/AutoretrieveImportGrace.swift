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

/// Whether a retrieve asks for a study that may be on its way to the same place.
public enum AutoretrieveInTransfer {
    /// `count` is the number of images the node reports, 0 when it reports
    /// none, which the standard lets it do; `inTransfer` is the number the
    /// study being retrieved was recorded with, nil when it is not being
    /// retrieved. A study on its way is asked for again only when its node
    /// reports another number: one without a number is left to arrive.
    public static func asks(count: Int32, inTransfer: Int32?) -> Bool {
        guard let inTransfer else { return true }
        return count > 0 && count != inTransfer
    }
}

/// The studies an automatic retrieve brought, kept while the import catches
/// up with them.
///
/// An automatic retrieve (a smart album's, a patient history's, the web
/// portal's) leaves the files in the incoming folder, which the next scan
/// indexes; a large study takes a while. Meanwhile the album's list and count,
/// refreshed by each batch the import indexes, find the study missing or with
/// fewer images than its node reports and ask for it again, whole. So a study
/// that arrived is not asked for again with the same number of images for
/// `grace` seconds after its retrieve ended; another number from its node
/// asks at once, as new images on the node must come.
public final class AutoretrieveImportGrace: Sendable {
    /// Ten minutes: the time a large study takes to be indexed, short enough
    /// for a study that did not stay to be asked for again.
    public static let defaultGrace: TimeInterval = 600

    private struct Arrival: Sendable {
        var count: Int32
        var endedAt: TimeInterval
    }

    private let grace: TimeInterval
    private let arrivals = Mutex<[String: Arrival]>([:])

    public init(grace: TimeInterval = AutoretrieveImportGrace.defaultGrace) {
        self.grace = grace
    }

    /// Whether the study `key`, whose node reports `count` images, is asked
    /// for at `now`.
    public func asks(_ key: String, count: Int32, now: TimeInterval) -> Bool {
        arrivals.withLock { arrivals in
            let grace = self.grace
            arrivals = arrivals.filter { now - $0.value.endedAt < grace }
            guard let arrival = arrivals[key] else { return true }
            return arrival.count != count
        }
    }

    /// The retrieve of `key` brought its `count` images at `now`.
    public func arrived(_ key: String, count: Int32, now: TimeInterval) {
        arrivals.withLock { $0[key] = Arrival(count: count, endedAt: now) }
    }

    /// Forgets every arrival: the automatic retrieve was switched.
    public func forgetAll() {
        arrivals.withLock { $0.removeAll() }
    }
}
