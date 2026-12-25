#!/usr/bin/env python3
"""The credential stores of the App Store edition reach the Keychain in the process.

Compiles the reader, the DICOMweb credentials (which WADO uses too) and the
XML-RPC credential with and without MACAPPSTORE, over a disposable keychain in
a temporary home, with synthetic secrets. The program notes each time it is
started as the child reader, before anything else.

- Store, as the local ad hoc build runs: the real data protection keychain
  refuses new items (errSecMissingEntitlement), and the items are written, read, changed
  and removed in the file-based keychain, without starting the executable. A
  locked keychain, or an item only another program may read, refuses the read
  without a dialog, and the process's Keychain
  interaction setting comes back as it was.
- Store, as the signed package runs, with the data protection keychain in
  memory: items go there, readable while the screen is locked; one that an
  earlier version left in the file-based keychain is still read, moves with its
  attributes, and is not lost when the other keychain refuses it. Each query
  names one of the two keychains.
- Direct: the same reads start the executable, once each.

The data protection keychain itself needs a signature with a provisioning
profile, and is not exercised here.
"""
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import isix_modules

root = Path(__file__).resolve().parents[1]
SOURCES = root / 'Horos/Sources'

MAIN = r'''
import AppKit
import Security

let environment = ProcessInfo.processInfo.environment
if CommandLine.arguments.contains(NonInteractiveKeychainRead.argument) {
    let mark = FileHandle(forWritingAtPath: environment["LAUNCHES"]!)!
    try mark.seekToEnd(); try mark.write(contentsOf: Data([1])); try mark.close()
}
if NonInteractiveKeychainRead.runHelperIfRequested() { exit(0) }
setvbuf(stdout, nil, _IONBF, 0)
func launches() -> Int { FileManager.default.contents(atPath: environment["LAUNCHES"]!)!.count }
nonisolated(unsafe) var failures = 0
func expect(_ ok: Bool, _ what: String, line: Int = #line) { if !ok { print("FAIL (\(line)): \(what)"); failures += 1 } }

// The disposable keychain. Nothing here names the user's.
let path = NSHomeDirectory() + "/synthetic.keychain", lockPassword = "synthetic-lock"
precondition(path.hasPrefix(environment["CFFIXED_USER_HOME"]!))
nonisolated(unsafe) var created: SecKeychain?
precondition(SecKeychainCreate(path, UInt32(lockPassword.utf8.count), lockPassword, false, nil, &created) == errSecSuccess)
nonisolated(unsafe) let file = created!
func unlock() { precondition(SecKeychainUnlock(file, UInt32(lockPassword.utf8.count), lockPassword, true) == errSecSuccess) }
func interaction() -> Bool {
    var allowed: DarwinBoolean = false
    precondition(SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess)
    return allowed.boolValue
}
func scoped(_ query: [String: Any]) -> [String: Any] { query.merging([kSecMatchSearchList as String: [file]]) { $1 } }
func adding(_ item: [String: Any]) -> [String: Any] { item.merging([kSecUseKeychain as String: file]) { $1 } }
func key(_ service: String, _ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
}
func inFile(_ service: String, _ account: String) -> Bool {
    SecItemCopyMatching(scoped(key(service, account)) as CFDictionary, nil) == errSecSuccess
}
let dicomweb = "org.horosproject.DICOMweb.credentials", rpc = "org.horosproject.horos.xmlrpc"
let secret = Data("Bearer synthetic-é".utf8)

#if MACAPPSTORE
/// SecItem over the disposable keychain, and `protected` for the queries of
/// the data protection one. The system takes a query that names neither to
/// both, where removing one copy of an item removes the other: none may.
func keychain(_ protected: ApplicationPasswordItems.Keychain) -> ApplicationPasswordItems.Keychain {
    func isProtected(_ query: [String: Any]) -> Bool {
        let chosen = query[kSecUseDataProtectionKeychain as String] as? Bool
        expect(chosen != nil, "a query does not say which keychain it is for")
        return chosen == true
    }
    let system = ApplicationPasswordItems.Keychain.system
    return ApplicationPasswordItems.Keychain(
        copyMatching: { q in isProtected(q) ? protected.copyMatching(q) : { Memory.shared.fileReads += 1; return system.copyMatching(scoped(q)) }() },
        add: { isProtected($0) ? protected.add($0) : system.add(adding($0)) },
        update: { isProtected($0) ? protected.update($0, $1) : system.update(scoped($0), $1) },
        delete: { isProtected($0) ? protected.delete($0) : system.delete(scoped($0)) })
}
final class Memory: @unchecked Sendable {
    static let shared = Memory()
    let lock = NSLock()
    var items: [String: [String: Any]] = [:]
    var refusal: OSStatus?
    var fileReads = 0
    static func name(_ q: [String: Any]) -> String { "\(q[kSecAttrService as String]!)/\(q[kSecAttrAccount as String]!)" }
    var keychain: ApplicationPasswordItems.Keychain { ApplicationPasswordItems.Keychain(
        copyMatching: { q in self.lock.withLock {
            guard var item = self.items[Self.name(q)] else { return (errSecItemNotFound, nil) }
            if q[kSecReturnData as String] == nil { item[kSecValueData as String] = nil }
            return (errSecSuccess, item)
        } },
        add: { item in self.lock.withLock {
            if let refusal = self.refusal { return refusal }
            if self.items[Self.name(item)] != nil { return errSecDuplicateItem }
            self.items[Self.name(item)] = item
            return errSecSuccess
        } },
        update: { q, changes in self.lock.withLock {
            guard let item = self.items[Self.name(q)] else { return errSecItemNotFound }
            self.items[Self.name(q)] = item.merging(changes) { $1 }
            return errSecSuccess
        } },
        delete: { q in self.lock.withLock { self.items.removeValue(forKey: Self.name(q)) == nil ? errSecItemNotFound : errSecSuccess } }) }
}

/// Writes, reads, changes and removes a credential of each kind.
func roundTrip(_ what: String) throws {
    let id = try DICOMwebCredentials.store(kind: .basic, username: "reader", secret: "pw-é", headerName: "")
    expect(try DICOMwebCredentials.header(forIdentifier: id)!.value == "Basic " + Data("reader:pw-é".utf8).base64EncodedString(), "\(what): DICOMweb read")
    expect(DICOMwebCredentials.summary(forIdentifier: id) == "Basic · reader", "\(what): DICOMweb described")
    try DICOMwebCredentials.store(kind: .apiKey, username: "", secret: "changed", headerName: "X-Api-Key", identifier: id)
    let changed = try DICOMwebCredentials.header(forIdentifier: id)!
    expect(changed.name == "X-Api-Key" && changed.value == "changed", "\(what): DICOMweb changed")
    try DICOMwebCredentials.remove(identifier: id)
    expect(DICOMwebCredentials.summary(forIdentifier: id) == "Unavailable", "\(what): DICOMweb removed")
    try DICOMwebCredentials.remove(identifier: id) // nothing left is no error
    expect(!XMLRPCServerCredential.isConfigured, "\(what): no XML-RPC credential yet")
    try XMLRPCServerCredential.save(username: "ris", password: "one")
    try XMLRPCServerCredential.save(username: "ris", password: "two")
    expect(XMLRPCServerCredential.header == XMLRPCServerAccess.basicHeader(username: "ris", password: "two"), "\(what): XML-RPC read")
    try XMLRPCServerCredential.remove()
    expect(!XMLRPCServerCredential.isConfigured, "\(what): XML-RPC removed")
}

let before = interaction()
// 1. The local build: the real data protection keychain, without an entitlement for it.
let probe = key(dicomweb, UUID().uuidString).merging([kSecUseDataProtectionKeychain as String: true]) { $1 }
let refused = SecItemAdd(probe.merging([kSecValueData as String: secret]) { $1 } as CFDictionary, nil)
if refused == errSecSuccess { SecItemDelete(probe as CFDictionary) }
guard refused == errSecMissingEntitlement else { print("FAIL: this program has a data protection keychain (\(refused))"); exit(1) }
ApplicationPasswordItems.keychain = keychain(.system)
try roundTrip("ad hoc")
let local = try DICOMwebCredentials.store(kind: .bearer, username: "", secret: "first", headerName: "")
expect(inFile(dicomweb, local), "ad hoc: the item is in the file-based keychain")
SecKeychainLock(file)
for chosen in [nil, path] {
    let blocked = NonInteractiveKeychainRead.read(service: dicomweb, account: local, data: true, keychainPath: chosen)
    expect(blocked.0 == errSecInteractionNotAllowed && blocked.1 == nil, "ad hoc: a locked keychain refuses (\(blocked.0))")
}
expect(interaction() == before, "ad hoc: the interaction setting comes back")
unlock()
expect(NonInteractiveKeychainRead.read(service: dicomweb, account: local, data: true, keychainPath: path).0 == errSecSuccess, "the chosen file is read in the process")
expect(NonInteractiveKeychainRead.read(service: "another", account: local, data: true).0 == errSecParam, "a foreign service is refused")
// An item only another program may read: refused, with no dialog to ask for it.
let foreign = UUID().uuidString
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/security")
tool.arguments = ["add-generic-password", "-s", dicomweb, "-a", foreign, "-w", "synthetic", "-T", "/usr/bin/security", path]
try tool.run(); tool.waitUntilExit()
expect(tool.terminationStatus == 0 && inFile(dicomweb, foreign), "another program's item")
let denied = NonInteractiveKeychainRead.read(service: dicomweb, account: foreign, data: true)
expect([errSecInteractionNotAllowed, errSecAuthFailed].contains(denied.0) && denied.1 == nil, "ad hoc: another program's item is refused (\(denied.0))")
expect(interaction() == before, "ad hoc: the interaction setting comes back")
// An item this build may not read, as one another build wrote, still takes a new value.
var unreadable = keychain(.system)
unreadable.copyMatching = { q in q[kSecUseDataProtectionKeychain as String] as? Bool != true ? (errSecInteractionNotAllowed, nil) : (errSecItemNotFound, nil) }
ApplicationPasswordItems.keychain = unreadable
try DICOMwebCredentials.store(kind: .bearer, username: "", secret: "kept", headerName: "", identifier: local)
ApplicationPasswordItems.keychain = keychain(.system)
expect(try DICOMwebCredentials.header(forIdentifier: local)!.value == "Bearer kept", "ad hoc: an unreadable item is replaced")

// 2. The signed package: the item the local build wrote is an earlier version's.
let memory = Memory.shared
ApplicationPasswordItems.keychain = keychain(memory.keychain)
memory.refusal = errSecNotAvailable
expect(try DICOMwebCredentials.header(forIdentifier: local)!.value == "Bearer kept", "a refused move still reads the item")
expect(inFile(dicomweb, local) && memory.items.isEmpty, "and leaves it where it was")
memory.refusal = nil
let queue = DispatchQueue(label: "readers", attributes: .concurrent), group = DispatchGroup()
for _ in 0..<8 {
    queue.async(group: group) {
        let read = NonInteractiveKeychainRead.read(service: dicomweb, account: local, data: true)
        memory.lock.withLock { expect(read.1?[kSecValueData as String] as? Data == Data("Bearer kept".utf8), "a reader during the move gets the value") }
    }
}
group.wait()
expect(!inFile(dicomweb, local) && memory.items.count == 1, "the item moved")
memory.fileReads = 0
expect(DICOMwebCredentials.summary(forIdentifier: local) == "Bearer", "with what describes it")
expect(memory.fileReads == 0, "and the file-based keychain is not read again")
let access = memory.items.values.first?[kSecAttrAccessible as String] as? String
expect(access == kSecAttrAccessibleAfterFirstUnlock as String, "readable while the screen is locked")

// An item of the first versions, without the attribute, first changed and not read.
let pilot = UUID().uuidString
expect(SecItemAdd(adding(key(dicomweb, pilot).merging([kSecValueData as String: secret]) { $1 }) as CFDictionary, nil) == errSecSuccess, "pilot item")
expect(try DICOMwebCredentials.migrateLegacy(identifier: pilot), "a pilot item migrates")
expect(try DICOMwebCredentials.header(forIdentifier: pilot)!.value == String(data: secret, encoding: .utf8) && !inFile(dicomweb, pilot), "with its value")

// An item that cannot be read gives way to a new value, and goes with it.
expect(SecItemAdd(adding(key(rpc, "server").merging([kSecValueData as String: secret]) { $1 }) as CFDictionary, nil) == errSecSuccess, "XML-RPC item")
SecKeychainLock(file)
expect(XMLRPCServerCredential.header == nil && interaction() == before, "a locked item counts as absent")
try XMLRPCServerCredential.save(username: "ris", password: "new")
expect(XMLRPCServerCredential.header == XMLRPCServerAccess.basicHeader(username: "ris", password: "new"), "a new password replaces it")
unlock()
try XMLRPCServerCredential.remove()
expect(!inFile(rpc, "server") && XMLRPCServerCredential.header == nil, "a removed credential does not come back")

let stored = memory.items.count
try roundTrip("signed")
expect(memory.items.count == stored, "the round trip leaves nothing")
expect(interaction() == before, "the interaction setting comes back")
expect(launches() == 0, "the executable was started \(launches()) time(s)")
#else
// The direct edition: SecItem on the same dictionaries, and the reader's child.
let account = UUID().uuidString, before = interaction()
expect(ApplicationPasswordItems.add(adding(key(dicomweb, account).merging([kSecValueData as String: Data("old".utf8)]) { $1 })) == errSecSuccess, "add")
expect(ApplicationPasswordItems.update(scoped(key(dicomweb, account)), [kSecValueData as String: secret]) == errSecSuccess, "update")
let read = NonInteractiveKeychainRead.read(service: dicomweb, account: account, data: true, keychainPath: path)
expect(read.0 == errSecSuccess && read.1?[kSecValueData as String] as? Data == secret, "read \(read.0)")
SecKeychainLock(file)
let blocked = NonInteractiveKeychainRead.read(service: dicomweb, account: account, data: true, keychainPath: path)
expect([errSecInteractionNotAllowed, errSecAuthFailed].contains(blocked.0) && blocked.1 == nil, "a locked keychain refuses (\(blocked.0))")
expect(interaction() == before, "the parent's interaction setting is untouched")
unlock()
expect(ApplicationPasswordItems.delete(scoped(key(dicomweb, account))) == errSecSuccess && !inFile(dicomweb, account), "delete")
expect(launches() == 2, "each read starts the executable once (\(launches()))")
#endif
SecKeychainDelete(file)
exit(failures == 0 ? 0 : 1)
'''

failed = []

# The four stores use the reader's entry, and no keychain call of their own on their items.
for name in ('DICOMwebCredentials', 'DICOMwebOIDC', 'WebPortalMailPassword', 'XMLRPCServerAccess'):
    text = re.sub(r'//.*', '', (SOURCES / f'{name}.swift').read_text())
    if 'NonInteractiveKeychainRead.read(' not in text or re.search(r'SecItem(Add|Update|Delete)\(', text):
        failed.append(f'{name}.swift reaches the Keychain by itself')

with tempfile.TemporaryDirectory(prefix='isix-store-keychain-') as tmp:
    tmp = Path(tmp).resolve()
    (tmp / 'main.swift').write_text(MAIN)
    for channel, flags in (('store', ['-D', 'MACAPPSTORE']), ('direct', [])):
        program = tmp / channel
        subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', *flags, *isix_modules.module_flags('IsiXDICOMNetwork', tmp / 'modules'),
                        *[str(SOURCES / f'{name}.swift') for name in (
                            'NonInteractiveKeychainRead', 'DICOMwebCredentials', 'XMLRPCServerAccess', 'XMLRPCRemoteAccessPanel')],
                        str(tmp / 'main.swift'), '-o', str(program)], check=True)
        home = tmp / f'home-{channel}'
        (home / 'Library/Keychains').mkdir(parents=True)
        (home / 'Library/Preferences').mkdir()
        marks = tmp / f'launches-{channel}'
        marks.write_bytes(b'')
        try:
            result = subprocess.run([str(program)], capture_output=True, text=True, timeout=30,
                                    env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), LAUNCHES=str(marks)))
        except subprocess.TimeoutExpired:
            failed.append(f'{channel}: a read waited for an answer, as a Keychain dialog does')
            continue
        if result.returncode != 0:
            failed.append(f'{channel}: exit {result.returncode}\n{(result.stdout + result.stderr).strip()[-3000:]}')

if failed:
    print('FAIL:', '\nFAIL: '.join(failed))
    sys.exit(1)
print('PASS: store credentials written, read, moved and removed in the process, with no child and no dialog; direct reads in the child')
