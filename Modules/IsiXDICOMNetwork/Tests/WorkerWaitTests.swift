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
import Synchronization
import Testing
@testable import IsiXDICOMNetwork

/// The wait for an association or a C-FIND made on a thread of its own.
struct WorkerWaitTests {
    private func start(_ seconds: TimeInterval) -> WorkerWait {
        let wait = WorkerWait()
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: seconds)
            wait.ended()
        }
        return wait
    }

    private func seconds(_ body: () -> Void) -> TimeInterval {
        let began = ProcessInfo.processInfo.systemUptime
        body()
        return ProcessInfo.processInfo.systemUptime - began
    }

    /// The listing of a study of 20 series: 40 works of a few milliseconds.
    /// Looked at first after 0.1 s each, they took over 4 s.
    @Test func quickWorksAddNoPause() {
        let took = seconds {
            for _ in 0..<40 {
                let ended = start(0.003).wait(givenUp: { false })
                #expect(ended)
            }
        }
        #expect(took < 2, "40 works of 3 ms took \(took) s")
    }

    @Test func aSlowWorkIsWaitedForWhileTheTurnsRun() {
        var turns = 0, ended = false
        let took = seconds { ended = start(0.3).wait(turn: { turns += 1 }, givenUp: { false }) }
        #expect(ended && took >= 0.29 && turns >= 2 && turns <= 6, "\(turns) turns in \(took) s")
    }

    @Test func givingUpEndsTheWaitWithinATurn() {
        let given = Atomic(false), at = Atomic<UInt64>(0)
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.12)
            at.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
            given.store(true, ordering: .releasing)
        }
        // A work that never ends, as a node that does not answer.
        let ended = WorkerWait().wait(givenUp: { given.load(ordering: .acquiring) })
        #expect(!ended)
        let late = Double(DispatchTime.now().uptimeNanoseconds - at.load(ordering: .relaxed)) / 1e9
        #expect(late < 0.3, "noticed \(late) s after")
        // Given up before it began: not a turn of it.
        let took = seconds { WorkerWait().wait(turn: { Issue.record("a turn") }, givenUp: { true }) }
        #expect(took < 0.05)
    }
}
