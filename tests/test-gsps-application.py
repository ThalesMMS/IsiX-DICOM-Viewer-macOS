#!/usr/bin/env python3
"""Synthetic GSPS applies VOI, transform and annotations; a missing reference is flagged.

The Horos series 'presentation state' is a zoom/window remembered on the database
object. That is not a DICOM Grayscale Softcopy Presentation State. This test
builds the documented subset in JSON (the same shape a GSPS file is flattened
to), applies it in Swift, and checks coordinates, matching and that the stored
pixels are not rewritten.

The view is turned as the state gives its image, whole: a vertical flip it had
goes, and the displayed area is framed after that (ViewerPresentationState.turn,
as it stands, over a stand-in of the view).
"""
from pathlib import Path
import json
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402
source = root / 'Horos/Sources/GSPSDocument.swift'
if not source.is_file():
    raise SystemExit('FAIL: Horos/Sources/GSPSDocument.swift is missing')

GSPS = '1.2.840.10008.5.1.4.1.1.11.1'
COLOR = '1.2.840.10008.5.1.4.1.1.11.2'
IMAGE = '1.2.840.10008.5.1.4.1.1.2'
SOP = '1.2.826.0.1.3680043.8.498.gsps-image'
MISSING = '1.2.826.0.1.3680043.8.498.gsps-absent'
FRAME_SOP = '1.2.826.0.1.3680043.8.498.gsps-frames'

HARNESS = r'''
import Foundation

func die(_ message: String) -> Never {
    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
    exit(1)
}

guard let path = CommandLine.arguments.dropFirst().first else {
    die("usage: gsps-test <case.json>")
}
let data = try Data(contentsOf: URL(fileURLWithPath: path))
guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
    die("case is not an object")
}
guard let gspsJSON = root["gsps"] else { die("missing gsps") }
let gspsData = try JSONSerialization.data(withJSONObject: gspsJSON)
guard let document = GSPSDocument(json: gspsData) else {
    die("GSPSDocument rejected the object")
}

if let expectSOP = root["expectUnsupportedSOP"] as? Bool, expectSOP {
    guard document.isSupportedSOPClass == false else { die("color PS was accepted as GSPS") }
}

var images: [GSPSAvailableImage] = []
if let raw = root["images"] as? [[String: Any]] {
    for item in raw {
        let image = GSPSAvailableImage()
        image.sopInstanceUID = item["sopInstanceUID"] as? String ?? ""
        image.frameNumber = (item["frameNumber"] as? NSNumber)?.intValue ?? 1
        image.columns = (item["columns"] as? NSNumber)?.intValue ?? 0
        image.rows = (item["rows"] as? NSNumber)?.intValue ?? 0
        if let b64 = item["pixels"] as? String,
           let pixels = Data(base64Encoded: b64) {
            image.pixelFingerprint = pixels
        }
        images.append(image)
    }
}

let result = document.apply(to: images)
var payload: [String: Any] = [
    "supportedSOP": document.isSupportedSOPClass,
    "sopClassUID": document.sopClassUID,
    "subset": GSPSDocument.documentedSubset,
    "unsupported": result.unsupportedFeatures,
    "missing": result.missingReferences.map { ref -> [String: Any] in
        ["sopInstanceUID": ref.sopInstanceUID, "frames": ref.frameNumbers]
    },
    "pixelsUnchanged": result.originalPixelsUnchanged,
    "presentations": result.presentations.map { pres -> [String: Any] in
        var item: [String: Any] = [
            "sopInstanceUID": pres.sopInstanceUID,
            "frameNumber": pres.frameNumber,
            "hasVOI": pres.hasVOI,
            "windowCenter": pres.windowCenter,
            "windowWidth": pres.windowWidth,
            "rotationDegrees": pres.rotationDegrees,
            "horizontalFlip": pres.horizontalFlip,
            "annotations": pres.annotations.map { a -> [String: Any] in
                [
                    "kind": a.kind,
                    "text": a.text ?? "",
                    "points": a.points.map { [$0.x, $0.y] },
                ]
            },
        ]
        if let area = pres.displayedArea {
            item["displayedArea"] = [
                "column": area.column,
                "row": area.row,
                "width": area.width,
                "height": area.height,
                "sizeMode": area.sizeMode,
            ]
        }
        if let table = pres.voiLUT {
            item["firstMapped"] = table.firstMapped
        }
        return item
    },
]
if let before = images.first?.pixelFingerprint, let after = result.pixelFingerprints.first {
    payload["fingerprintEqual"] = before == after
}
try FileHandle.standardOutput.write(JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]))
print()
'''


# The view shown, turned by a state.
presentation_state = (root / 'Horos/Sources/ViewerPresentationState.swift').read_text()


def member(start):
    at = presentation_state.index('    private static func %s(' % start)
    return presentation_state[at:presentation_state.index('\n    }\n', at) + 7]


TURNING = r'''
import AppKit
import IsiXImaging

final class DCMPix { let pwidth = 200, pheight = 100, pixelRatio = 1.0 }
final class DCMView {
    var log: [String] = []
    let curDCM: DCMPix? = DCMPix(), bounds = NSRect(x: 0, y: 0, width: 400, height: 300)
    var rotation: Float = 37 { didSet { log.append("turned") } }
    var xFlipped = false { didSet { log.append("turned") } }
    var yFlipped = false { didSet { log.append("turned") } }
    var scaleValue: Float = 1 { didSet { log.append("framed") } }
    var needsDisplay = false
    func convertToBacking(_ rect: NSRect) -> NSRect { rect }
    func setOriginX(_ x: Float, y: Float) { log.append("framed") }
}
enum ViewerSettingsPropagator { static func reframed(_ view: DCMView) {} }
enum State {
''' + member('turn').replace('private ', '') + member('frame') + r'''
}

var failures = 0
for degrees in [0, 90, 180, 270] {
    for mirrored in [false, true] {
        for wasMirrored in [false, true] {
            let view = DCMView(), state = GSPSImagePresentation()
            (view.xFlipped, view.yFlipped) = (wasMirrored, true)
            view.log = []
            state.rotationDegrees = degrees
            state.horizontalFlip = mirrored
            state.displayedArea = GSPSDisplayedArea.fullImage(columns: 200, rows: 100)
            State.turn(view, as: state)
            if (view.rotation, view.xFlipped, view.yFlipped) != (Float(degrees), mirrored, false) {
                failures += 1
                print("rotation \(degrees), flip \(mirrored): a view flipped vertically shows \(view.rotation), \(view.xFlipped), \(view.yFlipped)")
            }
            let framed = view.log.firstIndex(of: "framed"), turned = view.log.lastIndex(of: "turned")
            if framed == nil || turned == nil || framed! < turned! {
                failures += 1
                print("rotation \(degrees), flip \(mirrored): the area is framed before the view is turned: \(view.log)")
            }
            // 400 x 300 over 200 x 100, or over 100 x 200 on its side.
            if view.scaleValue != (degrees % 180 == 0 ? 2 : 1.5) { failures += 1; print("rotation \(degrees): the area is shown at \(view.scaleValue)") }
        }
    }
}
exit(failures == 0 ? 0 : 1)
'''


def turned_view(tmpdir: Path) -> str:
    """What a view turned by a state shows wrong; empty for nothing."""
    folder = tmpdir / 'turning'
    folder.mkdir()
    (folder / 'main.swift').write_text(TURNING)
    built = subprocess.run(['xcrun', 'swiftc', str(root / 'Horos/Sources/VOILookupTable.swift'), str(source), str(folder / 'main.swift'),
                            *isix_modules.module_flags('IsiXImaging', folder / 'modules'), '-o', str(folder / 'turning')],
                           capture_output=True, text=True)
    if built.returncode:
        return 'the turning of the view does not compile:\n' + built.stderr[-3000:]
    ran = subprocess.run([str(folder / 'turning')], capture_output=True, text=True, timeout=60)
    return ran.stdout or ('' if ran.returncode == 0 else 'exit %d' % ran.returncode)


def run_case(tmpdir: Path, case: dict) -> dict:
    case_path = tmpdir / 'case.json'
    case_path.write_text(json.dumps(case))
    binary = tmpdir / 'gsps-test'
    if not binary.exists():
        # In one module with the overlay it imports in the application.
        document = tmpdir / 'GSPSDocument.swift'
        document.write_text(source.read_text().replace('import IsiXImaging\n', ''))
        subprocess.run([
            'xcrun', 'swiftc',
            str(root / 'Horos/Sources/VOILookupTable.swift'),
            str(root / 'Modules/IsiXImaging/Sources/PresentationStateOverlay.swift'),
            str(document),
            str(tmpdir / 'main.swift'),
            '-o', str(binary),
        ], check=True)
    out = subprocess.run([str(binary), str(case_path)], check=True, capture_output=True, text=True)
    return json.loads(out.stdout)


def pixels(values):
    return __import__('base64').b64encode(bytes(values)).decode('ascii')


failures = []

with tempfile.TemporaryDirectory(prefix='horos-gsps-') as raw:
    tmp = Path(raw)
    (tmp / 'main.swift').write_text(HARNESS)

    subset = run_case(tmp, {
        'gsps': {
            'SOPClassUID': GSPS,
            'SOPInstanceUID': '1.2.gsps.1',
            'ReferencedSeriesSequence': [{
                'SeriesInstanceUID': '1.2.series',
                'ReferencedImageSequence': [{
                    'ReferencedSOPClassUID': IMAGE,
                    'ReferencedSOPInstanceUID': SOP,
                }],
            }],
        },
        'images': [],
    })
    text = subset['subset']
    for needle in (
        GSPS,
        'PIXEL',
        'DISPLAY',
        'POINT',
        'POLYLINE',
        'CIRCLE',
        'ELLIPSE',
        'Softcopy VOI LUT',
        'Displayed Area',
        'Spatial Transformation',
    ):
        if needle not in text:
            failures.append('documented subset does not name %r' % needle)

    for first in (-1024, 64512):
        lookup = run_case(tmp, {
            'gsps': {
                'SOPClassUID': GSPS,
                'ReferencedSeriesSequence': [{
                    'ReferencedImageSequence': [{'ReferencedSOPInstanceUID': SOP}],
                }],
                'SoftcopyVOILUTSequence': [{'VOILUTSequence': [{
                    'LUTDescriptor': [2, first, 16], 'LUTData': [0, 65535],
                }]}],
            },
            'images': [{'sopInstanceUID': SOP}],
        })
        if [p.get('firstMapped') for p in lookup['presentations']] != [first]:
            failures.append(f'VOI LUT changed the first mapped value {first}')

    # The table of a VOI LUT Sequence is not applied. The window that shows all
    # of its output (2046.5/4040 for this one, of 12 bits) is not one for the
    # image's values: the image has the window of the same item, or none, and
    # the notice names the table. Without one, nothing is said.
    table = [{'LUTDescriptor': [4, -160, 12], 'LUTData': [27, 500, 3500, 4066]}]
    window = {'WindowCenter': [40], 'WindowWidth': [400]}
    for voi, expected, named in (({'VOILUTSequence': table}, (False, 0, 0), True),
                                 ({'VOILUTSequence': table, **window}, (True, 40, 400), True),
                                 ({'VOILUTSequence': [], **window}, (True, 40, 400), False),
                                 (window, (True, 40, 400), False)):
        got = run_case(tmp, {'gsps': {'SOPClassUID': GSPS, 'SoftcopyVOILUTSequence': [voi],
                                      'ReferencedSeriesSequence': [{'ReferencedImageSequence': [{'ReferencedSOPInstanceUID': SOP}]}]},
                             'images': [{'sopInstanceUID': SOP, 'pixels': pixels([1, 2])}]})
        pres = got['presentations'][0]
        if (pres['hasVOI'], pres['windowCenter'], pres['windowWidth']) != expected:
            failures.append('VOI LUT item %s set the window %s' % (sorted(voi), pres))
        if [flag.startswith('VOI LUT Sequence is not applied') for flag in got['unsupported']] != [True] * named:
            failures.append('VOI LUT item %s gave the notices %s' % (sorted(voi), got['unsupported']))
        if not got['pixelsUnchanged']:
            failures.append('a VOI LUT Sequence changed the pixels')

    original = [10, 20, 30, 40, 50, 60, 70, 80]
    applied = run_case(tmp, {
        'gsps': {
            'SOPClassUID': GSPS,
            'SOPInstanceUID': '1.2.gsps.apply',
            'ReferencedSeriesSequence': [{
                'SeriesInstanceUID': '1.2.series',
                'ReferencedImageSequence': [{
                    'ReferencedSOPClassUID': IMAGE,
                    'ReferencedSOPInstanceUID': SOP,
                    'ReferencedFrameNumber': [1],
                }],
            }],
            'ImageRotation': 90,
            'ImageHorizontalFlip': 'Y',
            'SoftcopyVOILUTSequence': [{
                'WindowCenter': [40],
                'WindowWidth': [400],
            }],
            'DisplayedAreaSelectionSequence': [{
                'DisplayedAreaTopLeftHandCorner': [11, 11],
                'DisplayedAreaBottomRightHandCorner': [20, 20],
                'PresentationSizeMode': 'SCALE TO FIT',
            }],
            'GraphicAnnotationSequence': [{
                'GraphicObjectSequence': [
                    {
                        'GraphicAnnotationUnits': 'PIXEL',
                        'GraphicDimensions': 2,
                        'NumberOfGraphicPoints': 2,
                        'GraphicData': [10, 20, 30, 40],
                        'GraphicType': 'POLYLINE',
                    },
                    {
                        'GraphicAnnotationUnits': 'DISPLAY',
                        'GraphicDimensions': 2,
                        'NumberOfGraphicPoints': 1,
                        'GraphicData': [0.5, 0.5],
                        'GraphicType': 'POINT',
                    },
                    {
                        'GraphicAnnotationUnits': 'PIXEL',
                        'GraphicDimensions': 2,
                        'NumberOfGraphicPoints': 2,
                        'GraphicData': [8, 8, 8, 12],
                        'GraphicType': 'CIRCLE',
                    },
                    {
                        'GraphicAnnotationUnits': 'PIXEL',
                        'GraphicDimensions': 2,
                        'NumberOfGraphicPoints': 4,
                        'GraphicData': [2, 6, 10, 6, 6, 4, 6, 8],
                        'GraphicType': 'ELLIPSE',
                    },
                ],
                'TextObjectSequence': [{
                    'AnchorPointAnnotationUnits': 'PIXEL',
                    'UnformattedTextValue': 'GSPS label',
                    'AnchorPoint': [10, 20],
                    'AnchorPointVisibility': 'Y',
                }],
            }],
        },
        'images': [{
            'sopInstanceUID': SOP,
            'frameNumber': 1,
            'columns': 32,
            'rows': 32,
            'pixels': pixels(original),
        }],
    })
    if not applied['pixelsUnchanged'] or not applied.get('fingerprintEqual', True):
        failures.append('applying GSPS rewrote the stored pixels')
    if applied['missing']:
        failures.append('a referenced image that was present was reported missing: %s' % applied['missing'])
    if len(applied['presentations']) != 1:
        failures.append('expected one presentation, got %s' % applied['presentations'])
    else:
        pres = applied['presentations'][0]
        if not pres['hasVOI'] or abs(pres['windowCenter'] - 40) > 1e-9 or abs(pres['windowWidth'] - 400) > 1e-9:
            failures.append('VOI window 40/400 was not applied: %s' % pres)
        if pres['rotationDegrees'] != 90 or pres['horizontalFlip'] is not True:
            failures.append('spatial transform 90° + horizontal flip was not applied: %s' % pres)
        area = pres.get('displayedArea') or {}
        if area.get('column') != 10 or area.get('row') != 10 or area.get('width') != 10 or area.get('height') != 10:
            failures.append('displayed area 11\\11-20\\20 (1-based) did not become pixel rect 10,10,10x10: %s' % area)
        kinds = {a['kind']: a for a in pres['annotations']}
        line = kinds.get('POLYLINE')
        if not line or line['points'] != [[10, 20], [30, 40]]:
            failures.append('PIXEL polyline did not keep column\\row coordinates: %s' % line)
        point = kinds.get('POINT')
        if not point or abs(point['points'][0][0] - 15) > 1e-9 or abs(point['points'][0][1] - 15) > 1e-9:
            failures.append('DISPLAY 0.5\\0.5 was not the centre of the displayed area: %s' % point)
        circle = kinds.get('CIRCLE')
        if not circle or circle['points'][0] != [8, 8]:
            failures.append('CIRCLE centre was not kept in pixel space: %s' % circle)
        ellipse = kinds.get('ELLIPSE')
        if not ellipse or [2, 6] not in ellipse['points']:
            failures.append('ELLIPSE axis endpoints were not kept: %s' % ellipse)
        text = kinds.get('TEXT')
        if not text or text.get('text') != 'GSPS label' or text['points'] != [[10, 20]]:
            failures.append('text anchor was not applied at PIXEL 10\\20: %s' % text)

    missing = run_case(tmp, {
        'gsps': {
            'SOPClassUID': GSPS,
            'SOPInstanceUID': '1.2.gsps.missing',
            'ReferencedSeriesSequence': [{
                'SeriesInstanceUID': '1.2.series',
                'ReferencedImageSequence': [{
                    'ReferencedSOPClassUID': IMAGE,
                    'ReferencedSOPInstanceUID': MISSING,
                }],
            }],
            'SoftcopyVOILUTSequence': [{'WindowCenter': [1], 'WindowWidth': [2]}],
            'DisplayShutterSequence': [{'ShutterShape': 'RECTANGULAR'}],
            'CompoundGraphicSequence': [{'CompoundGraphicType': 'RECTANGLE'}],
            'MaskSubtractionSequence': [{'MaskOperation': 'AVG_SUB'}],
            'GraphicAnnotationSequence': [{
                'GraphicObjectSequence': [{
                    'GraphicAnnotationUnits': 'PIXEL',
                    'GraphicData': [0, 0, 1, 1],
                    'GraphicType': 'INTERPOLATED',
                }],
            }],
        },
        'images': [{
            'sopInstanceUID': SOP,
            'frameNumber': 1,
            'columns': 8,
            'rows': 8,
            'pixels': pixels(original),
        }],
    })
    missing_uids = [m['sopInstanceUID'] for m in missing['missing']]
    if MISSING not in missing_uids:
        failures.append('a GSPS that names an absent SOP Instance UID was not flagged')
    if missing['presentations']:
        failures.append('a missing reference still produced a presentation: %s' % missing['presentations'])
    if not missing['pixelsUnchanged'] or not missing.get('fingerprintEqual', True):
        failures.append('a missing reference changed the original pixels')
    joined = ' '.join(missing['unsupported']).upper()
    for flag in ('SHUTTER', 'COMPOUND', 'MASK', 'INTERPOLATED'):
        if flag not in joined:
            failures.append('unsupported %s was not flagged: %s' % (flag, missing['unsupported']))
    # The document is dictionaries, which keep no order, and Swift seeds its
    # hashing per process: the list is alphabetical, the same on every run.
    expected = [label + ' is not in the documented GSPS subset' for label in
                ('Compound Graphic', 'Display Shutter', 'Graphic Type INTERPOLATED', 'Mask Subtraction')]
    if missing['unsupported'] != expected:
        failures.append('unsupported features are not in alphabetical order: %s' % missing['unsupported'])
    case_path = tmp / 'case.json'
    orders = {tuple(json.loads(subprocess.run([str(tmp / 'gsps-test'), str(case_path)], check=True, capture_output=True,
                                              text=True).stdout)['unsupported']) for _ in range(8)}
    if len(orders) != 1:
        failures.append('unsupported features came out in %d orders over 8 runs: %s' % (len(orders), sorted(orders)))

    # A displayed area whose corners lie outside the image (PS 3.3 C.10.4): top
    # left -9\0 and bottom right 522\257 on 512 x 256 are the zero-based
    # rectangle from -10, -1, 532 wide and 258 high. A DISPLAY position is a
    # fraction of that rectangle, from its declared origin. Turned 90 degrees
    # and then flipped, the image is shown transposed: the first value of a
    # DISPLAY position runs down its rows, the second across its columns.
    outside = run_case(tmp, {
        'gsps': {'SOPClassUID': GSPS, 'SOPInstanceUID': '1.2.gsps.outside',
                 'ReferencedSeriesSequence': [{'SeriesInstanceUID': '1.2.series', 'ReferencedImageSequence': [
                     {'ReferencedSOPClassUID': IMAGE, 'ReferencedSOPInstanceUID': SOP}]}],
                 'DisplayedAreaSelectionSequence': [{'DisplayedAreaTopLeftHandCorner': [-9, 0],
                                                     'DisplayedAreaBottomRightHandCorner': [522, 257],
                                                     'PresentationSizeMode': 'SCALE TO FIT'}],
                 'ImageRotation': 90, 'ImageHorizontalFlip': 'Y',
                 'GraphicAnnotationSequence': [{'GraphicObjectSequence': [
                     {'GraphicAnnotationUnits': 'DISPLAY', 'GraphicDimensions': 2, 'NumberOfGraphicPoints': 1,
                      'GraphicData': [0, 0], 'GraphicType': 'POINT'},
                     {'GraphicAnnotationUnits': 'DISPLAY', 'GraphicDimensions': 2, 'NumberOfGraphicPoints': 2,
                      'GraphicData': [0.25, 0.75, 1, 1], 'GraphicType': 'POLYLINE'},
                     {'GraphicAnnotationUnits': 'DISPLAY', 'GraphicDimensions': 2, 'NumberOfGraphicPoints': 2,
                      'GraphicData': [0.5, 0.5, 0.5, 0.75], 'GraphicType': 'CIRCLE'},
                     {'GraphicAnnotationUnits': 'DISPLAY', 'GraphicDimensions': 2, 'NumberOfGraphicPoints': 4,
                      'GraphicData': [0.25, 0.5, 0.75, 0.5, 0.5, 0.25, 0.5, 0.75], 'GraphicType': 'ELLIPSE'}]}]},
        'images': [{'sopInstanceUID': SOP, 'frameNumber': 1, 'columns': 512, 'rows': 256, 'pixels': pixels(original)}],
    })
    if len(outside['presentations']) != 1:
        failures.append('the area outside the image gave %s' % outside['presentations'])
    else:
        pres = outside['presentations'][0]
        area = pres.get('displayedArea') or {}
        if [area.get(k) for k in ('column', 'row', 'width', 'height')] != [-10, -1, 532, 258]:
            failures.append('displayed area -9\\0 to 522\\257 did not keep its origin -10,-1 and size 532x258: %s' % area)
        kinds = {a['kind']: a['points'] for a in pres['annotations']}
        if kinds.get('POINT') != [[-10, -1]]:
            failures.append('DISPLAY 0\\0 is not the declared corner of the area: %s' % kinds.get('POINT'))
        if kinds.get('POLYLINE') != [[389, 63.5], [522, 257]]:
            failures.append('DISPLAY 0.25\\0.75 and 1\\1 are not placed in the declared area: %s' % kinds.get('POLYLINE'))
        if kinds.get('CIRCLE') != [[256, 128], [389, 128]]:
            failures.append('DISPLAY circle centre and rim are misplaced: %s' % kinds.get('CIRCLE'))
        if kinds.get('ELLIPSE') != [[256, 63.5], [256, 192.5], [123, 128], [389, 128]]:
            failures.append('DISPLAY ellipse endpoints are misplaced: %s' % kinds.get('ELLIPSE'))

    # DISPLAY positions are fractions of the area as it is shown, after the
    # state's rotation and flip (PS 3.3 C.10.4): the corners are written in
    # that order. On 200 x 100 the whole image, an area inside it, and a state
    # that has no displayed area; a PIXEL position is the same in all of them.
    def turned(rotation, flip, corners, x0, y0, width, height):
        graphics = [{'GraphicAnnotationUnits': units, 'GraphicDimensions': 2, 'NumberOfGraphicPoints': len(data) // 2,
                     'GraphicData': data, 'GraphicType': kind} for units, kind, data in (
                        ('DISPLAY', 'POINT', [0.05, 0.6]), ('DISPLAY', 'POLYLINE', [0.05, 0.6, 1, 0]),
                        ('DISPLAY', 'CIRCLE', [0.05, 0.6, 0.5, 0.5]),
                        ('DISPLAY', 'ELLIPSE', [0.05, 0.6, 0.45, 0.6, 0.25, 0.5, 0.25, 0.7]), ('PIXEL', 'POINT', [7, 9]))]
        gsps = {'SOPClassUID': GSPS, 'SOPInstanceUID': '1.2.gsps.turned', 'ImageRotation': rotation, 'ImageHorizontalFlip': flip,
                'ReferencedSeriesSequence': [{'ReferencedImageSequence': [{'ReferencedSOPInstanceUID': SOP}]}],
                'GraphicAnnotationSequence': [{'GraphicObjectSequence': graphics, 'TextObjectSequence': [
                    {'AnchorPointAnnotationUnits': 'DISPLAY', 'UnformattedTextValue': 'R', 'AnchorPoint': [0.05, 0.6]},
                    {'AnchorPointAnnotationUnits': 'PIXEL', 'UnformattedTextValue': 'P', 'AnchorPoint': [7, 9]}]}]}
        if corners:
            gsps['DisplayedAreaSelectionSequence'] = [{'DisplayedAreaTopLeftHandCorner': corners[0],
                                                       'DisplayedAreaBottomRightHandCorner': corners[1],
                                                       'PresentationSizeMode': 'SCALE TO FIT'}]
        got = run_case(tmp, {'gsps': gsps, 'images': [{'sopInstanceUID': SOP, 'frameNumber': 1, 'columns': 200, 'rows': 100}]})

        def place(x, y):
            x = 1 - x if flip == 'Y' else x
            across, down = {0: (x, y), 90: (y, 1 - x), 180: (1 - x, 1 - y), 270: (1 - y, x)}[rotation]
            return [x0 + across * width, y0 + down * height]
        expected = [[place(*pair) for pair in zip(g['GraphicData'][::2], g['GraphicData'][1::2])] for g in graphics[:-1]]
        expected += [[[7, 9]], [place(0.05, 0.6)], [[7, 9]]]
        points = [a['points'] for a in got['presentations'][0]['annotations']]
        if [len(p) for p in points] != [len(p) for p in expected] or any(
                abs(a - b) > 1e-6 for p, q in zip(points, expected) for c, d in zip(p, q) for a, b in zip(c, d)):
            failures.append('state turned %d, flip %s, corners %s: %s, expected %s' % (rotation, flip, corners, points, expected))
        return points[0][0]

    # Where the label at 0.05\\0.6 belongs, worked out by hand from the corners.
    by_hand = {(0, 'N'): (10, 60), (90, 'N'): (120, 95), (180, 'N'): (190, 40), (270, 'N'): (80, 5),
               (0, 'Y'): (190, 60), (90, 'Y'): (120, 5), (180, 'Y'): (10, 40), (270, 'Y'): (80, 95)}
    for (rotation, flip), hand in by_hand.items():
        def corners(l, t, r, b):
            order = [[l, t], [r, t], [r, b], [l, b]]
            start = (4 - rotation // 90 + (flip == 'Y')) % 4
            return order[start], order[(start + 2) % 4]
        for area, x0, y0, width, height in ((corners(1, 1, 200, 100), 0, 0, 200, 100), (None, 0, 0, 200, 100),
                                            (corners(21, 11, 60, 90), 20, 10, 40, 80)):
            label = turned(rotation, flip, area, x0, y0, width, height)
            if width == 200 and (abs(label[0] - hand[0]) > 1e-6 or abs(label[1] - hand[1]) > 1e-6):
                failures.append('DISPLAY 0.05\\0.6 turned %d, flip %s, came out at %s, not at %s' % (rotation, flip, label, hand))

    # A text goes to its anchor point or, without one, to the top left hand
    # corner of its bounding box, each in its own units; one that has neither
    # is not placed anywhere, and the notice says so.
    box = {'BoundingBoxTopLeftHandCorner': [120, 40], 'BoundingBoxBottomRightHandCorner': [180, 52]}
    share = {'BoundingBoxTopLeftHandCorner': [0.05, 0.6], 'BoundingBoxBottomRightHandCorner': [0.3, 0.7],
             'BoundingBoxAnnotationUnits': 'DISPLAY'}
    pixel = {'BoundingBoxAnnotationUnits': 'PIXEL'}
    for text, state, expected in (
            ({**box, **pixel}, {}, [120, 40]),
            (share, {}, [10, 60]),
            (share, {'ImageRotation': 0, 'ImageHorizontalFlip': 'Y'}, [190, 60]),
            ({**box, **pixel, 'AnchorPoint': [7, 9], 'AnchorPointAnnotationUnits': 'PIXEL'}, {}, [7, 9]),
            ({**share, 'AnchorPoint': [7, 9], 'AnchorPointAnnotationUnits': 'PIXEL'}, {}, [7, 9]),
            ({**box, **pixel, 'AnchorPoint': [0.5, 0.5], 'AnchorPointAnnotationUnits': 'DISPLAY'}, {}, [100, 50]),
            ({}, {}, None)):
        got = run_case(tmp, {'gsps': {'SOPClassUID': GSPS, **state,
                                      'ReferencedSeriesSequence': [{'ReferencedImageSequence': [{'ReferencedSOPInstanceUID': SOP}]}],
                                      'GraphicAnnotationSequence': [{'TextObjectSequence': [{'UnformattedTextValue': 'Node 8 mm', **text}]}]},
                             'images': [{'sopInstanceUID': SOP, 'columns': 200, 'rows': 100}]})
        placed = [(a['text'], [[round(v, 6) for v in p] for p in a['points']]) for a in got['presentations'][0]['annotations']]
        if placed != ([('Node 8 mm', [expected])] if expected else []):
            failures.append('text object %s %s is placed as %s, not at %s' % (text, state, placed, expected))
        if got['unsupported'] != ([] if expected else ['A text with neither an anchor point nor a bounding box is not shown']):
            failures.append('text object %s gave the notices %s' % (text, got['unsupported']))

    # A reference without Referenced Frame Number is to every frame of the
    # object (PS 3.3 10.3). The model has no inventory of the object's frames:
    # the object is missing when none of its frames is open, and no frame is
    # singled out. With frames named, each one that is not open is missing.
    def frames_case(named, open_frames):
        item = {'ReferencedSOPClassUID': IMAGE, 'ReferencedSOPInstanceUID': SOP}
        if named:
            item['ReferencedFrameNumber'] = named
        return run_case(tmp, {
            'gsps': {'SOPClassUID': GSPS, 'SOPInstanceUID': '1.2.gsps.frames',
                     'ReferencedSeriesSequence': [{'SeriesInstanceUID': '1.2.series', 'ReferencedImageSequence': [item]}],
                     'SoftcopyVOILUTSequence': [{'WindowCenter': [40], 'WindowWidth': [400]}]},
            'images': [{'sopInstanceUID': SOP, 'frameNumber': frame, 'columns': 8, 'rows': 8, 'pixels': pixels(original)}
                       for frame in open_frames],
        })
    for named, open_frames, missing_frames in (
            (None, [1], []), (None, [2], []), (None, [1, 2], []), (None, [], [[]]),
            ([1, 2], [1], [[2]]), ([1, 2], [2], [[1]]), ([1, 2], [1, 2], []), ([1, 2], [], [[1], [2]]), ([2], [1], [[2]])):
        got = frames_case(named, open_frames)
        if [m['frames'] for m in got['missing']] != missing_frames or any(m['sopInstanceUID'] != SOP for m in got['missing']):
            failures.append('reference to frames %s with frames %s open: missing %s, expected %s'
                            % (named or 'all', open_frames, got['missing'], missing_frames))
        applied_to = sorted(p['frameNumber'] for p in got['presentations'])
        expected = sorted(f for f in open_frames if not named or f in named)
        if applied_to != expected or not all(p['hasVOI'] for p in got['presentations']):
            failures.append('reference to frames %s with frames %s open: applied to %s, expected %s'
                            % (named or 'all', open_frames, applied_to, expected))

    # A value that is not a frame number, among good ones too, makes the
    # reference one to no frame, with a notice: not one without frame numbers,
    # which is to them all, and never the end of the program. The same holds
    # for what a window or an annotation refers to.
    notice = 'A reference with an invalid frame number is not applied to any frame'
    for named in ('1e19', 'inf', 'nan', '-inf', '12345678901234567890', '0', '-1', 'one', 1e19, [2, '1e19'], [0]):
        got = frames_case(named, [1, 2])
        if got['presentations'] or got['missing'] or got['unsupported'] != [notice]:
            failures.append('reference to frame %r: applied to %s, missing %s, notices %s'
                            % (named, [p['frameNumber'] for p in got['presentations']], got['missing'], got['unsupported']))
    for named, expected in ((['1'], [1]), ([' 2 '], [2]), (['1', '2'], [1, 2]), ([], [1, 2]), ([''], [1, 2]), ([2.0], [2])):
        got = frames_case(named, [1, 2])
        if [p['frameNumber'] for p in got['presentations']] != expected or got['unsupported']:
            failures.append('reference to frame %r: %s, expected %s' % (named, got, expected))
    whole = [{'ReferencedSOPInstanceUID': SOP}]
    broken = [{'ReferencedSOPInstanceUID': SOP, 'ReferencedFrameNumber': ['1e19']}]
    got = run_case(tmp, {
        'gsps': {'SOPClassUID': GSPS, 'ReferencedSeriesSequence': [{'ReferencedImageSequence': whole}],
                 'SoftcopyVOILUTSequence': [{'ReferencedImageSequence': broken, 'WindowCenter': [1], 'WindowWidth': [2]},
                                            {'WindowCenter': [40], 'WindowWidth': [400]}],
                 'DisplayedAreaSelectionSequence': [{'ReferencedImageSequence': broken, 'DisplayedAreaTopLeftHandCorner': [2, 2],
                                                     'DisplayedAreaBottomRightHandCorner': [3, 3]}],
                 'GraphicAnnotationSequence': [{'ReferencedImageSequence': broken, 'TextObjectSequence': [
                     {'UnformattedTextValue': 'x', 'AnchorPoint': [1, 1], 'AnchorPointAnnotationUnits': 'PIXEL'}]}]},
        'images': [{'sopInstanceUID': SOP, 'columns': 8, 'rows': 8}]})
    pres = got['presentations'][0]
    if (pres['windowCenter'], pres['windowWidth']) != (40, 400) or 'displayedArea' in pres or pres['annotations'] or got['unsupported'] != [notice]:
        failures.append('an item that refers to an invalid frame is applied, or not told: %s' % got)

    color = run_case(tmp, {
        'expectUnsupportedSOP': True,
        'gsps': {
            'SOPClassUID': COLOR,
            'SOPInstanceUID': '1.2.gsps.color',
            'ReferencedSeriesSequence': [{
                'ReferencedImageSequence': [{
                    'ReferencedSOPInstanceUID': SOP,
                }],
            }],
        },
        'images': [{'sopInstanceUID': SOP, 'frameNumber': 1, 'columns': 8, 'rows': 8, 'pixels': pixels(original)}],
    })
    if color['supportedSOP']:
        failures.append('Color Softcopy Presentation State was treated as the documented GSPS subset')
    if 'COLOR' not in ' '.join(color['unsupported']).upper() and '1.2.840.10008.5.1.4.1.1.11.2' not in ' '.join(color['unsupported']):
        failures.append('an unsupported presentation-state SOP class was not flagged: %s' % color['unsupported'])

    frames = run_case(tmp, {
        'gsps': {
            'SOPClassUID': GSPS,
            'SOPInstanceUID': '1.2.gsps.frame',
            'ReferencedSeriesSequence': [{
                'ReferencedImageSequence': [{
                    'ReferencedSOPInstanceUID': FRAME_SOP,
                    'ReferencedFrameNumber': [2],
                }],
            }],
            'SoftcopyVOILUTSequence': [{'WindowCenter': [80], 'WindowWidth': [200]}],
        },
        'images': [
            {'sopInstanceUID': FRAME_SOP, 'frameNumber': 1, 'columns': 8, 'rows': 8, 'pixels': pixels(original)},
            {'sopInstanceUID': FRAME_SOP, 'frameNumber': 2, 'columns': 8, 'rows': 8, 'pixels': pixels(original)},
        ],
    })
    matched = {(p['sopInstanceUID'], p['frameNumber']) for p in frames['presentations']}
    if (FRAME_SOP, 2) not in matched:
        failures.append('frame 2 of a referenced multi-frame image was not matched')
    if (FRAME_SOP, 1) in matched:
        failures.append('frame 1 was presented although the GSPS named only frame 2')
    if not any(m['sopInstanceUID'] == FRAME_SOP and 1 in (m.get('frames') or []) for m in frames['missing']):
        # Frame 1 is available but not referenced; it is not a missing GSPS reference.
        pass
    if any(m['sopInstanceUID'] == FRAME_SOP and 2 in (m.get('frames') or []) for m in frames['missing']):
        failures.append('referenced frame 2 was reported missing while present')

with tempfile.TemporaryDirectory(prefix='horos-gsps-view-') as tmpname:
    wrong = turned_view(Path(tmpname))
    if wrong:
        failures.append('the view shown is not as the state gives it:\n' + wrong)

if failures:
    for failure in failures:
        print('FAIL:', failure)
    raise SystemExit(1)
print('ok: documented GSPS subset applies VOI, 90°/flip, PIXEL and DISPLAY annotations,')
print('    flags unsupported modules and a missing SOP Instance UID, and leaves pixels unchanged')
