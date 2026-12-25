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
import Security
import Synchronization

/// A provisioning service publishes complete identities in the Keychain under
/// one label. The service owns the issuer account, its key and its authorizations.
/// The app never exports keys, performs public issuance or changes the XML-RPC
/// preference. Reconstructing the selection from the retained identities also
/// covers interruption between publication and activation.
public final class PortalCertificateManager {
    public struct Identity {
        public let identity: SecIdentity
        public let chain: [SecCertificate]
        public let expiration: Date
    }

    public enum Problem: Sendable {
        case unavailable, invalid, clock, renewal, activation
    }

    public struct Status: Sendable {
        public private(set) var expiration: Date?
        public private(set) var attempt: Date?
        public private(set) var problem: Problem?
    }

    private static let published = Mutex(Status())
    public static var status: Status { published.withLock { $0 } }
    private let keychain: SecKeychain?
    private let anchors: [SecCertificate]
    private let now: () -> Date
    private let requestRenewal: () -> Void
    private var active: Identity?
    private var previous: Identity?
    private var deadline = Date.distantPast
    private var checked = Date.distantPast
    private var failures = 0
    private var configuration: [String] = []

    public func invalidate() { deadline = .distantPast }

    public init(keychain: SecKeychain? = nil, anchors: [SecCertificate] = [], now: @escaping () -> Date = { Date() },
                requestRenewal: @escaping () -> Void = {}) {
        self.keychain = keychain
        self.anchors = anchors
        self.now = now
        self.requestRenewal = requestRenewal
    }

    public static func expiration(of certificate: SecCertificate) -> Date? {
        date(kSecOIDX509V1ValidityNotAfter, of: certificate)
    }

    private static func date(_ key: CFString, of certificate: SecCertificate) -> Date? {
        let properties = SecCertificateCopyValues(certificate, [key] as CFArray, nil) as? [String: Any]
        let property = properties?[key as String] as? [String: Any]
        guard let value = property?[kSecPropertyKeyValue as String] as? NSNumber else { return nil }
        return Date(timeIntervalSinceReferenceDate: value.doubleValue)
    }

    /// Match a complete identity by the externally assigned certificate label.
    /// No preferred identity is created, and unrelated keys are never selected.
    private func candidates(label: String) throws -> [SecIdentity] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: label,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
            kSecReturnRef as String: true
        ]
        if let keychain { query[kSecMatchSearchList as String] = [keychain] }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [[String: Any]], !items.isEmpty else {
            throw Validation.unavailable
        }
        // The legacy file-based Keychain can ignore a label constraint on
        // kSecClassIdentity. Check the returned label before touching a key.
        let matching = items.compactMap { fields -> SecIdentity? in
            guard fields[kSecAttrLabel as String] as? String == label else { return nil }
            return KeychainIdentities.identity(in: fields)
        }
        guard !matching.isEmpty else { throw Validation.unavailable }
        return matching
    }

    private enum Validation: Error { case unavailable, invalid, clock }

    private func validate(_ identity: SecIdentity, host: String, date: Date) throws -> Identity {
        guard !host.isEmpty, !host.contains("*"), !host.contains("\0"),
              let leaf = KeychainIdentities.certificate(of: identity),
              let start = Self.date(kSecOIDX509V1ValidityNotBefore, of: leaf),
              let expiry = Self.expiration(of: leaf) else { throw Validation.invalid }
        guard !(date < start), date < expiry else { throw Validation.clock }

        // Server policy checks the name, serverAuth, key usage and the chain.
        // Require a SAN even where the OS might accept a legacy common name.
        let values = SecCertificateCopyValues(leaf, [kSecOIDSubjectAltName] as CFArray, nil) as? [String: Any]
        guard values?[kSecOIDSubjectAltName as String] != nil,
              KeychainIdentities.allowsServerUse(leaf) else { throw Validation.invalid }
        var trust: SecTrust?
        let policy = SecPolicyCreateSSL(true, host as CFString)
        guard SecTrustCreateWithCertificates([leaf] as CFArray, policy, &trust) == errSecSuccess, let trust,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustSetVerifyDate(trust, date as CFDate) == errSecSuccess else { throw Validation.invalid }
        if !anchors.isEmpty {
            guard SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else { throw Validation.invalid }
        }
        guard SecTrustEvaluateWithError(trust, nil),
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], chain.count > 1,
              let publicKey = SecCertificateCopyKey(leaf) else { throw Validation.invalid }

        // Prove possession, including authorization to sign, using the actual
        // non-exportable key. A certificate alone cannot activate a listener.
        var privateKey: SecKey?
        guard SecIdentityCopyPrivateKey(identity, &privateKey) == errSecSuccess, let privateKey else {
            throw Validation.unavailable
        }
        let algorithms: [SecKeyAlgorithm] = [.ecdsaSignatureMessageX962SHA256, .rsaSignatureMessagePKCS1v15SHA256]
        let challenge = Data(UUID().uuidString.utf8) as CFData
        guard let algorithm = algorithms.first(where: { SecKeyIsAlgorithmSupported(privateKey, .sign, $0) }),
              let signature = SecKeyCreateSignature(privateKey, algorithm, challenge, nil),
              SecKeyVerifySignature(publicKey, algorithm, challenge, signature, nil) else { throw Validation.unavailable }
        return Identity(identity: identity, chain: chain, expiration: expiry)
    }

    /// Called on the listener thread. The wake-up tick only compares dates and
    /// configuration until a new check is due. A failed bind leaves the old
    /// listener's identity selected. The publisher retains old pairs on disk.
    @discardableResult
    public func refresh(label: String, host: String, manual: () -> SecIdentity?,
                        activate: (SecIdentity, [SecCertificate]) throws -> Void) -> Bool {
        let date = now()
        let changed = configuration != [label, host]
        guard changed || !(date < deadline) || date < checked else { return active != nil }
        if changed { configuration = [label, host]; failures = 0 }
        let backwards = date < checked
        checked = date
        var problem: Problem?
        var proposed: Identity?
        if backwards {
            problem = .clock
        } else if label.isEmpty {
            if let identity = manual(), let certificate = KeychainIdentities.certificate(of: identity),
               let expiry = Self.expiration(of: certificate) {
                proposed = Identity(identity: identity, chain: KeychainIdentities.certificateChain(for: identity) ?? [certificate],
                                    expiration: expiry)
            } else { problem = .unavailable }
        } else {
            do {
                let items = try candidates(label: label)
                for item in items {
                    do {
                        let valid = try validate(item, host: host, date: date)
                        if proposed == nil || valid.expiration > proposed!.expiration { proposed = valid }
                    } catch Validation.clock {
                        if let leaf = KeychainIdentities.certificate(of: item),
                           let expiration = Self.expiration(of: leaf), expiration > date { problem = .clock }
                    } catch Validation.unavailable { problem = .unavailable }
                    catch { problem = .invalid }
                }
                if proposed == nil && problem == nil { problem = .clock }
            } catch { problem = .unavailable }

            if active == nil && proposed == nil, let fallback = manual() {
                proposed = try? validate(fallback, host: host, date: date)
            }
        }
        if let candidate = proposed, let leaf = candidate.chain.first,
           active?.chain.first.map({ !CFEqual($0, leaf) }) ?? true,
           label.isEmpty || changed || candidate.expiration > (active?.expiration ?? .distantPast) {
            do {
                try activate(candidate.identity, candidate.chain)
                previous = active
                active = candidate
            } catch { problem = .activation }
        }
        let remaining = active?.expiration.timeIntervalSince(date) ?? 0
        let renewalWindow: TimeInterval = 30 * 86400
        if problem == nil && remaining <= renewalWindow { problem = .renewal }
        if let problem {
            let retries: [TimeInterval] = [60, 300, 900, 3600]
            deadline = date.addingTimeInterval(retries[min(failures, retries.count - 1)])
            if !label.isEmpty && failures < retries.count && problem != .clock { requestRenewal() }
            failures = min(failures + 1, retries.count)
        } else {
            failures = 0
            deadline = date.addingTimeInterval(min(3600, remaining - renewalWindow))
        }
        Self.published.withLock { $0 = Status(expiration: active?.expiration, attempt: date, problem: problem) }
        return active != nil
    }
}
