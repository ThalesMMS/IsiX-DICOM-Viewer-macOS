#!/usr/bin/env python3
"""Cancel in the TLS sheet of the Listener preferences changes nothing.

The box that turns the TLS listener on and its port are bound to the preferences,
so an edit stores them at once, and the listeners take them when the sheet closes.
The sheet's own code (-editTLS: and the end of the editing of the port) runs here
over an AppKit window with a field and a box bound the same way, and stand-ins for
what it asks of the application. The user types a port, or changes the box, and
then:

- cancels with the port still being edited, or after leaving its field: both
  preferences are as they were, the field shows the former port, and an edit under
  way with the port of the plain listener brings no warning. One that was not
  stored is not stored afterwards either;
- chooses OK: both are stored.

A certificate chosen in the sheet has the listeners restarted once, after either
button and with the preferences as they stay; without one nothing asks for it.

The box that makes the TLS title the one of the queries and sends is bound to a
property of the pane, which OK stores. OK without a change keeps what is stored, on
or off, and also while the box is dimmed; a click is stored by OK and forgotten by
Cancel; typing in the title's field dims the box, or not, and never changes its mark.

With "Same as Listener" on, the sheet opens with the plain listener's title as it is
now, and OK stores it; with the box off, or after Cancel, the stored title stays.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import harness_defaults  # noqa: E402  the harness's preferences stay in its own process

source = (root / 'Preference Panes/OSIListenerPreferencePane/OSIListenerPreferencePanePref.swift').read_text(encoding='utf-8')


def piece(start, end):
    offset = source.index(start)
    return source[offset:source.index(end, offset)]


STAND_INS = r'''
import AppKit

struct NamedKey { let name: String }
enum NetworkPreferences {
    static let tlsListener = NamedKey(name: "STORESCPTLS")
    static let tlsListenerPort = NamedKey(name: "TLSStoreSCPAEPORT")
}
/// What the listeners were asked to restart with.
@MainActor final class Listener {
    var restarts: [[String?]] = []
    nonisolated init() {}
    func applyTLSIdentity() { restarts.append(["TLSStoreSCPAEPORT", "STORESCPTLS"].map { UserDefaults.standard.string(forKey: $0) }) }
}
@MainActor let listener = Listener()
struct ProcessGraph {
    var preferences: UserDefaults { .standard }
    @MainActor var dicomListener: Listener { listener }
}
struct PreferencesSource {
    let processGraph = ProcessGraph()
    var preferences: UserDefaults { processGraph.preferences }
    static let process = PreferencesSource()
}
enum DICOMTLS { static func cipherSuiteRows(saved: Any?) -> [NSMutableDictionary] { [] } }
struct TLSCertificateVerificationType { var rawValue: UInt32 }
let IgnorePeerCertificate = TLSCertificateVerificationType(rawValue: 2)
enum DICOMNodeFormatter { static func alternativePort(to port: Int) -> Int { port + 1 } }
@MainActor enum HorosAlertPanel {
    static var shown = 0
    static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { shown += 1; return 1 }
}
/// The application, as far as the sheet asks it: what the user does, and the button that ends the sheet.
@MainActor final class ModalSession {
    var user: @MainActor () -> NSApplication.ModalResponse = { .abort }
    func runModal(for window: NSWindow) -> NSApplication.ModalResponse { user() }
}

@MainActor final class Pane: NSObject, NSTextFieldDelegate {
    let NSApp = ModalSession()
    let mainView = NSView()
    var TLSSettingsWindow: NSWindow?
    var TLSSupportedCipherSuite: NSArray?
    var TLSUseDHParameterFileURL = false, TLSUseSameAETITLE = false
    @objc dynamic var TLSStoreSCPAETITLEIsDefaultAET = false
    var TLSDHParameterFileURL: URL?
    var TLSCertificateVerification = IgnorePeerCertificate
    @objc dynamic var TLSStoreSCPAETITLE: String?
    var TLSStoreSCPAETITLEIsDefaultAETButton: NSButton?
    var preferredSyntaxPopUpButton: NSPopUpButton?
    var TLSPortTextField, TLSPreferredSyntaxTextField, TLSAETitleTextField: NSTextField?
    func choseCertificate() { choseTLSIdentity = true }
'''

MAIN = r'''
}

@MainActor func scenario() -> Int32 {
let defaults = UserDefaults.standard
let pane = Pane()
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
let port = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22)), box = NSButton(checkboxWithTitle: "TLS", target: nil, action: nil)
port.delegate = pane
port.bind(.value, to: NSUserDefaultsController.shared, withKeyPath: "values.TLSStoreSCPAEPORT")
box.bind(.value, to: NSUserDefaultsController.shared, withKeyPath: "values.STORESCPTLS")
window.contentView?.addSubview(port)
window.contentView?.addSubview(box)
pane.TLSSettingsWindow = window
pane.TLSPortTextField = port

var failures = 0
func check(_ condition: Bool, _ what: String) {
    if !condition { failures += 1; print("FAIL: \(what)") }
}
func stored() -> [String?] { ["TLSStoreSCPAEPORT", "STORESCPTLS"].map { key in defaults.object(forKey: key).map { "\($0)" } } }
func type(_ text: String) {
    check(window.makeFirstResponder(port), "the port can be edited")
    port.currentEditor()?.selectAll(nil)
    (port.currentEditor() as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    check(port.currentEditor()?.string == text, "the text is typed")
}
func edit(_ user: @escaping @MainActor () -> NSApplication.ModalResponse) { pane.NSApp.user = user; pane.editTLS(nil) }

defaults.set("ISIX", forKey: "AETITLE")
defaults.set("11112", forKey: "AEPORT")
defaults.set("11113", forKey: "TLSStoreSCPAEPORT")
defaults.set(true, forKey: "STORESCPTLS")
let before = stored()

edit { type("2762"); return .abort }
check(stored() == before, "Cancel with the port being edited stores \(stored())")
check(port.stringValue == "11113" && port.currentEditor() == nil, "the field shows \(port.stringValue) after Cancel")
edit { type("2762"); window.makeFirstResponder(nil); check(stored()[0] == "2762", "the end of the editing stores the port"); return .abort }
check(stored() == before && port.stringValue == "11113", "Cancel after the port was edited leaves \(stored())")
edit { type("11112"); return .abort }
check(HorosAlertPanel.shown == 0 && stored() == before, "Cancel with the port of the plain listener warns, or stores \(stored())")
edit { box.performClick(nil); check(stored()[1] == "0", "the box stores its state"); return .abort }
check(stored() == before && box.state == .on, "Cancel after the box changed leaves \(stored())")

edit { type("2762"); box.performClick(nil); return .stop }
check(stored() == ["2762", "0"], "OK stores \(stored())")
edit { type("11112"); return .stop }
check(HorosAlertPanel.shown == 1 && stored()[0] == "11113", "OK with the port of the plain listener stores \(stored())")

check(listener.restarts.isEmpty, "the listeners restart without another certificate")
edit { pane.choseCertificate(); type("2762"); return .abort }
check(listener.restarts == [["11113", "0"]], "after Cancel the listeners restart with \(listener.restarts)")
edit { pane.choseCertificate(); type("2762"); return .stop }
check(listener.restarts.dropFirst() == [["2762", "0"]], "after OK the listeners restart with \(listener.restarts)")
edit { .abort }
check(listener.restarts.count == 2, "a certificate restarts the listeners again")

let title = NSTextField(frame: NSRect(x: 0, y: 30, width: 100, height: 22)), mark = NSButton(checkboxWithTitle: "Default", target: nil, action: nil)
title.delegate = pane
title.bind(.value, to: pane, withKeyPath: "TLSStoreSCPAETITLE")
mark.bind(.value, to: pane, withKeyPath: "TLSStoreSCPAETITLEIsDefaultAET")
window.contentView?.addSubview(title)
window.contentView?.addSubview(mark)
pane.TLSAETitleTextField = title
pane.TLSStoreSCPAETITLEIsDefaultAETButton = mark
let markKey = "TLSStoreSCPAETITLEIsDefaultAET"
func typeTitle(_ text: String) {
    window.makeFirstResponder(title)
    title.currentEditor()?.selectAll(nil)
    (title.currentEditor() as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
}
defaults.set(true, forKey: "STORESCP")
defaults.set(true, forKey: "STORESCPTLS")
defaults.set("ISIXTLS", forKey: "TLSStoreSCPAETITLE")
defaults.set(false, forKey: "TLSUseSameAETITLE")
for on in [true, false] {
    let state: NSControl.StateValue = on ? .on : .off, other: NSControl.StateValue = on ? .off : .on
    // As after a launch, when the property has not been read yet.
    defaults.set(on, forKey: markKey)
    pane.TLSStoreSCPAETITLEIsDefaultAET = false
    edit { check(mark.isEnabled && mark.state == state, "the box opens on \(mark.state.rawValue), stored \(on)"); return .stop }
    check(defaults.bool(forKey: markKey) == on, "OK without a change turns \(on) into \(!on)")

    edit { mark.performClick(nil); return .abort }
    check(defaults.bool(forKey: markKey) == on, "Cancel stores the box's change")
    edit { check(mark.state == state, "the box opens as Cancel left it"); return .stop }
    check(defaults.bool(forKey: markKey) == on, "OK stores the change that Cancel dropped")

    edit { mark.performClick(nil); typeTitle("ISIXTLS2"); check(mark.state == other, "typing the title changes the box"); return .stop }
    check(defaults.bool(forKey: markKey) == !on, "OK does not store the box's change")

    defaults.set(on, forKey: markKey)
    edit { typeTitle("ISIX"); check(!mark.isEnabled && mark.state == state, "the title of the plain listener dims the box, no more"); return .stop }
    check(defaults.bool(forKey: markKey) == on, "OK with the box dimmed turns \(on) into \(!on)")
    defaults.set("ISIXTLS", forKey: "TLSStoreSCPAETITLE")
}

let titleKey = "TLSStoreSCPAETITLE"
defaults.set("ISIXOLD", forKey: titleKey)
for (same, shown) in [(false, "ISIXOLD"), (true, "ISIX")] {
    defaults.set(same, forKey: "TLSUseSameAETITLE")
    edit { check(title.stringValue == shown && mark.isEnabled == !same, "with Same as Listener \(same) the sheet opens with \(title.stringValue)"); return .abort }
    check(defaults.string(forKey: titleKey) == "ISIXOLD", "Cancel stores the title \(defaults.string(forKey: titleKey) ?? "none")")
    edit { .stop }
    check(defaults.string(forKey: titleKey) == shown && defaults.bool(forKey: "TLSUseSameAETITLE") == same,
          "with Same as Listener \(same) OK stores \(defaults.string(forKey: titleKey) ?? "none")")
}

for key in ["TLSStoreSCPAEPORT", "STORESCPTLS"] { defaults.removeObject(forKey: key) }
edit { type("2762"); box.performClick(nil); return .abort }
check(stored() == [nil, nil], "Cancel stores what was not there: \(stored())")

if failures == 0 { print("PASS: Cancel in the TLS sheet leaves the port and the activation as they were, OK stores them, the default title keeps its mark, and another certificate restarts the listeners") }
return failures == 0 ? 0 : 1
}
exit(MainActor.assumeIsolated { scenario() })
'''

program = harness_defaults.SWIFT + STAND_INS + piece('    /// The preferences that controls of the TLS sheet are bound to', '    @IBAction public func cancel(') + piece(
    '    @objc public func updateTLSStoreSCPAETITLEIsDefaultAETButton()', '\n}\n') + MAIN
for helper in ('/// -setStringValue: with the id', '/// [value intValue] on an id', '/// [value boolValue] on an id',
               '/// [a isEqualToString: b]'):
    program += '\n' + piece(helper, '\n}\n') + '\n}\n'

with tempfile.TemporaryDirectory(prefix='isix-tls-sheet-') as temporary:
    main = Path(temporary) / 'main.swift'
    main.write_text(program, encoding='utf-8')
    executable = Path(temporary) / 'sheet'
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', str(main), '-o', str(executable)], check=True)
    ran = subprocess.run([str(executable)], capture_output=True, text=True, timeout=60)
    print(ran.stdout + (ran.stderr[-2000:] if ran.returncode else ''), end='')
    sys.exit(1 if ran.returncode else 0)
