#!/usr/bin/env python3
"""A preview of the 3D Presets panel shows the opacity of its preset, not that of the one before.

A preview is a slot of the panel: it shows a preset after another as the group
or the page changes. A preset with the linear opacity table, which has no
points and is not stored, left the preview the table of the preset before it,
and so did one whose table was deleted since. The window kept its former table
for a deleted one too.

-load3DSettingsDictionary:forPreview: and -applyOpacityString: are compiled as
VRController has them, with stand-ins of the view and of the window, over the
stored tables of the preferences module, and given two presets of the
application in turn.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

import isix_modules

root = Path(__file__).resolve().parents[1]
src = root / 'Horos/Sources'


def method(file, signature, needed=True):
    text = (src / file).read_text(encoding='utf-8')
    start = text.find(signature)
    if start < 0:
        if needed:
            sys.exit(f'FAIL: {file} has no {signature}')
        return ''
    return text[start:text.index('\n    }\n', start) + 7]


presets = 'VRController+Presets.swift'
tables = 'VRController+ColourTables.swift'
window = (method(presets, 'public final func load3DSettingsDictionary(')
          + method(presets, 'private func number(') + method(presets, 'private func flag(') + method(presets, 'private func text(')
          + method(tables, 'final func floatValue(')
          + method(tables, 'public override func applyOpacityString(').replace('public override ', '', 1)
          + method(tables, 'final func opacityTable(', needed=False))

DRIVER = r'''
import AppKit
import IsiXPreferences

extension Notification.Name { static let OsirixUpdateOpacityMenu = Notification.Name("opacity menu") }
enum RestrictedUnarchiver {
    static func legacyCLUT(atPath path: String) -> NSDictionary? { nil }
    static func plistCLUT(atPath path: String) -> NSDictionary? { nil }
    static func plistCLUT(curves: Any?, colors: Any?, source: String) -> NSDictionary? {
        ["curves": NSMutableArray(object: "a curve"), "colors": NSMutableArray(object: "a colour")]
    }
}
/// A volume view: it keeps its opacity table until it is given another, as VRView does.
final class VRPresetPreview {
    var opacity: [String] = ["the one before"], drawn: [String] = [], curves: NSDictionary?, needsDisplay = false
    func setCLUT(_ red: UnsafeMutablePointer<UInt8>?, _ green: UnsafeMutablePointer<UInt8>?, _ blue: UnsafeMutablePointer<UInt8>?) { curves = nil }
    func setOpacity(_ points: [Any]!) { opacity = points as? [String] ?? [] }
    func setWLWW(_ level: Float, _ width: Float) { drawn = opacity }
    func setAdvancedCLUT(_ clut: NSMutableDictionary!, lowResolution: Bool) { curves = clut }
    func getShadingValues(_ a: inout Float, _ d: inout Float, _ s: inout Float, _ p: inout Float) {}
    func setShadingValues(_ a: Float, _ d: Float, _ s: Float, _ p: Float) {}
    func shading() -> Int { 0 }
    func activateShading(_ on: Bool) {}
    func changeColor(with color: NSColor!) {}
}
struct Graph { let preferences: any PreferenceStore = MemoryPreferences() }
struct Database { func clutsDirPath() -> String? { "/nowhere" } }
struct Browser { let database: Database? = Database() }
final class VRController {
    let processGraph = Graph(), browserWindowGraph: Browser? = Browser(), vrView: VRPresetPreview? = VRPresetPreview()
    var horos_curOpacityMenu: String?
    let popup: NSPopUpButton = { let popup = NSPopUpButton(); popup.addItem(withTitle: "none"); return popup }()
    func opacityPopup() -> NSPopUpButton! { popup }
    var colourTablePresets: PresetTable<ColourTablePreset> { PresetTable(ImagePresetPreferences.colourTables, in: processGraph.preferences) }
    var opacityTablePresets: PresetTable<IsiXPreferences.OpacityTablePreset> {
        PresetTable(ImagePresetPreferences.opacityTables, in: processGraph.preferences)
    }
WINDOW
}

var failures: [String] = []
func check(_ condition: Bool, _ what: String) { if !condition { failures.append(what) } }

let controller = VRController(), preview = VRPresetPreview()
var stored = controller.opacityTablePresets
for (name, points) in [("Logarithmic Inverse Table", ["1", "2"]), ("Mine", ["3"])] { stored.set(.init(storedPoints: points), named: name) }
stored.write(to: controller.processGraph.preferences)

// Red on White has the logarithmic inverse table and Mid Contrast the linear one, both in the third slot of their groups.
let bundled = CommandLine.arguments.dropFirst().map { NSDictionary(contentsOfFile: $0)! }
func drawn(_ preset: NSDictionary) -> [String] {
    controller.load3DSettingsDictionary(preset, for: preview)
    return preview.drawn
}
check(drawn(bundled[1]) == [], "Mid Contrast first: \(preview.drawn)")
check(drawn(bundled[0]) == ["1", "2"], "Red on White: \(preview.drawn)")
check(drawn(bundled[1]) == [], "Mid Contrast has the opacity of Red on White, the preset shown before: \(preview.drawn)")
for name in ["Lineare Tabelle", "Deleted since", nil] as [String?] {
    _ = drawn(bundled[0])
    let preset = NSMutableDictionary(dictionary: bundled[1])
    preset["opacity"] = name
    check(drawn(preset) == [], "the table \(name ?? "(none)"): \(preview.drawn)")
}
check(drawn(["opacity": "Mine"]) == ["3"], "a table of the user's: \(preview.drawn)")
// A 16-bit CLUT has its own opacity.
controller.load3DSettingsDictionary(["advancedCLUT": true, "CLUT": "16-bit CLUT", "opacity": "Linear Table"], for: preview)
check(preview.curves?["curves"] != nil && preview.opacity == ["3"], "a 16-bit CLUT: \(preview.opacity)")

// The window draws the same, and its menu names what it draws.
for (name, points, title) in [("Mine", ["3"], "Mine"), ("Linear Table", [], "Linear Table"), ("Mine", ["3"], "Mine"),
                              ("Deleted since", [], "Linear Table"), ("Logarithmic Inverse Table", ["1", "2"], "Logarithmic Inverse Table")] {
    controller.applyOpacityString(name)
    check(controller.vrView!.opacity == points && controller.horos_curOpacityMenu == title && controller.popup.itemTitle(at: 0) == title,
          "\(name) applied: \(controller.vrView!.opacity) as \(controller.horos_curOpacityMenu ?? "(none)")")
}
controller.applyOpacityString(nil)
check(controller.vrView!.opacity == ["1", "2"], "no name leaves the window's table")

for failure in failures { print("FAIL: " + failure) }
if !failures.isEmpty { exit(1) }
print("PASS: a preview and the window draw the opacity table of the preset, the linear one for its name or a table deleted since")
'''

folder = root / 'Horos/Resources/3DPRESETS'
files = [next(folder.rglob(f'{name}.plist'), None) for name in ('Red on White', 'Mid Contrast')]
if None in files:
    sys.exit('FAIL: the presets of the application were not found')
with tempfile.TemporaryDirectory(prefix='vr-preview-opacity-') as work:
    work = Path(work)
    (work / 'main.swift').write_text(DRIVER.replace('WINDOW\n', window), encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(src / 'AnyLanguage.swift'), str(work / 'main.swift'),
                    *isix_modules.module_flags('IsiXPreferences', work / 'modules'), '-o', str(work / 'probe')], check=True)
    sys.exit(subprocess.run([str(work / 'probe'), *map(str, files)], timeout=120).returncode)
