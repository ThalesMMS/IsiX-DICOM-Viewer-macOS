#!/usr/bin/env python3
"""The custom annotations pane announces each change of its layout controller.

Its nib binds an object controller to selection.layoutController.selectedAnnotation
of the pane. The binding observes the controller there when it is made; a
controller put in its place without willChangeValue/didChangeValue for
"layoutController" is one it never observed, and when the binding lets go of it,
Foundation raises "Cannot remove an observer ... because it is not registered".

Every assignment of the pane's stored controller must therefore sit between the
two notifications, as long as a nib of the pane binds that key path.
"""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
PANE = ROOT / 'Preference Panes/OSICustomImageAnnotations'
SOURCE = PANE / 'OSICustomImageAnnotations.swift'
KEY_PATH = 'layoutController.selectedAnnotation'

failures = []
nibs = sorted(PANE.glob('*.lproj/OSICustomImageAnnotations.xib')) + sorted(ROOT.glob('Horos/Resources/*.lproj/OSICustomImageAnnotations.xib'))
bound = [nib for nib in nibs if KEY_PATH in nib.read_text(encoding='utf-8')]
if not bound:
    failures.append(f'no nib of the pane binds {KEY_PATH}: the rule this test keeps has no reason left')

lines = SOURCE.read_text(encoding='utf-8').splitlines()
assignments = [i for i, line in enumerate(lines) if re.search(r'\blayoutControllerValue\s*=[^=]', line)
               and not re.search(r'\b(var|let)\s+layoutControllerValue\b', line)]
if not assignments:
    failures.append('the pane no longer assigns layoutControllerValue: update this test to where the controller is set')
for i in assignments:
    before = lines[i - 1].strip() if i > 0 else ''
    after = lines[i + 1].strip() if i + 1 < len(lines) else ''
    if before != 'willChangeValue(forKey: "layoutController")' or after != 'didChangeValue(forKey: "layoutController")':
        failures.append(f'{SOURCE.relative_to(ROOT)}:{i + 1} sets the layout controller without announcing it to key-value observing')

if failures:
    print('FAIL: ' + '; '.join(failures))
    sys.exit(1)
print(f'PASS: the {len(assignments)} assignment(s) of the layout controller are announced, which the {len(bound)} nib(s) binding {KEY_PATH} need')
