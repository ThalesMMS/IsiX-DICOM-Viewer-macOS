#!/usr/bin/env python3
"""PET-CT orthogonal opens the aligned 4D time, not pixList[0]."""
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

check(FourDSeriesGuard.alignedTimeIndex(requested: 5, count: 3) == 2, "host wrap")
check(FourDSeriesGuard.fusionOverlayIndex(hostTime: 2, hostCount: 3, overlayCount: 1) == 0,
      "static overlay stays at 0 when the host is on time 2")
check(FourDSeriesGuard.fusionOverlayIndex(hostTime: 2, hostCount: 3, overlayCount: 3) == 2,
      "matched overlay shares time 2")
check(FourDSeriesGuard.fusionOverlayIndex(hostTime: 5, hostCount: 3, overlayCount: 3)
        == FourDSeriesGuard.alignedTimeIndex(requested: 5, count: 3),
      "host and overlay share one wrap")
print("PASS: PET-CT open uses the same wrap as the title")
'''
with tempfile.TemporaryDirectory(prefix='horos-petct-time-') as tmp:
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
open_petct = body(viewer, 'func orthogonalPETCTWindow() -> OrthogonalMPRPETCTViewer?')
check(open_petct,
      'openOrthogonalMPRPETCTViewer is missing')
check('FourDSeriesGuard.alignedTimeIndex(requested:' in open_petct or 'FourDSeriesGuard.wrappedIndex(' in open_petct,
      'openOrthogonalMPRPETCTViewer must wrap the host 4D time')
check('FourDSeriesGuard.fusionOverlayIndex(hostTime:' in open_petct,
      'openOrthogonalMPRPETCTViewer must pin the overlay with fusionOverlayIndex')
check('OrthogonalMPRPETCTViewer(pixList: horos_pixList(at: 0)' not in open_petct,
      'openOrthogonalMPRPETCTViewer must not pass pixList[0] to the PET-CT viewer')
check('horos_fileList(at: 0)' not in open_petct,
      'fileList[0] may identify the series, not the opened volume')
check('horos_pixList(at: time)' in open_petct and 'horos_fileList(at: time)' in open_petct
      and 'horos_volumeData(at: time)' in open_petct and 'OrthogonalMPRPETCTViewer(pixList: pix, files, volume,' in open_petct,
      'pixList, fileList and volumeData must share the wrapped time')
check('windowOnAnyFrame(nibName: "PETCT")' in open_petct,
      'the window already open must be looked for in every time of the series')
check('made?.opened(onMovieFrame: time)' in open_petct, 'the window must be told the time it opens on')
failures += four_d_window_probe.run('OrthogonalMPRPETCTViewer')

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
print('PASS: PET-CT orthogonal opens one aligned 4D time for host and overlay')
