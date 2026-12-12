#!/usr/bin/env python3
"""ROIs saved or copied on another pixel spacing are placed by one rule, and said.

A ROI from a .rois_series or .roi archive, or pasted, carries the pixel spacing
and origin of the image it was saved or copied on. On an image with a position
in the patient it keeps its size and place in millimetres from the image
origin (`setOriginAndSpacing` rescales its points); on a projection
radiograph, which has no such position, it stays on the pixels it was drawn
on and takes the image's spacing and origin as they are. Either way, when the
two spacings differ, the warning after the import or the paste gives both and
says which way the ROI was placed.

This runs the real ViewerROIInterchange.place(_:on:), place(_:on:from:noting:) and
apply(_:rois:in:) on stand-ins, the doubles of the JSON round-trip harness
(test-roi-text-json-roundtrip.py, read from that file, not run), with an image
that says whether it has a position in the patient. The ROI double records
whether it was rescaled. apply's warning has no window here, so it is read in
the lines it logs.
"""
import ast
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402  - ROIInterchange.swift writes IsiXROI's ROIInterchangeDocument

sources = ['ViewerController+ROIInterchange.swift', 'ROIInterchange.swift', 'ROIAssociation.swift',
           'ROIArchiveFormat.swift', 'ROIIntersliceGeometry.swift', 'RestrictedUnarchiver.swift',
           'ViewerROIInterchange.swift']


def roundtrip_doubles():
    """The `doubles` source of the JSON round-trip harness."""
    tree = ast.parse((root / 'tests/test-roi-text-json-roundtrip.py').read_text(encoding='utf-8'))
    for node in tree.body:
        if isinstance(node, ast.Assign) and any(getattr(t, 'id', None) == 'doubles' for t in node.targets):
            return ast.literal_eval(node.value)
    raise SystemExit('FAIL: test-roi-text-json-roundtrip.py has no doubles to reuse')


def roi_slices():
    text = (root / 'Horos/Sources/ViewerController+ROIState.swift').read_text(encoding='utf-8')
    start = text.index('@MainActor struct ViewerROISlices {')
    return text[start:text.index('\n}\n', start) + 3]


interchange = (root / 'Horos/Sources/ViewerROIInterchange.swift').read_text(encoding='utf-8')
# Whether an image has a position in the patient: the interchange reads it
# through ROIPlacementImage while its own harness's DCMPix does not declare it.
if 'protocol ROIPlacementImage' in interchange:
    position = 'extension DCMPix: ROIPlacementImage {\n    public var isOriginDefined: Bool { !projections.contains { $0 === self } }\n}\n'
else:
    position = 'extension DCMPix {\n    public var isOriginDefined: Bool { !projections.contains { $0 === self } }\n}\n'

extra = r'''
import AppKit

/// The images that have no position in the patient: projection radiographs.
/// Held, not identified by address, which a freed image would hand on.
var projections: [DCMPix] = []
''' + position

main = r'''
import AppKit

var failures: [String] = []
func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { failures.append(message()) } }

/// A ROI that counts the calls that rescale it to the millimetres of an image.
final class RecordingROI: ROI {
    var rescaled = 0
    override func setOriginAndSpacing(_ sx: Float, _ sy: Float, _ origin: NSPoint) {
        rescaled += 1
        super.setOriginAndSpacing(sx, sy, origin)
    }
}

func points(_ roi: ROI) -> [NSPoint] { (roi.points ?? NSMutableArray()).map { ($0 as! MyPoint).point } }
let drawn = [NSMakePoint(100, 200), NSMakePoint(3000, 2400)]

/// A ROI drawn on a 0.124 mm image whose corner is at (0, 0).
func saved(_ spacing: Double = 0.124) -> RecordingROI {
    let roi: RecordingROI = RecordingROI(type: .tOPolygon, Float(spacing), Float(spacing), NSMakePoint(0, 0))
    roi.name = "field"
    roi.points = NSMutableArray(array: drawn.map { MyPoint($0) })
    return roi
}

/// A 0.125 mm image; a projection has no position in the patient.
func image(projection: Bool, spacing: Double = 0.125) -> DCMPix {
    let pix = DCMPix(sop: projection ? "dx-1" : "ct-1", number: 1, z: 0)
    pix.pixelSpacingX = spacing
    pix.pixelSpacingY = spacing
    pix.originX = -200
    pix.originY = -150
    if projection { projections.append(pix) }
    return pix
}

// place(_:on:): a projection keeps the pixels, a placed image the millimetres.
let dx = image(projection: true)
let onDX = saved()
check(ViewerROIInterchange.place(onDX, on: dx) == true, "a projection does not say the ROI kept its pixels")
check(onDX.rescaled == 0, "a ROI on a projection was rescaled to millimetres")
check(points(onDX) == drawn, "a ROI on a projection moved off its pixels: \(points(onDX))")
check(onDX.pixelSpacingX == 0.125 && onDX.pixelSpacingY == 0.125, "a ROI on a projection did not take the image's spacing")
check(onDX.imageOrigin == NSMakePoint(-200, -150), "a ROI on a projection did not take the image's origin: \(onDX.imageOrigin)")

let ct = image(projection: false)
let onCT = saved()
check(ViewerROIInterchange.place(onCT, on: ct) == false, "an image with a position in the patient says the ROI kept its pixels")
check(onCT.rescaled == 1, "a ROI on an image placed in the patient was not rescaled to its millimetres (\(onCT.rescaled) calls)")

let unknown = image(projection: true, spacing: 0)
let onUnknown = saved()
check(ViewerROIInterchange.place(onUnknown, on: unknown) == false && onUnknown.rescaled == 1,
      "an image without a spacing does not take the ROI by setOriginAndSpacing")

// place(_:on:from:noting:): what a .roi file loaded on the displayed image,
// or a paste, says of a ROI of another spacing.
func noted(_ roi: ROI, on pix: DCMPix?, from fileName: String) -> ROISpacingChange? {
    var changes: [ROISpacingChange] = []
    ViewerROIInterchange.place(roi, on: pix, from: fileName, noting: &changes)
    precondition(changes.count <= 1)
    return changes.first
}
// The ROI double keeps its spacing as a Float, as an archived ROI was written.
func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-6 } ?? false }
let fromFile = noted(saved(), on: dx, from: "QC.roi")
check(fromFile?.fileName == "QC.roi" && fromFile?.keptPixels == true
      && near(fromFile?.savedPixelSpacingX, 0.124) && near(fromFile?.savedPixelSpacingY, 0.124)
      && near(fromFile?.openPixelSpacingX, 0.125) && near(fromFile?.openPixelSpacingY, 0.125),
      "a .roi of 0.124 mm on a 0.125 mm projection is noted as \(String(describing: fromFile))")
let pasted = noted(saved(0.25), on: ct, from: "")
check(pasted?.fileName == "" && pasted?.keptPixels == false && near(pasted?.savedPixelSpacingX, 0.25),
      "a ROI copied at 0.25 mm and pasted on a placed image is noted as \(String(describing: pasted))")
check(noted(saved(0.125), on: dx, from: "same.roi") == nil, "the same spacing is noted as a change")
check(noted(saved(0.12505), on: dx, from: "same.roi") == nil, "a spacing within the tolerance is noted as a change")
let alone = saved()
check(noted(alone, on: nil, from: "QC.roi") == nil && alone.rescaled == 0 && points(alone) == drawn,
      "a ROI without an image to go on was moved or noted")

// apply(_:rois:in:): a .rois_series saved at 0.124 mm on a 0.125 mm image.
func viewer(with pix: DCMPix) -> ViewerController {
    let viewer = ViewerController()
    viewer.pixes = [NSMutableArray(array: [pix])]
    viewer.rois = [NSMutableArray(array: [NSMutableArray()])]
    return viewer
}
for projection in [true, false] {
    let pix = image(projection: projection)
    let open = viewer(with: pix)
    let roi = saved()
    var content = ViewerROIInterchange.ArchiveContent()
    ViewerROIInterchange.appendMovie([[roi]], movie: 0, fileName: "QC.rois_series", to: &content)
    do {
        try ViewerROIInterchange.apply(content.items, rois: content.rois, in: open)
    } catch {
        failures.append("a .rois_series of another spacing was refused (projection: \(projection)): \((error as NSError).localizedDescription)")
        continue
    }
    let placed = (open.roiList(0).object(at: 0) as! NSArray).compactMap { $0 as? RecordingROI }
    check(placed.count == 1, "the import placed \(placed.count) ROIs, not one (projection: \(projection))")
    if projection {
        check(placed.first.map { $0.rescaled == 0 && points($0) == drawn } == true,
              "the imported ROI left its pixels on a projection: \(placed.first.map(points) ?? [])")
    } else {
        check(placed.first?.rescaled == 1, "the imported ROI was not rescaled to millimetres on an image placed in the patient")
    }
}

if failures.isEmpty {
    print("PASS: on another pixel spacing a projection keeps the ROI on its pixels and an image placed in the patient its millimetres; .roi, paste and .rois_series note both spacings and the way")
}
for failure in failures { print("FAIL: \(failure)") }
exit(failures.isEmpty ? 0 : 1)
'''

if not shutil.which('xcrun'):
    print('SKIP: xcrun is not available')
    sys.exit(2)

with tempfile.TemporaryDirectory(prefix='horos-roi-placement-') as tmp:
    tmp = Path(tmp)
    for name in sources:
        (tmp / name).write_bytes((root / 'Horos/Sources' / name).read_bytes())
    (tmp / 'Doubles.swift').write_text(roundtrip_doubles() + roi_slices())
    (tmp / 'Placement.swift').write_text(extra)
    (tmp / 'main.swift').write_text(main)
    build = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', '-default-isolation', 'MainActor',
                            *isix_modules.module_flags('IsiXROI', tmp / 'modules'),
                            *[str(tmp / n) for n in sources],
                            str(tmp / 'Doubles.swift'), str(tmp / 'Placement.swift'), str(tmp / 'main.swift'),
                            '-o', str(tmp / 'harness')],
                           capture_output=True, text=True)
    if build.returncode != 0:
        print((build.stdout + build.stderr)[-6000:])
        print('FAIL: the harness does not compile')
        sys.exit(1)
    run = subprocess.run([str(tmp / 'harness')], capture_output=True, text=True, timeout=120)
    print(run.stdout.strip())
    # apply's warning has no window: its lines are only logged.
    logged = [line for line in run.stderr.splitlines() if 'ROI association: QC.rois_series:' in line]
    kept = [line for line in logged if 'The ROIs stay on the same pixels, as the image has no position in the patient.' in line]
    millimetres = [line for line in logged if 'The ROIs keep their size and position in millimetres.' in line]
    if run.returncode != 0:
        if run.stderr.strip():
            print(run.stderr.strip()[-2000:])
        sys.exit(1)
    if len(kept) != 1 or len(millimetres) != 1 or not all(('0.1240' in l or '0,1240' in l) and ('0.1250' in l or '0,1250' in l)
                                                        for l in logged):
        print(run.stderr.strip()[-2000:])
        print('FAIL: the import does not warn once of each way of placing, with both spacings')
        sys.exit(1)
    print('PASS: the .rois_series import warns with both spacings, on a projection and on an image placed in the patient')
