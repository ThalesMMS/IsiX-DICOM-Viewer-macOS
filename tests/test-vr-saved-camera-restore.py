#!/usr/bin/env python3
"""The VR window's saved camera comes back whole: position, focal point, view-up and zoom.

-[VRView get3DStateDictionary] saves the camera with the series' 3D state
(VRMIP-<mode>-<series> in the database's 3DSTATE folder) and
-[VRView set3DStateDictionary:] reads it when the window opens again. A new
view has no volume mapper yet: reading the state is what installs the engine
(engine = 2), and the engine's first installation frames the volume from the
standard anterior view (-resetImage:, -saView:), keeping only the camera's
distance. Installed after the saved camera was set, it turned the view back to
the front: the distance came back, the orientation did not.

The check runs the methods as VRView+State.swift has them, without the app:
both bodies, and the readers of the saved values, are compiled into a stand-in
VRView whose camera is a small model of VTK's (position, focal point, view-up,
clipping range; an azimuth turns the position about the view-up through the
focal point), and whose first engine installation puts the camera in front of
the volume at the same distance, as -resetImage: does.

1. A new view reads no state (the engine is installed and frames the volume),
   the camera is turned 40 degrees in azimuth and 15 in elevation, and its
   state is written to a plist file as -[VRController save3DState] writes it.
2. A second new view reads that file as -[VRController load3DState] reads it.
   Its camera must have the saved position, focal point and view-up (to the
   float precision of the file), and so the saved orientation and distance.
3. A state whose camera is not finite, which a rotation by no finite angle
   left, is not taken: the view keeps the engine's framing of the volume, in a
   slab too, and saves it. A camera that is not finite is not written.
4. The zoom of a parallel projection, which is the camera's parallel scale and
   moves nothing, comes back too, at the view's own supersampling. A state
   without it, as written before it was kept, or with one that is no scale,
   keeps the framing's zoom.
5. A camera saved in the endoscopy projection, inside the volume, comes back
   there with its angle: choosing that projection frames the volume again, and
   chosen after the camera it put it back outside.
6. The camera of a view that was saved without ever framing its volume, which
   looks at the origin from up to a unit away, turned and zoomed or not, is
   left: the volume is framed. A near camera, and one of a volume centred on the
   origin, are taken.

`<git revision>` as an optional argument reads that revision, the negative
control: before the engine was installed first, the second view came back
facing the front; before the parallel scale was kept, the zoom of 4 and the
camera of 5 did not come back; before the camera of 6 was left, the window
opened inside the volume or beside it.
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
failures = []


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def block(source, signature):
    start = source.find(signature)
    if start < 0:
        return ''
    depth, i = 0, source.index('{', start)
    while True:
        if source[i] == '{':
            depth += 1
        elif source[i] == '}':
            depth -= 1
            if depth == 0:
                return source[start:i + 1]
        i += 1


view = read('Horos/Sources/VRView+State.swift')
setter = block(view, '    @objc(set3DStateDictionary:)\n    func set3DStateDictionary(')
unplaced = block(view, '    private func holdsUnplacedCamera(')
getter = block(view, '    @objc(get3DStateDictionary)\n    func get3DStateDictionary(')
readers = re.search(r'\n(/// `\[x floatValue\]`.*?)\nextension VRView \{', view, re.S)
if not (setter and getter and readers):
    print('FAIL: the sources this probe compiles moved; the test needs a new look')
    sys.exit(1)
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun', file=sys.stderr)
    sys.exit(SKIPPED)

MAIN = r'''
import Foundation
import IsiXPreferences
import IsiXVolumeRendering

@@READERS@@

/// VTK's camera and volume, as far as the saved state reaches them.
final class StubVTK {
    var position = [0.0, -100.0, 0.0], focal = [0.0, 0.0, 0.0], viewUp = [0.0, 0.0, 1.0]
    var clipping = [1.0, 1000.0]
    var cameraViewAngle = 30.0
    var cameraParallelScale = 1.0
    var shade = 0
    let hasProperty = true, hasCamera = true, hasVolume = true
    var volumeHasMapper = false
    var center = [0.0, 0.0, 0.0]
    func getVolumeCenter(_ p: UnsafeMutablePointer<Double>) { for i in 0..<3 { p[i] = center[i] } }
    func getFramedCenter(_ p: UnsafeMutablePointer<Double>) { getVolumeCenter(p) }

    func setCameraPosition(_ p: UnsafePointer<Double>) { position = [p[0], p[1], p[2]] }
    func setCameraViewUp(_ p: UnsafePointer<Double>) { viewUp = [p[0], p[1], p[2]] }
    func setCameraFocalPoint(_ p: UnsafePointer<Double>) { focal = [p[0], p[1], p[2]] }
    func setCameraClippingRangeNear(_ near: Double, far: Double) { clipping = [near, far] }
    func getCameraPosition(_ p: UnsafeMutablePointer<Double>) { for i in 0..<3 { p[i] = position[i] } }
    func getCameraViewUp(_ p: UnsafeMutablePointer<Double>) { for i in 0..<3 { p[i] = viewUp[i] } }
    func getCameraFocalPoint(_ p: UnsafeMutablePointer<Double>) { for i in 0..<3 { p[i] = focal[i] } }
    func getCameraClippingRange(_ p: UnsafeMutablePointer<Double>) { p[0] = clipping[0]; p[1] = clipping[1] }

    var distance: Double {
        sqrt((0..<3).reduce(0.0) { $0 + (position[$1] - focal[$1]) * (position[$1] - focal[$1]) })
    }

    /// -resetImage: then -saView: in front of the volume, the distance kept and the whole volume shown.
    func frameFromTheFront(center: [Double]) {
        let d = distance
        focal = center
        position = [center[0], center[1] - d, center[2]]
        viewUp = [0, 0, 1]
        cameraParallelScale = 150
        cameraViewAngle = 30
    }

    /// vtkCamera::Azimuth: the position turns about the view-up through the focal point.
    func azimuth(_ degrees: Double) {
        rotate(about: viewUp, degrees)
    }

    /// vtkCamera::Elevation: about the cross of the direction of projection and the view-up.
    func elevation(_ degrees: Double) {
        let p = (0..<3).map { focal[$0] - position[$0] }
        let axis = [p[1] * viewUp[2] - p[2] * viewUp[1], p[2] * viewUp[0] - p[0] * viewUp[2], p[0] * viewUp[1] - p[1] * viewUp[0]]
        let n = sqrt(axis.reduce(0) { $0 + $1 * $1 })
        rotate(about: axis.map { $0 / n }, degrees)
        // OrthogonalizeViewUp
        let dir = (0..<3).map { focal[$0] - position[$0] }
        let dn = sqrt(dir.reduce(0) { $0 + $1 * $1 })
        let f = dir.map { $0 / dn }
        let dot = (0..<3).reduce(0.0) { $0 + viewUp[$1] * f[$1] }
        var up = (0..<3).map { viewUp[$0] - dot * f[$0] }
        let un = sqrt(up.reduce(0) { $0 + $1 * $1 })
        up = up.map { $0 / un }
        viewUp = up
    }

    private func rotate(about k: [Double], _ degrees: Double) {
        let a = degrees * .pi / 180, c = cos(a), s = sin(a)
        let v = (0..<3).map { position[$0] - focal[$0] }
        let kv = [k[1] * v[2] - k[2] * v[1], k[2] * v[0] - k[0] * v[2], k[0] * v[1] - k[1] * v[0]]
        let kd = (0..<3).reduce(0.0) { $0 + k[$1] * v[$1] }
        position = (0..<3).map { focal[$0] + v[$0] * c + kv[$0] * s + k[$0] * kd * (1 - c) }
    }
}

final class StubPix { let suvConverted = false }
enum VolumeRenderingPreferences { static let defaultShading = "defaultShading" }
struct StubPreferences { subscript(_ key: String) -> Bool { false } }
struct StubGraph { let preferences = StubPreferences() }

struct StubShadowSettings { var enabled = false, intensity: Float = 0.6 }
final class StubShadows { var settings = StubShadowSettings() }

final class VRView: NSObject {
    let volumeShadows = StubShadows()
    let horos_vtk = StubVTK()
    let processGraph = StubGraph()
    let horos_firstObject: StubPix? = StubPix()
    var horos_firstTime = true
    var renderingMode = 0
    var horos_superSampling: Float = 2
    var horos_wl: Float = 40, horos_ww: Float = 400
    var horos_projectionMode: Int32 = 1
    var horos_clippingRangeThickness = 0.0
    var horos_clipRangeActivated = false
    var dontResetImage = false
    var shadingValues: [Float] = [0.15, 0.9, 0.3, 15]
    var viewAngleAdjustable: Bool { horos_projectionMode != 1 }

    func setShadingValues(_ a: Float, _ d: Float, _ s: Float, _ p: Float) { shadingValues = [a, d, s, p] }
    func getShadingValues(_ a: UnsafeMutablePointer<Float>, _ d: UnsafeMutablePointer<Float>,
                          _ s: UnsafeMutablePointer<Float>, _ p: UnsafeMutablePointer<Float>) {
        a.pointee = shadingValues[0]; d.pointee = shadingValues[1]; s.pointee = shadingValues[2]; p.pointee = shadingValues[3]
    }
    func setWLWW(_ wl: Float, _ ww: Float) { horos_wl = wl; horos_ww = ww }
    func getClippingRangeThickness() -> Double { horos_clippingRangeThickness / Double(horos_superSampling) }

    /// -resetImage:, as the engine's first installation, a slab switched
    /// outside a restore, and the endoscopy projection call it.
    func resetImage() { horos_vtk.frameFromTheFront(center: horos_vtk.center) }

    /// The engine: its first installation frames the volume (-instantiateEngine:).
    var engine: Int32 = 0 {
        didSet {
            horos_vtk.volumeHasMapper = true
            if horos_firstTime { resetImage() }
        }
    }

    /// Perspective and parallel keep the camera; a slab on or the endoscopy reset it.
    var projectionMode: Int32 {
        get { horos_projectionMode }
        set {
            horos_projectionMode = newValue
            horos_vtk.cameraViewAngle = newValue == 2 ? 60 : 30
            if horos_clipRangeActivated || newValue == 2 { resetImage() }
        }
    }
    var viewAngle: Double {
        get { horos_vtk.cameraViewAngle }
        set { horos_vtk.cameraViewAngle = newValue }
    }
    var clipRangeActivated: Bool {
        get { horos_clipRangeActivated }
        set {
            clippingRangeThickness = newValue ? 2 : 0
            if !dontResetImage { resetImage() }
        }
    }
    var clippingRangeThickness: Double {
        get { horos_clippingRangeThickness }
        set {
            horos_clippingRangeThickness = newValue * Double(horos_superSampling)
            horos_clipRangeActivated = newValue != 0
        }
    }
}

extension VRView {
@@SETTER@@

@@GETTER@@
}

func line(_ name: String, _ values: [Double]) -> String {
    name + " " + values.map { String(format: "%.9g", $0) }.joined(separator: " ")
}

let file = CommandLine.arguments[1]

// 1. A new view, the camera turned, the state written.
let first = VRView()
first.set3DStateDictionary(nil)
print(line("framed", first.horos_vtk.position))
first.horos_vtk.azimuth(40)
first.horos_vtk.elevation(15)
let turned = first.horos_vtk
print(line("turnedPosition", turned.position))
print(line("turnedFocal", turned.focal))
print(line("turnedViewUp", turned.viewUp))
print(line("turnedDistance", [turned.distance]))
guard let saved = first.get3DStateDictionary(), saved.write(toFile: file, atomically: true) else {
    print("notWritten")
    exit(3)
}

// 2. Another new view, the file read.
let second = VRView()
second.set3DStateDictionary(NSDictionary(contentsOfFile: file) as? [AnyHashable: Any])
let back = second.horos_vtk
print(line("backPosition", back.position))
print(line("backFocal", back.focal))
print(line("backViewUp", back.viewUp))
print(line("backDistance", [back.distance]))
print("engineInstalled", back.volumeHasMapper)

// 4. The zoom, in a view of the same supersampling, of twice as much, and from states without one.
let zoomed = VRView()
zoomed.set3DStateDictionary(nil)
print(line("framedScale", [zoomed.horos_vtk.cameraParallelScale]))
zoomed.horos_vtk.azimuth(40)
zoomed.horos_vtk.cameraParallelScale /= 4
guard zoomed.get3DStateDictionary()!.write(toFile: file + "-zoomed", atomically: true) else { exit(5) }
print(line("zoomedPosition", zoomed.horos_vtk.position))
print(line("zoomedScale", [zoomed.horos_vtk.cameraParallelScale]))
func opened(_ name: String, superSampling: Float = 2, _ change: (NSMutableDictionary) -> Void = { _ in }) -> VRView {
    let state = NSMutableDictionary(contentsOfFile: file + "-" + name)!
    change(state)
    let view = VRView()
    view.horos_superSampling = superSampling
    view.set3DStateDictionary(state as? [AnyHashable: Any])
    return view
}
for (name, view) in [("same", opened("zoomed")), ("twice", opened("zoomed", superSampling: 4)),
                     ("older", opened("zoomed") { $0.removeObject(forKey: "CameraParallelScale") }),
                     ("zero", opened("zoomed") { $0["CameraParallelScale"] = NSNumber(value: 0) }),
                     ("noNumber", opened("zoomed") { $0["CameraParallelScale"] = NSNumber(value: Float.nan) })] {
    print(line(name + "Position", view.horos_vtk.position))
    print(line(name + "Scale", [view.horos_vtk.cameraParallelScale]))
}

// 5. A camera inside the volume, in the endoscopy projection.
let inside = VRView()
inside.set3DStateDictionary(nil)
inside.projectionMode = 2
inside.viewAngle = 75
inside.horos_vtk.position = [12, -7, 30]
inside.horos_vtk.focal = [13, -7, 34]
inside.horos_vtk.viewUp = [0, 1, 0]
guard inside.get3DStateDictionary()!.write(toFile: file + "-inside", atomically: true) else { exit(6) }
let returned = opened("inside")
print(line("insidePosition", returned.horos_vtk.position))
print(line("insideFocal", returned.horos_vtk.focal))
print(line("insideViewUp", returned.horos_vtk.viewUp))
print(line("insideProjection", [Double(returned.projectionMode), returned.viewAngle]))

// 6. A state written by a view that never looked at its volume: the camera on the
// origin, whatever it was turned or zoomed by. One of a volume centred on the
// origin is the user's, however near.
func openedAway(_ center: [Double], position: [Double], focal: [Double], scale: Double) -> VRView {
    let state = NSMutableDictionary(contentsOfFile: file)!
    state["CameraPosition"] = position.map { NSNumber(value: Float($0)) }
    state["CameraFocalPoint"] = focal.map { NSNumber(value: Float($0)) }
    state["CameraParallelScale"] = NSNumber(value: Float(scale))
    let view = VRView()
    view.horos_vtk.center = center
    view.set3DStateDictionary(state as? [AnyHashable: Any])
    return view
}
for (name, view) in [("unplaced", openedAway([50, 60, 70], position: [2.0 / 3, 0, 0], focal: [0, 0, 0], scale: 1)),
                     ("unplacedZoomed", openedAway([50, 60, 70], position: [0, 0.4, 0.3], focal: [0, 0, 0], scale: 0.25)),
                     ("unplacedCentred", openedAway([0, 0, 0], position: [2.0 / 3, 0, 0], focal: [0, 0, 0], scale: 1)),
                     ("near", openedAway([50, 60, 70], position: [50.5, 60, 70], focal: [50, 60, 70], scale: 1)),
                     ("centred", openedAway([0, 0, 0], position: [30, 0, 0], focal: [0, 0, 0], scale: 20))] {
    print(line(name + "Position", view.horos_vtk.position))
    print(line(name + "Focal", view.horos_vtk.focal))
    print(line(name + "Scale", [view.horos_vtk.cameraParallelScale]))
}

// 3. The state of a camera that is not finite, with and without a slab.
let damaged = VRView()
damaged.set3DStateDictionary(nil)
damaged.horos_vtk.azimuth(.infinity)
let withoutCamera = damaged.get3DStateDictionary()!
print("savedNotFinite", withoutCamera.allKeys.contains { ($0 as! String).hasPrefix("Camera") })
for slab in [false, true] {
    let state = NSMutableDictionary(contentsOfFile: file)!
    state["CameraPosition"] = [Float.nan, Float.nan, Float.nan].map { NSNumber(value: $0) }
    state["clipRangeActivated"] = NSNumber(value: slab)
    state["clippingRangeThickness"] = NSNumber(value: Float(slab ? 5 : 0))
    guard state.write(toFile: file + "-damaged", atomically: true) else { exit(4) }
    for (name, dict) in [("damaged", NSDictionary(contentsOfFile: file + "-damaged")!), ("missing", withoutCamera)] {
        let view = VRView()
        view.set3DStateDictionary(dict as? [AnyHashable: Any])
        print(line("\(name)\(slab)Position", view.horos_vtk.position))
        print(line("\(name)\(slab)Saved", (view.get3DStateDictionary()?["CameraPosition"] as? [NSNumber])?.map(\.doubleValue) ?? []))
        print("\(name)\(slab)Flag", view.dontResetImage)
    }
}
'''

with tempfile.TemporaryDirectory() as tmp:
    t = Path(tmp)
    (t / 'main.swift').write_text(MAIN.replace('@@READERS@@', readers.group(1))
                                  .replace('@@SETTER@@', setter + '\n\n' + unplaced).replace('@@GETTER@@', getter))
    # The setter brings the saved shading within the panel's ranges (IsiXPreferences).
    target = ['-target', 'arm64-apple-macos15.0']
    flags = (isix_modules.module_flags('IsiXPreferences', t / 'modules', target)
             + isix_modules.module_flags('IsiXVolumeRendering', t / 'modules', target))
    swift = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', *target, *flags, str(t / 'main.swift'), '-o', 'probe'],
                           cwd=t, capture_output=True, text=True, timeout=300)
    if swift.returncode:
        print('FAIL: the probe does not build:\n' + swift.stderr[-3000:])
        sys.exit(1)
    state = t / 'VRMIP-0-probe'
    run = subprocess.run([str(t / 'probe'), str(state)], capture_output=True, text=True, timeout=60)
    if run.returncode:
        print(f'FAIL: the probe stopped with {run.returncode}: {run.stdout.strip()[-500:]} {run.stderr.strip()[-500:]}')
        sys.exit(1)
    values = {}
    for text in run.stdout.splitlines():
        name, *rest = text.split(' ')
        values[name] = rest
    print('\n'.join(run.stdout.splitlines()))

    def numbers(name):
        return [float(v) for v in values.get(name, [])]

    def close(a, b, tolerance):
        return len(a) == len(b) and all(abs(x - y) <= tolerance * max(1.0, abs(y)) for x, y in zip(a, b))

    # The file keeps floats: 1e-5 relative.
    turned_position, framed = numbers('turnedPosition'), numbers('framed')
    if close(turned_position, framed, 1e-3):
        failures.append('the probe did not turn the camera')
    for part in ('Position', 'Focal', 'ViewUp'):
        if not close(numbers('back' + part), numbers('turned' + part), 1e-5):
            failures.append(f'the camera {part.lower()} read back {values.get("back" + part)} '
                            f'is not the saved one {values.get("turned" + part)}')
    if not close(numbers('backDistance'), numbers('turnedDistance'), 1e-5):
        failures.append('the camera distance did not come back')
    for name, factor in (('same', 1), ('twice', 2), ('older', 1), ('zero', 1), ('noNumber', 1)):
        if not close(numbers(name + 'Position'), [factor * v for v in numbers('zoomedPosition')], 1e-5):
            failures.append(f'{name}: the camera position is {values.get(name + "Position")}, not {factor} times the saved one')
        scale = [factor * v for v in numbers('zoomedScale' if name in ('same', 'twice') else 'framedScale')]
        if not close(numbers(name + 'Scale'), scale, 1e-5):
            failures.append(f'{name}: the parallel scale is {values.get(name + "Scale")}, not {scale}: the zoom did not come back as it should')
    for part, expected in (('Position', [12, -7, 30]), ('Focal', [13, -7, 34]), ('ViewUp', [0, 1, 0]), ('Projection', [2, 75])):
        if not close(numbers('inside' + part), expected, 1e-5):
            failures.append(f'a camera saved in the endoscopy projection: its {part.lower()} came back as {values.get("inside" + part)}, not {expected}')
    for name, position, focal, scale in (
            ('unplaced', [50, -40, 70], [50, 60, 70], 150), ('unplacedZoomed', [50, -40, 70], [50, 60, 70], 150),
            ('unplacedCentred', framed, [0, 0, 0], 150), ('near', [50.5, 60, 70], [50, 60, 70], 1),
            ('centred', [30, 0, 0], [0, 0, 0], 20)):
        got = [numbers(name + part) for part in ('Position', 'Focal', 'Scale')]
        if not all(close(a, b, 1e-5) for a, b in zip(got, (position, focal, [scale]))):
            failures.append(f'{name}: the camera is {got}, not {position}, {focal}, {scale}')
    if values.get('savedNotFinite') != ['false']:
        failures.append('a camera that is not finite is saved with the state')
    for name in ('damagedfalse', 'damagedtrue', 'missingfalse', 'missingtrue'):
        for part in ('Position', 'Saved'):
            if not close(numbers(name + part), framed, 1e-5):
                failures.append(f'{name}: the camera {part.lower()} is {values.get(name + part)}, not that of the framed volume')
        if values.get(name + 'Flag') != ['false']:
            failures.append(f'{name}: the view no longer frames the volume when asked')
    if values.get('engineInstalled') != ['true']:
        failures.append('reading the state must still install the engine')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: a turned camera saved with the VR state comes back with its position, focal point, view-up and zoom, in the endoscopy projection too')
