#!/usr/bin/env python3
"""A divided viewer does not measure a still ROI again at every frame.

Each view of a divided viewer draws the ROIs of its own image. A ROI shown on
every image of the series is one object that all the views draw, so its values
are forgotten before each of them measures it on its image. That was done to
every ROI of a divided viewer: the one on a radiograph was measured again at
each frame, its median included, while only the window changed.

This compiles the drawing's own loop over the ROIs, out of DCMView's drawing,
with doubles for the view and the ROI that count the measurements:
- an ordinary ROI is measured once however many frames its view draws, and
  again when it is changed;
- a ROI on every image shows in each view the value of its image, at every
  frame, and so does one object a plug-in lists on two images without the flag;
- a ROI whose image shows a slab of another thickness, or is made colour, is
  measured again in every view: only the one the user works in is told of that;
- in a viewer that is not divided nothing is forgotten.

`<git revision>` as an optional argument reads the drawing from that revision,
the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
DRAWING = 'Horos/Sources/DCMView+Drawing.swift'
text = (subprocess.check_output(['git', '-C', str(root), 'show', f'{sys.argv[1]}:{DRAWING}']).decode('utf-8') if len(sys.argv) > 1
        else (root / DRAWING).read_text(encoding='utf-8'))
opening = 'if drawROI && AnnotationLevel.shows(.rois, level: annotations) {\n'
if text.count(opening) != 1:
    raise SystemExit('FAIL: the drawing of the ROIs is not where it was')
loop = text[text.index(opening) + len(opening):]
end = loop.find('self.drawPendingLength()')
if end < 0 or 'r.draw(' not in loop[:end]:
    raise SystemExit('FAIL: the loop over the ROIs is not where it was')
loop = loop[:end]
# What a ROI was drawn on last is what the loop asks for: drawing sets it.
drawing = (root / 'Horos/Sources/ROIGroupMeasurements.swift').read_text(encoding='utf-8')
if 'drawnImage = ROIDrawnImage(image)\n' not in drawing:
    raise SystemExit('FAIL: drawing a ROI no longer notes the image')
start = drawing.index('struct ROIDrawnImage: Equatable {')
drawn_image = drawing[start:drawing.index('\n}\n', start) + 3]

driver = r'''
import Foundation

DRAWN_IMAGE
final class DCMPix {
    var value: Float
    var horos_fImage: UnsafeMutablePointer<Float>!, horos_isRGB = false
    var stack: Int16 = 1, stackMode: Int16 = 0, stackDirection: Int16 = 0
    init(_ value: Float) { self.value = value }
}
final class ViewerController {}
final class ROICanvas { nonisolated(unsafe) static var current: ROICanvas?; func resetFrameState() {} }

final class ROI: NSObject {
    var isAliased = false
    var curView: DCMView!
    var drawnImage: ROIDrawnImage?
    var total: Float = -1, measured = 0
    var shown: [ObjectIdentifier: Float] = [:]
    func recompute() { total = -1 }
    func draw(_ scale: Float, in view: DCMView, viewer: ViewerController?) {
        curView = view
        drawnImage = ROIDrawnImage(view.curDCM)
        if total == -1 { total = view.curDCM!.value; measured += 1 }
        shown[ObjectIdentifier(view)] = total
    }
}

final class DCMView {
    let curDCM: DCMPix?
    let horos_imageColumns: Int, horos_imageRows: Int, horos_scaleValue: Float = 1
    var horos_rectArray: NSMutableArray?, horos_curRoiList: NSMutableArray?
    init(_ value: Float, columns: Int, rows: Int, _ rois: [ROI]) {
        (curDCM, horos_imageColumns, horos_imageRows) = (DCMPix(value), columns, rows)
        horos_curRoiList = NSMutableArray(array: rois)
    }
    func draw() {
        let is2DViewer = true, viewer: ViewerController? = nil
LOOP
    }
}

var failed = false
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); failed = true } }

for (columns, rows) in [(2, 1), (1, 2), (3, 2)] {
    let still = ROI(), everywhere = ROI(), listedTwice = ROI()
    everywhere.isAliased = true
    let views = [DCMView(10, columns: columns, rows: rows, [still, everywhere, listedTwice]),
                 DCMView(20, columns: columns, rows: rows, [everywhere, listedTwice])]
    for frame in 1...5 {
        views.forEach { $0.draw() }
        for (roi, name) in [(everywhere, "a ROI on every image"), (listedTwice, "a ROI listed on two images")] {
            check(views.map { roi.shown[ObjectIdentifier($0)] } == [10, 20], "\(name) shows the values of its images, frame \(frame)")
        }
    }
    check(still.measured == 1, "\(columns) x \(rows): a still ROI is measured \(still.measured) times in 5 frames")
    still.recompute()
    views[0].draw()
    check(still.measured == 2, "a changed ROI is measured again")
    // The slab gets thicker, then the image is made colour: no view tells its ROIs.
    let changes: [(String, (DCMPix) -> Void)] = [("a slab of 5", { $0.stack = 5; $0.stackMode = 1 }), ("a slab of 6", { $0.stack = 6 }),
                                                 ("a colour image", { $0.horos_isRGB = true })]
    for (index, (name, change)) in changes.enumerated() {
        change(views[0].curDCM!)
        views[0].curDCM!.value += 1
        for _ in 0..<3 { views[0].draw() }
        check(still.shown[ObjectIdentifier(views[0])] == Float(11 + index) && still.measured == 3 + index, "\(name) is measured once")
    }
}
let alone = ROI(), whole = DCMView(30, columns: 1, rows: 1, [alone])
for _ in 0..<5 { whole.draw() }
check(alone.measured == 1 && alone.shown[ObjectIdentifier(whole)] == 30, "a viewer that is not divided measures once")
if failed { exit(1) }
print("PASS: a still ROI is measured once in a divided viewer, again when its slab or its colours change, and one on several images on each of them")
'''.replace('DRAWN_IMAGE', drawn_image).replace('LOOP', loop)

with tempfile.TemporaryDirectory(prefix='horos-divided-rois-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(driver)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'), '-o', str(folder / 'probe')],
                           capture_output=True, text=True, timeout=300)
    if built.returncode:
        raise SystemExit('FAIL: the loop over the ROIs does not compile\n' + built.stderr[-3000:])
    ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
print((ran.stdout + ran.stderr).strip())
sys.exit(1 if ran.returncode else 0)
