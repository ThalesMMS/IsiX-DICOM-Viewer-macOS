#!/usr/bin/env python3
"""What showing a ROI writes in its archive is no edit of it, and an edit is.

A viewer saves the ROIs of an image when they changed since they were read.
Drawing a ROI writes in it the lines of its label, in the language of the
application, the spacing of the image it is drawn on and, for a text, the
frame of its text in the font of the moment. Compared by their whole archive,
ROIs that were only shown were saved again, in a report with a new date.

ROI.editedContent() is what the viewer compares: it, encode(with:) and `data`
are compiled as ROI.swift has them, over a class with the same fields, with
the archive writer of IsiXROI. For each kind of field it is checked that:

* what drawing writes changes the archive and leaves the content as it was;
* the geometry, the name, the comments, the colour, the thickness, the opacity
  and the lock, and the rest of what a user sets, change the content;
* the tie to the copies in other series is in the archive and is no edit, and a
  ROI that is not propagated is archived as before;
* asking for the content leaves the ROI as it was.

test-roi-volume-persistence.py runs the save that uses it.

    python3 tests/test-roi-shown-is-not-edited.py
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
from isix_modules import module_flags  # noqa: E402
from roi_edit_harness import members  # noqa: E402

FIELDS = r'''
import AppKit
import IsiXROI

enum ToolMode: Int16 { case tMesure = 5, tText = 13, tCPolygon = 11, tPlain = 20, tLayerROI = 24 }
struct RGBColor { var red: UInt16 = 0, green: UInt16 = 0, blue: UInt16 = 0 }

@objc(MyPoint) final class MyPoint: NSObject, NSCoding {
    let point: NSPoint
    init(_ x: CGFloat, _ y: CGFloat) { point = NSPoint(x: x, y: y) }
    required init?(coder: NSCoder) { fatalError() }
    func encode(with coder: NSCoder) { coder.encode(NSStringFromPoint(point) as NSString) }
}

@objc(ROI) class ROI: NSObject, NSCoding {
    static let empty: NSString = ""
    var _type: ToolMode
    var _points: NSMutableArray! = [MyPoint(1, 1), MyPoint(5, 1), MyPoint(5, 5)], _zPositions: NSMutableArray! = []
    var _rect = NSRect(x: 3, y: 4, width: 20, height: 10), _imageOrigin = NSPoint(x: 1, y: 2)
    var _hasIsSpline = false, _isSpline = false, _needQuartz = false, fill = false
    var _thickness: Float = 2, _opacity: Float = 1, color = RGBColor(red: 1, green: 2, blue: 3)
    var _name: NSString? = "name", _comments: NSString? = "comments"
    var _pixelSpacingX = 0.5, _pixelSpacingY = 0.5
    var mask = ROIBrushMask()
    var offsetTextBox_x: Float = 0, offsetTextBox_y: Float = 0
    var _calciumThreshold: Int32 = 0, _displayCalciumScoring = false, _groupID: TimeInterval = 0
    var ratioLink = ROIRatioLink.none, structureLink: ROIStructureLink?, mskLink: MSKROILink?, persistentID: UUID?, seriesTie: ROISeriesTie?
    var layerImageJPEG: NSData?, layerColor: NSColor?, _isLayerOpacityConstant = false, _canColorizeLayer = false, canResizeLayer = false
    var _textualBoxLine1: NSString?, _textualBoxLine2: NSString?, _textualBoxLine3: NSString?, _textualBoxLine4: NSString?, _textualBoxLine5: NSString?
    var _displayTextualData = true, _selectable = true, _locked = false, _isAliased = false, _textNameOnly = false, _hidden = false

    init(_ type: ToolMode) {
        _type = type
        super.init()
        guard type == .tPlain else { return }
        (mask.width, mask.height, mask.downRightX, mask.downRightY) = (4, 4, 3, 3)
        mask.buffer = .allocate(capacity: 16)
        mask.buffer?.initialize(repeating: 0xFF, count: 16)
    }
    required init?(coder: NSCoder) { fatalError() }
    func generateEncodedLayerImage() {}
'''

DRIVER = r'''
import AppKit
import IsiXROI

var failures = 0
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failures += 1 } }

/// What a drawing leaves in a ROI, with the words of a language.
func show(_ roi: ROI, area: String, mean: String) {
    roi._textualBoxLine1 = roi._name
    roi._textualBoxLine2 = "\(area): 1.2 cm2" as NSString
    roi._textualBoxLine3 = "\(mean): 40" as NSString
    (roi._textualBoxLine4, roi._textualBoxLine5) = (nil, "\(area) 5" as NSString)
    (roi._pixelSpacingX, roi._pixelSpacingY) = (0.7, 0.8)
    if roi._type == .tText { roi._rect.size = NSSize(width: 31, height: 14) }
}

let edits: [(String, (ROI) -> Void)] = [
    ("a point moved", { $0._points.replaceObject(at: 1, with: MyPoint(6, 1)) }),
    ("a point added", { $0._points.add(MyPoint(1, 5)) }),
    ("the place", { $0._rect.origin.x += 1 }),
    ("the spline", { $0._isSpline = true }),
    ("the name", { $0._name = "other" }), ("the comments", { $0._comments = "other" }),
    ("the colour", { $0.color.green = 9 }), ("the thickness", { $0._thickness = 3 }), ("the opacity", { $0._opacity = 0.5 }),
    ("the lock", { $0._locked = true }), ("hiding it", { $0._hidden = true }), ("the label moved", { $0.offsetTextBox_x = 4 }),
    ("the label off", { $0._displayTextualData = false }), ("the group", { $0._groupID = 7 }),
]

for type in [ToolMode.tMesure, .tCPolygon, .tText, .tPlain] {
    let read = ROI(type), roi = ROI(type)
    let content = read.editedContent()
    check(content != nil && content == roi.editedContent(), "\(type): the same ROI twice")
    for (area, mean) in [("Area", "Mean"), ("\u{00C1}rea", "M\u{00E9}dia")] {
        show(roi, area: area, mean: mean)
        let shown = roi.data
        check(shown != read.data, "\(type): the archive has what drawing it writes")
        check(roi.editedContent() == content, "\(type): shown in a language, it counts as edited")
        check(roi.data == shown, "\(type): asking for the content changed the ROI")
    }
    for (what, edit) in edits {
        let edited = ROI(type)
        show(edited, area: "Area", mean: "Mean")
        edit(edited)
        check(edited.editedContent() != content, "\(type): \(what) is no edit")
    }
    // Found again as the copy of a ROI of another series, or as its original.
    let shown = roi.data
    roi.seriesTie = ROISeriesTie(.source(UUID()))
    check(roi.editedContent() == content, "\(type): tied to its copies, it counts as edited")
    let link = roi.seriesTie?.link?.archived(originalLink: nil) ?? ""
    check(roi.data != shown && roi.data.map { String(decoding: $0, as: UTF8.self).contains(link) } == true, "\(type): the archive has no tie to the copies")
    roi.seriesTie = ROISeriesTie()
    check(roi.data == shown, "\(type): a ROI that is not propagated is archived in another way")
    guard type != .tText else { continue }
    roi._rect.size.width += 1
    check(roi.editedContent() != content, "\(type): the size is no edit")
}
let brush = ROI(.tPlain), painted = ROI(.tPlain)
painted.mask.buffer?[5] = 0
check(painted.editedContent() != brush.editedContent(), "a pixel of a brush is no edit")
print(failures == 0 ? "PASS: showing a ROI leaves what is compared as it was, and each edit changes it" : "\(failures) failures")
exit(failures == 0 ? 0 : 1)
'''


def main():
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return 2
    archive = members('ROI.swift', 'public dynamic func encode(with coder: NSCoder)', 'public final var data: Data!', 'func editedContent() -> Data?')
    with tempfile.TemporaryDirectory(prefix='horos-roi-shown-') as directory:
        work = Path(directory)
        (work / 'ROI.swift').write_text(FIELDS + archive.replace('public dynamic func', 'func').replace('public final var', 'final var') + '}\n', encoding='utf-8')
        (work / 'main.swift').write_text(DRIVER, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', *module_flags('IsiXROI', work / 'modules'), str(work / 'ROI.swift'), str(work / 'main.swift'),
                                '-o', str(work / 'check')], capture_output=True, text=True, timeout=400)
        if built.returncode:
            print('FAIL: the archive of a ROI does not compile over its fields\n' + '\n'.join(line for line in built.stderr.splitlines() if ' error: ' in line)[:4000])
            return 1
        ran = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        print((ran.stdout + ran.stderr).strip()[-3000:])
        return 1 if ran.returncode else 0


if __name__ == '__main__':
    sys.exit(main())
