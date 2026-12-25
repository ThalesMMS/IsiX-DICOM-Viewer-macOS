//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CommonCrypto
import Foundation

/// What the accounts of the portal keep of a password.
///
/// The browser never sends the password: it sends the SHA-1 of the password
/// and the name, in hexadecimal. That digest is all it takes to sign in, so it
/// is not what is kept: a copy of the accounts, in a backup or on another
/// computer, would open every one of them. Kept is a slow derivation of it
/// with a random salt, from which neither the digest nor a weak password is
/// quickly found:
///
///     pbkdf2-sha256$<rounds>$<salt>$<key>
///
/// The first field is the version of the form, the rounds are read from the
/// value, and the salt and the key are in hexadecimal. A former value is the
/// digest itself, which is all `stored` needs to make the new one.
public enum PortalPasswordDigest {
    private static let form = "pbkdf2-sha256"
    private static let length = 32
    /// About a tenth of a second, once per sign-in.
    public static let rounds = 600_000
    /// What a value may ask for: one that was damaged does not hold a connection.
    private static let acceptedRounds = 1...10_000_000

    /// What to keep of `digest`, the SHA-1 the browser sends: another value each time.
    public static func stored(for digest: String, rounds: Int = rounds) -> String {
        var generator = SystemRandomNumberGenerator()
        let salt = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return [form, String(rounds), hexadecimal(salt), hexadecimal(key(from: digest, salt: salt, rounds: rounds))].joined(separator: "$")
    }

    /// Whether `value` is a digest as the accounts used to keep it.
    public static func isFormer(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix(form + "$")
    }

    /// Whether `digest`, as a browser sent it, is the one `stored` was made
    /// from. Never for a former value, which is converted first. Without an
    /// account to compare with (nil) it takes as long as with one: the time of
    /// the answer does not tell which names exist.
    public static func matches(_ digest: String, stored: String?) -> Bool {
        let fields = (stored ?? "").split(separator: "$", omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0] == form, let rounds = Int(fields[1]), acceptedRounds.contains(rounds),
              let salt = bytes(fields[2]), let expected = bytes(fields[3]), expected.count == length else {
            _ = key(from: digest, salt: [UInt8](repeating: 0, count: 16), rounds: Self.rounds)
            return false
        }
        // Every byte is compared: the time does not tell how many are right.
        return zip(key(from: digest, salt: salt, rounds: rounds), expected).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0 && !digest.isEmpty
    }

    /// The digest is hexadecimal, and browsers may write it in either case.
    private static func key(from digest: String, salt: [UInt8], rounds: Int) -> [UInt8] {
        let secret = Array(digest.lowercased().utf8).map { CChar(bitPattern: $0) }
        var key = [UInt8](repeating: 0, count: length)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret, secret.count, salt, salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &key, key.count)
        precondition(status == kCCSuccess, "PBKDF2 refuses its parameters")
        return key
    }

    private static func hexadecimal(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func bytes(_ text: Substring) -> [UInt8]? {
        let digits = text.map(\.hexDigitValue)
        guard !digits.isEmpty, digits.count.isMultiple(of: 2), !digits.contains(nil) else { return nil }
        return stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0]! * 16 + digits[$0 + 1]!) }
    }
}
