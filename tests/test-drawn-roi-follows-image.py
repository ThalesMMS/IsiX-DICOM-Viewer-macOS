#!/usr/bin/env python3
"""A polygon or angle being drawn goes with the image shown.

Between two clicks of an open polygon, a closed polygon, an angle, an axis or a
Cobb's Angle, no mouse
button is down and the image can change: the wheel, the arrow keys, the slider,
a synchronized viewer. Stopping the edition there finished the ROI on the image
it was started on, so a reader could not scroll to the image where a lesion is
largest with the outline unfinished. The ROI now leaves the list of the image
it was drawn on, goes in the list of the image shown, and is finished there,
when both images belong to the same series and their pixels mean the same
place. ROIEditingSession.carriesDrawnROI decides it (IsiXROI's tests cover the
rule); this test checks that -[DCMView setIndex:] asks it and keeps the order
that makes it work:

* the ROI is taken off its image before the edition is stopped, and the current
  ROI is let go with it, or stopping would finish it; the view's own
  -stopROIEditing, which a subclass may override, still stops the others;
* it is put on the new image after the image's ROIs are listed, or the list it
  joins would be replaced;
* it goes on being drawn there: it is the current ROI, in drawing, on the new
  image's pixels, in front of that image's ROIs, and its change is posted;
* the image shown, shown again, does not stop it: every wheel event shows the
  current image, and the one that begins a trackpad gesture, or a movement
  shorter than a step, turns none. Stopping there finished the polygon at the
  first touch of the trackpad, a single point, which is removed: it never
  reached another image (ROIEditingSession.keepsDrawnROI).
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text  # noqa: E402

root = Path(__file__).resolve().parents[1]
image_list = source_text('DCMView+ImageList')
editing = source_text('ViewROIEditing')
rule = (root / 'Modules/IsiXROI/Sources/ROIDrawingAcrossImages.swift').read_text(encoding='utf-8')
failures = []


def body(text, signature):
    """A Swift function, from `signature` to the brace that closes its body."""
    start = text.index(signature)
    depth = 0
    for end in range(text.index('{', start), len(text)):
        depth += {'{': 1, '}': -1}.get(text[end], 0)
        if depth == 0:
            return text[start:end + 1]
    raise ValueError(signature)


def in_order(text, steps, what):
    position = 0
    for step in steps:
        found = text.find(step, position)
        if found < 0:
            failures.append('%s: missing or out of order: %s' % (what, step))
            return
        position = found + len(step)


set_index = body(image_list, 'public dynamic func setIndex(_ index: Int)')
in_order(set_index, [
    'let carried = ViewROIEditing.stopEditing(self, beforeShowing: index)',
    'self.horos_curRoiList = self.listedROIs()',
    'ViewROIEditing.settleCurrentROI(self, kept: keepIt, carried: carried)',
], '-[DCMView setIndex:]')
if 'self.stopROIEditing()' in set_index:
    failures.append('-[DCMView setIndex:] stops the edition itself again, before the drawn ROI is taken off its image')

stop = body(editing, 'static func stopEditing(_ view: DCMView, beforeShowing index: Int) -> ROI?')
in_order(stop, ['if drawnROIStays(view, for: index) { return nil }', 'drawnROILeavingImage(view, for: index)',
                'view.stopROIEditing()', 'return carried'], 'ViewROIEditing.stopEditing(_:beforeShowing:)')

staying = body(editing, 'private static func drawnROIStays(_ view: DCMView, for index: Int) -> Bool')
in_order(staying, [
    'roi.roImode == Int(ROI_drawing)',
    'view.is2DViewer()',
    'list.indexOfObjectIdentical(to: roi) != NSNotFound',
    '=== list',
    '=== shown',
    'ROIEditingSession.keepsDrawnROI(',
], 'drawnROIStays(_:for:)')

leaving = body(editing, 'private static func drawnROILeavingImage(_ view: DCMView, for index: Int) -> ROI?')
in_order(leaving, [
    'view.is2DViewer()',
    '!== list',
    'roi is HorosVolumeLengthROI',
    'seriesObj()',
    'ROIEditingSession.carriesDrawnROI(',
    'list.removeObject(identicalTo: roi)',
    'view.horos_curROI = nil',
    'return roi',
], 'drawnROILeavingImage(_:for:)')
if 'roiLists.indexOfObjectIdentical(to: list) != NSNotFound' not in leaving:
    failures.append('drawnROILeavingImage(_:for:) must refuse a ROI list of another time point or series')

carry = body(editing, 'static func settleCurrentROI(_ view: DCMView, kept: Bool, carried: ROI?)')
in_order(carry, ['if !kept { view.horos_curROI = nil }', 'list.add(roi)', 'inputBringToFrontROI(roi)', 'roi.pix = pix',
                 'roi.curView = view', 'view.horos_curROI = roi', 'view.horos_drawingROI = true',
                 'ROIEventEmitter.changed(roi)'], 'ViewROIEditing.settleCurrentROI(_:kept:carried:)')
if 'ROIEventEmitter.willRemove' in carry + leaving or '.OsirixRemoveROI' in carry + leaving:
    failures.append('a ROI that changes image is not removed: posting its removal closes its windows')

# The tools whose ROI stays drawn between clicks (ToolMode, DCMView.h).
tool_modes = (root / 'Horos/Sources/DCMView.h').read_bytes().decode('latin1')
for name, value in (('tOPolygon', 10), ('tCPolygon', 11), ('tAngle', 12), ('tAxis', 26), ('tDynAngle', 27)):
    if not re.search(r'\b%s\s*,\s*//\s*%d\b' % (name, value), tool_modes):
        failures.append('%s is no longer %d in DCMView.h; update toolsDrawnClickByClick' % (name, value))
if 'toolsDrawnClickByClick: Set<Int> = [10, 11, 12, 26, 27]' not in rule:
    failures.append('the tools drawn click by click changed; check this test and the module tests')

run = subprocess.run(['swift', 'test', '--package-path', str(root / 'Modules'), '--filter', 'ROIDrawingAcrossImagesTests'],
                     capture_output=True, text=True)
if run.returncode:
    sys.stderr.write(run.stdout[-4000:] + run.stderr[-4000:])
    failures.append('ROIDrawingAcrossImagesTests failed')

if failures:
    print('FAIL:')
    for failure in failures:
        print('  ' + failure)
    raise SystemExit(1)
print('ok')
