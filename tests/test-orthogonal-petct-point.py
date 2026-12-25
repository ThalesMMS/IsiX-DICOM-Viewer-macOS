#!/usr/bin/env python3
"""Exercise the PET/CT observer with different crops and opposite stack orders.

The production notification handler and row rule drive recording views.
An optional revision selects the handler for a negative control.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import subprocess
import sys
import tempfile

import isix_modules

root = Path(__file__).resolve().parents[1]
path = 'Horos/Sources/OrthogonalMPRPETCTViewer.swift'
viewer = (subprocess.check_output(['git', '-C', str(root), 'show', f'{sys.argv[1]}:{path}'], text=True)
          if len(sys.argv) > 1 else (root / path).read_text())


def function(signature, indent=''):
    start = viewer.index(signature)
    end = viewer.index('\n' + indent + '}', start)
    return viewer[start:end + len(indent) + 2]


probe = r'''
import Foundation

@@HELPERS@@

final class Host {
    let images = NSMutableArray(array: Array(0..<16))
    func pixList() -> NSMutableArray! { images }
}

final class View {
    var positions = [SIMD2<Float>]()
    var peer: View?
    var column: Float = 0
    func setCrossPosition(_ x: Float, _ y: Float) {
        positions.append(SIMD2(x, y))
        column = x
        peer?.column = x
    }
    func crossPositionX() -> Float { column }
}

final class OrthogonalMPRPETCTController {
    let original = View(), resliced = View()
    let slices: NSMutableArray
    var direction: Float = 1
    init(_ crop: ClosedRange<Int>) {
        slices = NSMutableArray(array: Array(crop))
        original.peer = resliced
    }
    func originalDCMPixList() -> NSMutableArray! { slices }
    func originalView() -> View! { original }
    func xReslicedView() -> View! { resliced }
    func sign() -> Float { direction }
    var untouched: Bool { original.positions.isEmpty && resliced.positions.isEmpty }
    func reset() {
        original.positions.removeAll()
        resliced.positions.removeAll()
    }
}

final class Viewer: NSObject {
    let viewerIvar: Host? = Host(), blendingViewerController: Host? = Host()
    let CTController: OrthogonalMPRPETCTController! = OrthogonalMPRPETCTController(3...12)
    let PETController: OrthogonalMPRPETCTController! = OrthogonalMPRPETCTController(2...7)
    let fistCTSlice = 3, fistPETSlice = 2
    func register(_ center: NotificationCenter) {
        center.addObserver(self, selector: #selector(Display3DPoint(_:)), name: .init("Display3DPoint"), object: nil)
    }
@@OBSERVER@@
}

let viewer = Viewer()
let center = NotificationCenter()
viewer.register(center)
let ct = viewer.CTController!, pet = viewer.PETController!
var checks = 0, failures = 0
for sign: Float in [1, -1] {
    ct.direction = sign
    pet.direction = -sign
    for (modality, host, target, other, crop) in [
        ("CT", viewer.viewerIvar!, ct, pet, 3...12),
        ("PET", viewer.blendingViewerController!, pet, ct, 2...7)
    ] {
        let duplicate = host.images.mutableCopy() as! NSMutableArray
        for list in [host.images, duplicate] {
            for z in 0..<16 {
                ct.reset()
                pet.reset()
                center.post(name: .init("Display3DPoint"), object: list, userInfo: ["x": 12, "y": 19, "z": z])
                let valid = list === host.images && crop.contains(z)
                let row = target.direction > 0 ? crop.upperBound - z : z - crop.lowerBound
                let correct = valid
                    ? target.original.positions == [SIMD2(12.5, 19.5)]
                        && target.resliced.positions == [SIMD2(12.5, Float(row) + 0.5)]
                    : target.untouched
                checks += 1
                if !correct || !other.untouched {
                    if failures < 5 {
                        print("FAIL: \(modality) sign \(target.direction), slice \(z), valid \(valid), row \(row):",
                              target.original.positions, target.resliced.positions)
                    }
                    failures += 1
                }
            }
        }
    }
}
print("\(checks) PET/CT notifications, both orders, complete source indices and unrelated copies, \(failures) failures")
if checks != 128 || failures != 0 { exit(1) }
'''
assert 'selector: #selector(Display3DPoint(_:))' in viewer and 'name: NSNotification.Name.OsirixDisplay3dPoint' in viewer
probe = probe.replace('@@HELPERS@@', function('private func intValueOf(') + '\n' + function('private func floatValueOf('))
probe = probe.replace('@@OBSERVER@@', function('    @objc(Display3DPoint:)', '    '))
rule = next(p for p in isix_modules.module_sources('IsiXImaging') if p.name == 'OrthogonalThickSlab.swift')
with tempfile.TemporaryDirectory(prefix='petct-point-') as folder:
    main = Path(folder) / 'main.swift'
    main.write_text(probe)
    binary = Path(folder) / 'observer'
    subprocess.run(['xcrun', 'swiftc', str(rule), str(main), '-o', str(binary)], check=True)
    sys.exit(subprocess.run([str(binary)]).returncode)
