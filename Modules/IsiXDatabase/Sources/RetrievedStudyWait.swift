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

/// The wait for the first images of a study retrieved from a node, which is
/// then selected or opened.
///
/// It lasts as long as the retrieve, which may wait for its place or for a slow
/// archive, and a moment more, for what came last to be indexed. The person may
/// go on to another study meanwhile: the one that arrives is then left alone.
public struct RetrievedStudyWait: Equatable, Sendable {
    /// The studies whose selection in the list is no other choice: the one
    /// asked for, what was selected and shown then, and what the other viewers
    /// showed, which the list follows as the person works in them.
    private let listed: Set<String>
    /// The same of the viewer the study is to be opened in: the one asked for,
    /// and what it showed.
    private let shown: Set<String>
    /// When the retrieve was first seen to have ended.
    private var ended: TimeInterval?

    /// `selected` is what the list had selected when `study` was asked for,
    /// `shown` what the viewer it is to be opened in showed, and `open` what
    /// the other viewers did.
    public init(study: String?, selected: String?, shown: String?, open: [String?] = []) {
        listed = Set(([study, selected, shown] + open).compactMap { $0 })
        self.shown = Set([study, shown].compactMap { $0 })
    }

    /// Whether nothing more of the study is waited for. Asked every second,
    /// with whether its retrieve is under way.
    public mutating func isOver(now: TimeInterval, retrieving: Bool) -> Bool {
        guard !retrieving else {
            ended = nil
            return false
        }
        let since = ended ?? now
        ended = since
        return !ComparativeHistory.stillWaiting(now: now, since: since)
    }

    /// Whether another study was chosen since, in the list or in that viewer.
    /// A list or a viewer without a study is no choice: the list has none
    /// selected when a refresh takes the one selected out of it.
    public func choseAnother(selected: String?, shown: String?) -> Bool {
        selected.map { !listed.contains($0) } ?? false || shown.map { !self.shown.contains($0) } ?? false
    }
}
