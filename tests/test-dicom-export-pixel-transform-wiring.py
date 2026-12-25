#!/usr/bin/env python3
"""Every DICOM export tells the exporter how its pixels stand to its source.

DICOMExport writes its pixels over the attributes of a source file. What that
file placed in its own rows and columns (the display shutter, the overlay
planes, the letters of Patient Orientation) holds only for the source image in
place: the rules (SecondaryCaptureExport, in IsiXDICOMFile, with their own
tests) drop or rewrite them by the exporter's `pixelTransform`, which lasts one
write. The rules can tell a plane of its own from the orientation it is given,
but not a plane that has the orientation and the matrix of the source slice (an
axial plane cut through an axial series, exported at the size of its slices),
nor a mirrored image, a thick slab or a fusion: the callers say so.

Checked in the sources, with no build:

- the exporter goes back to the source's own pixels after each write, and
  clears the geometry of an earlier image on request;
- the 2D viewer's export and the capture of a view say what the view shows:
  flipped and turned as it is, a slab or a fusion as other values, a picture
  of the screen that is zoomed or panned as out of the source's place, a view
  of a 3D window as a plane of its own, several viewers side by side as no plane;
  with the sides of the patient the image has once its series is mirrored or
  turned in its pixels, which its file does not say;
- the exports of the 3D windows (the volume rendering and the planes cut by
  it, the surface rendering, the fly-through, the volume of a ROI, the views
  of the endoscopy, the orthogonal planes, the sections across a curved path)
  say theirs is a plane of its own, before they write;
- the exporters that are kept (the volume rendering, the surface rendering,
  the orthogonal planes) clear what an earlier export left of orientation,
  position, thickness and spacing;
- the exports that keep the modality of the source say the unit of the image
  shown, for one write: a map of a CT is not always in Hounsfield units;
- the writers of computed values on the grid of a source image (the synthetic
  diffusion image, the derived images a plugin gives) say, before each write,
  that the values are not that image's.
"""
from pathlib import Path
import sys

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


# The exporter.
exporter = code('DICOMExport.swift')
write = block(exporter, 'func writeDCMFile(_ dstPath: String!, withExportDCM dcmExport: DCMExportPlugin!)')
if 'defer { pixelTransform = .identity }' not in write:
    failures.append('a write does not give the exporter back the pixels of its source: the next image written '
                    'by the same exporter would be taken as mirrored or reformatted as this one')
if 'pixelTransform = .reformatted' not in block(exporter, 'final func writeNextAsPlaneOfItsOwn()'):
    failures.append('writeNextAsPlaneOfItsOwn no longer says the pixels are reformatted')
if 'pixelTransform = SecondaryCaptureExport.PixelTransform.identity.derived()' \
        not in block(exporter, 'final func writeNextAsDerivedValues()'):
    failures.append('writeNextAsDerivedValues no longer says the pixels hold other values than the source image\'s, '
                    'on its rows and columns')
cleared = block(exporter, 'final func clearGeometry()')
for kept in ['horos_orientation = [0, 0, 0, 0, 0, 0]', 'horos_positionSet = false', 'horos_slicePositionSet = false',
             'horos_sliceThickness = 0', 'horos_spacingX = 0', 'horos_spacingY = 0']:
    if kept not in cleared:
        failures.append('clearGeometry leaves what an earlier image set: ' + kept.split(' = ')[0])
image = block(exporter, 'final func currentImage()')
if 'transform: rotateRawDataBy90degrees ? pixelTransform.turnedClockwise() : pixelTransform' not in image:
    failures.append('the image written does not carry the transform of its pixels, turned when the export turns them')

# The 2D viewer and the capture of a view.
capture = code('ViewSecondaryCapture.swift')
said = block(capture, 'static func pixelTransform(of view: DCMView, screenCapture: Bool, samplesPerPixel: Int)')
for needed, what in [
        ('view.windowController() as? Window3DController != nil', 'a view of a 3D window as a plane of its own'),
        ('content = .ownPlane', 'a view of a 3D window as a plane of its own'),
        ('(view.curDCM?.stack ?? 1) > 1', 'a thick slab as other values'),
        ('screenCapture && view.blending != nil', 'a fusion in a picture of the screen as other values'),
        ('screenCapture && samplesPerPixel == 3 && (view.scaleValue != 1 || view.origin != .zero)',
         'a picture of the screen, zoomed or panned, as out of the place of the source'),
        ('|| movedPicture', 'a picture of the screen, zoomed or panned, as out of the place of the source'),
        ('content = .derivedImage', 'a slab or a fusion as other values'),
        ('xFlipped: view.xFlipped, yFlipped: view.yFlipped', 'the flips of the view'),
        ('rotation: view.rotation, showing: content', 'the turn of the view'),
        ('transform.shownPatientOrientation = view.curDCM?.patientOrientation',
         'the sides of a series mirrored or turned in its pixels')]:
    if needed not in said:
        failures.append('the transform of a view does not say ' + what)
# The letters the image keeps as its series is moved, and empty rather than none when they cannot be said.
if 'dcm.patientOrientation = sides' not in code('ViewerController+SeriesTransforms.swift') \
        or 'patientOrientation.map { transform.patientOrientation($0, anatomy: anatomicalOrientation) ?? "" }' \
        not in block(code('DCMPix+ImageAttributes.swift'), 'final func patientOrientation(movedBy operation'):
    failures.append('an image whose series is mirrored or turned does not keep the sides it has, for its export')
written = block(capture, 'func write(through exportDCM: DICOMExport?')
told = written.find('exportDCM?.pixelTransform = assembled ? .reformatted')
if not 0 < written.find('exportDCM?.clearGeometry()') < written.find('exportDCM?.setPixelData(') < told \
        or not told < written.find('exportDCM?.writeDCMFile('):
    failures.append('the capture of a view does not clear the geometry of an earlier image, then say how its '
                    'pixels stand to the source, before it writes')
if 'Self.pixelTransform(of: view, screenCapture: request.screenCapture, samplesPerPixel: spp)' not in written[told:]:
    failures.append('the capture of one view does not say what the view shows')

viewer = block(code('ViewerImageExporter.swift'), 'func writeDICOM(format: Int32, name: String?, allViewers: Bool')
all_viewers = viewer.find('exportDCM?.pixelTransform = .reformatted')
one_view = viewer.find('exportDCM?.pixelTransform = ViewSecondaryCapture.pixelTransform(of: imageView')
writes = viewer.find('exportDCM?.writeDCMFile(destination')
if not 0 < viewer.find('exportDCM?.clearGeometry()') < viewer.find('exportDCM?.setPixelData(') < all_viewers < one_view < writes:
    failures.append('the export of the 2D viewer does not clear the geometry of an earlier image, then say how '
                    'its pixels stand to the source (no plane for several views, what the view shows for one), '
                    'before it writes')
elif 'if !inOnePlane' not in viewer[viewer.rfind('\n', 0, all_viewers - 40):all_viewers]:
    failures.append('the export of the 2D viewer says "no plane" of more than the picture of several viewers or tiles')
# The plane of the last tile was written on the picture of the whole grid.
plane = viewer.find('if inOnePlane {')
placed = [viewer.find('exportDCM?.%s(' % call) for call in ('setSliceThickness', 'setSlicePosition', 'setOrientation', 'setPosition')]
if 'request.liesInOnePlane(allViewers: allViewers, twoDViewer: $0.is2DViewer(), rows: Int($0.rows), columns: Int($0.columns))' not in viewer \
        or plane < 0 or not all(plane < at < viewer.find('}', plane) for at in placed):
    failures.append('the export of the 2D viewer gives a plane to a picture of several viewers or tiles')

# The unit of the values: that of the image shown, for the exports that keep the modality of the source.
if any('defer { %s }' % reset not in write or needed not in image for reset, needed in (
        ('valueUnit = nil', 'valueUnit: valueUnit'), ('valuesAreCalculated = false', 'valuesAreCalculated: valuesAreCalculated'))):
    failures.append('a write does not carry the unit of its pixels, or leaves it to the next one')
for name, needed, count in [('ViewerImageExporter.swift', 'exportDCM?.setUnit(of: shown.map { $0?.curDCM })', 1),
                            ('OrthogonalMPRViewer.swift', 'exportDCM?.setUnit(of: [self.keyView()?.curDCM])', 1),
                            ('OrthogonalMPRPETCTViewer.swift', 'exportDCM?.setUnit(of: [curView?.curDCM])', 1),
                            ('CPRController.swift', 'dicomExport?.setUnit(of: [firstPix])', 2),
                            ('EndoscopyMPRView.swift', 'exportDCM.setUnit(of: [self.curDCM])', 1),
                            ('VRView+Export.swift', 'exportDCM.setUnit(of: [source])', 1)]:
    if code(name).count(needed) != count:
        failures.append('%s does not say the unit of the values it exports' % name)
if 'calculated: first.calculatedUnit)' not in code('ViewerImageExporter.swift'):
    failures.append('the raw export does not say the unit of a calculated series')

# The 3D windows: each write is told, after its pixels and before it is made.
EXPORTS = [
    ('VRView+Export.swift', 'func writeDCMCurrentImage(in16bit fullDepth: Bool)', 'exportDCM', 1,
     'the volume rendering and the planes it cuts'),
    ('SRView+Export.swift', 'func endDCMExportSettings(_ sender: Any?)', 'exportDCM', 1, 'the surface rendering'),
    ('SRView+Export.swift', 'func endDCMExportSettings(_ sender: Any?)', 'sequence', 1,
     'the sequence of the surface rendering'),
    ('FlyThruController.swift', None, 'dcmSequence', 1, 'the fly-through'),
    ('ROIVolumeView.swift', None, 'exporter', 1, 'the volume of a ROI'),
    ('EndoscopyViewer.swift', None, 'exportDCM', 1, 'the four views of the endoscopy'),
    ('EndoscopyMPRView.swift', None, 'exportDCM', 1, 'a plane of the endoscopy'),
    ('OrthogonalMPRViewer.swift', None, 'exportDCM?', 1, 'the orthogonal planes'),
    ('OrthogonalMPRPETCTViewer.swift', None, 'exportDCM?', 1, 'the orthogonal planes of two series'),
]
for name, signature, variable, count, what in EXPORTS:
    text = code(name)
    body = block(text, signature) if signature else text
    told = body.count(variable + '.writeNextAsPlaneOfItsOwn()')
    if told != count:
        failures.append('the export of %s says %d time(s) that its pixels are a plane of their own, not %d'
                        % (what, told, count))
        continue
    at = body.find(variable + '.writeNextAsPlaneOfItsOwn()')
    pixels = body.rfind(variable + '.setPixelData(', 0, at)
    writes = body.find(variable + '.writeDCMFile(nil)', at)
    between = body[at:writes] if writes > 0 else ''
    if pixels < 0 or writes < 0 or variable + '.setPixelData(' in between or '\n    }\n' in between:
        failures.append('the export of %s does not say that its pixels are a plane of their own between its '
                        'pixels and its write' % what)

rendering = block(code('VRView+Export.swift'), 'func writeDCMCurrentImage(in16bit fullDepth: Bool)')
cleared = rendering.find('exportDCM.clearGeometry()')
if not 0 < rendering.find('exportDCM.setPixelData(') < cleared < rendering.find('exportDCM.setOrientation(&o)') \
        or not cleared < rendering.find('exportDCM.setPixelSpacing('):
    failures.append('the export of the volume rendering does not clear what an earlier export left of its '
                    'geometry before it sets its own')
surfaces = block(code('SRView+Export.swift'), 'func endDCMExportSettings(_ sender: Any?)')
if not 0 < surfaces.find('exportDCM.clearGeometry()') < surfaces.find('exportDCM.setOrientation(&o)'):
    failures.append('the export of the surface rendering, whose exporter is kept, leaves the orientation of an '
                    'earlier export when the preference no longer asks for one')

# The exporters of the orthogonal planes are kept: the views side by side, which
# set no plane, do not carry the one of an earlier view.
for name in ['OrthogonalMPRViewer.swift', 'OrthogonalMPRPETCTViewer.swift']:
    text = code(name)
    cleared = text.find('exportDCM?.clearGeometry()')
    if not 0 < cleared < text.find('exportDCM?.setPixelSpacing(imSpacing[0], imSpacing[1])') \
            or not cleared < text.find('exportDCM?.setOrientation(&o)', cleared):
        failures.append('the export of %s leaves the geometry of an earlier view on the views side by side' % name)

# A section across a curved path has an orientation and a position of its own,
# which may be those of the slice it is written over.
curved = code('CPRController.swift')
section = curved.find('dicomExport?.setPosition(&origin)')
told = curved.find('dicomExport?.writeNextAsPlaneOfItsOwn()', section)
if section < 0 or told < 0 or not told < curved.find('f = dicomExport?.writeDCMFile(nil)', section) \
        or curved[section:told].count('\n') > 2:
    failures.append('the sections across a curved path are not said to be planes of their own before each is written')

# Values computed on the grid of an image of the series, written over that
# image's file with its matrix, its orientation and its position: the rules
# cannot tell them from the image itself, so each write is told, after its
# pixels and before it is made.
DERIVED = [
    ('ViewerSyntheticDWI.swift', 'func export(_ source: Source, _ request: Request)', 'exporter.writeDCMFile(nil)', 1,
     'the synthetic diffusion image'),
    ('IsiXDatabaseAdapter.swift', 'func derivedImageWriter(for request: IsiXDerivedSeriesRequest)',
     'exporter.writeDCMFile(path)', 2, 'the derived images of a plugin'),
]
for name, signature, write, count, what in DERIVED:
    body = block(code(name), signature)
    # What is done for each image: in a loop, or in what the series' writer calls for each.
    loop = max(body.find('\n        for '), body.find('\n        return { index, folder in'))
    told = body.count('exporter.writeNextAsDerivedValues()')
    if told != count or body.count(write) != count:
        failures.append('the export of %s says %d time(s) that its values are derived, for %d write(s), not %d each'
                        % (what, told, body.count(write), count))
        continue
    at = 0
    for _ in range(count):
        at = body.find('exporter.writeNextAsDerivedValues()', at + 1)
        pixels = body.rfind('exporter.setPixelData(', 0, at)
        writes = body.find(write, at)
        between = body[at:writes] if writes > 0 else ''
        if not 0 < loop < pixels or writes < 0 or 'exporter.setPixelData(' in between or '}' in between \
                or '}' in body[pixels:at].split('\n', 1)[-1]:
            failures.append('the export of %s does not say that its values are derived between the pixels and the '
                            'write of each image' % what)
            break

# A picture written over a file of the study it is filed with gives no plane.
# Over a source the patient places the rules take that for a plane of its own;
# over a radiograph of the same matrix they cannot tell, so the write is told.
PICTURES = [
    ('StenosisCapture.swift', 'static func save(', 'export.', 'the picture of a stenosis measurement'),
    ('ClipboardImagePaste.swift', 'e.setSourceFile(sourceFile)', 'e.', 'a picture pasted from the clipboard'),
]
for name, anchor, exporter, what in PICTURES:
    text = code(name)
    at = text.find(anchor)
    told = text.find(exporter + 'writeNextAsPlaneOfItsOwn()', at)
    write = text.find(exporter + 'writeDCMFile(', at)
    if at < 0 or told < 0 or write < 0 or not told < write or text.count(exporter + 'writeDCMFile(') != 1:
        failures.append('%s is not said to be a plane of its own before it is written' % what)

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: each DICOM export says how its pixels stand to the source it writes over, for one write')
