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

/// A database as the rule reads it: an object, told from another by identity.
private final class OpenDatabase {
    let path: String

    init(_ path: String) {
        self.path = path
    }
}

/// A row of the list: a study of the database shown or of a node (no
/// origin), or a study of another database.
private struct Row {
    let name: String
    let origin: OpenDatabase?
}

/// The databases a study list keeps open for the rows of other databases.
@Suite struct FederatedListOriginsTests {

    private func kept(_ rows: [Row]) -> [OpenDatabase] {
        FederatedListOrigins.kept(rows: rows, origin: \.origin)
    }

    @Test func aListWithoutRowsOfOtherDatabasesKeepsNone() {
        #expect(kept([]).isEmpty)
        #expect(kept([Row(name: "local", origin: nil), Row(name: "node", origin: nil)]).isEmpty)
    }

    @Test func eachDatabaseOfARowIsKeptOnceInTheOrderOfTheRows() {
        let archive = OpenDatabase("/Volumes/Archive"), chest = OpenDatabase("/Volumes/Chest")
        let rows = [Row(name: "local", origin: nil), Row(name: "chest 1", origin: chest), Row(name: "archive 1", origin: archive),
                    Row(name: "chest 2", origin: chest), Row(name: "node", origin: nil), Row(name: "archive 2", origin: archive)]
        let held = kept(rows)
        #expect(held.count == 2)
        #expect(held.first === chest)
        #expect(held.last === archive)
    }

    /// A database the search opened and that gave the list no row is not
    /// kept: only the rows say what is held.
    @Test func aDatabaseWithoutARowInTheListIsLetGo() {
        let archive = OpenDatabase("/Volumes/Archive"), chest = OpenDatabase("/Volumes/Chest")
        let before = kept([Row(name: "chest 1", origin: chest), Row(name: "archive 1", origin: archive)])
        #expect(before.count == 2)
        let rebuilt = kept([Row(name: "local", origin: nil), Row(name: "archive 1", origin: archive)])
        #expect(rebuilt.count == 1)
        #expect(rebuilt.first === archive)
        #expect(kept([Row(name: "local", origin: nil)]).isEmpty)
    }

    /// Two objects open on the same path are two databases: a row's context
    /// belongs to one of them, and the other would not keep it.
    @Test func databasesAreToldApartByIdentityNotByPath() {
        let first = OpenDatabase("/Volumes/Archive"), second = OpenDatabase("/Volumes/Archive")
        let held = kept([Row(name: "a", origin: first), Row(name: "b", origin: second), Row(name: "c", origin: first)])
        #expect(held.count == 2)
        #expect(held.first === first)
        #expect(held.last === second)
    }

    /// A command on rows of several databases acts in each, on its own rows.
    @Test func theRowsOfASelectionAreGroupedByTheirDatabase() {
        let shown = OpenDatabase("/Horos Data"), chest = OpenDatabase("/Volumes/Chest")
        let rows = [Row(name: "a", origin: nil), Row(name: "chest 1", origin: chest), Row(name: "b", origin: nil), Row(name: "chest 2", origin: chest)]
        let groups = FederatedListOrigins.grouped(rows, database: { $0.origin ?? shown })
        #expect(groups.map(\.rows).map { $0.map(\.name) } == [["a", "b"], ["chest 1", "chest 2"]])
        #expect(groups.first?.database === shown && groups.last?.database === chest)
        // One database, one group with every row as it came; a row of none is left out.
        #expect(FederatedListOrigins.grouped(rows, database: { _ in shown }).map { $0.rows.map(\.name) } == [["a", "chest 1", "b", "chest 2"]])
        #expect(FederatedListOrigins.grouped(rows, database: \.origin).map { $0.rows.map(\.name) } == [["chest 1", "chest 2"]])
        #expect(FederatedListOrigins.grouped([Row](), database: \.origin).isEmpty)
    }

    /// The rule holds what it answers: the databases outlive the rows' own
    /// references for as long as the answer is kept.
    @Test func theAnswerHoldsTheDatabases() {
        weak var watched: OpenDatabase?
        var held: [OpenDatabase] = []
        do {
            let archive = OpenDatabase("/Volumes/Archive")
            watched = archive
            held = kept([Row(name: "archive 1", origin: archive)])
        }
        #expect(watched != nil)
        held = kept([Row(name: "local", origin: nil)])
        #expect(held.isEmpty)
        #expect(watched == nil)
    }
}
