#!/usr/bin/env python3
"""A 3D window in full screen gives way to other applications and to alerts.

The full screen window of the 3D viewers (VR, SR, MPR, curved MPR and the
others over Window3DController) kept a level above everything, 999, for as long
as it was open: another application came to the front behind it, an alert of
this one opened behind it, and it followed the user to every desktop. It has
the 2D viewers' policy, FullScreenImageWindow: that level only while it is the
key window, and one desktop.

The real Window3DController+FullScreen.swift, NSFullScreenWindow.swift and
FullScreenImageWindow run with a stand-in of the controller, and of a subclass
with the -windowDidBecomeKey: of MPRController.swift. Checked on the window that
-fullScreenMenu: makes, through its delegate: the level when it opens, when it
loses the focus and when it has it again; that the notifications of another
window change nothing; the desktop it belongs to; the content back in its own
window at the end. In the sources, every subclass with one of the two methods
calls super.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(name):
    path = 'Horos/Sources/' + name
    encoding = 'latin1' if name.endswith('.h') else 'utf-8'
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode(encoding)
    return (root / path).read_text(encoding=encoding)


failures = []
subclasses = {'Window3DController'}
sources = {path.name: path.read_text(encoding='utf-8') for path in sorted((root / 'Horos/Sources').glob('*.swift'))}
for _ in range(3):  # EndoscopyVRController is a VRController
    for text in sources.values():
        subclasses |= {m.group(1) for m in re.finditer(r'\bclass (\w+): (\w+)', text) if m.group(2) in subclasses}
overriding = 0
for name in sorted(subclasses - {'Window3DController'}):
    text = read(name + '.swift')
    for method in re.finditer(r'\n    [^\n]*func (windowDid(?:BecomeKey|ResignKey))\(.*?\n    }\n', text, re.S):
        overriding += 1
        if 'super.%s(' % method.group(1) not in method.group(0):
            failures.append('%s: -%s: does not call super' % (name, method.group(1)))
if len(subclasses) < 9 or overriding < 3:
    failures.append('only %d classes and %d methods found: the search is wrong' % (len(subclasses), overriding))

declared = read('Window3DController.h')
category = declared[declared.index('@interface Window3DController (FullScreen)'):]
category = category[:category.index('@end') + 4]
session = read('FullScreenSession.swift')
start = session.find('@MainActor enum FullScreenImageWindow {')
policy = session[start:session.index('\n}\n', start) + 3] if start >= 0 else ''
mpr = read('MPRController.swift')
start = mpr.index('    public override dynamic func windowDidBecomeKey(')
become_key = mpr[start:mpr.index('\n    }\n', start) + 7]

HEADER = r'''
#import <Cocoa/Cocoa.h>
@interface OSIWindowController : NSWindowController
@end
@interface Window3DController : OSIWindowController <NSWindowDelegate>
- (id) view;
@end
FULLSCREEN
static inline NSWindowController *NewController(Class type, NSWindow *window) { return [[type alloc] initWithWindow: window]; }
'''.replace('FULLSCREEN', category)

STAND_INS = r'''
import AppKit

@objc @implementation extension OSIWindowController {}

@objc @implementation extension Window3DController {
    nonisolated(unsafe) final var fullScreenOn = false
    final var fullScreenWindow: NSWindow?
    final var startingWindow: NSWindow?
    final var savedContentView: NSView?
    func view() -> Any! { savedContentView }
}

final class ViewerController: NSObject {
    var horos_FullScreenWindow: NSWindow?
    var horos_StartingWindow: NSWindow?
}

final class MPRController: Window3DController {
''' + become_key + '}\n\n' + policy

MAIN = r'''
import AppKit

var failed = false
@MainActor func expect(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); failed = true }
}
_ = NSApplication.shared
let frame = NSRect(x: 0, y: 0, width: 400, height: 300)

for type in [Window3DController.self, MPRController.self] {
    let name = String(describing: type)
    let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.delegate = nil
    guard let controller = NewController(type, window) as? Window3DController else { expect(false, "\(name): no controller"); continue }
    window.delegate = controller
    let content = window.contentView
    controller.fullScreenMenu(nil)
    guard let image = controller.fullScreenWindow, let delegate = image.delegate as? NSObject else {
        expect(false, "\(name): no full screen window"); continue
    }
    // As AppKit tells the delegate: a window's -becomeKey posts it.
    func tell(_ notification: Notification.Name, of window: NSWindow) {
        let selector = NSSelectorFromString(notification == NSWindow.didBecomeKeyNotification ? "windowDidBecomeKey:" : "windowDidResignKey:")
        if delegate.responds(to: selector) { _ = delegate.perform(selector, with: Notification(name: notification, object: window)) }
    }
    let high = NSWindow.Level.screenSaver.rawValue - 1
    expect(image.level.rawValue == high, "\(name): the image opens above the menu bar: \(image.level.rawValue)")
    expect(image.collectionBehavior.contains(.managed) && image.collectionBehavior.contains(.fullScreenNone),
           "\(name): the image stays on the desktop it opened on: \(image.collectionBehavior.rawValue)")
    tell(NSWindow.didResignKeyNotification, of: window)
    expect(image.level.rawValue == high, "\(name): another window that loses the focus does not lower the image")
    tell(NSWindow.didResignKeyNotification, of: image)
    expect(image.level == .normal, "\(name): without the focus the image is above an alert (8) and other applications: \(image.level.rawValue)")
    tell(NSWindow.didBecomeKeyNotification, of: window)
    expect(image.level == .normal && window.level == .normal, "\(name): another window that gets the focus does not raise the image")
    tell(NSWindow.didBecomeKeyNotification, of: image)
    expect(image.level.rawValue == high, "\(name): with the focus again the image fills the screen: \(image.level.rawValue)")
    expect(controller.fullScreenOn && image.contentView === content, "\(name): the full screen lasted")
    controller.offFullScreen()
    expect(!controller.fullScreenOn && controller.fullScreenWindow == nil && window.contentView === content,
           "\(name): the content is back in its window")
    window.close()
}
exit(failed ? 1 : 0)
'''

with tempfile.TemporaryDirectory(prefix='horos-3d-fullscreen-level-') as folder:
    folder = Path(folder)
    (folder / 'StandIns.h').write_text(HEADER)
    (folder / 'StandIns.swift').write_text(STAND_INS)
    (folder / 'main.swift').write_text(MAIN)
    for name in ('Window3DController+FullScreen.swift', 'NSFullScreenWindow.swift'):
        (folder / name).write_text(read(name), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-import-objc-header', str(folder / 'StandIns.h'),
                            *map(str, sorted(folder.glob('*.swift'))), '-o', str(folder / 'check')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the harness does not build:\n' + '\n'.join(l for l in built.stderr.splitlines() if 'error' in l)[:4000])
    run = subprocess.run([str(folder / 'check')], capture_output=True, text=True, timeout=60)
    if run.returncode:
        failures.append((run.stdout + run.stderr).strip())
if failures:
    print('\n'.join(f if f.startswith('FAIL') else 'FAIL: ' + f for f in failures))
    sys.exit(1)
print('PASS: the full screen of a 3D window is above everything only while it has the focus, on one desktop')
