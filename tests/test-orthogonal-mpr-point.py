#!/usr/bin/env python3
"""Drive the orthogonal viewer's point observer with synthetic voxel indices.

The views record the centres the observer requests. The actual controller's
row mapping runs for both stack orders. An optional revision selects the
observer for a negative control.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import subprocess
import sys
import tempfile

import isix_modules

root = Path(__file__).resolve().parents[1]
path = 'Horos/Sources/OrthogonalMPRViewer.swift'
viewer = (subprocess.check_output(['git', '-C', str(root), 'show', f'{sys.argv[1]}:{path}'], text=True)
          if len(sys.argv) > 1 else (root / path).read_text())


def function(signature, indent=''):
    start = viewer.index(signature)
    end = viewer.index('\n' + indent + '}', start)
    return viewer[start:end + len(indent) + 2]


probe = r'''
import Foundation

@@INT_VALUE@@

extension Notification.Name {
    static let OsirixDisplay3dPoint = Notification.Name("Display3DPoint")
}

final class View {
    var calls = [SIMD2<Float>]()
    var column: Float = 0
    var peer: View?
    func setCrossPosition(_ x: Float, _ y: Float) {
        calls.append(SIMD2(x, y))
        column = x
        peer?.column = x
    }
    func crossPositionX() -> Float { column }
}

final class Controller {
    let original = View(), resliced = View()
    init() { original.peer = resliced }
    var direction: Float = 1
    func sign() -> Float { direction }
    let slices = NSMutableArray(array: Array(0..<16))
    func originalDCMPixList() -> NSMutableArray! { slices }
    func originalView() -> View! { original }
    func xReslicedView() -> View! { resliced }
}

final class Host {
    let images = NSMutableArray(array: Array(0..<16))
    func pixList() -> NSMutableArray! { images }
}

final class Viewer: NSObject {
    let viewerIvar: Host? = Host()
    let controller: Controller! = Controller()
    func observe() {
        @@REGISTER@@
    }
@@OBSERVER@@
}

let viewer = Viewer()
viewer.observe()
let images = viewer.viewerIvar!.images
let other = images.mutableCopy() as! NSMutableArray
let controller = viewer.controller!
var calls = 0, errors = 0
for sign: Float in [1, -1] {
    controller.direction = sign
    for (x, y, slice) in [(12, 19, 2), (0, 0, 0), (63, 63, 15)] {
        let info = ["x": x, "y": y, "z": slice]
        NotificationCenter.default.post(name: .OsirixDisplay3dPoint, object: other, userInfo: info)
        precondition(controller.original.calls.count == calls && controller.resliced.calls.count == calls,
                     "a different list changed the crossing")
        NotificationCenter.default.post(name: .OsirixDisplay3dPoint, object: images, userInfo: info)
        calls += 1
        precondition(controller.original.calls.count == calls && controller.resliced.calls.count == calls)
        let row = sign > 0 ? 15 - slice : slice
        let column = Float(x) + 0.5
        if controller.original.calls.last != SIMD2(column, Float(y) + 0.5)
            || controller.resliced.calls.last != SIMD2(column, Float(row) + 0.5) {
            print("FAIL: voxel \(info), sign \(sign) requested \(controller.original.calls.last!) and \(controller.resliced.calls.last!)")
            errors += 1
        }
    }
}
if errors != 0 { exit(1) }
print("PASS: Display3DPoint uses pixel centres for both orders and endpoints, ignoring a distinct but equal list")
'''
probe = probe.replace('@@INT_VALUE@@', function('private func intValueOf('))
probe = probe.replace('@@REGISTER@@', next(line.strip() for line in viewer.splitlines()
                                           if 'addObserver(self, selector: #selector(Display3DPoint(' in line))
probe = probe.replace('@@OBSERVER@@', function('    @objc(Display3DPoint:)', '    '))
# The observer only needs this Foundation rule from the imaging module.
rule = next(p for p in isix_modules.module_sources('IsiXImaging') if p.name == 'OrthogonalThickSlab.swift')
with tempfile.TemporaryDirectory(prefix='orthogonal-point-') as folder:
    main = Path(folder) / 'main.swift'
    main.write_text(probe)
    binary = Path(folder) / 'observer'
    subprocess.run(['xcrun', 'swiftc', str(rule), str(main), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
