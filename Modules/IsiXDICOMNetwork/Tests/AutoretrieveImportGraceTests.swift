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

@Suite struct AutoretrieveInTransferTests {

    @Test func aStudyWithoutANumberOfImagesIsAskedForOnce() {
        #expect(AutoretrieveInTransfer.asks(count: 0, inTransfer: nil))
        #expect(!AutoretrieveInTransfer.asks(count: 0, inTransfer: 0))
        #expect(!AutoretrieveInTransfer.asks(count: 0, inTransfer: 120))
    }

    @Test func aKnownNumberAsksAgainOnlyWhenItChanged() {
        #expect(AutoretrieveInTransfer.asks(count: 120, inTransfer: nil))
        #expect(!AutoretrieveInTransfer.asks(count: 120, inTransfer: 120))
        #expect(AutoretrieveInTransfer.asks(count: 150, inTransfer: 120))
        #expect(AutoretrieveInTransfer.asks(count: 120, inTransfer: 0))
    }
}

@Suite struct AutoretrieveImportGraceTests {

    @Test func aStudyThatArrivedIsNotAskedForAgainWhileTheImportCatchesUp() {
        let grace = AutoretrieveImportGrace(grace: 600)
        #expect(grace.asks("study-1", count: 120, now: 1_000))
        grace.arrived("study-1", count: 120, now: 1_010)
        #expect(!grace.asks("study-1", count: 120, now: 1_011))
        #expect(!grace.asks("study-1", count: 120, now: 1_609))
        #expect(grace.asks("study-2", count: 120, now: 1_011))
    }

    @Test func anotherNumberOfImagesOnTheNodeAsksAtOnce() {
        let grace = AutoretrieveImportGrace(grace: 600)
        grace.arrived("study-1", count: 120, now: 1_000)
        #expect(grace.asks("study-1", count: 150, now: 1_001))
    }

    @Test func afterTheGraceTheStudyIsAskedForAgain() {
        let grace = AutoretrieveImportGrace(grace: 600)
        grace.arrived("study-1", count: 120, now: 1_000)
        #expect(grace.asks("study-1", count: 120, now: 1_600))
        // Forgotten once past: a second ask within what was the grace asks too.
        #expect(grace.asks("study-1", count: 120, now: 1_200))
    }

    @Test func switchingTheAutomaticRetrieveForgetsEveryArrival() {
        let grace = AutoretrieveImportGrace(grace: 600)
        grace.arrived("study-1", count: 120, now: 1_000)
        grace.arrived("study-2", count: 3, now: 1_000)
        grace.forgetAll()
        #expect(grace.asks("study-1", count: 120, now: 1_001))
        #expect(grace.asks("study-2", count: 3, now: 1_001))
    }
}
