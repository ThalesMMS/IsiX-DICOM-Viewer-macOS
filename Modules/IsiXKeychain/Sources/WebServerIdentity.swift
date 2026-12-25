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

/// The identity the web portal and XML-RPC serve HTTPS with: the one the
/// preferences chose, or else a self-signed certificate made the first time
/// either server needs it and kept in the user's Keychain. That certificate is
/// valid for a year and another takes its place once it expires, or when the
/// preferences ask for it. One the user or an issuer brought is never replaced.
public enum WebServerIdentity {
    private static let creation = NSLock()

    /// Posted once another certificate took the place of the one made here, on
    /// the thread that made it: a server that is running still presents the
    /// former one.
    public static let didRenewNotification = Notification.Name("IsiXWebServerIdentityDidRenew")

    /// Where the identities are named and made: the user's Keychain, or a test's.
    struct Store {
        var preferred: (String) -> SecIdentity? = { KeychainIdentities.preferredIdentity(forName: $0) }
        var prefer: (SecIdentity, String) -> Bool = { KeychainIdentities.setPreferredIdentity($0, forName: $1) == errSecSuccess }
        var make: () -> SecIdentity? = { makeSelfSignedIdentity() }
    }

    /// The identity and the certificate chain its peers are shown, made if
    /// there is none or the one made here has expired; nil when none could be
    /// read or made. Without `createIfMissing` it is read as it is.
    public static func identityAndChain(createIfMissing: Bool = true) -> (identity: SecIdentity, chain: [SecCertificate])? {
        guard let identity = current(createIfMissing: createIfMissing, in: Store()) else { return nil }
        return (identity, KeychainIdentities.certificateChain(for: identity) ?? [])
    }

    static func current(createIfMissing: Bool, in store: Store, now: Date = Date()) -> SecIdentity? {
        let name = KeychainIdentities.webServerName
        func serves(_ identity: SecIdentity?) -> Bool {
            guard let identity else { return false }
            return !(isMadeHere(identity) && hasExpired(identity, now: now))
        }
        let found = store.preferred(name)
        guard createIfMissing, !serves(found) else { return found }
        // The portal and XML-RPC start together: the second to come
        // waits for the first one's identity instead of making another.
        let (identity, renewed) = creation.withLock { () -> (SecIdentity?, Bool) in
            let found = store.preferred(name)
            guard !serves(found) else { return (found, false) }
            let made = store.make().map { store.prefer($0, name) } ?? false
            return (store.preferred(name), made && found != nil)
        }
        if renewed { NotificationCenter.default.post(name: didRenewNotification, object: nil) }
        return identity
    }

    /// Whether the portal, left to the preferences, presents a certificate made here.
    public static var portalPresentsOneMadeHere: Bool { portalPresentsOneMadeHere(in: Store()) }

    static func portalPresentsOneMadeHere(in store: Store) -> Bool {
        (store.preferred(KeychainIdentities.portalName) ?? store.preferred(KeychainIdentities.webServerName)).map(isMadeHere) ?? false
    }

    /// Makes another certificate for the servers that present one made here,
    /// expired or not; answers its expiration, or nil when there is no such
    /// server or it could not be made. The former one stays in the Keychain.
    public static func renew() -> Date? { renew(in: Store()) }

    static func renew(in store: Store) -> Date? {
        let (expiration, names) = creation.withLock { () -> (Date?, [String]) in
            let names = [KeychainIdentities.webServerName, KeychainIdentities.portalName].filter {
                store.preferred($0).map(isMadeHere) ?? false
            }
            guard !names.isEmpty, let made = store.make() else { return (nil, []) }
            let changed = names.filter { store.prefer(made, $0) }
            return (changed == names ? expiration(of: made) : nil, changed)
        }
        if names.contains(KeychainIdentities.webServerName) {
            NotificationCenter.default.post(name: didRenewNotification, object: nil)
        }
        return expiration
    }

    /// Whether the certificate of `identity` is one of `makeSelfSignedIdentity`:
    /// self-signed, with the whole subject given there.
    static func isMadeHere(_ identity: SecIdentity) -> Bool {
        guard let certificate = KeychainIdentities.certificate(of: identity), KeychainIdentities.isSelfIssued(certificate),
              let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1SubjectName] as CFArray, nil) as? [String: Any],
              let name = values[kSecOIDX509V1SubjectName as String] as? [String: Any],
              let fields = name[kSecPropertyKeyValue as String] as? [[String: Any]] else { return false }
        let found = fields.map { [$0[kSecPropertyKeyLabel as String] as? String, $0[kSecPropertyKeyValue as String] as? String] }
        return Set(found) == Set(subject.map { [$0.identifier, $0.value] })
    }

    private static func expiration(of identity: SecIdentity) -> Date? {
        KeychainIdentities.certificate(of: identity).flatMap { PortalCertificateManager.expiration(of: $0) }
    }

    private static func hasExpired(_ identity: SecIdentity, now: Date) -> Bool {
        expiration(of: identity).map { !($0 > now) } ?? false
    }

    /// The subject of the certificate made here: it says where the
    /// certificate comes from to whoever browses the Keychain.
    private static let subject: [(field: String, identifier: String, value: String)] = [
        ("C", kSecOIDCountryName as String, "BR"),
        ("ST", kSecOIDStateProvinceName as String, "SC"),
        ("L", kSecOIDLocalityName as String, "Florianopolis"),
        ("O", kSecOIDOrganizationName as String, "Horos Team"),
        ("OU", kSecOIDOrganizationalUnitName as String, "Open Source"),
        ("CN", kSecOIDCommonName as String, "Horos HTTP Server"),
        ("emailAddress", kSecOIDEmailAddress as String, "horos@horosproject.org"),
    ]

    static let requestConfiguration = """
        [ req ]
        distinguished_name  = req_distinguished_name
        prompt              = no
        x509_extensions     = server_extensions

        [ req_distinguished_name ]
        \(subject.map { $0.field.padding(toLength: 20, withPad: " ", startingAt: 0) + "= " + $0.value }.joined(separator: "\n"))

        [ server_extensions ]
        basicConstraints = critical,CA:FALSE
        keyUsage = critical,digitalSignature,keyEncipherment
        extendedKeyUsage = serverAuth

        """

    /// Makes a self-signed identity (`makeSelfSignedIdentity`) and makes it
    /// the identity `name` finds.
    @discardableResult
    public static func createSelfSignedIdentity(forName name: String = KeychainIdentities.webServerName,
                                                openssl: String = "/usr/bin/openssl") -> Bool {
        guard let identity = makeSelfSignedIdentity(openssl: openssl) else { return false }
        return KeychainIdentities.setPreferredIdentity(identity, forName: name) == errSecSuccess
    }

    /// Makes a self-signed RSA 2048/SHA-256 certificate valid for a year with
    /// openssl and imports it with its key into the user's Keychain (or the one
    /// `importOptions` names). The files openssl writes live in a private
    /// temporary folder, removed afterwards.
    public static func makeSelfSignedIdentity(openssl: String = "/usr/bin/openssl",
                                              importOptions: [String: Any] = [:]) -> SecIdentity? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("IsiX HTTP Server \(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            NSLog("Web server identity: %@", String(describing: error))
            return nil
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = folder.appendingPathComponent("private.pem").path
        let configuration = folder.appendingPathComponent("req.conf").path
        let certificate = folder.appendingPathComponent("certificate.crt").path
        let wrapper = folder.appendingPathComponent("certificate.p12").path
        let password = UUID().uuidString
        try? requestConfiguration.write(toFile: configuration, atomically: false, encoding: .utf8)

        let steps: [[String]] = [
            ["genrsa", "-out", key, "2048"],
            ["req", "-new", "-x509", "-sha256", "-key", key, "-config", configuration, "-out", certificate,
             "-days", "365", "-batch"],
            ["pkcs12", "-export", "-in", certificate, "-inkey", key, "-passout", "env:ISIX_IDENTITY_PASSWORD",
             "-out", wrapper, "-name", "OsiriX HTTP Server"],
        ]
        for arguments in steps {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: openssl)
            task.arguments = arguments
            var environment = ProcessInfo.processInfo.environment
            environment["ISIX_IDENTITY_PASSWORD"] = password
            task.environment = environment
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            do {
                try task.run()
                task.waitUntilExit()
            } catch {
                NSLog("Web server identity: openssl: %@", String(describing: error))
                return nil
            }
        }

        guard let data = FileManager.default.contents(atPath: wrapper) else {
            NSLog("Web server identity import failed: %@", KeychainIdentities.message(for: errSecDecode))
            return nil
        }
        var options = importOptions
        options[kSecImportExportPassphrase as String] = password
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess else {
            NSLog("Web server identity import failed: %@", KeychainIdentities.message(for: status))
            return nil
        }
        for item in (items as? [[String: Any]]) ?? [] {
            if let candidate = item[kSecImportItemIdentity as String],
               CFGetTypeID(candidate as CFTypeRef) == SecIdentityGetTypeID() {
                return (candidate as! SecIdentity)
            }
        }
        return nil
    }
}
