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
@testable import IsiXImaging

@Suite struct StudyMarkChangesTests {

    // MARK: The attributes

    @Test func theDateAndTheIdentityOfAStudyMakeWhatIsKeptStale() {
        #expect(StudyMarkChanges.makesStale(changed: ["date"]))
        #expect(StudyMarkChanges.makesStale(changed: ["patientID"]))
        #expect(StudyMarkChanges.makesStale(changed: ["patientUID"]))
        #expect(StudyMarkChanges.makesStale(changed: ["name"]))
        #expect(StudyMarkChanges.makesStale(changed: ["studyInstanceUID"]))
        // One of them among others, as an edit of the study list or a merge of patients writes them.
        #expect(StudyMarkChanges.makesStale(changed: ["comment", "patientUID", "name"]))
    }

    @Test func whatAnImportOrANoteWritesDoesNot() {
        #expect(!StudyMarkChanges.makesStale(changed: [String]()))
        #expect(!StudyMarkChanges.makesStale(changed: ["numberOfImages", "dateAdded", "modality"]))
        #expect(!StudyMarkChanges.makesStale(changed: ["comment", "stateText", "studyName", "lockedStudy"]))
        // The birth date and the date a study was opened are not the date the studies are ordered by.
        #expect(!StudyMarkChanges.makesStale(changed: ["dateOfBirth", "dateOpened"]))
        // The keys of a dictionary of changes, as a database context gives them.
        #expect(StudyMarkChanges.makesStale(changed: ["date": 1, "comment": 2].keys))
        #expect(!StudyMarkChanges.makesStale(changed: ["comment": 2].keys))
    }

    // MARK: The contexts that have not saved

    @Test func aSaveCountsOnceForTheChangesBeforeIt() {
        let unsaved = StudyMarkChanges.Unsaved<String>()
        // A save without such a change, as every save of an import: nothing to forget.
        #expect(!unsaved.saved("import"))
        unsaved.changed(in: "list")
        unsaved.changed(in: "list")
        #expect(!unsaved.saved("import"))
        #expect(unsaved.saved("list"))
        #expect(!unsaved.saved("list"))
        // Each context for itself.
        unsaved.changed(in: "list")
        unsaved.changed(in: "reading")
        #expect(unsaved.saved("reading"))
        #expect(unsaved.saved("list"))
        #expect(!unsaved.saved("reading"))
    }

    @Test func changesAndSavesComeFromSeveralThreads() async {
        let unsaved = StudyMarkChanges.Unsaved<Int>()
        let counted = await withTaskGroup(of: Int.self) { group in
            for context in 0..<8 {
                group.addTask {
                    var saves = 0
                    for _ in 0..<200 {
                        unsaved.changed(in: context)
                        if unsaved.saved(context) { saves += 1 }
                    }
                    return saves
                }
            }
            return await group.reduce(0, +)
        }
        #expect(counted == 1600)
        #expect((0..<8).allSatisfy { !unsaved.saved($0) })
    }
}
