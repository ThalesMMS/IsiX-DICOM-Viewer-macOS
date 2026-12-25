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

struct WADORequestRulesTests {
    @Test func framesAreCountedFromOne() {
        for (number, index) in [("1", 0), ("2", 1), ("3", 2), ("400", 399), (nil, 0), ("", 0), ("0", 0)] as [(String?, Int)] {
            #expect(WADORequestRules.frameIndex(ofNumber: number) == index)
        }
        #expect(WADORequestRules.frameIndex(ofNumber: "-1") == nil)
    }

    @Test func onlyYesAsksForAnonymization() {
        for value in ["yes", "YES", "Yes", "yes "] { #expect(WADORequestRules.asksForAnonymization(value), "\(value)") }
        for value in [nil, "", "no", "0", "yesterday"] { #expect(!WADORequestRules.asksForAnonymization(value), "\(value ?? "none")") }
    }

    @Test func aMovieIsNoLargerThanTheMaximum() {
        for (asked, size) in [((512, 512), (512, 512)), ((880, 640), (880, 640)), ((881, 881), (880, 880)), ((16_384, 8_192), (880, 440)),
                              ((1_000, 2_000), (440, 880)), ((1, 100_000), (1, 880)), ((Int(Int32.max), Int(Int32.max)), (880, 880)),
                              ((512, 0), (0, 0)), ((0, 0), (0, 0)), ((-512, 512), (0, 0))] {
            #expect(WADORequestRules.movieSize(rows: asked.0, columns: asked.1, maximum: 880) == size, "\(asked)")
        }
        #expect(WADORequestRules.movieSize(rows: 4_096, columns: 4_096, maximum: 0) == (4_096, 4_096))
    }
}
