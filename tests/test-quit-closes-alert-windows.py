#!/usr/bin/env python3
"""Quitting closes every window without releasing the ones AppKit owns.

On macOS 27 an alert that was on screen has a second window, drawn
behind it, which the frame of the alert owns. The application lists it among
its windows while anything keeps the alert, marked as released when closed.
The last step of quitting closes them all: that window lost a reference nobody
had given, and when the alert was freed later in the quit its frame released
the window again, already deallocated (EXC_BAD_ACCESS in objc_release under
-[NSThemeFrame dealloc]).

The last step is taken from ApplicationLifecycle.swift and run in a process of
its own, with an alert that was shown, answered and kept, and freed after it.
The same program with the plain close of every window is the control: where
AppKit has that second window, it must crash.
"""
from pathlib import Path
import signal
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/ApplicationLifecycle.swift').read_text(encoding='utf-8')


def body(signature):
    start = source.index(signature)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += {'{': 1, '}': -1}.get(source[end], 0)
        end += 1
    return source[opening + 1:end - 1]


step = body('private func endQuitting()')
loop = step[:step.index('processGraph.preferences.synchronize()')]
assert 'NSApp.windows' in loop and 'window.close()' in loop, 'the last step no longer closes the windows'
plain = 'for window in NSApp.windows { window.close() }'

program = r'''
import AppKit

/// A window of the application that has a controller keeps its own setting.
@MainActor func closeWindows() {
    CLOSE
}

@MainActor func quit() {
    let owned = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
    owned.isReleasedWhenClosed = false
    let controller = NSWindowController(window: owned)
    weak var frame: NSView?
    autoreleasepool {
        var alert: NSAlert? = NSAlert()
        alert?.messageText = "Quit test"
        alert?.addButton(withTitle: "OK")
        let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.stopModal() }
        }
        RunLoop.current.add(timer, forMode: .modalPanel)
        _ = alert?.runModal()
        frame = alert?.window.contentView?.superview
        let companions = NSApp.windows.filter { $0 !== owned && $0 !== alert?.window }
        print("companions", companions.filter { $0.isReleasedWhenClosed }.count)
        fflush(stdout)
        autoreleasepool { closeWindows() }
        alert = nil
    }
    precondition(frame == nil, "the frame of the alert outlived the quit: nothing was exercised")
    precondition(controller.window === owned)
    print("survived")
}

NSApplication.shared.setActivationPolicy(.accessory)
MainActor.assumeIsolated { quit() }
'''

with tempfile.TemporaryDirectory(prefix='isix-quit-windows-') as folder:
    folder = Path(folder)

    def run(name, close):
        file = folder / f'{name}.swift'
        file.write_text(program.replace('CLOSE', close), encoding='utf-8')
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(file), '-o', str(folder / name)], check=True, timeout=180)
        return subprocess.run([str(folder / name)], capture_output=True, text=True, timeout=30)

    fixed, control = run('fixed', loop), run('control', plain)

if fixed.returncode or 'survived' not in fixed.stdout:
    sys.exit(f'FAIL: closing the windows at the quit ended with {fixed.returncode}\n{fixed.stdout}{fixed.stderr}')
if 'companions 0' in control.stdout:
    print('PASS: the windows closed; this macOS gives an alert no second window, so the control has nothing to show')
elif control.returncode not in (-signal.SIGSEGV, -signal.SIGBUS, -signal.SIGTRAP, -signal.SIGABRT):
    sys.exit(f'FAIL: the plain close did not crash ({control.returncode}): the test exercises nothing\n{control.stdout}{control.stderr}')
else:
    print('PASS: an alert kept until the quit is freed after its windows closed; the plain close of every window crashes')
