#!/usr/bin/env python3
"""The address typed in the portal's notification sheet: accepted, or refused aloud.

A refused address used to close the sheet as if the notification had left, and
the users selected with it were told nothing. The sheet's loop
(MailExport.notifyPortalUsers), what it accepts (EmailSheetRules) and the
address check of the portal's accounts (-[NSString isEmail]) are compiled as
they stand, over a sheet, users and a portal of the test's own:

- isEmail takes the long top-level domains and refuses what is no address;
- a refused address shows the portal's reason and leaves the sheet open, the
  selection and the text as they were, and nobody is told; corrected, it goes
  with the selected users, once;
- spaces around the address are left out; no address tells the selected only.

The account the portal's web pages make for a shared study goes through the
same newUser(withEmail:), which leaves those spaces out too.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
import objc_exception_guards  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]


def between(path, start, end):
    text = (ROOT / path).read_text(encoding='utf-8')
    at = text.find(start)
    stop = text.find(end, at)
    if at < 0 or stop < 0:
        raise SystemExit(f'FAIL: {start!r} not found in {path}')
    return text[at:stop + len(end)]


SHEET = between('Horos/Sources/MailExport.swift', '@MainActor struct MailExport {', '// MARK: Send by e-mail') + '\n}\n'
RULES = between('Modules/IsiXDatabase/Sources/ExportRules.swift', 'public enum EmailSheetRules {', '\n}\n')
CHECK = 'extension NSString {\n' + between('Nitrogen/Sources/NSString+N2.swift', '    @objc func isEmail() -> Bool {', '\n    }\n') + '}\n'

DRIVER = r'''
import AppKit

final class WebPortalUser: NSObject { let email: String; init(_ email: String) { self.email = email } }
/// Refuses an address as the portal's accounts do.
final class WebPortal: NSObject {
    nonisolated(unsafe) static let shared = WebPortal()
    var told: [[String]] = []
    static func `default`() -> WebPortal? { shared }
    func newUser(withEmail email: String!) -> WebPortalUser! {
        if !(email as NSString).isEmail() {
            NSException(name: .genericException, reason: "\(email!) is not an email address.", userInfo: nil).raise()
        }
        return WebPortalUser(email)
    }
    func sendNotificationsEmails(to users: [Any], aboutStudies: [Any]?, predicate: String?, customText: String?) -> Bool {
        told.append(users.compactMap { ($0 as? WebPortalUser)?.email })
        return true
    }
}
struct PortalStudyLinks {
    let portal: WebPortal?
    func link(_ studies: [Any], to users: [Any], dateAdded: Date) {}
}
enum WebPortalPreferences { static let lastNotificationsDate = 0.0 }
protocol PreferenceStore { subscript(key: Double) -> Double { get } }
struct Store: PreferenceStore { subscript(key: Double) -> Double { key } }
enum PreferencesSource { static let process = (preferences: Store(), 0) }
enum BrowserObjC { static func log(_ exception: NSException, stack: Bool, _ name: String) { print("logged", exception) } }
@MainActor enum HorosAlertPanel {
    static var shown: [String] = []
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        shown.append(message)
        return 1
    }
}
@MainActor final class Sheet {
    var closed = 0
    var sheetParent: Sheet? { self }
    @discardableResult func makeFirstResponder(_ responder: Any?) -> Bool { true }
    func beginSheet(_ sheet: Sheet, completionHandler: Any?) {}
    func endSheet(_ sheet: Sheet) { closed += 1 }
    func orderOut(_ sender: Any?) {}
}
@MainActor final class BrowserController {
    var temporaryNotificationEmail: String! = ""
    var customTextNotificationEmail: String! = ""
    let horos_notificationEmailArrayController: NSArrayController? = NSArrayController()
    let horos_notificationEmailWindow: Sheet? = Sheet()
    let window: Sheet? = Sheet()
    func databaseSelection() -> [Any]? { ["study"] }
}
/// What the user does each time the sheet waits.
@MainActor final class Application {
    var turns: [() -> NSApplication.ModalResponse] = []
    var waited = 0
    func runModal(for sheet: Sheet) -> NSApplication.ModalResponse {
        waited += 1
        return turns.isEmpty ? .abort : turns.removeFirst()()
    }
}

@MainActor func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); exit(1) }
}

for address in ["ana@radiologia.hospital", "ana@grupo.healthcare", "ana@x.medical", "ana@clinica.com.br", "a@x.clinic"] {
    check((address as NSString).isEmail(), "\(address) is refused")
}
for address in ["ana@exemplo", "ana@x.c", "ana x@y.com", "ana@x.com ", "ana@x.c0m", "@x.com", "", "ana@x." + String(repeating: "a", count: 64)] {
    check(!(address as NSString).isEmail(), "'\(address)' is taken for an address")
}

let browser = BrowserController(), portal = WebPortal.shared
let list = browser.horos_notificationEmailArrayController!
let mail = MailExport(browser: browser)
list.content = NSMutableArray(array: [WebPortalUser("rui@x.com"), WebPortalUser("eva@x.com")])

NSApp.turns = [{
    list.setSelectionIndexes([1])
    browser.temporaryNotificationEmail = "ana@radiologia"
    browser.customTextNotificationEmail = "See this"
    return .stop
}, {
    check(HorosAlertPanel.shown == ["ana@radiologia is not an email address."], "the refusal is not shown: \(HorosAlertPanel.shown)")
    check(portal.told.isEmpty, "somebody was told of the studies before the address was right")
    check(browser.horos_notificationEmailWindow!.closed == 0, "the sheet closed on a refused address")
    check(list.selectionIndexes == [1] && browser.temporaryNotificationEmail == "ana@radiologia"
          && browser.customTextNotificationEmail == "See this", "what was chosen and typed is lost")
    browser.temporaryNotificationEmail = " ana@radiologia.hospital "
    return .stop
}]
mail.notifyPortalUsers()
check(NSApp.waited == 2, "the sheet waited \(NSApp.waited) times, not 2")
check(portal.told == [["eva@x.com", "ana@radiologia.hospital"]], "told: \(portal.told)")
check(browser.horos_notificationEmailWindow!.closed == 1, "the sheet did not close once sent")

NSApp.turns = [{ list.setSelectionIndexes([0]); return .stop }]
mail.notifyPortalUsers()
check(portal.told.last == ["rui@x.com"] && HorosAlertPanel.shown.count == 1, "the selected users alone are not told")
print("PASS: long domains are addresses; a refused one is said and keeps the sheet; the corrected one goes with the selected users")
'''

portal = between('Horos/Sources/WebPortal+Email+Log.swift', 'public func newUser(withEmail email: String!)', '.isEmail()')
if 'let email: String! = email?.trimmingCharacters(in: .whitespacesAndNewlines)' not in portal:
    raise SystemExit('FAIL: the portal refuses an address for the spaces around it')

with tempfile.TemporaryDirectory(prefix='horos-portal-notification-') as folder:
    work = Path(folder)
    (work / 'Sheet.swift').write_text('import AppKit\n@MainActor let NSApp = Application()\n' + SHEET + RULES + CHECK, encoding='utf-8')
    (work / 'Guards.swift').write_text(objc_exception_guards.source(log=False), encoding='utf-8')
    (work / 'main.swift').write_text(DRIVER, encoding='utf-8')
    exceptions = ROOT / 'Horos/Sources/HorosObjCException'
    subprocess.run(['xcrun', 'clang', '-c', '-fobjc-arc', f'{exceptions}.m', '-o', str(work / 'exceptions.o')], check=True, timeout=120)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-import-objc-header', f'{exceptions}.h', str(work / 'Sheet.swift'),
                    str(work / 'Guards.swift'), str(work / 'main.swift'), str(work / 'exceptions.o'), '-o', str(work / 'check')],
                   check=True, timeout=600)
    result = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=120)
    print(result.stdout, end='')
    if result.returncode:
        raise SystemExit(f'FAIL: the notification sheet ended with {result.returncode}\n{result.stderr[-2000:]}')
