#!/usr/bin/env python3
"""A point of the 8-bit CLUT editor dragged past another one keeps its colour.

The editor keeps the positions of its points and their colours in two lists,
paired by index. A drag sorted the positions alone: past a neighbour, the two
points swapped colours, in the editor and in the CLUT saved from it. On the
very position of the neighbour, the drag went on with the neighbour.

The real view (ColorTransferView.swift) is compiled with the rule that says
where a moved point goes (ColourTablePoints.swift, IsiXImaging) and driven by
mouse events in a window that is never shown. It is checked that:

* a yellow point dragged from 150 to 80, through 100 where a red one is, ends
  at 80 yellow, with the red one still at 100, and the CLUT has those colours;
* a point left on its neighbour goes on, or back, with its own colour, from
  either side;
* a drag that crosses no point, a new point and one dragged out of the editor
  do what they did.

    python3 tests/test-clut-editor-drag.py [<git revision>]
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
VIEW = 'Horos/Sources/ColorTransferView.swift'
RULE = ROOT / 'Modules/IsiXImaging/Sources/ViewerPipeline/ColourTablePoints.swift'

DRIVER = r'''
import AppKit

extension Notification.Name { static let OsirixCLUTChanged = Notification.Name("clut") }

var failures = 0
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failures += 1 } }

let names: [[Float]: String] = [[0, 0, 0]: "black", [1, 0, 0]: "red", [1, 1, 0]: "yellow", [1, 1, 1]: "white"]

@MainActor final class Editor {
    let view = ColorTransferView(frame: NSRect(x: 0, y: 0, width: 512, height: 40))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 512, height: 40), styleMask: .borderless, backing: .buffered, defer: true)

    init() {
        window.isReleasedWhenClosed = false
        window.contentView!.addSubview(view)
        view.getPoints()!.addObjects(from: [0, 100, 150, 255].map { NSNumber(value: $0) })
        view.getColors()!.addObjects(from: [[0, 0, 0], [1, 0, 0], [1, 1, 0], [1, 1, 1]].map { $0.map { NSNumber(value: Float($0)) } as NSArray })
    }

    private func event(_ type: NSEvent.EventType, _ position: Int, y: Double) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: Double(position * 2), y: y), modifierFlags: [], timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func press(_ position: Int) { view.mouseDown(with: event(.leftMouseDown, position, y: 20)) }
    func drag(_ positions: Int..., y: Double = 20) { positions.forEach { view.mouseDragged(with: event(.leftMouseDragged, $0, y: y)) } }

    /// The points as the presets keep them, "position colour".
    var points: [String] {
        zip(view.getPoints()!, view.getColors()!).map { point, colour in
            "\((point as! NSNumber).intValue) \(names[(colour as! [NSNumber]).map(\.floatValue)] ?? "?")"
        }
    }

    func expect(_ expected: [String], _ what: String) {
        check(points == expected && view.getPoints()!.count == view.getColors()!.count, "\(what): \(points), expected \(expected)")
        // Between its ends the CLUT has at each point the colour of that point.
        var red = [UInt8](repeating: 0, count: 256), green = red, blue = red
        view.convertCLUT(&red, &green, &blue)
        for (point, colour) in zip(view.getPoints()!, view.getColors()!) {
            let at = (point as! NSNumber).intValue, colour = (colour as! [NSNumber]).map { UInt8(255 * $0.floatValue) }
            // Two points on one position: the last of them is the one the CLUT goes on from.
            guard view.getPoints()!.filter({ ($0 as! NSNumber).intValue == at }).count == 1 else { continue }
            check([red[at], green[at], blue[at]] == colour, "\(what): the CLUT at \(at) is \([red[at], green[at], blue[at]]), expected \(colour)")
        }
    }
}

@MainActor func run() {
    var editor = Editor()
    editor.press(150)
    editor.drag(140, 101)
    editor.expect(["0 black", "100 red", "101 yellow", "255 white"], "yellow dragged up to red")
    editor.drag(100, 80)
    editor.expect(["0 black", "80 yellow", "100 red", "255 white"], "yellow dragged past red")
    editor.drag(100, 120)
    editor.expect(["0 black", "100 red", "120 yellow", "255 white"], "yellow dragged back")

    editor = Editor()
    editor.press(150)
    editor.drag(100, 100, 130)
    editor.expect(["0 black", "100 red", "130 yellow", "255 white"], "yellow left on red, then moved back")

    editor = Editor()
    editor.press(100)
    editor.drag(150, 130)
    editor.expect(["0 black", "130 red", "150 yellow", "255 white"], "red left on yellow, then moved back")
    editor.drag(150, 200)
    editor.expect(["0 black", "150 yellow", "200 red", "255 white"], "red left on yellow, then moved on")

    editor = Editor()
    editor.press(100)
    editor.drag(60)
    editor.expect(["0 black", "60 red", "150 yellow", "255 white"], "a drag that crosses no point")
    editor.press(200)
    check(editor.view.getPoints()!.map { ($0 as! NSNumber).intValue } == [0, 60, 150, 200, 255] && editor.view.getColors()!.count == 5, "a new point")
    editor.drag(200, y: 60)
    editor.expect(["0 black", "60 red", "150 yellow", "255 white"], "a point dragged out")
    editor.drag(90)
    editor.expect(["0 black", "60 red", "150 yellow", "255 white"], "a drag with no point selected")
}

MainActor.assumeIsolated { run() }
exit(failures == 0 ? 0 : 1)
'''


def main():
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return 2
    if len(sys.argv) > 1:
        view = subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{sys.argv[1]}:{VIEW}']).decode('utf-8')
    else:
        view = (ROOT / VIEW).read_text(encoding='utf-8')
    with tempfile.TemporaryDirectory(prefix='horos-clut-editor-') as directory:
        work = Path(directory)
        (work / 'view.swift').write_text(view.replace('import IsiXImaging\n', ''), encoding='utf-8')
        (work / 'main.swift').write_text(DRIVER, encoding='utf-8')
        if subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', str(RULE), str(work / 'view.swift'), str(work / 'main.swift'),
                           '-o', str(work / 'check')], timeout=300).returncode:
            print('FAIL: the CLUT editor does not build with the driver')
            return 1
        if subprocess.run([str(work / 'check')], timeout=60).returncode:
            return 1
    print('PASS: a point of the CLUT editor keeps its colour past the others')
    return 0


if __name__ == '__main__':
    sys.exit(main())
