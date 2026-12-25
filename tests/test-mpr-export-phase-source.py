#!/usr/bin/env python3
"""A capture of the 3D MPR or of the curved MPR is written over a file of the phase shown.

The export keeps the acquisition and trigger times of the file it writes over.
A plane keeps the image its window was opened with, of the first phase, and
every phase of a 4D series was exported with the times of that one.

The choice of the image (ViewSecondaryCapture.sourceImage(of:)) is compiled as
it stands over stand-ins of the windows, with one phase and with three:

- each phase gives its last slice, the one the planes are opened with, so that
  the first phase, and a series without phases, export as before;
- a window without images, or whose slice is in no database, and every other
  window, leave the image to the view.

    python3 tests/test-mpr-export-phase-source.py
"""
import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
from pathlib import Path
import subprocess
import sys
import tempfile

source = (Path(__file__).resolve().parents[1] / 'Horos/Sources/ViewSecondaryCapture.swift').read_text(encoding='utf-8')
signature = '    static func sourceImage(of view: DCMView)'
if signature not in source or 'exportDCM?.setSource(of: Self.sourceImage(of: view))' not in source:
    sys.exit('FAIL: the capture of a view does not choose the image it is written over')
start = source.index(signature)
METHOD = source[start:source.index('\n    }\n', start) + 7]

PROGRAM = r'''
import Foundation

final class DicomImage { let name: String; init(_ name: String) { self.name = name } }
final class DCMPix: NSObject {
    let image: DicomImage?
    init(_ name: String?) { image = name.map { DicomImage($0) } }
    func imageObj() -> DicomImage? { image }
}
class Window3DController: NSObject {
    var phases: [NSMutableArray] = [], phase = 0
    func pixList() -> NSMutableArray! { phases.isEmpty ? nil : phases[phase] }
}
final class MPRController: Window3DController {}
final class CPRController: Window3DController {}
final class OtherController: Window3DController {}
final class ViewerController: NSObject {}
final class DCMView {
    let controller: NSObject?
    init(_ controller: NSObject?) { self.controller = controller }
    func windowController() -> Any! { controller }
    func imageObj() -> DicomImage! { DicomImage("of the view") }
}
enum ViewSecondaryCapture {
METHOD
}

var failed = false
func check(_ controller: NSObject?, _ expected: String, _ what: String) {
    let name = ViewSecondaryCapture.sourceImage(of: DCMView(controller))?.name
    if name != expected { failed = true; print("FAIL: \(what): written over \(name ?? "nothing"), not \(expected)") }
}
for controller in [MPRController(), CPRController()] as [Window3DController] {
    let window = String(describing: type(of: controller))
    check(controller, "of the view", "\(window) without images")
    for count in [1, 3] {
        controller.phases = (0..<count).map { phase in NSMutableArray(array: (0..<4).map { DCMPix("phase \(phase), slice \($0)") }) }
        for phase in 0..<count {
            controller.phase = phase
            check(controller, "phase \(phase), slice 3", "\(window), phase \(phase) of \(count)")
        }
        controller.phase = 0
    }
    controller.phases = [[DCMPix(nil)]]
    check(controller, "of the view", "\(window) of images of no database")
}
let other = OtherController()
other.phases = [[DCMPix("phase 0, slice 0")]]
check(other, "of the view", "another 3D window")
check(ViewerController(), "of the view", "the 2D viewer")
check(nil, "of the view", "a view of no window")
if failed { exit(1) }
print("PASS: a capture of the 3D MPR and of the curved MPR is written over the file of the phase shown")
'''

with tempfile.TemporaryDirectory(prefix='isix-mpr-phase-source-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(PROGRAM.replace('METHOD', METHOD), encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'), '-o', str(folder / 'test')],
                   check=True)
    raise SystemExit(subprocess.run([str(folder / 'test')], timeout=60).returncode)
