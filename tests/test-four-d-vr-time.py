#!/usr/bin/env python3
"""VR and the MIP panel open the aligned 4D time, not volume 0, and show one time of two fused series.

The window's -setMovieFrame: and the view's change of volume are compiled as
the sources have them, over stand-ins of the pipeline and of the 2D viewers:
at each time the pipeline holds the voxels of that time of both series, the
2D viewer of the fused one stays on its own, and a fused series of one time is
the same at every time. The 4D and the rotation exports go through the same
-setMovieFrame:.

    python3 tests/test-four-d-vr-time.py [<git revision>]

A revision reads the window and the view from it: the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources

root = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def body(source, signature):
    at = 0
    while True:
        at = source.find(signature, at)
        if at < 0:
            return ''
        brace = source.find('{', at)
        semi = source.find(';', at)
        if brace >= 0 and (semi < 0 or brace < semi):
            break
        at += len(signature)
    depth, index = 0, brace
    while index < len(source):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[brace:index + 1]
        index += 1
    return ''


code = r'''
import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

// The host asks for the time its player shows; the renderer wraps the same way
// when it stores the frame, so both land on one subscript of 0 ..< N.
for count in 1...4 {
    for requested in -8...8 {
        let host = FourDSeriesGuard.alignedTimeIndex(requested: requested, count: count)
        check(host >= 0 && host < count, "host index out of 0 ..< \(count)")
        check(FourDSeriesGuard.wrappedIndex(host, count: count) == host,
              "setMovieFrame: must not move an already aligned index")
    }
}

check(FourDSeriesGuard.alignedTimeIndex(requested: 2, count: 3) == 2, "three times at index 2")
check(FourDSeriesGuard.alignedTimeIndex(requested: 0, count: 3) == 0, "time 0 stays 0")
check(FourDSeriesGuard.alignedTimeIndex(requested: 3, count: 3) == 0, "wrap past the end")
check(FourDSeriesGuard.alignedTimeIndex(requested: -1, count: 3) == 2, "negative wrap")
check(FourDSeriesGuard.alignedTimeIndex(requested: 4, count: 0) == 0, "no time opens 0")

// A renderer that refused a middle time holds fewer slots than the host; the
// wrap still stays inside what it actually loaded.
check(FourDSeriesGuard.wrappedIndex(2, count: 2) == 0, "short renderer stays in range")
print("PASS: VR shares the 4D wrap with the 2D player")
'''
with tempfile.TemporaryDirectory(prefix='horos-vr-4d-time-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(code)
    subprocess.run([
        'xcrun', 'swiftc',
        str(root / 'Horos/Sources/FourDSeriesGuard.swift'),
        str(p / 'main.swift'), '-o', str(p / 'test')
    ], check=True)
    subprocess.run([str(p / 'test')], check=True)

def method(name, declaration):
    """A method of an extension, from `func` through its closing brace."""
    path = 'Horos/Sources/' + name
    text = subprocess.run(['git', '-C', str(root), 'show', sys.argv[1] + ':' + path], capture_output=True, check=True,
                          text=True).stdout if len(sys.argv) > 1 else (root / path).read_text(encoding='utf-8')
    found = re.search(r'\n    [^\n]*?(' + re.escape(declaration) + r'.*?\n    \})\n', text, re.S)
    if not found:
        sys.exit('FAIL: no %s in %s; this test needs a new look' % (declaration, name))
    return found.group(1)


FUSED = r"""
import Foundation

struct Buffer { var data: UnsafeMutableRawPointer? }
/// The 2D viewer of a series whose every voxel is ten times its time, plus one.
final class ViewerController {
    let times: [UnsafeMutablePointer<Float>], shown: Int
    init(times count: Int, shown: Int) {
        times = (0..<count).map { let voxel = UnsafeMutablePointer<Float>.allocate(capacity: 1); voxel.pointee = Float($0 * 10 + 1); return voxel }
        self.shown = shown
    }
    func maxMovieIndex() -> Int16 { Int16(times.count) }
    func volumePtr() -> UnsafeMutablePointer<Float>? { times[shown] }
    func volumePtr(_ time: Int) -> UnsafeMutablePointer<Float>? { times[FourDSeriesGuard.wrappedIndex(time, count: times.count)] }
}
enum BrowserController {
    /// The 16 bits of a volume of one voxel.
    static func multiThreadedImageConvert(_ what: String, _ from: UnsafeMutablePointer<Buffer>, _ to: UnsafeMutablePointer<Buffer>, _ offset: Float, _ scale: Float) {
        to.pointee.data!.storeBytes(of: UInt16(from.pointee.data!.load(as: Float.self)), as: UInt16.self)
    }
}
final class Pipeline {
    var fusedVoxels: UnsafeMutableRawPointer?, hasVolumeMapper = true
    func setImportVoxels(_ voxels: UnsafeMutableRawPointer) {}
    func updateImport() throws {}
    func discardVolumeMapper() {}
    func attachVolumeMapper() {}
    func setBlendingImportVoxels(_ voxels: UnsafeMutableRawPointer) { fusedVoxels = voxels }
    func updateBlendingImport() {}
    func discardBlendingMapper() {}
}
func buffer(_ data: UnsafeMutableRawPointer? = nil) -> UnsafeMutablePointer<Buffer> {
    let made = UnsafeMutablePointer<Buffer>.allocate(capacity: 1)
    made.initialize(to: Buffer(data: data))
    return made
}
final class View {
    unowned let horos_controller: VRController?
    let horos_vtk = Pipeline(), horos_isRGB = false, horos_isBlendingRGB: Bool, horosFullDepthMode = false, horos_fusedFullDepth = false
    var horos_data: UnsafeMutablePointer<Float>?, horos_data8: UnsafeMutablePointer<Int8>? = .allocate(capacity: 2), horos_data8IsCurrent = false
    let horos_srcf = buffer(), horos_blendingSrcf = buffer(), horos_blendingDst8: UnsafeMutablePointer<Buffer>
    var horos_blendingController: ViewerController?, horos_blendingData: UnsafeMutablePointer<Float>?
    var horos_blendingData8: UnsafeMutablePointer<Int8>? = .allocate(capacity: 2)
    let horos_blendingOFFSET16: Float = 0, horos_blendingValueFactor: Float = 1
    var engine: Int32 = 2, horos_engine: Int32 = 2, lowResLODFactor: Float = 1, horos_LOD: Float = 2
    let horosIsHiddenRenderer = false
    func refreshBlendingScale() -> Bool { false }
    func buildBlendingFunctions() {}
    var horos_volumeAwaitsCast = false, horos_fusedAwaitsCast = false
    init(_ controller: VRController, fused: ViewerController, colour: Bool) {
        horos_controller = controller; horos_isBlendingRGB = colour
        horos_blendingDst8 = buffer(horos_blendingData8)
        // As -setBlendingPixSource: opens the fusion.
        horos_blendingController = fused; horos_blendingData = fused.volumePtr()
        horos_vtk.fusedVoxels = colour ? UnsafeMutableRawPointer(fused.volumePtr()!) : UnsafeMutableRawPointer(horos_blendingData8!)
        if !colour { BrowserController.multiThreadedImageConvert("", buffer(horos_blendingData), horos_blendingDst8, 0, 1) }
    }
    func setLOD(_ value: Float) {}
    func instantiateEngine(_ engine: Int32) {}
    func setBlendingEngine(_ engine: Int, showWait: Bool) {}
    func captureFullDepthInMappers() {}
    func movieChangeSource(_ volume: UnsafeMutablePointer<Float>!, showWait: Bool) {
        changeSource(volume, previousLOD: horos_LOD, previousLowResLODFactor: lowResLODFactor)
    }
    func showMovieFrame(_ volume: UnsafeMutablePointer<Float>!) { movieChangeSource(volume, showWait: false) }
    CHANGE
    /// The values of the time the pipeline holds, of the image and of the fused series.
    var values: [Float] {
        let fused = horos_vtk.fusedVoxels!
        return [horos_data!.pointee, horos_isBlendingRGB ? fused.load(as: Float.self) : Float(fused.load(as: UInt16.self))]
    }
}
final class Slider { var intValue: Int32 = 0 }
final class VRController {
    let volumeData: [NSData?], moviePosSlider: Slider? = Slider()
    var maxMovieIndex: Int16, curMovieIndexStorage: Int16 = 0, vrView: View?
    init(times: Int, fused: ViewerController, colour: Bool) {
        volumeData = (0..<times).map { var voxel = Float($0 * 10 + 1); return NSData(bytes: &voxel, length: 4) }
        maxMovieIndex = Int16(times)
        vrView = View(self, fused: fused, colour: colour)
    }
    func curMovieIndex() -> Int16 { curMovieIndexStorage }
    func movieFrames() -> Int { Int(maxMovieIndex) }
    func displayROIVolumes() {}
    func notifyVolumeManager() {}
    func titleFollows(time: Int) {}
    SHOW
}

var failed = false
for colour in [false, true] {
    for (fusedTimes, shown) in [(4, 0), (4, 2), (1, 0)] {
        let fused = ViewerController(times: fusedTimes, shown: shown), window = VRController(times: 4, fused: fused, colour: colour)
        // The opening, the player forwards and around, and the slider back.
        for time in [0, 1, 2, 3, 0, 3, 1] {
            window.setMovieFrame(time)
            let expected = [Float(time * 10 + 1), Float(fusedTimes == 1 ? 1 : time * 10 + 1)]
            if window.vrView!.values != expected {
                failed = true
                print("FAIL: a fused series of \(fusedTimes) times, its viewer on \(shown): at time \(time) the window shows \(window.vrView!.values), not \(expected)")
            }
        }
    }
}
exit(failed ? 1 : 0)
"""
fused = FUSED.replace('CHANGE', method('VRView+Volume.swift', 'func changeSource('), 1) \
    .replace('SHOW', method('VRController+Movie.swift', 'func setMovieFrame('), 1)
with tempfile.TemporaryDirectory(prefix='horos-vr-4d-fused-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(fused)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(root / 'Horos/Sources/FourDSeriesGuard.swift'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    if subprocess.run([str(p / 'test')], timeout=60).returncode:
        failures.append('the volume rendering of two fused 4D series does not show one time of both')
exporting = (root / 'Horos/Sources/VRView+Export.swift').read_text(encoding='utf-8')
check('windowController?.setMovieFrame(i)' in exporting and exporting.count('setMovieFrame(Int(movieIndex))') >= 2,
      'the 4D and the rotation exports must show each time with setMovieFrame:')

# The 3D viewers are opened by ThreeDViewerLauncher; the viewer's selectors are its façade.
viewer = (root / 'Horos/Sources/ThreeDViewerLauncher.swift').read_text(encoding='utf-8')

for name, signature in (('openVRViewerForMode', 'func volumeRenderingWindow(mode: String?) -> VRController?'),
                        ('Panel3D', 'func openVolumeRenderingPanel(_ sender: Any?)')):
    scope = body(viewer, signature)
    check(scope, '%s is missing' % name)
    check('FourDSeriesGuard.alignedTimeIndex(requested: Int(viewer.horos_curMovieIndex), count: movies)' in scope,
          '%s must wrap the shared 4D index through FourDSeriesGuard' % name)
    check('renderer?.setMovieFrame(time)' in scope,
          '%s must apply the shared index with setMovieFrame:' % name)
    # The times have to reach the renderer in order for the index to mean the
    # same thing on both sides, so time 0 still seeds the renderer.
    load = scope.find('addMovie(i, to: renderer)')
    apply_at = scope.find('renderer?.setMovieFrame(time)')
    check(load >= 0, '%s must still load every time' % name)
    check(load >= 0 and apply_at > load,
          '%s must call setMovieFrame: after loading the times in order' % name)
    check('let firstAtTime = viewer.horos_pixArray(time).first' in scope and 'firstAtTime.isRGB' in scope
          and 'horos_pixArray(0)' not in scope,
          '%s must read the displayed time, not volume 0, for the CLUT choice' % name)

lookup = body(viewer, 'private func openRenderer(style: String, modes: [String]?) -> VRController?')
check('findRelatedViewers(pixList: viewer.horos_pixList(at: 0))' in lookup,
      'FindRelatedViewers may still identify the series by pixList[0]')
standard = body(viewer, 'func volumeRenderingWindow(mode: String?) -> VRController?')
check('openRenderer(style: "standard", modes: ["VR", "MIP"])' in standard,
      'openVRViewerForMode must look for an open VR or MIP window')
panel = body(viewer, 'func openVolumeRenderingPanel(_ sender: Any?)')
check('openRenderer(style: "panel", modes: nil)' in panel,
      'Panel3D must look for an open panel')

# Leaves from earlier issues must not be reopened by this one.
sr = body(viewer, 'func surfaceRenderingWindow() -> SRController?')
check('FourDSeriesGuard.wrappedIndex(Int(viewer.horos_curMovieIndex)' in sr, 'Surface Rendering wrap must stay')
mpr = body(viewer, 'func orthogonalMPRWindow() -> OrthogonalMPRViewer?')
check('FourDSeriesGuard.alignedTimeIndex(requested:' in mpr, 'Orthogonal MPR wrap must stay')
petct = body(viewer, 'func orthogonalPETCTWindow() -> OrthogonalMPRPETCTViewer?')
check('FourDSeriesGuard.fusionOverlayIndex(hostTime:' in petct, 'PET-CT overlay pin must stay')
# ActivateBlending: is ViewerFusion's (ViewerController+Blending.swift keeps
# the selector); its body, under the reentry guard, is activateBlendingInside.
blending_source = sources.source_text('ViewerFusion')
blend = body(blending_source, 'func activateBlending(_ bC: ViewerController!)') + \
    body(blending_source, 'func activateBlendingInside(_ bC: ViewerController!)')
check('fourDFusionRefusalReason' in blend or 'refuseFourDFusionWithTitle' in blend
      or 'fusionRefusalHostTimes' in blend,
      'ActivateBlending fusion refusal must stay')

renderer = sources.class_text('VRController')
frame = body(renderer, 'public override func setMovieFrame(_ l: Int)')
check('FourDSeriesGuard.wrappedIndex(l, count: Int(maxMovieIndex))' in frame,
      'setMovieFrame: must keep wrapping into the times it loaded')

if failures:
    for item in failures:
        print('FAIL:', item, file=sys.stderr)
    sys.exit(1)
print('PASS: VR and the MIP panel open the aligned 4D time')
