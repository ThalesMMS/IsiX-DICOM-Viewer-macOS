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

@Suite struct SharedImageRequestsTests {
    @Test func aFailedFileIsAskedForAgainAfterTheInterval() {
        var retry = SharedFileRetry()
        #expect(retry.mayAsk(at: 100) && !retry.hasFailed)
        retry.failed(at: 100)
        #expect(retry.hasFailed && !retry.mayAsk(at: 100) && !retry.mayAsk(at: 104.9) && retry.mayAsk(at: 105))
        retry.askAtOnce()
        #expect(retry.hasFailed && retry.mayAsk(at: 100))
        retry.succeeded()
        #expect(!retry.hasFailed && retry.mayAsk(at: 100))
        retry.askAtOnce()
        #expect(!retry.hasFailed)
    }

    @Test func theMainThreadDoesNotAskAServerThatHasJustFailed() {
        let requests = SharedImageRequests()
        let now = ProcessInfo.processInfo.systemUptime
        var asked = 0
        #expect(requests.display(at: now) { asked += 1; return nil } == nil)
        #expect(requests.display(at: now + 1) { asked += 1; return "file" } == nil)
        #expect(asked == 1)
        // What a loading thread gets says that the server answers again.
        #expect(requests.load { "file" } == "file")
        #expect(requests.display(at: now + 1) { asked += 1; return "file" } == "file")
        #expect(asked == 2)
    }

    @Test func loadersNeverAskForMoreThanTheServerAnswersAtOnce() {
        let requests = SharedImageRequests()
        let running = Mutex((now: 0, most: 0, done: 0))
        let threads = DispatchGroup()
        let loaders = DispatchQueue(label: "loaders", attributes: .concurrent)
        for _ in 0..<44 {
            loaders.async(group: threads) {
                _ = requests.load {
                    running.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
                    Thread.sleep(forTimeInterval: 0.02)
                    running.withLock { $0.now -= 1; $0.done += 1 }
                    return nil
                }
            }
        }
        #expect(threads.wait(timeout: .now() + 20) == .success)
        let seen = running.withLock { $0 }
        #expect(seen.done == 44 && seen.most > 1 && seen.most <= SharedImageRequests.atOnce)
    }
}
