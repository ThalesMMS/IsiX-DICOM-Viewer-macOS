#!/usr/bin/env python3
"""A fractional window survives the fields that show and read it, and so do the
digits of other scripts; a field without a number changes and saves nothing.

The sheets' own methods (ViewerWindowLevel.swift, Window3DController+WindowLevel.swift)
are compiled with stand-ins of their windows."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text
main = r'''import Foundation

// An ordinary window reads as an integer; nothing gains ".000".
assert(WindowLevelText.string(for: 400) == "400")
assert(WindowLevelText.string(for: -1024) == "-1024")
assert(WindowLevelText.string(for: 0) == "0")

// A fractional one keeps its digits, and only as many as it needs.
assert(WindowLevelText.string(for: 0.5) == "0.5")
assert(WindowLevelText.string(for: 1) == "1")
assert(WindowLevelText.string(for: 0.25) == "0.25")
assert(WindowLevelText.string(for: 0.0625) == "0.0625")
assert(WindowLevelText.string(for: -0.5) == "-0.5")
assert(WindowLevelText.string(for: 40.5) == "40.5")
// Beyond four decimals the field rounds rather than growing without limit.
assert(WindowLevelText.string(for: 0.00001) == "0.0000")
assert(WindowLevelText.string(for: Double.nan) == "0")
assert(WindowLevelText.string(for: Double.infinity) == "0")

// Round trip: what the sheet shows is what it reads back.
for value in [0.5, 1.0, 0.25, 400.0, -1024.0, 0.0625, 2047.5, -0.5] {
    let text = WindowLevelText.string(for: value)
    assert(WindowLevelText.value(from: text, fallback: -999) == value, text)
}

// Typing.
assert(WindowLevelText.value(from: "0.5", fallback: -1) == 0.5)
assert(WindowLevelText.value(from: "  40.5  ", fallback: -1) == 40.5)
assert(WindowLevelText.value(from: "0,5", fallback: -1) == 0.5)      // decimal comma
assert(WindowLevelText.value(from: "1.5,5", fallback: -1) == -1)     // not a number
assert(WindowLevelText.value(from: "", fallback: 7) == 7)
assert(WindowLevelText.value(from: "abc", fallback: 7) == 7)
assert(WindowLevelText.value(from: "-1024", fallback: 0) == -1024)

// The digits of the Arabic, Hindi and Japanese keyboards, and their signs.
for (text, value) in [("\u{664}\u{660}", 40), ("\u{96A}\u{966}", 40), ("\u{FF14}\u{FF10}", 40), ("\u{6F4}\u{6F0}", 40),
                      ("\u{FF0D}\u{FF16}\u{FF10}\u{FF10}", -600), ("\u{61C}-\u{666}\u{660}\u{660}", -600), ("\u{2212}40", -40),
                      ("\u{662}\u{66B}\u{665}", 2.5), ("\u{FF12}\u{FF0E}\u{FF15}", 2.5), ("\u{FF12}\u{FF0C}\u{FF15}", 2.5),
                      ("40", 40), ("2,5", 2.5), ("0.5", 0.5), ("200.5", 200.5), ("-1024", -1024)] {
    assert(WindowLevelText.value(from: text, fallback: -1) == value, text)
}
for text in ["", " ", "-", "40 HU", "\u{664}\u{660} HU", "\u{56DB}\u{5341}", "\u{BD}"] {
    assert(WindowLevelText.value(from: text, fallback: .nan).isNaN && WindowLevelText.width(from: text, fallback: .nan).isNaN, text)
}

// A width may be fractional but never zero. This is where the old
// intValue-then-guard path turned 0.5 into 1.
assert(WindowLevelText.width(from: "0.5", fallback: 1) == 0.5)
assert(WindowLevelText.width(from: "1", fallback: 99) == 1)
assert(WindowLevelText.width(from: "0", fallback: 99) == 1)
assert(WindowLevelText.width(from: "", fallback: 0) == 1)
assert(WindowLevelText.width(from: "abc", fallback: 0.5) == 0.5)

// The reported case: an image windowed at WL 0.5 / WW 1. Capturing it as a
// preset used to offer "0" and "1" and then apply 0 and 1 to the view.
let level = WindowLevelText.string(for: 0.5)
let width = WindowLevelText.string(for: 1)
assert(level == "0.5" && width == "1")
assert(WindowLevelText.value(from: level, fallback: 0) == 0.5)
assert(WindowLevelText.width(from: width, fallback: 1) == 1)

print("PASS: integers stay integers, fractions survive the round trip, commas parse, width is never zeroed")
'''

sources = {
    'Horos/Sources/ViewerController.m': ['AddCurrentWLWW', 'endNameWLWW'],
    'Horos/Sources/Window3DController.m': [
        'endNameWLWW', 'SetWLWW', 'endSetWLWW', 'updateSetWLWW'],
}
# The 2D viewer's preset-naming sheet is Swift now (ViewerWindowLevel.swift),
# checked with the other Swift sheets below.
if not re.search(r'^-\s*\(void\)\s*AddCurrentWLWW:', (((root / 'Horos/Sources/ViewerController.m').read_bytes()) if (root / 'Horos/Sources/ViewerController.m').exists() else b'').decode('latin1'), re.M):
    del sources['Horos/Sources/ViewerController.m']
# The 3D windows' sheets are Swift (Window3DController+WindowLevel.swift),
# checked with the other Swift sheets below.
window3d_swift = root / 'Horos/Sources/Window3DController+WindowLevel.swift'
if not (root / 'Horos/Sources/Window3DController.m').exists():
    del sources['Horos/Sources/Window3DController.m']
# No window field may go back to printing or reading the value as an integer.
for path, methods in sources.items():
    text = (root / path).read_bytes().decode('latin1')
    for method in methods:
        # Anchor on the declaration: -endSetWLWW: contains -SetWLWW: as a suffix.
        declaration = re.search(r'^-\s*\((?:void|IBAction)\)\s*' + method + r':', text, re.M)
        assert declaration, f'{path} has no -{method}:'
        start = declaration.start()
        body = text[start:text.index('\n}', start)]
        assert 'intValue' not in body, f'{path} {method} reads a window as an integer'
        for rounded in ('%0.f', '%.0f', '%d'):
            assert rounded not in body, f'{path} {method} prints a window rounded ({rounded})'
        assert 'HorosWindowLevelText' in body, f'{path} {method} does not use the shared field text'

# The 2D viewer's "Set WL/WW" sheet and its preset-naming sheet are Swift, in
# ViewerWindowLevel.swift, behind the viewer's selectors: each method is found
# by its declaration there.
VIEWER_WINDOW_LEVEL = {'SetWLWW': 'func openSetWindowSheet(', 'endSetWLWW': 'func endSetWindowSheet(',
                       'updateSetWLWW': 'func updateSetWindowSheet(', 'AddCurrentWLWW': 'func openPresetNamingSheet(',
                       'endNameWLWW': 'func endPresetNamingSheet('}
viewer_window_level = (root / 'Horos/Sources/ViewerWindowLevel.swift').read_text()
swift_methods = [(viewer_window_level, method) for method in ('SetWLWW', 'endSetWLWW', 'updateSetWLWW')]
if 'Horos/Sources/ViewerController.m' not in sources:
    swift_methods += [(viewer_window_level, method) for method in ('AddCurrentWLWW', 'endNameWLWW')]
if 'Horos/Sources/Window3DController.m' not in sources:
    swift_methods += [(window3d_swift.read_text(), method)
                      for method in ('endNameWLWW', 'SetWLWW', 'endSetWLWW', 'updateSetWLWW')]
# VRController is Swift: its -AddCurrentWLWW: is in VRController+ColourTables.swift.
# (MPR2DController.mm and VRControllerVPRO.mm had it too, and no target compiled them.)
swift_methods.append(((root / 'Horos/Sources/VRController+ColourTables.swift').read_text(), 'AddCurrentWLWW'))
for swift, method in swift_methods:
    if swift is viewer_window_level:
        start = swift.index('    ' + VIEWER_WINDOW_LEVEL[method])
    else:
        start = swift.index('    @objc(%s:)\n' % method)
    body = swift[start:swift.index('\n    }\n', start)]
    assert 'intValue' not in body and 'Int(' not in body, f'ViewerController {method} reads a window as an integer'
    for rounded in ('%0.f', '%.0f', '%d'):
        assert rounded not in body, f'ViewerController {method} prints a window rounded ({rounded})'
    assert 'WindowLevelText.' in body, f'ViewerController {method} does not use the shared field text'

# The main menu's Set WL/WW manually opened the preset-naming sheet, so setting
# a window without saving a preset was reachable only from the viewer's pop-up.
# The main menu is built in Swift by ApplicationMenus.swift (by AppController
# before it); the menu item is read in its Swift spelling.
application_menus = root / 'Horos/Sources/ApplicationMenus.swift'
menu = application_menus.read_text(encoding='utf-8') if application_menus.exists() else source_text('AppController')
item = menu.index('NSLocalizedString("Set WL/WW manually"')
assert 'action: NSSelectorFromString("SetWLWW:")' in menu[item:item + 160], (
    'Set WL/WW manually must open the manual sheet, not the preset sheet')



def method(swift, declaration):
    start = swift.index('    ' + declaration)
    return swift[start:swift.index('\n    }\n', start) + 7]


window3d = window3d_swift.read_text()
sheets = r'''import AppKit

struct Range { var from: Float, to: Float }
enum WindowLevel {
    static func range(level: Float, width: Float) -> Range { Range(from: level - width / 2, to: level + width / 2) }
    static func window(from: Float, to: Float) -> (level: Float, width: Float) { ((from + to) / 2, to - from) }
}
enum ThreeDWindowLevelSheet {
    static func range(level: Float, width: Float) -> Range { WindowLevel.range(level: level, width: width) }
    static func levelAndWidth(from: Float, to: Float) -> (level: Float, width: Float) { WindowLevel.window(from: from, to: to) }
}
enum IsiXPreferences { struct WindowLevelPreset { var level: Float, width: Float } }
enum ViewerSender { static func tag(_ sender: Any?) -> Int { sender as? Int ?? 0 } }
@MainActor final class Sheet {
    var closed = 0
    func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse) { closed += 1 }
}
@MainActor final class Presets {
    var entries: [String]? = []
    func set(_ preset: IsiXPreferences.WindowLevelPreset, named name: String) { entries?.append("\(name) \(preset.level) \(preset.width)") }
    func write(to store: Int) {}
}
@MainActor final class ImageView {
    var window: [Float] = []
    func setWLWW(_ level: Float, _ width: Float) { window = [level, width] }
}
extension Notification.Name { static let OsirixUpdateWLWWMenu = Notification.Name("menu") }
@MainActor final class Menus { func announce(_ name: Notification.Name, current: String?, presetsChanged: Bool) {} }
@MainActor final class Viewer {
    let horos_wl: NSTextField? = NSTextField(), horos_ww: NSTextField? = NSTextField(), horos_newName: NSTextField? = NSTextField()
    let horos_wlset: NSTextField? = NSTextField(), horos_wwset: NSTextField? = NSTextField()
    let horos_fromset: NSTextField? = NSTextField(), horos_toset: NSTextField? = NSTextField()
    let horos_addWLWWWindow: Sheet? = Sheet(), horos_imageView: ImageView? = ImageView()
    var horos_curWLWWMenu: String?
}

@MainActor final class Sheets2D {
    let viewer = Viewer(), storedPresets = Presets(), menus = Menus(), preferences = 0
''' + method(viewer_window_level, 'func updateSetWindowSheet(') + method(viewer_window_level, 'func endPresetNamingSheet(') + r'''}

@MainActor final class Sheets3D {
    struct Graph { let preferences = 0 }
    let windowLevelPresets = Presets(), processGraph = Graph(), view = ImageView()
    let wlOutlet: NSTextField? = NSTextField(), wwOutlet: NSTextField? = NSTextField(), newNameOutlet: NSTextField? = NSTextField()
    let wlsetOutlet: NSTextField? = NSTextField(), wwsetOutlet: NSTextField? = NSTextField()
    let fromsetOutlet: NSTextField? = NSTextField(), tosetOutlet: NSTextField? = NSTextField()
    let addWLWWWindowOutlet: Sheet? = Sheet()
    var currentWLWWMenu: String?
    func setWLWW(_ level: Float, _ width: Float) { view.setWLWW(level, width) }
    func announceWindowLevelName() {}
''' + method(window3d, 'func updateSetWLWW(') + method(window3d, 'func endNameWLWW(') + r'''}

@MainActor func check(_ sheet: String, set: [NSTextField?], name: [NSTextField?], view: ImageView, presets: Presets, naming: Sheet,
                      update: (Int) -> Void, end: (Int) -> Void) {
    func type(_ fields: [NSTextField?], _ texts: [String]) { for (field, text) in zip(fields, texts) { field!.stringValue = text } }
    func expect(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL: \(sheet): \(message)"); exit(1) }
    }
    type(set, ["\u{664}\u{660}", "\u{664}\u{660}\u{660}", "", ""]); update(0)
    expect(view.window == [40, 400] && set[2]!.stringValue == "-160" && set[3]!.stringValue == "240", "Arabic digits set \(view.window)")
    for texts in [["", "400"], ["40", "400 HU"], ["abc", ""]] {
        type(set, texts); update(0)
        expect(view.window == [40, 400], "\(texts) changed the window to \(view.window)")
    }
    type(set, ["40", "400", "", "300"]); update(1)
    expect(view.window == [40, 400] && set[0]!.stringValue == "40", "a range without a number changed the window to \(view.window)")
    set[2]!.stringValue = "\u{FF0D}\u{FF11}\u{FF10}\u{FF10}"; update(1)
    expect(view.window == [100, 400], "a full-width range set \(view.window)")

    type(name, ["40", "", "Mine"]); end(1)
    expect(presets.entries == [] && naming.closed == 0 && view.window == [100, 400], "a preset without a width was saved: \(presets.entries!)")
    end(0)
    expect(presets.entries == [] && naming.closed == 1, "Cancel did not close the sheet")
    type(name, ["\u{96A}\u{966}", "\u{96A}\u{966}\u{966}"]); end(1)
    expect(presets.entries == ["Mine 40.0 400.0"] && naming.closed == 2, "Hindi digits saved \(presets.entries!)")
}

@main struct Check {
    @MainActor static func main() {
        let flat = Sheets2D(), viewer = flat.viewer, volume = Sheets3D()
        check("2D viewer", set: [viewer.horos_wlset, viewer.horos_wwset, viewer.horos_fromset, viewer.horos_toset],
              name: [viewer.horos_wl, viewer.horos_ww, viewer.horos_newName], view: viewer.horos_imageView!, presets: flat.storedPresets,
              naming: viewer.horos_addWLWWWindow!, update: flat.updateSetWindowSheet, end: flat.endPresetNamingSheet)
        check("3D windows", set: [volume.wlsetOutlet, volume.wwsetOutlet, volume.fromsetOutlet, volume.tosetOutlet],
              name: [volume.wlOutlet, volume.wwOutlet, volume.newNameOutlet], view: volume.view, presets: volume.windowLevelPresets,
              naming: volume.addWLWWWindowOutlet!, update: volume.updateSetWLWW, end: volume.endNameWLWW)
        print("PASS: the sheets read the digits of other scripts, and a field without a number changes no window and saves no preset")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-window-level-text-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(main)
    subprocess.run(['swiftc', str(root / 'Horos/Sources/WindowLevelText.swift'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    subprocess.run([str(p / 'test')], check=True)
    (p / 'Sheets.swift').write_text(sheets)
    subprocess.run(['swiftc', '-parse-as-library', str(root / 'Horos/Sources/WindowLevelText.swift'),
                    str(p / 'Sheets.swift'), '-o', str(p / 'sheets')], check=True)
    subprocess.run([str(p / 'sheets')], check=True)
