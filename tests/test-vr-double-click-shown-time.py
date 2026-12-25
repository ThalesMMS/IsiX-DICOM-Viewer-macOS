#!/usr/bin/env python3
"""A double click in volume rendering reaches the 2D viewer at any time of a 4D series.

The 2D viewer, and the reslices of its series, answer OsirixDisplay3dPoint for
the list of images they show, which is that of the 2D viewer's time. The
window's choice of that list and what its view sends are compiled as the
sources have them, over stand-ins: with the window and the viewer at every pair
of times the viewer goes to the slice and stays on its time; a viewer that shows
another series does not answer for a voxel of the window's volume, and does for
a point placed on its own images; a window without a viewer names its own time.

    python3 tests/test-vr-double-click-shown-time.py
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the compiler

ROOT = Path(__file__).resolve().parents[1]


def method(name, declaration):
    text = (ROOT / 'Horos/Sources' / name).read_text(encoding='utf-8')
    found = re.search(r'\n    [^\n]*?(' + re.escape(declaration) + r'.*?\n    \})\n', text, re.S)
    if not found:
        sys.exit(f'FAIL: no {declaration} in {name}; this test needs a new look')
    return found.group(1)


mouse = (ROOT / 'Horos/Sources/VRView+Mouse.swift').read_text(encoding='utf-8')
if mouse.count('.OsirixDisplay3dPoint') != 1 or mouse.count('of: horos_controller?.imagesShownIn2D())') != 2 \
        or mouse.count('of: controller?.viewer2D()?.pixList())') != 1:
    sys.exit('FAIL: a double click does not send the 2D viewer to its point through showIn2D')

PROGRAM = r'''
import Foundation

extension Notification.Name { static let OsirixDisplay3dPoint = Notification.Name("Display3DPoint") }
/// A 2D viewer, which answers for the list it shows, by identity.
final class ViewerController {
    let times: [NSMutableArray], time: Int
    var slice: Int32?
    init(_ times: [NSMutableArray], time: Int) { (self.times, self.time) = (times, time) }
    func pixList() -> NSMutableArray! { times[time] }
    func hear(_ note: Notification) { if note.object as AnyObject? === times[time] { slice = (note.userInfo?["z"] as? NSNumber)?.int32Value } }
}
final class VRController {
    let pixLists: [NSMutableArray?], viewer2DStorage: ViewerController?
    var maxMovieIndex: Int16, curMovieIndexStorage: Int16
    init(_ times: [NSMutableArray], time: Int, viewer: ViewerController?) {
        (pixLists, viewer2DStorage) = (times + [nil, nil], viewer)
        (maxMovieIndex, curMovieIndexStorage) = (Int16(times.count), Int16(time))
    }
    func curPixList() -> NSMutableArray! { pixLists[Int(curMovieIndexStorage)] }
    CHOICE
}
final class View {
    let horos_pixList: NSMutableArray?, horos_controller: VRController?
    init(_ controller: VRController) { (horos_controller, horos_pixList) = (controller, controller.pixLists[0]) }
    SEND
    func doubleClick(slice: Int32) { showIn2D(3, 4, slice, of: horos_controller?.imagesShownIn2D()) }
    func doubleClickOnPoint(slice: Int32) { showIn2D(3, 4, slice, of: horos_controller?.viewer2DStorage?.pixList()) }
}
func series(_ times: Int) -> [NSMutableArray] { (0..<times).map { _ in NSMutableArray() } }
var heard: [ObjectIdentifier] = [], listening: ViewerController?, failed = false
let observer = NotificationCenter.default.addObserver(forName: .OsirixDisplay3dPoint, object: nil, queue: nil) { note in
    heard.append(ObjectIdentifier(note.object as AnyObject))
    listening?.hear(note)
}
func check(_ value: Bool, _ message: String) { if !value { failed = true; print("FAIL: " + message) } }

for count in [1, 3] {
    let times = series(count)
    for shown in 0..<count {
        for rendered in 0..<count {
            let viewer = ViewerController(times, time: shown)
            listening = viewer
            View(VRController(times, time: rendered, viewer: viewer)).doubleClick(slice: 7)
            check(viewer.slice == 7, "the window at time \(rendered) of \(count) and the 2D viewer at \(shown): the viewer does not go to the slice")
        }
    }
    let other = ViewerController(series(count), time: count - 1), view = View(VRController(times, time: count - 1, viewer: other))
    listening = other
    view.doubleClick(slice: 7)
    check(other.slice == nil, "a viewer that shows other images goes to a voxel of the window's")
    view.doubleClickOnPoint(slice: 9)
    check(other.slice == 9, "a point placed on the viewer's own images does not show it")
    listening = nil
    View(VRController(times, time: count - 1, viewer: nil)).doubleClick(slice: 7)
    check(heard.last == ObjectIdentifier(times[count - 1]), "a window without a 2D viewer does not name its own time")
}
NotificationCenter.default.removeObserver(observer)
exit(failed ? 1 : 0)
'''
with tempfile.TemporaryDirectory(prefix='horos-vr-double-click-') as folder:
    main = Path(folder) / 'main.swift'
    main.write_text(PROGRAM.replace('CHOICE', method('VRController+Movie.swift', 'func imagesShownIn2D()'), 1)
                    .replace('SEND', method('VRView+Mouse.swift', 'func showIn2D('), 1))
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(main), '-o', str(main.with_suffix(''))], check=True)
    if subprocess.run([str(main.with_suffix(''))], timeout=60).returncode:
        sys.exit(1)
print('PASS: a double click in volume rendering reaches the 2D viewer at any pair of times')
