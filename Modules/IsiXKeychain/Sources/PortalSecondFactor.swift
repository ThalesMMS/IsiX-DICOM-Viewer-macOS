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
import Security

/// An account is the permanent object URI in the portal's own database. Local
/// and plugin logins for that account must prove possession of the same key.
/// Only the session owns a ticket. The Keychain holds the durable generation,
/// throttle and highest accepted counter, even across application restarts.
public final class PortalSecondFactor: @unchecked Sendable {
    public struct Ticket: Sendable {
        fileprivate let account: String
        fileprivate let generation: UUID
        fileprivate let issued: Date
        public let nonce = UUID().uuidString
    }

    public struct Prompt: Sendable {
        public let ticket: Ticket
        public let enrollmentKey: String?
    }

    public struct Grant: Sendable {
        fileprivate let account: String
        fileprivate let generation: UUID
    }

    public enum Result: Sendable {
        case verified(Grant, recovery: String?)
        case recovered(Prompt)
        case rejected
        case throttled
        case unavailable
    }

    private struct Record: Codable {
        var generation = UUID()
        var secret = Data()
        var recoveryDigest: Data?
        var counter: UInt64?
        var failures = 0
        var retryAfter = Date.distantPast
    }

    private let lock = NSLock()
    private let keychain: SecKeychain?
    private let now: @Sendable () -> Date
    public static let shared = PortalSecondFactor()

    public init(keychain: SecKeychain? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.keychain = keychain
        self.now = now
    }

    /// A new attempt at incomplete enrollment invalidates the old key. Once
    /// enrolled, multiple browsers can have concurrent challenges.
    public func begin(account: String) -> Prompt? {
        lock.lock()
        defer { lock.unlock() }
        do {
            let id = Self.digest(account).base64EncodedString()
            let date = now()
            var record = try read(id) ?? Record()
            guard !(date < record.retryAfter) else { return nil }
            if record.recoveryDigest == nil {
                return try enroll(&record, id, date)
            }
            return Prompt(ticket: Ticket(account: id, generation: record.generation, issued: date), enrollmentKey: nil)
        } catch { return nil }
    }

    private func enroll(_ record: inout Record, _ id: String, _ date: Date) throws -> Prompt {
        record.generation = UUID()
        record.counter = nil
        record.recoveryDigest = nil
        record.secret = Self.randomBytes()
        try write(record, id)
        return Prompt(ticket: Ticket(account: id, generation: record.generation, issued: date),
                      enrollmentKey: Self.base32(record.secret))
    }

    /// Verification and consumption are one serialized operation. Fail closed
    /// if the counter or the new generation cannot be committed.
    public func verify(_ ticket: Ticket, nonce: String, code: String) -> Result {
        lock.lock()
        defer { lock.unlock() }
        do {
            let date = now()
            guard nonce == ticket.nonce, (0..<180).contains(date.timeIntervalSince(ticket.issued)),
                  date.timeIntervalSince1970 >= 0,
                  var record = try read(ticket.account), record.generation == ticket.generation else { return .rejected }
            guard !(date < record.retryAfter) else { return .throttled }
            let step = UInt64(date.timeIntervalSince1970 / 30)
            let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if let digest = record.recoveryDigest, Self.equal(Self.digest(normalized), digest) {
                // No grant yet. Losing the recovery code to a second browser
                // cannot leave an old credential or authenticated session live.
                record.failures = 0
                return .recovered(try enroll(&record, ticket.account, date))
            }
            let expected = Self.totp(record.secret, step: step)
            guard Self.equal(Data(normalized.utf8), Data(expected.utf8)),
                  record.counter.map({ $0 < step }) ?? true else {
                record.failures += 1
                if record.failures >= 5 {
                    record.retryAfter = date.addingTimeInterval(300)
                    record.failures = 0
                }
                try write(record, ticket.account)
                return record.retryAfter > date ? .throttled : .rejected
            }
            record.counter = step
            record.failures = 0
            var recovery: String?
            if record.recoveryDigest == nil {
                let code = Self.base32(Self.randomBytes())
                record.recoveryDigest = Self.digest(code)
                record.generation = UUID()
                recovery = code
            }
            try write(record, ticket.account)
            return .verified(Grant(account: ticket.account, generation: record.generation), recovery: recovery)
        } catch { return .unavailable }
    }

    public func isCurrent(_ grant: Grant, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard grant.account == Self.digest(account).base64EncodedString(),
              let record = try? read(grant.account) else { return false }
        return record.recoveryDigest != nil && record.generation == grant.generation
    }

    /// RFC 6238 with the common SHA-1, 30-second, six-digit authenticator profile.
    static func totp(_ secret: Data, step: UInt64) -> String {
        let message = withUnsafeBytes(of: step.bigEndian) { Data($0) }
        let mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: secret)))
        let offset = Int(mac[19] & 15)
        let value = mac[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } & 0x7fffffff
        return String(format: "%06u", value % 1_000_000)
    }

    private static func equal(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func digest(_ value: String) -> Data { Data(SHA256.hash(data: Data(value.utf8))) }

    private static func randomBytes() -> Data {
        var random = SystemRandomNumberGenerator()
        return Data((0..<20).map { _ in UInt8.random(in: 0...255, using: &random) })
    }

    /// Exactly 160 bits, so no padding or partial group.
    private static func base32(_ data: Data) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var output = ""
        var buffer = 0, bits = 0
        for byte in data {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[(buffer >> bits) & 31])
            }
        }
        return output
    }

    private enum Failure: Error { case keychain }
    private func query(_ id: String, adding: Bool = false) -> [String: Any] {
        var fields: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.isix.WebPortal.TOTP.v1",
            kSecAttrAccount as String: id,
            kSecAttrSynchronizable as String: false
        ]
        if let keychain {
            if adding { fields[kSecUseKeychain as String] = keychain }
            else { fields[kSecMatchSearchList as String] = [keychain] }
        }
        return fields
    }

    private func read(_ id: String) throws -> Record? {
        var fields = query(id)
        fields[kSecReturnData as String] = true
        fields[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(fields as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw Failure.keychain }
        return try PropertyListDecoder().decode(Record.self, from: data)
    }

    private func write(_ record: Record, _ id: String) throws {
        let changes = [kSecValueData as String: try PropertyListEncoder().encode(record)]
        let status = SecItemUpdate(query(id) as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var fields = query(id, adding: true)
            fields[kSecValueData as String] = changes[kSecValueData as String]
            fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(fields as CFDictionary, nil) == errSecSuccess else { throw Failure.keychain }
        } else if status != errSecSuccess { throw Failure.keychain }
    }
}
