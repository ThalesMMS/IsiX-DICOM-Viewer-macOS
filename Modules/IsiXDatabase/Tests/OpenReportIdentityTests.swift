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

private func study(_ row: Int, _ uid: String?, _ patient: String?, store: String = "S") -> OpenReportIdentity {
    OpenReportIdentity(row: URL(string: "x-coredata://\(store)/Study/p\(row)")!, studyInstanceUID: uid, patientUID: patient)
}

@Suite struct OpenReportIdentityTests {
    private let opened = study(4, "1.2.3", "DOE JANE-42-19700101")

    @Test func theRowTellsTheStudyInACopyOfTheIndex() {
        #expect(opened.isSameStudy(as: opened))
        // Its patient was corrected on the other computer.
        #expect(opened.isSameStudy(as: study(4, "1.2.3", "ROE JANE-42-19700101")))
        #expect(!opened.isSameStudy(as: study(4, "1.2.9", "DOE JANE-42-19700101")))
    }

    @Test func theUIDAndThePatientTellItInAnIndexMadeAgain() {
        #expect(opened.isSameStudy(as: study(9, "1.2.3", "doe jane-42-19700101", store: "T")))
        #expect(!opened.isSameStudy(as: study(9, "1.2.3", "ROE JANE-42-19700101", store: "T")))
        #expect(!opened.isSameStudy(as: study(9, "1.2.3", nil, store: "T")))
        #expect(!study(4, nil, "DOE").isSameStudy(as: study(9, nil, "DOE")))
    }

    @Test func aReportNeverGoesToAnotherPatientsStudyWithTheSameUID() {
        let other = study(7, "1.2.3", "ROE RICHARD-43-19600101")
        #expect(opened.index(among: [other, study(4, "1.2.3", "DOE JANE-42-19700101")]) == 1)
        #expect(opened.index(among: [other]) == nil)
        #expect(opened.index(among: []) == nil)
    }

    @Test func theRowComesFirstAndADoubtIsNoAnswer() {
        let twin = study(8, "1.2.3", "DOE JANE-42-19700101")
        #expect(opened.index(among: [twin, opened]) == 1)
        #expect(opened.index(among: [twin]) == 0)
        #expect(opened.index(among: [twin, study(9, "1.2.3", "DOE JANE-42-19700101")]) == nil)
    }
}
