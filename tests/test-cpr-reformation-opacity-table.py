#!/usr/bin/env python3
"""The opacity table of the curved MPR stays on the curved view and on the sections.

The table chosen in the Opacity menu was written in the image each view had on
screen. The planes write their next reconstruction in the same image; the
curved view and the sections make another one at every update, which came with
the linear ramp while the menu went on naming the table. A table chosen before
the path, or taken from the 2D viewer, never reached them, nor did it reach the
reformation, straightened or stretched, that was not shown.

The loops with which the three views make their images, the choice of a table
in CPRController and CPRView's hand-over are compiled as the sources have them,
over stand-ins of the image, the volume and the window:
- a table chosen before any image is that of the first one of each view, and of
  every image made after it;
- a table chosen later is given to the images there are, the hidden
  reformation's included;
- «Linear Table» takes it from all, and so does volume rendering, where the
  volume has it.

    python3 tests/test-cpr-reformation-opacity-table.py [<git revision>]

A revision reads the sources from it instead of the tree: the negative control.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(name):
    path = f'Horos/Sources/{name}.swift'
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'], text=True)
    return (root / path).read_text(encoding='utf-8')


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


def images(name):
    """The loop of a view that makes the images of a volume, before they are shown."""
    text = read(name)
    made = text[text.index('didGenerateVolume volume: CPRVolumeData'):]
    return declaration(made[:made.index('if pixArray.count != 0 {')], 'while ')


controller = read('CPRController')
table = declaration(controller, 'private(set) var reformationOpacityTable: Data? {') or 'var reformationOpacityTable: Data?'
choices = [declaration(controller, 'func ' + name) for name in ('Apply3DOpacityString(', 'Apply2DOpacityString(')]
shown = declaration(read('CPRView'), 'func showOpacityTable(') or 'func showOpacityTable(_ table: Data?) {}'

SOURCE = r'''
import AppKit

final class DCMPix: NSObject {
    var transferFunction: Data!, imageObjectID: NSObject?, displayInverted = false, srcFile: String?
    override init() {}
    init!(data: UnsafeMutablePointer<Float>?, _ depth: Int, _ width: Int, _ height: Int, _ x: Float, _ y: Float,
          _ ox: Float, _ oy: Float, _ oz: Float, _ copied: Bool) {}
    func takeAnnotations(from other: DCMPix?, placed: Bool) {}
    func takeValueUnit(from other: DCMPix?) {} // tests/test-mpr-value-unit.py
    func setOrientation(_ values: UnsafeMutablePointer<Float>) {}
}
struct CPRVolumeDataInlineBuffer {}
let floats = UnsafeMutablePointer<Float>.allocate(capacity: 64)
func CPRVolumeDataFloatBytes(_ buffer: UnsafeMutablePointer<CPRVolumeDataInlineBuffer>) -> UnsafePointer<Float>! { UnsafePointer(floats) }
final class CPRVolumeData {
    var pixelsWide: UInt = 4, pixelsHigh: UInt = 4, pixelsDeep: UInt = 2, pixelSpacingX: CGFloat = 1, pixelSpacingY: CGFloat = 1
    func aquireInlineBuffer(_ buffer: UnsafeMutablePointer<CPRVolumeDataInlineBuffer>) -> Bool { true }
    func releaseInlineBuffer(_ buffer: UnsafeMutablePointer<CPRVolumeDataInlineBuffer>) {}
    func getOrientation(_ values: UnsafeMutablePointer<Float>) {}
}
func debugAssert(_ condition: Bool) { precondition(condition) }

class View {
    var curDCM: DCMPix!, curImage = 0, cprController: CPRController?
    var cprWindowController: CPRController? { cprController }
    func setIndex(_ index: Int) {}
    func make() -> NSMutableArray { NSMutableArray() }
    func update() -> [Data?] {
        let made = make().compactMap { $0 as? DCMPix }
        curDCM = made.first
        return made.map(\.transferFunction)
    }
}
final class CPRStraightenedView: View {
    var curvedVolumeData: CPRVolumeData? = CPRVolumeData()
    override func make() -> NSMutableArray {
        var i: UInt = 0, newPix: DCMPix, inlineBuffer = CPRVolumeDataInlineBuffer()
        let pixArray = NSMutableArray()
        STRAIGHTENED
        return pixArray
    }
}
final class CPRStretchedView: View {
    var curvedVolumeData: CPRVolumeData! = CPRVolumeData()
    override func make() -> NSMutableArray {
        var i: UInt = 0, newPix: DCMPix?, inlineBuffer = CPRVolumeDataInlineBuffer()
        let pixArray = NSMutableArray()
        STRETCHED
        return pixArray
    }
}
final class CPRTransverseView: View {
    var generatedVolumeData: CPRVolumeData? = CPRVolumeData()
    override func make() -> NSMutableArray {
        var i: Int32 = 0, newPix: DCMPix?, inlineBuffer = CPRVolumeDataInlineBuffer()
        let pixArray = NSMutableArray()
        TRANSVERSE
        return pixArray
    }
}
final class CPRView {
    let _straightenedView: CPRStraightenedView? = CPRStraightenedView(), _stretchedView: CPRStretchedView? = CPRStretchedView()
    var isStretched = false, curImage = 0
    var curDCM: DCMPix! { isStretched ? _stretchedView?.curDCM : _straightenedView?.curDCM }
    func setIndex(_ index: Int) {}
    SHOWN
}

enum AnyLanguage { static func says(_ text: String?, _ english: String) -> Bool { text == english } }
enum ImagePresetPreferences { static let opacityTables = 0 }
enum ReconstructionPreferences {
    static func preset(_ name: String?, of kind: Int, in store: Int) -> String? { name == "Gone" ? nil : name }
    static func pointTexts(_ preset: String) -> [String] { [preset] }
}
enum OpacityTransferView { static func tableWith4096Entries(_ points: NSArray) -> NSData { Data((points[0] as! String).utf8) as NSData } }
extension NSNotification.Name { static let OsirixUpdateOpacityMenu = Notification.Name("OpacityMenu") }
final class Camera { var forceUpdate = false }
final class Volume { func setOpacity(_ points: [String]) {} }
final class Plane: View {
    var pix: DCMPix? = DCMPix(), camera: Camera?, vrView: Volume?
    func restoreCamera() {}
    func updateViewMPR() {}
}

final class CPRController: NSObject {
    let originalPix: DCMPix? = DCMPix(), preferenceStore = 0
    let cprView: CPRView? = CPRView(), mprView1: Plane? = Plane(), mprView2: Plane? = Plane(), mprView3: Plane? = Plane()
    let topTransverseView: CPRTransverseView? = CPRTransverseView(), middleTransverseView: CPRTransverseView? = CPRTransverseView(),
        bottomTransverseView: CPRTransverseView? = CPRTransverseView()
    var curOpacityMenu: String?
    func opacityPopup() -> NSPopUpButton? { nil }
    func redrawEveryView() {}
    TABLE
    CHOICES
}

func table(_ name: String?) -> Data? { name.map { Data($0.utf8) } }
let window = CPRController()
let curve = window.cprView!
let views: [(String, View)] = [("straightened", curve._straightenedView!), ("stretched", curve._stretchedView!), ("A", window.topTransverseView!),
                               ("B", window.middleTransverseView!), ("C", window.bottomTransverseView!)]
for (_, view) in views { view.cprController = window }
var wrong = 0
func expect(_ name: String?, _ when: String, made: Bool) {
    for (view, each) in views {
        let tables = made ? each.update() : [each.curDCM.transferFunction]
        if tables.isEmpty || tables.contains(where: { $0 != table(name) }) {
            wrong += 1
            print("FAIL: \(when), the image of \(view) has \(tables.map { $0.map { String(decoding: $0, as: UTF8.self) } ?? "the linear ramp" })")
        }
    }
}
window.Apply2DOpacityString("Logarithmic Table")
expect("Logarithmic Table", "a table chosen before the path", made: true)
expect("Logarithmic Table", "the next image", made: true)
for stretched in [false, true] {
    curve.isStretched = stretched
    let name = stretched ? "Smooth" : "Inverse"
    window.Apply2DOpacityString(name)
    expect(name, "a table chosen over the images", made: false)
    window.Apply2DOpacityString("Gone")
    expect(name, "a table that is no longer there", made: false)
    expect(name, "an image made after it", made: true)
    window.Apply2DOpacityString("Linear Table")
    expect(nil, "Linear Table over the images", made: false)
    expect(nil, "an image made after Linear Table", made: true)
}
window.Apply2DOpacityString("Smooth")
window.Apply3DOpacityString("Logarithmic Inverse Table")
expect(nil, "volume rendering", made: false)
expect(nil, "an image made in volume rendering", made: true)
exit(wrong == 0 ? 0 : 1)
'''
for mark, text in {'STRAIGHTENED': images('CPRStraightenedView'), 'STRETCHED': images('CPRStretchedView'), 'TRANSVERSE': images('CPRTransverseView'),
                   'SHOWN': shown, 'TABLE': table, 'CHOICES': '\n'.join(choices)}.items():
    SOURCE = SOURCE.replace(f' {mark}\n', f' {text}\n', 1)

with tempfile.TemporaryDirectory(prefix='horos-cpr-opacity-') as folder:
    main = Path(folder) / 'main.swift'
    main.write_text(SOURCE)
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', str(main), '-o', str(main.with_suffix(''))], check=True)
    if subprocess.run([str(main.with_suffix(''))], timeout=60).returncode:
        sys.exit(1)
print('PASS: every image of the curved view and of the sections has the opacity table of the menu')
