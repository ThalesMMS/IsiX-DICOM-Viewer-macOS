#!/usr/bin/env python3
"""The endoscopy's 2D WL/WW item and synchronous Path Assistant.

1. The toolbar item of the MPR (2D) WL/WW view set usesItemFromMenu on the 3D
   popup, the VR controller's, and never on its own, wlww2DPopup. Each item
   now has the title of its own popup shown (PresetPullDownTitle.show(on:),
   which tells the cell what to draw: the menu's item, or the name cut in the
   middle when it does not fit).
2. A path found by the solver is drawn and followed. Failure to build the
   distance map must leave the camera alone without sleeping on the main thread.

`<git revision>` as an optional argument reads the sources from that revision:
that is the negative control.
"""
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
failures = []


def read(name):
    if revision is None:
        return sources.source_text(name)
    return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:Horos/Sources/{name}.swift'],
                                   stderr=subprocess.DEVNULL).decode('utf-8')


def code(text):
    """Without comments, so that what they recall is not taken for code."""
    return '\n'.join(line.split('//')[0] for line in text.split('\n'))


def block(text, signature):
    at = text.find(signature)
    if at < 0:
        return ''
    opening = text.index('{', at)
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[opening:index + 1]
    return ''


viewer = code(read('EndoscopyViewer'))

# 1. The 2D WL/WW item.
item_2d = block(viewer, 'itemIdent.rawValue == WLWW2DToolbarItemIdentifier {')
item_3d = block(viewer, 'itemIdent.rawValue == WLWW3DToolbarItemIdentifier {')
if not item_2d or not item_3d:
    failures.append('the WLWW2D or WLWW3D toolbar item is missing')
if 'PresetPullDownTitle.show(on: wlww2DPopup)' not in item_2d:
    failures.append('the WLWW2D item does not have the title of the 2D popup shown')
if 'vrController?.wlwwPopup()' in item_2d:
    failures.append('the WLWW2D item changes the 3D popup')
if 'PresetPullDownTitle.show(on: vrController?.wlwwPopup())' not in item_3d:
    failures.append('the WLWW3D item no longer has the title of the 3D popup shown')

# 2. Both path commands wait only for the synchronous calculation itself.
point_b = block(viewer, 'public dynamic func pathAssistantSetPointB(_ sender: Any!) {')
if not point_b:
    failures.append('-pathAssistantSetPointB: is missing')
forward = block(viewer, 'public dynamic func flyThruAssistantGoForward(_ note: Notification?)')
for command, solver in [(point_b, 'createCenterline('), (forward, 'caculateNextPosition(')]:
    if command.count(solver) != 1 or 'sleep(' in command:
        failures.append('the synchronous path solver must run once per command')
    failure = block(command, 'if err == ERROR_DISTTRANSNOTFINISH {')
    if 'Path Assistant failed to initialize!' not in failure or 'return' not in failure:
        failures.append('missing distance map must report failure and return')
success = block(point_b, 'if err == 0 {')
if not success:
    failures.append('missing successful path handling')
else:
    for needed, what in [('self.updateCenterlineInMPRViews()', 'draw the path in the MPR views'),
                         ('self.setCameraPosition(cpos, focalPoint: fpos)', 'move the camera to the path')]:
        if needed not in success:
            failures.append(f'a path found does not {what}')
    # Before the search, whatever it answers.
    if not -1 < point_b.find('centerline?.removeAllObjects()') < point_b.find('flyAssistantPositionIndex = 0') < point_b.find('createCenterline('):
        failures.append('a search does not start the fly-through at its path')
    if 'Path Assistant can not find a path from A to B.' not in point_b:
        failures.append('missing alert when no path is found')

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)

print('PASS: the 2D WL/WW item sets its own popup and the path commands do not sleep')
