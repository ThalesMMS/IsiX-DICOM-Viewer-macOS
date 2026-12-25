//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import CoreData

/// Keeping the selected study, series and image across a refresh of the list.
///
/// The browser used to remember the selected rows as the objects themselves and
/// then ask the outline for `rowForItem:`. That works only while the objects
/// survive the refresh. Refreshing a remote index replaces them, so the lookup
/// answered -1, which as an index is `NSUIntegerMax`; the selection was lost and
/// whatever came first took its place. Remembering what a row *is* - the DICOM
/// identifiers, which do survive - finds the same rows again.
@objc(HorosOutlineSelectionRestore)
public final class OutlineSelectionRestore: NSObject {
    @objc(identifierForItem:)
    public static func identifier(for item: Any?) -> String? {
        if let held = item as? HeldOutlineRow { return held.identifier }
        guard let item = item as? NSObject else { return nil }
        func text(_ key: String) -> String? {
            guard let value = item.value(forKeyPath: key) as? String, !value.isEmpty else { return nil }
            return value
        }
        if item.responds(to: NSSelectorFromString("seriesInstanceUID")), let uid = text("seriesInstanceUID") {
            // The import gives the localizers of every study one key: the study tells them apart.
            if uid == "LOCALIZER", item.responds(to: NSSelectorFromString("study")), let study = text("study.studyInstanceUID") {
                return "series:\(uid) \(study)"
            }
            // Two series of one study can share a description but not an identifier.
            return "series:\(uid)"
        }
        if item.responds(to: NSSelectorFromString("studyInstanceUID")), let uid = text("studyInstanceUID") {
            return "study:\(uid)"
        }
        // Anything else - an object with no DICOM identifier - can still be
        // matched within one session by its own identity.
        if let managed = item as? NSManagedObject {
            return "object:\(managed.objectID.uriRepresentation().absoluteString)"
        }
        return nil
    }

    @objc(identifiersForItems:)
    public static func identifiers(for items: [Any]) -> [String] {
        items.compactMap { identifier(for: $0) }
    }

    /// Select one item, if the outline still holds it. `row(forItem:)` answers -1
    /// for an item it does not hold, and -1 as an index is `NSUIntegerMax`, which
    /// is not a selection anyone asked for.
    @objc(selectItem:inOutline:extending:)
    @MainActor public static func select(_ item: Any?, in outline: NSOutlineView, extending: Bool) {
        let row = outline.row(forItem: item)
        guard row >= 0 else { return }
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: extending)
    }

    /// Before the rows of the list are read again. An `automatic` refresh, which
    /// nobody asked for (the timer, an import, the edit of a state), may take
    /// the rows selected out of the list: from here until a row is selected
    /// again the outline may have none, so that no other takes their place, now
    /// or in the refreshes that follow. A list the user asked for has a row
    /// selected.
    @MainActor static func willReload(_ outline: NSOutlineView, automatic: Bool) {
        if !automatic {
            outline.allowsEmptySelection = false
        } else if outline.selectedRow != -1 {
            outline.allowsEmptySelection = true
        }
    }

    /// Leaves the list without a selection, the rows selected having left it.
    /// The outline keeps the number of the row, which is another exam's now.
    @MainActor static func selectNone(in outline: NSOutlineView) {
        outline.allowsEmptySelection = true
        outline.deselectAll(nil)
    }

    /// The rows, among `items`, that carry those identifiers - in the order the
    /// identifiers were given, and never a row that is not there.
    @objc(rowsMatching:inItems:)
    public static func rows(matching identifiers: [String], in items: [Any]) -> IndexSet {
        guard !identifiers.isEmpty else { return IndexSet() }
        let wanted = Set(identifiers)
        var rows = IndexSet()
        for (row, item) in items.enumerated() {
            if let found = identifier(for: item), wanted.contains(found) { rows.insert(row) }
        }
        return rows
    }

    /// Among `candidates`, the rows of `listed` found by the identifiers of the
    /// `selected` ones, those that are the rows selected.
    ///
    /// An exam and a copy of it in the same database, anonymized for instance,
    /// have the same identifiers, and selecting one selected the other at the
    /// next refresh. While the objects are the same, the row of a selected
    /// object is the one selected and no other is for it. The identifier finds
    /// the row of an object that was replaced, and of two objects of a database
    /// it is of the same row only when `patient` is the same. A row held while
    /// its objects go, or of a study of a node, whose patient is written as the
    /// node answers it, is told by the identifier alone.
    static func rows(among candidates: IndexSet, listed: [Any], selected: [Any], patient: (Any) -> String?) -> IndexSet {
        func object(_ item: Any) -> AnyHashable {
            (item as? NSManagedObject)?.objectID ?? AnyHashable(ObjectIdentifier(item as AnyObject))
        }
        let present = Set(candidates.map { object(listed[$0]) }), chosen = Set(selected.map(object))
        let replaced = selected.filter { !present.contains(object($0)) }.map { (item: $0, identifier: identifier(for: $0)) }
        return candidates.filteredIndexSet { row in
            let item = listed[row]
            if chosen.contains(object(item)) { return true }
            guard !replaced.isEmpty, let found = identifier(for: item) else { return false }
            return replaced.contains {
                $0.identifier == found && (!($0.item is NSManagedObject && item is NSManagedObject) || patient($0.item) == patient(item))
            }
        }
    }
}

/// A selected row of a list whose objects go before the list is made again: what
/// it is, the database it comes from when that is not the one shown, and its patient.
final class HeldOutlineRow: NSObject {
    let identifier: String
    let origin: String?
    let patientUID: String?
    fileprivate var key: [String?] { [identifier, origin, patientUID] }

    init(identifier: String, origin: String?, patientUID: String?) {
        self.identifier = identifier
        self.origin = origin
        self.patientUID = patientUID
    }
}

/// What a list shows, kept while its rows are gone.
///
/// An update of a shared database empties the list before it replaces the index,
/// and the refresh that follows found no row selected, no row open and the list
/// at its top. The outline then took its first row, since it allows no empty
/// selection, and the next command was about another patient. From here until a
/// row is selected again the outline may have none.
@MainActor final class HeldOutlineList {
    private(set) weak var database: AnyObject?
    let rows: [HeldOutlineRow]
    /// The thumbnails selected beside the list, as their pane names them.
    let thumbnails: [String]
    private let listed: Set<String>
    private let expanded: Set<String>
    private let unselected: Set<[String?]>
    private let position: NSPoint?

    /// Nil for a list without rows, which has nothing to keep. `describe` answers
    /// what a row is, and nil for one that nothing could find again.
    init?(_ outline: NSOutlineView, of database: AnyObject, thumbnails: [String], describe: (Any) -> HeldOutlineRow?) {
        guard outline.numberOfRows > 0 else { return nil }
        self.database = database
        self.thumbnails = thumbnails
        let selection = outline.selectedRowIndexes
        var rows: [HeldOutlineRow] = [], listed = Set<String>(), expanded = Set<String>(), unselected = Set<[String?]>()
        for row in 0..<outline.numberOfRows {
            guard let item = outline.item(atRow: row), let described = describe(item) else { continue }
            listed.insert(described.identifier)
            if outline.isItemExpanded(item) { expanded.insert(described.identifier) }
            if selection.contains(row) { rows.append(described) } else { unselected.insert(described.key) }
        }
        (self.rows, self.listed, self.expanded, self.unselected) = (rows, listed, expanded, unselected.subtracting(rows.map(\.key)))
        position = outline.enclosingScrollView?.contentView.bounds.origin
        outline.allowsEmptySelection = true
    }

    /// Whether `row` was in the list and not selected: an exam and a copy of it,
    /// anonymized for instance, have the same identifiers and are two patients',
    /// and the one is not selected for the other, nor in its place when it left.
    func leftUnselected(_ row: HeldOutlineRow?) -> Bool {
        row.map { unselected.contains($0.key) } ?? false
    }

    /// Whether the row of `item` was open; nil for one the list did not have.
    func isExpanded(_ item: Any) -> Bool? {
        guard let identifier = OutlineSelectionRestore.identifier(for: item), listed.contains(identifier) else { return nil }
        return expanded.contains(identifier)
    }

    /// Scrolls the list, which has its rows again, to where it was.
    func scrollBack(_ outline: NSOutlineView) {
        guard let position, let scrollView = outline.enclosingScrollView else { return }
        let clip = scrollView.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: position, size: clip.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clip)
    }
}
