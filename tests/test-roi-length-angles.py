#!/usr/bin/env python3
"""Exercise the reference and angle label of existing Length ROIs on one image."""
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET

import isix_modules

root = Path(__file__).resolve().parents[1]
for menu in (root / 'Horos/Resources').glob('*.lproj/MainMenu.xib'):
    items = ET.parse(menu).findall(".//menu[@id='Rdi-gp-Mnu']/items/menuItem")
    actions = [item.find('connections/action') for item in items
               if item.find("connections/binding[@keyPath='values.ROILengthAngles']") is not None]
    assert len(actions) == 1 and actions[0].get('selector') == 'updateViews:', menu

label = (root / 'Horos/Sources/ROI+Label.swift').read_text()
drawing = (root / 'Horos/Sources/ROI+Drawing.swift').read_text()
assert 'if reference === self' in drawing and 'labelLength(reference: reference)' in drawing
assert '_textualBoxLine3 = angleLabel(with: reference)' in label
methods = label[label.index('    private var hasLengthDirection'):label.index('    func labelLength(')]

source = r'''
import Foundation
import IsiXROI

struct MyPoint { let point: CGPoint }
class View { var curRoiList: NSMutableArray? = [] }
class Region {}
class ROI {
    enum Kind { case tMesure, tDynAngle }
    struct Settings { var lengthAngles = false }
    static var settings = Settings()
    var _type = Kind.tMesure, _hidden = false, _displayCMOrPixels = false
    var _points = NSMutableArray()
    var labelName: NSString?
    let view: View?
    var hasUltrasoundRegions = false
    var region: Region?
    let otherRegion = Region()
    func ultrasound2DRegion(holding a: CGPoint, _ b: CGPoint) -> Region? {
        a.y == 0 ? region : otherRegion
    }
    func spacing(measuring a: CGPoint, _ b: CGPoint) -> (x: Double, y: Double) { (2, 1) }
    func myPoint(_ i: Int) -> MyPoint { _points[i] as! MyPoint }
    init(_ v: View, _ name: NSString?, _ points: CGPoint...) {
        view = v
        labelName = name
        _points.addObjects(from: points.map { MyPoint(point: $0) })
        v.curRoiList?.add(self)
    }
    func label() -> String? {
        guard let ref = lengthAngleReference, ref !== self else { return nil }
        return angleLabel(with: ref) as String?
    }
''' + methods + r'''
}
class HorosVolumeLengthROI: ROI {}

let view = View(), o = CGPoint.zero, x = CGPoint(x: 5, y: 0), y = CGPoint(x: 0, y: 5)
let incomplete = ROI(view, nil, o)
let zero = ROI(view, nil, x, x)
let cobb = ROI(view, nil, o, x)
cobb._type = .tDynAngle
let base = ROI(view, "Base", o, x)
let second = ROI(view, "Second", o, y)
let third = ROI(view, nil, y, x)
precondition(base.lengthAngleReference == nil && second.label() == nil)
ROI.settings.lengthAngles = true
precondition(incomplete.lengthAngleReference == nil && zero.lengthAngleReference == nil)
precondition(cobb.lengthAngleReference == nil && base.lengthAngleReference === base)
precondition(second.label() == "Angle: 90.00° with: Base")
precondition(third.label() == "Angle: 26.57° with: Base")
base._points[1] = MyPoint(point: y)
precondition(second.label() == "Angle: 0.00° with: Base")
base._hidden = true
precondition(second.lengthAngleReference === second)
precondition(third.label() == "Angle: 63.43° with: Second")
base._hidden = false
view.curRoiList?.removeObject(identicalTo: base)
precondition(base.lengthAngleReference == nil && third.lengthAngleReference === second)
third.hasUltrasoundRegions = true
third.region = Region()
precondition(third.label() == nil)
third._displayCMOrPixels = true
precondition(second.lengthAngleReference == nil && third.lengthAngleReference == nil)
'''
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(source)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-default-isolation', 'MainActor',
                    *isix_modules.module_flags('IsiXROI', work / 'modules'),
                    str(work / 'main.swift'), '-o', str(work / 'check')], check=True)
    subprocess.run([str(work / 'check')], check=True)
print('Length comparison passed for existing lines, calibration, edits, hiding and removal.')
