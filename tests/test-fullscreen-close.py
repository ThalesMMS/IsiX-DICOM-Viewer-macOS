#!/usr/bin/env python3
"""Close Window belongs to the original 2D window while its image fills the screen."""
from pathlib import Path
import subprocess
import tempfile

import harness_defaults
import private_tmpdir  # noqa: F401

source = Path(__file__).resolve().parents[1] / 'Horos/Sources/NSFullScreenWindow.swift'
code = harness_defaults.SWIFT + r'''
import AppKit

final class ViewerController: NSObject, NSWindowDelegate {
    var horos_FullScreenWindow: NSWindow?
    var horos_StartingWindow: NSWindow?
    var requests = 0
    var acceptsClose = false
    var closed: [NSWindow] = []

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        precondition(sender === horos_StartingWindow)
        requests += 1
        return acceptsClose
    }

    func windowWillClose(_ notification: Notification) {
        closed.append(notification.object as! NSWindow)
    }
}

_ = NSApplication.shared
let frame = NSRect(x: 0, y: 0, width: 400, height: 300)
let original = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
let image = NSFullScreenWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
let viewer = ViewerController()
let close = NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
original.isReleasedWhenClosed = false
image.isReleasedWhenClosed = false
original.delegate = viewer
precondition(!image.validateMenuItem(close), "ordinary borderless window")
image.delegate = viewer
viewer.horos_StartingWindow = original
precondition(!image.validateMenuItem(close), "unrelated window")
viewer.horos_FullScreenWindow = image
precondition(original.validateMenuItem(close) && image.validateMenuItem(close), "active 2D viewer")
original.standardWindowButton(.closeButton)?.isEnabled = false
precondition(!image.validateMenuItem(close), "disabled original button")
original.standardWindowButton(.closeButton)?.isEnabled = true
image.performClose(close)
precondition(viewer.requests == 1 && viewer.closed.isEmpty, "delegate refused the close")
viewer.acceptsClose = true
image.performClose(close)
precondition(viewer.requests == 2 && viewer.closed == [original], "only the original must close")
print("PASS: full screen forwards 2D close validation and respects the original delegate")
'''

with tempfile.TemporaryDirectory(prefix='viewer-fullscreen-close-') as directory:
    main = Path(directory) / 'main.swift'
    main.write_text(code)
    program = main.parent / 'test'
    subprocess.run(['xcrun', 'swiftc', str(source), str(main), '-o', str(program)], check=True, timeout=300)
    subprocess.run([str(program)], check=True, timeout=60)
