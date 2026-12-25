//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXDICOMNetwork
import Testing

/// What a C-GET asks for again for want of a context in the syntax of a video.
struct GetVideoPassTests {
    private func answer(_ status: UInt, completed: UInt = 0, failed: UInt = 0, warnings: UInt = 0, remaining: UInt = 0,
                        _ list: String? = nil) -> GetVideoPass.Answer {
        .init(status: status, completed: completed, failed: failed, warnings: warnings, remaining: remaining, failedList: list)
    }

    @Test func whatTheNodeNamedIsAskedForBySeries() {
        let series = ["1.1": "1", "2.1": "2", "1.2": "1"]
        let first = answer(0xB000, completed: 4, failed: 4, "1.1\\2.1\\1.2\\9\\1.1")
        #expect(GetVideoPass.requests(after: first, nodeTakesVideos: true) { series[$0] }
                == [.init(series: "1", instances: ["1.1", "1.2"]), .init(series: "2", instances: ["2.1"]), .init(series: nil, instances: ["9"])])
        #expect(GetVideoPass.requests(after: first, nodeTakesVideos: false) { series[$0] } == [])
    }

    @Test func nothingElseIsAskedForAgain() {
        for other in [answer(0, completed: 4), answer(0xB000, completed: 4, warnings: 1), answer(0xB000, completed: 4, failed: 1),
                      answer(0xFE00, completed: 1, failed: 1, remaining: 2, "1.1"), answer(0xB000, completed: 1, failed: 1, remaining: 2, "1.1"),
                      answer(0xC000, failed: 1, "1.1"), answer(0xA701, failed: 1, "1.1")] {
            #expect(GetVideoPass.requests(after: other, nodeTakesVideos: true) { _ in nil } == [])
        }
        #expect(!GetVideoPass.requests(after: answer(0xA702, failed: 1, "1.1"), nodeTakesVideos: true) { _ in nil }.isEmpty)
    }

    @Test func whatCameIsCountedWithTheRest() {
        let both = GetVideoPass.Request(series: nil, instances: ["1", "2"])
        // All of it came: as a request that ended in success.
        #expect(GetVideoPass.merged(answer(0xB000, completed: 4, failed: 2, "1\\2"), with: answer(0, completed: 2), to: both) == answer(0, completed: 6))
        #expect(GetVideoPass.merged(answer(0xA702, failed: 2, "1\\2"), with: answer(0, completed: 2), to: both) == answer(0, completed: 2))
        // One came, and one of another series is still missing.
        #expect(GetVideoPass.merged(answer(0xA702, failed: 3, "1\\2\\3"), with: answer(0xB000, completed: 1, failed: 1, "2"), to: both)
                == answer(0xB000, completed: 1, failed: 2, "2\\3"))
        #expect(GetVideoPass.merged(answer(0xB000, completed: 4, failed: 2, "1\\2"), with: answer(0xB000, completed: 1, warnings: 1), to: both)
                == answer(0xB000, completed: 5, warnings: 1))
        // Nothing came, or it is not known what.
        let first = answer(0xB000, completed: 4, failed: 2, "1\\2")
        for second in [answer(0xA702, failed: 2, "1\\2"), answer(0xB000, completed: 1, failed: 1), answer(0xFE00, completed: 1, remaining: 1), answer(0)] {
            #expect(GetVideoPass.merged(first, with: second, to: both) == first)
        }
    }
}
