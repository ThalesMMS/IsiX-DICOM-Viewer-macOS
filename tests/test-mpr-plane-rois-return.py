#!/usr/bin/env python3
"""A ROI drawn on a plane of the 3D MPR or of the curved MPR comes back with its plane.

-updateViewMPR took every ROI but the mirrored points out of a view whose plane
moved, and dropped them: a length drawn on a slice was gone after one step of
the wheel, and scrolling back did not bring it. The view now hands them to its
ReconstructionPlaneROIs with the plane they were on, and asks for those of the
plane it shows once that plane's geometry is the image's. Whether a plane
shows a ROI again is PlaneInPatient, in IsiXImaging, whose rules
PlaneMeasurementShelfTests holds; here the sources of the two views and of
their controllers are read:
- the plane that moved hands its ROIs over, with the geometry it had before
  the move, and no longer removes them itself;
- the ROIs are asked for after the image took the plane's geometry and the
  view recorded it, and before the mirrored points are made again;
- the mirrored points are never handed over;
- closing the window and Delete All empty what is kept;
- what is kept is the volume's and the 4D time's.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision is None:
        target = root / path
        return target.read_text(encoding='utf-8') if target.is_file() else ''
    done = subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True)
    return done.stdout.decode('utf-8') if done.returncode == 0 else ''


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


failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


KEEP = 'planeROIs.keep(from: self, pix: _pix, cosines: previousOrientation, volume: planeVolume)'
RESTORE = 'planeROIs.restore(to: self, pix: _pix, cosines: previousOrientation, volume: planeVolume)'

for name, controller in (('MPRDCMView', 'MPRController'), ('CPRMPRDCMView', 'CPRController')):
    view = code(read(f'Horos/Sources/{name}.swift'))
    update = block(view, 'func updateViewMPR(onLoading isLoading: Bool, _ computeCrossReferenceLines: Bool)')
    check(update, f'{name}: -updateViewMPROnLoading:: was not found')
    check('let planeROIs = ReconstructionPlaneROIs()' in view, f'{name} holds no ReconstructionPlaneROIs')
    check(update.count(KEEP) == 1, f'{name}: the plane that moved does not hand its ROIs over once')
    check(update.count(RESTORE) == 1, f'{name}: the plane shown does not ask for its ROIs once')
    check('curRoiList.removeObject(at:' not in update, f'{name}: -updateViewMPR still drops the ROIs of a plane that moved')

    moved = update.find('if cameraMoved == true')
    kept = update.find(KEEP)
    geometry = update.find('_pix?.setOrigin(&porigin)')
    thickness = update.find('_pix?.sliceThickness = ')
    recorded = update.find('previousOrigin[2] = ')
    asked = update.find(RESTORE)
    points = update.find('self.detect2DPointInThisSlice()', asked)
    check(0 <= moved < kept < geometry, f'{name}: the ROIs are not handed over before the image takes the new plane')
    check(0 <= geometry < asked and 0 <= thickness < asked and 0 <= recorded < asked,
          f'{name}: the ROIs are asked for before the image and the view have the plane shown')
    check(0 <= asked < points, f'{name}: the mirrored points are not made again after the ROIs came back')

    volume = block(view, 'private var planeVolume: ReconstructionPlaneROIs.Volume')
    check('windowControllerIvar?.originalPix' in volume and 'windowControllerIvar?.curMovieIndex' in volume,
          f'{name}: what is kept is not the volume\'s and the 4D time\'s')
    check('planeROIs.removeAll()' in block(view, 'func detachFromWindowController()'),
          f'{name}: a closed window still keeps ROIs')
    check('planeROIs.removeAll()' in block(code(read(f'Horos/Sources/{controller}.swift')), 'func roiDeleteAll(_ sender: Any!)'),
          f'{controller}: Delete All leaves the ROIs of the other planes to come back')

kept = code(read('Horos/Sources/ReconstructionPlaneROIs.swift'))
check(kept, 'ReconstructionPlaneROIs.swift is missing')
keep = block(kept, 'func keep(from view: DCMView')
restore = block(kept, 'func restore(to view: DCMView')
check('if roi?.type == .t2DPoint { continue }' in keep, 'the mirrored points are handed over with the ROIs')
check('roi.roImode = ROI_sleep' in keep and 'view.horos_curROI = nil' in keep,
      'a ROI leaves the screen selected, or still the one a press edits')
check('roi.valid()' in keep, 'an unfinished ROI is kept')
check('firstOn: returned.first { $0.roi === roi }?.plane' in keep and 'returned.append(Returned(roi: roi, plane: entry.plane))' in restore,
      'a ROI that came back is kept again with the plane that showed it, not the one it was drawn on')
check(keep.find('shelf.show(volume)') >= 0 and restore.find('shelf.show(volume)') >= 0,
      'another volume or time does not empty what is kept')
check('shelf.take(shownOn: shown)' in restore, 'the plane shown does not take its ROIs through the rule of IsiXImaging')
check('list.indexOfObjectIdentical(to: $0) != NSNotFound' in restore, 'a ROI put back by other means can come back twice')
check('roi.recompute()' in restore, 'a ROI comes back with the statistics of the pixels it left')
check('ReconstructionPlaneROIs.swift in Sources' in read('Horos.xcodeproj/project.pbxproj'),
      'project.pbxproj does not compile ReconstructionPlaneROIs.swift')
rule = code(read('Modules/IsiXImaging/Sources/ViewerReconstruction/PlaneMeasurementShelf.swift'))
check('abs(offset(of: kept)) < slabThickness / 2' in rule and 'isParallel(to: kept)' in rule,
      'the rule is not: parallel, and within half the thickness of the slab on screen')

# A ROI on screen goes with the image when the plane is moved inside itself,
# off the image too and whatever its lock: held back, it would be over another
# place of the patient when the image came back.
FOLLOW = 'r.setOriginAndSpacing(resolution, resolution, DCMPix.originCorrected(accordingToOrientation: _pix), false, false)'
for view in ('MPRDCMView', 'CPRMPRDCMView'):
    check(FOLLOW in code(read('Horos/Sources/%s.swift' % view)), '%s holds a ROI back at the edge of the image' % view)
brush = code(read('Horos/Sources/ROI+Brush.swift'))
follow = brush[brush.index('public func setOriginAndSpacing(_ ipixelSpacingx: Float, _ ipixelSpacingy: Float, _ iimageOrigin: NSPoint, '
                           '_ sendNotification: Bool,'):]
freed, moved, back = follow.find('_locked = false'), follow.find('roiMove(offset, sendNotification)'), follow.find('_locked = lockSaved')
check('let modeSaved = mode, lockSaved = _locked' in follow and 0 <= freed < moved < back,
      'a locked ROI does not follow the image it is on')

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: the ROIs of a reconstructed plane are kept with it and come back with it')
