#!/usr/bin/env python3
"""Another CLUT, opacity table or projection leaves the measurements of the 3D MPR and of the curved MPR.

To show the new colours the two windows chose again, in each view, the image it
had. The views of these windows have no list of ROIs per image, and choosing an
image gives such a view a new list, empty: every ruler and oval on screen went,
with nothing to undo. A change of projection passes there too, and in the
curved view it changes the fusion of the images, which ends the same way.

The functions that apply a CLUT and an opacity table in both controllers,
CPRView's hand-over, the projection setters of the straightened and of the
stretched view and ReconstructionRedraw.swift are compiled as the sources have
them, over a view that loses its list when its image is chosen, as DCMView
does. In a projection and in volume rendering, with a table, without one and
with one that is gone, every view keeps its own list and its ROIs, and is drawn
again with the colours it was given.

Read from the sources: neither controller chooses again the image shown, the
change of projection goes through those functions, and each plane measures its
ROIs again once the new projection is in its image.

    python3 tests/test-mpr-colour-change-keeps-rois.py [<git revision>]

A revision reads the sources from it instead of the tree: the negative control.
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(name):
    path = f'Horos/Sources/{name}.swift'
    if revision:
        shown = subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True, text=True)
        return shown.stdout if shown.returncode == 0 else ''
    return (root / path).read_text(encoding='utf-8') if (root / path).exists() else ''


def declaration(text, signature):
    """What `signature` begins, up to its closing brace; nothing when it is not there."""
    at = text.find(signature)
    if at < 0:
        return ''
    depth = 0
    for index in range(text.index('{', at), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[at:index + 1]
    raise ValueError(signature)


failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


curved, orthogonal, container = read('CPRController'), read('MPRController'), read('CPRView')
chosen = ['func applyCLUTString(', 'func applyOpacityString(', 'func Apply3DOpacityString(', 'func Apply2DOpacityString(']
for name, text in (('curved MPR', curved), ('3D MPR', orthogonal)):
    check(not re.search(r'(\w+)\?\.setIndex\(\1\?\.curImage', text), f'the {name} chooses again the image a view shows, whose ROIs go')
    projection = declaration(text, 'private func setClippingRangeModeValue(')
    check('self.applyCLUTString(curCLUTMenu)' in projection and 'self.applyOpacityString(curOpacityMenu)' in projection and 'setIndex(' not in projection,
          f'the {name} changes its projection some other way than with its colours and its table')
for name in ('CPRMPRDCMView', 'MPRDCMView'):
    update = read(name)
    update = update[update.find('planeROIs.keep(from: self, movedFrom: previousPlane'):]
    pixels, measured, back = (update.find(text) for text in ('memcpy(_pix?.fImage, image', 'r.recompute()', 'planeROIs.restore(to: self'))
    check(0 <= pixels < measured < back, f'a ROI that stays in {name} keeps the mean of the projection before')

SOURCE = r'''
import AppKit

typealias CPRViewClippingRangeMode = Int
final class ROI: NSObject {}
final class DCMPix: NSObject { var transferFunction: Data! }

class DCMView {
    var curDCM: DCMPix! = DCMPix(), curImage = 0, needsDisplay = false, applied = 0, colours: [UInt8]?
    var curRoiList: NSMutableArray! = NSMutableArray(array: [ROI(), ROI()])
    var pix: DCMPix? { curDCM }
    /// As DCMView does without a list of ROIs per image.
    func setIndex(_ index: Int) { curRoiList = NSMutableArray(); reapplyWindowLevel(); needsDisplay = true }
    func setFusion(_ mode: Int16, _ stacks: Int16) { setIndex(curImage) }
    func reapplyWindowLevel() { applied += 1 }
    func setCLUT(_ r: UnsafeMutablePointer<UInt8>!, _ g: UnsafeMutablePointer<UInt8>!, _ b: UnsafeMutablePointer<UInt8>!) { colours = r.map { [$0[0]] } }
}
final class CPRVolumeData { var pixelsDeep: UInt = 1 }
final class CPRStraightenedView: DCMView {
    var _clippingRangeMode = 1, curvedVolumeData: CPRVolumeData? = CPRVolumeData(), asked = 0
    func _setNeedsNewRequest() { asked += 1 }
    class func _fusionMode(forCPRViewClippingRangeMode mode: Int) -> Int { mode }
    STRAIGHTENED
}
final class CPRStretchedView: DCMView {
    var _clippingRangeMode = 1, curvedVolumeData: CPRVolumeData? = CPRVolumeData(), asked = 0
    func _setNeedsNewRequest() { asked += 1 }
    class func _fusionModeForCPRViewClippingRangeMode(_ mode: Int) -> Int { mode }
    STRETCHED
}
final class CPRView {
    let _straightenedView: CPRStraightenedView? = CPRStraightenedView(), _stretchedView: CPRStretchedView? = CPRStretchedView()
    var curImage: Int { _straightenedView!.curImage }
    var curDCM: DCMPix! { _straightenedView!.curDCM }
    CONTAINER
}

enum AnyLanguage { static func says(_ text: String?, _ english: String) -> Bool { text == english } }
struct Colours { let red = [7], green = [8], blue = [9] }
enum ImagePresetPreferences {
    enum OpacityTables { case all }
    enum ColourTables { case all }
    static let opacityTables = OpacityTables.all, colourTables = ColourTables.all
}
enum ReconstructionPreferences {
    static func holdsPreset(_ name: String, of kind: ImagePresetPreferences.ColourTables, in store: Int) -> Bool { name == "Hot" }
    static func preset(_ name: String?, of kind: ImagePresetPreferences.ColourTables, in store: Int) -> Colours? { name == "Hot" ? Colours() : nil }
    static func preset(_ name: String?, of kind: ImagePresetPreferences.OpacityTables, in store: Int) -> String? { name == "Gone" ? nil : name }
    static func levels(_ values: [Int]) -> [UInt8] { values.map { UInt8($0) } }
    static func pointTexts(_ preset: String) -> [String] { [preset] }
}
enum OpacityTransferView { static func tableWith4096Entries(_ points: NSArray) -> NSData { Data((points[0] as! String).utf8) as NSData } }
extension NSNotification.Name {
    static let OsirixUpdateOpacityMenu = Notification.Name("OpacityMenu"), OsirixUpdateCLUTMenu = Notification.Name("CLUTMenu")
}
final class Camera { var forceUpdate = false }
final class Volume {
    func setOpacity(_ points: [String]) {}
    func setCLUT(_ r: UnsafeMutablePointer<UInt8>!, _ g: UnsafeMutablePointer<UInt8>!, _ b: UnsafeMutablePointer<UInt8>!) {}
}
final class Plane: DCMView {
    var camera: Camera?, vrView: Volume?
    func restoreCamera() {}
    func updateViewMPR() {}
}
class Window {
    let preferenceStore = 0, mprView1: Plane? = Plane(), mprView2: Plane? = Plane(), mprView3: Plane? = Plane()
    var curOpacityMenu: String? = "Linear Table", curCLUTMenu: String? = "No CLUT", _clippingRangeMode: Int32 = 1
    func opacityPopup() -> NSPopUpButton? { nil }
    func clutPopup() -> NSPopUpButton? { nil }
    var planes: [DCMView] { [mprView1!, mprView2!, mprView3!] }
    var views: [DCMView] { planes }
    func clut(_ name: String) {}
    func opacity(_ name: String) {}
}
final class MPRController: Window {
    override func clut(_ name: String) { applyCLUTString(name) }
    override func opacity(_ name: String) { applyOpacityString(name) }
    ORTHOGONAL
}
final class CPRController: Window {
    let cprView: CPRView? = CPRView(), topTransverseView: DCMView? = DCMView(), middleTransverseView: DCMView? = DCMView(), bottomTransverseView: DCMView? = DCMView()
    override var views: [DCMView] { planes + [cprView!._straightenedView!, cprView!._stretchedView!, topTransverseView!, middleTransverseView!, bottomTransverseView!] }
    override func clut(_ name: String) { applyCLUTString(name) }
    override func opacity(_ name: String) { applyOpacityString(name) }
    CURVED
}

var wrong = Set<String>()
func changing(_ what: String, _ views: [DCMView], drawnAgain: Bool = true, _ change: () -> Void) {
    let rois = views.map { ($0.curRoiList as! [ROI]) }
    for view in views { (view.needsDisplay, view.applied) = (false, 0) }
    change()
    for (view, before) in zip(views, rois) {
        if (view.curRoiList as! [ROI]) != before || before.isEmpty { wrong.insert("\(what) loses the ROIs of \(type(of: view))") }
        if drawnAgain && (!view.needsDisplay || view.applied == 0) { wrong.insert("\(what) is not shown at once in \(type(of: view))") }
        view.curRoiList = NSMutableArray(array: [ROI(), ROI()])
    }
}
for window in [MPRController(), CPRController()] as [Window] {
    let name = "\(type(of: window)): "
    for mode in [1, 2, 3, 0] as [Int32] {
        window._clippingRangeMode = mode
        for clut in ["Hot", "No CLUT", "Gone"] {
            changing(name + "the CLUT \(clut) in mode \(mode)", window.views) { window.clut(clut) }
            let shown = mode != 0 && clut == "Hot" ? [UInt8(7)] : nil
            if window.views.contains(where: { $0.colours != shown }) { wrong.insert(name + "a view has not the colours of \(clut)") }
        }
        for table in ["Logarithmic Table", "Gone", "Linear Table"] {
            changing(name + "the opacity table \(table) in mode \(mode)", window.views, drawnAgain: mode != 0) { window.opacity(table) }
        }
    }
}
let straightened = CPRStraightenedView(), stretched = CPRStretchedView()
changing("the projection", [straightened, stretched]) { (straightened.clippingRangeMode, stretched.clippingRangeMode) = (3, 3) }
if (straightened.clippingRangeMode, straightened.asked) != (3, 1) || (stretched.clippingRangeMode, stretched.asked) != (3, 1) {
    wrong.insert("the reformations are not asked again for the new projection")
}
(straightened.clippingRangeMode, stretched.clippingRangeMode) = (3, 3)
if straightened.asked + stretched.asked != 2 { wrong.insert("the projection there is asks for another image") }
print(wrong.sorted().joined(separator: "\n"))
'''
curved_parts = ['private(set) var reformationOpacityTable: Data? {', 'private func redrawEveryView()'] + chosen
setter = 'var clippingRangeMode: CPRViewClippingRangeMode {'
for mark, parts in {
        'STRAIGHTENED': [declaration(read('CPRStraightenedView'), setter)], 'STRETCHED': [declaration(read('CPRStretchedView'), setter)],
        'CONTAINER': [declaration(container, part) for part in ('func setIndex(', 'func setCLUT(', 'func redraw()', 'func showOpacityTable(')],
        'ORTHOGONAL': [declaration(orthogonal, part) for part in chosen],
        'CURVED': [declaration(curved, part) for part in curved_parts]}.items():
    SOURCE = SOURCE.replace(f' {mark}\n', ' ' + '\n'.join(parts) + '\n', 1)

with tempfile.TemporaryDirectory(prefix='horos-mpr-colours-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(SOURCE)
    (work / 'ReconstructionRedraw.swift').write_text(read('ReconstructionRedraw'))
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', '-default-isolation', 'MainActor',
                    str(work / 'main.swift'), str(work / 'ReconstructionRedraw.swift'), '-o', str(work / 'check')], check=True)
    ran = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
    check(ran.returncode == 0, 'the run failed: ' + ran.stderr[-800:])
    failures += [line for line in ran.stdout.splitlines() if line]

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: a new CLUT, opacity table or projection keeps the ROIs of every view, and is shown at once')
