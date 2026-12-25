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
@testable import IsiXStorage

@Suite struct LegacyStudyNotesTests {
    typealias Study = LegacyDatabase.Study

    /// Stands for a database: the table only compares identities.
    private final class Database {}
    private let one = Database(), other = Database()

    @Test func aSecondImportKeepsWhatTheFirstStillHasToBring() {
        var notes = LegacyStudyNotes()
        _ = notes.begin([Study(uid: "1", comments: ["first", "", "", ""]), Study(uid: "2", state: 3)], into: ObjectIdentifier(one))
        #expect(notes.take("1", in: ObjectIdentifier(one))?.comments == ["first", "", "", ""])
        _ = notes.begin([Study(uid: "3", albums: ["Teaching"]), Study(uid: "4")], into: ObjectIdentifier(one))
        // The study without notes is not waited for.
        #expect(notes.studies(waitingIn: ObjectIdentifier(one)) == ["2", "3"])
        #expect(notes.take("2", in: ObjectIdentifier(one))?.state == 3)
        #expect(notes.take("3", in: ObjectIdentifier(one))?.albums == ["Teaching"])
        #expect(notes.isEmpty)
        // Each is handed out once.
        #expect(notes.take("2", in: ObjectIdentifier(one)) == nil)
    }

    @Test func importsIntoDifferentDatabasesDoNotMix() {
        var notes = LegacyStudyNotes()
        _ = notes.begin([Study(uid: "1", state: 1), Study(uid: "2", state: 1)], into: ObjectIdentifier(one))
        _ = notes.begin([Study(uid: "1", state: 2)], into: ObjectIdentifier(other))
        #expect(notes.studies(waitingIn: ObjectIdentifier(one)) == ["1", "2"])
        #expect(notes.studies(waitingIn: ObjectIdentifier(other)) == ["1"])
        #expect(notes.take("2", in: ObjectIdentifier(other)) == nil)
        #expect(notes.take("1", in: ObjectIdentifier(other))?.state == 2)
        #expect(notes.take("1", in: ObjectIdentifier(one))?.state == 1)
        #expect(notes.studies(waitingIn: ObjectIdentifier(one)) == ["2"])
    }

    @Test func aStudyOfBothFoldersHasTheNotesOfBoth() {
        var notes = LegacyStudyNotes()
        _ = notes.begin([Study(uid: "1", comments: ["kept", "", "", ""], albums: ["Teaching", "Cases"])], into: ObjectIdentifier(one))
        _ = notes.begin([Study(uid: "1", comments: ["not taken", "added", "", ""], state: 4, albums: ["Cases", "Knee"], isLocked: true)],
                        into: ObjectIdentifier(one))
        let study = notes.take("1", in: ObjectIdentifier(one))
        #expect(study == Study(uid: "1", comments: ["kept", "added", "", ""], state: 4, albums: ["Teaching", "Cases", "Knee"], isLocked: true))
        // What was written here since stays.
        let missing = study?.notesMissing(comments: ["", "written here", "", ""], state: 2, albums: ["Knee"], isLocked: false)
        #expect(missing == LegacyDatabase.MissingNotes(comments: [0: "kept"], state: nil, albums: ["Teaching", "Cases"], locks: true))
        #expect(notes.isEmpty)
    }

    @Test func anImportThatEndsWithdrawsOnlyItsOwn() {
        var notes = LegacyStudyNotes()
        let first = notes.begin([Study(uid: "1", state: 1), Study(uid: "2", state: 1)], into: ObjectIdentifier(one))
        let second = notes.begin([Study(uid: "2", state: 2), Study(uid: "3", state: 2)], into: ObjectIdentifier(one))
        #expect(notes.studies(waitingFor: first) == ["1", "2"])
        notes.end(first)
        #expect(notes.studies(waitingFor: first).isEmpty)
        #expect(notes.take("1", in: ObjectIdentifier(one)) == nil)
        #expect(notes.take("2", in: ObjectIdentifier(one))?.state == 2)
        notes.end(second)
        #expect(notes.isEmpty && notes.take("3", in: ObjectIdentifier(one)) == nil)
    }
}
