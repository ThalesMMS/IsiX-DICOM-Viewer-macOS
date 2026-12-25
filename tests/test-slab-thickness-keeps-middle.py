#!/usr/bin/env python3
"""The planes of the 3D MPR and of the curved MPR stay where they are when the slab's thickness changes, whatever has the focus.

The camera of a plane is at the start of its slab. The window moved back only
the camera of the plane with the focus, and counted on that one to centre the
other two. With the cursor in the thickness field, or the curved view or a
section selected, no plane has it: the third was moved, and the slab of the
other two grew to one side, with the cross half the change away from where it
was, 9.5 mm from 1 to 20 mm.

* The setter of each controller is compiled as it is, with ReconstructionSlab
  and the rule of MPRPlaneRules, over planes that make their picture as the
  volume view does, at the start of the slab plus half of its thickness. From
  1 to 20 mm and back the three middles stay, with no plane selected and with
  each one selected, at two samplings of the volume.
* Neither setter asks selectedView() which plane to correct.

    python3 tests/test-slab-thickness-keeps-middle.py [<git revision>]

A revision reads the setters from it instead of the tree: the negative control.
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
        return subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], text=True)
    return (ROOT / path).read_text(encoding='utf-8')


def block(text, signature):
    opening = text.index('{', text.index(signature))
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[opening:index + 1]
    raise AssertionError('not closed: ' + signature)


STANDINS = r'''
import Foundation
import simd

final class Point3D: NSObject {
    let x: Float, y: Float, z: Float
    init(_ p: SIMD3<Double>) { x = Float(p.x); y = Float(p.y); z = Float(p.z) }
    static func point(withX x: Float, y: Float, z: Float) -> Point3D { Point3D(SIMD3(Double(x), Double(y), Double(z))) }
    var vector: SIMD3<Double> { SIMD3(Double(x), Double(y), Double(z)) }
}
final class Camera { var position: Point3D!, focalPoint: Point3D! }
protocol PreferenceStore { subscript(key: String) -> Float { get } }
enum VolumeRenderingPreferences { static let superSampling = "superSampling" }
struct Store: PreferenceStore { let superSampling: Float; subscript(key: String) -> Float { superSampling } }

/// The volume view the three planes share: it is set in the window's units, and kept in those of the cameras.
final class VRView {
    let superSampling: Double
    var kept = 0.0, dontResetImage = false, lowResLODFactor: Float = 1
    var clippingRangeThickness: Double { get { kept } set { kept = newValue * superSampling } }
    init(_ superSampling: Double) { self.superSampling = superSampling }
}
final class Pix {
    var normal = SIMD3<Double>(0, 0, 1)
    func orientation(_ cosines: UnsafeMutablePointer<Float>) { for i in 0..<3 { cosines[6 + i] = Float(normal[i]) } }
}
final class Plane {
    var camera: Camera? = Camera(), pix: Pix? = Pix(), vrView: VRView?, middle = SIMD3<Double>()
    let window: () -> Window?
    init(_ window: @escaping () -> Window?) { self.window = window }
    var isKeyView: Bool { window()?.focus === self }
    func restoreCamera() {}
    func updateViewMPR(onLoading: Bool) { draw(); if isKeyView { window()?.centre(on: self) } }
    /// The picture is of the middle of the slab; the camera read back aims 40 units away.
    func draw() {
        guard let camera, let vrView else { return }
        let start = camera.position.vector, direction = simd_normalize(camera.focalPoint.vector - start)
        middle = start + vrView.clippingRangeThickness / 2 * direction
        pix?.normal = direction
        camera.focalPoint = Point3D(start + 40 * direction)
    }
}
class Window {
    let preferenceStore: Store, vr: VRView
    var focus: Plane?
    var _clippingRangeThickness: Float = 0, isInitializing = false
    lazy var mprView1: Plane? = Plane { [weak self] in self }
    lazy var mprView2: Plane? = Plane { [weak self] in self }
    lazy var mprView3: Plane? = Plane { [weak self] in self }
    var planes: [Plane] { [mprView1, mprView2, mprView3].compactMap { $0 } }
    var hiddenVRView: VRView? { vr }
    init(_ superSampling: Float) {
        preferenceStore = Store(superSampling: superSampling)
        vr = VRView(Double(superSampling))
    }
    func selectedView() -> Plane? { focus ?? mprView3 }
    /// computeCrossReferenceLines: the others go to the middle of the plane with the focus.
    func centre(on plane: Plane) {
        for other in planes where other !== plane {
            let direction = simd_normalize(other.camera!.focalPoint.vector - other.camera!.position.vector), start = plane.middle - vr.clippingRangeThickness / 2 * direction
            other.camera!.position = Point3D(start)
            other.camera!.focalPoint = Point3D(plane.middle + direction)
            other.draw()
        }
    }
    func refreshThickSlabSliderPosition() {}
    func setClippingRangeThicknessValue(_ f: Float) {}
}
final class Path { var thickness: CGFloat = 0 }
final class CurvedView { var orangeSlabThickness: CGFloat = 0, purpleSlabThickness: CGFloat = 0, blueSlabThickness: CGFloat = 0 }

final class MPRWindow: Window {
    func willChangeValue(forKey: String) {}
    func didChangeValue(forKey: String) {}
    override func setClippingRangeThicknessValue(_ f: Float) @@MPRController@@
}
final class CPRWindow: Window {
    var _curvedPath: Path?, cprView: CurvedView?
    func willChangeValue(forKey: String) {}
    func didChangeValue(forKey: String) {}
    func curvedPathSlabThickness() -> CGFloat { 0 }
    func showCurvedPathInViews() {}
    override func setClippingRangeThicknessValue(_ f: Float) @@CPRController@@
}

@main @MainActor struct Probe {
    static func main() {
        let cross = SIMD3<Double>(31, -12, 140), c = 0.8660254037844386
        let directions = [SIMD3<Double>(0, 0, 1), SIMD3(0, 1, 0), SIMD3(c, -0.25, 0.4330127018922193)]
        for superSampling in [Float(1), 1.4] {
            for make in [{ MPRWindow(superSampling) as Window }, { CPRWindow(superSampling) as Window }] {
                for selected in [nil, 0, 1, 2] as [Int?] {
                    let window = make(), name = "\(type(of: window)), \(selected.map { "plane \($0 + 1) selected" } ?? "no plane selected"), supersampling \(superSampling)"
                    window._clippingRangeThickness = 1
                    window.vr.clippingRangeThickness = 1
                    for (plane, direction) in zip(window.planes, directions) {
                        plane.vrView = window.vr
                        plane.camera!.position = Point3D(cross - window.vr.kept / 2 * direction)
                        plane.camera!.focalPoint = Point3D(cross + direction)
                        plane.draw()
                    }
                    window.focus = selected.map { window.planes[$0] }
                    for thickness in [Float(20), 1] {
                        window.setClippingRangeThicknessValue(thickness)
                        let away = window.planes.map { simd_distance($0.middle, cross) }
                        if away.contains(where: { $0 > 0.01 }) { print("FAIL: \(name): at \(thickness) mm the middles of the slabs are \(away) from the cross") }
                    }
                }
            }
        }
        print("done")
    }
}
'''

SETTER = 'private func setClippingRangeThicknessValue(_ f: Float)'
text, failures = STANDINS, []
for name in ('MPRController', 'CPRController'):
    setter = block(read(f'Horos/Sources/{name}.swift'), SETTER)
    if 'selectedView()' in setter:
        failures.append(f'FAIL: {name}: a new thickness corrects the place of the plane selectedView() answers')
    text = text.replace(f'@@{name}@@', setter)

with tempfile.TemporaryDirectory(prefix='isix-slab-middle-') as folder:
    folder = Path(folder)
    (folder / 'Probe.swift').write_text(text, encoding='utf-8')
    slab = (ROOT / 'Horos/Sources/ReconstructionSlab.swift').read_text(encoding='utf-8')
    (folder / 'Slab.swift').write_text('\n'.join(line for line in slab.split('\n') if not line.startswith('import IsiX')), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-parse-as-library', '-o', folder / 'probe', folder / 'Probe.swift',
                            folder / 'Slab.swift', ROOT / 'Modules/IsiXImaging/Sources/ViewerReconstruction/MPRPlaneRules.swift'], capture_output=True, text=True)
    if built.returncode:
        print(built.stderr[-4000:])
        print('FAIL: the setters of the thickness do not compile with the stand-ins')
        sys.exit(1)
    ran = subprocess.run([folder / 'probe'], capture_output=True, text=True, timeout=60)

failures += [line for line in ran.stdout.splitlines() if line.startswith('FAIL')]
if 'done' not in ran.stdout:
    failures.append(f'FAIL: the probe ended with {ran.returncode}: {(ran.stdout + ran.stderr).strip()[-400:]}')
if failures:
    print('\n'.join(failures))
    sys.exit(1)
print('PASS: a new thickness keeps the middle of the three slabs of the 3D MPR and of the curved MPR, with any plane or none selected')
