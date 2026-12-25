#!/usr/bin/env python3
"""The 3D position panel's buttons move the series as a drag towards them does.

Each pad of the panel is a picture of a plane with a button at each side. In
the sagittal mode the buttons above and below the second pad, the axial plane,
moved the series sideways, like the buttons beside it, while a drag up or down
in the same pad moved it front to back.

PositionPanelMove (IsiXImaging) is compiled as it is. The side of its pad each
button stands on is read from every language's 3DPosition.xib, and in the three
modes the move of the button is compared with that of a drag of one point to
that side, and with the axis and sign expected of the plane shown. The panel
and the pads are read for asking that type for their moves, and for the plane
each mode shows.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler

root = Path(__file__).resolve().parents[1]
failures = []

# (right, up) of each button from its pad: the same in every language.
sides = {}
for nib in sorted((root / 'Horos/Resources').glob('*.lproj/3DPosition.xib')):
    tree = ET.parse(nib).getroot()

    def middle(view):
        frame = view.find('rect[@key="frame"]')
        return [float(frame.get(a)) + float(frame.get(b)) / 2 for a, b in (('x', 'width'), ('y', 'height'))]

    pads = {int(view.get('tag', '0')): middle(view) for view in tree.iter('imageView')}
    found = {}
    for button in tree.iter('button'):
        if not any(action.get('selector') == 'changePosition:' for action in button.iter('action')):
            continue
        x, y = middle(button)
        pad = min(pads, key=lambda each: abs(pads[each][0] - x) + abs(pads[each][1] - y))
        right, up = x - pads[pad][0], y - pads[pad][1]
        side = (1 if right > 0 else -1, 0) if abs(right) > abs(up) else (0, 1 if up > 0 else -1)
        found[int(button.get('tag', '0'))] = (pad, *side)
    if sorted(found) != list(range(8)):
        failures.append(f'{nib.parent.name}: the panel has the buttons {sorted(found)}')
    elif sides and found != sides:
        failures.append(f'{nib.parent.name}: the buttons are not where the other languages have them')
    sides = sides or found

# The plane of each pad in each mode, and what goes across and up it: the
# origin goes against a move to the right along x or y, and with one upwards.
PLANES = {'AxialSmall.tif': (0, 1), 'CorSmall.tif': (0, 2), 'SagSmall.tif': (1, 2)}
panel = (root / 'Horos/Sources/ThreeDPositionController.swift').read_text(encoding='utf-8')
shown = re.findall(r'case (\d):\s*axialPan\?\.image = NSImage\(named: "(\w+\.tif)"\)\s*verticalPan\?\.image = NSImage\(named: "(\w+\.tif)"\)', panel)
if [int(mode) for mode, _, _ in shown] != [0, 1, 2]:
    sys.exit('FAIL: the planes the panel shows in each mode were not found')

driver = ['var failures = 0',
          '@MainActor func expect(_ move: [Float], _ expected: [Float], _ what: String) {',
          '    if move != expected { print("FAIL: \\(what) moves the series by \\(move), not \\(expected)"); failures += 1 }',
          '}']
for mode, *planes in shown:
    for tag, (pad, right, up) in sorted(sides.items()):
        across, along = PLANES[planes[pad]]
        expected = [0.0, 0.0, 0.0]
        expected[across] -= right / 2
        expected[along] += up / 2
        name = f'in mode {mode}, the button {tag}'
        driver.append(f'expect(PositionPanelMove.button({tag}, mode: {mode}), {expected}, "{name}")')
        driver.append(f'expect(PositionPanelMove.drag(right: {right}, up: {up}, mode: {mode}, pad: {pad}), {expected}, '
                      f'"a drag towards the button of {name[:9]}, tag {tag},")')
driver += ['expect(PositionPanelMove.button(9, mode: 0), [0, 0, 0], "no button")',
           'expect(PositionPanelMove.drag(right: 1, up: 1, mode: 7, pad: 0), [0, 0, 0], "a mode that does not exist")',
           'exit(failures == 0 ? 0 : 1)']

with tempfile.TemporaryDirectory(prefix='position-panel-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text('import Foundation\n' + '\n'.join(driver) + '\n')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6',
                            str(root / 'Modules/IsiXImaging/Sources/ViewerNavigation/PositionPanelMove.swift'),
                            str(folder / 'main.swift'), '-o', str(folder / 'driver')], capture_output=True, text=True, timeout=300)
    if built.returncode:
        sys.exit('FAIL: PositionPanelMove does not compile with its driver:\n' + built.stderr[-3000:])
    ran = subprocess.run([str(folder / 'driver')], capture_output=True, text=True, timeout=60)
    failures += [line[6:] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
    if ran.returncode and not ran.stdout:
        failures.append('the driver stopped: ' + ran.stderr[-1000:])

pad = (root / 'Horos/Sources/ThreeDPanView.swift').read_text(encoding='utf-8')
if 'PositionPanelMove.button(tag, mode:' not in panel:
    failures.append('the panel does not ask PositionPanelMove for the move of its buttons')
if 'PositionPanelMove.drag(right: Float(location.x - mouseDownPoint.x), up: Float(location.y - mouseDownPoint.y),' not in pad:
    failures.append('a pad does not ask PositionPanelMove for the move of a drag')

if failures:
    print('\n'.join('FAIL: ' + failure for failure in failures))
    sys.exit(1)
print('PASS: in the three modes each button of the 3D position panel moves the series as a drag to its side of the pad')
