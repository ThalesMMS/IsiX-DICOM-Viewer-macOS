#!/usr/bin/env python3
"""The TLS identities of the Keychain, on a disposable Keychain.

The web portal, XML-RPC and DICOM TLS take their identity from the Keychain
through the IsiXKeychain module (Swift over Security.framework). This compiles
the module as it is and runs it on a Keychain made here and deleted afterwards,
never added to the user's search list, holding a synthetic leaf signed by a
synthetic CA:

- the identity's certificate, its common name, whether it is self-signed, and
  the chain a TLS peer is shown, which starts with it;
- DICOM TLS's exports: the certificate as PEM (the same certificate), the
  private key as PEM encrypted with the password (openssl opens it with that
  password only, and it is the key of the certificate), no PKCS#12 file left
  behind, and a file already there left as it is;
- the certificates the system trusts, one PEM file each, into a folder made for
  them, and a folder already there left as it is;
- the web server's self-signed identity: RSA 2048, SHA-256, a year, server
  authentication, the subject that says where it comes from, imported with its
  key into the Keychain given;
- the renewal of that identity, its preference names kept in the test: one in
  use is left alone until it expires, then replaced once, a preference reading
  apart; asked for, it is replaced at once, for the portal's own choice too;
  an identity of somebody else is never replaced, expired or not;
- which certificates may serve TLS: any use, or digital signature.

No identity preference is written: setting one stores it in the login Keychain.
Exit 2 (skipped) without openssl.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
from isix_modules import module_flags  # noqa: E402

OPENSSL = shutil.which('openssl')
if not OPENSSL:
    print('skipped: openssl is needed', file=sys.stderr)
    raise SystemExit(2)

DRIVER = r'''
import Foundation
@testable import IsiXKeychain
import Security

let arguments = CommandLine.arguments
let keychainPath = arguments[1], p12 = arguments[2], folder = arguments[3]
typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<SecKeychain?>) -> OSStatus
let open = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainOpen"), to: Open.self)
var keychain: SecKeychain?
precondition(open(keychainPath, &keychain) == errSecSuccess && keychain != nil, "open")
var items: CFArray?
let status = SecPKCS12Import(FileManager.default.contents(atPath: p12)! as CFData,
                             [kSecImportExportPassphrase as String: "synthetic",
                              kSecImportExportKeychain as String: keychain!] as CFDictionary, &items)
precondition(status == errSecSuccess, "import \(status)")
let identity = (items as! [[String: Any]])[0][kSecImportItemIdentity as String] as! SecIdentity

let certificate = KeychainIdentities.certificate(of: identity)!
print("name", KeychainIdentities.commonName(of: certificate) ?? "nil")
print("selfIssued", KeychainIdentities.isSelfIssued(certificate))
let chain = KeychainIdentities.certificateChain(for: identity) ?? []
print("chainStartsWithLeaf", !chain.isEmpty && CFEqual(chain[0], certificate))
print("serverUse", KeychainIdentities.allowsServerUse(certificate))

KeychainExport.exportCertificate(of: identity, toPath: folder + "/cert.pem")
KeychainExport.exportPrivateKey(of: identity, toPath: folder + "/key.pem", password: "pass-1467")
try! "kept".write(toFile: folder + "/existing.pem", atomically: true, encoding: .utf8)
KeychainExport.exportCertificate(of: identity, toPath: folder + "/existing.pem")
KeychainExport.exportPrivateKey(of: identity, toPath: folder + "/existing.pem", password: "x")
KeychainExport.exportTrustedCertificates(toDirectory: folder + "/trusted")
try! FileManager.default.createDirectory(atPath: folder + "/trusted-existing", withIntermediateDirectories: false)
KeychainExport.exportTrustedCertificates(toDirectory: folder + "/trusted-existing")

let made = WebServerIdentity.makeSelfSignedIdentity(importOptions: [kSecImportExportKeychain as String: keychain!])!
KeychainExport.exportCertificate(of: made, toPath: folder + "/made.pem")
print("madeName", KeychainIdentities.certificate(of: made).flatMap { KeychainIdentities.commonName(of: $0) } ?? "nil")
print("madeSelfIssued", KeychainIdentities.isSelfIssued(KeychainIdentities.certificate(of: made)!))
var key: SecKey?
SecIdentityCopyPrivateKey(made, &key)
let attributes = SecKeyCopyAttributes(key!) as! [String: Any]
print("madeKey", attributes[kSecAttrKeyType as String] as! String == kSecAttrKeyTypeRSA as String,
      attributes[kSecAttrKeySizeInBits as String] as! Int)
// The key signs in the Keychain it was imported into.
var error: Unmanaged<CFError>?
let signature = SecKeyCreateSignature(key!, .rsaSignatureMessagePKCS1v15SHA256, Data("synthetic".utf8) as CFData, &error)
print("madeKeySigns", signature != nil)

// A local issuer publishes new pairs under one label, retaining the old
// identity. No preference is set in the user's Keychain.
let ca = SecCertificateCreateWithData(nil, try! Data(contentsOf: URL(fileURLWithPath: arguments[4])) as CFData)!
@MainActor func publish(_ file: String) -> SecIdentity {
    var result: CFArray?
    let data = try! Data(contentsOf: URL(fileURLWithPath: file))
    precondition(SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: "synthetic",
        kSecImportExportKeychain as String: keychain!] as CFDictionary, &result) == errSecSuccess)
    return (result as! [[String: Any]])[0][kSecImportItemIdentity as String] as! SecIdentity
}
let first = publish(arguments[5])
let firstLeaf = KeychainIdentities.certificate(of: first)!
let start = Date().addingTimeInterval(5)
var clock = start, requests = 0, presentations = 0
var served: SecCertificate?
var failActivation = false
@MainActor func manager(_ trusted: Bool = true) -> PortalCertificateManager {
    PortalCertificateManager(keychain: keychain!, anchors: trusted ? [ca] : [], now: { clock },
                             requestRenewal: { requests += 1 })
}
enum Simulated: Error { case failed }
@MainActor func refresh(_ control: PortalCertificateManager, _ host: String = "portal.test", _ label: String = "portal.test") -> Bool {
    control.refresh(label: label, host: host, manual: { label.isEmpty ? identity : nil }) { selected, chain in
        if failActivation { throw Simulated.failed }
        precondition(CFEqual(KeychainIdentities.certificate(of: selected)!, chain[0]))
        served = chain[0]
        presentations += 1
    }
}
let control = manager()
precondition(refresh(control), "initial managed certificate")
precondition(CFEqual(served!, firstLeaf))
precondition(PortalCertificateManager.status.expiration! > start)
precondition(refresh(control) && presentations == 1, "early retry")
let second = publish(arguments[6])
let secondLeaf = KeychainIdentities.certificate(of: second)!
clock.addTimeInterval(61)
failActivation = true
precondition(refresh(control) && CFEqual(served!, firstLeaf))
precondition(PortalCertificateManager.status.problem == .activation)
failActivation = false
clock.addTimeInterval(301)
precondition(refresh(control) && CFEqual(served!, secondLeaf))
precondition(refresh(manager()) && CFEqual(served!, secondLeaf), "restart after publication")
precondition(!refresh(manager(false)), "untrusted chain")
precondition(!refresh(manager(), "wrong.test"), "wrong DNS name")
clock = start.addingTimeInterval(-86400)
precondition(refresh(control) && CFEqual(served!, secondLeaf))
precondition(PortalCertificateManager.status.problem == .clock)
precondition(!refresh(manager()), "not yet valid")
clock = start
let unavailable = manager()
let before = requests
for _ in 0..<8 {
    precondition(!refresh(unavailable, "portal.test", "No such feed"))
    clock.addTimeInterval(3601)
}
precondition(requests - before == 4, "unbounded requests")
precondition(refresh(control, "portal.test", "") && CFEqual(served!, certificate), "manual")
print("renewal", true)

// The identity made by the application, a year later. The names are kept here:
// a preference would go to the login Keychain.
var named: [String: SecIdentity] = [:]
var makes = 0, renewals = 0
let store = WebServerIdentity.Store(preferred: { named[$0] }, prefer: { named[$1] = $0; return true }, make: {
    makes += 1
    return WebServerIdentity.makeSelfSignedIdentity(importOptions: [kSecImportExportKeychain as String: keychain!])
})
let observer = NotificationCenter.default.addObserver(forName: WebServerIdentity.didRenewNotification, object: nil, queue: nil) { _ in
    MainActor.assumeIsolated { renewals += 1 }
}
let server = KeychainIdentities.webServerName, portal = KeychainIdentities.portalName
let year = Date().addingTimeInterval(366 * 86400)
@MainActor func leaf(_ identity: SecIdentity?) -> SecCertificate { KeychainIdentities.certificate(of: identity!)! }
@MainActor func asked(_ now: Date = Date(), creating: Bool = true) -> SecCertificate {
    leaf(WebServerIdentity.current(createIfMissing: creating, in: store, now: now))
}
precondition(WebServerIdentity.current(createIfMissing: false, in: store) == nil && makes == 0, "made when only read")
let own = asked()
precondition(makes == 1 && renewals == 0 && WebServerIdentity.isMadeHere(named[server]!), "the first one")
precondition(CFEqual(asked(), own) && makes == 1, "a valid one was replaced")
precondition(CFEqual(asked(year, creating: false), own) && makes == 1, "an expired one was replaced when only read")
let after = asked(year)
precondition(!CFEqual(after, own) && CFEqual(leaf(named[server]), after) && makes == 2 && renewals == 1, "an expired one was kept")
precondition(CFEqual(asked(), after) && makes == 2, "replaced twice")

// Asked for in the preferences: valid as it is, another takes its place.
precondition(WebServerIdentity.portalPresentsOneMadeHere(in: store))
let expiration = WebServerIdentity.renew(in: store)!
precondition(expiration > Date().addingTimeInterval(364 * 86400) && makes == 3 && renewals == 2, "not renewed when asked")
precondition(!CFEqual(leaf(named[server]), after))

// Somebody else's, expired: served as it is, by both names. The portal's own
// choice of the application's is renewed without touching XML-RPC's.
named = [server: identity]
precondition(CFEqual(asked(year), certificate) && !WebServerIdentity.isMadeHere(identity), "an identity of the user was replaced")
precondition(!WebServerIdentity.portalPresentsOneMadeHere(in: store) && WebServerIdentity.renew(in: store) == nil && makes == 3)
named[portal] = made
precondition(WebServerIdentity.portalPresentsOneMadeHere(in: store) && WebServerIdentity.renew(in: store) != nil)
precondition(CFEqual(leaf(named[server]), certificate) && !CFEqual(leaf(named[portal]), leaf(made)) && makes == 4 && renewals == 2)
named = [server: made, portal: identity]
precondition(!WebServerIdentity.portalPresentsOneMadeHere(in: store), "the portal's certificate is the user's")
NotificationCenter.default.removeObserver(observer)
print("ownRenewal", true)
'''

failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def main():
    work = Path(tempfile.mkdtemp(prefix='isix-keychain-'))
    keychain = work / f'identities-{uuid.uuid4()}.keychain-db'
    try:
        def ssl(*args, **kwargs):
            return subprocess.run([OPENSSL, *args], capture_output=True, text=True, cwd=work, timeout=60, **kwargs)
        ssl('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'ca.key', '-out', 'ca.pem', '-days', '2',
            '-subj', '/CN=IsiX Keychain Test CA', '-sha256', check=True)
        ssl('req', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'leaf.key', '-out', 'leaf.csr', '-subj', '/CN=IsiX Keychain Test',
            check=True)
        ssl('x509', '-req', '-in', 'leaf.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-CAcreateserial', '-out', 'leaf.pem',
            '-days', '2', '-sha256', check=True)
        ssl('pkcs12', '-export', '-in', 'leaf.pem', '-inkey', 'leaf.key', '-out', 'id.p12', '-passout', 'pass:synthetic',
            check=True)
        ssl('x509', '-in', 'ca.pem', '-outform', 'DER', '-out', 'issuer.der', check=True)
        (work / 'extensions').write_text('subjectAltName=DNS:portal.test\nbasicConstraints=critical,CA:FALSE\n'
                                         'extendedKeyUsage=serverAuth\nkeyUsage=critical,digitalSignature,keyEncipherment\n')
        for leaf, days in [('initial', '1'), ('renewed', '2')]:
            ssl('req', '-newkey', 'rsa:2048', '-nodes', '-keyout', leaf+'.key', '-out', leaf+'.csr',
                '-subj', '/CN=portal.test', check=True)
            ssl('x509', '-req', '-in', leaf+'.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-CAcreateserial',
                '-out', leaf+'.pem', '-days', days, '-extfile', 'extensions', '-sha256', check=True)
            ssl('pkcs12', '-export', '-in', leaf+'.pem', '-inkey', leaf+'.key', '-out', leaf+'.p12',
                '-name', 'IsiX Portal Feed', '-passout', 'pass:synthetic', check=True)
        before = subprocess.run(['security', 'list-keychains', '-d', 'user'], capture_output=True, text=True).stdout
        subprocess.run(['security', 'create-keychain', '-p', 'synthetic', str(keychain)], check=True, capture_output=True)
        subprocess.run(['security', 'unlock-keychain', '-p', 'synthetic', str(keychain)], check=True, capture_output=True)
        after = subprocess.run(['security', 'list-keychains', '-d', 'user'], capture_output=True, text=True).stdout
        check(before == after, 'the disposable Keychain entered the user\'s search list')

        (work / 'main.swift').write_text(DRIVER)
        build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', *module_flags('IsiXKeychain', work / 'module', ['-enable-testing']),
                                str(work / 'main.swift'), '-o', str(work / 'driver')],
                               capture_output=True, text=True, timeout=600)
        if build.returncode != 0:
            print(build.stderr[-3000:])
            print('FAIL: the driver did not compile')
            return 1
        exports = work / 'exports'
        exports.mkdir()
        run = subprocess.run([str(work / 'driver'), str(keychain), str(work / 'id.p12'), str(exports),
                              str(work / 'issuer.der'), str(work / 'initial.p12'), str(work / 'renewed.p12')],
                             capture_output=True, text=True, timeout=120)
        if run.returncode != 0:
            print(run.stdout, run.stderr[-3000:])
            print('FAIL: the driver stopped')
            return 1
        values = dict(line.split(' ', 1) for line in run.stdout.strip().splitlines())
        check(values.get('renewal') == 'true', 'managed portal renewal was not exercised')
        check(values.get('ownRenewal') == 'true', 'the renewal of the application\'s own identity was not exercised')
        check(values.get('name') == 'IsiX Keychain Test' and values.get('selfIssued') == 'false',
              f'the leaf was not read: {values}')
        check(values.get('chainStartsWithLeaf') == 'true', 'the chain shown to a peer does not start with the certificate')
        check(values.get('serverUse') == 'true', 'a certificate without key usage may not serve TLS')

        fingerprint = lambda path: ssl('x509', '-in', str(path), '-noout', '-fingerprint', '-sha256').stdout.strip()
        check(fingerprint(exports / 'cert.pem') == fingerprint(work / 'leaf.pem') != '',
              'the exported certificate is not the identity\'s')
        key = (exports / 'key.pem').read_text() if (exports / 'key.pem').is_file() else ''
        check('ENCRYPTED' in key, 'the exported private key is not encrypted')
        # Opened with the openssl that wrote it: 4.1 does not read the encryption of the system's.
        def modulus(password):
            return subprocess.run(['/usr/bin/openssl', 'rsa', '-in', str(exports / 'key.pem'), '-passin', f'pass:{password}',
                                   '-noout', '-modulus'], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)
        opened, wrong = modulus('pass-1467'), modulus('wrong')
        certificate_modulus = ssl('x509', '-in', str(work / 'leaf.pem'), '-noout', '-modulus').stdout.strip()
        check(opened.returncode == 0 and opened.stdout.strip() == certificate_modulus and wrong.returncode != 0,
              'the exported key does not open with its password only, or is not the certificate\'s')
        check(not (exports / 'key.pem.p12').exists(), 'the PKCS#12 file of the key export was left behind')
        check((exports / 'existing.pem').read_text() == 'kept', 'an export replaced a file already there')
        trusted = sorted((exports / 'trusted').glob('*.pem'))
        check(all(p.name.split('_')[0] in '012' and p.read_text().startswith('-----BEGIN CERTIFICATE-----') for p in trusted),
              'the trusted certificates are not PEM files named <domain>_<index>.pem')
        check(not list((exports / 'trusted-existing').iterdir()), 'a trusted-certificates folder already there was written to')

        made = ssl('x509', '-in', str(exports / 'made.pem'), '-noout', '-text').stdout
        check(values.get('madeName') == 'Horos HTTP Server' and values.get('madeSelfIssued') == 'true',
              f'the web server identity is not the self-signed one: {values}')
        check(values.get('madeKey') == 'true 2048' and values.get('madeKeySigns') == 'true',
              f'the web server identity\'s key is not RSA 2048 signing in its Keychain: {values}')
        check('sha256WithRSAEncryption' in made and 'TLS Web Server Authentication' in made and 'CA:FALSE' in made
              and 'O=Horos Team' in made.replace(' = ', '='), 'the web server certificate is not SHA-256 for server authentication')
    finally:
        subprocess.run(['security', 'delete-keychain', str(keychain)], capture_output=True)
        shutil.rmtree(work, ignore_errors=True)
    if failures:
        for failure in failures:
            print('FAIL: ' + failure)
        return 1
    print('PASS: certificate, name, chain and server use read; certificate and encrypted key exported for DICOM TLS; '
          'trusted certificates exported; the self-signed web server identity made in the Keychain given, and replaced once '
          'expired or when asked, never another\'s; '
          'nothing replaced and no Keychain item outside the disposable one')
    return 0


if __name__ == '__main__':
    sys.exit(main())
