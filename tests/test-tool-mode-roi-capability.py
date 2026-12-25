#!/usr/bin/env python3
"""Every tool mode has a stated role, and `roiTool:` asks for it.

The case is ROI options disabled while removing a CT table. Removing
the table means drawing a region around the patient and setting the pixels
outside it to air, and `-roiSetPixelsSetup:` offers the inside/outside choice
only when a ROI is selected. Whether one *can* be selected is decided by the tool
mode.

The decision used to be a `switch` with a silent `default`, so a mode added to
`ToolMode` was refused without anyone deciding. The criterion asks the opposite:
a mode that does not apply refused *explicitly*, not resolved by enabling
everything. So the table is compared against the enum itself, mode by mode.

`-roiSetPixelsSetup:` is Swift (ViewerController+ROI+Editing.swift), a
façade over ViewerROISetPixels.beginSheet, where the InOutROI outlet is read
through `horos_InOutROI`.
"""
from pathlib import Path
import json
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources

root = Path(__file__).resolve().parents[1]
failures = []

# ---------------------------------------------------------- the enum itself

header = (root / 'Horos/Sources/DCMView.h').read_bytes().decode('latin1')
block = re.search(r'typedef NS_ENUM\(short, ToolMode\)\s*\{(.*?)\n\};', header, re.S)
if not block:
    failures.append('ToolMode is no longer an NS_ENUM in DCMView.h')
    declared = []
else:
    declared = []
    value = 0
    for line in block.group(1).split('\n'):
        line = re.sub(r'//.*', '', line).strip()
        if not line or line.startswith('/'):
            continue
        m = re.match(r'(\w+)\s*(?:=\s*(\d+))?\s*,?$', line)
        if not m:
            continue
        if m.group(2) is not None:
            value = int(m.group(2))
        declared.append((value, m.group(1)))
        value += 1

if len(declared) != 31:
    failures.append('expected 31 tool modes in DCMView.h, parsed %d' % len(declared))

# ------------------------------------------------------------- the table

source = root / 'Horos/Sources/ToolModeCapability.swift'
if not source.is_file():
    failures.append('Horos/Sources/ToolModeCapability.swift is missing')
    table = []
else:
    driver = r'''
import Foundation

@main struct Check {
    static func main() {
        let rows = ToolModeCapability.modes.map { mode -> [String: Any] in
            ["value": mode.value, "name": mode.name, "role": mode.role.rawValue,
             "reason": mode.reason,
             "draws": ToolModeCapability.drawsROIs(toolMode: mode.value),
             "acts": ToolModeCapability.actsOnROIs(toolMode: mode.value),
             "selects": ToolModeCapability.mayLeaveAROISelected(toolMode: mode.value),
             "needs2D": ToolModeCapability.needs2DViewer(toolMode: mode.value)]
        }
        let data = try! JSONSerialization.data(withJSONObject: rows)
        print(String(data: data, encoding: .utf8)!)
        // A mode the table does not know must answer no, not crash.
        precondition(!ToolModeCapability.drawsROIs(toolMode: 999))
        precondition(!ToolModeCapability.mayLeaveAROISelected(toolMode: -1))
    }
}
'''
    with tempfile.TemporaryDirectory(prefix='horos-tool-mode-') as folder:
        path = Path(folder)
        (path / 'Check.swift').write_text(driver)
        build = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', str(source),
                                str(path / 'Check.swift'), '-o', str(path / 'check')],
                               capture_output=True, text=True)
        if build.returncode:
            failures.append('the table does not compile: %s' % build.stderr.strip().splitlines()[-3:])
            table = []
        else:
            run = subprocess.run([str(path / 'check')], capture_output=True, text=True)
            if run.returncode:
                failures.append('the table does not answer: %s' % run.stderr.strip())
                table = []
            else:
                table = json.loads(run.stdout)

# Every mode in the enum, in the enum's own order and with its own value.
if table and declared:
    if [(row['value'], row['name']) for row in table] != declared:
        failures.append('the table does not match ToolMode: table=%s enum=%s'
                        % ([(r['value'], r['name']) for r in table], declared))

for row in table:
    if not row['reason'].strip():
        failures.append('%s has no stated reason' % row['name'])
    if row['selects'] != (row['draws'] or row['acts']):
        failures.append('%s: selecting must follow from drawing or acting' % row['name'])

# The planes of the 3D MPR and of the curved MPR answer to each tool that works
# on the image, or their window leaves it to the 2D viewers.
for name in ('MPRDCMView', 'CPRMPRDCMView'):
    body = (root / f'Horos/Sources/{name}.swift').read_text()
    body = body[body.index('func is2DTool('):]
    planes = set(re.findall(r'\.(t\w+)', body[:body.index('return false\n    }')]))
    for row in table:
        if row['role'] in ('drawsROIs', 'actsOnROIs', 'segmentation') and row['needs2D'] == (row['name'] in planes):
            failures.append(f"{row['name']}: {name} and needs2DViewer must decide it once: needs2D={row['needs2D']}")
for name in ('MPRController', 'CPRController'):
    body = (root / f'Horos/Sources/{name}.swift').read_text()
    body = body[body.index('func defaultToolModified('):]
    if 'needs2DViewer' not in body[:body.index('setToolIndex(tool)')]:
        failures.append(f'{name} takes a tool its planes do not have')
hot_keys = (root / 'Horos/Sources/DCMView+HotKeys.swift').read_text()
if 'is2DViewer() || !ToolModeCapability.needs2DViewer(toolMode: Int(tool)) else { return false }' not in hot_keys:
    failures.append('a hot key chooses a 2D tool from a window that does not have it')

# The two that act without drawing are the ones every caller has to name.
acting = sorted(row['name'] for row in table if row['acts'])
if acting != ['tROISelector', 'tRepulsor']:
    failures.append('the tools that act on ROIs without drawing changed: %s' % acting)

prompts = [(row['value'], row['name']) for row in table
           if row['role'] == 'segmentation' and not row['selects']]
if prompts != [(30, 'tStructureBrush')]:
    failures.append('the automatic brush must not select or edit existing ROIs')

# ------------------------------------------------- what the shipped code does

# The tools and the mouse are Swift (DCMView+Tools.swift, DCMView+Mouse.swift);
# which tool a click uses is IsiXImaging's ViewInput rule.
tools = sources.source_text('DCMView+Tools')
mouse = sources.source_text('DCMView+Mouse')
rules = (root / 'Modules/IsiXImaging/Sources/ViewInput/InputRules.swift').read_text()
body = re.search(r'@objc\(roiTool:\)\s*public dynamic func roiTool\(_ tool: ToolMode\) -> Bool \{(.*?)\n    \}\n', tools, re.S)
if not body:
    failures.append('-[DCMView roiTool:] is gone')
else:
    if 'ToolModeCapability.drawsROIs(toolMode:' not in body.group(1):
        failures.append('roiTool: must ask HorosToolModeCapability instead of switching')
    if 'case .t' in body.group(1):
        failures.append('roiTool: still decides with a switch; a new mode would fall through silently')

# The click names the two acting tools beside the ROI tools, and the tool
# choice the selector beside them: ROIs stay selectable.
if 'if self.roiTool(self.horos_currentTool) || self.horos_currentTool == .tRepulsor || self.horos_currentTool == .tROISelector {' not in mouse:
    failures.append('the mouseDown gate no longer names tROISelector; ROIs would stop being selectable')
if 'if !leftDrawsROIs && left != 25 { // roiSelector' not in rules:
    failures.append('the tool choice no longer names tROISelector; ROIs would stop being selectable')
repulsor = mouse.split('if tool == .tRepulsor {', 1)[1].split('if tool == .tROISelector {', 1)[0]
push = repulsor.split('} else {', 1)[1]
if not 0 <= push.find('guard !roiArray.isEmpty') < push.find('return') < push.find('ViewerUndoQueue.gestureBegan(on: self)') < push.find('Timer.scheduledTimer'):
    failures.append('the repulsor can start a timer or make an undo entry before dismissing an empty image')

# The sheet that removes a CT table is the reason this matters: it offers the
# inside/outside choice only when a ROI is selected.
viewer = sources.source_text('ViewerController+ROI+Editing')
facade = re.search(r'@objc\(roiSetPixelsSetup:\)\s*func roiSetPixelsSetup\(_ sender: Any!\)\s*\{(.*?)\n    \}\n', viewer, re.S)
setup = re.search(r'static func beginSheet\(in viewer: ViewerController\) \{\n        let selectedRoi = (.*?)\n    \}\n', viewer, re.S)
if not facade or 'ViewerROISetPixels.beginSheet(in: self)' not in facade.group(1) or not setup:
    failures.append('-roiSetPixelsSetup: is gone; A255 has no command left to enable')
else:
    if 'viewer.horos_InOutROI?.isEnabled = false' not in setup.group(1):
        failures.append('the inside/outside choice is no longer refused without a selected ROI')
    if 'selectedRoi == nil' not in setup.group(1):
        failures.append('the sheet no longer keys the choice on a selected ROI')

project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
if 'ToolModeCapability.swift in Sources' not in project:
    failures.append('ToolModeCapability.swift is not compiled into the Horos target')

if failures:
    print('FAIL:')
    for item in failures:
        print(' ', item)
    raise SystemExit(1)

drawing = sum(1 for row in table if row['draws'])
print('PASS: %d tool modes, each with a stated role; %d draw ROIs, 2 act on them, '
      '%d refused for a reason; roiTool: asks the table'
      % (len(table), drawing, len(table) - drawing - 2))
