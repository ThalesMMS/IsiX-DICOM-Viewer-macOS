#!/usr/bin/env python3
"""The limits of the default PET window keep what follows a decimal comma.

The four fields of Preferences > PET (from and to, in percentages and in SUV)
had no formatter: they stored the text typed, and "2,5" was read as 2. The
formatter the pane gives them (PETWindowNumberFormatter, compiled as
OSIPETPreferencePane.swift has it) runs here on real text fields bound to the
user's defaults, in a region with a decimal comma and in one with a point:
what is typed is stored as the whole number, a text stored before is shown and
read whole, and what is not a number is said and not stored. The nib of every
language must bind the four fields as the pane looks for them.

    python3 tests/test-pet-window-decimal-comma.py [--without-the-formatter]

The option leaves the fields as the nibs have them: the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import harness_defaults  # noqa: E402  the harness's preferences stay in its own process
import isix_modules  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
pane = (ROOT / 'Preference Panes/OSIPETPreferencePane/OSIPETPreferencePane.swift').read_text(encoding='utf-8')
formatter = pane[pane.index('final class PETWindowNumberFormatter: Formatter {'):]
if 'if let view = mainWindow?.contentView { PETWindowNumberFormatter.install(in: view) }' not in pane:
    sys.exit('FAIL: the pane does not give its fields the formatter')

KEYS = ('PETWLWWFROM', 'PETWLWWTO', 'PETWLWWFROMSUV', 'PETWLWWTOSUV')
nibs = sorted(ROOT.glob('**/*.lproj/OSIPETPreferencePanePref.xib'))
if len(nibs) < 10:
    sys.exit(f'FAIL: {len(nibs)} nibs of the PET pane')
for nib in nibs:
    text = nib.read_text(encoding='utf-8')
    for key in KEYS:
        if text.count(f'name="value" keyPath="values.{key}"') != 1:
            sys.exit(f'FAIL: {nib.relative_to(ROOT)} does not bind a field to {key}')

PROGRAM = r'''
import AppKit
import IsiXImaging
import IsiXPreferences

FORMATTER

var failures = 0
@MainActor func check(_ value: Bool, _ message: String) { if !value { failures += 1; print("FAIL: \(Locale.current.identifier): " + message) } }

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let defaults = UserDefaults.standard, comma = Locale.current.decimalSeparator == ","
let keys = [ViewerPreferences.petWindowFrom, ViewerPreferences.petWindowTo, ViewerPreferences.petWindowFromSUV, ViewerPreferences.petWindowToSUV].map(\.name)
defaults.register(defaults: Dictionary(uniqueKeysWithValues: zip(keys, ["0", "100", "0", "6"])))
defaults.removePersistentDomain(forName: ProcessInfo.processInfo.processName)

let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: .titled, backing: .buffered, defer: false)
let box = NSBox(frame: window.contentView!.bounds)
window.contentView!.addSubview(box)
let fields = keys.enumerated().map { index, key in
    let field = NSTextField(frame: NSRect(x: 90 * index, y: 10, width: 80, height: 22))
    field.cell?.sendsActionOnEndEditing = true
    field.bind(.value, to: NSUserDefaultsController.shared, withKeyPath: "values." + key, options: nil)
    box.contentView!.addSubview(field)
    return field
}
/// The four limits as a PET series is opened with them.
@MainActor func limits() -> [Float] {
    let settings = WindowLevelSettings(preferences: defaults)
    return [settings.petWindowFrom, settings.petWindowTo, settings.petWindowFromSUV, settings.petWindowToSUV]
}
/// The texts of the alerts shown while `text` is typed in `field` and the field is left.
@MainActor func type(_ text: String, in field: NSTextField) -> [String] {
    var said: [String] = []
    func texts(_ view: NSView) -> [String] { (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap(texts) }
    let watch = Timer(timeInterval: 0.02, repeats: true) { _ in
        MainActor.assumeIsolated {
            if let alert = NSApp.modalWindow, let content = alert.contentView { said += texts(content); NSApp.abortModal() }
            if let sheet = window.attachedSheet, let content = sheet.contentView { said += texts(content); window.endSheet(sheet) }
        }
    }
    RunLoop.main.add(watch, forMode: .common)
    window.makeFirstResponder(field)
    guard let editor = field.currentEditor() as? NSTextView else { check(false, "the field is not edited"); return said }
    editor.selectAll(nil)
    editor.insertText(text, replacementRange: editor.selectedRange())
    let left = window.makeFirstResponder(nil)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    watch.invalidate()
    if !left { field.abortEditing(); window.makeFirstResponder(nil) }
    return said
}

// What was stored before: the texts registered, and one typed with a comma.
defaults.set("2,5", forKey: keys[3])
INSTALL
check(limits() == [0, 100, 0, 2.5], "a text stored with a comma opens the series on \(limits())")
check(fields.map(\.stringValue) == ["0", "100", "0", comma ? "2,5" : "2.5"], "the fields show \(fields.map(\.stringValue))")
for (index, field) in fields.enumerated() {
    for text in ["2.5", "0.8"] + (comma ? ["2,5", "0,8"] : []) {
        let said = type(text, in: field)
        let number = Float(text.replacingOccurrences(of: ",", with: "."))!
        check(limits()[index] == number && defaults.object(forKey: keys[index]) is NSNumber && said.isEmpty,
              "\(text) typed for \(keys[index]) is stored as \(String(describing: defaults.object(forKey: keys[index]))), and read as \(limits()[index]); \(said)")
        check(field.stringValue == text.replacingOccurrences(of: ".", with: comma ? "," : "."), "\(text) is shown as \(field.stringValue)")
    }
    let said = type("abc", in: field)
    check(limits()[index] == 0.8 && said.contains { $0.contains("This field must contain a numeric value.") }, "abc is stored for \(keys[index]), or not said: \(limits()[index]), \(said)")
}
print(failures == 0 ? "PASS: the limits of the default PET window are read whole in \(Locale.current.identifier)" : "\(failures) failure(s)")
defaults.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
exit(failures == 0 ? 0 : 1)
'''
install = '' if '--without-the-formatter' in sys.argv else 'PETWindowNumberFormatter.install(in: window.contentView!)'
with tempfile.TemporaryDirectory(prefix='horos-pet-window-') as tmp:
    folder = Path(tmp)
    flags = []
    for module in ('IsiXImaging', 'IsiXPreferences'):
        flags += [flag for flag in isix_modules.module_flags(module, folder / 'modules') if flag not in flags]
    (folder / 'main.swift').write_text(harness_defaults.SWIFT + PROGRAM.replace('FORMATTER', formatter).replace('INSTALL', install))
    # A name of its own: the preferences of the program are kept under it.
    program = folder / 'horos-pet-window-check'
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', str(folder / 'main.swift'), *flags, '-o', str(program)],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the formatter of the pane does not compile on its own:\n' + built.stderr[-4000:])
    # The separators the user of this Mac chose apart from the region are left out.
    results = [subprocess.run([str(program), '-AppleLocale', region, '-AppleICUNumberSymbols', '{}', '-AppleLanguages', '(en)'], timeout=60).returncode for region in ('pt_BR', 'en_US')]
sys.exit(1 if any(results) else 0)
