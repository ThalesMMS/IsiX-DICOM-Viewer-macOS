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
@testable import IsiXHTTPServer

@Suite struct PortalArchivePasswordsTests {
    @Test func eachDownloadOfAnArchiveHasAPasswordOfItsOwn() {
        let time = Mutex(Date(timeIntervalSinceReferenceDate: 0))
        let passwords = PortalArchivePasswords(now: { time.withLock { $0 } })
        let first = passwords.offer("study", to: "ann"), second = passwords.offer("study", to: "ann")
        #expect(first.password != second.password && first.code != second.code)
        #expect(first.password.count == 19 && !first.password.contains("*") && !first.code.contains(first.password))

        #expect(passwords.password(for: first.code, item: "study", account: "ann") == first.password)
        #expect(passwords.password(for: first.code, item: "study", account: "ann") == first.password, "a browser that asks again")
        #expect(passwords.password(for: second.code, item: "study", account: "ann") == second.password)
        #expect(passwords.password(for: first.code, item: "other", account: "ann") == nil)
        #expect(passwords.password(for: first.code, item: "study", account: "bob") == nil)
        #expect(passwords.password(for: "", item: "study", account: "ann") == nil)

        time.withLock { $0 += 1800 }
        #expect(passwords.password(for: first.code, item: "study", account: "ann") == nil)
    }
}
