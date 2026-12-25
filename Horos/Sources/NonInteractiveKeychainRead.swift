//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Security
import LocalAuthentication
import Darwin
#if MACAPPSTORE
import Synchronization
#endif

/// The one entry of every credential read that must not put up a Keychain
/// dialog.
///
/// The direct edition re-executes itself, which preserves the signed
/// application's legacy ACL identity. This child runs before
/// NSApplicationMain; neither credentials nor the parent process's Keychain
/// interaction setting are modified.
///
/// The App Store edition reads in the process. Its executable carries the App
/// Sandbox entitlement without `inherit`, which only helper tools may have: as
/// a child of the sandboxed application it is born in the parent's sandbox,
/// and the system kills it before `main` when it asks for its own.
enum NonInteractiveKeychainRead {
    static let argument = "--horos-noninteractive-keychain-read"

    static func read(service: String, account: String, data: Bool, keychainPath: String? = nil) -> (OSStatus, [String: Any]?) {
        #if MACAPPSTORE
        guard allowed(service, account) else { return (errSecParam, nil) }
        if let keychainPath {
            return ApplicationPasswordItems.withoutInteraction {
                fileItem(service: service, account: account, data: data, keychainPath: keychainPath)
            }
        }
        return ApplicationPasswordItems.read(service: service, account: account, data: data)
        #else
        guard let executable = Bundle.main.executableURL else { return (errSecNotAvailable, nil) }
        let child = Process()
        child.executableURL = executable
        child.arguments = [argument]
        let input = Pipe(), output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        do {
            var values: [String: Any] = ["service": service, "account": account, "data": data]
            if let keychainPath { values["keychainPath"] = keychainPath }
            let request = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
            try child.run()
            let timer = DispatchSource.makeTimerSource(queue: .global())
            timer.schedule(deadline: .now() + 3)
            timer.setEventHandler { if child.isRunning { child.terminate() } }
            timer.resume()
            defer { timer.cancel() }
            try input.fileHandleForWriting.write(contentsOf: request)
            try input.fileHandleForWriting.close()
            let response = output.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            guard child.terminationStatus == 0, response.count <= 1_048_576,
                  let reply = try PropertyListSerialization.propertyList(from: response, format: nil) as? [String: Any],
                  let status = reply["status"] as? Int32 else { return (errSecInteractionNotAllowed, nil) }
            return (status, reply["item"] as? [String: Any])
        } catch {
            if child.isRunning { child.terminate(); child.waitUntilExit() }
            return (errSecNotAvailable, nil)
        }
        #endif
    }

    static func runHelperIfRequested() -> Bool {
        #if MACAPPSTORE
        return false
        #else
        guard CommandLine.arguments.count == 2, CommandLine.arguments[1] == argument else { return false }
        // Do not turn the application's ACL identity into a credential reader
        // callable by unrelated programs through this command-line mode.
        guard parentHasSameIdentity() else { writeReply(errSecAuthFailed, nil); return true }
        var status = errSecParam
        var item: [String: Any]?
        let bytes = FileHandle.standardInput.readDataToEndOfFile()
        if bytes.count <= 16_384,
           let request = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
           let service = request["service"] as? String, let account = request["account"] as? String,
           let wantData = request["data"] as? Bool, allowed(service, account) {
            // File-based SecItem ignores LAContext.interactionNotAllowed. This
            // public legacy compatibility entry point is confined to the child.
            // Lookup fails closed if it disappears; no modern equivalent or
            // absence of legacy API use is claimed.
            typealias DisableInteraction = @convention(c) (UInt8) -> OSStatus
            if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainSetUserInteractionAllowed") {
                status = unsafeBitCast(symbol, to: DisableInteraction.self)(0)
                if status == errSecSuccess {
                    (status, item) = fileItem(service: service, account: account, data: wantData,
                                              keychainPath: request["keychainPath"] as? String)
                }
            } else { status = errSecNotAvailable }
        }
        writeReply(status, item)
        return true
        #endif
    }

    /// The query of one item: its attributes, and its value when asked.
    fileprivate static func query(service: String, account: String, data: Bool) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne, kSecReturnAttributes as String: true,
            kSecUseAuthenticationContext as String: context]
        if data { query[kSecReturnData as String] = true }
        return query
    }

    /// What a reader gets of an item's attributes.
    fileprivate static func item(_ attributes: [String: Any]) -> [String: Any] {
        var values: [String: Any] = [:]
        for key in [kSecValueData, kSecAttrGeneric] {
            if let value = attributes[key as String] as? Data { values[key as String] = value }
        }
        return values
    }

    /// Reads the file-based keychains. The caller has turned their dialogs off.
    private static func fileItem(service: String, account: String, data: Bool, keychainPath: String?) -> (OSStatus, [String: Any]?) {
        var query = Self.query(service: service, account: account, data: data)
        // Explicit file selection also supports disposable-keychain
        // tests without changing the default/search list in either process.
        if let keychainPath {
            typealias OpenKeychain = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<SecKeychain?>) -> OSStatus
            guard keychainPath.hasPrefix("/"),
                  let openSymbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainOpen") else { return (errSecParam, nil) }
            var keychain: SecKeychain?
            let status = keychainPath.withCString { unsafeBitCast(openSymbol, to: OpenKeychain.self)($0, &keychain) }
            guard status == errSecSuccess, let keychain else { return (status, nil) }
            query[kSecMatchSearchList as String] = [keychain]
        }
        #if MACAPPSTORE
        query = ApplicationPasswordItems.fileBased(query)
        if ApplicationPasswordItems.isInLockedKeychain(query) { return (errSecInteractionNotAllowed, nil) }
        #endif
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let attributes = result as? [String: Any] else { return (status, nil) }
        return (status, item(attributes))
    }

    private static func allowed(_ service: String, _ account: String) -> Bool {
        (["org.horosproject.DICOMweb.credentials", "org.horosproject.DICOMweb.oidc-tokens",
          "org.horosproject.horos.webportal.mailserver"].contains(service)
            && !account.isEmpty && account.utf8.count <= 1024)
            || (service == "org.horosproject.horos.xmlrpc" && account == "server")
    }

    #if !MACAPPSTORE
    private static func writeReply(_ status: OSStatus, _ item: [String: Any]?) {
        var reply: [String: Any] = ["status": status]
        if let item { reply["item"] = item }
        if let response = try? PropertyListSerialization.data(fromPropertyList: reply, format: .binary, options: 0) {
            try? FileHandle.standardOutput.write(contentsOf: response)
        }
    }

    private static func parentHasSameIdentity() -> Bool {
        var ownCode: SecCode?, parentCode: SecCode?, requirement: SecRequirement?
        var staticCode: SecStaticCode?
        guard SecCodeCopySelf([], &ownCode) == errSecSuccess, let ownCode,
              SecCodeCopyStaticCode(ownCode, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess,
              let requirement,
              SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid as String: getppid()] as CFDictionary,
                                            [], &parentCode) == errSecSuccess,
              let parentCode else { return false }
        return SecCodeCheckValidity(parentCode, [], requirement) == errSecSuccess
    }
    #endif
}

/// How the credential stores write the application's own generic passwords:
/// SecItem's functions, over the keychain `NonInteractiveKeychainRead` reads.
///
/// The direct edition keeps them in the file-based keychain, as always.
///
/// The App Store edition keeps them in the data protection keychain, whose
/// items belong to the signed application instead of asking the user for
/// access. An item its earlier versions left in the file-based keychain moves
/// the first time it is read or changed; one that cannot be read without a
/// dialog, or that the other keychain refuses, stays where it is. A build
/// without a Team ID cannot add to the data protection keychain
/// (errSecMissingEntitlement; reading there only finds nothing), and uses the
/// file-based one in the process.
enum ApplicationPasswordItems {
    /// For an item `update` did not find.
    static func add(_ attributes: [String: Any]) -> OSStatus {
        #if MACAPPSTORE
        let keychain = keychain, attributes = fileBased(attributes)
        let status = keychain.add(protected(attributes, adding: true))
        guard status == errSecMissingEntitlement else { return status }
        let added = keychain.add(attributes)
        guard added == errSecDuplicateItem else { return added }
        // The one `update` could not read: replaced in place, with nowhere else to go.
        let names = [kSecClass, kSecAttrService, kSecAttrAccount].map { $0 as String }
        let others = [kSecAttrSynchronizable, kSecUseDataProtectionKeychain].map { $0 as String }
        return keychain.update(fileBased(attributes.filter { names.contains($0.key) }),
                               attributes.filter { !names.contains($0.key) && !others.contains($0.key) })
        #else
        return SecItemAdd(attributes as CFDictionary, nil)
        #endif
    }

    /// `query` names the item by its service and account.
    static func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        #if MACAPPSTORE
        let keychain = keychain, query = fileBased(query)
        let status = keychain.update(protected(query), changes)
        if status == errSecMissingEntitlement { return keychain.update(query, changes) }
        guard status == errSecItemNotFound else { return status }
        let moved = moveFileItem(query)
        if moved == errSecMissingEntitlement { return keychain.update(query, changes) }
        if moved == errSecSuccess || moved == errSecItemNotFound { return keychain.update(protected(query), changes) }
        // A new value needs nothing of the item that cannot be read: the
        // caller adds it, and it is the one read from then on.
        return changes[kSecValueData as String] != nil ? errSecItemNotFound : moved
        #else
        return SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        #endif
    }

    static func delete(_ query: [String: Any]) -> OSStatus {
        #if MACAPPSTORE
        let keychain = keychain, query = fileBased(query)
        let status = keychain.delete(protected(query))
        guard [errSecSuccess, errSecItemNotFound, errSecMissingEntitlement].contains(status) else { return status }
        // Also the one not moved yet, or it would come back at the next read.
        let file = keychain.delete(query)
        return file == errSecItemNotFound && status == errSecSuccess ? status : file
        #else
        return SecItemDelete(query as CFDictionary)
        #endif
    }
}

#if MACAPPSTORE
extension ApplicationPasswordItems {
    /// The Keychain calls. Each query says which keychain it is for, in
    /// `kSecUseDataProtectionKeychain`: one that does not say is for both.
    struct Keychain: Sendable {
        var copyMatching: @Sendable (_ query: [String: Any]) -> (OSStatus, [String: Any]?)
        var add: @Sendable (_ attributes: [String: Any]) -> OSStatus
        var update: @Sendable (_ query: [String: Any], _ changes: [String: Any]) -> OSStatus
        var delete: @Sendable (_ query: [String: Any]) -> OSStatus

        static let system = Keychain(
            copyMatching: { query in
                if query[kSecUseDataProtectionKeychain as String] as? Bool != true, isInLockedKeychain(query) {
                    return (errSecInteractionNotAllowed, nil)
                }
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                return (status, result as? [String: Any])
            },
            add: { SecItemAdd($0 as CFDictionary, nil) },
            update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) },
            delete: { SecItemDelete($0 as CFDictionary) })
    }

    /// The application only reads it; a test replaces it with one that does
    /// not touch the user's keychain.
    private static let installedKeychain = Mutex(Keychain.system)
    static var keychain: Keychain {
        get { installedKeychain.withLock { $0 } }
        set { installedKeychain.withLock { $0 = newValue } }
    }

    fileprivate static func read(service: String, account: String, data: Bool) -> (OSStatus, [String: Any]?) {
        let query = fileBased(NonInteractiveKeychainRead.query(service: service, account: account, data: data))
        func copy(_ query: [String: Any]) -> (OSStatus, [String: Any]?) {
            let (status, attributes) = keychain.copyMatching(query)
            guard status == errSecSuccess, let attributes else { return (status, nil) }
            return (status, NonInteractiveKeychainRead.item(attributes))
        }
        let found = copy(protected(query))
        if found.0 != errSecMissingEntitlement {
            guard found.0 == errSecItemNotFound else { return found }
            let moved = moveFileItem([kSecClass as String: kSecClassGenericPassword,
                                      kSecAttrService as String: service, kSecAttrAccount as String: account])
            // Not found: there is none, or another thread has just moved it.
            if moved == errSecSuccess || moved == errSecItemNotFound { return copy(protected(query)) }
        }
        return withoutInteraction { copy(query) }
    }

    /// `query` for the data protection keychain. An item added there is
    /// readable while the screen is locked, as in the file-based keychain:
    /// retrieves, emails and the listener go on with nobody at the computer.
    private static func protected(_ query: [String: Any], adding: Bool = false) -> [String: Any] {
        var query = query
        query[kSecUseDataProtectionKeychain as String] = true
        if adding { query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock }
        return query
    }

    /// `query` for the file-based keychains alone. Without the key, the system
    /// looks in the data protection keychain too: removing the copy left
    /// behind by a move would also remove the one just made.
    fileprivate static func fileBased(_ query: [String: Any]) -> [String: Any] {
        query.merging([kSecUseDataProtectionKeychain as String: false]) { $1 }
    }

    /// Moves the item `query` names from the file-based keychain to the data
    /// protection one, whose item is the current one when it has it already.
    /// The first copy is removed only once the second exists.
    private static func moveFileItem(_ query: [String: Any]) -> OSStatus {
        guard let service = query[kSecAttrService as String] as? String,
              let account = query[kSecAttrAccount as String] as? String else { return errSecParam }
        return withoutInteraction {
            let (status, found) = keychain.copyMatching(fileBased(NonInteractiveKeychainRead.query(service: service, account: account, data: true)))
            guard status == errSecSuccess else { return (status, nil) }
            guard let found, let value = found[kSecValueData as String] as? Data else { return (errSecDecode, nil) }
            var item = protected(query, adding: true)
            item[kSecValueData as String] = value
            item[kSecAttrSynchronizable as String] = false
            for key in [kSecAttrGeneric, kSecAttrLabel] {
                if let attribute = found[key as String] { item[key as String] = attribute }
            }
            let added = keychain.add(item)
            guard added == errSecSuccess || added == errSecDuplicateItem else { return (added, nil) }
            _ = keychain.delete(fileBased(query))
            return (errSecSuccess, nil)
        }.0
    }

    /// Whether the item is in a file-based keychain that is locked. The unlock
    /// dialog follows the setting the process had when it opened the keychain,
    /// so `withoutInteraction` does not hold it back: a value there is not
    /// even asked for. Finding the item needs no unlocking.
    fileprivate static func isInLockedKeychain(_ query: [String: Any]) -> Bool {
        typealias KeychainOf = @convention(c) (CFTypeRef, UnsafeMutablePointer<SecKeychain?>) -> OSStatus
        typealias State = @convention(c) (SecKeychain, UnsafeMutablePointer<UInt32>) -> OSStatus
        guard query[kSecReturnData as String] != nil else { return false }
        var reference = query
        reference[kSecReturnData as String] = nil
        reference[kSecReturnAttributes as String] = nil
        reference[kSecReturnRef as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(reference as CFDictionary, &item)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess, let item,
              let keychainOf = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainItemCopyKeychain"),
              let stateOf = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainGetStatus") else { return true }
        var keychain: SecKeychain?, state: UInt32 = 0
        guard unsafeBitCast(keychainOf, to: KeychainOf.self)(item, &keychain) == errSecSuccess, let keychain,
              unsafeBitCast(stateOf, to: State.self)(keychain, &state) == errSecSuccess else { return true }
        return state & kSecUnlockStateStatus == 0
    }

    private static let fileKeychainAccess = NSLock()

    /// Runs `work`, which reads the file-based keychain, with the dialogs that
    /// ask for access to an item off: what would need one fails instead. The
    /// setting is the process's, so it is off only for as long as `work` runs,
    /// one at a time, and comes back as it was. Without a way to turn it off,
    /// nothing is read.
    fileprivate static func withoutInteraction(_ work: () -> (OSStatus, [String: Any]?)) -> (OSStatus, [String: Any]?) {
        typealias Allowed = @convention(c) (UnsafeMutablePointer<UInt8>) -> OSStatus
        typealias Allow = @convention(c) (UInt8) -> OSStatus
        guard let get = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainGetUserInteractionAllowed"),
              let set = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainSetUserInteractionAllowed")
        else { return (errSecNotAvailable, nil) }
        let allow = unsafeBitCast(set, to: Allow.self)
        return fileKeychainAccess.withLock {
            var before: UInt8 = 0
            var status = unsafeBitCast(get, to: Allowed.self)(&before)
            if status == errSecSuccess { status = allow(0) }
            guard status == errSecSuccess else { return (status, nil) }
            defer { _ = allow(before) }
            return work()
        }
    }
}
#endif

@_cdecl("HorosRunNonInteractiveKeychainHelper")
func HorosRunNonInteractiveKeychainHelper() -> Int32 {
    NonInteractiveKeychainRead.runHelperIfRequested() ? 1 : 0
}
