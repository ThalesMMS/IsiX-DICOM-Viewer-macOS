#!/usr/bin/env python3
"""A 3D window opened on a fused pair frames and crops the volume it shows.

Such a window fuses before the volume has its ray caster, which comes with the
3D state (-set3DStateDictionary:). VTK gives a volume without one no bounds:
framed then, the camera stays on the origin, and the crop box placed then is a
cube of one unit about it (test-vtk-volume-view-adapter.py measures both). The
view did both at the fusion, drew a frame, and took that frame for the first
preparation done when the engine came: the window opened on a corner of the
volume, and Reset brought the camera back, not the crop.

The methods are compiled as VRView's extensions have them, into a stand-in view
whose VTK is a model of those two facts, of the planes on each mapper and of the
frames drawn. Checked here:

1. fused or not, with or without a frame drawn before the engine, the first
   engine leaves the camera on the volume and the box around all of it, once;
2. nothing is framed, cropped or drawn at the fusion while there is no volume to
   show; the hidden view of the MPR, which has no box, does as it did;
3. a later engine, a pair fused in an open window and a slab keep the crop and
   the camera in place, and without a crop none is put: the box is around the
   volume, and cut what a larger fused series has outside it, at the first step
   of a 4D pair for one;
4. Reset, and a camera kept from a damaged view, give back the whole volume for
   the crop the view made by mistake, and leave a crop made by hand, however
   small; a camera taken without a crop, of the undo or of a fly-through, puts
   none and takes off the one in place, one taken with a crop puts it back;
5. a view resized, this one or the surface rendering's, outside a drag, and at the end of one, asks for a frame, and
   not when its size stays; the text that says the view's size says the new one.

`<git revision>` as an optional argument reads that revision, the negative
control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import isix_modules

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def block(source, signature):
    """A method; nothing where the revision does not have it."""
    start = source.find(signature)
    if start < 0:
        return ''
    depth, i = 0, source.index('{', start)
    while True:
        depth += {'{': 1, '}': -1}.get(source[i], 0)
        if depth == 0:
            return source[start:i + 1]
        i += 1


engine, state, crop, camera, render = (read(f'Horos/Sources/VRView+{name}.swift')
                                       for name in ('Engine', 'State', 'Crop', 'Camera', 'Render'))
methods = [block(engine, '    func instantiateEngine(_ e: Int32)'),
           block(engine, '    dynamic func setEngine(_ newEngine: Int, showWait: Bool)'),
           block(engine, '    func installEngineIfNeeded()'),
           block(engine, '    func setBlendingEngine(_ engineID: Int, showWait: Bool)'),
           block(state, '    func resetImage(_ sender: Any?)')]
if not all(methods):
    print('FAIL: the sources this probe compiles moved; the test needs a new look')
    sys.exit(1)
methods.append(block(crop, '    func restoreUnplacedCrop()'))
# What -setCamera: does with a camera's planes.
planes = re.search(r'(?:        if cam\.holdsNoCrop \{\n.*?\n)?\s*vtk\.setCropPlanesOrigins\(cropOrigins, normals: cropNormals\)\n.*?(?=\n        // fusion percentage)',
                   block(camera, '    func setCamera(_ cam: Camera!)'), re.S)
# What -cameraWithThumbnail: says of the planes it takes; nothing before it did.
marked = re.search(r'\n        if planeCount == 6 .*', block(camera, '    func camera(withThumbnail produceThumbnail: Bool)'))
scene = read('Horos/Sources/SceneView.swift')
scene_resize = [block(scene, '    override func setFrameSize('), block(scene, '    override func viewDidEndLiveResize(')]
measure = read('Horos/Sources/VRView+Measure.swift')
resize = [block(render, '    public override func setFrameSize('), block(render, '    public override func viewDidEndLiveResize('),
          block(measure, '    private func viewSizeText('), block(measure, '    func updateViewSizeText(')]
if not planes or not resize[0] or not scene_resize[0]:
    print('FAIL: the sources this probe compiles moved; the test needs a new look')
    sys.exit(1)
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun', file=sys.stderr)
    sys.exit(SKIPPED)

MAIN = r'''
import AppKit
import IsiXVolumeRendering

enum CConversion { static func int(_ d: Double) -> Int32 { Int32(d) } }

typealias Box = [Double]    // x low, x high, y low, y high, z low, z high
let unit: Box = [-1, 1, -1, 1, -1, 1], ct: Box = [100, 115, 200, 215, 300, 315]

/// VTK as the adapter's test measures it: no bounds without a ray caster.
final class StubVTK {
    var bounds = ct, hasVolume = true, volumeHasMapper = false, blendingMapper = false
    var box = unit, focal = [0.0, 0, 0], applied: Box?, fusedApplied: Box?, held: Box?, boxShown = false
    var framings = 0, placings = 0

    func holdAppliedCrop() { held = volumeHasMapper ? applied : nil }
    func applyHeldCrop() -> Bool { put(held) }
    func reapplyAppliedCrop() -> Bool { put(volumeHasMapper ? applied : nil) }
    func releaseHeldCrop() { held = nil }
    func executeCropCallback() { _ = put(box) }
    func placeCropBox() { box = volumeHasMapper ? bounds : unit; placings += 1 }
    func attachVolumeMapper() {}
    func attachBlendingMapper() { blendingMapper = true }
    func hideCropBox() { boxShown = false }
    var hasAppliedCrop: Bool { volumeHasMapper && applied != nil }
    func removeCrop() {
        guard hasAppliedCrop else { return }
        (applied, fusedApplied) = (nil, nil)
        placeCropBox()
    }
    func setVolumeMinimumImageSampleDistance(_ d: Float) {}
    func setBlendingMinimumImageSampleDistance(_ d: Float) {}
    func setVolumeMinimumImageSampleDistance(_ d: Float, sampleDistance: Float, maximumImageSampleDistance: Float) {}
    private func put(_ crop: Box?) -> Bool {
        guard let crop else { return false }
        if volumeHasMapper { applied = crop }
        if blendingMapper { fusedApplied = crop }
        return true
    }
    func frame() {
        framings += 1
        if volumeHasMapper { focal = (0..<3).map { (bounds[2 * $0] + bounds[2 * $0 + 1]) / 2 } }
    }
    func getAppliedCropOrigins(_ o: UnsafeMutablePointer<Double>, normals n: UnsafeMutablePointer<Double>, bounds b: UnsafeMutablePointer<Double>) -> Bool {
        guard volumeHasMapper, let applied else { return false }
        let planes = VRView.planes(applied)
        for i in 0..<18 { o[i] = planes.origins[i]; n[i] = planes.normals[i] }
        for i in 0..<6 { b[i] = bounds[i] }
        return true
    }
    func setCropPlanesOrigins(_ o: [Double], normals n: [Double]) { _ = put((0..<6).map { o[3 * $0 + $0 / 2] }) }
}

final class StubCamera {
    let box: Box
    var holdsNoCrop = false
    init(_ b: Box) { box = b }
    func markWithoutCrop() { holdsNoCrop = true }
}
enum ToolMode: Int32 { case t3DRotate = 7 }
final class StubController {
    let named: String
    init(_ name: String) { named = name }
    func style() -> String? { named }
    func toolsMatrix() -> NSMatrix? { nil }
    func horosVolumeMetalRelease() {}
}
final class WaitRendering { init(_ s: String) {}; func start() {}; func end() {}; func close() {} }
enum VRInteractionGeometry { static func drawnEngine(for e: Int, hidden: Bool) -> Int { hidden ? 0 : 2 } }
enum VolumeRenderingPreferences { static let bestRendering = "" }
struct StubGraph { struct Values { subscript(_ k: String) -> Float { 1 } }; let preferences = Values() }

class Base: NSView {
    var asked = 0, dragging = false
    override var needsDisplay: Bool { get { super.needsDisplay } set { if newValue { asked += 1 } } }
    override var inLiveResize: Bool { dragging }
}

final class VRView: Base {
    let horos_vtk = StubVTK(), processGraph = StubGraph()
    var horos_controller: StubController?, horos_blendingController: NSObject? = NSObject()
    var horos_firstTime = true, horos_LOD: Float = 2, lowResLODFactor: Float = 1, renderingMode = 0, horos_engine: Int32 = 2
    var horos_clipRangeActivated = false, drawn = 0, prepared = 0
    var horosIsHiddenRenderer: Bool { horos_controller?.style() == "noNib" }

    let horosCanDrawFrame = true
    var pixelInformation: NSTextField?

    func allocateCPUMapper() { horos_vtk.volumeHasMapper = true }
    func setLOD(_ l: Float) {}
    func setMode(_ m: Int) {}
    func setBlendingMode(_ m: Int) {}
    func setCurrentTool(_ t: ToolMode) {}
    func goToCenter() {}
    func saView(_ s: Any?) {}
    func horosResetCameraFitting(_ fit: Bool) { horos_vtk.frame() }
    func prepareRenderWindow() -> Bool { prepared += 1; return true }
    /// A frame, as VRView+Render.swift draws it.
    override func display() { drawn += 1; horos_firstTime = false }

    static func planes(_ b: Box) -> (origins: [Double], normals: [Double]) {
        var origins: [Double] = [], normals: [Double] = []
        for i in 0..<6 {
            var o = (0..<3).map { (b[2 * $0] + b[2 * $0 + 1]) / 2 }, n = [0.0, 0, 0]
            o[i / 2] = b[i]
            n[i / 2] = i % 2 == 0 ? 1 : -1
            origins += o
            normals += n
        }
        return (origins, normals)
    }
    /// The planes of a camera, as -setCamera: applies them.
    func takeCrop(_ cam: StubCamera) {
        let vtk = horos_vtk
        let (cropOrigins, cropNormals) = VRView.planes(cam.box)
@@PLANES@@
    }
    /// The camera -cameraWithThumbnail: takes: the crop's planes, or the box's.
    func camera() -> StubCamera {
        let vtk = horos_vtk, planeCount = 6, cam = StubCamera(vtk.applied ?? vtk.box)
@@MARKED@@
        return cam
    }
@@RESIZE@@
}
extension VRView {
@@METHODS@@
}
/// The surface rendering's view.
final class Scene: Base {
    @discardableResult func prepareRenderWindow() -> Bool { true }
@@SCENERESIZE@@
}

var failures = 0
func check(_ right: Bool, _ what: String) {
    print(right ? "PASS:" : "FAIL:", what)
    if !right { failures += 1 }
}
func view(_ style: String = "standard") -> VRView {
    let v = VRView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    v.horos_controller = StubController(style)
    v.asked = 0
    return v
}
let middle = [107.5, 207.5, 307.5]
/// What is shown of the volume: all of it without planes, or with those of its bounds.
func whole(_ v: VRView) -> Bool {
    [v.horos_vtk.applied, v.horos_vtk.fusedApplied].allSatisfy { $0 == nil || $0! == ct } && v.horos_vtk.box == ct
}

// 1 and 2.
for style in ["standard", "panel"] {
    for (name, fused, drawnBefore) in [("alone", false, false), ("fused", true, false), ("drawn before its engine", false, true),
                                       ("fused and drawn before its engine", true, true)] {
        let v = view(style)
        if fused {
            v.setBlendingEngine(2, showWait: true)
            check(v.horos_vtk.framings == 0 && v.horos_vtk.placings == 0 && v.drawn == 0,
                  "\(style), \(name): nothing is framed, cropped or drawn before the volume")
        }
        if drawnBefore { v.display() }
        v.installEngineIfNeeded()
        check(v.horos_vtk.focal == middle && whole(v), "\(style), \(name): the camera is on the volume and none of it is cropped")
        // The crop tool puts the box's planes on both series.
        v.horos_vtk.executeCropCallback()
        check(whole(v), "\(style), \(name): the crop tool starts with the whole volume")
    }
}
for drawnBefore in [false, true] {
    let v = view("noNib")
    if drawnBefore { v.display() }
    let frames = v.drawn
    v.setBlendingEngine(0, showWait: true)
    v.setEngine(0, showWait: true)
    check(v.horos_vtk.framings == 0 && v.horos_vtk.placings == 0 && v.drawn == frames + 2, "the hidden view is not framed or cropped, and is asked for its frames")
}

// 3.
let small: Box = [107, 108, 207, 208, 307, 308]
do {
    let v = view()
    v.horos_blendingController = nil
    v.installEngineIfNeeded()
    v.horos_vtk.applied = small
    v.horos_vtk.focal = [101, 202, 303]
    v.setEngine(2, showWait: false)
    check(v.horos_vtk.applied == small && v.horos_vtk.focal == [101, 202, 303], "a later engine keeps the crop and the camera")
    v.horos_blendingController = NSObject()
    v.setBlendingEngine(2, showWait: true)
    check(v.horos_vtk.fusedApplied == small && v.horos_vtk.focal == [101, 202, 303] && v.drawn > 2, "a pair fused in an open window takes its crop and camera, and is drawn")
}
for fusedFirst in [true, false] {
    let v = view()
    if fusedFirst { v.setBlendingEngine(2, showWait: true) }
    v.installEngineIfNeeded()
    if !fusedFirst { v.setBlendingEngine(2, showWait: true) }
    // The next time of a 4D pair: both ray casters are made again.
    v.instantiateEngine(2)
    v.setBlendingEngine(2, showWait: false)
    check(v.horos_vtk.applied == nil && v.horos_vtk.fusedApplied == nil,
          "fused \(fusedFirst ? "at the opening" : "in the open window"), the pair is not cut to the volume's box, then or at the next time")
}

// 4.
for (name, crop, kept) in [("the crop made by mistake", unit, false), ("a small crop made by hand", small, true),
                           ("a crop near the origin made by hand", [-1, 1, -1, 1, -1, 1.2], true)] {
    let v = view()
    v.setBlendingEngine(2, showWait: true)
    v.installEngineIfNeeded()
    v.horos_vtk.applied = crop
    v.horos_vtk.fusedApplied = crop
    v.resetImage(nil)
    check(v.horos_vtk.applied == (kept ? crop : ct) && v.horos_vtk.fusedApplied == (kept ? crop : ct), "Reset \(kept ? "keeps" : "drops") \(name)")
    let other = view()
    other.setBlendingEngine(2, showWait: true)
    other.installEngineIfNeeded()
    other.takeCrop(StubCamera(crop))
    check(other.horos_vtk.applied == (kept ? crop : ct) && other.horos_vtk.fusedApplied == (kept ? crop : ct), "a camera \(kept ? "keeps" : "drops") \(name)")
}

// A camera of the undo or of a fly-through, in a pair whose fused series is larger.
do {
    let v = view()
    v.setBlendingEngine(2, showWait: true)
    v.installEngineIfNeeded()
    let uncropped = v.camera()
    v.takeCrop(uncropped)
    check(v.horos_vtk.applied == nil && v.horos_vtk.fusedApplied == nil, "a camera taken without a crop puts none")
    v.horos_vtk.box = small
    v.horos_vtk.executeCropCallback()
    let cropped = v.camera()
    v.takeCrop(uncropped)
    check(v.horos_vtk.applied == nil && v.horos_vtk.fusedApplied == nil && v.horos_vtk.box == ct, "and takes off the crop made since")
    v.takeCrop(cropped)
    check(v.horos_vtk.applied == small && v.horos_vtk.fusedApplied == small, "a camera taken with a crop puts it back on both series")
    // The crop tool's box as it opens, untouched: a crop to the volume.
    v.horos_vtk.applied = ct
    let toVolume = v.camera()
    v.takeCrop(toVolume)
    check(v.horos_vtk.fusedApplied == ct, "a crop to the whole volume stays one")
}

// 5.
for v in [view(), Scene(frame: NSRect(x: 0, y: 0, width: 100, height: 100))] as [Base] {
    v.asked = 0
    v.setFrameSize(NSSize(width: 200, height: 100))
    check(v.asked == 1, "a resized view asks for a frame")
    v.setFrameSize(NSSize(width: 200, height: 100))
    check(v.asked == 1, "the same size asks for none")
    v.dragging = true
    for width in 201..<220 { v.setFrameSize(NSSize(width: width, height: 100)) }
    check(v.asked == 1, "a drag does not cast the volume at each step")
    v.dragging = false
    v.viewDidEndLiveResize()
    check(v.asked == 2, "the end of a drag asks for a frame")
}
do {
    let v = view(), field = NSTextField(labelWithString: "")
    v.pixelInformation = field
    v.setFrameSize(NSSize(width: 300, height: 100))
    check(field.stringValue == "", "an empty text stays empty at a resize")
    field.stringValue = "View Size: 300 x 100   Pixel: 40"
    v.setFrameSize(NSSize(width: 400, height: 250))
    check(field.stringValue == "View Size: 400 x 250", "the size said is the new one, without the pixel of the old one")
    field.stringValue = "Another text"
    v.setFrameSize(NSSize(width: 300, height: 100))
    check(field.stringValue == "Another text", "another text stays")
}
exit(failures == 0 ? 0 : 1)
'''

with tempfile.TemporaryDirectory() as tmp:
    t = Path(tmp)
    (t / 'main.swift').write_text(MAIN.replace('@@METHODS@@', '\n\n'.join(methods)).replace('@@PLANES@@', planes.group(0))
                                  
                                  .replace('@@RESIZE@@', '\n\n'.join(resize)).replace('@@SCENERESIZE@@', '\n\n'.join(scene_resize))
                                  .replace('@@MARKED@@', marked.group(0) if marked else ''))
    target = ['-target', 'arm64-apple-macos15.0']
    flags = isix_modules.module_flags('IsiXVolumeRendering', t / 'modules', target)
    swift = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', *target, *flags, str(t / 'main.swift'), '-o', 'probe'],
                           cwd=t, capture_output=True, text=True, timeout=300)
    if swift.returncode:
        print('FAIL: the probe does not build:\n' + swift.stderr[-3000:])
        sys.exit(1)
    run = subprocess.run([str(t / 'probe')], capture_output=True, text=True, timeout=60)
    print(run.stdout, end='')
    if run.returncode:
        print(f'FAIL: the probe ended with {run.returncode} {run.stderr.strip()[-500:]}')
        sys.exit(1)
print('PASS: a fused pair opens framed and whole, and a crop made by mistake does not stay')
