//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
@testable import IsiXDatabase

/// The studies of the Recent Studies menu: one list for every database, of
/// which the menu shows the studies of the database the window shows.
@Suite struct RecentStudiesTests {

    private let a = "/Volumes/A/Data"
    private let b = "/Volumes/B/Data"

    /// The rows each database has, by folder: what a database finds for a URI.
    private typealias Rows = [String: Set<String>]

    /// The URIs the menu shows while `database` is shown.
    private func shown(_ list: inout RecentStudies, in database: String?, rows: Rows) -> [String] {
        list.shown(in: database) { entry in
            rows[entry.database]?.contains(entry.study) == true ? entry.study : nil
        }
    }

    private func studies(_ list: RecentStudies) -> [String] {
        list.entries.map { "\($0.database):\($0.study)" }
    }

    // MARK: Adding

    @Test func aStudyOpenedGoesFirstWithItsAlbum() {
        var list = RecentStudies()
        list.add(study: "s1", database: a, album: "Today", limit: 20)
        list.add(study: "s2", database: a, album: nil, limit: 20)

        #expect(list.entries == [RecentStudies.Entry(study: "s2", database: a, album: nil),
                                 RecentStudies.Entry(study: "s1", database: a, album: "Today")])
    }

    @Test func aStudyOpenedAgainMovesFirstAndIsThereOnce() {
        var list = RecentStudies()
        list.add(study: "s1", database: a, album: nil, limit: 20)
        list.add(study: "s2", database: a, album: nil, limit: 20)
        list.add(study: "s1", database: a, album: nil, limit: 20)

        #expect(studies(list) == ["\(a):s1", "\(a):s2"])
    }

    @Test func aStudyOpenedAgainTakesTheNewAlbumAndKeepsItsOwnWhenThereIsNone() {
        var list = RecentStudies()
        list.add(study: "s1", database: a, album: "Today", limit: 20)
        list.add(study: "s1", database: a, album: nil, limit: 20)
        #expect(list.album(ofStudy: "s1", in: a) == "Today")

        list.add(study: "s1", database: a, album: "CT", limit: 20)
        #expect(list.album(ofStudy: "s1", in: a) == "CT")
    }

    /// A database copied to another folder has the rows of the first, with
    /// the same URIs.
    @Test func theSameRowInTwoDatabasesIsTwoStudies() {
        var list = RecentStudies()
        list.add(study: "s1", database: a, album: "Today", limit: 20)
        list.add(study: "s1", database: b, album: "CT", limit: 20)

        #expect(studies(list) == ["\(b):s1", "\(a):s1"])
        #expect(list.album(ofStudy: "s1", in: a) == "Today")
        #expect(list.album(ofStudy: "s1", in: b) == "CT")
        #expect(list.album(ofStudy: "s1", in: nil) == nil)
        #expect(list.album(ofStudy: "s2", in: a) == nil)
    }

    // MARK: The limit

    @Test func theOldestStudyLeavesWhenTheListHoldsMoreThanTheLimit() {
        var list = RecentStudies()
        for study in ["s1", "s2", "s3"] {
            list.add(study: study, database: a, album: nil, limit: 2)
        }
        #expect(studies(list) == ["\(a):s3", "\(a):s2"])
    }

    @Test func theHiddenStudiesOfOtherDatabasesCountInTheLimit() {
        var list = RecentStudies()
        list.add(study: "a1", database: a, album: nil, limit: 2)
        list.add(study: "b1", database: b, album: nil, limit: 2)
        list.add(study: "b2", database: b, album: nil, limit: 2)

        // The oldest of the whole list left, of whichever database.
        #expect(studies(list) == ["\(b):b2", "\(b):b1"])
    }

    @Test func aLoweredLimitShortensTheListAtTheNextStudy() {
        var list = RecentStudies()
        for study in ["s1", "s2", "s3", "s4"] {
            list.add(study: study, database: a, album: nil, limit: 20)
        }
        list.add(study: "s5", database: a, album: nil, limit: 2)
        #expect(studies(list) == ["\(a):s5", "\(a):s4"])
    }

    @Test func aLimitOfNoneKeepsNoStudy() {
        var list = RecentStudies()
        list.add(study: "s1", database: a, album: nil, limit: 0)
        #expect(list.entries.isEmpty)
    }

    // MARK: The menu

    @Test func theMenuShowsTheStudiesOfTheDatabaseShownInTheOrderOfTheList() {
        var list = RecentStudies()
        list.add(study: "a1", database: a, album: nil, limit: 20)
        list.add(study: "b1", database: b, album: nil, limit: 20)
        list.add(study: "a2", database: a, album: nil, limit: 20)
        let rows: Rows = [a: ["a1", "a2"], b: ["b1"]]

        #expect(shown(&list, in: a, rows: rows) == ["a2", "a1"])
        #expect(shown(&list, in: b, rows: rows) == ["b1"])
    }

    /// A study opened in a database, another database shown and a study
    /// opened there, the first database shown again: its study is in the menu.
    @Test func switchingDatabaseHidesTheStudiesOfThePreviousOneAndLosesNone() {
        var list = RecentStudies()
        let rows: Rows = [a: ["a1"], b: ["b1"]]

        list.add(study: "a1", database: a, album: "Today", limit: 20)
        #expect(shown(&list, in: a, rows: rows) == ["a1"])

        // The menu is rebuilt as the other database is shown, and again as a
        // study is opened there.
        #expect(shown(&list, in: b, rows: rows).isEmpty)
        list.add(study: "b1", database: b, album: nil, limit: 20)
        #expect(shown(&list, in: b, rows: rows) == ["b1"])
        #expect(studies(list) == ["\(b):b1", "\(a):a1"])

        #expect(shown(&list, in: a, rows: rows) == ["a1"])
        #expect(list.album(ofStudy: "a1", in: a) == "Today")
        #expect(studies(list) == ["\(b):b1", "\(a):a1"])
    }

    /// A row another database lent to the list, opened while its database is
    /// not the one shown.
    @Test func aStudyOfAnotherDatabaseThanTheOneShownIsKeptForWhenItsOwnIsShown() {
        var list = RecentStudies()
        let rows: Rows = [a: ["a1"], b: ["b1"]]

        list.add(study: "b1", database: b, album: nil, limit: 20)
        #expect(shown(&list, in: a, rows: rows).isEmpty)
        #expect(studies(list) == ["\(b):b1"])

        #expect(shown(&list, in: b, rows: rows) == ["b1"])
    }

    @Test func aStudyItsOwnDatabaseNoLongerHasLeavesTheList() {
        var list = RecentStudies()
        list.add(study: "a1", database: a, album: nil, limit: 20)
        list.add(study: "a2", database: a, album: nil, limit: 20)
        list.add(study: "b1", database: b, album: nil, limit: 20)

        // a1 was deleted; b1 too, but its database is not the one asked.
        #expect(shown(&list, in: a, rows: [a: ["a2"]]) == ["a2"])
        #expect(studies(list) == ["\(b):b1", "\(a):a2"])

        #expect(shown(&list, in: b, rows: [a: ["a2"]]).isEmpty)
        #expect(studies(list) == ["\(a):a2"])
    }

    /// The same URI in a copy of the database: the copy is not asked about
    /// the study of the original, nor shows it.
    @Test func aStudyIsOnlyLookedForInItsOwnDatabase() {
        var list = RecentStudies()
        list.add(study: "s1", database: a, album: nil, limit: 20)

        var asked: [String] = []
        let found = list.shown(in: b) { entry -> String? in
            asked.append(entry.study)
            return entry.study
        }
        #expect(found.isEmpty)
        #expect(asked.isEmpty)
        #expect(studies(list) == ["\(a):s1"])
    }

    @Test func whileNoDatabaseIsShownTheMenuIsEmptyAndTheListLosesNone() {
        var list = RecentStudies()
        list.add(study: "a1", database: a, album: nil, limit: 20)
        list.add(study: "b1", database: b, album: nil, limit: 20)

        #expect(shown(&list, in: nil, rows: [:]).isEmpty)
        #expect(studies(list) == ["\(b):b1", "\(a):a1"])
    }

    /// What the menu gets is what the database found: the study itself.
    @Test func theMenuGetsWhatTheDatabaseFoundForEachStudy() {
        var list = RecentStudies()
        list.add(study: "a1", database: a, album: nil, limit: 20)
        list.add(study: "a2", database: a, album: nil, limit: 20)

        let names = ["a1": "First", "a2": "Second"]
        #expect(list.shown(in: a) { names[$0.study] } == ["Second", "First"])
    }
}
