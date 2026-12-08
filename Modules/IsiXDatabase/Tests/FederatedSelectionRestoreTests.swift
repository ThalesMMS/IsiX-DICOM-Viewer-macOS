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
@testable import IsiXDatabase

/// A row of the list: a study or a series by its identifier, of the database
/// shown (no origin) or of another one, named by its folder.
private struct Row {
    let identifier: String?
    let origin: String?

    init(_ identifier: String?, _ origin: String? = nil) {
        self.identifier = identifier
        self.origin = origin
    }
}

/// The rows a rebuilt list selects again among those its identifiers found.
@Suite struct FederatedSelectionRestoreTests {

    /// The rows the identifiers of `selected` find in `listed`, as the list
    /// looks for them, then the rule.
    private func restored(_ selected: [Row], in listed: [Row]) -> [Int] {
        let wanted = Set(selected.compactMap(\.identifier))
        let candidates = IndexSet(listed.indices.filter { index in listed[index].identifier.map(wanted.contains) ?? false })
        return Array(FederatedSelectionRestore.rows(among: candidates, listed: listed, selected: selected,
                                                    identifier: \.identifier, origin: \.origin))
    }

    private let archive = "/Volumes/Archive", chest = "/Volumes/Chest"

    @Test func aListOfOneDatabaseSelectsWhatItsIdentifiersFind() {
        let listed = [Row("study:1"), Row("study:2"), Row("series:2.1"), Row("study:3")]
        #expect(restored([Row("study:2"), Row("series:2.1")], in: listed) == [1, 2])
        #expect(restored([Row("study:9")], in: listed).isEmpty)
        #expect(restored([], in: listed).isEmpty)
    }

    /// The study both databases have: the row of the other database stays
    /// the only one selected, and so does the row of the database shown.
    @Test func theCopyOfTheSelectedRowsDatabaseIsTheOneSelected() {
        let listed = [Row("study:1"), Row("study:1", archive), Row("study:2"), Row("study:3", archive)]
        #expect(restored([Row("study:1", archive)], in: listed) == [1])
        #expect(restored([Row("study:1")], in: listed) == [0])
        #expect(restored([Row("study:3", archive)], in: listed) == [3])
    }

    @Test func twoOtherDatabasesWithTheStudyAreToldApart() {
        let listed = [Row("study:1", chest), Row("study:1"), Row("study:1", archive)]
        #expect(restored([Row("study:1", archive)], in: listed) == [2])
        #expect(restored([Row("study:1", chest)], in: listed) == [0])
        #expect(restored([Row("study:1", chest), Row("study:1")], in: listed) == [0, 1])
    }

    /// Both copies were selected: both are again.
    @Test func bothCopiesSelectedStaySelected() {
        let listed = [Row("study:1"), Row("study:1", archive), Row("study:2")]
        #expect(restored([Row("study:1"), Row("study:1", archive)], in: listed) == [0, 1])
    }

    /// The series of an open study follow their study's database.
    @Test func theSeriesOfACopyAreToldApartAsTheStudiesAre() {
        let listed = [Row("study:1"), Row("series:1.1"), Row("study:1", archive), Row("series:1.1", archive)]
        #expect(restored([Row("series:1.1", archive)], in: listed) == [3])
        #expect(restored([Row("series:1.1")], in: listed) == [1])
    }

    /// The search was cleared, or its database no longer has the study: the
    /// identifier alone finds the study, as in a list of one database.
    @Test func withoutARowOfTheSameDatabaseTheIdentifierAloneDecides() {
        #expect(restored([Row("study:1", archive)], in: [Row("study:1"), Row("study:2")]) == [0])
        #expect(restored([Row("study:1")], in: [Row("study:2"), Row("study:1", archive)]) == [1])
        #expect(restored([Row("study:1", chest)], in: [Row("study:1"), Row("study:1", archive)]) == [0, 1])
    }

    /// Each identifier is judged by itself: one selected row found in its
    /// database does not take away another whose database is gone.
    @Test func eachIdentifierIsJudgedByItself() {
        let listed = [Row("study:1"), Row("study:1", archive), Row("study:2")]
        #expect(restored([Row("study:1", archive), Row("study:2", archive)], in: listed) == [1, 2])
    }

    /// What the rule cannot judge stays as the identifiers found it: a
    /// candidate outside the list, one without an identifier, one whose
    /// identifier no selected row has.
    @Test func aCandidateTheRuleCannotJudgeStays() {
        let listed = [Row("study:1"), Row(nil), Row("study:2")]
        let rows = FederatedSelectionRestore.rows(among: IndexSet([0, 1, 2, 7]), listed: listed, selected: [Row("study:1")],
                                                  identifier: \.identifier, origin: \.origin)
        #expect(Array(rows) == [0, 1, 2, 7])
    }
}
