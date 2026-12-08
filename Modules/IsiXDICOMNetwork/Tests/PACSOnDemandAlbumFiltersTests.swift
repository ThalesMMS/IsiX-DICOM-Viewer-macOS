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
import IsiXPreferences
import Testing
@testable import IsiXDICOMNetwork

/// The saved PACS On-Demand filters of the smart albums, as the database
/// window makes them follow an album it deleted or renamed. The rule is
/// PACSOnDemandAlbumTable.following, tested with the table.
struct PACSOnDemandAlbumFiltersTests {
    private let key = WebPortalPreferences.smartAlbumStudiesDICOMNodes

    private func filter(_ name: String, date: String = "1", modality: [String] = ["CT"], activated: Bool = true) -> [String: Any] {
        ["name": name, "activated": activated, "date": date, "modality": modality, "autoretrieve": false]
    }

    private func store(_ filters: [[String: Any]]) -> MemoryPreferences {
        MemoryPreferences([key.name: filters])
    }

    /// What is saved, as the settings and the searches read it.
    private func saved(_ preferences: MemoryPreferences) -> [[String: Any]] {
        (preferences.object(forKey: key.name) as? [[String: Any]]) ?? []
    }

    private func names(_ preferences: MemoryPreferences) -> [String] {
        saved(preferences).compactMap { $0["name"] as? String }
    }

    @Test func deletingASmartAlbumRemovesItsFilterAndNoOther() {
        let preferences = store([filter("Today CT"), filter("Chest", date: "101", modality: ["CR", "DX"]), filter("Knees", activated: false)])
        let center = NotificationCenter()
        #expect(PACSOnDemandAlbumFilters(preferences: preferences).albumDeleted(named: "Chest", isSmart: true, announcingIn: center))
        #expect(names(preferences) == ["Today CT", "Knees"])
        // The others are saved as they were.
        #expect(PropertyListValue(saved(preferences)) == PropertyListValue([filter("Today CT"), filter("Knees", activated: false)]))
        // A new album of the name finds no filter.
        #expect(!PACSOnDemandAlbumFilters(preferences: preferences).albumDeleted(named: "Chest", isSmart: true, announcingIn: center))
    }

    @Test func renamingASmartAlbumRenamesItsFilterAndKeepsItsValues() {
        let preferences = store([filter("Today CT"), filter("Chest", date: "101", modality: ["CR", "DX"]), filter("Thorax", activated: false)])
        let filters = PACSOnDemandAlbumFilters(preferences: preferences)
        #expect(filters.albumRenamed(from: "Chest", isSmart: true, to: "Thorax", announcingIn: NotificationCenter()))
        // Its filter replaces the one that was saved under the new name.
        #expect(PropertyListValue(saved(preferences))
                == PropertyListValue([filter("Today CT"), filter("Thorax", date: "101", modality: ["CR", "DX"])]))
    }

    @Test func whatChangesNoFilterWritesNothing() {
        let filters = [filter("Today CT"), filter("Chest")]
        let preferences = store(filters)
        let albums = PACSOnDemandAlbumFilters(preferences: preferences)
        let center = NotificationCenter()
        // An album that is not smart has no filter, whatever its name.
        #expect(!albums.albumDeleted(named: "Chest", isSmart: false, announcingIn: center))
        #expect(!albums.albumRenamed(from: "Chest", isSmart: false, to: "Thorax", announcingIn: center))
        // A smart album without a filter, and one that keeps its name.
        #expect(!albums.albumDeleted(named: "Hands", isSmart: true, announcingIn: center))
        #expect(!albums.albumRenamed(from: "Hands", isSmart: true, to: "Chest", announcingIn: center))
        #expect(!albums.albumRenamed(from: "Chest", isSmart: true, to: "Chest", announcingIn: center))
        #expect(PropertyListValue(saved(preferences)) == PropertyListValue(filters))

        // No filters saved, or something that is not a list of them.
        let empty = MemoryPreferences()
        #expect(!PACSOnDemandAlbumFilters(preferences: empty).albumDeleted(named: "Chest", isSmart: true, announcingIn: center))
        #expect(empty.object(forKey: key.name) == nil)
        let text = MemoryPreferences([key.name: "Chest"])
        #expect(!PACSOnDemandAlbumFilters(preferences: text).albumDeleted(named: "Chest", isSmart: true, announcingIn: center))
        #expect(text.object(forKey: key.name) as? String == "Chest")
    }

    /// The settings hold the filters in rows while they are shown: they save
    /// them when told a change comes and read them again once it is made.
    @Test func aChangeIsAnnouncedBeforeTheFiltersAreReadAndAfterTheyAreWritten() {
        let preferences = store([filter("Chest")])
        let center = NotificationCenter()
        let heard = Heard()
        let before = center.addObserver(forName: PACSOnDemandAlbumFilters.willFollowAlbum, object: nil, queue: nil) { [key] _ in
            // Rows not saved yet, one of them of the album that is going.
            heard.note("will")
            preferences.set([["name": "Chest"], ["name": "Knees"], ["name": "Hands"]], forKey: key.name)
        }
        let after = center.addObserver(forName: PACSOnDemandAlbumFilters.didFollowAlbum, object: nil, queue: nil) { [key] _ in
            let names = ((preferences.object(forKey: key.name) as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
            heard.note("did " + names.joined(separator: ","))
        }
        defer {
            center.removeObserver(before)
            center.removeObserver(after)
        }

        let filters = PACSOnDemandAlbumFilters(preferences: preferences)
        #expect(filters.albumDeleted(named: "Chest", isSmart: true, announcingIn: center))
        #expect(heard.notes == ["will", "did Knees,Hands"])
        // Announced when nothing changes too; not for an album without a filter to follow.
        #expect(!filters.albumDeleted(named: "Wrists", isSmart: true, announcingIn: center))
        #expect(!filters.albumDeleted(named: "Knees", isSmart: false, announcingIn: center))
        #expect(heard.notes == ["will", "did Knees,Hands", "will", "did Chest,Knees,Hands"])
    }
}

/// What the observers of a test heard, in order.
private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var heard: [String] = []

    func note(_ text: String) {
        lock.withLock { heard.append(text) }
    }

    var notes: [String] {
        lock.withLock { heard }
    }
}
