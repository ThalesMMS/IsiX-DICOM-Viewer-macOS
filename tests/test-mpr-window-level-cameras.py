#!/usr/bin/env python3
"""A window level chosen in the 3D MPR or in the curved MPR reaches the cameras of its planes.

Each plane has two windows: its own, which shows its projection, and its
camera's, which goes to the hidden 3D view and is the one a 16-bit DICOM
export writes. The WL/WW menu gave its window to the planes alone, so the
series exported after a choice of the menu opened at the window of before; a
drag or a hot key gave it to both. An undo of a plane's move, and a change of
projection after «Full dynamic», left the two apart as well.

The menu (applyWLWW), what a plane's drag or key hands on (propagateWLWW) and
ReconstructionWindowLevel are compiled as the two windows have them and run on
stand-ins of the planes, each with an automatic window of its own, for every
branch of the menu. In the projections each camera ends with the window its
plane shows. In volume rendering a plane is a finished picture, shown at
128/256: the menu, and the hot key of a window level typed in a plane, window
the volume, and each plane is drawn again at that window and stays at 128/256.
There the menu used to window the pictures, and what a plane handed on put
their 128/256 in the cameras. The curved view and its sections show values
there too: they keep the window of the menu, or of a drag in one of them, when
their images are made again, which asks for the first plane's window.

The hot key of the default window and the name of the window on screen are the
image view's own, and read the window of the file from the plane's picture.
emptyPix, which makes that picture, left it without one: the key gave the full
range under the name of the default. The pictures are made here by the
controllers' emptyPix, in a series whose images have windows of their own, and
the key gives the window the menu gives, in each phase of the curved MPR.

The undo and the change of projection are read from the sources.

    python3 tests/test-mpr-window-level-cameras.py [<git revision>]

A revision reads the sources from it instead of the tree: the negative control.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler

ROOT = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        shown = subprocess.run(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], capture_output=True)
        return shown.stdout.decode('utf-8') if shown.returncode == 0 else ''
    return (ROOT / path).read_text(encoding='utf-8') if (ROOT / path).exists() else ''


def function(text, signature):
    """The function that begins with `signature`, whole; '' without one."""
    at = text.find(signature)
    if at < 0:
        return ''
    opening = text.index('{', at)
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[at:index + 1]
    raise ValueError(signature)


failures = []
pieces = {'rules': '\n'.join(line for line in read('Horos/Sources/ReconstructionWindowLevel.swift').splitlines() if not line.startswith('import '))}
for key, path in [('mpr', 'Horos/Sources/MPRController.swift'), ('cpr', 'Horos/Sources/CPRController.swift')]:
    source = read(path)
    pieces[key] = '\n\n'.join(filter(None, (function(source, signature) for signature in (
        'public dynamic func propagateWLWW(_ sender:', 'public dynamic func applyWLWW(for menuString: String!)',
        'public dynamic func emptyPix(_ oP: DCMPix!, width w: Int, height h: Int) -> DCMPix!',
        'func applyWindow(named name: String!)', 'private func windowReformations(level: Float, width: Float)'))))
    name = path.rsplit('/', 1)[1]
    given = 'ReconstructionWindowLevel.giveToCameras(of: [mprView1, mprView2, mprView3])'
    kept = 'ReconstructionWindowLevel.giveToCameras(of: [mprView1, mprView2, mprView3], inVolumeRendering: _clippingRangeMode == 0)'
    undo = function(source, 'private dynamic func executeUndo(_ u: NSMutableArray!)')
    if not 0 <= undo.find('plane?.camera = cameras?[index]') < undo.find(kept) < undo.find('self.updateViewsAccordingToFrame(nil)'):
        failures.append(f'{name}: an undo leaves the cameras at the window of their entry, not at the one of what the planes show')
    mode = function(source, 'private func setClippingRangeModeValue(_ f: Int32)')
    # A 3D MPR's menu gives the window of the first phase in every phase; the curved one's, that of the phase shown.
    if key == 'cpr' and 'ReconstructionWindowLevel.giveDefaultWindow(of: pixels.firstObject as? DCMPix, to: plane?.pix)' not in \
            function(source, 'private func setCurMovieIndexValue(_ m: Int32)'):
        failures.append(f'{name}: the planes keep the default window of the phase shown before')
    if mode.find(given) < mode.find('mprView3?.updateViewMPR(onLoading: isInitializing)'):
        failures.append(f'{name}: a change of projection leaves the cameras at another window than the planes')

HARNESS = r'''
import AppKit

final class Camera: NSObject { @objc var wl: Float = 40, ww: Float = 400, forceUpdate = false }
enum DCMViewSettings {
    struct Catalog { func hotKeyPreset(_ index: Int) -> (name: String, window: Preset?)? { index == 0 ? ("Bone", Preset(level: 300, width: 1500)) : index == 1 ? ("Broken", nil) : nil } }
    static func windowLevelPresets() -> Catalog { Catalog() }
}
struct HotKeyMap { func action(forTyped key: String) -> Int32? { ["d": 0, "f": 1, "1": 2, "2": 3, "t": 4][key] } }
enum ViewerKeyCommand {
    enum HotKey {
        case defaultWindowLevel, fullDynamic, windowLevelPreset(Int), tool
        init?(action: Int32) { self = [.defaultWindowLevel, .fullDynamic, .windowLevelPreset(0), .windowLevelPreset(1), .tool][Int(action)] }
    }
}
nonisolated(unsafe) var announced: [String?] = []
@MainActor func announceWindowLevelPreset(_ name: String?, from view: DCMView, endingPress: Bool = false) { announced.append(name) }
final class DCMPix {
    var savedWL: Float = 0, savedWW: Float = 0
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0, originX = 0.0, originY = 0.0, originZ = 0.0
    var originIsFirstPixelCentre = false, displayInverted = false, imageObjectID: NSObject?, srcFile: String?, anatomicalOrientation = 0
    init(savedWL: Float, savedWW: Float) { (self.savedWL, self.savedWW) = (savedWL, savedWW) }
    /// An image made from samples: no file, so no window of one.
    init?(data: UnsafeMutablePointer<Float>?, _ bits: Int, _ width: Int, _ height: Int, _ spacingX: Float, _ spacingY: Float, _ x: Float, _ y: Float, _ z: Float) {}
    func takeAnnotations(from other: DCMPix?, placed: Bool) {}
    func takeValueUnit(from other: DCMPix?) {} // tests/test-mpr-value-unit.py
    static func orientationOfVolume(_ list: NSMutableArray?, first: DCMPix?) -> Int { 0 }
}
enum MPRPlaneRules { static let originIsFirstPixelCentre = false }
@objc protocol HorosMPRVRViewMessages {
    @objc(setWLWW::) func setWLWW(_ wl: Float, _ ww: Float)
    @objc(getWLWW::) func getWLWW(_ wl: UnsafeMutablePointer<Float>!, _ ww: UnsafeMutablePointer<Float>!)
}
/// The hidden 3D view: its window is the volume's, 500/1000 when automatic.
final class HiddenView: NSView, HorosMPRVRViewMessages {
    var window3D: (Float, Float) = (40, 400)
    func setWLWW(_ wl: Float, _ ww: Float) { window3D = (wl, ww) == (0, 0) ? (500, 1000) : (wl, ww) }
    func getWLWW(_ wl: UnsafeMutablePointer<Float>!, _ ww: UnsafeMutablePointer<Float>!) { (wl.pointee, ww.pointee) = window3D }
}
@MainActor class DCMView: NSObject {
    static let hotKeyMap: HotKeyMap? = HotKeyMap()
    var curWL: Float = 40, curWW: Float = 400
    /// The window of this view's image when 0 and 0 ask for an automatic one.
    var automatic: (Float, Float) = (1, 2)
    var curDCM: DCMPix? = DCMPix(savedWL: 0, savedWW: 0)
    func setWLWW(_ wl: Float, _ ww: Float) { (curWL, curWW) = (wl, ww) == (0, 0) ? automatic : (wl, ww) }
}
extension DCMView {
    /// The image view's own answer to a hot key, which windows its image.
    @objc(actionForHotKey:) public dynamic func actionForHotKey(_ hotKey: NSString!) -> Bool {
        switch hotKey { case "1": setWLWW(300, 1500); case "f": setWLWW(0, 0); case "d": setWLWW(curDCM?.savedWL ?? 0, curDCM?.savedWW ?? 0); default: return false }
        return true
    }
}
class Plane: DCMView {
    var camera: Camera! = Camera()
    var vrView: (NSView & HorosMPRVRViewMessages)!
    /// The windows of the hidden view this plane was rendered at.
    var rendered: [(Float, Float)] = []
    func restoreCamera() { vrView.setWLWW(camera.wl, camera.ww) }
    func updateViewMPR() {
        rendered.append((vrView as! HiddenView).window3D)
        (camera.wl, camera.ww) = (vrView as! HiddenView).window3D
    }
}
final class MPRDCMView: Plane { weak var horosMPRWindowController: MPRController? }
final class CPRMPRDCMView: Plane { weak var windowControllerIvar: CPRController? }
struct Preset { let level: Double, width: Double }
struct PreferenceKey<Value> {}
protocol PreferenceStore {}
struct Store: PreferenceStore {}
enum ImagePresetPreferences { static let windowLevelPresets = PreferenceKey<[String: Preset]?>() }
enum ReconstructionPreferences {
    static func preset(_ name: String?, of key: PreferenceKey<[String: Preset]?>, in store: any PreferenceStore) -> Preset? {
        ["Bone": Preset(level: 300, width: 1500)][name ?? ""]
    }
}
final class Images { let object: NSMutableArray? = NSMutableArray(objects: DCMPix(savedWL: 35, savedWW: 350), DCMPix(savedWL: 70, savedWW: 700)) }
protocol SeriesViewer { func pixList() -> NSMutableArray? }
final class Popup { let menu: NSMenu? = NSMenu() }

%(rules)s

@MainActor class Window {
    let hidden = HiddenView()
    let preferenceStore: any PreferenceStore = Store()
    let pixListStorage = [Images()]
    var _curMovieIndex: Int32 = 0, _clippingRangeMode: Int32 = 1, curWLWWMenu: String?
    var clippingRangeMode: Int32 { _clippingRangeMode }
    func viewer() -> (any SeriesViewer)? { nil }
    func beginDeleteWLWWSheet(forPreset name: String) {}
    func wlwwPopup() -> Popup? { nil }
}
final class MPRController: Window {
    let mprView1: MPRDCMView? = MPRDCMView(), mprView2: MPRDCMView? = MPRDCMView(), mprView3: MPRDCMView? = MPRDCMView()
%(mpr)s
}
final class CPRController: Window {
    let mprView1: CPRMPRDCMView? = CPRMPRDCMView(), mprView2: CPRMPRDCMView? = CPRMPRDCMView(), mprView3: CPRMPRDCMView? = CPRMPRDCMView()
    let cprView: DCMView? = DCMView(), topTransverseView: DCMView? = DCMView(), middleTransverseView: DCMView? = DCMView(), bottomTransverseView: DCMView? = DCMView()
    var reformationWindow: (level: Float, width: Float)?
%(cpr)s
}

var failures: [String] = []
func expect(_ condition: Bool, _ what: @autoclosure () -> String) { if !condition { failures.append(what()) } }
func text(_ windows: [(Float, Float)]) -> String { windows.map { "\($0.0)/\($0.1)" }.joined(separator: ", ") }

@MainActor func run(_ name: String, _ window: Window, _ planes: [Plane], picture: (DCMPix?) -> DCMPix?, apply: (String) -> Void, propagate: () -> Void) {
    for (index, plane) in planes.enumerated() { plane.vrView = window.hidden; plane.automatic = (Float(10 + index), Float(100 + index)) }
    func shown() -> [(Float, Float)] { planes.map { ($0.curWL, $0.curWW) } }
    func cameras() -> [(Float, Float)] { planes.map { ($0.camera.wl, $0.camera.ww) } }
    let other = NSLocalizedString("Other", comment: ""), stored = NSLocalizedString("Default WL & WW", comment: ""), full = NSLocalizedString("Full dynamic", comment: "")
    let automatic: [(Float, Float)] = [(10, 100), (11, 101), (12, 102)]
    for mode: Int32 in [1, 2, 3] {
        window._clippingRangeMode = mode
        for (choice, expected) in [("Bone", Array(repeating: (300, 1500), count: 3)), (stored, Array(repeating: (35, 350), count: 3)), (full, automatic), (other, automatic)] {
            apply(choice)
            expect(text(shown()) == text(expected), "\(name), projection \(mode), «\(choice)»: the planes show \(text(shown())), not \(text(expected))")
            expect(text(cameras()) == text(expected), "\(name), projection \(mode), «\(choice)»: a 16-bit export writes \(text(cameras())), not \(text(expected))")
        }
        // The key of the default, in a plane whose picture is made, as at the opening, from the last image of the series.
        for plane in planes { plane.curDCM = picture(window.pixListStorage[0].object?.lastObject as? DCMPix) }
        _ = planes[0].actionForHotKey("d")
        propagate()
        expect(text(shown()) == text(Array(repeating: (35, 350), count: 3)), "\(name), projection \(mode): the key of the default window left the planes at \(text(shown())), and the menu gives 35/350")
        // A drag, or a hot key, in the first plane.
        planes[0].setWLWW(60, 420)
        propagate()
        expect(text(shown()) == text(cameras()) && text(cameras()) == "60.0/420.0, 60.0/420.0, 60.0/420.0",
               "\(name), projection \(mode): a drag to 60/420 left the planes at \(text(shown())) and the cameras at \(text(cameras()))")
    }
    // Volume rendering: the planes are finished pictures at 128/256, and the cameras hold the volume's window.
    window._clippingRangeMode = 0
    let windows: [String: (Float, Float)] = ["Bone": (300, 1500), stored: (35, 350), full: (500, 1000)]
    func begin() {
        for plane in planes { plane.setWLWW(128, 256); (plane.camera.wl, plane.camera.ww) = (40, 400); plane.rendered = [] }
        window.hidden.setWLWW(40, 400)
    }
    func volumeHas(_ expected: (Float, Float), redrawn: Bool, _ what: String) {
        let all = text(Array(repeating: expected, count: 3))
        expect(text(cameras()) == all && window.hidden.window3D == expected, "\(name), volume rendering, \(what): the volume is at \(window.hidden.window3D) and the cameras at \(text(cameras())), not at \(expected)")
        expect(text(shown()) == text(Array(repeating: (128, 256), count: 3)), "\(name), volume rendering, \(what): the pictures are windowed at \(text(shown()))")
        expect(planes.allSatisfy { text($0.rendered) == (redrawn ? text([expected]) : "") }, "\(name), volume rendering, \(what): the planes were drawn at \(planes.map { text($0.rendered) })")
    }
    for choice in ["Bone", stored, full, other] {
        begin()
        apply(choice)
        volumeHas(windows[choice] ?? (40, 400), redrawn: choice != other, "the menu's «\(choice)»")
    }
    for (key, choice) in [("1", "Bone"), ("d", stored), ("f", full), ("2", ""), ("t", "")] {
        begin()
        announced = []
        let taken = planes[1].actionForHotKey(key as NSString)
        propagate()
        volumeHas(windows[choice] ?? (40, 400), redrawn: choice != "", "the key «\(key)»")
        expect(taken == (choice != "") && announced == (choice != "" ? [choice] : []), "\(name), volume rendering, the key «\(key)»: taken \(taken), announced \(announced)")
    }
    // An undo gives the cameras of its entry the volume's window.
    begin()
    window.hidden.setWLWW(300, 1500)
    ReconstructionWindowLevel.giveToCameras(of: planes.map { $0 as? any ReconstructionWindowedPlane }, inVolumeRendering: true)
    volumeHas((300, 1500), redrawn: false, "an undo")
    // In a projection the key windows the plane, whose event hands it on.
    window._clippingRangeMode = 1
    expect(planes[0].actionForHotKey("1"), "\(name): the key of a preset is not taken in a projection")
    propagate()
    expect(text(shown()) == text(cameras()) && shown()[2] == (300, 1500), "\(name): the key of a preset left the planes at \(text(shown())) and the cameras at \(text(cameras()))")
}
MainActor.assumeIsolated {
    let mpr = MPRController()
    for plane in [mpr.mprView1, mpr.mprView2, mpr.mprView3] { plane?.horosMPRWindowController = mpr }
    run("3D MPR", mpr, [mpr.mprView1!, mpr.mprView2!, mpr.mprView3!], picture: { mpr.emptyPix($0, width: 4, height: 4) }, apply: { mpr.applyWLWW(for: $0) }, propagate: { mpr.propagateWLWW(mpr.mprView1) })
    let cpr = CPRController()
    for plane in [cpr.mprView1, cpr.mprView2, cpr.mprView3] { plane?.windowControllerIvar = cpr }
    run("curved MPR", cpr, [cpr.mprView1!, cpr.mprView2!, cpr.mprView3!], picture: { cpr.emptyPix($0, width: 4, height: 4) }, apply: { cpr.applyWLWW(for: $0) }, propagate: { cpr.propagateWLWW(cpr.mprView1) })
    // The curved view and its sections, in volume rendering: each image made again takes its window with propagateWLWW of the first plane.
    let reformations = [cpr.cprView!, cpr.topTransverseView!, cpr.middleTransverseView!, cpr.bottomTransverseView!]
    @MainActor func madeAgain(at expected: (Float, Float), _ what: String) {
        for view in reformations { (view.curWL, view.curWW) = (1, 2) }
        cpr.propagateWLWW(cpr.mprView1)
        let windows = reformations.map { ($0.curWL, $0.curWW) }
        expect(windows.allSatisfy { $0 == expected }, "curved MPR, volume rendering, \(what): the curved view and its sections made again show \(text(windows)), not \(expected)")
    }
    cpr._clippingRangeMode = 0
    for plane in [cpr.mprView1, cpr.mprView2, cpr.mprView3] { plane?.setWLWW(128, 256) }
    cpr.applyWLWW(for: "Bone")
    madeAgain(at: (300, 1500), "a preset")
    cpr.topTransverseView?.setWLWW(60, 420)
    cpr.propagateWLWW(cpr.topTransverseView)
    expect(cpr.cprView!.curWL == 60 && cpr.mprView1!.curWW == 256 && cpr.hidden.window3D == (300, 1500), "curved MPR, volume rendering: a drag in a section does not reach the curved view alone")
    madeAgain(at: (60, 420), "a drag in a section")
    cpr._clippingRangeMode = 1
    cpr.mprView1?.setWLWW(40, 400)
    madeAgain(at: (40, 400), "back in a projection")
}
for failure in failures { print("FAIL: " + failure) }
exit(failures.isEmpty ? 0 : 1)
'''

with tempfile.TemporaryDirectory(prefix='horos-mpr-window-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(HARNESS % pieces)
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'), '-o', str(folder / 'test')],
                           capture_output=True, text=True)
    if build.returncode:
        print(build.stderr[-5000:])
        print('FAIL: the window levels of the reconstruction windows do not compile with the stand-ins')
        sys.exit(1)
    ran = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=120)
    failures += [line[6:] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
    if ran.returncode and not failures:
        failures.append(f'the harness ended with {ran.returncode}: ' + ran.stderr.strip()[-400:])

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: the window level of the menu, of a drag and of a hot key is the one the cameras of the planes hold, and in volume rendering the volume\'s, '
      'in the 3D MPR and in the curved MPR')
