#!/usr/bin/env python3
"""Burn opens a new window once the former one closed, and one at a time.

The window of a burn closes when the burn ends, and lets its files go. AppKit
lists it among the windows of the application for as long as something holds
it: Burn took it for a session under way, said so and brought it back, and
every burn made in it failed for want of files.

- With the former window closed, Burn opens one with the files selected now.
- With a window open, burning or not, minimized too, Burn says so and shows it.

-burnDICOM: is compiled as it is, with the state of the window it asks for.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]


def read(name):
    path = f'Horos/Sources/{name}.swift'
    if len(sys.argv) > 1:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{sys.argv[1]}:{path}']).decode()
    return (root / path).read_text()


def method(text, start):
    at = text.index(start)
    return text[at:text.index('\n    }\n', at)] + '\n    }\n'


burner = read('BurnerWindowController')
if '        windowWillClose = true\n' not in method(burner, '    @objc(windowWillClose:)'):
    print('FAIL: a burn window that closes does not say that it is closed')
    sys.exit(1)
state = ''.join(line + '\n' for line in burner.splitlines() if 'var isOpen: Bool' in line)
burn = method(read('BrowserController+DICOMExport'), '    @objc(burnDICOM:)')

SOURCE = r'''
import AppKit

final class BurnerWindowController: NSWindowController {
    var windowWillClose = false
    let files: [String]
    var shown = 0
STATE
    init(files: [String], managedObjects: [Any]) {
        self.files = files
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 80, height: 40), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        super.init(window: window)
    }
    required init?(coder: NSCoder) { nil }
    override func showWindow(_ sender: Any?) { shown += 1; window?.orderFront(nil) }
    /// What the end of a burn does to the window.
    func finish() { windowWillClose = true; window?.close() }
}
@MainActor enum HorosAlertPanel {
    static var told = 0
    static func runInformational(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) -> Int { told += 1; return 1 }
}
var selected: [String] = []
@MainActor struct SelectedFiles {
    let paths = selected, objects: [Any] = []
    init(of browser: BrowserController, thumbnails: Bool, onlyImages: Bool) {}
}
@MainActor final class BrowserController: NSObject {
    let window: NSWindow? = nil, horos_oMatrix: NSResponder? = NSResponder()
    func isThumbnailMenuItem(_ sender: Any?) -> Bool { false }
BURN
}

@MainActor func run() {
    var failed = false
    func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL: " + message); failed = true } }
    func burners() -> [BurnerWindowController] { NSApp.windows.compactMap { $0.windowController as? BurnerWindowController } }
    let browser = BrowserController()
    selected = ["one"]
    browser.burnDICOM(nil)
    guard let first = burners().first else { print("FAIL: no window"); exit(1) }
    check(first.files == ["one"] && first.shown == 1 && HorosAlertPanel.told == 0, "the first burn does not open a window")
    selected = ["two"]
    browser.burnDICOM(nil)
    check(burners().count == 1 && HorosAlertPanel.told == 1, "a burn window that is open does not keep another from opening")
    first.finish()
    check(burners().contains { $0 === first }, "AppKit no longer lists the closed window: the test proves nothing")
    browser.burnDICOM(nil)
    check(HorosAlertPanel.told == 1 && first.window?.isVisible == false, "the window of a burn that ended comes back")
    let second = burners().first { $0 !== first }
    check(second?.files == ["two"], "the next burn does not open a window with what is selected: \(second?.files ?? [])")
    browser.burnDICOM(nil)
    check(burners().count == (second == nil ? 1 : 2) && HorosAlertPanel.told == 2, "the second window does not keep a third from opening")
    exit(failed ? 1 : 0)
}
NSApplication.shared.setActivationPolicy(.accessory)
run()
'''

with tempfile.TemporaryDirectory(prefix='isix-burn-window-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(SOURCE.replace('STATE\n', state).replace('BURN\n', burn))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', str(folder / 'main.swift'), '-o', str(folder / 'burn')],
                           capture_output=True, text=True)
    if built.returncode:
        print('\n'.join(line for line in built.stderr.splitlines() if 'error:' in line) or built.stderr[-4000:])
        print('FAIL: the command does not compile')
        sys.exit(1)
    run = subprocess.run([str(folder / 'burn')], capture_output=True, text=True, timeout=60)
print(run.stdout, end='')
if run.returncode:
    print(run.stderr[-2000:])
    sys.exit(1)
print('PASS: a burn window that closed gives way to a new one, and one that is open keeps another from opening')
