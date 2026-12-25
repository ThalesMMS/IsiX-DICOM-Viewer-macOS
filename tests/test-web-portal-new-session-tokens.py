#!/usr/bin/env python3
"""A session made while a portal page is prepared reaches that page's templates.

The templates read `%Session.…%` from the response's tokens. The tokens were
filled before the page was prepared, and only with a session that already
existed: on the first request of a visitor without a cookie, the session is
made later, when the page stores its paging values in it, so the study list
rendered `printPagesHTML(, , "…")` and the browser stopped on a syntax error.
The connection now hands a session to the tokens when it makes one.
"""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text

root = Path(__file__).resolve().parents[1]
connection = source_text('WebPortalConnection')
portal = source_text('WebPortal')
failures = []


def require(condition, message):
    if not condition:
        failures.append(message)

recovery = connection.split('case .recovered(let prompt):', 1)[1].split('case .rejected:', 1)[0]
require('revokeSessions(forAccount: pending.id.uriRepresentation())' in recovery,
        'recovery must retire the stored sessions even when an administrator later disables TOTP')
require('id.uriRepresentation() == account' in portal and 'sessions.removeObject(at: index)' in portal,
        'the portal must remove the recovered account’s sessions only')
require('if !requiresSecondFactor && sessionValue?.object(forKey: "SecondFactorGrant") != nil' in connection,
        'a TOTP session must not be downgraded to a password-only link')

start = connection.index('@objc public var session: WebPortalSession! {')
accessor = connection[start:connection.index('private func requestHeader', start)]
getter = accessor[:accessor.index('        set {')]
made = getter.find('self.session = portal?.newSession()')
token = getter.find('response?.tokens.setObject(made, forKey: "Session" as NSString)')
require(made != -1 and token > made, 'a session made by the accessor is not handed to the response\'s tokens')
require(getter.find('response?.setSessionId(sessionValue?.sid)') > token > -1, 'the cookie of a new session is set before the session reaches the tokens')

# A session that exists before the page is prepared still reaches the tokens there.
reply = connection[connection.index('private func replyToHTTPRequestUnguarded()'):]
reply = reply[:reply.index('engine?.replyWithResponse()')]
require('fillSessionAndUserVariables()' in reply and 'response?.tokens.setObject(session, forKey: "Session" as NSString)' in reply,
        'the session found from the cookie no longer reaches the tokens')
require(reply.index('self.response = WebPortalResponse(webPortalConnection: self)') < reply.index('fillSessionAndUserVariables()'),
        'the response is made after the session is looked for: a session made on login would miss its tokens')

# The values the study list's pager reads are the ones the page stores in the session.
data = source_text('WebPortalConnection+Data')
template = (root / 'Horos/Resources/WebServicesHTML/English/studyList.html').read_text(errors='replace')
for key in ('NumberOfPages', 'Page', 'FetchLimitPerPage', 'NumberOfStudies'):
    require('%%Session.%s%%' % key in template, 'the study list no longer reads Session.%s' % key)
    require('forKey: "%s")' % key in data, 'the study list page no longer stores %s in the session' % key)

if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    sys.exit(1)
print('PASS: a session made while the page is prepared is in the page\'s tokens, with the pager\'s values')

# Run the credential store and the whole challenge in a disposable Keychain.
# A clock jump here advances the server, never the Mac.
import subprocess
import tempfile
from isix_modules import module_driver

factor = r'''
import Foundation
import Security
import Synchronization

typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<SecKeychain?>) -> OSStatus
let open = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainOpen"), to: Open.self)
var keychain: SecKeychain?
precondition(open(CommandLine.arguments[1], &keychain) == errSecSuccess && keychain != nil)
let time = Mutex(59)
let server = PortalSecondFactor(keychain: keychain, now: { Date(timeIntervalSince1970: Double(time.withLock { $0 })) })
func advance(_ seconds: Int) { time.withLock { $0 += seconds } }
func code(_ key: String, skew: Int = 0) -> String {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    let bits = key.flatMap { c in String(String(repeating: "0", count: 5).appending(String(alphabet.firstIndex(of: c)!, radix: 2)).suffix(5)) }
    let data = Data(stride(from: 0, to: 160, by: 8).map { UInt8(String(bits[$0..<($0+8)]), radix: 2)! })
    return PortalSecondFactor.totp(data, step: UInt64((time.withLock { $0 } + skew) / 30))
}
func verify(_ p: PortalSecondFactor.Prompt, _ c: String) -> PortalSecondFactor.Result {
    server.verify(p.ticket, nonce: p.ticket.nonce, code: c)
}
func denied(_ result: PortalSecondFactor.Result) {
    guard case .rejected = result else { fatalError("expected rejection") }
}
// RFC 6238 Appendix B, least significant six digits for the portal's profile.
let vector = Data("12345678901234567890".utf8)
for (seconds, expect) in [(59,"287082"), (1111111109,"081804"), (1111111111,"050471"),
                          (1234567890,"005924"), (2000000000,"279037"), (20000000000,"353130")] {
    precondition(PortalSecondFactor.totp(vector, step: UInt64(seconds / 30)) == expect)
}
let original = server.begin(account: "user-a")!
advance(181)
denied(verify(original, code(original.enrollmentKey!)))
let enrollment = server.begin(account: "user-a")!
let key = enrollment.enrollmentKey!
precondition(key != original.enrollmentKey)
denied(server.verify(enrollment.ticket, nonce: "wrong", code: code(key)))
denied(verify(enrollment, "invalid"))
denied(verify(enrollment, code(key, skew: -30)))
guard case .verified(let grant, let recovery?) = verify(enrollment, code(key)) else { fatalError("confirmation") }
precondition(server.isCurrent(grant, account: "user-a") && !server.isCurrent(grant, account: "user-b"))
let second = server.begin(account: "user-a")!
precondition(second.enrollmentKey == nil)
denied(verify(second, code(key)))
let reopened = PortalSecondFactor(keychain: keychain, now: { Date(timeIntervalSince1970: Double(time.withLock { $0 })) })
let other = reopened.begin(account: "user-a")!
denied(reopened.verify(other.ticket, nonce: other.ticket.nonce, code: code(key)))
advance(30)
guard case .verified(let secondGrant, nil) = verify(second, code(key)) else { fatalError("login") }
guard case .recovered(let replace) = verify(other, recovery) else { fatalError("recovery") }
precondition(!server.isCurrent(grant, account: "user-a") && !server.isCurrent(secondGrant, account: "user-a"))
denied(verify(other, recovery))
guard case .verified(_, let newCode?) = verify(replace, code(replace.enrollmentKey!)) else { fatalError("replacement") }
precondition(recovery != newCode)
for attempt in 1...5 {
    let result = verify(server.begin(account: "user-a")!, recovery)
    if attempt == 5 { guard case .throttled = result else { fatalError("throttle") } }
    else { denied(result) }
}
precondition(reopened.begin(account: "user-a") == nil && reopened.begin(account: "user-b") != nil)
advance(301)
precondition(reopened.begin(account: "user-a")?.enrollmentKey == nil)
'''

with tempfile.TemporaryDirectory(prefix="portal-factor-") as tmp:
    work = Path(tmp)
    kc = work / 'users.keychain-db'
    try:
        module_driver('IsiXKeychain', factor, work / 'factor')
        subprocess.run(['security', 'create-keychain', '-p', 'synthetic', str(kc)], check=True, capture_output=True)
        subprocess.run(['security', 'unlock-keychain', '-p', 'synthetic', str(kc)], check=True, capture_output=True)
        subprocess.run([str(work / 'factor'), str(kc)], check=True, capture_output=True, text=True, timeout=60)
    except subprocess.CalledProcessError as exc:
        print(exc.stderr[:1400])
        raise SystemExit(1)
    finally:
        if kc.exists():
            subprocess.run(['security', 'delete-keychain', str(kc)], capture_output=True)
print('PASS: RFC 6238, two sessions, expiry, replay, recovery, revocation and durable throttling')
