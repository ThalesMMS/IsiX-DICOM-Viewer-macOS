#!/usr/bin/env python3
"""A text pasted on another series goes to the same place of the patient as the arrow pasted with it.

A ROI that has its image and is given the spacing and the origin of another one
(a paste between series) moves to the same place of the patient, unless it
would then be off the image: it stays on its pixels. A text has no points, only
the origin of its rectangle, and was always taken for one that is off: the
legend stayed on the pixels of the series it came from, away from its arrow.

The real methods of ROI+Brush.swift and ROI+Interaction.swift run over a
stand-in that keeps a ROI's points, rectangle, spacing and origin, with
IsiXROI's geometry and the application's MyPoint:
- a text and an arrow pasted between origins and spacings that differ keep
  their distance in millimetres, and each its place in the patient;
- a text, and an arrow, that would be off the image stay on their pixels;
- the arrow with one end on the image follows, as it did.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from isix_modules import module_flags  # noqa: E402

SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'


def member(name, signature):
    """A Swift member of `name`, from its signature to the brace that closes it."""
    text = (SOURCES / name).read_text(encoding='utf-8')
    assert text.count(signature) == 1, signature
    at = text.index(signature)
    return text[at:text.index('\n    }\n', at) + 7]


STAND_IN = r'''
import Cocoa
import IsiXROI

enum ToolMode { case tOval, tText, t2DPoint, tROI, tDynAngle, tAxis, tCPolygon, tOPolygon, tMesure, tArrow, tAngle, tPencil, tLayerROI, tTAGT, tPlain }
let ROI_selected = 1

struct DCMPix {
    var pwidth = 512, pheight = 512
    var originIsFirstPixelCentre = true
}

final class ROI: NSObject {
    let _type: ToolMode
    var _points = NSMutableArray(), _rect = NSRect.zero, _pix: DCMPix?, viewImage: DCMPix?
    var _pixelSpacingX: Double, _pixelSpacingY: Double, _imageOrigin: NSPoint
    var mode = 0, _locked = false, rtotal = 0.0, Brtotal = 0.0
    var mask = ROIBrushMask(), brushReference: ROIBrushReference?

    init(_ type: ToolMode, spacing: Double, origin: NSPoint, on pix: DCMPix) {
        (_type, _pixelSpacingX, _pixelSpacingY, _imageOrigin, _pix) = (type, spacing, spacing, origin, pix)
    }
    /// What a text and an arrow answer: a text has none.
    var points: NSMutableArray! { _points }
    func myPoint(_ index: Int) -> MyPoint { _points[index] as! MyPoint }
    func postChange(_ userInfo: [AnyHashable: Any]? = nil) {}
    func forgetStatistics() {}
    func textureBufferHasChanged() {}

METHODS
}
'''

DRIVER = r'''
import Cocoa

var failures = 0
func check(_ condition: Bool, _ what: String) { if !condition { failures += 1; print("FAIL: " + what) } }

let axial = DCMPix()
/// Where the ROI is in the patient, in mm: the origin is the centre of the first pixel.
func place(_ roi: ROI) -> [NSPoint] {
    let pixels = roi._type == .tText ? [roi._rect.origin] : roi._points.map { ($0 as! MyPoint).point }
    return pixels.map { NSPoint(x: roi._imageOrigin.x + ($0.x - 0.5) * roi._pixelSpacingX, y: roi._imageOrigin.y + ($0.y - 0.5) * roi._pixelSpacingY) }
}
func near(_ a: [NSPoint], _ b: [NSPoint]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 1e-3 } }
func text(_ x: Double, _ y: Double) -> ROI {
    let roi = ROI(.tText, spacing: 0.5, origin: NSPoint(x: -100, y: -80), on: axial)
    roi._rect = NSRect(x: x, y: y, width: 40, height: 12)
    return roi
}
func arrow(_ tip: NSPoint, _ tail: NSPoint) -> ROI {
    let roi = ROI(.tArrow, spacing: 0.5, origin: NSPoint(x: -100, y: -80), on: axial)
    roi._points = [MyPoint(point: tip), MyPoint(point: tail)]
    return roi
}
/// What a paste calls, on an image of another origin and spacing.
func paste(_ roi: ROI, spacing: Float = 0.5, origin: NSPoint) { roi.setOriginAndSpacing(spacing, spacing, origin) }

for spacing: Float in [0.5, 0.75] {
    let legend = text(200, 220), pointer = arrow(NSPoint(x: 210, y: 230), NSPoint(x: 260, y: 300))
    let before = (place(legend), place(pointer))
    for roi in [legend, pointer] { paste(roi, spacing: spacing, origin: NSPoint(x: -120, y: -70)) }
    check(near(place(pointer), before.1), "spacing \(spacing): the arrow is at \(place(pointer)), was at \(before.1)")
    check(near(place(legend), before.0), "spacing \(spacing): the text is at \(place(legend)), was at \(before.0)")
    check(abs(legend._rect.width - 20 / CGFloat(spacing)) < 1e-3 && legend.mode == 0, "spacing \(spacing): the text is \(legend._rect.size)")
}

// Off the image it is pasted on: each stays on its pixels, scaled to the new ones.
for spacing: Float in [0.5, 0.25] {
    let legend = text(200, 220), pointer = arrow(NSPoint(x: 210, y: 230), NSPoint(x: 260, y: 300))
    for roi in [legend, pointer] { paste(roi, spacing: spacing, origin: NSPoint(x: 400, y: -80)) }
    let scale = 0.5 / Double(spacing)
    check(near([legend._rect.origin], [NSPoint(x: 200 * scale, y: 220 * scale)]), "off the image, the text went to \(legend._rect.origin)")
    check(near([pointer.myPoint(0).point], [NSPoint(x: 210 * scale, y: 230 * scale)]), "off the image, the arrow went to \(pointer.points!)")
}

// One end on the image is enough.
let crossing = arrow(NSPoint(x: 10, y: 230), NSPoint(x: 260, y: 300)), was = place(crossing)
paste(crossing, origin: NSPoint(x: -80, y: -80))
check(near(place(crossing), was), "the arrow that crosses the edge is at \(place(crossing)), was at \(was)")

print(failures == 0 ? "ok" : "\(failures) failures")
exit(failures == 0 ? 0 : 1)
'''


def main():
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return 2
    signatures = [('ROI+Brush.swift', '    private var brushGrid: ROIBrushReference.Grid {'),
                  ('ROI+Interaction.swift', '    static func pointInRect('),
                  ('ROI+Interaction.swift', '    @objc(roiMove::)')]
    signatures += [('ROI+Brush.swift', '    @objc(setOriginAndSpacing%s)' % (':' * count)) for count in (3, 4, 5)]
    methods = ''.join(member(*signature) for signature in signatures)
    with tempfile.TemporaryDirectory(prefix='horos-pasted-text-') as directory:
        work = Path(directory)
        (work / 'ROI.swift').write_text(STAND_IN.replace('METHODS\n', methods), encoding='utf-8')
        (work / 'main.swift').write_text(DRIVER, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-module-name', 'Pasted',
                                *module_flags('IsiXROI', work / 'modules'), str(SOURCES / 'MyPoint.swift'), str(work / 'ROI.swift'),
                                str(work / 'main.swift'), '-o', str(work / 'check')], capture_output=True, text=True, timeout=400)
        if built.returncode:
            print('FAIL: the methods do not compile with their stand-in\n' + built.stderr[-4000:])
            return 1
        run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout.strip() or run.stderr.strip()[-1500:]) + f'\nFAIL: exit {run.returncode}')
            return 1
    print('PASS: a text pasted on another series keeps its place in the patient, as the arrow it goes with')
    return 0


if __name__ == '__main__':
    sys.exit(main())
