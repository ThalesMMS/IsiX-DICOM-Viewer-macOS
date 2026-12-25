#!/usr/bin/env python3
"""The orthogonal MPR closes with its 2D viewer, a sheet open over it or not.

It asked its window to close with -performClose:, which AppKit refuses, with a
beep, to a window that has a sheet: with the DICOM export sheet open the MPR
stayed on a volume the 2D viewer had just freed.

What it does on the announcement of the 2D viewer is compiled as
OrthogonalMPRViewer has it, with the helper that ends a sheet, into a stand-in
on a window and a sheet of AppKit. The announcement of its viewer closes the
sheet, which ends as cancelled, and the window, whose delegate is told once;
nothing is exported; its images are told which volume goes. Without a sheet it
closes as before, and the announcement of another viewer closes nothing.

    python3 tests/test-orthogonal-mpr-closes-with-sheet.py [<git revision>]

A revision reads the sources from it instead of the tree: the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the compiler
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def member(path, signature):
    text = (subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], text=True) if revision
            else (ROOT / path).read_text(encoding='utf-8'))
    at = text.index(signature)
    depth = 0
    for index in range(text.index('{', at), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[at:index + 1]
    raise ValueError(signature)


PROBE = r'''
import AppKit

extension NSWindow {
    @@HELPER@@
}
enum PreviousSeriesHold { static func window(_ window: AnyObject, keepsSeriesReleasedBy note: Notification?) -> Bool { false } }
final class DCMPix { var told: NSData?; func noteReleased(volume: NSData) { told = volume } }
final class ViewerController: NSObject {
    let volumes = [NSData(bytes: [1], length: 1), NSData(bytes: [2], length: 1)]
    func horos_volumeData(at index: Int) -> NSObject? { volumes[index] }
}
final class Controller { let images: NSMutableArray = [DCMPix(), DCMPix()]; func originalDCMPixList() -> NSMutableArray! { images } }

final class Viewer: NSWindowController, NSWindowDelegate {
    let viewerIvar: ViewerController?, controller: Controller? = Controller()
    var _curMovieIndex: Int16 = 1, closed = 0
    init(_ viewer: ViewerController) {
        viewerIvar = viewer
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.orderFront(nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    func windowWillClose(_ notification: Notification) { closed += 1; window?.delegate = nil }
    @@CLOSE@@
}

var failures = 0
func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL:", message); failures += 1 } }
func turn() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3)) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
for withSheet in [false, true] {
    let name = withSheet ? "with the export sheet" : "without a sheet", source = ViewerController(), viewer = Viewer(source)
    let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
    sheet.isReleasedWhenClosed = false
    var ended: [NSApplication.ModalResponse] = []
    if withSheet { viewer.window?.beginSheet(sheet) { ended.append($0) } }
    turn()
    check((viewer.window?.attachedSheet != nil) == withSheet, "\(name): the window did not take the sheet")

    viewer.CloseViewerNotification(Notification(name: .init("OsirixCloseViewer"), object: ViewerController()))
    turn()
    check(viewer.closed == 0 && viewer.window?.isVisible == true && ended.isEmpty, "\(name): the viewer of another series closed it")

    viewer.CloseViewerNotification(Notification(name: .init("OsirixCloseViewer"), object: source))
    turn()
    check(viewer.closed == 1, "\(name): the window was told \(viewer.closed) times that it closes")
    check(viewer.window?.isVisible == false, "\(name): the window is still on the screen")
    check(!sheet.isVisible && viewer.window?.attachedSheet == nil, "\(name): the sheet is still there")
    check(ended == (withSheet ? [.cancel] : []), "\(name): the sheet ended with \(ended.map(\.rawValue))")
    check(viewer.controller!.images.allSatisfy { ($0 as! DCMPix).told === source.volumes[1] }, "\(name): the images are not told that the volume of their time goes")
}
print("done")
exit(failures == 0 ? 0 : 1)
'''

close = member('Horos/Sources/OrthogonalMPRViewer.swift', 'func CloseViewerNotification(_ note: Notification!)')
if 'exportDICOMFile' in close or 'endExport' in close:
    sys.exit('FAIL: closing with the 2D viewer goes through the export')
probe = (PROBE.replace('@@CLOSE@@', close)
         .replace('@@HELPER@@', member('Nitrogen/Sources/NSWindow+N2.swift', 'func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse)')))
with tempfile.TemporaryDirectory(prefix='orthogonal-mpr-sheet-') as folder:
    source, binary = Path(folder) / 'main.swift', Path(folder) / 'probe'
    source.write_text(probe, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(source), '-o', str(binary)], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not compile:\n' + built.stderr[-3000:])
    ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
if ran.returncode or not ran.stdout.endswith('done\n'):
    print(ran.stdout + ran.stderr[-1000:])
    sys.exit(1)
print('PASS: the orthogonal MPR closes with its 2D viewer, and the sheet open over it with it')
