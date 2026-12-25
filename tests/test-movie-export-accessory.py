#!/usr/bin/env python3
"""The accessory view of the movie's save panel, with its actual nib and class.

QuicktimeExport.swift is compiled as it stands (quicktime_export_probe.py) and
loads QuicktimeExport.xib as the application does. Checked:

- the view has a size that clips none of its controls;
- the slider and the label follow exportFrameRate, and a move of the slider
  changes the rate of the movie, also when one exporter makes a second movie;
  a rate that is not confirmed is not saved;
- an exporter goes when its caller drops it, used or not, and lets go of the
  object that draws the frames: the nib binds the slider and the label to the
  exporter that keeps them, and both, with the 3D window and its volume, stayed
  until the application quit.

    python3 tests/test-movie-export-accessory.py [<git revision>]
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import subprocess
import sys
import tempfile

import quicktime_export_probe

MAIN = r'''
import AppKit

/// What draws the frames: a 3D window, for the exporter.
final class Target: NSObject {
    @objc(imageForFrame:maxFrame:) func image(_ frame: NSNumber, _ count: NSNumber) -> NSImage {
        NSImage(size: NSSize(width: 640, height: 480), flipped: false) { NSColor.gray.setFill(); $0.fill(); return true }
    }
}

@main @MainActor struct Test {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL: " + message); failed = true } }

    static func exporter(_ target: Target) -> QuicktimeExport { QuicktimeExport(selector: target, #selector(Target.image(_:_:)), 2) }

    /// Moves the slider as the user does: its value, then its action, which the binding takes.
    static func move(_ slider: NSSlider, to value: Int) {
        slider.integerValue = value
        slider.sendAction(slider.action, to: slider.target)
    }

    static func accessory() {
        let export = exporter(Target()), view = export.view!
        let size = view.fittingSize
        check(size.height >= 50, "the accessory has no vertical fitting size")
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView!.addSubview(view)
        view.setFrameSize(size)
        view.layoutSubtreeIfNeeded()
        for control in view.subviews {
            check(control.frame.minY >= -1 && control.frame.maxY <= size.height + 1, "the accessory clips \(control) vertically")
        }
        let slider = view.subviews.compactMap { $0 as? NSSlider }.first!
        check(export.rateSlider === slider, "the slider is not connected to its outlet")
        let preferences = PreferencesSource.process.preferences
        for (use, moved) in [("first", 4), ("second", 22)] {
            for rate in [10, 15, 2] {
                export.exportFrameRate = rate
                check(slider.integerValue == rate, "\(use) movie: the slider is at \(slider.integerValue), not \(rate)")
                check(export.rateValue.stringValue == "\(rate) im/s", "\(use) movie: the label says \(export.rateValue.stringValue), not \(rate) im/s")
            }
            check(preferences[ApplicationPreferences.quicktimeExportRateValue] == 10, "a rate not confirmed is saved")
            move(slider, to: moved)
            check(export.exportFrameRate == moved && export.rateValue.stringValue == "\(moved) im/s",
                  "\(use) movie: the slider moved to \(moved) gives \(export.exportFrameRate) and \(export.rateValue.stringValue)")
            check(export.createMovieQTKit(false, true, "movie", moved) != nil, "\(use) movie: not written")
        }
    }

    static func release() {
        for used in [false, true] {
            weak var export: QuicktimeExport?, target: Target?
            autoreleasepool {
                let drawing = Target(), made = exporter(drawing)
                (export, target) = (made, drawing)
                if used { check(made.createMovieQTKit(false, true, "movie", 5) != nil, "the movie is not written") }
            }
            // What the controls left for the next turn of the run loop.
            autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.2)) }
            check(export == nil, "an exporter \(used ? "used" : "not used") stays after its caller dropped it")
            check(target == nil, "what draws the frames stays after the exporter, \(used ? "used" : "not used")")
        }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        release()
        accessory()
        if failed { exit(1) }
    }
}
'''

with tempfile.TemporaryDirectory(prefix='isix-movie-accessory-') as folder:
    probe = quicktime_export_probe.build(folder, MAIN, sys.argv[1] if len(sys.argv) > 1 else None, language='en')
    run = subprocess.run([str(probe)], capture_output=True, text=True, timeout=120)
    print(run.stdout, end='')
    if run.returncode:
        sys.exit(run.stderr[-1500:] or 1)
print('PASS: the accessory view fits its controls, sets the rate of the movie and goes with its exporter')
