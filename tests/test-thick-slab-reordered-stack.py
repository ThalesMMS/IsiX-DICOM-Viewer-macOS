#!/usr/bin/env python3
"""The thickness of a 2D thick slab is that of the stack as it is ordered now.

A series numbered by interleaved packages, ten slices every 10 mm and ten more
between them, is sorted in place along its normal when the slab is switched on.
Its first and last slices stay where they were, which is what the viewer looks
at to know whether the positions it keeps still hold: the slab fused the right
neighbours and its thickness was that of the former order, 15 mm for two slices
of 5 mm. Scrolling must go on reading only the two ends of the list.

Compiled as they stand over doubles of the image, the view and the viewer, with
IsiXImaging: SlabPositions and the scale of ViewerThickSlab
(ViewerController+ThickSlab.swift), and ViewerStackArrangement.swift. No file,
window or build of the app is needed.

    python3 tests/test-thick-slab-reordered-stack.py [<git revision>]

A revision reads the application's files from it instead of the tree: the
negative control.
"""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import isix_modules  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SKIPPED = 2
revision = sys.argv[1] if len(sys.argv) > 1 else None
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def read(name):
    path = f'Horos/Sources/{name}.swift'
    if revision:
        return subprocess.run(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')
    return (ROOT / path).read_text(encoding='utf-8')


SLAB = read('ViewerController+ThickSlab')
CODE = indicator.swift_code(SLAB)


def declaration(signature):
    """The declaration of `signature`, from its line through its closing brace."""
    if signature not in SLAB:
        if revision:
            return ''
        sys.exit(f'FAIL: ViewerController+ThickSlab.swift no longer has {signature!r}; this test needs a new look')
    at = SLAB.rindex('\n', 0, SLAB.index(signature)) + 1
    depth, index = 0, CODE.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(CODE[index], 0)
        index += 1
        if depth == 0:
            return SLAB[at:index] + '\n'


SOURCES = {
    'SLAB': ''.join(map(declaration, ('func scale(for view: DCMView?)', 'static func fusedThickness(in view', 'private var request: Int {',
                                      'var text: String {', 'func refreshScale()', 'func imagesMoved()'))),
    'POSITIONS': declaration('final class SlabPositions {'),
}

PROGRAM = r'''
import Foundation
import IsiXImaging

final class DCMPix: NSObject {
    /// The origins read through the members the positions are made of.
    nonisolated(unsafe) static var reads = 0
    var originX = 0.0, originY = 0.0, originZ = 0.0
    var horos_originX: Double { DCMPix.reads += 1; return originX }
    var horos_originY: Double { originY }
    var horos_originZ: Double { originZ }
    var horos_sliceLocation: Double { originZ }
    var horos_orientation: [Double]? = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    var horos_sliceThickness = 5.0, horos_sliceInterval = 0.0
    var sliceInterval: Double { get { horos_sliceInterval } set { horos_sliceInterval = newValue } }
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0, isOriginDefined = true, lacksSharedFile = false
    var pwidth = 1, pheight = 1, id = 0, stack = 1
    var fImage: UnsafeMutablePointer<Float>?
    func relocatePixels(to place: UnsafeMutablePointer<Float>) { fImage = place }
    func orientationDouble(_ v: UnsafeMutablePointer<Double>) { for (i, x) in horos_orientation!.enumerated() { v[i] = x } }
}
func viewerSetArrayPix(_ pix: DCMPix, _ array: NSArray, _ i: Int) {}
final class ROI: NSObject { var isAliased = false, originalIndexForAlias: Int32 = 0 }
/// The states to undo, which test-roi-undo-follows-slice-order.py moves with the slices.
@MainActor enum ViewerUndoQueue {
    static func keepingRedo(in viewer: ViewerController, while move: () -> Void) { move() }
    static func slicesMoved(in viewer: ViewerController, movie: Int, to places: [Int], follow: ([[ROI]]) -> Void) {}
}

enum SwitchState { case on, off }
final class Switch { var state = SwitchState.off }
@MainActor final class HorosThickSlabSlider {
    var stackScale: StackFusionScale?
    var maxValue = 20.0, integerValue = 2, isEnabled = true
}
@MainActor final class DCMView {
    unowned let viewer: ViewerController
    init(_ viewer: ViewerController) { self.viewer = viewer }
    var horos_dcmPixList: NSMutableArray? { viewer.list }
    var horos_curImage: Int16 = 0, horos_flippedData = false
    var curImage: Int16 { horos_curImage }
    var curDCM: DCMPix? { viewer.list[Int(horos_curImage)] as? DCMPix }
    func is2DViewer() -> Bool { true }
    func windowController() -> AnyObject? { viewer }
    /// As the application's: another image shown refreshes the scale.
    func setIndex(_ i: Int) { horos_curImage = Int16(i); ViewerThickSlab(viewer: viewer, preferences: 0).refreshScale() }
}
@MainActor final class GeometryState { let slabPositions = SlabPositions() }
@MainActor final class SessionGraph { let preferences = 0 }
@MainActor final class ViewerController: NSObject {
    let list: NSMutableArray, files: NSMutableArray
    let geometryState = GeometryState(), sessionGraph = SessionGraph()
    let horos_sliderFusion: HorosThickSlabSlider? = HorosThickSlabSlider()
    private(set) lazy var horos_imageView: DCMView? = DCMView(self)
    let horos_curMovieIndex: Int16 = 0, horos_movieCount = 1
    var horos_subCtrlMaskID = -2, horos_activatedFusion: Switch?
    func setFusionMode(_ mode: Int) {}
    init(_ places: [Double]) {
        let volume = UnsafeMutablePointer<Float>.allocate(capacity: places.count)
        let slices = places.enumerated().map { index, z -> DCMPix in
            let pix = DCMPix()
            (pix.originZ, pix.fImage) = (z, volume + index)
            volume[index] = Float(z)
            return pix
        }
        (list, files) = (NSMutableArray(array: slices), NSMutableArray(array: places.map { "\($0)" }))
    }
    func isEverythingLoaded() -> Bool { true }
    func horos_pixList(at x: Int) -> NSMutableArray? { list }
    func horos_pixArray(_ x: Int) -> [DCMPix] { list as! [DCMPix] }
    func horos_fileList(at x: Int) -> NSMutableArray? { files }
    func horos_roiList(at x: Int) -> NSMutableArray? { nil }
    func horos_copyRoiList(at x: Int) -> NSMutableArray? { nil }
    func adjustSlider() {}
    override class func automaticallyNotifiesObservers(forKey key: String) -> Bool { false }
}
@MainActor struct ViewerThickSlab {
    let viewer: ViewerController
    let preferences: Int
SLAB
}
POSITIONS

var failures = 0
func check(_ ok: Bool, _ message: String) { if !ok { failures += 1; print("FAIL: " + message) } }

@MainActor func run() {
    // Ten slices of 5 mm every 10 mm, then the ten between them.
    let viewer = ViewerController((0..<10).map { 10.0 * Double($0) } + (0..<10).map { 5 + 10.0 * Double($0) })
    let view = viewer.horos_imageView!, slider = viewer.horos_sliderFusion!
    let slab = ViewerThickSlab(viewer: viewer, preferences: 0)
    view.horos_curImage = 8
    // The end of the load fills what the viewer keeps of the positions.
    slab.refreshScale()
    let before = slider.stackScale?.thickness(requested: 2)
    check(before == 15, "two slices of the series as numbered are \(before ?? -1) mm, not the 15 this scenario starts from")

    ViewerStackArrangement(viewer: viewer).arrange(flipNow: true)
    check(viewer.horos_pixArray(0).map(\.originZ) == (0..<20).map { 5.0 * Double($0) }, "the stack was not sorted")
    check(view.curDCM?.originZ == 80, "another image is shown after the sort")
    for (index, place) in [("in the middle", 8), ("where the packages met", 9), ("shown", 16)] {
        view.horos_curImage = Int16(place)
        for (images, millimetres) in [(2, 10.0), (3, 15), (4, 20)] {
            slider.integerValue = images
            view.curDCM!.stack = images
            // The bubble of the slider, without another image shown.
            if place == 16 {
                check(slider.stackScale?.thickness(requested: images) == millimetres, "the slider says \(images) slices \(index) are \(slider.stackScale?.thickness(requested: images) ?? -1) mm")
            }
            // The toolbar, and the annotation with the export.
            check(slab.text == StackFusionScale(positions: (0..<20).map { 5.0 * Double($0) }, current: 8, towardsStart: false, sliceThickness: 5,
                                                fallbackInterval: 5, capacity: 20).text(requested: images), "the toolbar says \(images) slices \(index) are \(slab.text)")
            check(ViewerThickSlab.fusedThickness(in: view) == Float(millimetres),
                  "the annotation says \(images) slices \(index) are \(ViewerThickSlab.fusedThickness(in: view) ?? -1) mm")
        }
    }

    // Scrolling reads the two ends of the list, and nothing between them.
    slab.refreshScale()
    DCMPix.reads = 0
    for index in 0..<20 { view.setIndex(index) }
    check(DCMPix.reads == 40, "scrolling twenty images read \(DCMPix.reads) origins, not the two ends each time")
}
MainActor.assumeIsolated { run() }
print(failures == 0 ? "PASS: a stack sorted in place has the thickness of its new order, and scrolling reads only its two ends" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
'''

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)

program = PROGRAM
for name, text in SOURCES.items():
    program = program.replace('\n' + name + '\n', '\n' + text, 1)
with tempfile.TemporaryDirectory(prefix='horos-slab-reordered-') as tmp:
    folder = Path(tmp)
    target = ['-target', 'arm64-apple-macos15.0']
    flags = isix_modules.module_flags('IsiXImaging', folder / 'modules', target)
    (folder / 'main.swift').write_text(program, encoding='utf-8')
    (folder / 'ViewerStackArrangement.swift').write_text(read('ViewerStackArrangement'), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', *target, str(folder / 'main.swift'),
                            str(folder / 'ViewerStackArrangement.swift'), *flags, '-o', str(folder / 'check')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the scale of the slab does not compile over the doubles:\n' + built.stderr[-6000:])
    sys.exit(subprocess.run([str(folder / 'check')], timeout=60).returncode)
