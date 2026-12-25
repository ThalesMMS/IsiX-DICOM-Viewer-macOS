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
@testable import IsiXImaging

@Suite struct SharedWorkTests {
    private final class Count: Sendable {
        let value = Atomic<Int>(0)
        func next() -> Int { value.wrappingAdd(1, ordering: .relaxed).newValue }
    }

    @Test func threadsThatAskTogetherShareOneResult() {
        let work = SharedWork<String, Int>(), runs = Count(), wrong = Count()
        let started = DispatchSemaphore(value: 0), finish = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        for asker in 0..<8 {
            if asker == 1 { started.wait() } // the first is at work before the others ask
            let thread = Thread {
                let value = work.value(for: "file") {
                    let run = runs.next()
                    started.signal()
                    finish.wait()
                    return run
                }
                if value != 1 { _ = wrong.next() }
                group.leave()
            }
            group.enter()
            thread.start()
        }
        Thread.sleep(forTimeInterval: 0.2) // time for the others to reach the wait
        finish.signal()
        #expect(group.wait(timeout: .now() + 10) == .success)
        #expect(runs.value.load(ordering: .relaxed) == 1)
        #expect(wrong.value.load(ordering: .relaxed) == 0)
    }

    @Test func nothingIsKeptUnlessAsked() {
        let work = SharedWork<String, Int>()
        #expect(work.value(for: "file") { 1 } == 1)
        #expect(work.value(for: "file") { 2 } == 2)
    }

    @Test func theLastResultsAreKept() {
        let work = SharedWork<String, Int>(keeping: 2)
        #expect(work.value(for: "a") { 1 } == 1)
        #expect(work.value(for: "b") { 2 } == 2)
        #expect(work.value(for: "a") { 9 } == 1)
        #expect(work.value(for: "c") { 3 } == 3)
        #expect(work.value(for: "b") { 9 } == 2)
        #expect(work.value(for: "a") { 4 } == 4, "the oldest one made room")
    }

    @Test func aFailureIsNotKept() {
        let work = SharedWork<String, Int>(keeping: 2)
        #expect(work.value(for: "file") { nil } == nil)
        #expect(work.value(for: "file") { 5 } == 5)
    }
}
