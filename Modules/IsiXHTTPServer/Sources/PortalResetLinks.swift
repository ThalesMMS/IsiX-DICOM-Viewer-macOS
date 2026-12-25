//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation
import Synchronization

/// One outstanding link per persistent account, scoped to one portal lifetime.
/// Mail clients may preview a URL. Only the form submission consumes a link.
public final class PortalResetLinks: Sendable {
    public struct Account: Equatable, Sendable {
        public let id: URL
        private let name: String
        private let email: String
        private let passwordDate: Date?

        public init(id: URL, name: String, email: String, passwordDate: Date?) {
            self.id = id
            self.name = name
            self.email = email
            self.passwordDate = passwordDate
        }
    }

    private struct Entry: Sendable {
        let account: Account
        let issued: Date
    }

    private let entries = Mutex<[Data: Entry]>([:])
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    private func key(_ code: String) -> Data {
        Data(SHA256.hash(data: Data(code.utf8)))
    }

    private func valid(_ entry: Entry, at time: Date) -> Bool {
        (0..<1800).contains(time.timeIntervalSince(entry.issued))
    }

    public func issue(for account: Account) -> String {
        var generator = SystemRandomNumberGenerator()
        let code = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
        let digest = key(code)
        entries.withLock { outstanding in
            let time = now()
            outstanding = outstanding.filter { $0.value.account.id != account.id && valid($0.value, at: time) }
            outstanding[digest] = Entry(account: account, issued: time)
        }
        return code
    }

    public func account(for code: String) -> Account? {
        guard code.utf8.count == 64 else { return nil }
        let digest = key(code)
        return entries.withLock { outstanding in
            guard let entry = outstanding[digest], valid(entry, at: now()) else {
                outstanding[digest] = nil
                return nil
            }
            return entry.account
        }
    }

    /// Check the current account again at commit time, including changes made
    /// since the email was queued. Only one concurrent submission can proceed.
    public func consume(_ code: String, for account: Account) -> Bool {
        guard code.utf8.count == 64 else { return false }
        let digest = key(code)
        return entries.withLock { outstanding in
            guard let entry = outstanding[digest], entry.account == account, valid(entry, at: now()) else { return false }
            outstanding[digest] = nil
            return true
        }
    }
}
