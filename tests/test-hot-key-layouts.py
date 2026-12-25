#!/usr/bin/env python3
"""A one-key shortcut of the image views follows the key, whatever the layout.

The views looked the hot key up by the character typed: none was found in a
layout without Latin letters, and a dead key, as the tilde of the Brazilian
and the US International layouts, types no character at all. HotKeyMap
(IsiXImaging, tested in its module) looks up what was typed, then the dead
key's accent, then the key in a Latin layout; KeyboardLayoutKeys gives it the
last two. This compiles both and asks them with the layouts of the system,
taken by name without selecting any, and checks that the views use them and
that none of them returns on a dead key before that.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
from sources import source_text  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []

LOOKUP = 'DCMView.hotKeyMap?.key(typedBy: event)'
for name, lookups in (('DCMView+Keyboard', 2), ('VRView+Keyboard', 1)):
    if source_text(name).count(LOOKUP) != lookups:
        failures.append(f'{name}: the hot key is not looked up by the key as well as by the character')
# The views that take keys of their own before those two.
for name in ('DCMView+Keyboard', 'VRView+Keyboard', 'OrthogonalMPRView', 'EndoscopyMPRView', 'EndoscopyVRView', 'MPRDCMView',
             'CPRMPRDCMView', 'CPRStretchedView'):
    text = source_text(name)
    start = text.index('func keyDown(with')
    if re.search(r'\blength\b.*\breturn\b', text[start:text.index('\n    }\n', start)]):
        failures.append(f'{name}: -keyDown: drops a dead key, which may be a hot key')

CODE = r'''
import AppKit
import Carbon.HIToolbox
import IsiXImaging

@MainActor func layout(_ name: String) -> TISInputSource? {
    let query = [kTISPropertyInputSourceID as String: "com.apple.keylayout." + name] as CFDictionary
    return (TISCreateInputSourceList(query, true)?.takeRetainedValue() as? [TISInputSource])?.first
}

func press(_ keyCode: Int, _ typed: String) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                     characters: typed, charactersIgnoringModifiers: typed, isARepeat: false, keyCode: UInt16(keyCode))!
}

@main struct Probe {
    @MainActor static func main() {
        let map = HotKeyMap(actions: ["~": 0, "w": 13, "z": 15, "m": 14, "l": 18, "1": 2])
        var failed = false
        func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }
        guard let latin = layout("US") else { print("FAIL: no US layout"); exit(1) }
        func typed(_ key: Int, _ modifiers: NSEvent.ModifierFlags = [], _ source: TISInputSource) -> String? {
            KeyboardLayoutKeys.characters(keyCode: UInt16(key), modifiers: modifiers, in: source)
        }

        let keys = [("w", kVK_ANSI_W), ("z", kVK_ANSI_Z), ("m", kVK_ANSI_M), ("l", kVK_ANSI_L)]
        var scripts = 0
        for name in ["Russian", "Arabic", "2SetHangul", "Devanagari", "Greek", "Hebrew"] {
            guard let source = layout(name) else { print("note: no layout \(name) here"); continue }
            scripts += 1
            for (letter, key) in keys {
                let character = typed(key, [], source)
                // As the views looked it up: by the character alone, none for some keys.
                check(map.key(typed: character, withoutDeadKeys: nil, latin: nil) == nil,
                      "\(name): the key \(letter) is a hot key by its character, and proves nothing")
                check(map.key(typed: character, withoutDeadKeys: character, latin: typed(key, [], latin)) == letter,
                      "\(name): the key \(letter) is not its hot key")
            }
        }
        check(scripts >= 4, "only \(scripts) layouts without Latin letters")

        // The tilde of a dead key, found with one press.
        for name in ["Brazilian-Pro", "USInternational-PC"] {
            guard let source = layout(name) else { check(false, "no layout \(name)"); continue }
            let tildes = (0..<51).filter { key in
                [NSEvent.ModifierFlags(), .shift].contains { typed(key, $0, source).map(HotKeyMap.plainForm) == "~" }
            }
            check(!tildes.isEmpty, "\(name): no key gives the tilde alone")
            for key in tildes {
                let accent = typed(key, .shift, source) ?? ""
                print("\(name): key \(key) gives", accent.unicodeScalars.map { "U+" + String($0.value, radix: 16, uppercase: true) })
            }
        }
        // The modifiers are the layout's: Option and W types another character, no hot key.
        check(typed(kVK_ANSI_W, .shift, latin) == "W" && typed(kVK_ANSI_W, .option, latin) != "w", "the modifiers are not read")

        // The layouts active here answer an event.
        check(!(KeyboardLayoutKeys.latin(press(kVK_ANSI_W, "ц")) ?? "").isEmpty, "no Latin layout for an event")
        check(!(KeyboardLayoutKeys.withoutDeadKeys(press(kVK_ANSI_W, "ц")) ?? "").isEmpty, "no active layout for an event")
        check(map.key(typedBy: press(kVK_F5, "1")) == "1", "the character typed does not come first")
        exit(failed ? 1 : 0)
    }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-hot-key-layouts-') as folder:
    folder = Path(folder)
    input_rules = root / 'Modules/IsiXImaging/Sources/ViewInput'
    (folder / 'probe.swift').write_text(CODE)
    swiftc = ['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library']
    for command in (
            # The two files of IsiXImaging the lookup is in, as that module.
            [*swiftc, '-module-name', 'IsiXImaging', '-emit-module', '-emit-library', '-static', str(input_rules / 'HotKeyMap.swift'),
             str(input_rules / 'ViewerKeys.swift'), '-o', str(folder / 'libIsiXImaging.a'),
             '-emit-module-path', str(folder / 'IsiXImaging.swiftmodule')],
            [*swiftc, '-I', str(folder), '-L', str(folder), '-lIsiXImaging', str(root / 'Horos/Sources/KeyboardLayoutKeys.swift'),
             str(folder / 'probe.swift'), '-o', str(folder / 'probe')]):
        build = subprocess.run(command, capture_output=True, text=True, timeout=300)
        if build.returncode:
            raise SystemExit('FAIL: the probe does not compile\n' + build.stderr[-4000:])
    run = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
    print(run.stdout, end='')
    if run.returncode:
        failures.append('the lookup over the layouts of the system ' + run.stderr[-1000:])

if failures:
    raise SystemExit('\n'.join('FAIL: ' + failure for failure in failures))
print('PASS: the hot keys are found by the key in the layouts without Latin letters, and the tilde as a dead key')
