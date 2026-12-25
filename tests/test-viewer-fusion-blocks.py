#!/usr/bin/env python3
"""The 2D viewer's fusion: -ActivateBlending: and the RGB composition.

Defects of the "blending" block of ViewerController, kept by the Swift
translation and now fixed:

* the reentry guard of -ActivateBlending: also turned away the method's own
  calls: the one that undoes this viewer's previous fusion before a new one,
  and the one that undoes the other viewer's fusion with this one ("NO cross
  blending"). Two viewers could end up fused with each other. The guard must
  still turn away a call the body causes indirectly;
* the RGB composition (-blendWithViewer:blendingType: 4, 5 and 6) with a
  black-and-white source leaked its 8-bit buffer for each image;
* the same composition raised NSRangeException when the other series had
  fewer images than this one;
* Cancel, in the warning that the two planes are not parallel, left the viewer
  registered as fused with a series it does not draw: asking again did nothing,
  the colour tables went to the PET tables and the reconstructions took the
  refused series. The fusion the viewer already had was undone too. The warning
  now comes before anything changes, and each of its answers is checked;
* series of one plane turned against each other within it were fused with no
  warning, and lay out of place away from the centre: they have a warning of
  their own;
* series of two studies or frames of reference were fused with no word, and
  the one on top stayed on its slice while the other was scrolled. The user is
  asked each time he asks for it, unless they are registered or both locked by
  hand; the fusion the application undoes and makes again is not asked about.

Also fixed: the composition walked this image's buffer with the other
image's width and height, so a larger image wrote past its end, from a
black-and-white source and from a colour one. Each stand-in image is followed
by a guard of sentinel bytes, which must come out untouched; an image of
another size must be left as the RGB conversion made it.

On a 4D viewer the composition took the time on the screen alone, and left the
others in grey: it takes every time, with the only time of the other series or
the one of the same number, and refuses other numbers before it changes a
pixel (ViewerSeriesArithmetic.times, over FourDSeriesGuard).

The composition cut this series' window to whole numbers, which saturates or
blackens a series of small values, and read it again for each image: the ones
after the image on the screen, colour by then, went through 127/256. Every image
goes through the window that was shown, with its fraction, and shows its colours
as they are, now and when the user scrolls to it; the other series' window keeps
its fraction too. A MONOCHROME1 series, whose window the screen inverts, is
composed as its viewer shows it.

Resample, Reorient and Registration of a series in colour, or onto one,
interpolated the four bytes of each colour as one number and closed the series
for the noise that gave. Their buttons are greyed, whichever of the two series
is in colour, and the session refuses them, saying why, before the tilt is
corrected, a volume is checked or a window closed: what comes from the
reorientation offered with a fusion, from the arithmetic or from a plug-in
stops there too. The buttons of the subtraction, multiplication and division
are greyed with them: DCMPix leaves an image in colour out of the three
(test-edited-pixels-are-measured.py). -completeDragOperation: (up to the plug-ins' menu),
-resampleSeries:rescale: and the head of the registration are run as they
stand, over viewers that record what is asked of them.

-ActivateBlending: (with the body it runs under the guard) and the cases 4 to 6
of -blendWithViewer:blendingType: are copied out of ViewerFusion.swift (the
viewer keeps the selectors; before ViewerFusion they were in
ViewerController+Blending.swift), with the file's own helpers, into Swift
extensions of stand-in fusions and viewers and compiled with xcrun swiftc;
malloc and free are the harness's own, which count the buffers.

`<git revision>` as an optional argument reads the source from that revision,
the negative control.
"""
from pathlib import Path
import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
FUSION_PATH = 'Horos/Sources/ViewerFusion.swift'
VIEWER_PATH = 'Horos/Sources/ViewerController+Blending.swift'


def read(path):
    if len(sys.argv) > 1:
        shown = subprocess.run(['git', '-C', str(root), 'show', sys.argv[1] + ':' + path], capture_output=True)
        return shown.stdout.decode('utf-8') if shown.returncode == 0 else None
    return (root / path).read_text(encoding='utf-8') if (root / path).is_file() else None


# The fusion's own type, or the viewer's extension in a revision before it.
source = read(FUSION_PATH)
PATH = FUSION_PATH
if source is None:
    source, PATH = read(VIEWER_PATH), VIEWER_PATH
if source is None:
    sys.exit('FAIL: %s is missing' % PATH)
FUSION = PATH == FUSION_PATH
# Which times of two 4D series go together; a revision before it composed one time.
arithmetic = read('Horos/Sources/ViewerSeriesArithmetic.swift') or ''
start = arithmetic.find('    func times(with dropped: ViewerController)')
TIMES = arithmetic[start:arithmetic.index('\n    }\n', start) + 7] if start >= 0 else ''
# What says how two orientations lie to each other; a revision before it compared the normals in place.
MODULE = [read('Modules/IsiXImaging/Sources/' + name) for name in ('ViewGeometry/PlaneGeometry.swift', 'ViewerFusion/FusionPlanes.swift')]


def helpers(*names):
    found = ''
    for name in names:
        # An isolation attribute may precede it (the reentry counter is on
        # the main actor).
        match = re.search(r'\n(?:@\w+ )?fileprivate var %s\b[^\n]*\n' % name, source) or \
            re.search(r'\n(?:@\w+ )?fileprivate func %s\(.*?\n}\n' % name, source, re.S)
        if match is None:
            sys.exit('FAIL: the helper %s is not in %s' % (name, PATH))
        # The harness runs these on one thread: the isolation is not what it tests.
        found += match.group(0).replace('\n@MainActor ', '\n') + '\n'
    return found


if FUSION:
    start = source.index('    func activateBlending(_ bC: ViewerController!) {')
    activate = source[start:source.index('    func endBlendingType(', start)]
else:
    start = source.index('    @objc(ActivateBlending:)')
    activate = source[start:source.index('    // -blendedWindow, the getter', start)]
shared = re.search(r'\n    /// Whether a position is one point[^\n]*\n(?:    ///[^\n]*\n)*    private func shareSpace\(.*?\n    }\n', source, re.S)
if shared:
    activate += shared.group(0)
# What the viewers keep of the fusions the user agreed to.
state = read('Horos/Sources/ViewerSyncState.swift') or ''
start = state.find('    private let acceptedFusions = ')
ACCEPTED = state[start:state.index('    /// How far the user moved the series fused over', start)] if start >= 0 else ''
start = source.index('        case 4,')
composition = source[start:source.index('        case 7:', start)]

COMMON = r'''
import Foundation
import Accelerate

func check(_ c: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !c() { fputs("FAIL: \(message) (line \(line))\n", stderr); exit(1) }
}
let HorosObjCExceptionKey = "HorosObjCException"
enum HorosObjCException {
    static func perform(_ body: () -> Void) throws { body() }
    @discardableResult static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}
func _N2LogExceptionImpl(_ e: NSException, _ b: Bool, _ where: String) {}
'''

SPACES = r'''
// Parallel series of another study, and of the same study in another frame of reference.
for (study, frame) in [("2", "1.2.3"), ("1", "9.8.7")] {
    func other(_ name: String = "other") -> ViewerController {
        let viewer = ViewerController(name, study: study); viewer.horos_imageView?.curDCM?.frameofReferenceUID = frame; return viewer
    }
    let base = ViewerController("base", study: "1"), same = ViewerController("same", study: "1"), apart = other()
    func ask(_ v: ViewerController, _ o: ViewerController?, answer: Int = HorosAlertPanel.defaultResponse, asks: Int, line: Int = #line,
             _ make: (ViewerController, ViewerController?) -> Void = { $0.fusion.requestBlending($1) }) {
        HorosAlertPanel.warnings = []; HorosAlertPanel.answer = answer
        make(v, o)
        check(HorosAlertPanel.warnings.count == asks, "\(HorosAlertPanel.warnings.count) questions, not \(asks): \(HorosAlertPanel.warnings)", line: line)
    }
    // Cancel changes nothing, with a fusion on and without one.
    ask(base, apart, answer: HorosAlertPanel.alternateResponse, asks: 1)
    check(HorosAlertPanel.warnings[0].contains("different studies or frames of reference") && HorosAlertPanel.warnings[0].contains("'Point-based registration'"),
          "the warning says: \(HorosAlertPanel.warnings)")
    check(base.horos_blending == nil && apart.horos_blending == nil && !viewerSync.isFusionAccepted(of: apart, over: base), "Cancel leaves a fusion")
    ask(base, same, asks: 0)
    ask(base, apart, answer: HorosAlertPanel.alternateResponse, asks: 1)
    check(base.horos_blending === same, "Cancel undid the fusion the viewer had")
    // Continue: fused, and to be followed by position.
    ask(base, apart, asks: 1)
    check(base.horos_blending === apart && viewerSync.isFusionAccepted(of: apart, over: base), "Continue does not fuse the series by position")
    // Undone and made again by the application: not asked. By the user: asked.
    ask(base, nil, asks: 0, fuse)
    ask(base, apart, asks: 0, fuse)
    check(base.horos_blending === apart && viewerSync.isFusionAccepted(of: apart, over: base), "the fusion made again is not followed by position")
    ask(base, nil, asks: 0)
    ask(base, apart, asks: 1)
    // The viewer shows a series of some other space since.
    ask(base, nil, asks: 0, fuse)
    apart.horos_imageView?.curDCM?.frameofReferenceUID = "5.5.5"
    ask(base, apart, asks: 1, fuse)
    // One that shares the space leaves nothing agreed to.
    ask(base, same, asks: 0)
    check(!viewerSync.isFusionAccepted(of: apart, over: base) && !viewerSync.isFusionAccepted(of: same, over: base), "a fusion with nothing to agree to is kept as agreed to")
    // Registered, by either of the two; both locked by hand, and one only.
    let moved = other("moved"), fixed = other("fixed"), locked = other("locked"), free = other("free")
    moved.registered = base
    ask(base, moved, asks: 0)
    let registered = ViewerController("registered", study: "1"); registered.registered = fixed
    ask(registered, fixed, asks: 0)
    base.horos_imageView?.syncSeriesIndex = 0; locked.horos_imageView?.syncSeriesIndex = 0
    ask(base, locked, asks: 0)
    ask(base, free, asks: 1)
}
'''

ACTIVATE = COMMON + r'''
let NSAlertDefaultReturn = 1, NSAlertAlternateReturn = 0, NSAlertOtherReturn = -1
enum HorosAlertPanel {
    static let defaultResponse = 1
    static let alternateResponse = 0
    static let otherResponse = -1
    @discardableResult static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { return 1 }
    static var answer = 1
    static var warnings: [String] = []
    @discardableResult static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { warnings.append(message); return answer }
}
final class UserDefaults {
    static let standard = UserDefaults()
    func float(forKey key: String) -> Float { return 0.01 }
    func integer(forKey key: String) -> Int { return 0 }
    func bool(forKey key: String) -> Bool { return false }
    func string(forKey key: String) -> String? { return nil }
    func set(_ value: Bool, forKey key: String) {}
}
// The typed preferences ViewerFusion reads, with the values the defaults above answer.
struct PreferenceKey<Value> { let name: String }
enum ViewerPreferences {
    static let parallelPlaneTolerance = PreferenceKey<Float>(name: "PARALLELPLANETOLERANCE")
    static let copySettings = PreferenceKey<Bool>(name: "COPYSETTINGS")
    static let petCLUTForNM = PreferenceKey<Bool>(name: "clutNM")
    static let petCLUTMode = PreferenceKey<String?>(name: "PET Clut Mode")
    static let petDefaultCLUT = PreferenceKey<String?>(name: "PET Default CLUT")
    static let petBlendingCLUT = PreferenceKey<String?>(name: "PET Blending CLUT")
    static let defaultPETFusion = PreferenceKey<Int>(name: "DEFAULTPETFUSION")
    static let useFrameofReferenceUID = PreferenceKey<Bool>(name: "UseFrameofReferenceUID")
}
final class Preferences {
    subscript(key: PreferenceKey<Float>) -> Float { return 0.01 }
    subscript(key: PreferenceKey<Bool>) -> Bool { return key.name == "UseFrameofReferenceUID" }
    subscript(key: PreferenceKey<Int>) -> Int { return 0 }
    subscript(key: PreferenceKey<String?>) -> String? { return nil }
    func set(_ value: Bool, for key: PreferenceKey<Bool>) {}
}
// The fusion chooses the propagation of settings: the choice is stored, and ends what the work under way holds of the key.
final class TemporaryPreferenceHolds {
    static let standard = TemporaryPreferenceHolds()
    func choose(_ value: Bool, for key: PreferenceKey<Bool>) {}
}
final class DCMView { static func angleBetweenVector(_ a: UnsafeMutablePointer<Float>, andVector b: UnsafeMutablePointer<Float>) -> Float { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2] > 0.99 ? 0 : 1.57 } }
final class Geometry {
    var sagittal = false, turn = 0.0
    var frameofReferenceUID: String! = "1.2.3"
    func orientation(_ out: UnsafeMutablePointer<Float>) {
        let c = Float(cos(turn * .pi / 180)), s = Float(sin(turn * .pi / 180))
        let axial = [c, s, 0, -s, c, 0, 0, 0, 1], other: [Float] = [0, 1, 0, 0, 0, -1, -1, 0, 0]
        for i in 0..<9 { out[i] = sagittal ? other[i] : axial[i] }
    }
}
final class ImageView {
    var blending: ImageView? = nil
    var blendingMode = 0, syncSeriesIndex = -1
    var curDCM: Geometry? = Geometry()
    func sendSyncMessage(_ v: Int) {}
    func setBlendingFactor(_ f: Float) {}
    func display() {}
}
final class DCMPix: NSObject { var isRGB = false }
final class Slider { var isEnabled = false; var floatValue: Float = 0 }
final class TextField { var isEnabled = true; var stringValue = "" }
final class Popup { func selectItem(withTag t: Int) {} }
final class SeriesView { func setBlendingMode(_ m: Int32) {}; func activateBlending(_ v: ViewerController?, blendingFactor: Float) {} }
final class ViewerController: NSObject {
    let name: String
    var horos_blending: ViewerController? = nil
    var horos_imageView: ImageView? = ImageView()
    var horos_blendingSlider: Slider? = Slider()
    var horos_blendingPercentage: TextField? = TextField()
    var horos_blendingPopupMenu: Popup? = Popup()
    var horos_seriesView: SeriesView? = SeriesView()
    var horos_backCurCLUTMenu: String? = nil
    var horos_curCLUTMenu: String? = "No CLUT"
    var previews = 0
    var duringCLUT: (() -> Void)? = nil
    var study: String? = nil
    var resampled: ViewerController? = nil, registered: ViewerController? = nil
    func registeredViewer() -> ViewerController? { return registered }
    init(_ name: String, study: String? = nil, sagittal: Bool = false) { self.name = name; self.study = study; horos_imageView?.curDCM?.sagittal = sagittal }
    func horos_assignBlendingController(_ v: ViewerController?) { horos_blending = v }
    func blending() -> ViewerController? { return horos_blending }
    func fourDFusionRefusalReason(forOverlay v: ViewerController) -> String? { return nil }
    func studyInstanceUID() -> String? { return study }
    func fileList() -> NSMutableArray? { return nil }
    func pixList() -> NSMutableArray? { return nil }
    func imageView() -> ImageView? { return horos_imageView }
    func resampleSeries(_ v: ViewerController?, rescale: Bool) -> ViewerController? { return resampled }
    func displayWarningIfGantryTitled() {}
    func curCLUTMenu() -> String? { return horos_curCLUTMenu }
    func modality() -> String? { return "CT" }
    func applyCLUTString(_ s: String?) { duringCLUT?() }
    func buildMatrixPreview(_ b: Bool) { previews += 1 }
    func refreshMenus() {}
    var fusion: ViewerFusion { return ViewerFusion(viewer: self) }
}
final class ViewerSyncState {
ACCEPTED
}
let viewerSync = ViewerSyncState()
final class ViewerFusion {
    let viewer: ViewerController
    let preferences = Preferences(), sync = viewerSync
    var isRequested = false
    init(viewer: ViewerController) { self.viewer = viewer }
}
/// The flips and the framing of the pair: test-fused-flips-together.py and test-fused-framing-follows.py.
enum ViewerFusedPair {
    static var settled: (view: ImageView, over: ImageView?)?
    static func settleFlips(of view: ImageView) { settled = (view, view.blending) }
    static func frame(with viewer: ViewerController, fresh: Bool, starts: Bool) {}
}
HELPERS
extension EXTENDED {
ACTIVATE
}
// The fusion of a viewer, as the selectors reach it.
func fuse(_ v: ViewerController, _ other: ViewerController?) {
    FUSE
}

// Cross fusion: B shows A; fusing B into A undoes B's fusion with A.
let a = ViewerController("A", study: "1"), b = ViewerController("B", study: "1"), c = ViewerController("C", study: "1")
fuse(b, a)
check(b.horos_blending === a, "B is not fused with A")
check(!FLIPS || (ViewerFusedPair.settled?.view === b.horos_imageView && ViewerFusedPair.settled?.over === a.horos_imageView), "A is not flipped as B, over which it is drawn")
fuse(a, b)
check(a.horos_blending === b, "A is not fused with B")
check(b.horos_blending == nil, "A and B are fused with each other")

// A new fusion first undoes the previous one: A's teardown runs, then the new fusion.
a.previews = 0
fuse(a, c)
check(a.horos_blending === c, "A is not fused with C")
check(a.previews == 2, "A's previous fusion was not undone (\(a.previews) matrix previews, not 2)")

// A call the body causes indirectly is still turned away.
let d = ViewerController("D", study: "1"), e = ViewerController("E", study: "1")
a.duringCLUT = { fuse(d, e) }
fuse(a, nil)
a.duringCLUT = nil
check(a.horos_blending == nil, "A is still fused")
check(d.horos_blending == nil, "a fusion started from inside -ActivateBlending: went through")

// The guard is released.
fuse(d, e)
check(d.horos_blending === e, "the guard stays taken")

// The warning that the planes are not parallel, answered in each way, with
// another fusion on and without one.
for study in ["1", "2"] {   // the sagittal series is of the same study, or of another
    for fusedBefore in [false, true] {
        let axial = ViewerController("axial", study: "1"), other = ViewerController("other", study: "1")
        let sagittal = ViewerController("sagittal", study: study, sagittal: true)
        if fusedBefore { fuse(axial, other) }
        axial.horos_curCLUTMenu = "Hot"; axial.horos_backCurCLUTMenu = "Grey"
        let before = axial.horos_blending, drawn = axial.horos_imageView?.blending
        HorosAlertPanel.warnings = []; HorosAlertPanel.answer = HorosAlertPanel.alternateResponse
        for time in 1...2 {
            axial.previews = 0
            fuse(axial, sagittal)
            check(HorosAlertPanel.warnings.count == time, "the fusion asked for again after Cancel shows no warning")
            check(axial.horos_blending === before && axial.horos_imageView?.blending === drawn,
                  fusedBefore ? "Cancel undid the fusion the viewer had" : "Cancel left the viewer registered as fused")
            check(axial.horos_curCLUTMenu == "Hot" && axial.horos_backCurCLUTMenu == "Grey" && axial.previews == 0,
                  "Cancel changed the colour table of the viewer")
        }
        if study == "1" {
            HorosAlertPanel.answer = HorosAlertPanel.defaultResponse
            fuse(axial, sagittal)
            check(axial.horos_blending === before, "a resampling that could not be done changed the fusion")
            let reoriented = ViewerController("reoriented", study: "1")
            axial.resampled = reoriented
            fuse(axial, sagittal)
            check(axial.horos_blending === reoriented && axial.horos_imageView?.blending === reoriented.horos_imageView, "Reorient & Fusion does not fuse the reoriented series")
            fuse(axial, nil)
            HorosAlertPanel.answer = HorosAlertPanel.otherResponse
        } else {
            HorosAlertPanel.answer = HorosAlertPanel.defaultResponse
        }
        fuse(axial, sagittal)
        check(axial.horos_blending === sagittal && axial.horos_imageView?.blending === sagittal.horos_imageView, "Fusion, or Continue, does not fuse the series")
    }
}

// Series of one plane turned within it: a warning of its own, with the reorientation within a study.
// Between studies another comes first, on what the positions are.
for (turn, study, warnings) in [(0.0, "1", 0), (0, "2", 1), (5, "1", 1), (8, "2", 2), (180, "1", 1)] {
    let base = ViewerController("base", study: "1"), turned = ViewerController("turned", study: study)
    turned.horos_imageView?.curDCM?.turn = turn
    HorosAlertPanel.warnings = []; HorosAlertPanel.answer = study == "1" ? HorosAlertPanel.otherResponse : HorosAlertPanel.defaultResponse
    fuse(base, turned)
    check(base.horos_blending === turned, "a series turned by \(turn) degrees is not fused when the user goes on")
    check(HorosAlertPanel.warnings.count == warnings, "\(turn) degrees within the plane: \(HorosAlertPanel.warnings.count) warnings, not \(warnings)")
    if turn != 0 {
        let text = HorosAlertPanel.warnings[warnings - 1]
        check(text.contains("within the plane") && text.contains(study == "1" ? "'Reorient'" : "'Point-based registration'"), "the warning says: \(text)")
    }
}

SPACES
print("ok")
'''.replace('SPACES', SPACES if FUSION else '').replace('ACCEPTED', ACCEPTED).replace('HELPERS', helpers('noActivateBlendingReentry', 'objcIsEqualToString', 'fusionPlanes' if MODULE[1] else 'normalsAngle', 'blendingPercentageString')) \
   .replace('ACTIVATE', activate) \
   .replace('FLIPS', 'false' if len(sys.argv) > 1 else 'true') \
   .replace('EXTENDED', 'ViewerFusion' if FUSION else 'ViewerController') \
   .replace('FUSE', 'v.fusion.activateBlending(other)' if FUSION else 'v.activateBlending(other)')

COMPOSE = COMMON + r'''
var live = 0
func malloc(_ size: Int) -> UnsafeMutableRawPointer? { live += 1; return UnsafeMutableRawPointer.allocate(byteCount: Swift.max(size, 1), alignment: 16) }
func free(_ p: UnsafeMutableRawPointer?) { if let p { live -= 1; p.deallocate() } }
// Past each image's pwidth * pheight floats, a guard of sentinel bytes, larger
// than any image of the harness: a write past the image lands there.
let guardFloats = 1024, sentinel: UInt8 = 0xA5
final class DCMPix: NSObject {
    let pwidth: Int, pheight: Int
    var isRGB = false, displayInverted = false
    var wl: Float = 100, ww: Float = 200
    var fImage: UnsafeMutablePointer<Float>!
    init(value: Float, width: Int = 6, height: Int = 5, rgb: Bool = false) {
        pwidth = width; pheight = height
        fImage = UnsafeMutablePointer<Float>.allocate(capacity: width * height + guardFloats)
        fImage.initialize(repeating: value, count: width * height)
        memset(fImage + width * height, Int32(sentinel), guardFloats * 4)
        if rgb { isRGB = true; memset(fImage, 120, width * height * 4) }
    }
    // Same byte count: pwidth * pheight floats are pwidth * pheight ARGB pixels.
    func convertToRGB(mode: Int, level: Float, window: Float) {
        converted = [level, window]
        isRGB = true; wl = 127; ww = 256
        memset(fImage, 0, pwidth * pheight * 4)
    }
    func convert(toRGB mode: Int, _ cwl: Int, _ cww: Int) { convertToRGB(mode: mode, level: Float(cwl), window: Float(cww)) }
    var converted: [Float] = []
    func changeWLWW(_ wl: Float, _ ww: Float) { self.wl = wl; self.ww = ww }
    func byte(_ i: Int) -> UInt8 { return UnsafeMutableRawPointer(fImage).load(fromByteOffset: i, as: UInt8.self) }
    var guardIntact: Bool { return (0 ..< guardFloats * 4).allSatisfy { byte(pwidth * pheight * 4 + $0) == sentinel } }
    var untouched: Bool { return (0 ..< pwidth * pheight * 4).allSatisfy { byte($0) == 0 } }
}
final class ImageView: NSObject {
    var needsDisplay = false
    var curDCM: DCMPix?
    var windowLevelState = (level: Float(100), width: Float(200))
    func getWLWW(_ wl: UnsafeMutablePointer<Float>, _ ww: UnsafeMutablePointer<Float>) { wl.pointee = curDCM?.wl ?? 100; ww.pointee = curDCM?.ww ?? 200 }
    func loadTextures() {}
}
typealias DCMView = ImageView
enum WindowRendering {
    static func invert(_ picture: UnsafeMutablePointer<UInt8>, count: Int) { for i in 0..<count { picture[i] = 255 - picture[i] } }
}
final class SeriesView { let views: NSArray; init(_ view: ImageView) { views = [view] }; func imageViews() -> NSArray? { views } }
final class ViewerController: NSObject {
    var phases: [NSMutableArray]
    var list: NSMutableArray { phases[0] }
    var horos_curMovieIndex: Int16 = 0
    var horos_movieCount: Int { phases.count }
    var horos_imageView: ImageView? = ImageView()
    var horos_seriesView: SeriesView? { horos_imageView.map(SeriesView.init) }
    init(images: Int, value: Float, width: Int = 6, height: Int = 5, rgb: Bool = false) {
        phases = [NSMutableArray(array: (0..<images).map { _ in DCMPix(value: value, width: width, height: height, rgb: rgb) })]
    }
    /// A 4D viewer: an image of each value, one per time, showing time `shown`.
    init(times: [Float], shown: Int16) {
        phases = times.map { NSMutableArray(object: DCMPix(value: $0)) }
        horos_curMovieIndex = shown
    }
    func horos_pixList(at i: Int) -> NSMutableArray? { return phases[i] }
    func pixList() -> NSMutableArray? { return phases[Int(horos_curMovieIndex)] }
}
var refusals: [String] = []
struct ViewerSeriesArithmetic {
    let viewer: ViewerController, preferences: Int, title: String
    func refuse(_ reason: String) { refusals.append(reason) }
TIMES
}
HELPERS
extension ViewerController {
    func compose(withViewer bc: ViewerController!, blendingType: Int32) {
        // ViewerFusion's code names the viewer it works for.
        let viewer = self, preferences = 0
        _ = (viewer, preferences)
        var i = 0
        switch blendingType {
COMPOSITION
        default:
            break
        }
        _ = i
    }
}

// A black-and-white source: its 8-bit buffers are freed.
let host = ViewerController(images: 4, value: 0), source = ViewerController(images: 4, value: 150)
host.compose(withViewer: source, blendingType: 4)
check(live == 0, "\(live) 8-bit buffers of the black-and-white source are never freed")
for case let p as DCMPix in host.list { check(p.isRGB && p.byte(1) > 0 && p.byte(2) == 0, "the green channel is not composed") }

// A source with fewer images: the images past its end are converted and left alone.
let longer = ViewerController(images: 5, value: 0), shorter = ViewerController(images: 2, value: 150)
longer.compose(withViewer: shorter, blendingType: 5)
check(live == 0, "\(live) 8-bit buffers are never freed")
for (i, p) in (longer.list as! [DCMPix]).enumerated() {
    check(p.isRGB, "image \(i) is not converted to RGB")
    check((p.byte(2) > 0) == (i < 2), "image \(i): blue channel \(p.byte(2))")
}

// A larger source, black-and-white and colour, in each channel: nothing is
// written past this image's buffer, and the image is left as converted.
for rgb in [false, true] {
    for type: Int32 in [4, 5, 6] {
        let small = ViewerController(images: 2, value: 0), large = ViewerController(images: 2, value: 150, width: 12, height: 10, rgb: rgb)
        small.compose(withViewer: large, blendingType: type)
        check(live == 0, "\(live) 8-bit buffers are never freed")
        for (i, p) in (small.list as! [DCMPix]).enumerated() {
            check(p.guardIntact, "type \(type), \(rgb ? "colour" : "black-and-white") source of 12 x 10 on 6 x 5: image \(i) written past its buffer")
            check(p.isRGB && p.untouched, "type \(type): image \(i) is composed with an image of another size")
        }
    }
}

// A smaller source is not composed either: its pixels would land on the wrong rows.
let wide = ViewerController(images: 1, value: 0, width: 12, height: 10), narrow = ViewerController(images: 1, value: 150)
wide.compose(withViewer: narrow, blendingType: 4)
check(live == 0, "\(live) 8-bit buffers are never freed")
for case let p as DCMPix in wide.list { check(p.guardIntact && p.isRGB && p.untouched, "a 12 x 10 image is composed with a 6 x 5 one") }

// Images of the same size, from a colour source, still compose (and stay inside).
let plain = ViewerController(images: 2, value: 0), colour = ViewerController(images: 2, value: 0, rgb: true)
plain.compose(withViewer: colour, blendingType: 4)
for case let p as DCMPix in plain.list { check(p.guardIntact && p.byte(0) == 120 && p.byte(3) == 120, "the colour source is not composed") }

// A 4D viewer: every time is composed, whichever is on the screen.
func green(_ viewer: ViewerController) -> [UInt8] { viewer.phases.map { ($0[0] as! DCMPix).isRGB ? ($0[0] as! DCMPix).byte(1) : 255 } }
let single = ViewerController(times: [150], shown: 0), level = green({ let v = ViewerController(times: [0], shown: 0); v.compose(withViewer: single, blendingType: 4); return v }())[0]
let dynamic = ViewerController(times: [0, 0, 0], shown: 1)
dynamic.compose(withViewer: single, blendingType: 4)
check(level > 0 && level < 255 && green(dynamic) == [level, level, level], "the times of a 4D viewer after the composition: \(green(dynamic))")
check(dynamic.horos_curMovieIndex == 1, "the viewer shows another time")
// With as many times, each with its own; the source is black at the second.
let paired = ViewerController(times: [0, 0, 0], shown: 2)
paired.compose(withViewer: ViewerController(times: [150, -1000, 150], shown: 0), blendingType: 4)
check(green(paired) == [level, 0, level], "the times are not composed one with one: \(green(paired))")
// With another number of times: refused, nothing converted.
let uneven = ViewerController(times: [0, 0, 0], shown: 0)
uneven.compose(withViewer: ViewerController(times: [150, 150], shown: 0), blendingType: 4)
check(green(uneven) == [255, 255, 255] && refusals.count == 1, "series of 3 and 2 times are composed: \(green(uneven)), \(refusals)")
// A viewer of one time takes the one on the screen.
let still = ViewerController(times: [0], shown: 0)
still.compose(withViewer: ViewerController(times: [-1000, 150], shown: 1), blendingType: 4)
check(green(still) == [level] && refusals.count == 1 && live == 0, "a viewer of one time does not take the time on the screen")

// Every image goes through the window that was shown, wherever the image on the screen is.
for shown in 0..<3 {
    let series = ViewerController(images: 3, value: 0), over = ViewerController(images: 3, value: 0.6)
    for case let p as DCMPix in series.list { p.wl = 1.25; p.ww = 2.5 }
    for case let p as DCMPix in over.list { p.wl = 0.5; p.ww = 1 }
    let view = series.horos_imageView!
    view.curDCM = (series.list[shown] as! DCMPix)
    view.windowLevelState = (1.25, 2.5)
    series.compose(withViewer: over, blendingType: 4)
    for (i, p) in (series.list as! [DCMPix]).enumerated() {
        check(p.converted == [1.25, 2.5], "image \(shown) shown: image \(i) is converted through \(p.converted)")
        check(p.wl == 127 && p.ww == 256, "image \(shown) shown: the colours of image \(i) are seen through \(p.wl)/\(p.ww)")
        check(abs(Int(p.byte(1)) - 153) <= 1, "0.6 of the other series, in a window of 0 to 1, is \(p.byte(1))")
    }
    check(view.windowLevelState == (127, 256), "the view carries \(view.windowLevelState) to the next image")
}
// A MONOCHROME1 source goes in inverted, in each channel.
for type: Int32 in [4, 5, 6] {
    let series = ViewerController(images: 2, value: 0), over = ViewerController(images: 2, value: 0.8)
    for case let p as DCMPix in over.list { p.wl = 0.5; p.ww = 1; p.displayInverted = true }
    series.compose(withViewer: over, blendingType: type)
    for case let p as DCMPix in series.list { check(abs(Int(p.byte(Int(type) - 3)) - 51) <= 1, "0.8 of a MONOCHROME1 series is \(p.byte(Int(type) - 3)), not 51") }
}
// Images that were colour already keep the window the user gave them.
let coloured = ViewerController(images: 2, value: 0, rgb: true)
for case let p as DCMPix in coloured.list { p.wl = 90; p.ww = 180 }
coloured.horos_imageView!.curDCM = (coloured.list[0] as! DCMPix)
coloured.compose(withViewer: ViewerController(images: 2, value: 150), blendingType: 4)
for case let p as DCMPix in coloured.list { check(p.converted.isEmpty && p.wl == 90 && p.ww == 180, "a colour image loses its window") }
print("ok")
'''.replace('HELPERS', helpers('cLong') if 'func cLong(' in source else '').replace('COMPOSITION', composition).replace('TIMES\n', TIMES + '\n')

PANEL = r'''
import AppKit

func check(_ c: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !c() { fputs("FAIL: \(message) (line \(line))\n", stderr); exit(1) }
}
@MainActor var events: [String] = []
@MainActor enum HorosAlertPanel {
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) { events.append(message) }
}
final class DCMPix {
    let isRGB: Bool, pwidth = 64, pheight = 64
    init(isRGB: Bool) { self.isRGB = isRGB }
    func orientation(_ v: UnsafeMutablePointer<Float>) { for i in 0..<9 { v[i] = i % 4 == 0 ? 1 : 0 } }
    func orientationDouble(_ v: UnsafeMutablePointer<Double>) { for i in 0..<9 { v[i] = i % 4 == 0 ? 1 : 0 } }
}
@MainActor final class DCMView {
    let curDCM: DCMPix?
    init(_ pix: DCMPix) { curDCM = pix }
    func sendSyncMessage(_ inc: Int) {}
}
@MainActor final class ViewerController {
    let list: NSMutableArray, study: String, horos_imageView: DCMView?
    var horos_blendingTypeWindow: NSWindow?, horos_blendedWindow: ViewerController?
    var blendingTypeMultiply: NSButton?, blendingTypeSubtract: NSButton?, blendingResample: NSButton?, blendingTypeRGB: NSSegmentedControl?
    /// `colours`: whether each image is in colour; the first one is on the screen.
    init(_ colours: [Bool], study: String = "1") {
        let images = colours.map(DCMPix.init)
        (list, self.study, horos_imageView) = (NSMutableArray(array: images), study, DCMView(images[0]))
    }
    func pixList() -> NSMutableArray! { list }
    func imageView() -> DCMView? { horos_imageView }
    func studyInstanceUID() -> String! { study }
    func adjustSlider() {}
    func displayWarningIfGantryTitled() { events.append("tilt") }
    func isDataVolumicIn4D(_ all: Bool) -> Bool { events.append("volume"); return true }
    func computeInterval() -> Float { 1 }
    /// The sheet, with a button for each blending type of ViewerPanels.xib.
    func horosLoadViewerPanels() {
        guard horos_blendingTypeWindow == nil else { return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        horos_blendingTypeWindow = window
        for type in [1, 2, 3, 7, 10, 11, 12, 13] {
            let button = NSButton()
            button.tag = type
            window.contentView?.addSubview(button)
        }
        (blendingTypeSubtract, blendingTypeMultiply, blendingResample) = (button(2), button(3), button(11))
        blendingTypeRGB = NSSegmentedControl()
        window.contentView?.addSubview(blendingTypeRGB!)
    }
    func button(_ type: Int) -> NSButton? { horos_blendingTypeWindow?.contentView?.viewWithTag(type) as? NSButton }
    var greyed: [Int] { [1, 2, 3, 7, 10, 11, 12, 13].filter { button($0)?.isEnabled == false } }
}
func viewerSameString(_ a: String?, _ b: String?) -> Bool { a == b }
func viewerIsEqualToString(_ a: String?, _ b: String?) -> Bool { a == b }
enum PointRegistration { static func orientationTransform(sensor: [Float], model: [Float]) -> [Double] { [Double](repeating: 0, count: 12) } }
@MainActor final class ITKTransform {
    let viewer: ViewerController
    init?(viewer: ViewerController) { self.viewer = viewer }
    func computeAffineTransform(withParameters p: UnsafeMutablePointer<Double>?, resampleOnViewer v: ViewerController, rescale: Bool) -> ViewerController? {
        events.append("resampled"); return ViewerController([false])
    }
}
@MainActor struct ViewerRegistrationSession {
    unowned let viewer: ViewerController
SESSION
        events.append("registered")
    }
}
@MainActor final class ViewerFusion {
    static let divisionBlendingType: Int32 = 13
    let viewer: ViewerController
    init(viewer: ViewerController) { self.viewer = viewer }
DROP
    }
}

@MainActor func run() {
    let refusal = ["Color images cannot be resampled to another orientation."]
    let grey = [false, false], colour = [true, true]
    for (own, dropped) in [(grey, grey), (colour, grey), (grey, colour), (colour, colour), (grey, [false, true])] {
        let viewer = ViewerController(own), other = ViewerController(dropped), name = "\(dropped) dropped on \(own)"
        let isGrey = own == grey && dropped == grey
        ViewerFusion(viewer: viewer).completeDragOperation(other)
        check(viewer.greyed == (isGrey ? [] : GREYED), "\(name): the buttons \(viewer.greyed) are greyed")
        // The sheet is the viewer's own: a series in grey dropped next has the buttons again.
        if own == grey {
            ViewerFusion(viewer: viewer).completeDragOperation(ViewerController(grey))
            check(viewer.greyed == [], "\(name): \(viewer.greyed) stay greyed for the next series")
        }
        for rescale in [true, false] {
            events = []
            let made = ViewerRegistrationSession(viewer: viewer).resample(other, rescale: rescale)
            check((made != nil) == isGrey, "\(name): \(made == nil ? "not resampled" : "resampled")")
            check(isGrey ? events == ["tilt", "tilt", "volume", "volume", "resampled"] : events == refusal, "\(name): the resampling does \(events)")
        }
        events = []
        ViewerRegistrationSession(viewer: viewer).register(moving: other)
        check(isGrey ? events == ["volume", "volume", "registered"] : events == refusal, "\(name): the registration does \(events)")
    }
    // Between two studies Resample is greyed as before, and nothing else.
    let viewer = ViewerController(grey)
    ViewerFusion(viewer: viewer).completeDragOperation(ViewerController(grey, study: "2"))
    check(viewer.greyed == [11], "the buttons \(viewer.greyed) are greyed between two studies")
}
MainActor.assumeIsolated { run() }
print("ok")
'''


def panel():
    session = read('Horos/Sources/ViewerRegistrationSession.swift')

    def part(text, first, end):
        start = text.index(first)
        return text[start:text.index(end, start)]
    parts = [part(session, '    func resample(_ movingViewer', '    /// Point-based registration of')]
    parts += [part(session, signature, '\n    }\n') + '\n    }\n' for signature in (
        '    private func isVolumic(', '    private func firstSliceOrientation(', '    static func isColour(', '    private func refusesColour(') if signature in session]
    parts.append(part(session, '    func register(moving', '        // The point ROIs of this viewer (fixed)'))
    return (PANEL.replace('SESSION\n', '\n'.join(parts))
            .replace('DROP\n', part(source, '    func completeDragOperation(', '        // Prepare the menu of the fusion plug-ins.'))
            .replace('GREYED', '[2, 3, 7, 11, 12, 13]'))


failures = []
with tempfile.TemporaryDirectory() as work:
    for name, program in (('activate', ACTIVATE), ('compose', COMPOSE), *([('panel', panel())] if FUSION else [])):
        path = Path(work) / (name + '.swift')
        path.write_text(program)
        binary = Path(work) / name
        sources = [str(path)]
        if name == 'activate' and MODULE[1]:
            # Beside other files, the one with the top-level code is main.swift.
            path.rename(Path(work) / 'main.swift')
            sources = [str(Path(work) / 'main.swift')]
            for index, text in enumerate(MODULE):
                (Path(work) / ('Module%d.swift' % index)).write_text(text)
                sources.append(str(Path(work) / ('Module%d.swift' % index)))
            sources.append(str(root / 'Horos/Sources/ViewerReferenceLines.swift'))
        if name == 'compose':
            path.rename(Path(work) / 'main.swift')
            sources = [str(Path(work) / 'main.swift'), str(root / 'Horos/Sources/FourDSeriesGuard.swift')]
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', *sources, '-o', str(binary)], capture_output=True, text=True)
        if built.returncode:
            sys.exit('FAIL: the %s harness does not build:\n%s' % (name, built.stderr[-4000:]))
        ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
        if ran.returncode:
            reason = next((line for line in ran.stderr.splitlines() if 'FAIL' in line or 'NSRangeException' in line),
                          'exited with %d' % ran.returncode)
            failures.append('%s: %s' % (name, reason.replace('FAIL: ', '')))

if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    sys.exit(1)
print('ok: -ActivateBlending: undoes both fusions it replaces, asks before it fuses two studies or frames of reference, changes nothing when a warning is cancelled, and the RGB composition frees its buffers, stops at the source\'s end, takes every time of a 4D viewer '
      'and never writes past this image\'s buffer; a series in colour is neither resampled nor registered, and the sheet greys what would')
