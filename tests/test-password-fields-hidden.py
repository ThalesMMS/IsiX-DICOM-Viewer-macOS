#!/usr/bin/env python3
"""The passwords of the nibs are typed and shown in secure fields.

The HTTP password of a WADO node and the password of the database's sharing
are filled from what is stored as the view opens; those of a DICOM export and
of a burnt medium are typed. In every copy of their nibs the field bound to
one is an NSSecureTextField with the bindings it always had. The last three
have beside them the button that shows the text and hides it again
(PasswordRevealButton.swift), the WADO node's has none.

The button is run on the sheet of a burnt medium, from its nib: what is typed
with the text hidden or shown is what the window reads, and the text is hidden
again by the button and when the sheet leaves the screen.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
RESOURCES = ROOT / 'Horos/Resources'
PANES = ROOT / 'Preference Panes'
# The nib: the key paths of the password, its field's bindings, and whether a button shows the text.
NIBS = {
    'OSILocationsPreferencePanePref': ('WADOPassword', {'value': 'WADOPassword'}, False),
    'OSIListenerPreferencePanePref': ('values.bonjourPassword', {'value': 'values.bonjourPassword', 'enabled': 'values.bonjourSharing', 'enabled2': 'values.bonjourPasswordProtected'}, True),
    'MainMenu': ('passwordForExportEncryption', {'value': 'passwordForExportEncryption', 'enabled': 'values.encryptForExport', 'enabled2': 'values.hasMacOSXSnowLeopard'}, True),
    'BurnViewer': ('password', {'value': 'password'}, True),
}
failures = []
checked = 0
for name, (password, bindings, reveals) in NIBS.items():
    copies = sorted(RESOURCES.glob('*.lproj/%s.xib' % name)) + sorted(PANES.glob('*/*.lproj/%s.xib' % name))
    if len(copies) < 9:
        failures.append('%s has %d copies' % (name, len(copies)))
    for path in copies:
        checked += 1
        where = path.relative_to(ROOT)
        tree = ET.parse(path)
        parents = {child: parent for parent in tree.iter() for child in parent}
        fields = [parents[parents[b]] for b in tree.iter('binding') if b.get('name') == 'value' and b.get('keyPath') == password]
        if [field.tag for field in fields] != ['secureTextField'] or fields[0].find('secureTextFieldCell') is None:
            failures.append('%s: %s is shown by %s' % (where, password, [field.tag for field in fields]))
            continue
        field = fields[0]
        found = {b.get('name'): b.get('keyPath') for b in field.iter('binding')}
        if found != bindings:
            failures.append('%s: the password has the bindings %s' % (where, found))
        buttons = [b for b in tree.iter('button') if b.get('customClass') == 'IsiXPasswordRevealButton']
        shown = [o.get('destination') for b in buttons for o in b.iter('outlet') if o.get('property') == 'field']
        if shown != ([field.get('id')] if reveals else []) or any(parents[b] is not parents[field] for b in buttons):
            failures.append('%s: a button shows %s, the password is %s' % (where, shown, field.get('id')))
        for button in buttons:
            (x, y, w, h), (bx, by, bw, bh) = [[float(view.find("rect[@key='frame']").get(k)) for k in ('x', 'y', 'width', 'height')] for view in (field, button)]
            whole = float(parents[parents[field]].find("rect[@key='frame']").get('width'))
            if not (x + w <= bx and bx + bw <= whole and by < y + h and y < by + bh):
                failures.append('%s: the button is not beside the field' % where)
for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)

DRIVER = r'''
import AppKit

func expect(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }

/// The window controller of the nib: its password, and nothing of what else it has.
@objc(BurnerWindowController) final class Owner: NSObject {
    @objc dynamic var password: String? = ""
    @objc var passwordWindow: NSWindow?
    override func setValue(_ value: Any?, forUndefinedKey key: String) {}
    override func value(forUndefinedKey key: String) -> Any? { nil }
    @objc func ok(_ sender: Any?) {}
    @objc func cancel(_ sender: Any?) {}
}

@MainActor func run() {
    let owner = Owner()
    var objects: NSArray?
    let nib = NSNib(nibData: try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])), bundle: nil)
    expect(nib.instantiate(withOwner: owner, topLevelObjects: &objects), "the nib loads")
    let sheets = (objects as? [Any] ?? []).compactMap { $0 as? NSWindow }
    func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
    guard let sheet = sheets.first(where: { all($0.contentView!).contains { $0 is PasswordRevealButton } }) else { expect(false, "no sheet"); return }
    let button = all(sheet.contentView!).compactMap { $0 as? PasswordRevealButton }.first!
    guard let field = button.field else { expect(false, "the button has no field"); return }
    func plain() -> NSTextField? { all(sheet.contentView!).compactMap { $0 as? NSTextField }.first { $0.isEditable && !($0 is NSSecureTextField) && !$0.isHidden } }
    func type(_ text: String, in field: NSTextField) {
        expect(sheet.makeFirstResponder(field), "the field takes the keyboard")
        (field.currentEditor() as! NSTextView).insertText(text, replacementRange: NSRange(location: 0, length: field.currentEditor()!.string.utf16.count))
    }
    sheet.setFrameOrigin(NSPoint(x: -4000, y: -4000))
    sheet.orderFront(nil)

    expect(plain() == nil && !field.isHidden && button.image != nil, "the password opens hidden")
    type("first-one", in: field)
    button.performClick(nil)
    guard let shown = plain() else { expect(false, "a click does not show the text"); return }
    expect(shown.stringValue == "first-one" && field.isHidden && shown.frame == field.frame, "the text shown is \(shown.stringValue)")
    expect(owner.password == "first-one", "what was typed hidden is \(owner.password ?? "nil")")
    expect(shown.currentEditor() != nil && shown.currentEditor()!.selectedRange == NSRange(location: 9, length: 0), "the typing does not go on where it was")
    type("second-one", in: shown)
    // As the sheet's OK reads it.
    sheet.makeFirstResponder(nil)
    expect(owner.password == "second-one" && field.stringValue == "second-one", "what was typed shown is \(owner.password ?? "nil")")
    type("third-one", in: shown)
    button.performClick(nil)
    expect(plain() == nil && !field.isHidden && field.stringValue == "third-one" && owner.password == "third-one", "a second click does not hide the text")
    expect(shown.stringValue.isEmpty && shown.infoForBinding(.value) == nil, "the plain field keeps the password")
    button.performClick(nil)
    expect(plain() === shown && shown.stringValue == "third-one", "shown again")
    owner.password = ""
    expect(shown.stringValue.isEmpty && field.stringValue.isEmpty, "a password cleared by the window stays on screen")
    owner.password = "fourth-one"
    // At once, as the burn window presents it again for a password that is too short.
    sheet.orderOut(nil)
    sheet.orderFront(nil)
    expect(plain() == nil && field.stringValue == "fourth-one" && owner.password == "fourth-one", "the text is still shown when the window comes back")
    let parent = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    sheet.orderOut(nil)
    parent.orderFront(nil)
    for time in ["first", "second", "third"] {
        parent.beginSheet(sheet, completionHandler: nil)
        expect(!button.isRevealing && !field.isHidden, "the sheet presented the \(time) time shows the password")
        button.performClick(nil)
        expect(button.isRevealing, "a click does not show the password in a sheet")
        parent.endSheet(sheet)
        sheet.orderOut(nil)
    }
    // Out of its window, as the options of an export are after each one.
    sheet.orderFront(nil)
    button.performClick(nil)
    expect(button.isRevealing, "shown before it leaves the window")
    let contents = sheet.contentView!
    sheet.contentView = NSView()
    expect(!button.isRevealing && field.stringValue == "fourth-one" && contents.window == nil, "the text is still shown out of the window")
    print("PASS: the password is typed hidden or shown, and is hidden again by the button and when it leaves the screen")
}
_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
MainActor.assumeIsolated { run() }
'''
with tempfile.TemporaryDirectory(prefix='isix-password-fields-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(DRIVER)
    subprocess.run(['xcrun', 'ibtool', '--compile', str(folder / 'BurnViewer.nib'), str(RESOURCES / 'en.lproj/BurnViewer.xib')], check=True, capture_output=True)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(ROOT / 'Horos/Sources/PasswordRevealButton.swift'), str(folder / 'main.swift'),
                    '-o', str(folder / 'probe')], check=True)
    nib = folder / 'BurnViewer.nib'
    ran = subprocess.run([str(folder / 'probe'), str(nib / 'keyedobjects.nib' if nib.is_dir() else nib)], capture_output=True, text=True, timeout=60)
    print(ran.stdout.strip())
    if ran.returncode:
        print(ran.stderr[-3000:])
        sys.exit(1)
print('ok: %d nibs keep the passwords hidden' % checked)
