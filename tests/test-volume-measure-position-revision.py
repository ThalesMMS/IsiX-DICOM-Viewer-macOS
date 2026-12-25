#!/usr/bin/env python3
"""The positions of a measure kept in the patient are the points clicked.

A Length between two images and a path through several keep positions in the
patient, worked out from points of images. A point of an image is counted
from the corner of the image's first pixel, while the position an image has
is the centre of that pixel: the plane the measures convert through must
start at the corner, or every position lies half a pixel past the point
clicked (ROIPatientPositionRevision, whose arithmetic and whose correction of
the measures made before are covered by IsiXROI's tests). This test checks
the wiring in the app:

* the plane of an image, which every conversion of these measures goes
  through, starts at the corner of the first pixel;
* a measure made now says its positions are the points clicked, in both
  places that make one, and nothing else makes a payload from scratch;
* a measure made before is brought up to date when it enters a viewer, before
  it is put on the images, with an image of the viewer standing for the
  images of a path only when the path is of that series;
* the interchange carries the revision both ways, so that a file written now
  is not taken back again when it is read.
"""
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
failures = []


def code(path):
    """A source without its comments, so that what they recall is not taken for code."""
    text = (root / path).read_text(encoding='utf-8')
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


length = code('Horos/Sources/HorosVolumeLengthROI.swift')
plane = block(length, 'static func plane(of pix: DCMPix?) -> ROIImagePlane?')
if 'ROIPatientPositionRevision.corner(ofFirstPixelCentre: origin, plane: plane)' not in plane:
    failures.append('the plane of an image does not start at the corner of its first pixel')
if not re.search(r'ROIImagePlane\(originX: origin\.x, y: origin\.y, z: origin\.z,', plane):
    failures.append('the plane of an image is not built from the corner')
for name in ('patientPoint(_ point: NSPoint, pix: DCMPix!)', 'projectPoint(_ point: [Any]!, pix: DCMPix!, depth: UnsafeMutablePointer<Double>!)'):
    if 'plane(of: pix)' not in block(length, name):
        failures.append('%s does not go through the plane of the image' % name.split('(')[0])

update = block(length, 'func bringPositionsUpToDate(with image: DCMPix?)')
if not update:
    failures.append('HorosVolumeLengthROI: no bringPositionsUpToDate(with:)')
else:
    if '!ROIPatientPositionRevision.isCurrent(payload)' not in update:
        failures.append('a measure that is up to date is looked at again')
    if 'series == payload["series"] as? String' not in update:
        failures.append('an image of another series stands for the images of the measure')
    if 'ROIPatientPositionRevision.upToDate(payload, seriesPlane: seriesPlane)' not in update or 'volumeLength = updated' not in update:
        failures.append('the positions taken back are not kept')

attach = block(code('Horos/Sources/ViewerVolumeLengths.swift'), 'static func attach(_ roi: HorosVolumeLengthROI, movieIndex: Int, in viewer: ViewerController)')
asked, listed = attach.find('roi.bringPositionsUpToDate(with: viewer.horos_pixList(at: movieIndex)?.firstObject as? DCMPix)'), attach.find('slices.list(at: index)?.add(roi)')
if not 0 < asked < listed:
    failures.append('a measure is not brought up to date before it is put on the images of its time point')

marked = 'ROIPatientPositionRevision.key: NSNumber(value: ROIPatientPositionRevision.current)'
makers = {'Horos/Sources/DCMView+LengthClick.swift': 'a Length', 'Horos/Sources/VolumePathROI.swift': 'a path'}
for path, what in makers.items():
    text = code(path)
    if text.count('"version": NSNumber(value: 1)') != 1 or marked not in text:
        failures.append('%s made now does not say its positions are the points clicked' % what)
for source in sorted((root / 'Horos/Sources').glob('*.swift')):
    relative = str(source.relative_to(root))
    if relative not in makers and re.search(r'"version": NSNumber\(value: 1\), "id":', code(relative)):
        failures.append('%s makes a measure in the patient without its revision' % relative)

document = code('Modules/IsiXROI/Sources/ROIInterchangeDocument.swift')
for record, what in (('public struct VolumeLength', 'a Length'), ('public struct VolumePath', 'a path')):
    if 'public var positionRevision: Int?' not in block(document, record):
        failures.append('the interchange does not carry the revision of %s' % what)
path = document[document.find('public struct VolumePath'):]
if 'payload[ROIPatientPositionRevision.key] = positionRevision' not in path or \
        'positionRevision: (payload[ROIPatientPositionRevision.key] as? NSNumber)?.intValue' not in path:
    failures.append('the revision of a path is lost between its payload and the interchange')

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: the measures kept in the patient convert from the corner of the first pixel, say so when made, '
      'and are brought up to date when one made before enters a viewer')
