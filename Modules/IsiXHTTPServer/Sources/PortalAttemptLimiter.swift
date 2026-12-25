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

/// How many times each key (an address, an account) may do something within a
/// period. The counts live in memory and start again with the application.
public final class PortalAttemptLimiter: Sendable {
    private let limit: Int
    private let period: TimeInterval
    private let keys: Int
    private let now: @Sendable () -> Date
    private let attempts = Mutex<[String: [Date]]>([:])

    /// `keys` bounds the memory: with that many keys counted, a new one is
    /// refused until the period of another ends.
    public init(limit: Int, period: TimeInterval, keys: Int = 10_000, now: @escaping @Sendable () -> Date = { Date() }) {
        self.limit = limit
        self.period = period
        self.keys = keys
        self.now = now
    }

    /// Counts an attempt of `key`, or answers false when it has none left. A
    /// refused attempt is not counted: insisting does not extend the wait.
    public func admits(_ key: String) -> Bool {
        let date = now()
        return attempts.withLock { attempts in
            // A clock set back leaves no attempt in the future to wait for.
            attempts = attempts.compactMapValues { dates in
                let recent = dates.filter { (0..<period).contains(date.timeIntervalSince($0)) }
                return recent.isEmpty ? nil : recent
            }
            let recent = attempts[key] ?? []
            guard recent.count < limit, !recent.isEmpty || attempts.count < keys else { return false }
            attempts[key] = recent + [date]
            return true
        }
    }

    /// Whether `key` has no attempt left. Asking counts none.
    public func hasSpent(_ key: String) -> Bool {
        let date = now()
        return attempts.withLock { attempts in
            (attempts[key] ?? []).filter { (0..<period).contains(date.timeIntervalSince($0)) }.count >= limit
        }
    }
}

/// The wrong passwords given to the portal's sign-in, within a period. They
/// are counted for an account at one address, so that nobody locks its owner
/// out from another, and, with a higher limit, for an address whatever the
/// account. An account nobody has is counted as any other.
public final class PortalSignInLimiter: Sendable {
    private let byAccount: PortalAttemptLimiter
    private let byAddress: PortalAttemptLimiter

    public init(perAccount: Int = 10, perAddress: Int = 100, period: TimeInterval = 15 * 60,
                now: @escaping @Sendable () -> Date = { Date() }) {
        byAccount = PortalAttemptLimiter(limit: perAccount, period: period, now: now)
        byAddress = PortalAttemptLimiter(limit: perAddress, period: period, now: now)
    }

    /// Whether a sign-in is refused before its password is looked at.
    public func refuses(account: String, address: String) -> Bool {
        byAddress.hasSpent(address) || byAccount.hasSpent(Self.key(account, address))
    }

    /// Counts a wrong password; true when it was the last one admitted.
    public func countFailure(account: String, address: String) -> Bool {
        _ = byAddress.admits(address)
        _ = byAccount.admits(Self.key(account, address))
        return refuses(account: account, address: address)
    }

    /// The name as the accounts are found by it, whatever its case and
    /// accents, and no longer than a name is.
    private static func key(_ account: String, _ address: String) -> String {
        address + "\n" + account.prefix(256).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
