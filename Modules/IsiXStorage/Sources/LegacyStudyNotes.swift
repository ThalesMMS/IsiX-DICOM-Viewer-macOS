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

/// The notes of the studies that imports of earlier databases still have to
/// bring, kept apart by import and by the database the studies go to.
///
/// Imports may overlap, into one database or into several: each adds its own
/// studies and takes away only those. A study is handed out once, with the
/// notes of every import that waits for it in that database, the first import
/// started having the first say. What is left when an import ends is
/// withdrawn, so that it is not given much later to a study that comes another
/// way.
public struct LegacyStudyNotes: Sendable {
    /// One import, from `begin` to `end`.
    public struct Import: Hashable, Sendable {
        private let id = UUID()
    }

    private struct Waiting: Sendable {
        let owner: Import
        /// Valid while the caller keeps the database, which it does until `end`.
        let database: ObjectIdentifier
        var studies: [String: LegacyDatabase.Study]
    }

    /// In the order the imports began.
    private var waiting: [Waiting] = []

    public init() {}

    public var isEmpty: Bool { waiting.allSatisfy(\.studies.isEmpty) }

    /// Keeps the notes of `studies`, those that have any, for `database`.
    public mutating func begin(_ studies: [LegacyDatabase.Study], into database: ObjectIdentifier) -> Import {
        let owner = Import()
        let notes = Dictionary(studies.filter(\.hasNotes).map { ($0.uid, $0) }, uniquingKeysWith: { first, second in first.adding(second) })
        waiting.append(Waiting(owner: owner, database: database, studies: notes))
        return owner
    }

    /// The studies some import still waits for in `database`.
    public func studies(waitingIn database: ObjectIdentifier) -> Set<String> {
        waiting.reduce(into: []) { if $1.database == database { $0.formUnion($1.studies.keys) } }
    }

    /// The studies `owner` still waits for.
    public func studies(waitingFor owner: Import) -> Set<String> {
        Set(waiting.first { $0.owner == owner }?.studies.keys.map { $0 } ?? [])
    }

    /// Hands out the notes of a study that is in `database`, those of every
    /// import that waits for it there; nil when none does. It waits no more.
    public mutating func take(_ uid: String, in database: ObjectIdentifier) -> LegacyDatabase.Study? {
        var notes: LegacyDatabase.Study?
        for index in waiting.indices where waiting[index].database == database {
            guard let study = waiting[index].studies.removeValue(forKey: uid) else { continue }
            notes = notes?.adding(study) ?? study
        }
        return notes
    }

    /// Withdraws what `owner` still waits for.
    public mutating func end(_ owner: Import) {
        waiting.removeAll { $0.owner == owner }
    }
}

extension LegacyDatabase.Study {
    /// These notes, with what they lack from `other`, the same study in
    /// another earlier database: a comment or a state is kept where there is
    /// one, the albums are those of both, and a lock in either is a lock.
    func adding(_ other: LegacyDatabase.Study) -> LegacyDatabase.Study {
        let places = 0..<max(comments.count, other.comments.count)
        return LegacyDatabase.Study(uid: uid, comments: places.map { place in
            let own = place < comments.count ? comments[place] : ""
            return own.isEmpty && place < other.comments.count ? other.comments[place] : own
        }, state: state != 0 ? state : other.state, albums: albums + other.albums.filter { !albums.contains($0) },
           isLocked: isLocked || other.isLocked, report: report ?? other.report)
    }
}
