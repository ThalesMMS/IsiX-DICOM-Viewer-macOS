//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import Synchronization
import Testing
import IsiXDatabase

@Suite struct SharedEditQueueTests {

    /// What a server was sent, and how each change ended.
    private final class Log: Sendable {
        let sent = Mutex<[Int]>([])
        let ended = Mutex<[SharedEditQueue.Outcome]>([])
        func send(_ number: Int, _ taken: Bool) -> Bool {
            sent.withLock { $0.append(number) }
            return taken
        }
        func end(_ outcome: SharedEditQueue.Outcome) { ended.withLock { $0.append(outcome) } }
    }

    @Test func changesGoInOrderAndTheirFailuresAreToldOnce() {
        let queue = SharedEditQueue(), log = Log()
        for (number, taken) in [true, false, false, true, false].enumerated() {
            queue.add({ log.send(number, taken) }, ended: log.end)
            queue.wait()
        }
        #expect(log.sent.withLock { $0 } == [0, 1, 2, 3, 4])
        #expect(log.ended.withLock { $0 } == [.taken, .failed(isFirst: true), .failed(isFirst: false), .taken, .failed(isFirst: true)])
    }

    @Test func whatWasChangedBeforeTheServerFailedIsNotSentToIt() {
        let queue = SharedEditQueue(), log = Log(), made = DispatchSemaphore(value: 0)
        for number in 0..<100 {
            queue.add({
                if number == 0 { made.wait() }
                return log.send(number, number > 0)
            }, ended: log.end)
        }
        made.signal()
        queue.wait()
        #expect(log.sent.withLock { $0 } == [0], "a server that does not answer was asked for each change")
        #expect(log.ended.withLock { $0 } == [.failed(isFirst: true)] + Array(repeating: .failed(isFirst: false), count: 99))
        queue.add({ log.send(100, true) }, ended: log.end)
        queue.wait()
        #expect(log.sent.withLock { $0 } == [0, 100] && log.ended.withLock { $0.last } == .taken)
    }

    @Test func aFailureThatIsNotToldLeavesTheNextToBeTold() {
        let queue = SharedEditQueue(), log = Log()
        queue.add(tells: false, { false }, ended: log.end)
        queue.wait()
        queue.add({ false }, ended: log.end)
        queue.wait()
        #expect(log.ended.withLock { $0 } == [.failed(isFirst: false), .failed(isFirst: true)])
    }

    @Test @MainActor func aRefusedChangeGoesBackToWhatTheServerHas() throws {
        let context = try makeDatabaseContext()
        let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context)
        try context.save()
        let row = image.objectID, journal = SharedEditJournal()
        let first = journal.begin(row, "comment", former: .text("a"))
        #expect(journal.refused(row, "comment", change: first) == .text("a"))
        // b was taken; the index here, not saved since, still has a as the former value of c.
        _ = journal.begin(row, "comment", former: .text("a"))
        journal.taken(row, "comment", .text("b"))
        let third = journal.begin(row, "comment", former: .text("a")), fourth = journal.begin(row, "comment", former: .text("a"))
        #expect(journal.refused(row, "comment", change: third) == nil, "a refused change was undone under a later one")
        #expect(journal.refused(row, "comment", change: fourth) == .text("b"))
        #expect(journal.begin(row, "stateText", former: .none) == 1)
        #expect(journal.refused(row, "stateText", change: 1) == SharedRowEdit.Value.none)
    }
}
