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
import Testing
@testable import IsiXDICOMNetwork

/// The smart album table of the PACS On-Demand settings. The pane that shows
/// it is read by tests/test-ris-request-servers.py.
struct PACSOnDemandAlbumTableTests {
    typealias Row = PACSOnDemandAlbumTable.Row
    typealias Layout = PACSOnDemandAlbumTable.Layout

    private func layout(_ saved: [String?], _ albums: [String?]) -> Layout {
        PACSOnDemandAlbumTable.layout(saved: saved, albums: albums)
    }

    /// What the pane does with a layout: it shows the rows, the offered albums
    /// as "+name", and saves them with the filters it kept aside.
    private func shownAndSaved(_ saved: [String], _ albums: [String]) -> (shown: [String], saved: [String]) {
        let layout = layout(saved, albums)
        let shown = layout.rows.map { row -> String in
            switch row {
            case .saved(let entry): return saved[entry]
            case .offered(let album): return "+" + albums[album]
            }
        }
        let kept = layout.kept.map { (position: $0, entry: saved[$0]) }
        return (shown, PACSOnDemandAlbumTable.saving(shown: shown, kept: kept))
    }

    @Test func theSavedFiltersOfTheAlbumsComeFirstInTheirOrderThenTheOtherAlbums() {
        #expect(layout(["Today MR", "Today CT"], ["Chest", "Today CT", "Today MR"])
                == Layout(rows: [.saved(0), .saved(1), .offered(album: 0)], kept: []))
        #expect(layout([], ["Chest", "Today CT"]) == Layout(rows: [.offered(album: 0), .offered(album: 1)], kept: []))
        #expect(layout([], []) == Layout(rows: [], kept: []))
    }

    /// The filters are one list for every local database, and an entry says
    /// the name of its album alone. Shown with another database open, the
    /// settings must not forget the filters of the albums it does not have.
    @Test func aFilterOfAnAlbumTheOpenDatabaseDoesNotHaveIsKeptAside() {
        let saved = ["Chest of A", "Today CT", "Knees of A"]
        // Database B: it shares "Today CT" and has an album of its own.
        #expect(layout(saved, ["Hands of B", "Today CT"])
                == Layout(rows: [.saved(1), .offered(album: 0)], kept: [0, 2]))
        let inB = shownAndSaved(saved, ["Hands of B", "Today CT"])
        #expect(inB.shown == ["Today CT", "+Hands of B"])
        #expect(inB.saved == ["Chest of A", "Today CT", "Knees of A", "+Hands of B"])
        // Back in database A, its filters are shown again, and that of B is kept.
        let inA = shownAndSaved(["Chest of A", "Today CT", "Knees of A", "Hands of B"], ["Chest of A", "Knees of A", "Today CT"])
        #expect(inA.shown == ["Chest of A", "Today CT", "Knees of A"])
        #expect(inA.saved == ["Chest of A", "Today CT", "Knees of A", "Hands of B"])
    }

    /// The albums could not be read, or no local database is open: there is
    /// no album to show, and every filter is saved again as it was.
    @Test func albumsThatCouldNotBeReadEraseNothing() {
        let saved = ["Chest", "Today CT", "Today MR"]
        #expect(layout(saved, []) == Layout(rows: [], kept: [0, 1, 2]))
        let result = shownAndSaved(saved, [])
        #expect(result.shown.isEmpty)
        #expect(result.saved == saved)
    }

    /// A database with albums and none of the saved ones.
    @Test func aDatabaseWithNoneOfTheAlbumsKeepsEveryFilter() {
        let result = shownAndSaved(["Chest", "Knees"], ["Hands"])
        #expect(result.shown == ["+Hands"])
        #expect(result.saved == ["Chest", "Knees", "+Hands"])
    }

    @Test func aNameIsComparedAsItIsStored() {
        // Case and spelling count, as for the searches that read the filters.
        #expect(layout(["today ct"], ["Today CT"]) == Layout(rows: [.offered(album: 0)], kept: [0]))
        let composed = "Caf\u{00E9}", decomposed = "Cafe\u{0301}"
        #expect(layout([composed], [decomposed]) == Layout(rows: [.offered(album: 0)], kept: [0]))
        #expect(layout([composed], [composed]) == Layout(rows: [.saved(0)], kept: []))
    }

    @Test func twoFiltersOfOneAlbumStayTogetherAndAnAlbumIsOfferedOnce() {
        // Both are shown when the album is there, both kept when it is not.
        #expect(layout(["Chest", "Chest"], ["Chest"]) == Layout(rows: [.saved(0), .saved(1)], kept: []))
        #expect(layout(["Chest", "Chest"], ["Hands"]) == Layout(rows: [.offered(album: 0)], kept: [0, 1]))
        // Two albums of one name are one row.
        #expect(layout([], ["Hands", "Hands", "Knees"]) == Layout(rows: [.offered(album: 0), .offered(album: 2)], kept: []))
        // An album a saved filter names is not offered beside it: the filter is its row.
        #expect(layout(["Hands"], ["Hands", "Hands"]) == Layout(rows: [.saved(0)], kept: []))
    }

    /// An entry without the name of an album serves no album, and an album
    /// without a name could not be found by its filter.
    @Test func whatNamesNoAlbumIsLeftOut() {
        #expect(layout([nil, "Chest", nil, "Knees"], [nil, "Chest"])
                == Layout(rows: [.saved(1)], kept: [3]))
        #expect(layout([nil], []) == Layout(rows: [], kept: []))
    }

    @Test func theKeptFiltersGoBackToTheirPlaces() {
        typealias Kept = (position: Int, entry: String)
        #expect(PACSOnDemandAlbumTable.saving(shown: ["b", "d", "+e"], kept: [(0, "a"), (2, "c")] as [Kept])
                == ["a", "b", "c", "d", "+e"])
        // In any order they are given.
        #expect(PACSOnDemandAlbumTable.saving(shown: ["b"], kept: [(2, "c"), (0, "a")] as [Kept]) == ["a", "b", "c"])
        // Nothing shown, or fewer rows than there were: the kept ones follow what is left.
        #expect(PACSOnDemandAlbumTable.saving(shown: [], kept: [(1, "b"), (4, "e")] as [Kept]) == ["b", "e"])
        #expect(PACSOnDemandAlbumTable.saving(shown: ["a"], kept: [(5, "f")] as [Kept]) == ["a", "f"])
        #expect(PACSOnDemandAlbumTable.saving(shown: ["a", "b"], kept: [] as [Kept]) == ["a", "b"])
    }

    // MARK: The filters follow their albums

    typealias AlbumChange = PACSOnDemandAlbumTable.AlbumChange

    /// The saved filters, each one its album's name and a mark that tells two
    /// filters of one name apart, once they followed `change`.
    private func following(_ change: AlbumChange, _ entries: [String?]) -> [String?] {
        PACSOnDemandAlbumTable.following(change, entries: entries, name: { $0.map { String($0.prefix { $0 != "#" }) } },
                                         renamed: { entry, name in entry.map { name + $0.drop { $0 != "#" } } })
    }

    @Test func theFilterOfADeletedAlbumGoesWithIt() {
        #expect(following(.deleted("Chest"), ["Today CT", "Chest", "Knees"]) == ["Today CT", "Knees"])
        // Every filter of its name, so that an album created under it starts with none.
        #expect(following(.deleted("Chest"), ["Chest#1", "Today CT", "Chest#2"]) == ["Today CT"])
        // An album that had no filter takes none.
        #expect(following(.deleted("Hands"), ["Today CT", "Chest"]) == ["Today CT", "Chest"])
        #expect(following(.deleted("Hands"), []) == [])
    }

    @Test func theFilterOfARenamedAlbumKeepsItsPlaceUnderTheNewName() {
        #expect(following(.renamed(from: "Chest", to: "Thorax"), ["Today CT", "Chest#on", "Knees"])
                == ["Today CT", "Thorax#on", "Knees"])
        #expect(following(.renamed(from: "Chest", to: "Thorax"), ["Chest#1", "Knees", "Chest#2"])
                == ["Thorax#1", "Knees", "Thorax#2"])
    }

    /// A filter was already saved under the new name: left by an album
    /// deleted before the filters followed the albums, or of another
    /// database. The album that takes the name brings its own.
    @Test func theFilterOfARenamedAlbumReplacesTheOneSavedUnderItsNewName() {
        #expect(following(.renamed(from: "Chest", to: "Thorax"), ["Thorax#old", "Today CT", "Chest#mine"])
                == ["Today CT", "Thorax#mine"])
        #expect(following(.renamed(from: "Chest", to: "Thorax"), ["Chest#mine", "Thorax#old", "Thorax#older"])
                == ["Thorax#mine"])
    }

    /// The renamed album had no filter: nothing is renamed and nothing is
    /// removed, the filter saved under its new name included.
    @Test func aRenamedAlbumWithoutAFilterChangesNothing() {
        #expect(following(.renamed(from: "Hands", to: "Thorax"), ["Thorax#old", "Chest"]) == ["Thorax#old", "Chest"])
        #expect(following(.renamed(from: "Hands", to: "Wrists"), ["Chest"]) == ["Chest"])
        #expect(following(.renamed(from: "Chest", to: "Chest"), ["Chest#on", "Chest#off"]) == ["Chest#on", "Chest#off"])
    }

    @Test func theFiltersFollowANameAsItIsStored() {
        let composed = "Caf\u{00E9}", decomposed = "Cafe\u{0301}"
        #expect(following(.deleted("today ct"), ["Today CT"]) == ["Today CT"])
        #expect(following(.deleted(decomposed), [composed, decomposed]) == [composed])
        #expect(following(.renamed(from: composed, to: decomposed), [composed + "#mine", decomposed + "#old"]) == [decomposed + "#mine"])
        // An entry that names no album follows none.
        #expect(following(.deleted(""), [nil, "Chest"]) == [nil, "Chest"])
        #expect(following(.renamed(from: "Chest", to: "Thorax"), [nil, "Chest"]) == [nil, "Thorax"])
    }

    @Test func onlyASmartAlbumWithANameChangesTheFilters() {
        #expect(AlbumChange.deletion(ofAlbumNamed: "Chest", isSmart: true) == .deleted("Chest"))
        #expect(AlbumChange.deletion(ofAlbumNamed: "Chest", isSmart: false) == nil)
        #expect(AlbumChange.deletion(ofAlbumNamed: nil, isSmart: true) == nil)

        #expect(AlbumChange.renaming(ofAlbumNamed: "Chest", isSmart: true, to: "Thorax") == .renamed(from: "Chest", to: "Thorax"))
        #expect(AlbumChange.renaming(ofAlbumNamed: "Chest", isSmart: false, to: "Thorax") == nil)
        #expect(AlbumChange.renaming(ofAlbumNamed: nil, isSmart: true, to: "Thorax") == nil)
        // Edited and still of its name: its filter stays as it is.
        #expect(AlbumChange.renaming(ofAlbumNamed: "Chest", isSmart: true, to: "Chest") == nil)
        #expect(AlbumChange.renaming(ofAlbumNamed: "chest", isSmart: true, to: "Chest") == .renamed(from: "chest", to: "Chest"))
        // Left without a name, no filter could find it.
        #expect(AlbumChange.renaming(ofAlbumNamed: "Chest", isSmart: true, to: nil) == .deleted("Chest"))
    }
}
