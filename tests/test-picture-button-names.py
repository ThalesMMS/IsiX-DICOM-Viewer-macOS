#!/usr/bin/env python3
"""Every button of the 2D, VR, MPR and CPR viewers that shows only a picture has a name for VoiceOver.

The four nibs are compiled with ibtool and loaded in a small application whose
resources have an image for each picture they name. Each view of the nib goes
through ToolbarPolicy.prepare in a toolbar item, as the viewers do with their
views, and the presets panel of the VR window through PictureButtonNames, as
its controller does. Then every NSButton and matrix cell of the nib with a
picture of the application and no text must answer an accessibility label.
The pictures of AppKit (NS...) have a description of their own.

Checked besides: the names of the controls that had neither a name nor a
tooltip, that those without a tooltip have one, and that each toolbar delegate
and the presets panel do go through these two calls.
"""
from pathlib import Path
import json
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
if shutil.which('xcrun') is None:
    sys.stderr.write('SKIP: needs xcrun (Xcode command line tools)\n')
    sys.exit(2)

# The view of the nib, by its label in the nib, with the title and the tooltip
# of its toolbar item; then each control by its picture: its name, its tooltip.
EXPECTED = {
    'Viewer': {('Patient', 'Patient', 'Next/Previous Patient'): {'Next': ('Next Patient', 'Next Patient'), 'Prev': ('Previous Patient', 'Previous Patient')},
               ('Orientation', 'Orientation', None): {'AxialSmall': ('Axial View', 'Axial View'), 'CorSmall': ('Coronal View', 'Coronal View'),
                                                      'SagSmall': ('Sagittal View', 'Sagittal View')},
               ('propagate', 'Propagate', 'Propagate settings'): {'Propagate': ('Propagate', None)},
               ('Tools', 'Mouse button function', None): {'WLWW': ('Window Level / Window Width', None), 'Move': ('Move', None), 'Zoom': ('Zoom', None),
                                                          'Rotate': ('Rotate', None), 'Stack': ('Scroll', None), 'Length': ('ROI', None)},
               ('Series', 'Series', 'Next/Previous Series'): {'Next': ('Next Series (Apple + right arrow)',) * 2, 'Prev': ('Previous Series (Apple + left arrow)',) * 2}},
    'VR': {('Orientation', 'Orientations', 'Orientations'): {'AxialSmall': ('Axial View', 'Axial View'), 'CorSmall': ('Coronal View', 'Coronal View'),
                                                             'SagSmall': ('Left Sagittal View', 'Left Sagittal View'),
                                                             'SagSmallOpposite': ('Right Sagittal View', 'Right Sagittal View')},
           ('Tools', 'Mouse button function', None): {'3DRotateCamera': ('Rotate the camera', None), 'Point': ('3D Point', '3D Point')},
           ('presetsPanel', None, None): {'HUDLeftArrowButtonNeutral': ('Previous page', 'Previous page'), 'HUDRightArrowButtonNeutral': ('Next page', 'Next page')}},
    'MPR': {('tb Tools', 'Tools', None): {'3DRotateCamera': ('ROI', None), 'Length': ('Length', 'Length')}, ('tb Sync Zoom', 'Sync Zoom', None): {'Propagate': ('Sync Zoom', 'Sync Zoom')}},
    'CPR': {('tb Tools', 'Tools', None): {'3DRotateCamera': ('ROI', None), 'Length': ('Length', 'Length'), 'curvedROI': ('Curved Path', 'Curved Path')},
            ('tb Sync Zoom', 'Sync Zoom', None): {'Propagate': ('Sync Zoom', 'Sync Zoom')},
            ('tbPathAssistant', 'Path Assistant', 'Help of the assistant'): {'PathAssistant': ('Path Assistant', None)}},
}

PROBE = r'''
import AppKit

/// Stands for the window controller.
final class Owner: NSObject {}

/// The controls with a picture of the application and no text, looked for here and not as the names are given.
@MainActor func pictures(in view: NSView) -> [(picture: String, label: String?, tip: String?)] {
    func picture(_ cell: NSCell?) -> String? {
        guard let cell = cell as? NSButtonCell, !(cell is NSPopUpButtonCell), cell.imagePosition == .imageOnly || cell.title.isEmpty else { return nil }
        return cell.image?.name().flatMap { $0.hasPrefix("NS") ? nil : $0 }
    }
    if let matrix = view as? NSMatrix {
        return matrix.cells.compactMap { cell in picture(cell).map { ($0, cell.accessibilityLabel(), matrix.toolTip(for: cell)) } }
    }
    if let button = view as? NSButton { return picture(button.cell).map { [($0, button.accessibilityLabel(), button.toolTip)] } ?? [] }
    return view.subviews.flatMap(pictures)
}

@main struct Probe {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let items = try JSONSerialization.jsonObject(with: Data(CommandLine.arguments[1].utf8)) as! [String: [[String?]]]
        var report: [String: Any] = [:]
        for (nib, titles) in items {
            let owner = Owner()
            var objects: NSArray?
            guard NSNib(nibNamed: nib, bundle: .main)?.instantiate(withOwner: owner, topLevelObjects: &objects) == true, let objects else { fatalError(nib) }
            var views: [(name: String, view: NSView)] = objects.compactMap { ($0 as? NSView).map { ($0.identifier?.rawValue ?? "", $0) } }
            views += objects.compactMap { ($0 as? NSWindow)?.contentView }.map { ($0.window?.identifier?.rawValue ?? "window", $0) }
            func seen() -> [[String: Any]] {
                views.flatMap { entry in
                    pictures(in: entry.view).map { ["view": entry.name, "picture": $0.picture, "label": $0.label ?? "", "tip": $0.tip ?? ""] }
                }
            }
            let before = seen()
            for (name, view) in views where !["presetsPanel", "window"].contains(name) {
                let item = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier(name))
                let given = titles.first { $0[0] == name }
                item.label = (given?[1]) ?? name
                item.toolTip = given?[2]
                item.view = view
                ToolbarPolicy.prepare(item)
            }
            PictureButtonNames.name(in: views.first { $0.name == "presetsPanel" }?.view)
            report[nib] = ["before": before, "after": seen()]
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self))
    }
}
'''

failures = []
with tempfile.TemporaryDirectory(prefix='picture-button-names-') as folder:
    contents = Path(folder) / 'Probe.app/Contents'
    resources = contents / 'Resources'
    resources.mkdir(parents=True)
    (contents / 'MacOS').mkdir()
    (contents / 'Info.plist').write_text('<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key>'
                                         '<string>test.picture-button-names</string><key>CFBundleExecutable</key><string>Probe</string></dict></plist>')
    # One pixel stands for each picture: only the names count.
    picture = next((root / 'Horos/Resources').rglob('*.png'))
    for nib in EXPECTED:
        text = (root / f'Horos/Resources/en.lproj/{nib}.xib').read_text(encoding='utf-8')
        for image in re.findall(r'<image name="([^"]+)"', text):
            if not image.startswith('NS'):
                shutil.copy(picture, resources / (image if '.' in image else f'{image}.png'))
        # The label of a view in the nib is not in the compiled one: it goes in as its identifier.
        text = re.sub(r'(\n        <(?:customView|box) (?:(?! identifier=)[^>])*?)userLabel="([^"]*)"', r'\1userLabel="\2" identifier="\2"', text)
        panel = re.search(r'<outlet property="presetsPanel" destination="([^"]+)"', text)
        if panel:
            text = re.sub(r'(<window (?:(?! identifier=)[^>])*? )(id="%s")' % re.escape(panel.group(1)), r'\1identifier="presetsPanel" \2', text)
        # The bindings read keys of the controllers, and the custom classes are the application's: neither is here.
        text = re.sub(r' customClass="[^"]*"', '', text)
        text = re.sub(r'<binding [^>]*/>|<binding [^>]*[^/]>.*?</binding>', '', text, flags=re.S)
        tagged = Path(folder) / f'{nib}.xib'
        tagged.write_text(text, encoding='utf-8')
        built = subprocess.run(['xcrun', 'ibtool', '--compile', str(resources / f'{nib}.nib'), str(tagged)], capture_output=True, text=True, timeout=300)
        if built.returncode:
            sys.exit(f'FAIL: {nib}.xib does not compile\n{built.stdout[-800:]}{built.stderr[-800:]}')
    program = Path(folder) / 'Probe.swift'
    program.write_text(PROBE)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                            *(str(sources / name) for name in ('ToolbarPolicy.swift', 'ToolbarImage.swift', 'ToolbarMenuBridge.swift')),
                            str(program), '-o', str(contents / 'MacOS/Probe')], capture_output=True, text=True, timeout=600)
    if built.returncode:
        sys.exit('FAIL: the names do not compile\n' + '\n'.join(line for line in built.stderr.splitlines() if 'error:' in line)[-3000:])
    ran = subprocess.run([str(contents / 'MacOS/Probe'), json.dumps({nib: [list(view) for view in views] for nib, views in EXPECTED.items()})],
                         capture_output=True, text=True, timeout=120)
    if ran.returncode:
        sys.exit(f'FAIL: the probe exited {ran.returncode}: {ran.stderr[-2000:]}')
    report = json.loads(ran.stdout.splitlines()[-1])

for nib, views in EXPECTED.items():
    before, after = report[nib]['before'], report[nib]['after']
    if not before or any(control['label'] for control in before):
        failures.append(f'{nib}: the nib gives {before}, and this test needs a new look')
    for control in after:
        if not control['label']:
            failures.append(f'{nib}: a button of {control["view"]} shows only the picture {control["picture"]} and has no accessibility label')
    for (view, _, _), controls in views.items():
        for picture, (label, tip) in controls.items():
            found = [(control['label'], control['tip'] or None) for control in after if control['view'] == view and control['picture'] == picture]
            if found != [(label, tip)]:
                failures.append(f'{nib}: {picture} of {view} is {found}, not {(label, tip)}')

# Where the application names them: every toolbar item, and the presets panel once it is shown.
for name in ('ViewerToolbarItemFactory', 'VRController+Toolbar', 'MPRController', 'CPRController'):
    if 'ToolbarPolicy.prepare(toolbarItem)' not in (sources / f'{name}.swift').read_text(encoding='utf-8'):
        failures.append(f'{name}.swift does not prepare its toolbar items, whose buttons then have no name')
if 'PictureButtonNames.name(in: presetsPanel?.contentView)' not in (sources / 'VRController+Presets.swift').read_text(encoding='utf-8'):
    failures.append('the page buttons of the 3D presets are not named')

for failure in failures:
    print('FAIL: ' + failure)
if failures:
    sys.exit(1)
print(f'PASS: the {sum(len(report[nib]["after"]) for nib in EXPECTED)} buttons and cells of the four viewers that show only a picture have a name')
