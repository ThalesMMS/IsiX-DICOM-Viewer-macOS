#!/usr/bin/env python3
"""The X-Y plot of a line lets go of its ROI as soon as that ROI is removed.

PlotWindow does not retain its ROI, and compares it with the one each
notification names. On the ROI's removal it closed its window and kept the
pointer, and it kept its observers until the pool drained: another ROI
announced in the same event was compared with freed memory, and the application
stopped. Undo, Delete All ROIs and the Delete key all remove one ROI and
announce another in one event.

This compiles the real PlotWindow.swift and PlotView.swift with doubles of ROI
and DCMPix and a window made in code in place of the nib, and runs, each in a
process of its own with freed memory overwritten:

- undo: every ROI is announced as removed, the list is emptied, and the ROIs
  restored are announced;
- delete all, with ROIs on two slices, and delete with two ROIs selected: each
  ROI is announced and removed in turn, the plot's first;
- delete of the plot's ROI alone;
- the plot closed by the user, and its ROI removed in the same event;
- a closed plot still held by someone: it holds no ROI, its view neither, and
  no notification reaches it.

`<git revision>` as an optional argument reads the two sources from that
revision, the negative control: one that has the same measures of the ROI.
"""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode()
    return (root / path).read_text()


helpers = re.findall(r'^(?:func (?:roiChartLong|roiChartInt|roiChartTextAttributes)\(|enum MeasuredChartText |extension QuantitativeSamples ).*?^\}\n',
                     read('Horos/Sources/HistoView.swift'), re.M | re.S)
if len(helpers) != 5:
    print('FAIL: the chart helpers of HistoView.swift are not where they were')
    sys.exit(1)

DOUBLES = '''import AppKit
import IsiXImaging
import IsiXROI

public final class DCMPix: NSObject {
    var fullwl: Float = 40
    var fullww: Float = 400
    var wl: Float = 40
    var ww: Float = 400
}

public final class ROI: NSObject {
    static var alive = 0
    var name: String? = "Length"
    var mousePosMeasure: Float = 0
    var curView: NSView?
    var pix: DCMPix? = DCMPix()
    var reads = 0
    override init() { super.init(); ROI.alive += 1 }
    deinit { ROI.alive -= 1 }
    struct Samples { let values: [Float], quantitative: QuantitativeSamples? }
    func measuredValues() -> Samples? {
        reads += 1
        return Samples(values: (0..<10).map(Float.init), quantitative: nil)
    }
}

extension NSNotification.Name {
    static let OsirixRemoveROI = NSNotification.Name("removeROI")
    static let OsirixROIChange = NSNotification.Name("roiChange")
    static let OsirixChangeWLWW = NSNotification.Name("changeWLWW")
    static let OsirixRecomputeROI = NSNotification.Name("recomputeROI")
}

/// Keeps no frame in the preferences of this Mac.
final class ProbeWindow: NSWindow {
    override func setFrameAutosaveName(_ name: NSWindow.FrameAutosaveName) -> Bool { true }
}

extension NSWindowController {
    /// The nib: a window whose delegate is the controller, with the plot in it.
    func loadWindowReadingCatalog() -> Bool {
        let made = ProbeWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        made.isReleasedWhenClosed = false
        made.setValue(self, forKey: "delegate")
        let plot = PlotView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        made.contentView!.addSubview(plot)
        (self as! PlotWindow).plot = plot
        window = made
        return true
    }
}

'''

MAIN = '''import AppKit

_ = NSApplication.shared
let nc = NotificationCenter.default
func removed(_ roi: ROI) { nc.post(name: .OsirixRemoveROI, object: roi) }
func changed(_ roi: ROI) { nc.post(name: .OsirixROIChange, object: roi) }

weak var controller: PlotWindow?
var slices: [[ROI]] = [[ROI()], [ROI()]]

/// As -plot: of the ROI window: the controller owns itself until it closes.
func openPlot() {
    autoreleasepool {
        let made = PlotWindow(roi: slices[0][0])
        _ = Unmanaged.passRetained(made)
        controller = made
    }
}

let scenario = CommandLine.arguments[1]
if scenario == "selected" { slices = [[ROI(), ROI()]] }
if scenario == "alone" { slices = [[ROI()]] }
openPlot()
precondition(controller?.curROI() === slices[0][0], "the plot is not of its ROI")

if scenario == "held" {
    let roi = slices[0][0]
    let held = controller!
    let view = held.plot!
    autoreleasepool { held.window!.close() }
    precondition(held.closing, "the window did not close")
    let reads = roi.reads
    changed(roi)
    nc.post(name: .OsirixRecomputeROI, object: nil)
    nc.post(name: .OsirixChangeWLWW, object: roi.pix)
    precondition(roi.reads == reads, "a closed plot answers a notification")
    precondition(held.curROI() == nil, "a closed plot holds its ROI")
    let up = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                eventNumber: 0, clickCount: 1, pressure: 0)!
    roi.mousePosMeasure = 5
    view.mouseUp(with: up)
    precondition(roi.mousePosMeasure == 5, "the view of a closed plot holds its ROI")
    print("done")
    exit(0)
}

// One event: the pool, and the controller with it, goes at its end.
autoreleasepool {
    switch scenario {
    case "undo":
        for index in slices.indices {
            for roi in slices[index] { removed(roi) }
            slices[index].removeAll()
        }
        slices[0] = [ROI()]
        changed(slices[0][0])
    case "closed":
        controller!.window!.close()
        removed(slices[0][0])
        slices[0].removeFirst()
        changed(slices[1][0])
        nc.post(name: .OsirixRecomputeROI, object: nil)
    default:
        for index in slices.indices {
            while !slices[index].isEmpty {
                removed(slices[index][0])
                slices[index].removeFirst()
            }
        }
    }
}
precondition(controller == nil, "the plot of a removed ROI stays open")
precondition(ROI.alive == slices.joined().count, "a removed ROI is retained")
print("done")
'''

SCENARIOS = {
    'undo': 'undo that restores a ROI',
    'all': 'Delete All ROIs with ROIs on two slices',
    'selected': 'delete of two selected ROIs',
    'alone': 'delete of the ROI of the plot alone',
    'closed': 'the plot closed, and its ROI removed in the same event',
    'held': 'a closed plot',
}

failures = []
with tempfile.TemporaryDirectory(prefix='horos-plot-window-') as directory:
    directory = Path(directory)
    (directory / 'PlotWindow.swift').write_text(read('Horos/Sources/PlotWindow.swift'))
    (directory / 'PlotView.swift').write_text(read('Horos/Sources/PlotView.swift'))
    (directory / 'Doubles.swift').write_text(DOUBLES + '\n'.join(helpers))
    (directory / 'main.swift').write_text(MAIN)
    binary = directory / 'plot'
    flags = []
    for module in ('IsiXImaging', 'IsiXROI'):
        flags += [flag for flag in isix_modules.module_flags(module, directory / 'modules') if flag not in flags]
    built = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-suppress-warnings',
                            *(str(directory / name) for name in ('main.swift', 'Doubles.swift', 'PlotWindow.swift', 'PlotView.swift')),
                            *flags, '-o', str(binary)], capture_output=True, text=True)
    if built.returncode:
        print('FAIL: the probe did not compile\n' + built.stderr[-3000:])
        sys.exit(1)
    for scenario, description in SCENARIOS.items():
        ran = subprocess.run([str(binary), scenario], capture_output=True, text=True, timeout=60,
                             env={**os.environ, 'MallocScribble': '1'})
        if ran.returncode or 'done' not in ran.stdout:
            reason = next((line for line in ran.stderr.splitlines() if 'Fatal error' in line), '')
            failures.append(f'{description}: ended with status {ran.returncode} {reason}'.rstrip())

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print(f'PASS: {len(SCENARIOS)} ways of removing the ROI of a plot or closing it: the window closes and holds no ROI')
