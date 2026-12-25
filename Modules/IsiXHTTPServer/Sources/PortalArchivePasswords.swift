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

/// The passwords of the encrypted archives the portal sends.
///
/// The password of an account cannot open them: the portal does not keep it.
/// Each download gets one of its own, which a page of the portal shows before
/// the file is asked for. The page asks for it with a code, which stands for
/// the password in the address: neither the address nor the archive gives the
/// password away.
public final class PortalArchivePasswords: Sendable {
    public struct Offer: Equatable, Sendable {
        /// What the address of the archive carries.
        public let code: String
        /// What opens the archive.
        public let password: String
    }

    private struct Entry: Sendable {
        let password: String
        let item: String
        let account: String
        let offered: Date
    }

    /// Letters and digits that are not taken for one another.
    private static let characters = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")

    private let entries = Mutex<[String: Entry]>([:])
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    private func isValid(_ entry: Entry, at time: Date) -> Bool {
        (0..<1800).contains(time.timeIntervalSince(entry.offered))
    }

    /// A password for one download of `item` by `account`.
    public func offer(_ item: String, to account: String) -> Offer {
        var generator = SystemRandomNumberGenerator()
        let code = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
        let password = (0..<4).map { _ in
            String((0..<4).map { _ in Self.characters.randomElement(using: &generator)! })
        }.joined(separator: "-")
        entries.withLock { offered in
            let time = now()
            offered = offered.filter { isValid($0.value, at: time) }
            offered[code] = Entry(password: password, item: item, account: account, offered: time)
        }
        return Offer(code: code, password: password)
    }

    /// The password told for that download. It is good for half an hour, for a
    /// browser that asks for the file again; nil after it, for another item or
    /// for another account.
    public func password(for code: String, item: String, account: String) -> String? {
        entries.withLock { offered in
            guard let entry = offered[code], entry.item == item, entry.account == account, isValid(entry, at: now()) else { return nil }
            return entry.password
        }
    }
}
