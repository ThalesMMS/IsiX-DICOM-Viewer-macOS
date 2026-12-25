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
@testable import IsiXHTTPServer

/// What the web portal answers whoever sent it a file.
struct PortalUploadOutcomeTests {
    @Test func anUploadOfWhichNothingWasImportedIsAFailureThatSaysWhy() {
        let reasons: [(PortalUploadOutcome.Obstacle?, String)] = [(.password, "password"), (.tooLarge, "more than this server accepts"),
                                                                 (.unreadable, "damaged"), (nil, "no DICOM file")]
        for (obstacle, reason) in reasons {
            for ignored in [0, 3] {
                let outcome = PortalUploadOutcome(ignored: ignored, obstacle: obstacle)
                #expect(outcome.status == 422)
                #expect(outcome.message.hasPrefix("Nothing was imported: ") && outcome.message.contains(reason), "\(outcome.message)")
            }
        }
        // Not the sender's fault: the same file may get in later.
        #expect(PortalUploadOutcome(ignored: 1, notStored: 2).status == 500)
    }

    @Test func anUploadOfWhichSomethingWasImportedCountsWhatWasAndWhatWasNot() {
        #expect(PortalUploadOutcome(imported: 1).status == 200)
        #expect(PortalUploadOutcome(imported: 1).message == "Upload completed: 1 file imported.")
        #expect(PortalUploadOutcome(imported: 12, ignored: 1).message == "Upload completed: 12 files imported, 1 file ignored (not DICOM).")
        let partial = PortalUploadOutcome(imported: 2, ignored: 3, notStored: 1, obstacle: .password)
        #expect(partial.status == 200)
        #expect(partial.message == "Upload completed: 2 files imported, 3 files ignored (not DICOM), 1 file not stored by the server."
            + " Part of the ZIP file is protected by a password and was not imported.")
    }

    @Test func aStudySaysOnceWhoSentIt() {
        func marked(_ comment: String?, by name: String) -> String? { PortalUploadMark.comment(comment, adding: "Uploaded by ", of: name) }
        #expect(marked(nil, by: "ana") == "Uploaded by ana" && marked("", by: "ana") == "Uploaded by ana")
        #expect(marked("Uploaded by ana", by: "ana") == nil)
        #expect(marked("Uploaded by ana", by: "rui") == "Uploaded by ana\nUploaded by rui")
        #expect(marked("Uploaded by ana\nUploaded by rui", by: "ana") == nil && marked("Uploaded by ana\nUploaded by rui", by: "rui") == nil)
        #expect(marked("No change.", by: "ana") == "No change.\nUploaded by ana" && marked("No change.\n", by: "ana") == "No change.\nUploaded by ana")
        // The comments written before, one mark after the other.
        #expect(marked("No change.Uploaded by anaUploaded by ana", by: "ana") == nil && marked("Uploaded by anaUploaded by rui", by: "ana") == nil)
        // The name of another account may begin with this one.
        #expect(marked("Uploaded by anabela", by: "ana") == "Uploaded by anabela\nUploaded by ana")
        #expect(marked("Uploaded by ana maria", by: "ana") == "Uploaded by ana maria\nUploaded by ana")
        #expect(marked("Uploaded by anabela\nUploaded by ana", by: "ana") == nil)
    }
}
