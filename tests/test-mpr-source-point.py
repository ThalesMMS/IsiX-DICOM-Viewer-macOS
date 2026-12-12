#!/usr/bin/env python3
"""A point marked in a plane of the 3D MPR or of the curved MPR.

The point becomes a point ROI of the 2D viewer the window was opened from
(MPRSourcePoint, in the app), and each plane reads the points of the series
back. Three things of that path are checked in the source:

* the point goes to the time point the window shows, the one the planes read
  back, not to the one the viewer shows: in a series in 4D the two differ;
* a point picked up in a plane to be moved, or deleted there, is removed from
  that same time point: removed from the one the viewer shows, it stayed and
  the moved one was added beside it;
* the new ROI is announced as added, then as changed, through ROIEventEmitter,
  so that a plugin is given the ROI before it is told of its change, and
  neither view posts a notification of its own for it;
* the plane converts a position in its picture from the corner it has for an
  origin (MPRPlaneRules.originIsFirstPixelCentre, whose arithmetic the tests
  of IsiXImaging check), on the way to the patient and on the way back, while
  the image of the series, read from a file, keeps the centre. The position
  of the mouse a plane gives the window, and the mark each plane draws of
  it, go by the same rule: no conversion of a plane's own picture takes its
  origin for the centre of a first pixel.
"""
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
failures = []


def code(name):
    """A source without its comments, so that what they recall is not taken for code."""
    text = (root / 'Horos/Sources' / name).read_text(encoding='utf-8')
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


point = block(code('MPRSourcePoint.swift'), 'static func add(at patient: UnsafePointer<Float>, to viewer: ViewerController, phase: Int)')
if not point:
    failures.append('MPRSourcePoint.swift: no add(at:to:phase:)')
else:
    if 'movieIndex(phase,' not in point or point.count('at: movie') + point.count('movie: movie') < 2:
        failures.append('the point does not take the images and the ROI lists of the time point it is given')
    for current in ('horos_curMovieIndex', 'curMovieIndex', '.pixList()', '.roiList()'):
        if current in point:
            failures.append('the point reads the time point the viewer shows (%s)' % current)
    added, changed = point.find('ROIEventEmitter.added(roi,'), point.find('ROIEventEmitter.changed(roi)')
    listed = point.find('viewerArrayAdd(roi,')
    if not 0 < listed < added < changed:
        failures.append('the point is not put in its list, then announced as added, then as changed')
    if 'pixelCenter: true' not in point or 'originIsFirstPixelCentre' in point:
        failures.append('the image of the series, read from a file, is not converted from the centre of its first pixel')

removal = block(code('MPRSourcePoint.swift'), 'static func remove(_ roi: ROI, from viewer: ViewerController, phase: Int)')
if 'movieIndex(phase,' not in removal or 'ViewerROIEdits.remove(from: viewer, movie: movie)' not in removal:
    failures.append('MPRSourcePoint.swift: a point is not removed from the time point it is given')
edits = code('ViewerController+ROI.swift')
if 'ViewerROISlices(viewer, movie: movie ?? Int(viewer.horos_curMovieIndex))' not in block(edits, 'static func remove(from viewer: ViewerController, movie: Int? = nil,'):
    failures.append('ViewerController+ROI.swift: the removal does not look in the time point it is given')

for name in ('MPRDCMView.swift', 'CPRMPRDCMView.swift'):
    text = code(name)
    if '.delete(parent)' in text or text.count('MPRSourcePoint.remove(parent, from: $0, phase: Int(windowControllerIvar?.curMovieIndex ?? 0))') != 2:
        failures.append('%s: a point picked up or deleted in a plane is not removed from the time point of its window' % name)
    add = block(text, 'func add2DPoint(_ r: UnsafeMutablePointer<Float>)')
    if 'MPRSourcePoint.add(at: r, to: viewer2D, phase: Int(windowControllerIvar?.curMovieIndex ?? 0))' not in add:
        failures.append('%s: the point is not added at the time point of its window' % name)
    if 'post(' in add or 'ROI(type:' in add:
        failures.append('%s: the view makes or announces the point itself' % name)
    if re.search(r'_pix\?\.convert[^\n]*pixelCenter: true', text):
        failures.append('%s: a conversion of the plane\'s picture takes its origin for the centre of a first pixel' % name)
    if 'toDICOMCoords: &location, pixelCenter: MPRPlaneRules.originIsFirstPixelCentre)' not in block(text, 'func updateMousePosition(_ theEvent: NSEvent!)'):
        failures.append('%s: the position of the mouse is not converted from the plane\'s corner' % name)
    detect = block(text, 'func detect2DPointInThisSlice()')
    if detect.count('windowControllerIvar?.curMovieIndex') != 2:
        failures.append('%s: the points are not read back from the time point of the window' % name)
    # The image of the series first, then the plane.
    if not re.search(r'p\?\.convertX\([^\n]*pixelCenter: true\)', detect):
        failures.append('%s: a point of the series is not converted from the centre of its image\'s first pixel' % name)
    if '_pix?.convertDICOMCoords(&location, toSliceCoords: &sc, pixelCenter: MPRPlaneRules.originIsFirstPixelCentre)' not in detect:
        failures.append('%s: a point of the series is not placed in the plane from the plane\'s corner' % name)
    marked = re.search(r'_pix\?\.convertX\(Float\(r\.rect\.origin\.x\), pixY: Float\(r\.rect\.origin\.y\), toDICOMCoords: &location, '
                       r'pixelCenter: ([\w.]+)\)\s*self\.add2DPoint\(&location\)', text)
    if not marked or marked.group(1) != 'MPRPlaneRules.originIsFirstPixelCentre':
        failures.append('%s: a point marked in the plane is not converted from the plane\'s corner' % name)

rules = (root / 'Modules/IsiXImaging/Sources/ViewerReconstruction/MPRPlaneRules.swift').read_text(encoding='utf-8')
if 'public static let originIsFirstPixelCentre = false' not in rules:
    failures.append('MPRPlaneRules: the origin of a plane is no longer said to be the corner of its picture')

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: a point marked in an MPR plane goes to the window\'s time point, and leaves it from there, is announced as added, and is converted '
      'from the plane\'s corner both ways')
