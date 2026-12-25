#!/usr/bin/env python3
"""Orthogonal MPR opens the aligned 4D time, not pixList[0]."""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import four_d_window_probe
import sources

root = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def body(source, signature):
    at = 0
    while True:
        at = source.find(signature, at)
        if at < 0:
            return ''
        brace = source.find('{', at)
        semi = source.find(';', at)
        if brace >= 0 and (semi < 0 or brace < semi):
            break
        at += len(signature)
    depth, index = 0, brace
    while index < len(source):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[brace:index + 1]
        index += 1
    return ''


code = r'''
import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

check(FourDSeriesGuard.alignedTimeIndex(requested: 2, count: 3) == 2, "host time 2")
check(FourDSeriesGuard.alignedTimeIndex(requested: 5, count: 3) == 2, "host wrap")
check(FourDSeriesGuard.alignedTimeIndex(requested: -1, count: 3) == 2, "negative wrap")
check(FourDSeriesGuard.alignedTimeIndex(requested: 0, count: 3) == 0, "time 0 stays 0")
check(FourDSeriesGuard.alignedTimeIndex(requested: 7, count: 0) == 0, "empty series opens time 0")
print("PASS: Orthogonal MPR open uses the same wrap as SR")
'''
with tempfile.TemporaryDirectory(prefix='horos-ortho-mpr-time-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(code)
    subprocess.run([
        'xcrun', 'swiftc',
        str(root / 'Horos/Sources/FourDSeriesGuard.swift'),
        str(p / 'main.swift'), '-o', str(p / 'test')
    ], check=True)
    subprocess.run([str(p / 'test')], check=True)

# The 3D viewers are opened by ThreeDViewerLauncher; the viewer's selectors are its façade.
viewer = (root / 'Horos/Sources/ThreeDViewerLauncher.swift').read_text(encoding='utf-8')
open_mpr = body(viewer, 'func orthogonalMPRWindow() -> OrthogonalMPRViewer?')
check(open_mpr, 'openOrthogonalMPRViewer is missing')
check('FourDSeriesGuard.alignedTimeIndex(requested:' in open_mpr or 'FourDSeriesGuard.wrappedIndex(' in open_mpr,
      'openOrthogonalMPRViewer must wrap the host 4D time')
check('OrthogonalMPRViewer(pixList: horos_pixList(at: 0)' not in open_mpr,
      'openOrthogonalMPRViewer must not pass pixList[0] to OrthogonalMPRViewer')
check('horos_pixList(at: time)' in open_mpr and 'horos_fileList(at: time)' in open_mpr
      and 'horos_volumeData(at: time)' in open_mpr and 'OrthogonalMPRViewer(pixList: pix, files, volume,' in open_mpr,
      'pixList, fileList and volumeData must share the wrapped time')
check('"OrthogonalMPR"' in open_mpr and 'windowOnAnyFrame(nibName: nibName)' in open_mpr,
      'the window already open must be looked for in every time of the series')
check('made?.opened(onMovieFrame: time)' in open_mpr, 'the window must be told the time it opens on')
failures += four_d_window_probe.run('OrthogonalMPRViewer')

open_action = body(viewer, 'func openOrthogonalMPR(_ sender: Any?)')
check('UserDefaults.formatDateTime(studyDate(ofFrame: time))' in open_action and 'studyDate(ofFrame: 0)' not in open_action,
      'the title must carry the date of the time opened')
check('windowOnAnyFrame(nibName: blending != nil ? "PETCT" : "OrthogonalMPR")' in open_action,
      'asking again must bring forward the window open on any time')
for name, signature in (('3D MPR', 'func obliqueMPRWindow() -> MPRController?'), ('3D MPR item', 'func openObliqueMPR(_ sender: Any?)')):
    check('windowOnAnyFrame(nibName: "MPR")' in body(viewer, signature), f'{name}: the MPR open on another time must be found')

open_petct = body(viewer, 'func orthogonalPETCTWindow() -> OrthogonalMPRPETCTViewer?')
check('FourDSeriesGuard.fusionOverlayIndex(hostTime:' in open_petct,
      'PET-CT overlay pin must stay')
check('FourDSeriesGuard.alignedTimeIndex(requested:' in open_petct,
      'PET-CT host wrap must stay')

# ActivateBlending: is ViewerFusion's (ViewerController+Blending.swift keeps
# the selector); its body, under the reentry guard, is activateBlendingInside.
blending_source = sources.source_text('ViewerFusion')
blend = body(blending_source, 'func activateBlending(_ bC: ViewerController!)') + \
    body(blending_source, 'func activateBlendingInside(_ bC: ViewerController!)')
check('fourDFusionRefusalReason' in blend or 'refuseFourDFusionWithTitle' in blend
      or 'fusionRefusalHostTimes' in blend,
      'ActivateBlending fusion refusal must stay')

if failures:
    for item in failures:
        print('FAIL:', item, file=sys.stderr)
    sys.exit(1)
print('PASS: Orthogonal MPR opens one aligned 4D time')
