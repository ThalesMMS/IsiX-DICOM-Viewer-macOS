#!/usr/bin/env python3
"""Command-Delete and Command with the arrows edit the text being typed.

In the main menu these keys are Delete All ROIs in this Series, the next and
the previous series and, with Shift, the next and the previous patient. The
menu bar gets a key before the text does, and ROI Info and the ROI Manager are
panels: the viewer stays the main window, and its commands ran while a name or
a comment was typed. Command-Delete removed every ROI of the series, on every
slice, and Command-Shift-Left closed the viewers.

The items of the main menu, with their keys, are read from its nib and given to
a menu whose target validates with the real code: ViewerMenuValidation's
validate(_:in:) for the 2D viewer, and Window3DController's validateMenuItem(_:)
for the MPR, which has none of its own. An application double says which event is
handled and which window is key. It is checked that:

* with an editable text as the first responder of the key window, the menu
  leaves each of the keys, and the command does not run;
* with the image as the first responder, or a text that cannot be edited, the
  menu takes each key, once;
* the menu opened with the mouse, or walked with the keyboard, has the commands
  enabled while a text is edited;
* another command of the menu keeps its key while a text is edited;
* the content of the ROI Manager takes Command-Delete, before the menu, for its
  selected ROIs, unless a text is edited there or another window is key.

The validations of the orthogonal MPR, the curved MPR and the volume rendering,
which do not call the one of their class, are checked to ask the same rule
first. No app, no window on screen and no DICOM file are needed.

    python3 tests/test-text-editing-menu-keys.py
"""
import base64
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
COMMANDS = ('roiDeleteAll:', 'loadSerie:', 'loadPatient:')
RULE = 'if TextEditingMenuKeys.takeKey(of: item) { return false }'


def read(name):
    return (SOURCES / name).read_text(encoding='utf-8')


def declaration(source, signature):
    """From `signature` through its closing brace: none of these has a brace in a string or a comment."""
    at = source.index(signature)
    depth, index = 0, source.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(source[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


for name in ('OrthogonalMPRViewer.swift', 'CPRController.swift', 'VRController+Editing.swift'):
    body = declaration(read(name), 'func validateMenuItem(_ item: NSMenuItem) -> Bool').split('\n')
    if body[1].strip() != RULE:
        sys.exit(f'FAIL: the menu validation of {name} does not leave the keys of the text first')
if 'validateMenuItem' in read('MPRController.swift'):
    sys.exit('FAIL: the MPR validates its menu itself now: this test has to read it')

# The items of the three commands: action, tag, key and whether Shift goes with Command.
items = []
for item in ET.parse(ROOT / 'Horos/Resources/en.lproj/MainMenu.xib').iter('menuItem'):
    action = item.find('connections/action')
    if action is None or action.get('selector') not in COMMANDS:
        continue
    mask = item.find('modifierMask')
    modifiers = {'command'} if mask is None else {key for key in ('command', 'shift', 'option', 'control') if mask.get(key) == 'YES'}
    key = item.get('keyEquivalent')
    encoded = item.find("string[@key='keyEquivalent']")
    if key is None and encoded is not None:  # A control character: base64, without its padding.
        text = encoded.text.strip()
        key = base64.b64decode(text + '=' * (-len(text) % 4)).decode('utf-8')
    if 'command' not in modifiers or modifiers - {'command', 'shift'} or not key:
        sys.exit(f'FAIL: {item.get("title")} has another shortcut: this test and the rule have to know it')
    items.append((action.get('selector'), item.get('tag', '0'), ord(key), 'shift' in modifiers))
if sorted(action for action, *_ in items) != sorted(['roiDeleteAll:'] + ['loadSerie:', 'loadPatient:'] * 2):
    sys.exit(f'FAIL: the items of the main menu are not the five expected: {items}')

PROBE = r'''
import AppKit

func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); exit(1) } }

final class App: NSApplication {
    var handled: NSEvent?, key: NSWindow?
    override var currentEvent: NSEvent? { handled }
    override var keyWindow: NSWindow? { key }
}

final class Panel: NSPanel {
    var isKey = true
    override var isKeyWindow: Bool { isKey }
}

// What the validations read besides the rule.
struct ViewerMenuItemState {
    var isEnabled = true
    @MainActor func apply(to item: NSMenuItem, in viewer: ViewerController) {}
}
class Commands: NSObject, NSMenuItemValidation {
    var ran: [String] = []
    @objc func roiDeleteAll(_ sender: NSMenuItem) { ran.append("roiDeleteAll: \(sender.tag)") }
    @objc func loadSerie(_ sender: NSMenuItem) { ran.append("loadSerie: \(sender.tag)") }
    @objc func loadPatient(_ sender: NSMenuItem) { ran.append("loadPatient: \(sender.tag)") }
    @objc func roiRename(_ sender: NSMenuItem) { ran.append("roiRename: \(sender.tag)") }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { true }
}
@MainActor struct ViewerMenuValidation {
    func state(of item: NSMenuItem, in viewer: ViewerController) -> ViewerMenuItemState { ViewerMenuItemState() }
    @@VIEWER@@
}
final class ViewerController: Commands {
    override func validateMenuItem(_ item: NSMenuItem) -> Bool { ViewerMenuValidation().validate(item, in: self) }
}
enum ThreeDPresetMenus { static func checksItem(title: String, current: String?) -> Bool { false } }
enum ViewerPresetMenus { static func checksWLWWItem(title: String, current: String?) -> Bool { false } }
final class DCMPix: NSObject { var isRGB = false }
class Window3DController: Commands {
    var currentCLUTMenu: String?, currentOpacityMenu: String?, currentWLWWMenu: String?
    func pixList() -> NSMutableArray? { nil }
    @objc func applyCLUT(_ sender: Any?) {}
    @objc func applyOpacity(_ sender: Any?) {}
    override @@WINDOW3D@@
}
final class MPRController: Window3DController {}

@@MANAGER@@

@main @MainActor enum Probe {
    static func event(_ key: UInt32, shift: Bool = false, command: Bool = true) -> NSEvent {
        // As the keyboard sends it: a menu takes the key of a disabled item
        // when the event was made by NSEvent, and leaves it when it was not.
        var flags: CGEventFlags = command ? .maskCommand : []
        if shift { flags.insert(.maskShift) }
        if key >= 0xF700 { flags.formUnion([.maskSecondaryFn, .maskNumericPad]) }
        let code: CGKeyCode = [8: 51, 0xF701: 125, 0xF702: 123, 0xF703: 124][key] ?? 15
        let pressed = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        pressed.flags = flags
        return NSEvent(cgEvent: pressed)!
    }

    static func main() {
        let app = App.shared as! App
        let items: [(action: String, tag: Int, key: UInt32, shift: Bool)] = [@@ITEMS@@]
        let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        let field = NSTextField(string: "Lesion"), notes = NSTextView(), image = NSOutlineView()
        for view in [field, notes, image] as [NSView] { panel.contentView!.addSubview(view) }
        app.key = panel
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!

        for (name, target) in [("2D viewer", ViewerController()), ("MPR", MPRController())] as [(String, Commands)] {
            let menu = NSMenu()
            for item in items {
                let added = menu.addItem(withTitle: item.action, action: NSSelectorFromString(item.action), keyEquivalent: String(UnicodeScalar(item.key)!))
                added.keyEquivalentModifierMask = item.shift ? [.command, .shift] : .command
                added.tag = item.tag
                added.target = target
            }
            let rename = menu.addItem(withTitle: "Rename", action: #selector(Commands.roiRename(_:)), keyEquivalent: "r")
            rename.target = target

            func press(_ key: UInt32, shift: Bool = false) -> (taken: Bool, ran: [String]) {
                target.ran = []
                let pressed = event(key, shift: shift)
                app.handled = pressed
                return (menu.performKeyEquivalent(with: pressed), target.ran)
            }
            func focus(_ what: String) {
                notes.isEditable = what != "a text that cannot be edited"
                let view: NSView = what == "a field" ? field : what == "the image" ? image : notes
                check(panel.makeFirstResponder(view), "\(what) takes the focus")
            }

            for text in ["a field", "a text view"] {
                focus(text)
                for item in items {
                    let answer = press(item.key, shift: item.shift)
                    check(!answer.taken && answer.ran.isEmpty, "\(name): \(item.action) \(item.tag) ran while \(text) was edited: \(answer)")
                }
                let other = press(UInt32(UnicodeScalar("r").value))
                check(other.taken && other.ran == ["roiRename: 0"], "\(name): another command lost its key while \(text) was edited")
                for (how, handled) in [("with the mouse", click), ("with the arrows", event(0xF701, command: false))] {
                    app.handled = handled
                    menu.update()
                    check(menu.items.allSatisfy(\.isEnabled), "\(name): a command is disabled in the menu opened \(how) while \(text) is edited")
                }
            }
            for view in ["the image", "a text that cannot be edited"] {
                focus(view)
                for item in items {
                    let answer = press(item.key, shift: item.shift)
                    check(answer.taken && answer.ran == ["\(item.action) \(item.tag)"], "\(name): \(item.action) \(item.tag) with \(view) in focus: \(answer)")
                }
            }
        }

        // The ROI Manager.
        let content = ROIManagerContentView(frame: panel.contentView!.bounds)
        var deletions = 0
        content.deleteSelection = { deletions += 1 }
        panel.contentView = content
        notes.isEditable = true
        for view in [field, notes, image] as [NSView] { content.addSubview(view) }
        check(panel.makeFirstResponder(image), "the list takes the focus")
        check(panel.performKeyEquivalent(with: event(8)) && deletions == 1, "Command-Delete in the list of the ROI Manager does not delete the selected ROIs")
        check(!panel.performKeyEquivalent(with: event(0xF702)) && !panel.performKeyEquivalent(with: event(8, shift: true)) && deletions == 1,
              "the ROI Manager takes another key for Command-Delete")
        for text in [field, notes] as [NSView] {
            check(panel.makeFirstResponder(text), "the text takes the focus")
            _ = content.performKeyEquivalent(with: event(8))
            check(deletions == 1, "Command-Delete deletes the selected ROIs while a text of the ROI Manager is edited")
        }
        panel.makeFirstResponder(image)
        panel.isKey = false
        check(!content.performKeyEquivalent(with: event(8)) && deletions == 1, "the ROI Manager takes the Command-Delete of another window")
        print("ok: \(items.count) shortcuts of the main menu are the text's while it is edited, in the 2D viewer and the MPR")
    }
}
'''
probe = (PROBE.replace('@@VIEWER@@', declaration(read('ViewerMenuValidation.swift'), 'func validate(_ item: NSMenuItem, in viewer: ViewerController) -> Bool'))
         .replace('@@WINDOW3D@@', declaration(read('Window3DController.swift'), 'func validateMenuItem(_ item: NSMenuItem) -> Bool'))
         .replace('@@MANAGER@@', declaration(read('ROIManagerController.swift'), 'final class ROIManagerContentView: NSView'))
         .replace('@@ITEMS@@', ', '.join(f'("{action}", {tag}, {key:#x}, {str(shift).lower()})' for action, tag, key, shift in items)))
if not re.search(r'content\.deleteSelection = \{ \[weak self\] in self\?\.deleteROI\(nil\) \}', read('ROIManagerController.swift')):
    sys.exit('FAIL: the content of the ROI Manager does not delete the selected ROIs')

with tempfile.TemporaryDirectory(prefix='horos-text-menu-keys-') as folder:
    source = Path(folder) / 'Probe.swift'
    source.write_text(probe, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', str(source), str(SOURCES / 'TextEditingMenuKeys.swift'),
                            '-o', f'{folder}/probe'], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not compile:\n' + built.stderr[-4000:])
    ran = subprocess.run([f'{folder}/probe'], capture_output=True, text=True, timeout=60)
    print((ran.stdout + ran.stderr).strip())
    sys.exit(ran.returncode)
