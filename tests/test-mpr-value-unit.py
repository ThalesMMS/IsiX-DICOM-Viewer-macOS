#!/usr/bin/env python3
"""A measurement in the 3D MPR or in the curved MPR is written with the unit of its series.

The picture of a plane, of the curved view and of a section is made from
samples, not from a file, and had no unit: the label of an ROI wrote 45 where
the 2D viewer writes 45 HU, and nothing told a PET in SUV from one in Bq/ml.

The makers of those pictures (emptyPix of the two windows and the loops of the
straightened view, of the stretched one and of the sections), what they take
from the series (DCMPix.takeValueUnit), the unit of a label (ROI.pixelUnit)
and what the 3D MPR does when the series is converted are compiled as the
sources have them, over stand-ins of the image, of the volume and of the
windows, with PixelValueUnit whole:
- a CT gives HU, a PET converted to SUV gives SUV, and one that is not gives
  none, in each picture;
- so does an image without a unit, and a series whose measurements are those of
  a Real World Value Mapping, which the pictures do not have;
- a series, or the one fused over it, converted and reverted with the 3D MPR
  open takes its planes with it; those of the curved MPR are in
  tests/test-cpr-edited-voxels.py;
- a colour picture, as a plane is in volume rendering, has no unit, in the
  label nor in the exported summary of an ROI (DCMPix.valueUnit);
- the range and the slope of the slice stay out of the picture.

    python3 tests/test-mpr-value-unit.py [<git revision>]

A revision reads the sources from it instead of the tree: the negative control.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler

ROOT = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{revision}:{path}']).decode('utf-8')
    return (ROOT / path).read_text(encoding='utf-8')


def member(path, signature):
    """What `signature` begins, up to its closing brace; nothing when it is not there."""
    text = read(path)
    at = text.find(signature)
    if at < 0:
        return ''
    depth = 0
    for index in range(text.index('{', at), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[at:index + 1]
    raise ValueError(signature)


def images(name):
    """The loop of a view that makes the images of a volume, before they are shown."""
    made = member(f'Horos/Sources/{name}.swift', ' didGenerateVolume volume: CPRVolumeData')
    start = made.index('while ')
    return made[start:made.index('if pixArray.count != 0 {')]


empty = 'public dynamic func emptyPix(_ oP: DCMPix!, width w: Int, height h: Int) -> DCMPix!'
PIECES = {
    'UNIT': read('Modules/IsiXImaging/Sources/PixelValueUnit.swift').replace('import Foundation\n', ''),
    'TAKE': member('Horos/Sources/DCMPix+SUV.swift', '@nonobjc final func takeValueUnit(') or 'func takeValueUnit(from source: DCMPix?) {}',
    'NAME': member('Horos/Sources/DCMPix+SUV.swift', '@nonobjc final func valueUnit('),
    'LABEL': member('Horos/Sources/ROI+Label.swift', 'static func pixelUnit(of pix: DCMPix?) -> String'),
    'MPR': member('Horos/Sources/MPRController.swift', empty),
    'CPR': member('Horos/Sources/CPRController.swift', empty),
    'CONVERTED': member('Horos/Sources/MPRController+MetalHost.swift', 'func takeValueUnits(') or 'func takeValueUnits(primary: Bool, fused: Bool) {}',
    'STRAIGHTENED': images('CPRStraightenedView'), 'STRETCHED': images('CPRStretchedView'), 'TRANSVERSE': images('CPRTransverseView'),
}

SOURCE = r'''
import AppKit

<UNIT>

struct QuantitativeFrame { let isMapped: Bool }
final class DCMPix: NSObject {
    // As initParameters leaves them.
    var rescaleType: String! = "", suvConverted = false, calculatedUnit: String?, factorPET2SUV: Float = 1, units: String!, modalityString: String!
    var quantitativeFrame: QuantitativeFrame?, isRGB = false
    var slope: Float = 1, maxValueOfSeries: Float = 0, minValueOfSeries: Float = 0
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0, originX = 0.0, originY = 0.0, originZ = 0.0, originIsFirstPixelCentre = false, anatomicalOrientation = 0
    var transferFunction: Data!, imageObjectID: NSObject?, displayInverted = false, srcFile: String?
    override init() {}
    init!(data: UnsafeMutablePointer<Float>?, _ depth: Int, _ width: Int, _ height: Int, _ x: Float, _ y: Float,
          _ ox: Float, _ oy: Float, _ oz: Float, _ volumic: Bool = false) {}
    func takeAnnotations(from other: DCMPix?, placed: Bool) {}
    func setOrientation(_ values: UnsafeMutablePointer<Float>) {}
    static func orientationOfVolume(_ list: NSMutableArray?, first: DCMPix?) -> Int { 0 }
    <TAKE>
    <NAME>
}
enum ROI { <LABEL> }
enum MPRPlaneRules { static let originIsFirstPixelCentre = false }
enum ReconstructionWindowLevel { static func giveDefaultWindow(of first: DCMPix?, to picture: DCMPix?) {} }
struct CPRVolumeDataInlineBuffer {}
let floats = UnsafeMutablePointer<Float>.allocate(capacity: 64)
func CPRVolumeDataFloatBytes(_ buffer: UnsafeMutablePointer<CPRVolumeDataInlineBuffer>) -> UnsafePointer<Float>! { UnsafePointer(floats) }
final class CPRVolumeData {
    var pixelsWide: UInt = 4, pixelsHigh: UInt = 4, pixelsDeep: UInt = 2, pixelSpacingX: CGFloat = 1, pixelSpacingY: CGFloat = 1
    func aquireInlineBuffer(_ buffer: UnsafeMutablePointer<CPRVolumeDataInlineBuffer>) -> Bool { true }
    func releaseInlineBuffer(_ buffer: UnsafeMutablePointer<CPRVolumeDataInlineBuffer>) {}
    func getOrientation(_ values: UnsafeMutablePointer<Float>) {}
}
func debugAssert(_ condition: Bool) { precondition(condition) }

final class Images { var object: NSMutableArray?; init(_ object: NSMutableArray?) { self.object = object } }
final class Viewer { let list: NSMutableArray; init(_ list: NSMutableArray) { self.list = list }; func pixList() -> NSMutableArray? { list } }
final class Fused { var curDCM: DCMPix?; init(_ pix: DCMPix?) { curDCM = pix } }
final class Plane { var pix: DCMPix?, blending: Fused? }
class Window: NSObject {
    let pixListStorage: [Images], _curMovieIndex: Int32 = 0
    let mprView1: Plane? = Plane(), mprView2: Plane? = Plane(), mprView3: Plane? = Plane()
    var planes: [Plane] { [mprView1!, mprView2!, mprView3!] }
    var originalPix: DCMPix? { pixListStorage[0].object?.lastObject as? DCMPix }
    let reformationOpacityTable: Data? = nil
    init(_ series: NSMutableArray) { pixListStorage = [Images(series)] }
    func viewer() -> Viewer? { nil }
}
final class MPRController: Window {
    var fusedViewer2D: Viewer?
    func horosMPRCurrentPixList() -> NSMutableArray? { pixListStorage[0].object }
    func horosMPRFusedPixList() -> AnyObject? { fusedViewer2D?.pixList() }
    <MPR>
    <CONVERTED>
}
final class CPRController: Window {
    <CPR>
}

class View {
    let cprController: CPRController?
    var cprWindowController: CPRController? { cprController }
    let curvedVolumeData: CPRVolumeData! = CPRVolumeData(), generatedVolumeData: CPRVolumeData? = CPRVolumeData()
    init(_ controller: CPRController) { cprController = controller }
    func make() -> NSMutableArray { NSMutableArray() }
}
final class CPRStraightenedView: View {
    override func make() -> NSMutableArray {
        var i: UInt = 0, newPix: DCMPix, inlineBuffer = CPRVolumeDataInlineBuffer()
        let pixArray = NSMutableArray()
        <STRAIGHTENED>
        return pixArray
    }
}
final class CPRStretchedView: View {
    override func make() -> NSMutableArray {
        var i: UInt = 0, newPix: DCMPix?, inlineBuffer = CPRVolumeDataInlineBuffer()
        let pixArray = NSMutableArray()
        <STRETCHED>
        return pixArray
    }
}
final class CPRTransverseView: View {
    override func make() -> NSMutableArray {
        var i: Int32 = 0, newPix: DCMPix?, inlineBuffer = CPRVolumeDataInlineBuffer()
        let pixArray = NSMutableArray()
        <TRANSVERSE>
        return pixArray
    }
}

var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }

/// A series of three slices with the unit `prepare` gives each.
func series(_ prepare: (DCMPix) -> Void) -> NSMutableArray {
    NSMutableArray(array: (0..<3).map { _ in
        let slice = DCMPix()
        (slice.slope, slice.maxValueOfSeries, slice.minValueOfSeries) = (2, 900, -900)
        prepare(slice)
        return slice
    })
}
func convert(_ slice: DCMPix) { (slice.suvConverted, slice.factorPET2SUV) = (true, 0.25) }
func pet(_ slice: DCMPix) { (slice.modalityString, slice.units) = ("PT", "BQML") }
let cases: [(String, NSMutableArray, String)] = [
    ("a CT", series { ($0.modalityString, $0.rescaleType) = ("CT", "HU") }, " HU "),
    ("a PET converted to SUV", series { pet($0); convert($0) }, " SUV "),
    ("a PET in activity", series { pet($0) }, "  "),
    ("an image with no unit", series { $0.rescaleType = nil }, "  "),
    ("a ratio of two CTs", series { ($0.rescaleType, $0.calculatedUnit) = ("HU", "") }, "  "),
    ("a mapped CT", series { ($0.rescaleType, $0.quantitativeFrame) = ("HU", QuantitativeFrame(isMapped: true)) }, "  "),
    ("a mapped PET converted to SUV", series { pet($0); convert($0); $0.quantitativeFrame = QuantitativeFrame(isMapped: true) }, "  "),
    ("a CT of floating point values", series { ($0.rescaleType, $0.quantitativeFrame) = ("HU", QuantitativeFrame(isMapped: false)) }, " HU "),
]
for (name, slices, unit) in cases {
    let mpr = MPRController(slices), cpr = CPRController(slices)
    let pictures: [(String, [DCMPix?])] = [
        ("the 3D MPR", [mpr.emptyPix(mpr.originalPix, width: 2, height: 2)]), ("the curved MPR", [cpr.emptyPix(cpr.originalPix, width: 2, height: 2)]),
        ("the straightened view", CPRStraightenedView(cpr).make().map { $0 as? DCMPix }), ("the stretched view", CPRStretchedView(cpr).make().map { $0 as? DCMPix }),
        ("a section", CPRTransverseView(cpr).make().map { $0 as? DCMPix })]
    for (window, made) in pictures {
        check(!made.isEmpty && made.allSatisfy { ROI.pixelUnit(of: $0) == unit }, "\(name) in \(window): a measurement is followed by \(made.map { ROI.pixelUnit(of: $0) }), not «\(unit)»")
        check(made.allSatisfy { $0?.valueUnit() == unit.trimmingCharacters(in: .whitespaces) }, "\(name) in \(window): the summary of an ROI has the unit \(made.map { $0?.valueUnit() ?? "" })")
        check(made.allSatisfy { $0?.slope == 1 && $0?.maxValueOfSeries == 0 && $0?.minValueOfSeries == 0 }, "\(name) in \(window): the picture has the range or the slope of a slice")
        made.first??.isRGB = true
        check(ROI.pixelUnit(of: made.first ?? nil) == "  " && made.first??.valueUnit() == "", "\(name) in \(window): a colour picture has a unit")
    }
}

// Converted and reverted with the window open, the series itself or the fused one.
for fused in [false, true] {
    let converted = series(pet), other = series { $0.rescaleType = "HU" }
    let mpr = MPRController(fused ? other : converted)
    mpr.fusedViewer2D = Viewer(fused ? converted : other)
    for plane in mpr.planes { (plane.pix, plane.blending) = (mpr.emptyPix(mpr.originalPix, width: 2, height: 2), Fused(DCMPix())) }
    mpr.takeValueUnits(primary: false, fused: true)
    for (isSUV, unit) in [(true, " SUV "), (false, "  "), (true, " SUV ")] {
        for case let slice as DCMPix in converted { slice.suvConverted = isSUV }
        mpr.takeValueUnits(primary: !fused, fused: fused)
        let shown = mpr.planes.map { ROI.pixelUnit(of: fused ? $0.blending?.curDCM : $0.pix) }, beside = mpr.planes.map { ROI.pixelUnit(of: fused ? $0.pix : $0.blending?.curDCM) }
        check(shown == [unit, unit, unit], "the \(fused ? "fused " : "")series is \(isSUV ? "in SUV" : "reverted") and the open planes say \(shown)")
        check(beside == [" HU ", " HU ", " HU "], "the other series of a fusion is in \(beside)")
    }
}
exit(failed ? 1 : 0)
'''
for mark, text in PIECES.items():
    assert SOURCE.count(f'<{mark}>') == 1, mark
    SOURCE = SOURCE.replace(f'<{mark}>', text)

handler = member('Horos/Sources/MPRController+MetalHost.swift', 'func horosMPRVolumeDataChanged(')
if 'takeValueUnits(primary: primary, fused: fused)' not in handler:
    print('FAIL: a change of the values of the series leaves the open planes in the unit of before')
    if not revision:
        sys.exit(1)

with tempfile.TemporaryDirectory(prefix='horos-mpr-unit-') as folder:
    main = Path(folder) / 'main.swift'
    main.write_text(SOURCE)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(main), '-o', str(main.with_suffix(''))], check=True)
    if subprocess.run([str(main.with_suffix(''))], timeout=60).returncode:
        sys.exit(1)
print('PASS: the pictures of the 3D MPR and of the curved MPR measure in the unit of their series')
