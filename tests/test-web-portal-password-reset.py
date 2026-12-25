#!/usr/bin/env python3
"""A forgotten password sends one expiring link at most, and tells the
person who asks nothing about the accounts.

Horos/Sources/WebPortalPasswordReset.swift is compiled as it is, with the
IsiXHTTPServer and IsiXMail modules, a stand-in for the portal's user and
closures that record what would be sent, stored and logged. Nothing leaves the
machine and no email is sent.

- an account found, one not found, one without an email, one whose email is
  refused, one reset too often and one without persistent identity all
  answer the same;
- the password stays unchanged and out of the message; the link is scoped to
  the registered account, single use and replaced by a later request;
- when no email leaves the portal at all, that is the answer for everyone, and
  no account is looked for;
- an address that asks too often is refused before any account is looked for,
  and an account is not reset more often than its limit, whoever asks.

The page itself is checked in the source: it asks through this type, answers
from the outcome alone, and takes the same time for every account.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402

page = (root / 'Horos/Sources/WebPortalConnection+Data.swift').read_text()
page = page[page.index('public func processPasswordForgottenHtml()'):page.index('// MARK: Administration HTML')]
assert 'reset.request(from: self.peerAddress' in page and 'WebPortalUserLookup.account(forName: name, email: email)' in page
assert not re.search(r'generatePassword|WITH\[cd\]|LIKE', page), 'the page resets a password by itself'
answered = page[page.index('case .answered:'):]
assert answered.index('Thread.sleep(forTimeInterval: 3)') < answered.index('addMessage('), 'the answers take different times'
assert "doesn't exist" not in page, 'the page tells whether an account exists'

MAIN = r'''
import Foundation
import IsiXHTTPServer
import IsiXMail
import Synchronization

struct ObjectID {
    let id = UUID()
    var isTemporaryID = false
    func uriRepresentation() -> URL { URL(string: "test://account/\(id)")! }
}

final class WebPortalUser {
    var objectID = ObjectID()
    var passwordCreationDate: Date!
    var isDeleted = false
    var name: String!
    var email: String!
    var password: String! = "old"
    init(_ name: String, _ email: String?) { self.name = name; self.email = email }
}
extension NSString {
    func xmlEscapedString() -> NSString {
        (self as String).replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") as NSString
    }
}

final class Run {
    var sent: [PortalMail] = [], log: [(String, String?)] = [], lookups = 0
    var refused: Set<String> = []
    let links = PortalResetLinks()
    let requests = PortalAttemptLimiter(limit: 10, period: 3600), resets = PortalAttemptLimiter(limit: 2, period: 3600)

    func ask(_ user: WebPortalUser?, from origin: String = "192.0.2.1") -> WebPortalPasswordReset.Outcome {
        WebPortalPasswordReset(requests: requests, resets: resets, title: "Portal", address: "https://portal.test", sender: "portal@example.test",
                               refuses: { self.refused.contains($0.recipients) }, send: { self.sent.append($0) },
                               links: links, log: { self.log.append(($0, $1)) })
            .request(from: origin, for: "typed") { self.lookups += 1; return user }
    }
}

// Found: one email containing a link, and no account change.
var run = Run()
let anna = WebPortalUser("<b>anna", " anna@example.test ")
precondition(run.ask(anna) == .answered && run.sent.count == 1)
precondition(run.sent[0].recipients == "anna@example.test" && run.sent[0].sender == "portal@example.test")
precondition(!run.sent[0].body.contains(anna.password) && run.sent[0].body.contains("&lt;b>anna") && !run.sent[0].body.contains("<b>anna"))
func code(_ mail: PortalMail) -> String {
    let link = mail.body.components(separatedBy: "href=\"")[1].components(separatedBy: "\"")[0]
    precondition(link.hasPrefix("https://portal.test/password_reset?code="))
    return URLComponents(string: link)!.queryItems![0].value!
}
let first = code(run.sent[0])
precondition(anna.password == "old" && first.count == 64)
precondition(run.log.last! == ("Password reset link requested", "<b>anna"))
precondition(run.links.account(for: first) == anna.resetIdentity)
precondition(run.ask(anna) == .answered && run.sent.count == 2)
let second = code(run.sent[1])
precondition(first != second && run.links.account(for: first) == nil)
let other = WebPortalUser("other", "other@example.test")
precondition(!run.links.consume(second, for: other.resetIdentity!))
precondition(run.links.consume(second, for: anna.resetIdentity!))
precondition(run.links.account(for: second) == nil && !run.links.consume(second, for: anna.resetIdentity!))
let time = Mutex(Date())
let links = PortalResetLinks(now: { time.withLock { $0 } })
let expired = links.issue(for: anna.resetIdentity!)
time.withLock { $0.addTimeInterval(1800) }
precondition(!links.consume(expired, for: anna.resetIdentity!) && links.account(for: expired) == nil)
let changed = links.issue(for: anna.resetIdentity!)
anna.email = "different@example.test"
precondition(!links.consume(changed, for: anna.resetIdentity!))
precondition(PortalPublicPaths.contains("/password_reset") && !PortalPublicPaths.contains("/password_resetx"))

// Everything else that concerns an account: the same answer, and nothing changed.
run = Run()
run.refused = ["refused@example.test"]
let kept = [WebPortalUser("nomail", nil), WebPortalUser("blank", "  "), WebPortalUser("refused", "refused@example.test")]
for user in kept { precondition(run.ask(user) == .answered && user.password == "old", "\(user.name!)") }
precondition(run.ask(nil) == .answered)
precondition(run.sent.isEmpty && run.log.count == 4 && Set(run.log.map(\.0)).count == 2, "the administrator reads why")
let unsaved = WebPortalUser("unsaved", "u@example.test")
unsaved.objectID.isTemporaryID = true
precondition(run.ask(unsaved) == .answered && run.sent.isEmpty)

// An account has its own limit, whoever asks.
run = Run()
let ada = WebPortalUser("ada", "ada@example.test")
for number in 1...5 { precondition(run.ask(ada, from: "192.0.2.\(number)") == .answered) }
precondition(run.sent.count == 2, "reset \(run.sent.count) times")
precondition(run.ask(WebPortalUser("eva", "eva@example.test")) == .answered && run.sent.count == 3)

// So has an address, before any account is looked for.
run = Run()
for _ in 1...10 { precondition(run.ask(nil) == .answered) }
precondition(run.lookups == 10 && run.ask(ada) == .tooManyRequests && run.lookups == 10)
precondition(run.ask(nil, from: "192.0.2.9") == .answered)

// No email leaves: known before any account, and the same for everyone.
run = Run()
run.refused = ["portal@example.test"]
precondition(run.ask(ada) == .mailUnavailable && run.ask(nil) == .mailUnavailable && run.lookups == 0 && run.sent.isEmpty)

print("PASS: expiring single-use links, account binding, replacement, unchanged password, uniform replies, origin and account limits")
'''

with tempfile.TemporaryDirectory(prefix='isix-password-reset-') as tmp:
    folder = Path(tmp)
    (folder / 'main.swift').write_text(MAIN)
    flags = isix_modules.module_flags('IsiXHTTPServer', folder / 'modules') + isix_modules.module_flags('IsiXMail', folder / 'modules')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(root / 'Horos/Sources/WebPortalPasswordReset.swift'),
                    str(folder / 'main.swift'), *flags, '-o', str(folder / 'test')], check=True)
    subprocess.run([str(folder / 'test')], check=True)
