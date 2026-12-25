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

/// The curved paths of a curved MPR window: several, each with a name, one of
/// them the path the window shows.
///
/// A window had one path, and its file - the one kept with the series in the
/// 3D states folder, and the one Save Path writes - was the archive of that
/// path. A coronary CT is read along three or four vessels, so the window
/// keeps a path for each, and the file holds them all. A path is kept here as
/// the archive the window makes of it, which this type does not open: it
/// knows the names, which path is shown and how the file is written.
///
/// The set is a value: the undo queue of the window keeps the one an edit, a
/// change of the path shown or a file loaded replaced, whole, so that an undo
/// brings back every path under its own name.
///
/// The file of several paths is a property list that says so. A set of one
/// path under the name a window gives a path by itself is written as the
/// archive alone, the file it always was, which a reader of the former
/// format still opens; and such a file is read as a set of that one path.
public struct CurvedPathSet: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var name: String
        /// The archive of the path, as the window wrote it.
        public var path: Data
        /// Set while the window waits for the first point of a path begun with `beginPath`.
        public internal(set) var unmarked: Unmarked?

        public init(name: String, path: Data) {
            self.name = name
            self.path = path
        }
    }

    /// What becomes of a path begun with `beginPath` when no point of it is marked.
    public enum Unmarked: Equatable, Sendable {
        /// A path added for the points: it is not written, and the file shows
        /// the path of this name, shown before it.
        case added(after: String)
        /// The one path of a window that was given no name, whose points the new ones replace: it stays as it was.
        case keepsItsPoints
    }

    public private(set) var entries: [Entry]
    /// The path shown; 0 in a set with none.
    public private(set) var selected: Int

    /// The names offered for a new path, in the order a coronary CT is read:
    /// left main, left anterior descending, left circumflex, right coronary.
    public static let suggestedNames = ["LM", "LAD", "LCx", "RCA"]

    public init() {
        entries = []
        selected = 0
    }

    public init(entries: [Entry], selected: Int) {
        self.entries = entries
        self.selected = entries.indices.contains(selected) ? selected : 0
    }

    public var names: [String] { entries.map(\.name) }
    public var current: Entry? { entries.indices.contains(selected) ? entries[selected] : nil }

    /// `wanted`, or `wanted` with the first number from 2 that no other path
    /// has: a path is chosen by its name. A name of blanks is `fallback`.
    public func uniqueName(_ wanted: String, fallback: String, except index: Int? = nil) -> String {
        let trimmed = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? fallback : trimmed
        let taken = Set(entries.indices.filter { $0 != index }.map { entries[$0].name })
        guard taken.contains(base) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    /// The name a new path is offered: the first suggested one no path has,
    /// then `generic` numbered.
    public func nextName(generic: String) -> String {
        Self.suggestedNames.first { !names.contains($0) } ?? uniqueName("\(generic) \(entries.count + 1)", fallback: generic)
    }

    /// Keeps `path` as the path shown: the window's path as it is now, `isEmpty` when it has no point.
    public mutating func store(_ path: Data, isEmpty: Bool = false, defaultName: String) {
        if entries.isEmpty {
            entries = [Entry(name: defaultName, path: path)]
            selected = 0
        } else {
            if isEmpty && entries[selected].unmarked == .keepsItsPoints { return }
            entries[selected].path = path
            if !isEmpty { entries[selected].unmarked = nil }
        }
    }

    /// Begins a path from points still to be marked, `empty` until then, in a
    /// window whose path shown is already stored: the paths kept are not the
    /// ones the points go to. With named paths a new one is added under the
    /// next name offered, or shown again when it is still without a point;
    /// one path that was given no name takes the points itself.
    public mutating func beginPath(_ empty: Data, defaultName: String) {
        guard let current else { return }
        if entries.count == 1, current.name == defaultName {
            entries[0].unmarked = .keepsItsPoints
        } else if let begun = begunIndex {
            if begun != selected { entries[begun].unmarked = .added(after: current.name) }
            selected = begun
        } else {
            add(name: nextName(generic: defaultName), path: empty, fallback: defaultName)
            entries[selected].unmarked = .added(after: current.name)
        }
    }

    private var begunIndex: Int? {
        entries.firstIndex { if case .added = $0.unmarked { true } else { false } }
    }

    /// The set without the path begun for points that were not marked; the
    /// path shown before it is then the one shown.
    private var marked: CurvedPathSet {
        guard entries.count > 1, let begun = begunIndex, case .added(let name) = entries[begun].unmarked else { return self }
        var set = self
        set.remove(begun)
        if begun == selected, let before = set.names.firstIndex(of: name) { set.selected = before }
        return set
    }

    /// Adds a path and shows it. Returns its name, made unique. A path begun
    /// for points that were not marked leaves its place, and its name, to it.
    @discardableResult
    public mutating func add(name: String, path: Data, fallback: String) -> String {
        self = marked
        let unique = uniqueName(name, fallback: fallback)
        entries.append(Entry(name: unique, path: path))
        selected = entries.count - 1
        return unique
    }

    /// Shows the path at `index`, as it is kept.
    public mutating func select(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        selected = index
        if entries[index].unmarked == .keepsItsPoints { entries[index].unmarked = nil }
    }

    public mutating func rename(_ index: Int, to name: String, fallback: String) {
        guard entries.indices.contains(index) else { return }
        let former = entries[index].name, unique = uniqueName(name, fallback: fallback, except: index)
        entries[index].name = unique
        if let begun = begunIndex, entries[begun].unmarked == .added(after: former) { entries[begun].unmarked = .added(after: unique) }
    }

    /// Removes a path; the one shown is then the one before it, or the first.
    public mutating func remove(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        entries.remove(at: index)
        if index <= selected { selected = max(selected - 1, 0) }
    }

    /// The names of the paths that `other`, taken in place of this set, does
    /// not have: what the user is asked about before a file replaces the
    /// paths. One path under `defaultName` was given no name, and is not named.
    public func names(missingFrom other: CurvedPathSet, defaultName: String) -> [String] {
        let kept = marked
        if kept.entries.count == 1, kept.entries[0].name == defaultName { return [] }
        return kept.names.filter { !other.names.contains($0) }
    }

    /// Whether `other` has the same paths in the same order with the same one
    /// shown, but for the archive of that one: the window tells it by its nodes.
    public func hasSameOthers(as other: CurvedPathSet) -> Bool {
        guard names == other.names, selected == other.selected else { return false }
        return entries.indices.allSatisfy { $0 == selected || entries[$0].path == other.entries[$0].path }
    }

    // MARK: - The file

    private static let marker = "IsiXCurvedPaths"

    /// The file of the set; nil for a set with no path. One path named
    /// `defaultName` is the archive of that path alone. A path begun for
    /// points that were not marked is not in it.
    public func fileData(defaultName: String) -> Data? {
        let kept = marked
        if kept.entries.count < entries.count { return kept.fileData(defaultName: defaultName) }
        guard let first = entries.first else { return nil }
        if entries.count == 1, first.name == defaultName { return first.path }
        let list: [String: Any] = [Self.marker: 1, "selected": selected,
                                   "paths": entries.map { ["name": $0.name, "path": $0.path] as [String: Any] }]
        return try? PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
    }

    /// The set a file holds: its paths, or the one path of a file of the
    /// former format, which is taken as it is under `defaultName`. Whether
    /// that one opens is for the window to say.
    public init(fileData: Data, defaultName: String) {
        if let list = (try? PropertyListSerialization.propertyList(from: fileData, options: [], format: nil)) as? [String: Any],
           list[Self.marker] != nil, let paths = list["paths"] as? [[String: Any]] {
            let entries = paths.compactMap { item -> Entry? in
                guard let name = item["name"] as? String, let path = item["path"] as? Data else { return nil }
                return Entry(name: name, path: path)
            }
            self.init(entries: entries, selected: list["selected"] as? Int ?? 0)
        } else {
            self.init(entries: [Entry(name: defaultName, path: fileData)], selected: 0)
        }
    }
}
