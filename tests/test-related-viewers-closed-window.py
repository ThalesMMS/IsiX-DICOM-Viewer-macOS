#!/usr/bin/env python3
"""The search for the windows on a viewer's series asks no closed window.

Before a 2D viewer shows another series, it asks whether other windows use
its volume: the app asks the controller of every window for its -pixList and
compares it with the viewer's. A 3D MPR or a curved MPR keeps the viewer's
series without retaining it, and its controller can outlive its window: once
the window closed, the viewer could free that series, and the next search asked
the controller for it and crashed in objc_retainAutoreleaseReturnValue. The
search of one viewer by its nib read -pixList before it looked whether the
window was closing, with the same risk.

Both searches now leave out the controllers whose window is closing or closed
before they ask them anything. The check compiles them as the sources write
them (with the messages they send through the Objective-C runtime) beside two
stand-in window controllers that keep a list they do not retain: one open on a
live list, one closed whose list was freed. Under NSZombieEnabled, both
searches find the open one and never reach the freed list. A control compiles
the same code without the line that leaves out the closing windows: it must
crash, or the probe cannot tell. `<git revision>` as an optional argument reads
the sources of that revision.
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
ARRANGER = 'Horos/Sources/ViewerWindowArranger.swift'
failures = []


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'],
                                       stderr=subprocess.DEVNULL).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def bare(text):
    """The text without its // comments, so that what they recall is not taken for code."""
    return '\n'.join(re.sub(r'//.*', '', line) for line in text.split('\n'))


def declaration(text, signature):
    """The declaration that starts with the first match of `signature`, through its closing brace; None if absent."""
    match = re.search(signature, text, re.M)
    if not match:
        return None
    opening = text.index('{', match.end())
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[match.start():index + 1]
    return None


if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)

PROBE = r'''
import AppKit

@@MESSAGES@@

/// A window controller that keeps a list without retaining it, as a 3D
/// window keeps its viewer's series, and says whether its window closes.
final class Keeper: NSWindowController {
    unowned(unsafe) var list: NSMutableArray?
    var closing = false
    override var windowNibName: NSNib.Name? { "MPR" }
    @objc func pixList() -> NSMutableArray! { list }
    @objc func windowWillClose() -> Bool { closing }
}

@MainActor final class Arranger {
@@SEARCHES@@
}

@MainActor func run() {
    _ = NSApplication.shared
    func window() -> NSWindow {
        let window = NSWindow(contentRect: NSMakeRect(-10000, -10000, 200, 200),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }
    let live = NSMutableArray(object: NSObject())
    let open = Keeper(window: window())
    open.list = live
    let closed = Keeper(window: window())
    weak var freedList: NSMutableArray?
    autoreleasepool {
        let freed = NSMutableArray(object: NSObject())
        freedList = freed
        closed.list = freed
        closed.closing = true
        closed.close()
    }
    let listed = NSApp.windows.filter { $0.windowController === closed }.count
    print("closedListed=\(listed) freed=\(freedList == nil ? 1 : 0)")
    fflush(stdout)
    let arranger = Arranger()
    let related = arranger.findRelatedViewers(pixList: live)
    print("related=\(related.count) relatedOpen=\(related.first === open ? 1 : 0)")
    fflush(stdout)
    let found = arranger.findViewer(nibName: "MPR", pixList: live)
    print("found=\(found === open ? 1 : 0)")
}

MainActor.assumeIsolated { run() }
'''


def run_probe(name, searches, messages, tmp):
    """(returncode, stdout, stderr), or None if it does not compile."""
    directory = Path(tmp) / name
    directory.mkdir()
    text = PROBE.replace('@@MESSAGES@@', messages).replace('@@SEARCHES@@', searches)
    (directory / 'main.swift').write_text(text)
    binary = directory / 'probe'
    build = subprocess.run(['xcrun', 'swiftc', '-Onone', '-swift-version', '5', '-suppress-warnings',
                            str(directory / 'main.swift'), '-o', str(binary)],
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


try:
    arranger = bare(read(ARRANGER))
except (subprocess.CalledProcessError, FileNotFoundError):
    arranger = ''
signatures = {
    'findViewer': r'^[ \t]*func findViewer\(nibName: String\?, pixList: AnyObject\?\) -> NSWindowController\?',
    'findRelatedViewers': r'^[ \t]*func findRelatedViewers\(pixList: AnyObject\?\) -> \[NSWindowController\]',
    'windowWillClose': r'^[ \t]*private static func windowWillClose\(_ controller: NSWindowController\) -> Bool',
    'openControllers': r'^[ \t]*private static func openControllers\(\) -> \[NSWindowController\]',
}
found = {name: declaration(arranger, pattern) for name, pattern in signatures.items()}
messages = declaration(arranger, r'^private enum ViewerMessages')
for name in ('findViewer', 'findRelatedViewers', 'windowWillClose'):
    if found[name] is None:
        failures.append(f'ViewerWindowArranger.{name} is not where this test expects it; it needs a new look')
if messages is None:
    failures.append('the messages the arranger sends through the runtime are not where this test expects them')
if found['openControllers'] is None:
    failures.append('the searches have no list of the controllers whose window is not closing')
leaving_out = r'\.filter \{ !windowWillClose\(\$0\) \}'
if found['openControllers'] is not None and not re.search(leaving_out, found['openControllers']):
    failures.append('the list of the controllers the searches ask no longer leaves out those whose window is closing')
for name in ('findViewer', 'findRelatedViewers'):
    if found[name] is not None and 'openControllers()' not in found[name]:
        failures.append(f'ViewerWindowArranger.{name} asks every window\'s controller, closing ones included')

if not failures:
    searches = '\n\n'.join(found[name] for name in ('findViewer', 'openControllers', 'windowWillClose', 'findRelatedViewers'))
    messages = messages.replace('private enum', 'enum')
    with tempfile.TemporaryDirectory() as tmp:
        control = run_probe('control', re.sub(leaving_out, '', searches), messages, tmp)
        if control is None:
            failures.append('the control probe does not compile')
        elif control[0] == 0 or 'closedListed=1 freed=1' not in control[1]:
            failures.append(f'the control, which asks the closed window too, did not crash ({crash(control)}; '
                            f'{control[1].strip()}): the probe cannot tell')
        result = run_probe('actual', searches, messages, tmp)
        if result is None:
            failures.append('the probe does not compile with the sources\' searches')
        else:
            code, stdout, _ = result
            values = {key: int(value) for key, value in re.findall(r'(\w+)=(-?\d+)', stdout)}
            if values.get('closedListed') != 1 or values.get('freed') != 1:
                failures.append(f'the closed window is not listed by the app or its list was not freed ({stdout.strip()}): '
                                'the probe cannot tell')
            elif code != 0 or 'found' not in values:
                failures.append(f'a search asked the closed window for its freed list ({crash(result)})')
            else:
                if values.get('related') != 1 or values.get('relatedOpen') != 1:
                    failures.append(f'FindRelatedViewers found {values.get("related")} window(s), where the open one '
                                    'alone is expected')
                if values.get('found') != 1:
                    failures.append('FindViewer did not find the open window on the list')

if failures:
    print('\n'.join(sorted(set(failures), key=failures.index)), file=sys.stderr)
    sys.exit(1)
print('FindViewer and FindRelatedViewers leave out the closed windows before asking them for their series: '
      'they find the open window and never reach the list a closed one kept after it was freed')
