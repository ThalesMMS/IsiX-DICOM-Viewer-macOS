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
@testable import IsiXDICOMNetwork

@Suite struct StudyTransferTests {
    @Test func theSameStudyToAnotherPlaceIsAnotherTransfer() {
        let here = StudyTransfer(item: "study"), archive = StudyTransfer(item: "study", destination: "ARCHIVE", thisComputer: "THISMAC")
        #expect(here != archive)
        #expect(archive != StudyTransfer(item: "study", destination: "WARD", thisComputer: "THISMAC"))
        #expect(archive == StudyTransfer(item: "study", destination: "ARCHIVE", thisComputer: "THISMAC"))
    }

    @Test func thisComputersOwnEntryAmongTheNodesIsThisComputer() {
        #expect(StudyTransfer(item: "study", destination: "THISMAC", thisComputer: "THISMAC") == StudyTransfer(item: "study"))
    }

    @Test func aPluginReadsOneNumberForEachStudy() {
        let counts = StudyTransfer.countsByItem([StudyTransfer(item: "study"): 12, StudyTransfer(item: "study", destination: "ARCHIVE"): 15,
                                                 StudyTransfer(item: "other", destination: "ARCHIVE"): 3])
        #expect(counts == ["study": 15, "other": 3])
    }
}
