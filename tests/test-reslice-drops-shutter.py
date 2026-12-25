#!/usr/bin/env python3
"""The slices of a changed plane have no shutter of the plane they were made from.

The Shutter hides what is outside a rectangle, a circle or a polygon given in
pixels of the slices it was drawn on. A reslice makes its slices from copies of
the stack's first one, and a copy keeps the shutter, as the reduced and the
duplicated series need: the coronal of an axial series was cut by the
rectangle of the axial, all black when it began below the last row, with the
Shutter button off. The new slices show the whole image, and with no shutter
stored either, the button asks for a rectangle as on a series that never had
one.

The real ViewerSeriesReslice.swift, with the IsiXImaging module, and the real
shutter fields, copy and removal of DCMPix are compiled over doubles of the
viewer and of the rest of the image. Both directions are resliced for each
shape of shutter; the source keeps its own.

    python3 tests/test-reslice-drops-shutter.py [<git revision>]

A revision reads the application's files from it instead of the tree: the negative control.
"""
import importlib.util
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import isix_modules  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def read(path):
    if revision:
        return subprocess.run(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')
    return (ROOT / path).read_text(encoding='utf-8')


def member(source, signature):
    """The declaration of `signature`, from its line through its closing brace."""
    code = indicator.swift_code(source)
    at = source.rindex('\n', 0, source.index(signature)) + 1
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


DOUBLES = r'''
import AppKit

/// An image with the real shutter; the rest is what a reslice sets.
final class DCMPix: NSObject, NSCopying {
STORAGE
MEMBERS
    var pwidth = 0, pheight = 0, fImage: UnsafeMutablePointer<Float>?, isRGB = false
    var tot = 0, frameNo = 0, id = 0
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0, pixelRatio = 1.0, sliceThickness = 1.0, sliceInterval = 1.0
    var displaySUVValue = false, suvConverted = false, factorPET2SUV: Float = 0, radiopharmaceuticalStartTime: Date?
    var patientsWeight: Float = 0, radionuclideTotalDose: Float = 0, radionuclideTotalDoseCorrected: Float = 0
    var decayCorrection: String?, decayFactor: Float = 1, units: String?
    func copyDecayTime(from source: DCMPix) {}
    func copy(with zone: NSZone? = nil) -> Any {
        let copy = DCMPix()
        copyShutter(to: copy)
        return copy
    }
    func orientationDouble(_ c: UnsafeMutablePointer<Double>!) { for i in 0..<9 { c[i] = i % 4 == 0 ? 1 : 0 } }
    func setOrientationDouble(_ c: UnsafeMutablePointer<Double>!) {}
    func convertDoubleX(_ x: Double, pixY y: Double, toDICOMCoords d: UnsafeMutablePointer<Double>!, pixelCenter: Bool) { (d[0], d[1], d[2]) = (x, y, 0) }
    func setOriginDouble(_ o: UnsafeMutablePointer<Double>!) {}
    func computeSliceLocation() {}
    func takeAnnotations(from source: DCMPix, placed: Bool) {}
}

@MainActor final class ViewerController {
    let stack: [DCMPix]
    let files: NSMutableArray = ["axial 0", "axial 1"]
    var horos_curMovieIndex: Int16 = 0, horos_maxMovieIndex: Int16 = 1, horos_postprocessed = false
    init(_ stack: [DCMPix]) { self.stack = stack }
    func horos_pixArray(_ index: Int) -> [DCMPix] { stack }
    func horos_fileList(at index: Int) -> NSMutableArray? { files }
    func startWaitProgressWindow(_ message: String, _ count: Int) -> AnyObject? { nil }
    func waitIncrement(by window: AnyObject?, _ value: Int) {}
    func endWaitWindow(_ window: AnyObject?) {}
}
'''

MAIN = r'''
import AppKit
import IsiXImaging

var failures: [String] = []
func check(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }

let (width, height, count) = (16, 12, 4)
let voxels = UnsafeMutablePointer<Float>.allocate(capacity: width * height * count)
voxels.initialize(repeating: 1, count: width * height * count)
let worker = SeriesResliceWorker()

/// A stack with the shutter `shape` on.
@MainActor func viewer(_ shape: String) -> ViewerController {
    ViewerController((0..<count).map { index in
        let pix = DCMPix()
        (pix.pwidth, pix.pheight, pix.fImage) = (width, height, voxels + index * width * height)
        // Below the last row of the coronal: nothing of it would be left.
        pix.shutterRect = NSRect(x: 2, y: 8, width: 6, height: 3)
        if shape == "circular" {
            pix.horos_shutterCircular = NSPoint(x: 5, y: 9)
            pix.horos_shutterCircular_radius = 2
        }
        if shape == "polygonal" {
            let points = calloc(3, MemoryLayout<NSPoint>.stride)!.bindMemory(to: NSPoint.self, capacity: 3)
            (points[0], points[1], points[2]) = (NSPoint(x: 1, y: 8), NSPoint(x: 6, y: 8), NSPoint(x: 3, y: 11))
            pix.horos_shutterPolygonal = points
            pix.horos_shutterPolygonalSize = 3
        }
        pix.shutterEnabled = true
        return pix
    })
}

@MainActor func run() {
    for shape in ["rectangular", "circular", "polygonal"] {
        for direction in [0, 1] {
            let axial = viewer(shape), what = "\(shape) shutter, direction \(direction)"
            let made = ViewerSeriesReslice.frames(of: axial, direction: direction, worker: worker)?.first?.pixes ?? []
            check(made.count == (direction == 0 ? height : width), "\(what): \(made.count) new slices")
            check(made.allSatisfy { !$0.shutterEnabled && !$0.horos_DCMPixShutterOnOff }, "\(what): the new slices are cut by the shutter of the axial")
            // What the Shutter command asks before it uses the stored shutter again.
            check(made.allSatisfy { $0.shutterRect == .zero && $0.shutterPolygonal == nil && $0.horos_shutterPolygonalSize == 0
                                    && $0.horos_shutterCircular == .zero && $0.horos_shutterCircular_radius == 0
                                    && $0.horos_shutterRect_w == 0 && $0.horos_shutterRect_h == 0 },
                  "\(what): the new slices keep a shutter that the button would switch on again")
            check(axial.stack.allSatisfy { $0.shutterEnabled && $0.shutterRect.origin.y == 8 }, "\(what): the source lost its shutter")
            let copy = axial.stack[0].copy() as! DCMPix
            check(copy.shutterEnabled && copy.shutterRect == axial.stack[0].shutterRect
                  && (copy.shutterPolygonal == nil) == (shape != "polygonal"), "\(what): a plain copy lost the shutter")
        }
    }
}
MainActor.assumeIsolated { run() }
for failure in failures { print("FAIL: \(failure)") }
exit(failures.isEmpty ? 0 : 1)
'''

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

pix, attributes = read('Horos/Sources/DCMPix.swift'), read('Horos/Sources/DCMPix+ImageAttributes.swift')
members = ''.join(member(pix, signature) for signature in (
    'var shutterEnabled: Bool {', 'var shutterRect: NSRect {', 'var shutterPolygonal: ', 'final func horos_olderShutterFieldsFollow() {'))
members += ''.join(member(attributes, signature) for signature in ('final func copyShutter(to', 'final func removeShutter() {'))
used = set(re.findall(r'\b\w+', members))
storage = ''.join(line + '\n' for line in pix.splitlines()
                  if (found := re.match(r'    (?:@nonobjc )?final var (\w+)\b', line)) and found.group(1) in used and not line.endswith('{'))
with tempfile.TemporaryDirectory(prefix='horos-reslice-shutter-') as folder:
    folder = Path(folder)
    (folder / 'Doubles.swift').write_text(DOUBLES.replace('STORAGE\n', storage).replace('MEMBERS\n', members), encoding='utf-8')
    (folder / 'ViewerSeriesReslice.swift').write_text(read('Horos/Sources/ViewerSeriesReslice.swift'), encoding='utf-8')
    (folder / 'main.swift').write_text(MAIN, encoding='utf-8')
    target = ['-target', 'arm64-apple-macos15.0']
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-Onone', *target,
                            *isix_modules.module_flags('IsiXImaging', folder / 'modules', target),
                            *map(str, sorted(folder.glob('*.swift'))), '-o', str(folder / 'test')], capture_output=True, text=True)
    if build.returncode:
        print('FAIL: the reslice does not compile over the doubles:\n' + (build.stdout + build.stderr)[-6000:])
        sys.exit(1)
    run = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=120)
    if run.returncode:
        print(run.stdout.strip() or 'FAIL: ' + run.stderr.strip()[-2000:])
        sys.exit(1)
print('PASS: the slices of a changed plane have no shutter, and the source keeps its own')
