#!/usr/bin/env python3
"""Surface Rendering's projection follows its button in every order.

The Perspective item offers perspective, parallel and endoscopy. Choosing
Parallel put the camera in parallel projection and nothing took it out again:
Perspective and Endoscopy then changed an angle that a parallel projection
does not use, and the image stayed as it was until the window was closed.

The methods of SRView+Camera.swift that choose the projection, reset the view
and give the standard views are compiled as they are over a simulated scene,
whose camera reset puts the angle back to 30 degrees as VTK's does:

1. the six changes from one projection to another, each checked for the
   projection, its angle, a fresh clipping range and a new drawing;
2. Reset and the four standard views, in each projection, which keep it.

`<git revision>` as an optional argument reads that revision, the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
path = 'Horos/Sources/SRView+Camera.swift'
if len(sys.argv) > 1:
    source = subprocess.check_output(['git', '-C', str(root), 'show', f'{sys.argv[1]}:{path}']).decode('utf-8')
else:
    source = (root / path).read_text(encoding='utf-8')


def method(signature, required=True):
    start = source.find(signature)
    if start < 0:
        if required:
            print(f'FAIL: {path} lost {signature}; the test needs a new look')
            sys.exit(1)
        return ''
    return source[start:source.index('\n    }\n', start) + len('\n    }\n')]


methods = [method('    private func standardView('), method('    func switchProjection(_ sender: Any?)'),
           method('    private func applyProjection()', required=False)]
methods += [method(f'    func {name}(_ sender: Any?)') for name in ('axView', 'saView', 'saViewOpposite', 'coView', 'resetImage')]
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)

PROGRAM = r'''
import AppKit

struct IsiXVTKPoint { var x = 0.0, y = 0.0, z = 0.0 }

/// The camera, as far as the projection and the standard views reach it.
final class Camera {
    var position = IsiXVTKPoint(x: 0, y: 0, z: 1), focalPoint = IsiXVTKPoint(), viewUp = IsiXVTKPoint(x: 0, y: 1, z: 0)
    var viewPlaneNormal = IsiXVTKPoint(x: 0, y: 0, z: 1)
    var viewAngle = 30.0, parallelProjection = false, distance = 1.0
    func computeViewPlaneNormal() {}
    func orthogonalizeViewUp() {}
    func dolly(_ factor: Double) {}
    func setRoll(_ degrees: Double) {}
}

final class Scene {
    let camera = Camera()
    var clippingRanges = 0
    func resetCamera() { camera.viewAngle = 30; resetCameraClippingRange() }
    func resetCameraClippingRange() { clippingRanges += 1 }
}

final class SRView {
    let scene = Scene()
    var projectionMode = 0
    var needsDisplay = false

''' + '\n'.join(methods) + r'''
}

@MainActor func run() -> Int {
    var failures = 0
    /// The Perspective item's matrix with the cell of `mode` selected.
    func button(_ mode: Int) -> NSMatrix {
        let matrix = NSMatrix(frame: .zero, mode: .radioModeMatrix, cellClass: NSButtonCell.self, numberOfRows: 1, numberOfColumns: 3)
        for column in 0..<3 { matrix.cell(atRow: 0, column: column)?.tag = column }
        matrix.selectCell(withTag: mode)
        return matrix
    }
    let names = ["Perspective", "Parallel", "Endoscopy"], angles = [30.0, 30.0, 60.0]
    func check(_ view: SRView, _ mode: Int, _ what: String) {
        let camera = view.scene.camera
        if view.projectionMode != mode || camera.parallelProjection != (mode == 1) || camera.viewAngle != angles[mode] || !view.needsDisplay {
            print("FAIL: \(what): the button says \(names[mode]), the camera is \(camera.parallelProjection ? "parallel" : "perspective") at \(camera.viewAngle)°")
            failures += 1
        }
    }
    for from in 0..<3 {
        for to in 0..<3 where to != from {
            let view = SRView()
            view.switchProjection(button(from))
            check(view, from, "\(names[from]) chosen first")
            view.needsDisplay = false
            let ranges = view.scene.clippingRanges
            view.switchProjection(button(to))
            check(view, to, "\(names[from]) to \(names[to])")
            if view.scene.clippingRanges == ranges { print("FAIL: \(names[from]) to \(names[to]) keeps the former clipping range"); failures += 1 }
        }
    }
    for mode in 0..<3 {
        for (name, action) in [("Reset", SRView.resetImage), ("axial", SRView.axView), ("sagittal", SRView.saView),
                               ("opposite sagittal", SRView.saViewOpposite), ("coronal", SRView.coView)] {
            let view = SRView()
            view.switchProjection(button(mode))
            view.needsDisplay = false
            action(view)(nil)
            check(view, mode, "\(name) in \(names[mode])")
        }
    }
    return failures
}

if MainActor.assumeIsolated({ run() }) != 0 { exit(1) }
print("PASS: the projection of Surface Rendering is its button's after every change, Reset and standard view")
'''

with tempfile.TemporaryDirectory(prefix='horos-sr-projection-') as folder:
    main = Path(folder) / 'main.swift'
    main.write_text(PROGRAM)
    binary = Path(folder) / 'check'
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(main), '-o', str(binary)], capture_output=True, text=True, timeout=300)
    if built.returncode:
        print('FAIL: the probe does not build:\n' + built.stderr[-3000:])
        sys.exit(1)
    ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
    print(ran.stdout.strip())
    sys.exit(1 if ran.returncode else 0)
