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

@Suite struct IncomingArrivalsTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func state(_ size: Int64, _ modified: TimeInterval) -> IncomingArrivals.State {
        IncomingArrivals.State(size: size, modified: start.addingTimeInterval(modified))
    }

    @Test func aFileChangedAMomentAgoWaits() {
        #expect(!IncomingArrivals.isWhole(state(10, 0), before: nil, now: start.addingTimeInterval(1)))
        #expect(!IncomingArrivals.isWhole(state(10, 0), before: (state(10, 0), start.addingTimeInterval(1)), now: start.addingTimeInterval(4)))
        #expect(IncomingArrivals.isWhole(state(10, 0), before: nil, now: start.addingTimeInterval(5)))
    }

    @Test func aFileThatChangedSinceTheLastScanWaitsWhateverItsDate() {
        let now = start.addingTimeInterval(60)
        #expect(!IncomingArrivals.isWhole(state(20, 0), before: (state(10, 0), start), now: now))
        #expect(!IncomingArrivals.isWhole(state(10, 30), before: (state(10, 0), start), now: now))
        #expect(IncomingArrivals.isWhole(state(10, 0), before: (state(10, 0), start), now: now))
    }

    @Test func aFileDatedInTheFutureIsWholeOnceItWasSeenAtRest() {
        let future = state(10, 86_400)
        #expect(!IncomingArrivals.isWhole(future, before: nil, now: start))
        #expect(!IncomingArrivals.isWhole(future, before: (future, start), now: start.addingTimeInterval(4)))
        #expect(IncomingArrivals.isWhole(future, before: (future, start), now: start.addingTimeInterval(5)))
    }

    @Test func aSlowCopyIsWholeOnlyAfterItsLastByteAndAPublishedFileAtOnce() throws {
        let folder = NSTemporaryDirectory() + "incoming-arrivals-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let arrivals = IncomingArrivals()
        let copy = folder + "/large.zip"
        func write(_ bytes: Int, _ time: TimeInterval) throws {
            try Data(count: bytes).write(to: URL(fileURLWithPath: copy))
            try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(time)], ofItemAtPath: copy)
        }
        // A scan every 15 s; the copy stops for longer than the quiet period between its blocks.
        try write(100, 14)
        #expect(!arrivals.isWhole(copy, now: start.addingTimeInterval(15)))
        try write(200, 22)
        #expect(!arrivals.isWhole(copy, now: start.addingTimeInterval(30)))
        try write(300, 38)
        #expect(!arrivals.isWhole(copy, now: start.addingTimeInterval(45)))
        #expect(arrivals.isWhole(copy, now: start.addingTimeInterval(60)))

        // Written under a hidden name and renamed: whole, however recent, under any name, and only that file.
        let draft = folder + "/.draft", published = folder + "/IM1", other = folder + "/IM2"
        try Data("whole".utf8).write(to: URL(fileURLWithPath: draft))
        arrivals.published(draft)
        try FileManager.default.moveItem(atPath: draft, toPath: published)
        try Data("begun".utf8).write(to: URL(fileURLWithPath: other))
        #expect(arrivals.isWhole(published))
        #expect(!arrivals.isWhole(other))
        // What an archive was expanded into does not wait either.
        #expect(arrivals.isWhole(other, isExpanded: { true }))
    }
}
