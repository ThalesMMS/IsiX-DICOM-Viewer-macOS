#!/usr/bin/env python3
"""A 2D viewer sends the images of its series, also after a change of plane.

The slices of a coronal or sagittal of an axial series all have, in the
viewer's list of images, the first image of the series. Export to DICOM
Network Node read that list: All sent that image alone, as if it were the
series, and Current sent it in place of the image on screen.

The viewer keeps the images the slices were made of (PlaneChangeOriginals).
All sends each of them once, in every time point; Current says that the image
on screen is not one of the series and sends the series, or nothing. Without a
change of plane both send what the list has. The command of
ViewerImageExporter.swift and the images kept are compiled over doubles of the
viewer, the browser and the alert, with the IsiXDatabase module, which chooses
the images; that the change of plane keeps them is in
test-failed-reslice-resample-keeps-viewer.py.

    python3 tests/test-viewer-send-after-plane-change.py [<git revision>]

A revision reads the application's files from it instead of the tree: the negative control.
"""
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


def read(path):
    if revision:
        return subprocess.run(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')
    return (ROOT / path).read_text(encoding='utf-8')


PROBE = r'''
import Foundation
import IsiXDatabase

enum HorosAlertPanel {
    static let defaultResponse = 1, alternateResponse = 0, otherResponse = -1
    static var answers: [Int] = [], messages: [String] = []
    static func runInformational(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        messages.append(message)
        return answers.removeFirst()
    }
}
final class Browser {
    var sent: [String]?
    func selectServer(_ files: [Any]!) { sent = files.map { "\($0)" } }
}
final class Graph { let currentBrowser: Browser? = Browser() }
final class ImageView { var curImage: Int16 = 0 }
KEPT
final class GeometryState { let planeChangeOriginals = PlaneChangeOriginals() }
final class ViewerController {
    var pixels: [NSMutableArray], files: [NSMutableArray]
    var horos_curMovieIndex: Int16 = 0
    let horos_imageView: ImageView? = ImageView(), geometryState = GeometryState()
    init(_ files: [[String]]) {
        self.files = files.map { NSMutableArray(array: $0) }
        pixels = files.map { NSMutableArray(array: $0.indices.map { NSNumber(value: $0) }) }
    }
    var horos_maxMovieIndex: Int16 { Int16(files.count) }
    var horos_movieCount: Int { files.count }
    func horos_pixList(at index: Int) -> NSMutableArray? { pixels[index] }
    func horos_fileList(at index: Int) -> NSMutableArray? { files[index] }
    func saveROI(_ index: Int) {}
    /// What a change of plane leaves: `count` slices with the first image of their time point.
    func changePlane(slices count: Int) {
        let originals = geometryState.planeChangeOriginals.images(of: pixels[0]) ?? files.map { $0 as! [NSObject] }
        pixels = files.map { _ in NSMutableArray(array: (0..<count).map { NSNumber(value: $0) }) }
        files = files.map { list in NSMutableArray(array: (0..<count).map { _ in list[0] }) }
        geometryState.planeChangeOriginals.keep(originals, of: pixels[0])
    }
}
struct Exporter {
    let viewer: ViewerController, processGraph = Graph()
COMMAND
}

var failures = 0
let (current, all, cancel) = (HorosAlertPanel.defaultResponse, HorosAlertPanel.alternateResponse, HorosAlertPanel.otherResponse)
func check(_ viewer: ViewerController, answers: [Int], sends expected: [String]?, _ what: String) {
    let exporter = Exporter(viewer: viewer)
    HorosAlertPanel.answers = answers + [cancel, cancel]
    HorosAlertPanel.messages = []
    exporter.sendToDICOMNode()
    let sent = exporter.processGraph.currentBrowser?.sent
    if sent != expected || HorosAlertPanel.messages.count != answers.count {
        print("FAIL: \(what): sent \(sent.map { "\($0.count) images, \($0.prefix(3))" } ?? "nothing") after \(HorosAlertPanel.messages.count) questions")
        failures += 1
    }
}

let axial = (1...20).map { "axial \($0)" }, phases = (1...3).map { phase in (1...4).map { "phase \(phase) \($0)" } }
let viewer = ViewerController([axial])
viewer.horos_imageView?.curImage = 6
check(viewer, answers: [all], sends: axial, "All of a series")
check(viewer, answers: [current], sends: ["axial 7"], "Current of a series")
check(viewer, answers: [cancel], sends: nil, "Cancel")
check(ViewerController([["single"]]), answers: [], sends: ["single"], "a series of one image")
// Coronal, sagittal, and back to axial.
for count in [512, 512, 20] {
    viewer.changePlane(slices: count)
    check(viewer, answers: [all], sends: axial, "All of another plane")
    check(viewer, answers: [current, HorosAlertPanel.defaultResponse], sends: axial, "Current of another plane, the series accepted")
    check(viewer, answers: [current, HorosAlertPanel.alternateResponse], sends: nil, "Current of another plane, cancelled")
}
let beating = ViewerController(phases)
beating.horos_curMovieIndex = 2
check(beating, answers: [all], sends: phases.flatMap { $0 }, "All of a 4D series")
check(beating, answers: [current], sends: ["phase 3 1"], "Current of a 4D series")
beating.changePlane(slices: 64)
check(beating, answers: [all], sends: phases.flatMap { $0 }, "All of another plane of a 4D series")
// Another series in the viewer.
viewer.pixels = [NSMutableArray(array: [1, 2])]
viewer.files = [NSMutableArray(array: ["other 1", "other 2"])]
viewer.horos_imageView?.curImage = 1
check(viewer, answers: [current], sends: ["other 2"], "Current of the next series")
exit(failures == 0 ? 0 : 1)
'''

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)
exporter = read('Horos/Sources/ViewerImageExporter.swift')
command = exporter[exporter.index('    func sendToDICOMNode() {'):exporter.index('    // MARK: - The images: JPEG')]
kept = re.search(r'^final class PlaneChangeOriginals \{.*?^\}\n', read('Horos/Sources/ViewerController+GeometryState.swift'), re.S | re.M)
# A revision that keeps no images: the case has them, the command does not ask.
nothing_kept = '''final class PlaneChangeOriginals {
    func keep(_ images: [[NSObject]], of slices: AnyObject?) {}
    func images(of slices: AnyObject?) -> [[NSObject]]? { nil }
}
'''
with tempfile.TemporaryDirectory(prefix='horos-send-plane-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(PROBE.replace('KEPT\n', kept.group(0) if kept else nothing_kept).replace('COMMAND\n', command), encoding='utf-8')
    target = ['-target', 'arm64-apple-macos15.0']
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', *target,
                            *isix_modules.module_flags('IsiXDatabase', folder / 'modules', target),
                            str(folder / 'main.swift'), '-o', str(folder / 'test')], capture_output=True, text=True)
    if build.returncode:
        print('FAIL: the send does not compile over the doubles:\n' + (build.stdout + build.stderr)[-5000:])
        sys.exit(1)
    run = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=120)
    if run.returncode:
        print(run.stdout.strip() or 'FAIL: ' + run.stderr.strip()[-2000:])
        sys.exit(1)
print('PASS: All sends every image of the series and Current never another one in its place, in any plane')
