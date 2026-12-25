#!/usr/bin/env python3
"""A 3D MPR and a curved MPR never hand out a 2D viewer that was released.

Both controllers keep their 2D viewer, and the fused one, in fields they do
not retain. They close when the viewer announces that it closes, but a
controller can live on after its own window closed, or miss the announcement,
and its window can still be asked for a frame. The annotations of a plane then
ask the window's controller for what its viewer shows, to draw the mark of a
series corrected for gantry tilt: with the viewer released, the field named
freed memory and the frame crashed in objc_retain.

One way there: a scroll of a plane asks the controller for the full
resolution after a delay, with the plane as the request's object, and the
3D MPR cancelled, as its window closed, only the requests made without an
object. A request left pending retained the controller for a fifth of a second
after the viewer that closed with it was released.

A viewer now tells, as it is released, the windows that noted they keep it,
and each forgets it; and both windows cancel what they asked of themselves,
whichever object it was asked with. The check runs: the fields of each
controller, what its initializer notes with what clears each field, and what
it answers for -viewer are compiled as the sources declare them, with the
register of the keepers, the line of the viewer's teardown, which its deinit
runs, and the read of the mark as the plane makes it. A stand-in controller outlives its two viewers, its window still there. Under
NSZombieEnabled:

- a plane drawn while the viewers live reads the mark;
- once they are released the controller names neither, and a plane drawn then
  draws its frame without the mark and reaches nothing of them.

The mark is of the slices the controller has, which the viewer owns too.

A control compiles the same code without the line of the viewer's teardown: it
must crash, or the probe cannot tell.

The two controllers keep the viewers' series the same way: the images, the
files and the volume of every time point, the first image, and in the 3D MPR
the fields of the former interface on the fused viewer's series. The viewers
own them and free them as they are released. A controller that lived on then
answered -pixList with freed memory, and the search for the windows on a
viewer's volume, which asks every window for it, crashed in
objc_retainAutoreleaseReturnValue. The probe also compiles those fields, the
lines that store the series, what each controller does to forget them and its
-pixList: once the viewers are released, it holds nothing of their series. A
second control forgets the viewers and not their series: reading what it holds
must crash. The windows also forget the series as they close, since the viewer
may free it while the controller lives on: a check of the sources.

The curved MPR keeps the 500 pointers to the image lists inside the instance.
Check the lifetime and size of this field with and without optimization.

`<git revision>` as an optional argument reads the sources of that revision.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
import tempfile

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
failures = []
KEEPERS = 'Modules/IsiXImaging/Sources/ViewerWorkspace/UnretainedKeepers.swift'
INLINE_SLOTS = ('-import-objc-header', str(root / 'Horos/Sources/LegacyPluginIvarStorage.h'))


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'],
                                       stderr=subprocess.DEVNULL).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def source(name):
    try:
        return bare(read(f'Horos/Sources/{name}.swift'))
    except (subprocess.CalledProcessError, FileNotFoundError):
        return ''


def bare(text):
    """The text without its // comments, so that what they recall is not taken for code."""
    return '\n'.join(re.sub(r'//.*', '', line) for line in text.split('\n'))


def body(text, signature):
    """What the braces after the first match of `signature` hold, without them; None if absent."""
    match = re.search(signature, text)
    if not match:
        return None
    opening = text.index('{', match.end())
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[opening + 1:index]
    return None


def declaration(text, name):
    """The line that declares the stored property `name`, without its access level; None if absent."""
    match = re.search(rf'^[ \t]*(?:nonisolated\(unsafe\)[ \t]+)?(?:private[ \t]+)?((?:unowned\(unsafe\)[ \t]+|weak[ \t]+)?var[ \t]+{re.escape(name)}\b[^\n]*)$',
                      text, re.M)
    return match.group(1).strip() if match else None


def lines(text, *patterns):
    """The first line of `text` that matches each pattern, in the order given; those absent are left out."""
    found = []
    for pattern in patterns:
        match = re.search(rf'^[ \t]*{pattern}[ \t]*$', text, re.M)
        if match:
            found.append(match.group(0).strip())
    return found


def indent(code, spaces=8):
    return '\n'.join((' ' * spaces + line.strip()) if line.strip() else '' for line in code.strip('\n').split('\n'))


if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)

PROBE = r'''
import AppKit

let MAX4D: Int32 = 500
final class DCMPix: NSObject {}

@@UNRETAINED@@

/// The 2D viewer: what a frame reads of it goes through the Objective-C
/// runtime, as the real viewer's methods do. It owns its series and frees it
/// as it is released.
@MainActor final class ViewerController: NSObject {
    let series = NSMutableArray(object: DCMPix())
    let files = NSMutableArray(object: NSObject())
    let volume: NSData = NSMutableData(length: 16)!
    @objc func pixList() -> NSMutableArray! { series }
    @objc func volumeData() -> NSData! { volume }

    isolated deinit {
        tearDown(self)
    }
}

/// The viewer's teardown, which its deinit runs with the viewer as an argument.
@MainActor func tearDown(_ viewer: ViewerController) {
@@VIEWER_DEINIT@@
}

@MainActor enum GantryTiltPolicy {
    static func correctedDegrees(in window: Window3DController?) -> NSNumber? {
        (window?.pixList()?.firstObject as? DCMPix) == nil ? nil : 12.5
    }
}

class Window3DController: NSWindowController {
    func viewer() -> ViewerController! { nil }
    func pixList() -> NSMutableArray! { nil }
}

@MainActor enum UnretainedViewers {
@@REGISTER@@
}

final class Controller: Window3DController {
@@FIELDS@@
    unowned(unsafe) var blendingControllerOfOlderSDK: ViewerController?
    unowned(unsafe) var fileListOfOlderSDK: NSArray?
    unowned(unsafe) var blendingPixListOfOlderSDK: NSMutableArray?, blendingVolumeDataOfOlderSDK: NSData?
    var _curMovieIndex: Int32 = 0
    var heldSourceSeries: [NSObject]?

    /// What the initializer does with the two viewers and the series it is given.
    func open(on viewer: ViewerController!, fused fusedViewer: ViewerController!,
              pix: NSMutableArray!, files: NSMutableArray!, volume: NSData!) {
@@NOTES@@
@@STORES@@
    }

@@FORGET@@

    override func pixList() -> NSMutableArray! {
@@PIXLIST@@
    }

    override func viewer() -> ViewerController! {
@@VIEWER@@
    }

    var named: Int { (viewer2D == nil ? 0 : 1) + (fusedViewer2D == nil ? 0 : 1) }

    /// How much of the viewers' series it holds: each read of a freed one
    /// retains freed memory.
    var held: Int {
        var count = pixList() == nil ? 0 : 1
        for index in 0..<Int(MAX4D) {
            count += (filesListStorage[index].object == nil ? 0 : 1) + (volumeDataStorage[index].object == nil ? 0 : 1)
            count += index == 0 ? 0 : (pixListStorage[index].object == nil ? 0 : 1)
        }
        count += (_originalPix == nil ? 0 : 1) + (fileListOfOlderSDK == nil ? 0 : 1)
        count += (blendingPixListOfOlderSDK == nil ? 0 : 1) + (blendingVolumeDataOfOlderSDK == nil ? 0 : 1)
        return count
    }
}

/// A plane of the window: the read of the mark, as the annotations make it.
final class Plane: NSView {
    var frames = 0
    var marks = 0
    func windowController() -> Any! { window?.windowController }
    override func draw(_ dirtyRect: NSRect) {
        if @@TILT_READ@@ != nil { marks += 1 }
        frames += 1
    }
}

@MainActor func run() {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSMakeRect(-10000, -10000, 300, 300),
                          styleMask: [.titled, .closable], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let controller = Controller(window: window)   // it outlives its viewers
    let plane = Plane(frame: NSMakeRect(0, 0, 100, 100))
    window.contentView?.addSubview(plane)
    weak var releasedViewer: ViewerController?
    weak var releasedFused: ViewerController?
    autoreleasepool {
        let viewer = ViewerController(), fused = ViewerController()
        releasedViewer = viewer
        releasedFused = fused
        controller.open(on: viewer, fused: fused, pix: viewer.series, files: viewer.files, volume: viewer.volume)
        plane.draw(plane.bounds)
        print("held=\(controller.held)")
    }
    print("slotBytes=\(MemoryLayout.size(ofValue: controller.pixListStorage))")
    print("open=\(plane.frames) marks=\(plane.marks) released=\((releasedViewer == nil ? 1 : 0) + (releasedFused == nil ? 1 : 0))")
    fflush(stdout)
    print("named=\(controller.named) sdk=\(controller.blendingControllerOfOlderSDK == nil ? 0 : 1)")
    fflush(stdout)
    plane.draw(plane.bounds)
    print("late=\(plane.frames - 1) lateMarks=\(plane.marks - 1)")
    fflush(stdout)
    print("kept=\(controller.held)")
}

MainActor.assumeIsolated { run() }
'''


def probe_source(parts):
    text = PROBE
    for key, value in parts.items():
        text = text.replace(f'@@{key}@@', value)
    return text


def run_probe(name, text, tmp, options=()):
    """(returncode, stdout, stderr), or None if it does not compile."""
    directory = Path(tmp) / name
    directory.mkdir()
    (directory / 'main.swift').write_text(text)
    try:
        keepers = read(KEEPERS)
    except (subprocess.CalledProcessError, FileNotFoundError):
        keepers = ''   # a revision from before the register
    (directory / 'UnretainedKeepers.swift').write_text(keepers)
    binary = directory / 'probe'
    build = subprocess.run(['xcrun', 'swiftc', '-Onone', '-swift-version', '5', '-suppress-warnings', *options,
                            str(directory / 'UnretainedKeepers.swift'), str(directory / 'main.swift'), '-o', str(binary)],
                           capture_output=True, text=True, timeout=600)
    if build.returncode:
        print(f'--- {name} does not compile:', file=sys.stderr)
        print('\n'.join(build.stderr.strip().split('\n')[-15:]), file=sys.stderr)
        return None
    run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60,
                         env=dict(os.environ, NSZombieEnabled='YES'))
    return run.returncode, run.stdout, run.stderr


def crash(result):
    code, _, stderr = result
    zombie = 'deallocated instance' in stderr
    return f'exit {code}' + (', message sent to a deallocated instance' if zombie else '')


viewer = source('ViewerController')
life = source('ViewerSessionGraph+ViewerLife')
window3d = source('Window3DController')
annotations = source('DCMView+WindowLevel+Coordinates')
# The unretained field type and what each controller does to forget the viewer's series.
shared = source('ReconstructionViewerSeries')

deinit = body(viewer, r'isolated deinit') or ''
teardown = body(life, r'func tearDown\(_ viewer: ViewerController\)') or ''
told = lines(teardown, r'UnretainedViewers\.viewerIsReleased\(ObjectIdentifier\(viewer\)\)')
if 'horosTearDown()' not in deinit or 'sessionGraph?.tearDown(self)' not in (body(source('ViewerController+Lifecycle'), r'func horosTearDown\(\)') or ''):
    failures.append('the deinit of ViewerController no longer runs the teardown of its graph; this test needs a new look')
register = body(window3d, r'@MainActor enum UnretainedViewers')
tilt_read = re.search(r'GantryTiltPolicy\.correctedDegrees\(in: self\.windowController\(\) as\? Window3DController\)',
                      annotations)
if not tilt_read:
    failures.append('the annotations of a 3D view no longer read the gantry tilt of the slices of the window\'s '
                    'controller as this test expects; it needs a new look')
if register is None:
    failures.append('no register of the 3D windows that keep a viewer unretained')
if not told:
    failures.append('the teardown of a viewer does not tell the windows that keep the viewer unretained')

# A scroll of a plane asks its controller, after a delay, for the full resolution, with the plane as the
# request's object: pending, the request retains the controller, and it is cancelled only with that object.
# Left pending when the window closed, it kept the controller alive after the viewer that closed with it.
for name in ('MPRController', 'CPRController'):
    closing = body(source(name), r'override dynamic func windowWillClose\(_ notification: Notification\)') or ''
    cancel = r'NSObject\.cancelPreviousPerformRequests\(withTarget: self, selector: #selector\(delayedFullLODRendering\(_:\)\), object: '
    every = re.search(r'^[ \t]*NSObject\.cancelPreviousPerformRequests\(withTarget: self\)[ \t]*$', closing, re.M)
    each = all(re.search(cancel + plane + r'\)', closing) for plane in ('nil', 'mprView1', 'mprView2', 'mprView3'))
    if not (every or each):
        failures.append(f'{name}: closing the window leaves pending the full resolution asked for after a scroll '
                        'of a plane, which keeps the controller alive after its window')

with tempfile.TemporaryDirectory() as tmp:
    for name in ('MPRController', 'CPRController'):
        text = source(name)
        fields = [declaration(text, field) for field in ('viewer2D', 'fusedViewer2D')]
        # The viewer's series, every time point, and its first image: unretained, as the viewer owns them.
        storage = [declaration(text, field) for field in ('filesListStorage', 'pixListStorage', '_originalPix', 'volumeDataStorage')]
        pattern = r'^(?:private[ \t]+)?struct Unretained<T: AnyObject> \{[^}]*\}'
        unretained = re.search(pattern, text, re.M) or re.search(pattern, shared, re.M)
        slots = ''
        options = ()
        if name == 'CPRController':
            slot_body = body(shared, r'(?m)^extension IsiXViewerPixListStorage\b')
            if slot_body is None or 'IsiXViewerPixListStorage' not in (storage[1] or ''):
                failures.append('CPRController no longer has its inline SDK image lists')
                continue
            slots = '\n\nextension IsiXViewerPixListStorage {' + slot_body + '}'
            options = INLINE_SLOTS
        extension = body(shared, rf'(?m)^extension {name}\b') or ''
        stores = lines(text, r'pixListStorage\[0\]\.object = pix', r'filesListStorage\[0\]\.object = files',
                       r'volumeDataStorage\[0\]\.object = volume', r'_originalPix = pix\?\.lastObject as\? DCMPix',
                       r'fileListOfOlderSDK = files', r'blendingPixListOfOlderSDK = fusedViewer\?\.pixList\(\)',
                       r'blendingVolumeDataOfOlderSDK = fusedViewer\?\.volumeData\(\)')
        answers_list = body(text, r'override nonisolated func pixList\(\) -> NSMutableArray!')
        if None in storage or not unretained or len(stores) < 4 or answers_list is None:
            failures.append(f'{name} no longer keeps the viewer\'s series in the unretained fields this test expects '
                            f'({storage}, {len(stores)} stores); it needs a new look')
            continue
        # What forgets the series: the methods the notes and the closing of the window call.
        forgetting = {}
        for method in sorted(set(re.findall(r'\b(forget\w+)\(\)', text + extension))):
            found = body(text, rf'func {method}\(\)') or body(extension, rf'func {method}\(\)')
            if found is not None:
                forgetting[method] = found
        closing = body(text, r'override dynamic func windowWillClose\(_ notification: Notification\)') or ''
        for method in ['forgetViewerSeries'] + (['forgetFusedSeries'] if 'blendingPixListOfOlderSDK' in text else []):
            if not re.search(rf'^[ \t]*{method}\(\)[ \t]*$', closing, re.M) or method not in forgetting:
                failures.append(f'{name}: closing the window does not forget the series it keeps of the viewers '
                                f'({method}), which a viewer may free while the controller lives on')
        for field, found in zip(('viewer2D', 'fusedViewer2D'), fields):
            # Not retained, of this type, a stored field of the class: as the former interface declares it.
            if found is None or not re.match(rf'unowned\(unsafe\) var {field}: ViewerController\? = nil$', found):
                failures.append(f'{name}.{field} is no longer the unretained field of the former interface ({found})')
        notes = lines(text, r'self\.viewer2D = viewer', r'UnretainedViewers\.note\(self, keeps: viewer\) \{[^\n]*\}',
                      r'fusedViewer2D = fusedViewer', r'UnretainedViewers\.note\(self, keeps: fusedViewer\) \{[^\n]*\}')
        answer = body(text, r'override dynamic func viewer\(\) -> ViewerController!')
        if answer is None or 'viewer2D' not in answer:
            failures.append(f'-[{name} viewer] no longer answers its unretained field; this test needs a new look')
            continue
        # The fused viewer once more, where the former interface has a field for it.
        former = lines(text, r'blendingControllerOfOlderSDK = fusedViewer')
        if len(notes) < 4:
            failures.append(f'{name} does not note the two viewers it keeps unretained, with what clears each field')
        elif former and 'blendingControllerOfOlderSDK = nil' not in notes[3] + ''.join(
                forgetting.get(method, '') for method in re.findall(r'\b(forget\w+)\(\)', notes[3])):
            failures.append(f'{name} does not clear the field of the former interface that names the fused viewer')
        if not tilt_read or None in fields:
            continue
        actual = {
            'VIEWER_DEINIT': indent('\n'.join(told)),
            'REGISTER': indent(register or '', 4),
            'FIELDS': indent('\n'.join(line for line in fields + storage if line), 4),
            'NOTES': indent('\n'.join(notes + former)),
            'VIEWER': indent(answer),
            'UNRETAINED': unretained.group(0).replace('private struct', 'struct') + slots,
            'STORES': indent('\n'.join(stores)),
            'FORGET': '\n'.join(f'    func {method}() {{\n{indent(code)}\n    }}' for method, code in forgetting.items()),
            'PIXLIST': indent(answers_list),
            'TILT_READ': tilt_read.group(0),
        }
        if register is None:
            actual['REGISTER'] = ('    static func note<Window: AnyObject>(_ window: Window, keeps viewer: ViewerController?,\n'
                                  '                                        forget: @escaping @MainActor (Window) -> Void) {}')
        control = run_probe(f'control-{name}', probe_source(dict(actual, VIEWER_DEINIT='')), tmp, options)
        if control is None:
            failures.append(f'{name}: the control probe does not compile')
        elif control[0] == 0 or 'released=2' not in control[1]:
            failures.append(f'{name}: the control, a viewer that tells nobody of its release, did not crash once the '
                            f'plane was drawn ({crash(control)}): the probe cannot tell')
        # The second control forgets the viewers and not their series: the fields that name a viewer are cleared, as
        # the first check wants, and the series stays. Reading it crashes: in the plane's draw, which reads the
        # mark of the images, or in the count of what the controller holds.
        keeping = dict(actual, NOTES=re.sub(r';[ \t]*\$0\.forget\w+\(\)', '; $0.blendingControllerOfOlderSDK = nil',
                                            actual['NOTES']))
        kept = run_probe(f'control-series-{name}', probe_source(keeping), tmp, options)
        if kept is None:
            failures.append(f'{name}: the control that keeps the series does not compile')
        elif kept[0] == 0 or 'released=2' not in kept[1] or 'named=0' not in kept[1] or 'kept=' in kept[1]:
            failures.append(f'{name}: the control that keeps the viewers\' series did not crash reading it once they '
                            f'were released ({crash(kept)}): the probe cannot tell')
        for mode in (('-Onone', '-O') if slots else ('-Onone',)):
            build = f'{name} {mode}'
            result = run_probe(f'actual-{build}', probe_source(actual), tmp, (*options, mode))
            if result is None:
                failures.append(f'{build}: the probe does not compile with the sources\' declarations and code')
                continue
            code, stdout, _ = result
            values = {key: int(value) for key, value in re.findall(r'(\w+)=(-?\d+)', stdout)}
            if values.get('open') != 1 or values.get('marks') != 1:
                failures.append(f'{build}: the plane did not draw its frame and the mark while the viewers lived '
                                f'({stdout.strip() or crash(result)}): the probe cannot tell')
            elif options and values.get('slotBytes') != 500 * 8:
                failures.append(f'{build}: the images take {values.get("slotBytes")} byte(s) of the instance, where a client '
                                'indexes 500 pointers')
            elif values.get('released') != 2:
                failures.append(f'{build}: the stand-ins of the viewers were not released: something keeps them')
            elif 'late' not in values:
                failures.append(f'{build}: a plane drawn after its viewer was released reached it ({crash(result)})')
            elif values.get('held', 0) < 4:
                failures.append(f'{build} held {values.get("held")} part(s) of the viewers\' series while they lived, where '
                                'at least the images, the files, the volume and the first image are expected: the probe cannot tell')
            elif code != 0 or 'kept' not in values:
                failures.append(f'{build}: reading the series it keeps after its viewers were released reached freed '
                                f'memory ({crash(result)})')
            else:
                if values.get('kept') != 0:
                    failures.append(f'{build} still holds {values.get("kept")} part(s) of its released viewers\' series')
                if values.get('named') != 0:
                    failures.append(f'{build} still names {values.get("named")} released viewer(s)')
                if name == 'MPRController' and values.get('sdk') != 0:
                    failures.append(f'{build} still names its released fused viewer in the field of the former interface')
                if values.get('late') != 1 or values.get('lateMarks') != 0:
                    failures.append(f'{build}: after the release the plane drew {values.get("late")} frame(s) and '
                                    f'{values.get("lateMarks")} mark(s), where one frame without the mark is expected')

if failures:
    print('\n'.join(sorted(set(failures), key=failures.index)), file=sys.stderr)
    sys.exit(1)
print('3D MPR and curved MPR: told by their 2D viewer and by the fused one as each is released, they name it no more '
      'and hold nothing of their series; a plane drawn then draws its frame without the gantry tilt mark and reaches '
      'nothing of the viewer; closing the window forgets the series too')
