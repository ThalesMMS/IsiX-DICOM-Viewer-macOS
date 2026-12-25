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

/// The three-way merge of the ROIs of an image that somebody else saved while
/// a viewer had them open: another window of the same series, a report
/// received from the network, another client of a shared database.
///
/// The report holds every ROI of the image, so writing the viewer's list over
/// it dropped what the other had added. What this viewer did since it read the
/// ROIs is applied to what is stored now: the ROIs it deleted go, those it
/// changed are replaced, those it drew are added, and the rest stays as it is.
public enum ROIArchiveMerge {
    /// One ROI of a list.
    public struct Entry: Equatable, Sendable {
        /// Its archive, which tells any two states of a ROI apart.
        public let archive: Data
        /// Its archive without the persistent identifier: a ROI is given one
        /// when something asks for it, each window its own, and is not
        /// another ROI for that.
        public let content: Data
        /// Its persistent identifier, when it has one.
        public let identifier: UUID?

        public init(archive: Data, content: Data, identifier: UUID?) {
            self.archive = archive
            self.content = content
            self.identifier = identifier
        }
    }

    /// Where a ROI of the merged list comes from: its position in the stored
    /// list or in the viewer's.
    public enum Source: Equatable, Sendable {
        case stored(Int)
        case current(Int)
    }

    /// The merged list: what `current` changed of `loaded`, applied to `stored`.
    ///
    /// The archive has no key for a ROI, so one that changed is told only when
    /// both states carry the same identifier. Without one, a ROI changed is a
    /// ROI that left and another that came, which gives the same list; and one
    /// changed on both sides stays in both forms, so that no measure is lost.
    /// With one, the last save wins, as it does for the whole list otherwise.
    /// A ROI deleted here that the other changed stays: that edit is newer
    /// than what was deleted.
    public static func merged(loaded: [Entry], current: [Entry], stored: [Entry]) -> [Source] {
        let here = matches(of: loaded, in: current), there = matches(of: loaded, in: stored)
        let origin = Dictionary(there.enumerated().compactMap { pair in pair.element.map { ($0, pair.offset) } }) { first, _ in first }

        var result: [Source] = []
        var drawn = Set(current.indices).subtracting(here.compactMap { $0 })
        for (position, entry) in stored.enumerated() {
            guard let read = origin[position] else {
                // The other's, unless this viewer had already put it there.
                if let same = drawn.sorted().first(where: { current[$0].archive == entry.archive }) { drawn.remove(same) }
                result.append(.stored(position))
                continue
            }
            let before = loaded[read]
            guard let now = here[read] else {
                if entry.content != before.content { result.append(.stored(position)) }
                continue
            }
            let changedHere = current[now].archive != before.archive
            let onlyNamedHere = current[now].content == before.content
            let changedThere = entry.archive != before.archive
            result.append(changedHere && !(changedThere && onlyNamedHere) ? .current(now) : .stored(position))
        }
        // What this viewer drew, and what it changed of a ROI the other deleted.
        for (read, now) in here.enumerated() where there[read] == nil {
            if let now, current[now].content != loaded[read].content { drawn.insert(now) }
        }
        return result + drawn.sorted().map { .current($0) }
    }

    /// For each of `loaded`, the position of the same ROI in `others`, each
    /// taken once: the one with the same archive, else the same identifier,
    /// else the same content.
    private static func matches(of loaded: [Entry], in others: [Entry]) -> [Int?] {
        var found = [Int?](repeating: nil, count: loaded.count)
        var free = Array(others.indices)
        let rules: [(Entry, Entry) -> Bool] = [
            { $0.archive == $1.archive },
            { $0.identifier != nil && $0.identifier == $1.identifier },
            { $0.content == $1.content }
        ]
        for isSame in rules {
            for index in loaded.indices where found[index] == nil {
                guard let place = free.firstIndex(where: { isSame(loaded[index], others[$0]) }) else { continue }
                found[index] = free.remove(at: place)
            }
        }
        return found
    }
}
