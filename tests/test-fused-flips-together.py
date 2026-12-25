#!/usr/bin/env python3
"""The two series of a fusion are flipped together in the 2D viewer.

A fused series is drawn over the image with the flips of its own view. Flip
Horizontal and Flip Vertical changed the view of the window in front alone, and
the flips a series had saved came back with it: the CT was mirrored and the PET
over it was not, so that the uptake of the right side was drawn, and measured,
over the left one.

Compiled as they stand: the flips of the pair (ViewerFusedPair.swift), the
setters and the commands of the view (DCMView+Geometry.swift), and the flips
restored with a series or an image, over doubles of the views and the viewers.
The point of the patient under one point of the screen is worked out in both
series by the conversion of the drawing (PlanarPresentation).
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'


def text(name):
    return (SOURCES / name).read_text(encoding='utf-8')


def method(source, signature):
    start = source.index(signature)
    return source[start:source.index('\n    }\n', start) + 7]


def section(source, title):
    start = source.index('    // MARK: - ' + title + '\n')
    return source[start:source.index('\n    // MARK: - ', start + 1)]


geometry, fusion = text('DCMView+Geometry.swift'), text('ViewerFusion.swift')
flips = section(text('ViewerFusedPair.swift'), 'The flips')
setters = ''.join(method(geometry, '    ' + signature) for signature in (
    'public func horosSetXFlipped(', 'public func horosSetYFlipped(', '@IBAction public dynamic func flipVertical(',
    '@IBAction public dynamic func flipHorizontal('))
restore = method(geometry, '    public dynamic func updatePresentationState(fromSeriesOnlyImageLevel onlyImage: Bool, scale: Bool, offset: Bool)')
restored = restore[restore.index('        let base = ViewerFusedPair.base(under: self)\n'):restore.index('        let seriesScale = store.seriesScale\n')]

# The fusion flips the pair as it starts, once the view has its fused series, and when another tile is drawn.
activate = method(fusion, '    private func activateBlendingInside(')
assert 'viewer.horos_blending?.imageView()\n                if let view = viewer.horos_imageView { ViewerFusedPair.settleFlips(of: view) }' in activate
assert 'ViewerFusedPair.settleFlips(of: fused)' in method(fusion, '    func imageViewDidChange()')

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

PROGRAM = r'''
import AppKit

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition { FileHandle.standardError.write(Data("FAIL: \(message) (line \(line))\n".utf8)); exit(1) }
}

struct Viewport { var xFlipped = false, yFlipped = false }
struct Rule { func flip(image: Bool?, series: Bool?) -> Bool { image ?? series ?? false } }
struct Store { var imageFlips: (x: Bool?, y: Bool?) = (nil, nil), seriesFlips: (x: Bool?, y: Bool?) = (nil, nil) }

class DCMView: NSObject {
    var viewport = Viewport(), store = Store(), blending: DCMView?, controller: ViewerController?, saves = 0
    let width: Int, spacing: Double
    init(width: Int, spacing: Double) { self.width = width; self.spacing = spacing }
    func windowController() -> Any? { controller }
    var horos_xFlipped: Bool { viewport.xFlipped }
    var horos_yFlipped: Bool { viewport.yFlipped }
    var xFlipped: Bool { get { viewport.xFlipped } set { horosSetXFlipped(newValue) } }
    var yFlipped: Bool { get { viewport.yFlipped } set { horosSetYFlipped(newValue) } }
    /// The flip is saved with the series, and with the image that keeps its own; the viewer is told of its view.
    func saveFlip(_ v: Bool, horizontal: Bool, function: String) {
        saves += 1
        check(saves < 1000, "the pair flips without end")
        if horizontal { store.seriesFlips.x = v; if store.imageFlips.x != nil { store.imageFlips.x = v } }
        else { store.seriesFlips.y = v; if store.imageFlips.y != nil { store.imageFlips.y = v } }
        if let controller, controller.view === self { ViewerFusedPair.settleFlips(of: self) }
    }
    func restore() {
        let rule = Rule()
RESTORED
    }
    /// The point of the patient, in mm from the centre of the image, under a point of `frame`.
    func patientPoint(at point: CGPoint, in frame: CGSize) -> CGPoint {
        let pixel = PlanarPresentation.fusedImagePixel(backing: point, frame: frame, xFlipped: xFlipped, yFlipped: yFlipped, scale: Float(spacing * 2),
                                                       rotation: 0, origin: .zero, image: (width: width, height: width, pixelRatio: 1))
        return CGPoint(x: (pixel.x - Double(width) / 2) * spacing, y: (pixel.y - Double(width) / 2) * spacing)
    }
}
extension DCMView {
SETTERS
}
struct Kept { weak var value: ViewerController?; func holds(_ v: ViewerController) -> Bool { value === v } }
final class ViewerRegistry { var aliveViewers: [ViewerController] = [] }
struct Graph { let registry = shared }
let shared = ViewerRegistry()
final class ViewerController: NSObject {
    var view: DCMView, _blendingController = Kept(), horos_windowWillClose = false
    let sessionGraph = Graph()
    init(_ view: DCMView) { self.view = view; super.init(); view.controller = self; shared.aliveViewers.append(self) }
    func imageView() -> DCMView? { view }
    func fuse(_ other: ViewerController) {
        _blendingController.value = other
        view.blending = other.view
        ViewerFusedPair.settleFlips(of: view)
    }
}
struct ViewerFusedPair {
FLIPS
}

/// A CT with a PET over it, and a series beside them.
func windows() -> (ct: DCMView, pet: DCMView, beside: DCMView) {
    shared.aliveViewers = []
    let views = [DCMView(width: 512, spacing: 0.977), DCMView(width: 168, spacing: 4.07), DCMView(width: 512, spacing: 0.977)]
    let viewers = views.map(ViewerController.init)
    check(viewers.count == 3, "three viewers")
    return (views[0], views[1], views[2])
}
let frame = CGSize(width: 1000, height: 1000), point = CGPoint(x: 700, y: 620)
func together(_ ct: DCMView, _ pet: DCMView, _ x: Bool, _ y: Bool, _ message: String, line: Int = #line) {
    check(ct.xFlipped == x && ct.yFlipped == y && pet.xFlipped == x && pet.yFlipped == y, message + ": the flips", line: line)
    let a = ct.patientPoint(at: point, in: frame), b = pet.patientPoint(at: point, in: frame)
    check(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01, "\(message): the CT shows \(a) and the PET \(b) at one point", line: line)
    // One point of the two is not enough when both are at the centre: this one is 100 mm and 60 mm off it.
    check(abs(abs(a.x) - 100) < 0.01 && abs(abs(a.y) - 60) < 0.01, "\(message): \(a)", line: line)
}

// The commands, in either window.
for commandsInCT in [true, false] {
    let (ct, pet, beside) = windows()
    ct.controller!.fuse(pet.controller!)
    let active = commandsInCT ? ct : pet, name = commandsInCT ? "from the CT" : "from the PET"
    together(ct, pet, false, false, "not flipped")
    active.flipHorizontal(nil); together(ct, pet, true, false, "horizontal \(name)")
    active.flipVertical(nil); together(ct, pet, true, true, "both \(name)")
    active.flipHorizontal(nil); together(ct, pet, false, true, "vertical \(name)")
    check(pet.store.seriesFlips.y == true && ct.store.seriesFlips.y == true, "the flip is not saved with both series")
    check(!beside.xFlipped && !beside.yFlipped && beside.saves == 0, "a series that is not fused was flipped")
}

// Two series that had saved other flips: both have those of the one under.
for (x, y) in [(true, false), (false, true), (true, true), (false, false)] {
    let (ct, pet, _) = windows()
    (ct.viewport.xFlipped, ct.viewport.yFlipped, pet.viewport.xFlipped, pet.viewport.yFlipped) = (x, y, !x, !y)
    ct.controller!.fuse(pet.controller!)
    together(ct, pet, x, y, "fused with other flips")
    // An image of the PET that keeps its own, and one of the CT.
    pet.store.imageFlips = (!x, !y)
    pet.restore(); together(ct, pet, x, y, "another slice of the PET")
    ct.store.imageFlips = (!x, y)
    ct.restore(); together(ct, pet, !x, y, "another slice of the CT")
    // Another tile of the CT in front, with its own.
    let tile = DCMView(width: 512, spacing: 0.977)
    (tile.controller, tile.blending, tile.viewport) = (ct.controller, pet, Viewport(xFlipped: x, yFlipped: !y))
    tile.flipHorizontal(nil); tile.flipHorizontal(nil)
    together(ct, pet, !x, y, "a tile that is not the current one")
    ct.controller!.view = tile
    ViewerFusedPair.settleFlips(of: tile)
    together(tile, pet, x, !y, "another tile of the CT")
}

// Not fused: what each saved comes back, and neither flips the other.
let (ct, pet, _) = windows()
pet.store.seriesFlips = (true, true)
pet.restore()
check(pet.xFlipped && pet.yFlipped && !ct.xFlipped && !ct.yFlipped, "a series that is not fused lost its flips, or gave them")
ct.flipHorizontal(nil); ct.flipVertical(nil); ct.flipVertical(nil); pet.flipHorizontal(nil)
check(ct.xFlipped && !ct.yFlipped && !pet.xFlipped && pet.yFlipped, "two series side by side are flipped together")
// Over two images, the three are flipped together; a window that closed is not among them.
let (one, over, two) = windows()
one.controller!.fuse(over.controller!); two.controller!.fuse(over.controller!)
two.flipHorizontal(nil)
check(one.xFlipped && over.xFlipped && two.xFlipped, "a series over two images is not flipped with both")
one.controller!.horos_windowWillClose = true
two.flipHorizontal(nil)
check(one.xFlipped && !over.xFlipped && !two.xFlipped, "a window that closed is flipped")
'''.replace('RESTORED', restored).replace('SETTERS', setters).replace('FLIPS', flips)

with tempfile.TemporaryDirectory() as work:
    folder = Path(work)
    (folder / 'main.swift').write_text(PROGRAM, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'),
                            str(ROOT / 'Modules/IsiXImaging/Sources/ViewDrawing/PlanarPresentation.swift'), '-o', str(folder / 'probe')],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not build:\n' + built.stderr[-4000:])
    ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        sys.exit(ran.stderr or 'FAIL: the probe stopped with %d' % ran.returncode)
print('PASS: the two series of a fusion are flipped together, by the commands, by the fusion and by what they saved')
