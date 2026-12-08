#!/usr/bin/env python3
"""An open polygon drawn through several slices shows its length in 3D.

The vertices of an open polygon can be clicked on different images of a series:
the ROI goes with the image shown while it is drawn, and each click records its
slice. The outline is then the projection of a path through the volume, and its
"Length" leaves out the distance between the slices. "3D Length" adds it. It
used to appear only with the outline's smoothing turned off, which is not the
default, so a reader tracing a tortuous structure saw the projected length
alone. ROIPathAcrossSlices measures the path along the outline as it is drawn,
smoothed or not (IsiXROI's tests cover the arithmetic); this test checks that:

* the label asks it with the ROI's own smoothing and the sampling the other
  measurements use, and no longer depends on the smoothing preference;
* a click that falls on the last vertex, made on another slice, adds a vertex
  to an open polygon instead of ending it: a structure that runs through the
  slices is there on the next one. On the same slice it still ends the drawing.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text  # noqa: E402

root = Path(__file__).resolve().parents[1]
label = source_text('ROI+Label')
interaction = source_text('ROI+Interaction')
geometry = source_text('ROI+Geometry')
rule = (root / 'Modules/IsiXROI/Sources/ROIPathAcrossSlices.swift').read_text(encoding='utf-8')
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


open_polygon = body(label, 'func labelOpenPolygon(_ splinePoints: NSMutableArray)')
call = re.search(r'ROIPathAcrossSlices\.length\((.*?)\)\s*\{', open_polygon, re.S)
if not call:
    failures.append('labelOpenPolygon no longer asks ROIPathAcrossSlices for the length across slices')
else:
    for argument in ('of: ROI.points(of: _points)', 'smoothed: self.isSpline', 'scale: Double(ROI.measurementSplineScale)',
                     'spacingX: _pixelSpacingX', 'spacingY: _pixelSpacingY', 'sliceInterval:'):
        if argument not in call.group(1):
            failures.append('the length across slices is asked without `%s`' % argument)
    if '"3D Length: %@"' not in open_polygon[call.end():]:
        failures.append('the length across slices is not shown as "3D Length"')
if 'splineForROI' in open_polygon:
    failures.append('the 3D length depends on the smoothing preference again: with the default, it never shows')

# One sampling for the outline measured and for the path across slices.
if 'return splinePoints(ROI.measurementSplineScale)' not in geometry:
    failures.append('splinePoints() no longer samples at ROI.measurementSplineScale; the two lengths would differ')

down = body(interaction, 'func mouseRoiDown(in point: NSPoint, _ slice: Int32, _ scale: Float) -> Bool')
click = re.search(r'else if !ROI\.isNear\(_points\.lastObject, pt, near, viewPixelRatio\)\s*\|\|\s*'
                  r'ROIPathAcrossSlices\.addsVertexOverLast\((.*?)\)\s*\{\s*_points\.add\(MyPoint\(point: pt\)\)\s*'
                  r'_zPositions\.add\(NSNumber\(value: slice\)\)', down, re.S)
if not click:
    failures.append('a click on the last vertex made on another slice no longer adds a vertex with its slice')
else:
    for argument in ('type: Int(_type.rawValue)', '_zPositions.lastObject', 'clickSlice: slice'):
        if argument not in click.group(1):
            failures.append('addsVertexOverLast is asked without `%s`' % argument)

# A vertex repeated over the last one cannot be smoothed: the outline is then
# its points, with no segment known for them, and a point added on the outline
# goes in with the slice on screen, so that the slices stay one per point.
geometry = (root / 'Horos/Sources/ROI+Geometry.swift').read_text()
spline = body(geometry, 'public func splinePoints(_ scale: Float, correspondingSegmentArray: '
                        'AutoreleasingUnsafeMutablePointer<NSMutableArray?>?) -> NSMutableArray!')
unsmoothed, segments = spline.find('if newPoints.count == 0 { return self.points }'), spline.find('correspondingSegmentArray.pointee = segments')
if not 0 <= unsmoothed < segments:
    failures.append('an outline that cannot be smoothed is given back with a list of segments')
add = body(interaction, 'public func addPointUnderMouse(_ pt: NSPoint, scale: Float)')
for needed, what in (
        ('ROIOutlineInsertion.segmentsTested(outline: count, smoothed: segments != nil, closed: _type != .tOPolygon)',
         'a click is not tested against the segments the outline has, smoothed or not'),
        ('let at = ROIOutlineInsertion.index(tested: i, segments: segments, vertices: _points.count)',
         'a point is added on the outline at a place other than after the segment clicked'),
        ('_zPositions.insert(NSNumber(value: Int32(view?.curImage ?? 0)), at: at)', 'a point added on the outline has no slice'),
):
    if needed not in add:
        failures.append(what)
if not 0 <= add.find('_zPositions.insert(') < add.find('_points.insert(MyPoint(point: pt), at: at)'):
    failures.append('the slice of a point added on the outline is not kept with the point')

# The open polygon's ToolMode (DCMView.h).
tool_modes = (root / 'Horos/Sources/DCMView.h').read_bytes().decode('latin1')
if not re.search(r'\btOPolygon\s*,\s*//\s*10\b', tool_modes):
    failures.append('tOPolygon is no longer 10 in DCMView.h; update ROIPathAcrossSlices.tool')
if 'public static let tool = 10' not in rule:
    failures.append('the tool measured across slices changed; check this test and the module tests')

run = subprocess.run(['swift', 'test', '--package-path', str(root / 'Modules'), '--filter', 'ROIPathAcrossSlicesTests'],
                     capture_output=True, text=True)
if run.returncode:
    sys.stderr.write(run.stdout[-4000:] + run.stderr[-4000:])
    failures.append('ROIPathAcrossSlicesTests failed')

if failures:
    print('FAIL:')
    for failure in failures:
        print('  ' + failure)
    raise SystemExit(1)
print('ok')
