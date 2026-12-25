#!/usr/bin/env python3
"""A viewer whose window is closing is not reused.

The -windowWillClose: of an MPR, CPR, 3D or 2D orthogonal viewer autoreleases
the controller, which goes when the pool drains at the end of that pass of the
run loop. -[AppController FindViewer::] still returned it: a request for the
same viewer in that pass (-mprViewer: right after -performClose:, from the
keyboard, a plugin or AppleScript) showed its window again, the controller
was deallocated with the window on screen, and the views, whose
windowControllerIvar is unowned(unsafe), crashed in -roiColor:.

FindViewer now skips a controller that answers YES to -windowWillClose, and a
new viewer is opened. AppController forwards it to ViewerWindowArranger's
findViewer(nibName:pixList:). The method runs compiled with xcrun swiftc, taken
from ViewerWindowArranger.swift (AppController.swift at a revision before it)
into a stand-in, over real windows whose stand-in controllers have a nib name,
a pixList and the -windowWillClose flag.
The sources are also read for the other half of the fix: each viewer that
FindViewer or the VR lookup of ViewerController.m can return sets the flag in
its -windowWillClose:, and the VR lookup skips a closing viewer.
`<git revision>` as an optional argument reads the sources of that revision,
the negative control.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
failures = []


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('latin1' if not path.endswith('.swift') else 'utf-8')
    return ((root / path).read_bytes() if (root / path).exists() else b'').decode('latin1' if not path.endswith('.swift') else 'utf-8')


def method(source, signature, end='\n    }\n'):
    start = source.find(signature)
    if start < 0:
        return None
    return source[start:source.index(end, start) + len(end)]


# -- The lookup, compiled ------------------------------------------------------

arranger = read('Horos/Sources/ViewerWindowArranger.swift')
find_viewer = method(arranger, '    func findViewer(nibName: String?, pixList: AnyObject?)')
if find_viewer is not None:
    # The arranger's lookup, with the messages it sends any window controller.
    start = arranger.index('private enum ViewerMessages {')
    messages = arranger[start:arranger.index('\n}\n', start) + 3]
    helpers = (''.join(method(arranger, '    private static func %s(' % name) or '' for name in ('openControllers', 'windowWillClose'))
               + '\n}\n\n' + messages + '\nextension AppController {\n')
    find_viewer += '''
    @objc(FindViewer::) func FindViewer(_ nib: String!, _ pixList: NSArray!) -> Any! { findViewer(nibName: nib, pixList: pixList) }
'''
    # The calls of the class's own static helpers read as calls of the stand-in.
    find_viewer = re.sub(r'\bSelf\.(openControllers|windowWillClose)\b', r'AppController.\1', find_viewer)
else:
    application = read('Horos/Sources/AppController.swift')
    find_viewer = method(application, '    @objc(FindViewer::) public func FindViewer(')
    if find_viewer is None:
        print('FAIL: the viewer lookup is gone from ViewerWindowArranger.swift; this test needs a new look')
        sys.exit(1)
    helpers = ''.join(method(application, '    private func %s(' % name) or '' for name in ('viewerWindowWillClose', 'idSendBool', 'idSendObject'))

main = r'''import AppKit

final class AppController: NSObject {
%s
%s
}

/// A viewer as FindViewer sees it: a nib name, a pixList and, for the classes
/// of OSIWindowController, -windowWillClose.
class Viewer: NSWindowController {
    let nib: String
    @objc let pixList: NSArray
    init(_ nib: String, _ pixList: NSArray) {
        self.nib = nib
        self.pixList = pixList
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var windowNibName: NSNib.Name? { nib }
}

final class ClosingViewer: Viewer {
    var closing = false
    @objc func windowWillClose() -> Bool { closing }
    /// What the -windowWillClose: of a 3D viewer does before its autorelease.
    func willClose() { closing = true; window?.close() }
}

_ = NSApplication.shared
let app = AppController()
let mprPix = NSArray(array: [1, 2, 3]), otherPix = NSArray(array: [1, 2, 3])

func found(_ nib: String, _ pix: NSArray) -> AnyObject? { app.FindViewer(nib, pix) as AnyObject? }

let mpr = ClosingViewer("MPR", mprPix)
mpr.showWindow(nil)
precondition(found("MPR", mprPix) === mpr, "an open viewer is not found")
precondition(found("MPR", otherPix) == nil, "a viewer is found by an equal pixList that is not its own")
precondition(found("CPR", mprPix) == nil, "a viewer is found under another nib")

// Hidden, not closing: found, as before.
let hidden = ClosingViewer("SR", mprPix)
precondition(found("SR", mprPix) === hidden, "a viewer whose window is not shown is not found")

// A controller that does not answer -windowWillClose is found, as before.
let plain = Viewer("Endoscopy", mprPix)
precondition(found("Endoscopy", mprPix) === plain, "a controller without -windowWillClose is not found")

// The MPR closes; in the same pass of the run loop it is still there, with its window.
mpr.willClose()
precondition(NSApp.windows.contains { $0.windowController === mpr }, "the closed window left NSApp.windows; the test sees nothing")
var closingFound = found("MPR", mprPix)
if closingFound === mpr {
    print("FindViewer returned the MPR viewer whose window is closing")
    exit(1)
}
precondition(closingFound == nil, "FindViewer returned another controller for a closing MPR")

// The new viewer opened in its place is the one found.
let reopened = ClosingViewer("MPR", mprPix)
reopened.showWindow(nil)
precondition(found("MPR", mprPix) === reopened, "the new MPR viewer is not the one found")
print("PASS: FindViewer skips a viewer whose window is closing")
''' % (find_viewer, helpers)

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)
with tempfile.TemporaryDirectory(prefix='horos-find-viewer-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(main)
    build = subprocess.run(['xcrun', 'swiftc', str(p / 'main.swift'), '-o', str(p / 'test')],
                           capture_output=True, text=True)
    if build.returncode:
        print(build.stderr.strip()[-2000:])
        failures.append('-FindViewer:: did not compile in the stand-in')
    else:
        run = subprocess.run([str(p / 'test')], capture_output=True, text=True, timeout=60)
        print((run.stdout + run.stderr).strip()[-2000:])
        if run.returncode:
            failures.append('-FindViewer:: returns a viewer whose window is closing')

# -- The flag, set by each viewer the lookups return -----------------------------

swift_viewers = ('MPRController', 'CPRController', 'OrthogonalMPRViewer', 'OrthogonalMPRPETCTViewer', 'EndoscopyViewer')
for name in swift_viewers:
    body = method(read(f'Horos/Sources/{name}.swift'), '    public override dynamic func windowWillClose(_ notification: Notification) {')
    if body is None:
        failures.append(f'-[{name} windowWillClose:] is gone; this test needs a new look')
    elif 'self.horos_windowWillClose = true' not in body:
        failures.append(f'-[{name} windowWillClose:] does not set the windowWillClose flag')

# The surface rendering is Swift too, without `public dynamic`.
body = method(read('Horos/Sources/SRController.swift'), '    override func windowWillClose(_ notification: Notification) {')
if body is None:
    failures.append('-[SRController windowWillClose:] is gone; this test needs a new look')
elif 'horos_windowWillClose = true' not in body:
    failures.append('-[SRController windowWillClose:] does not set the windowWillClose flag')

body = method(read('Horos/Sources/VRController.swift'), '    public override func windowWillClose(_ notification: Notification) {')
if body is None:
    failures.append('-[VRController windowWillClose:] is gone; this test needs a new look')
elif not re.search(r'\n\s*horos_windowWillClose = true\n', body):
    failures.append('-[VRController windowWillClose:] does not set the windowWillClose flag')

# -- The VR lookup of the 2D viewer ------------------------------------------------
# Three doors (the VR window, its panel, the VR of a given mode) look for an
# open volume rendering: three Objective-C loops in ViewerController.m before
# the 3D block moved to Swift, one function they share in
# ViewerController+ThreeDViewers.swift then, and in ThreeDViewerLauncher.swift
# since, which finds them through the arrangement of the windows.

viewer = read('Horos/Sources/ViewerController.m')
lookups = [m.start() for m in re.finditer(r'FindRelatedViewers:pixList\[0\]\]', viewer)]
if lookups:
    if len(lookups) != 3:
        failures.append(f'{len(lookups)} VR lookups by FindRelatedViewers in ViewerController.m, not 3; this test needs a new look')
    for start in lookups:
        test = re.search(r'if\( \[v\.windowNibName isEqualToString: @"VR"\][^\n]*', viewer[start:start + 400])
        if test is None:
            failures.append('a VR lookup of ViewerController.m no longer tests the nib; this test needs a new look')
        elif '[(VRController*) v windowWillClose] == NO' not in test.group(0):
            failures.append('a VR lookup of ViewerController.m reuses a viewer whose window is closing')
else:
    three_d = read('Horos/Sources/ThreeDViewerLauncher.swift')
    lookup = method(three_d, '    private func openRenderer(style: String, modes: [String]?) -> VRController? {')
    if lookup is None or 'windowArranger.findRelatedViewers(pixList: viewer.horos_pixList(at: 0))' not in lookup:
        failures.append('the VR lookup of ThreeDViewerLauncher.swift is gone; this test needs a new look')
    else:
        if not re.search(r'guard viewerIsEqualToString\(candidate\.windowNibName, "VR"\) else \{ continue \}', lookup):
            failures.append('the VR lookup no longer tests the nib; this test needs a new look')
        if 'guard !renderer.windowWillClose() else { continue }' not in lookup:
            failures.append('the VR lookup reuses a viewer whose window is closing')
    doors = len(re.findall(r'openRenderer\(style: "(?:panel|standard)"', three_d))
    if doors != 3:
        failures.append(f'{doors} doors use the VR lookup, not 3; this test needs a new look')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: a viewer whose window is closing is not reused')
