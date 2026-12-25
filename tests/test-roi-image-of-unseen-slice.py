#!/usr/bin/env python3
"""A ROI measured before its slice is shown is not tied to the image on screen.

A ROI put in the list of an image that is not shown, with the view and without
its image, answered the image on screen when asked for its own and kept it:
the ROI Manager measuring the areas of the series was enough. Its label was
right once its slice was shown, but its values, its histogram and the text
copied stayed those of the other slice.

The real image, area and values of a ROI are compiled over doubles of the view
and of the images. It is checked that:

* the area of a ROI of a slice not shown does not choose the image its values
  come from once that slice is shown;
* a ROI in the list of the image shown keeps that image, also when another is
  shown afterwards, as ROIs drawn by hand do;
* a ROI that is in no list is still answered the image shown, as plug-ins read it.

    python3 tests/test-roi-image-of-unseen-slice.py
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from roi_edit_harness import members

DOUBLES = r'''
import Foundation

enum ToolMode { case tMesure, tROI }
struct Region { var pixelSpacing: (x: Double, y: Double)? }

final class DCMPix: NSObject {
    /// What every pixel of the image holds.
    let value: Float
    init(_ value: Float) { self.value = value }
    func hasUSRegions() -> Bool { false }
    func getLineROIValue(_ count: UnsafeMutablePointer<Int>, _ roi: ROI) -> UnsafeMutablePointer<Float>? { getROIValue(count, roi, nil) }
    func getROIValue(_ count: UnsafeMutablePointer<Int>, _ roi: ROI, _ locations: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?) -> UnsafeMutablePointer<Float>? {
        count.pointee = 1
        let values = malloc(MemoryLayout<Float>.size)!.assumingMemoryBound(to: Float.self)
        values[0] = value
        return values
    }
}

final class View: NSObject {
    let images: [DCMPix], lists: [NSMutableArray]
    var curImage = 0
    var curDCM: DCMPix? { images[curImage] }
    var curRoiList: NSMutableArray? { lists[curImage] }
    init(_ values: [Float]) { images = values.map(DCMPix.init); lists = values.map { _ in NSMutableArray() } }
}

class ROI: NSObject {
    var _pix: DCMPix?, view: View?
    let _type = ToolMode.tROI
    let _pixelSpacingX = 0.5, _pixelSpacingY = 0.5, hasPhysicalScale = true, ultrasoundAreaCorners: (NSPoint, NSPoint)? = nil
    func ultrasound2DRegion(holding a: NSPoint, _ b: NSPoint) -> Region? { nil }
    func roiArea(spacing: (x: Double, y: Double)) -> Float { 25 }
@@ROI@@
}
'''

DRIVER = r'''
import Foundation

func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { print("FAIL: " + message()); exit(1) } }
func value(_ roi: ROI) -> Float { (roi.dataValues()[0] as! NSNumber).floatValue }

let view = View([10, 20, 30])
let unseen = ROI(), drawn = ROI(), loose = ROI()
for roi in [unseen, drawn, loose] { roi.view = view }
view.lists[2].add(unseen)
view.lists[0].add(drawn)

check(unseen.roiArea() == 25 && value(unseen) == 10, "a ROI without an image is not answered the one shown")
view.curImage = 2
check(unseen.roiArea() == 25 && value(unseen) == 30, "the values of the ROI of image 2 are \(value(unseen)), those of the image shown when it was measured")
view.curImage = 1
check(value(unseen) == 30, "the ROI of image 2 leaves its image for the one shown")

view.curImage = 0
_ = drawn.roiArea()
view.curImage = 1
check(value(drawn) == 10, "a ROI drawn on image 0 has the values \(value(drawn)) once image 1 is shown")
check(value(loose) == 20, "a ROI in no list has the values \(value(loose)), not those of the image shown")
print("ok")
'''


def main():
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return 2
    roi = (members('ROI.swift', '@objc public dynamic var pix: DCMPix! {') + members('ROI+Label.swift', 'var hasUltrasoundRegions: Bool {')
           + members('ROI+Geometry.swift', 'private var areaSpacing:', '@objc public func roiArea() -> Float', 'public func dataValues(asFloatPointer',
                     '@objc public func dataValues() -> NSMutableArray!')).replace('@objc public dynamic var pix', 'var pix')
    with tempfile.TemporaryDirectory(prefix='horos-roi-image-') as directory:
        work = Path(directory)
        (work / 'doubles.swift').write_text(DOUBLES.replace('@@ROI@@', roi), encoding='utf-8')
        (work / 'main.swift').write_text(DRIVER, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-module-cache-path', str(work / 'cache'),
                                str(work / 'doubles.swift'), str(work / 'main.swift'), '-o', str(work / 'check')], capture_output=True, text=True, timeout=300)
        if built.returncode:
            print('FAIL: the image of a ROI does not compile with its doubles\n' + built.stderr[-4000:])
            return 1
        run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout.strip() or run.stderr.strip()[-1500:]) + f'\nFAIL: exit {run.returncode}')
            return 1
    print('PASS: a ROI measured before its slice is shown has the values of its slice')
    return 0


if __name__ == '__main__':
    sys.exit(main())
