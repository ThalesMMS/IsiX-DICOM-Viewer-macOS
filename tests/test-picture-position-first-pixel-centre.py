#!/usr/bin/env python3
"""A picture written as DICOM is positioned by the centre of its first pixel.

Image Position (Patient) is the centre of the first pixel of the picture. Two
things used to put it elsewhere:

* a capture of a view worked the position out from the corner where the
  picture starts on screen, half a pixel of the picture before that centre,
  along the rows and the columns;
* a plane of the 3D MPR and of the curved MPR is a picture the camera places
  by its upper-left corner, and it was read as an image from a file, whose
  position is already a centre: half a pixel of the plane more.

This test checks the wiring:

* the rule says which views show a picture placed by its corner, and gives
  the position of a picture as the point half a pixel in from its corner;
* a capture and its thumbnail, whose pixels are larger, go through the rule,
  and the base view's position of the mouse reads the image by it;
* the full-depth export of the volume view writes the centre of the first
  pixel, with the spacing it writes, and not the corner the camera gives;
* the size of the view is held for the export whatever the matrix chosen, so
  that the spacing and the position are read from the view the picture was
  rendered in.

The arithmetic of the centre is covered by IsiXImaging's tests
(MPRPlaneRules.pixelCentre).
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
    end = text.find('\n    }\n', at)
    return text[at:end if end > 0 else len(text)]


rule = code('Horos/Sources/PlanePictureOrigin.swift')
if 'view is MPRDCMView || view is CPRMPRDCMView ? MPRPlaneRules.originIsFirstPixelCentre : true' not in rule:
    failures.append('the rule does not tell the planes placed by their corner from the images read from files')
centre = block(rule, 'static func firstPixelCentre(')
if 'NSPoint(x: corner.x + pixel / 2, y: corner.y + pixel / 2)' not in centre or \
        'pixelCenter: isFirstPixelCentre(in: view)' not in centre:
    failures.append('the position of a picture is not the point half a pixel in from its corner, read by the view\'s rule')

capture = code('Horos/Sources/DCMView+Capture.swift')
for controller in ('MPRController', 'CPRController'):
    if 'emptyPix?.originIsFirstPixelCentre = MPRPlaneRules.originIsFirstPixelCentre' not in code(f'Horos/Sources/{controller}.swift'):
        failures.append(f'{controller} does not mark the origin of its generated images')
for path, expressions in {
    'ROI+Label': ['pixelCenter: image.originIsFirstPixelCentre'],
    'DCMView+Geometry': ['pixelCenter: oPix.originIsFirstPixelCentre', 'pixelCenter: shown.originIsFirstPixelCentre'],
    'DCMView+Capture': ['dcm.originIsFirstPixelCentre', 'dcm.convertX(0.5, pixY: 0.5'],
    'DCMPix+Geometry': ['originIsFirstPixelCentre ? 0 : 0.5', 'newPix.originIsFirstPixelCentre = true'],
    'EndoscopyMPRView': ['origin: &position, spacing: &spacing', 'setPosition(&position)', 'setPixelSpacing(spacing[0], spacing[1])'],
}.items():
    source = code(f'Horos/Sources/{path}.swift')
    for expression in expressions:
        if expression not in source:
            failures.append(f'{path} does not use the geometry of the image: {expression}')
if 'PlanePictureOrigin.firstPixelCentre(of: self, corner: smartCroppedRect.origin, into: imOrigin)' not in capture:
    failures.append('a capture of a view is not positioned by the centre of its first pixel')
if re.search(r'toDICOMCoords: imOrigin, pixelCenter: true', capture):
    failures.append('a capture of a view still works its position out from the corner of the picture')
thumbnail = code('Horos/Sources/ViewSecondaryCapture.swift')
if 'PlanePictureOrigin.firstPixelCentre(of: view, corner: geometry.origin, pixel: 1 / CGFloat(geometry.rescale), into: &imOrigin)' \
        not in thumbnail:
    failures.append('the thumbnail of a capture is not positioned by the centre of its own first pixel')
# The square of the centre is what a plugin and the 3D windows ask; the capture
# of an image of the database holds the whole image, however wide.
if 'holdingImage: Bool = false' not in thumbnail or 'holding: holdingImage ? view.smartCrop() : nil' not in thumbnail:
    failures.append('the capture of a view is not the square of its centre unless it is asked to hold the image')
if 'holdingImage: true' not in block(code('Horos/Sources/DicomImage.swift'), 'func imageAsDICOMScreenCaptureOnMainActor('):
    failures.append('the capture of an image of the database leaves out the sides of a wide image')

for path in ('Horos/Sources/DCMView+MouseTracking.swift', 'Horos/Sources/DCMView+WindowLevel+Coordinates.swift'):
    text = code(path)
    if re.search(r'horos_mouseXPos[^\n]*pixelCenter: true', text) or \
            'pixelCenter: PlanePictureOrigin.isFirstPixelCentre(in: ' not in text:
        failures.append('%s: the position of the mouse takes every image\'s position for a centre' % path)

export = code('Horos/Sources/VRView+Export.swift')
written = block(export, 'func writeDCMCurrentImage(in16bit fullDepth: Bool)')
if 'getOrigin(&corner)' not in written or \
        'var position = MPRPlaneRules.pixelCentre(corner: corner, cosines: cos, spacing: spacing).map { Float($0) }' not in written:
    failures.append('the full-depth export does not write the centre of its first pixel')
if 'getOrigin(&position)' in written:
    failures.append('the full-depth export still writes the corner the camera gives as the position')
if 'exportDCM.setPixelSpacing(Float(spacing), Float(spacing))' not in written:
    failures.append('the full-depth export does not write the spacing its position is worked out with')
held = block(export, 'dynamic func setViewSizeToMatrix3DExport()')
if 'let current = frame' not in held or 'if frame != current { frame = current }' not in held or \
        'VRExportLayout(view: self, pixelSize: 0)' not in held:
    failures.append('the size of the view is not held for an export at the view\'s own size')

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: a capture, its thumbnail and the full-depth export are positioned by the centre of their first pixel, '
      'and the view keeps its size while its geometry is read')
