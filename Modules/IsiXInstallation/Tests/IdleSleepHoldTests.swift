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
@testable import IsiXInstallation

/// When the Mac is kept from sleeping for inactivity, with the system's
/// activity and the passing of time replaced.
struct IdleSleepHoldTests {

    /// The activities begun and ended, and the ends arranged for later.
    private final class System: Sendable {
        private struct Record: Sendable {
            var begun = 0, ended = 0
            var arranged: [@Sendable () -> Void] = []
        }
        private let record = Mutex(Record())

        var begun: Int { record.withLock { $0.begun } }
        var ended: Int { record.withLock { $0.ended } }

        func hold() -> IdleSleepHold {
            IdleSleepHold(begin: { [self] in
                record.withLock { $0.begun += 1 }
                return { [self] in record.withLock { $0.ended += 1 } }
            }, later: { [self] seconds, body in
                #expect(seconds == IdleSleepHold.settleSeconds)
                record.withLock { $0.arranged.append(body) }
            })
        }

        /// The seconds after every end so far have passed.
        func passSeconds() {
            let bodies = record.withLock { record in
                defer { record.arranged = [] }
                return record.arranged
            }
            for body in bodies { body() }
        }
    }

    private struct Failure: Error {}

    @Test func nothingIsHeldWithoutWork() {
        let system = System(), hold = system.hold()
        // What a source with nothing to do says, over and over.
        for _ in 0..<3 {
            hold.set(.activity, isWorking: false)
            hold.set(.reception, isWorking: false)
        }
        system.passSeconds()
        #expect(!hold.isHeld)
        #expect(system.begun == 0 && system.ended == 0)
    }

    @Test func twoTransfersHoldOneActivityUntilTheLastEnds() {
        let system = System(), hold = system.hold()
        hold.set(.activity, isWorking: true)
        hold.set(.activity, isWorking: true)
        hold.set(.reception, isWorking: true)
        hold.set(.activity, isWorking: false)
        system.passSeconds()
        #expect(hold.isHeld)
        #expect(system.begun == 1 && system.ended == 0)
        hold.set(.reception, isWorking: false)
        #expect(hold.isHeld)
        system.passSeconds()
        #expect(!hold.isHeld)
        #expect(system.begun == 1 && system.ended == 1)
    }

    @Test func workThatFollowsKeepsTheSameActivity() {
        let system = System(), hold = system.hold()
        hold.set(.activity, isWorking: true)
        hold.set(.activity, isWorking: false)
        hold.set(.activity, isWorking: true)
        system.passSeconds()        // arranged by the first end
        #expect(hold.isHeld)
        hold.set(.activity, isWorking: false)
        system.passSeconds()
        #expect(!hold.isHeld)
        #expect(system.begun == 1 && system.ended == 1)
        // Work of later begins another.
        hold.set(.activity, isWorking: true)
        #expect(hold.isHeld)
        #expect(system.begun == 2)
    }

    @Test func successAndErrorLetGo() {
        let system = System(), hold = system.hold()
        #expect(hold.during { hold.isHeld })
        system.passSeconds()
        #expect(!hold.isHeld)
        #expect(throws: Failure.self) {
            try hold.during {
                #expect(hold.isHeld)
                throw Failure()
            }
        }
        system.passSeconds()
        #expect(!hold.isHeld)
        #expect(system.begun == 2 && system.ended == 2)
    }

    @Test func cancellationLetsGo() async {
        let system = System(), hold = system.hold()
        let task = Task {
            hold.during {
                while !Task.isCancelled { Thread.sleep(forTimeInterval: 0.001) }
            }
        }
        while !hold.isHeld { await Task.yield() }
        system.passSeconds()
        #expect(hold.isHeld)
        task.cancel()
        await task.value
        system.passSeconds()
        #expect(!hold.isHeld)
        #expect(system.begun == 1 && system.ended == 1)
    }

    /// The system's own activity, begun and ended for real.
    @Test func theActivityOfTheAppBegins() {
        #expect(!IdleSleepHold.process.isHeld)
        IdleSleepHold.process.during { #expect(IdleSleepHold.process.isHeld) }
        #expect(IdleSleepHold.process.isHeld)      // for some seconds more
    }
}
