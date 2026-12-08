#!/usr/bin/env python3
"""A volume rendering and a surface rendering never hand out a fused viewer that was released.

Both controllers keep the viewer of the fused series twice: in a weak
reference, which is what they read, and in a field they do not retain, at the
place the plug-ins of the former interface read it. The weak reference
empties itself when the viewer goes, without a write, so the unretained field
beside it went on naming freed memory: a plug-in that read it after the fused
viewer was released, from a controller that outlived it, reached a freed
viewer.

The fused viewer now tells, as it is released, the windows that noted they
keep it, and each clears the field; the declarations are unchanged. The check
runs: the two fields of each controller as the sources declare them, what the
initializer writes and notes, the register of the keepers and the line of the
viewer's teardown, which its deinit runs, are compiled into a stand-in
controller that outlives its fused viewer. Under NSZombieEnabled:

- while the viewer lives, the field names it, and what a plug-in reads
  through it is read;
- once it is released the field names nothing, and a plug-in that reads it
  reaches nothing of the viewer.

A control compiles the same code without the line of the viewer's teardown: it
must crash, or the probe cannot tell.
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
failures = []
KEEPERS = root / 'Modules/IsiXImaging/Sources/ViewerWorkspace/UnretainedKeepers.swift'


def bare(text):
    """The text without its // comments, so that what they recall is not taken for code."""
    return '\n'.join(re.sub(r'//.*', '', line) for line in text.split('\n'))


def source(name):
    return bare((root / f'Horos/Sources/{name}.swift').read_text(encoding='utf-8'))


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


def line(text, pattern):
    """The first line of `text` that is `pattern`, stripped; None if absent."""
    match = re.search(rf'^[ \t]*({pattern})[ \t]*$', text, re.M)
    return match.group(1).strip() if match else None


def indent(code, spaces=8):
    return '\n'.join((' ' * spaces + each.strip()) if each.strip() else '' for each in code.strip('\n').split('\n'))


if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)

PROBE = r'''
import AppKit

/// The fused 2D viewer: what a plug-in reads of it goes through the
/// Objective-C runtime, as the real viewer's methods do.
@MainActor final class ViewerController: NSObject {
    @objc dynamic var modality: NSString? = "PT"

    isolated deinit {
        tearDown(self)
    }
}

/// The viewer's teardown, which its deinit runs with the viewer as an argument.
@MainActor func tearDown(_ viewer: ViewerController) {
@@VIEWER_DEINIT@@
}

@MainActor enum UnretainedViewers {
@@REGISTER@@
}

final class Controller: NSWindowController {
@@FIELDS@@

    /// What the initializer does with the fused viewer it is given.
    func open(fusedWith bC: ViewerController!) {
@@NOTES@@
    }

    /// A plug-in of the former interface: it reads the field and asks the
    /// viewer it names.
    func plugInReads() -> Bool {
        guard let fused = blendingControllerOfSDK else { return false }
        return fused.modality != nil
    }
}

@MainActor func run() {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSMakeRect(-10000, -10000, 300, 300),
                          styleMask: [.titled, .closable], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let controller = Controller(window: window)   // it outlives its fused viewer
    weak var released: ViewerController?
    var read = false
    autoreleasepool {
        let fused = ViewerController()
        released = fused
        controller.open(fusedWith: fused)
        read = controller.plugInReads()
    }
    print("read=\(read ? 1 : 0) released=\(released == nil ? 1 : 0)")
    fflush(stdout)
    print("named=\(controller.blendingControllerOfSDK == nil ? 0 : 1)")
    fflush(stdout)
    print("late=\(controller.plugInReads() ? 1 : 0)")
}

MainActor.assumeIsolated { run() }
'''


def run_probe(name, parts, tmp):
    """(returncode, stdout, stderr), or None if it does not compile."""
    text = PROBE
    for key, value in parts.items():
        text = text.replace(f'@@{key}@@', value)
    directory = Path(tmp) / name
    directory.mkdir()
    (directory / 'main.swift').write_text(text)
    binary = directory / 'probe'
    build = subprocess.run(['xcrun', 'swiftc', '-Onone', '-swift-version', '5', '-suppress-warnings',
                            str(KEEPERS), str(directory / 'main.swift'), '-o', str(binary)],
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


life = source('ViewerSessionGraph+ViewerLife')
teardown = body(life, r'func tearDown\(_ viewer: ViewerController\)') or ''
told = line(teardown, r'UnretainedViewers\.viewerIsReleased\(ObjectIdentifier\(viewer\)\)')
register = body(source('Window3DController'), r'@MainActor enum UnretainedViewers')
if register is None:
    failures.append('no register of the 3D windows that keep a viewer unretained')
if not told:
    failures.append('the teardown of a viewer does not tell the windows that keep the viewer unretained')

# The field of the former interface, as each class declares it: not retained, of this type, a stored field.
FORMER = {
    'VRController': r'nonisolated\(unsafe\) final unowned\(unsafe\) var blendingControllerOfSDK: ViewerController\?',
    'SRController': r'unowned\(unsafe\) var blendingControllerOfSDK: ViewerController\?',
}
NOTE = r'UnretainedViewers\.note\(self, keeps: bC\) \{[^\n]*\}'

with tempfile.TemporaryDirectory() as tmp:
    for name, former in FORMER.items():
        text = source(name)
        field = line(text, former)
        if field is None:
            failures.append(f'{name}.blendingControllerOfSDK is no longer the unretained field of the former interface')
            continue
        weak = line(text, r'nonisolated\(unsafe\) (?:final |private )?weak var blendingControllerStorage: ViewerController\?[^\n]*')
        if weak is None:
            failures.append(f'{name} no longer keeps the fused viewer in the weak reference this test expects; it needs a new look')
            continue
        written = [found for found in (line(text, r'blendingControllerStorage = bC'), line(text, r'blendingControllerOfSDK = bC')) if found]
        note = line(text, NOTE)
        if note is None:
            failures.append(f'{name} does not note the fused viewer it keeps unretained, with what clears the field')
        elif 'blendingControllerOfSDK = nil' not in note:
            failures.append(f'{name}: what it notes for the fused viewer does not clear the field of the former interface')
        if note and text.index(note) < text.index(written[0]):
            failures.append(f'{name} notes the fused viewer before it keeps it')
        if register is None or not told:
            continue
        actual = {
            'VIEWER_DEINIT': indent(told),
            'REGISTER': indent(register, 4),
            'FIELDS': indent(weak + '\n' + field, 4),
            'NOTES': indent('\n'.join(written + ([note] if note else []))),
        }
        control = run_probe(f'control-{name}', dict(actual, VIEWER_DEINIT=''), tmp)
        if control is None:
            failures.append(f'{name}: the control probe does not compile')
        elif control[0] == 0 or 'released=1' not in control[1]:
            failures.append(f'{name}: the control, a viewer that tells nobody of its release, did not crash once the '
                            f'field was read ({crash(control)}): the probe cannot tell')
        result = run_probe(f'actual-{name}', actual, tmp)
        if result is None:
            failures.append(f'{name}: the probe does not compile with the sources\' declarations and code')
            continue
        code, stdout, _ = result
        values = {key: int(value) for key, value in re.findall(r'(\w+)=(-?\d+)', stdout)}
        if values.get('read') != 1:
            failures.append(f'{name}: the field did not name the fused viewer while it lived '
                            f'({stdout.strip() or crash(result)}): the probe cannot tell')
        elif values.get('released') != 1:
            failures.append(f'{name}: the stand-in of the fused viewer was not released: something keeps it')
        elif code != 0 or 'late' not in values:
            failures.append(f'{name}: the field read after the fused viewer was released reached it ({crash(result)})')
        elif values.get('named') != 0 or values.get('late') != 0:
            failures.append(f'{name} still names its released fused viewer in the field of the former interface')

if failures:
    print('\n'.join(sorted(set(failures), key=failures.index)), file=sys.stderr)
    sys.exit(1)
print('volume and surface rendering: told by the fused viewer as it is released, the field of the former interface '
      'names it no more; a plug-in that reads it then reaches nothing of the viewer')
