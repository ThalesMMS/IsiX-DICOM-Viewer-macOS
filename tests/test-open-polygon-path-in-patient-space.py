#!/usr/bin/env python3
"""An open polygon drawn through several slices is a path in the patient.

While it is drawn, the polygon is one ROI of the image shown: it goes with the
image, and each click records its slice. Finished, it stayed in the list of the
last image with every point drawn there. The first vertices' own slices showed
nothing, the slices between two vertices showed no crossing, the last one
showed the whole curve as if it lay in that plane, and a reslice lost it, while
the label counted the distance between the slices.

The end of the drawing now turns it into a VolumePathROI, whose vertices are
positions in the patient (ROIPatientSpacePath, covered by IsiXROI's tests: the
curve, its length, and what an image shows of it). It is a measure of the
volume as the length between two images is, so the series has one object for
it, saved, undone and carried to a reslice the same way. This test checks the
wiring:

* a ROI that goes with the image while drawn is marked, and only a marked one
  is turned: a polygon of a single image stays planar, and so does one read
  from an archive;
* both ends of a drawing reach it: the click that finishes the polygon and the
  edition stopped by anything else, in DCMView, which must not grow;
* the planar ROI is removed before the path is added, and the path is added
  through the viewer, on every image;
* the path draws what ROIPatientSpacePath gives for the image shown, with the
  slab of the length between images, and measures the same curve: the whole
  path where it projects on the image, dashed as the length between images
  is, then what lies in the slice over it, and a click anywhere on it
  selects it;
* its class is one the ROI archives may hold, and it is a subclass of the
  length between images, which the reslice, the undo queue and the saving
  already carry.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text  # noqa: E402

root = Path(__file__).resolve().parents[1]
editing = source_text('ViewROIEditing')
finishing = source_text('ViewROIEditing+VolumePath')
path = source_text('VolumePathROI')
length = source_text('HorosVolumeLengthROI')
mouse = source_text('DCMView+Mouse')
roi_editing = source_text('DCMView+ROIEditing')
unarchiver = source_text('RestrictedUnarchiver')
csv = source_text('ViewerROICSVExport')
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


carry = body(editing, 'static func settleCurrentROI(_ view: DCMView, kept: Bool, carried: ROI?)')
in_order(carry, ['view.horos_drawingROI = true', 'noteDrawnAcrossImages(roi)'], 'ViewROIEditing.settleCurrentROI(_:kept:carried:)')

ended = body(finishing, 'static func editingEnded(_ roi: ROI, in view: DCMView)')
in_order(ended, [
    'view.horos_curROI = nil',
    'roi.roImode != Int(ROI_drawing)',
    'objc_getAssociatedObject(roi, drawnAcrossImagesKey.key) != nil',
    'list.indexOfObjectIdentical(to: roi) != NSNotFound',
    'volumePath(of: roi, in: view)',
    'ROIEventEmitter.willRemove(roi)',
    'list.removeObject(identicalTo: roi)',
    'viewer.add(path)',
    'path.roImode = Int(ROI_selected)',
], 'ViewROIEditing.editingEnded(_:in:)')

made = body(finishing, 'private static func volumePath(of roi: ROI, in view: DCMView) -> VolumePathROI?')
for step in ('view.is2DViewer()', 'ROIPathAcrossSlices.tool', '!(roi is HorosVolumeLengthROI)', 'Set(images).count > 1',
             'pix.frameofReferenceUID == shown.frameofReferenceUID', 'HorosVolumeLengthROI.patientPoint(point, pix: pix)',
             'smoothed: roi.isSpline', 'path.isSpline = false'):
    if step not in made:
        failures.append('the path of a drawn polygon is made without `%s`' % step)

down = mouse[mouse.index('self.horos_drawingROI = curROI.mouseRoiDown(tempPt, self.horos_scaleValue)'):]
if not re.match(r'[^\n]*\n\s*\n\s*if self\.horos_drawingROI == false \{\n\s*ViewROIEditing\.editingEnded\(curROI, in: self\)\n', down):
    failures.append('the click that finishes a polygon no longer hands it to ViewROIEditing.editingEnded')
stop = body(roi_editing, 'public dynamic func stopROIEditingForce(_ force: Bool)')
in_order(stop, ['current.roImode = Int(ROI_selected)', 'ViewROIEditing.editingEnded(current, in: self)'], '-[DCMView stopROIEditingForce:]')

if not re.search(r'@objc\(IsiXVolumePathROI\)\s*public final class VolumePathROI: HorosVolumeLengthROI', path):
    failures.append('VolumePathROI is no longer the subclass of the length between images that archives name IsiXVolumePathROI')
if not re.search(r'roiClassNames: Set<String> = \[[^\]]*"IsiXVolumePathROI"', unarchiver):
    failures.append('a ROI archive may not hold IsiXVolumePathROI: a saved path would not read back')

shown = body(path, 'private func appearance() -> ROIPatientSpacePath.Appearance?')
for step in ('view.is2DViewer()', 'HorosVolumeLengthROI.plane(of: pix)', '(frame as NSString).isEqual(to: reference)',
             'HorosVolumeLengthROI.slab(of: pix, in: view)', 'stacked: pix.stack > 1',
             'ROIPatientSpacePath.appearance(of: curve, on: plane, slab: slab)', 'guard shown.isVisible else { return nil }'):
    if step not in shown:
        failures.append('what an image shows of a path is found without `%s`' % step)
draw = body(path, 'public override func draw(withScaleValue scaleValue: Float')
in_order(draw, ['guard let shown = appearance()', 'ROIGL.enable(ROICanvas.lineStipple)', 'shown.outline.forEach(vertex)',
                'ROIGL.disable(ROICanvas.lineStipple)', 'for run in shown.runs', 'shown.crossings.forEach(vertex)',
                'for handle in shown.handles', '"Length 3D: %@"', 'self.distanceMM'], 'VolumePathROI.draw')
if 'zip(shown.outline, shown.outline.dropFirst())' not in body(path, 'public override func click(inROI pt: NSPoint'):
    failures.append('a click on the dashed part of a path no longer selects it')
if 'geometry()?.curve.length' not in body(path, 'public override var distanceMM: Double'):
    failures.append('the length of a path is not measured along the curve that is drawn')
if 'static func slab(of p: DCMPix, in view: ROIDrawingView)' not in length:
    failures.append('the slab an image shows is no longer shared by the measures of the volume')

entry = body(csv, 'static func entry(for roi: ROI, pix: DCMPix')
in_order(entry, ['if let traced = roi as? VolumePathROI', 'entry.length = traced.distanceMM / 10.0', 'if let physical = roi as? HorosVolumeLengthROI'],
         'the CSV row of a path')

run = subprocess.run(['swift', 'test', '--package-path', str(root / 'Modules'), '--filter', 'ROIPatientSpacePathTests'],
                     capture_output=True, text=True)
if run.returncode:
    sys.stderr.write(run.stdout[-4000:] + run.stderr[-4000:])
    failures.append('ROIPatientSpacePathTests failed')

if failures:
    print('FAIL:')
    for failure in failures:
        print('  ' + failure)
    raise SystemExit(1)
print('ok')
