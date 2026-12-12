#!/usr/bin/env python3
"""A plugin is given a Length between slices and a path through the volume by their points in the patient.

Both ROIs are their points in millimetres; what they have for points on an
image is redone each time one is drawn, for the image shown then. The snapshot
a plugin of version 1 reads converted those, so `patientPoints` were the
projections on the image last drawn, not the endpoints or the vertices.

Source-level contract:

- the ROI interchange gives the stored points of the two classes, the path
  first (it is asked before the Length it may descend from), three finite
  coordinates each, and nothing for another ROI or an invalid payload;
- the snapshot takes its patient points from there when there are any, and
  its pixel points from where each projects on the image, by the geometry the
  plugin is given;
- any other ROI keeps the points it has on the image.
"""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
failures = []


def code(path):
    return '\n'.join(line.split('//')[0] for line in (root / path).read_text(encoding='utf-8').split('\n'))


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


vertices = block(code('Horos/Sources/ViewerROIInterchange.swift'), 'static func patientVertices(of roi: ROI) -> [[Double]]?')
path = vertices.find('roi as? VolumePathROI')
length = vertices.find('roi as? HorosVolumeLengthROI')
if not vertices:
    failures.append('the ROI interchange no longer gives the points a ROI keeps in the patient')
else:
    if path < 0 or length < 0 or not path < length:
        failures.append('the stored points are not read for a path through the volume and then for a Length between slices')
    if 'ROIInterchangeDocument.VolumePath.from(payload: $0)' not in vertices or 'volumeLengthEndpoints(payload)?.points' not in vertices \
            or 'HorosVolumeLengthROI.validPayload(payload)' not in vertices:
        failures.append('the stored points are not read as the ROI JSON export reads them')
    if '$0.count == 3' not in vertices or 'isFinite' not in vertices or 'return nil' not in vertices:
        failures.append('points that are not three finite coordinates each are not refused')

snapshot = block(code('Horos/Sources/IsiXViewerAdapter.swift'), 'func snapshot(_ roi: ROI, slice: Int, phase: Int, pix: DCMPix')
converted = snapshot.find('var patientPoints = points.map { geometry.patientPoint(of: $0) }')
stored = snapshot.find('if let vertices = ViewerROIInterchange.patientVertices(of: roi) {')
if converted < 0 or stored < 0 or not converted < stored:
    failures.append('the snapshot of a ROI does not take the points the ROI keeps in the patient over those of the image')
else:
    taken = block(snapshot[stored:], 'if let vertices')
    if 'patientPoints = vertices.map { IsiXVector3(x: $0[0], y: $0[1], z: $0[2]) }' not in taken:
        failures.append('the snapshot does not give the stored points as its patient points')
    if 'geometry.pixelPoint(of: $0)' not in taken:
        failures.append('the snapshot does not give, for pixel points, where each stored point projects on the image')
if 'points: points, patientPoints: patientPoints,' not in snapshot:
    failures.append('the snapshot is not made with the points it worked out')

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: a Length between slices and a path through the volume reach a plugin by their points in the patient')
