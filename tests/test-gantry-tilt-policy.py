#!/usr/bin/env python3
"""The gantry tilt question has "Do not ask again", and the 3D views say when a tilt was corrected.

Every 3D entry of a tilted series asked whether to correct it. The question
(HorosGantryTiltPolicy) now has a suppression check: the answer given with it
becomes the policy - always correct, never correct - kept in
GantryTiltCorrectionPolicy, which a popup of the 3D preferences shows and sets
back to Ask. A corrected series is recorded for its 2D viewer, and its 3D
views draw "Tilt corrected (x°)" in the lower left corner: the VR family
(VR, MIP, endoscopy) as a text actor of the overlay, the views drawn as 2D
images (MPR, curved MPR, orthogonal MPR) above their lower left lines. A viewer
whose series found the tilt again (reverted) has no mark. The record is of the
slices: it does not go on to the next series of the window, follows a change
of plane of the corrected one, and stays with a 3D window that keeps it.

The correction takes every time point of a 4D series, whichever is shown, or
none of them: the 3D windows play them all under one mark.

A series in colour is refused before a slice is transformed: its pixels are
the bytes of a colour, and were interpolated as numbers.

The policy's answer logic is compiled from the source and run, and so are the
correction of a viewer's series and the record of it, over stand-ins of the
viewer and its slices; the rest is checked in the sources and the catalogs.

`--correction <file>` compiles that copy of ViewerController+GantryTilt.swift
instead, and `--policy <file>` that of GantryTiltPolicy.swift: a former one
fails.
"""
from pathlib import Path
import json
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402
failures = []
policy = Path(sys.argv[sys.argv.index('--policy') + 1] if '--policy' in sys.argv else root / 'Horos/Sources/GantryTiltPolicy.swift').read_text()
viewer = (((root / 'Horos/Sources/ViewerController.m').read_bytes()) if (root / 'Horos/Sources/ViewerController.m').exists() else b'').decode('latin1')
interval = (root / 'Horos/Sources/ViewerController+SliceInterval.swift').read_text()
# The VR view builds its volume in VRView+Volume.swift, an extension of the
# Swift class.
vr = (root / 'Horos/Sources/VRView+Volume.swift').read_text()
text = (root / 'Horos/Sources/DCMView+WindowLevel+Coordinates.swift').read_text()
pane = (root / 'Preference Panes/OSI3DPreferencePane/OSI3DPreferencePane.swift').read_text()
import default_preferences  # noqa: E402
defaults = default_preferences.registered()

# --- the answer logic, run ---------------------------------------------------
enum = policy[policy.index('    @objc public enum Policy: Int {'):policy.index('    @objc public static var policy: Policy {')]
answer = policy[policy.index('    public static func policy(afterCorrecting'):policy.index('    /// Asks, unless the policy already answers')]
driver = 'import Foundation\nenum P {\n' + enum.replace('@objc public enum', 'enum') + '\n' + answer.replace('public static', 'static') + '''}
for current in [P.Policy.ask] {
  for correct in [true, false] { for remember in [true, false] {
    print("\\(correct) \\(remember) \\(P.policy(afterCorrecting: correct, remember: remember, current: current).rawValue)")
  } }
}
'''
with tempfile.TemporaryDirectory(prefix='horos-tilt-') as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(driver)
    built = subprocess.run(['xcrun', 'swiftc', str(work / 'main.swift'), '-o', str(work / 'tilt')], capture_output=True, text=True)
    if built.returncode:
        failures.append('the answer logic does not compile:\n' + built.stderr[-1500:])
    else:
        out = subprocess.run([str(work / 'tilt')], capture_output=True, text=True, timeout=60).stdout.split('\n')
        if out[:4] != ['true true 1', 'true false 0', 'false true 2', 'false false 0']:
            failures.append('a remembered Yes is not "always" or a remembered No not "never": %r' % out[:4])

# --- the correction of a series, run -----------------------------------------
record = policy[policy.index('    // MARK: Corrected '):policy.index('    /// The text of the mark, with the angle corrected.')]
record = re.sub(r' *@objc\([^)\n]*\)\n', '', record)
CORRECTION = r'''
import AppKit
import IsiXImaging

var failures = 0
func check(_ condition: Bool, _ what: String) { if !condition { failures += 1; print("FAIL: " + what) } }

/// A slice of 1 x 40 pixels of 1 mm, acquired under a tilted gantry.
final class DCMPix: NSObject {
    let pwidth = 1, pheight = 40, pixelSpacingX = 1.0, pixelSpacingY = 1.0
    let fImage = UnsafeMutablePointer<Float>.allocate(capacity: 40)
    var originX = 0.0, originY = 0.0, originZ = 0.0, sliceInterval = 2.0, isRGB = false
    var vectors: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    var overlayLayer: OverlayLayer?, gantryTiltDegrees: Float?, gantryTiltShift = CGVector.zero
    func pixelsWereEdited() {}
    func orientationDouble(_ v: UnsafeMutablePointer<Double>) { for i in 0..<9 { v[i] = vectors[i] } }
    func setOriginDouble(_ o: UnsafeMutablePointer<Double>) { (originX, originY, originZ) = (o[0], o[1], o[2]) }
    /// Where the bright pixel is.
    var bright: Int { (0..<40).firstIndex { fImage[$0] > 0 } ?? -1 }
    var origin: [Double] { [originX, originY, originZ] }

    /// Slice `z` of a time point: each lies 3 mm further along its columns
    /// than the one before, and shows the same point of the patient.
    init(z: Int, sliding: Bool = true) {
        fImage.update(repeating: 0, count: 40)
        (originY, originZ) = (sliding ? 3 * Double(z) : 0, 2 * Double(z))
        fImage[20 - Int(originY)] = 100
    }
}

/// The transform: the pixels move as far as the slice lies from the model in its plane.
@MainActor enum ITKTransform {
    static var failsAt = -1, calls = 0
    static func reorient2Dimage(_ parameters: UnsafeMutablePointer<Double>, firstObject: DCMPix, firstObjectOriginal: DCMPix,
                                length: UnsafeMutablePointer<Int>) -> UnsafeMutablePointer<Float>? {
        defer { calls += 1 }
        if calls == failsAt { return nil }
        let moved = malloc(40 * 4)!.assumingMemoryBound(to: Float.self), by = Int(firstObjectOriginal.originY - firstObject.originY)
        for y in 0..<40 { moved[y] = (0..<40).contains(y - by) ? firstObjectOriginal.fImage[y - by] : 0 }
        length.pointee = 40 * 4
        return moved
    }
}
@MainActor enum HorosAlertPanel {
    static var alerts = 0
    static func runInformational(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) { alerts += 1 }
}
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ place: String) {}

@MainActor public final class ViewerController: NSObject {
    var phases: [[DCMPix]], horos_curMovieIndex = 0, horos_titledGantryDegrees: Float = 0, titledGantry = false, steps = 0, expected = 0
    init(_ phases: [[DCMPix]]) { self.phases = phases; super.init(); computeInterval() }
    var horos_movieCount: Int { phases.count }
    func horos_pixArray(_ index: Int) -> [DCMPix] { phases[index] }
    func pixList() -> NSMutableArray { NSMutableArray(array: phases[horos_curMovieIndex]) }
    func startWaitProgressWindow(_ message: String, _ count: Int) -> Any? { (steps, expected) = (0, count); return nil }
    func waitIncrement(by window: Any?, _ count: Int) { steps += count }
    func endWaitWindow(_ window: Any?) {}
    func needsDisplayUpdate() {}
    /// Measures the tilt of the first time point, as the viewer does.
    @discardableResult func computeInterval() -> Float {
        titledGantry = phases[0][2].originY != phases[0][1].originY
        if titledGantry { horos_titledGantryDegrees = 56 }
        return 0
    }
}

/// A 3D window: the slices it was opened on, and its 2D viewer.
@MainActor final class Window3DController {
    let slices: NSMutableArray, opener: ViewerController
    init(on viewer: ViewerController) { (slices, opener) = (viewer.pixList(), viewer) }
    func pixList() -> NSMutableArray! { slices }
    func viewer() -> ViewerController! { opener }
}

/// The ROIs of the viewer, which test-dicom-tag-sorting.py runs: asked before
/// the correction and told after it.
@MainActor struct GantryTiltROIs {
    static var followed: [Bool] = []
    let viewer: ViewerController
    init(of viewer: ViewerController) {
        self.viewer = viewer
        check(viewer.phases.joined().allSatisfy { $0.gantryTiltShift == .zero }, "the ROIs were asked for once the slices were moved")
    }
    func follow() { Self.followed.append(viewer.phases.joined().contains { $0.gantryTiltShift != .zero }) }
}

@MainActor enum GantryTiltPolicy {
@@RECORD@@
}
@@CORRECTION@@

@MainActor func fourD(_ count: Int = 5) -> [[DCMPix]] { (0..<3).map { _ in (0..<count).map { DCMPix(z: $0) } } }

@MainActor func run() {
    for shown in 0..<3 {
        let viewer = ViewerController(fourD())
        viewer.horos_curMovieIndex = shown
        ViewerController.correctGangtryTilt(viewer)
        for (t, phase) in viewer.phases.enumerated() {
            check(phase.map(\.origin) == (0..<5).map { [0, 6, 2 * Double($0)] }, "time \(shown) shown: the slices of time \(t) are not on the axis of its middle one: \(phase.map(\.origin))")
            check(phase.allSatisfy { $0.bright == 14 }, "time \(shown) shown: the anatomy of time \(t) is not in place: \(phase.map(\.bright))")
            check(phase.map { $0.gantryTiltShift.dy } == [-6, -3, 0, 3, 6] && phase.allSatisfy { $0.gantryTiltShift.dx == 0 },
                  "time \(shown) shown: the slices of time \(t) say they moved by \(phase.map { $0.gantryTiltShift.dy })")
            check(phase.allSatisfy { $0.sliceInterval == 0 }, "time \(shown) shown: time \(t) keeps its former interval")
        }
        check(!viewer.titledGantry, "time \(shown) shown: the question would come again")
        check(GantryTiltPolicy.correctedDegrees(of: viewer)?.floatValue == 56, "time \(shown) shown: no mark")
        check(viewer.steps == 15 && viewer.expected == 15, "time \(shown) shown: the progress is of \(viewer.steps) slices of \(viewer.expected)")
    }

    check(GantryTiltROIs.followed == [true, true, true], "the ROIs did not follow each correction: \(GantryTiltROIs.followed)")

    // A time point that cannot be corrected, for its orientation, its colour
    // or in the middle of the transforms, leaves all of them as they were.
    for case let (name, failing) in [("orientation", -1), ("colour", -1), ("the transform", 9)] {
        let viewer = ViewerController(fourD())
        if name == "orientation" { viewer.phases[2][4].vectors[4] = 0.9998 }
        if name == "colour" { for pix in viewer.phases.joined() { pix.isRGB = true } }
        (ITKTransform.calls, ITKTransform.failsAt, HorosAlertPanel.alerts) = (0, failing, 0)
        ViewerController.correctGangtryTilt(viewer)
        ITKTransform.failsAt = -1
        check(failing >= 0 || ITKTransform.calls == 0, "\(name): \(ITKTransform.calls) slices were transformed")
        let untouched = viewer.phases.allSatisfy { phase in
            phase.enumerated().allSatisfy { z, pix in pix.origin == [0, 3 * Double(z), 2 * Double(z)] && pix.bright == 20 - 3 * z && pix.sliceInterval == 2 }
        }
        check(untouched, "\(name): a time point was changed by a correction that failed")
        check(GantryTiltPolicy.correctedDegrees(of: viewer) == nil && viewer.titledGantry, "\(name): a failed correction left its mark")
        check(GantryTiltROIs.followed.count == 3 && viewer.phases.joined().allSatisfy { $0.gantryTiltShift == .zero }, "\(name): the ROIs moved")
        check(HorosAlertPanel.alerts == 1, "\(name): \(HorosAlertPanel.alerts) alerts")
    }

    // The window goes on to other series.
    let viewer = ViewerController(fourD())
    func shows(_ phases: [[DCMPix]]) { viewer.phases = phases; viewer.computeInterval() }
    func mark() -> Float? { GantryTiltPolicy.correctedDegrees(in: Window3DController(on: viewer))?.floatValue }
    ViewerController.correctGangtryTilt(viewer)
    check(mark() == 56, "a 3D window opened on the corrected series has no mark")
    let former = Window3DController(on: viewer)

    // The slices a change of plane makes are copies of those shown.
    shows(viewer.phases.map { $0.map { source in
        let copy = DCMPix(z: 0, sliding: false)
        copy.gantryTiltDegrees = source.gantryTiltDegrees
        return copy
    } })
    check(mark() == 56, "the change of plane of the corrected series lost the mark")

    shows([(0..<5).map { DCMPix(z: $0, sliding: false) }])
    check(!viewer.titledGantry && mark() == nil, "a series that was never tilted has the mark of the one before: \(mark() ?? 0)")
    check(GantryTiltPolicy.correctedDegrees(of: viewer) == nil, "the viewer says that a series never tilted was corrected")
    check(GantryTiltPolicy.correctedDegrees(in: former)?.floatValue == 56, "the 3D window that keeps the corrected series lost its mark")

    // The tilted series again, read from its files.
    shows(fourD())
    check(viewer.titledGantry && mark() == nil, "the tilted series, chosen again, has the mark before it is corrected")
    ViewerController.correctGangtryTilt(viewer)
    check(!viewer.titledGantry && mark() == 56, "corrected again, it has no mark")
    GantryTiltPolicy.clearCorrection(of: viewer)
    check(mark() == nil, "read from its files again, the series keeps the mark")
}
MainActor.assumeIsolated { run() }
exit(failures == 0 ? 0 : 1)
'''
given = sys.argv[sys.argv.index('--correction') + 1] if '--correction' in sys.argv else root / 'Horos/Sources/ViewerController+GantryTilt.swift'
correction_source = Path(given).read_text()
correction_source = correction_source[correction_source.index('/// The slices of a tilted series, brought onto'):]
with tempfile.TemporaryDirectory(prefix='horos-tilt-4d-') as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(CORRECTION.replace('@@RECORD@@', record).replace('@@CORRECTION@@', correction_source))
    flags = isix_modules.module_flags('IsiXImaging', work / 'modules')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(work / 'main.swift'), *flags, '-o', str(work / 'tilt')],
                           capture_output=True, text=True)
    if built.returncode:
        failures.append('the correction does not compile over the stand-ins:\n' + built.stderr[-3000:])
    else:
        ran = subprocess.run([str(work / 'tilt')], capture_output=True, text=True, timeout=60)
        if ran.returncode:
            failures.append('the correction of a series:\n' + (ran.stdout or 'exit %d' % ran.returncode))

# --- the wiring --------------------------------------------------------------
should = policy[policy.index('public static func shouldCorrect'):policy.index('// MARK: Corrected ')]
for needed in ('case .alwaysCorrect: return true', 'case .neverCorrect: return false', 'showsSuppressionButton = true',
               '"Do not ask again"', '.set(next.rawValue, for: ViewerPreferences.gantryTiltCorrectionPolicy)'):
    if needed not in should:
        failures.append('the question misses %s' % needed)
# -displayWarningIfGantryTitled is Swift (ViewerController+SliceInterval.swift).
at = interval.index('    @objc(displayWarningIfGantryTitled)')
warning = interval[at:interval.index('    @objc(', at + 1)]
if 'GantryTiltPolicy.shouldCorrect(degrees: horos_titledGantryDegrees)' not in warning \
        or 'ViewerController.correctGangtryTilt(self)' not in warning or 'HorosAlertPanel' in warning:
    failures.append('the 3D entry still asks without the policy')
# +correctGangtryTilt: is Swift (ViewerController+GantryTilt.swift), or in
# ViewerController.m before.
if '+ (void) correctGangtryTilt:' in viewer:
    start = viewer.index('+ (void) correctGangtryTilt:')
    correction = viewer[start:start + 1 + re.search(r'\n[-+] ?\(', viewer[start + 1:]).start()]
    recorded = 'HorosGantryTiltPolicy setCorrectedDegrees:' in correction
else:
    correction = (root / 'Horos/Sources/ViewerController+GantryTilt.swift').read_text()
    recorded = 'GantryTiltPolicy.setCorrected(degrees: viewerController.horos_titledGantryDegrees, for: viewerController)' in correction
if not recorded:
    failures.append('a corrected series is not recorded')
# The correction leaves the slices without their interval: it is worked out
# again before a 3D window is made on them, or the window takes the slice
# thickness for it, after an alert.
if 'p.sliceInterval = 0' in correction:
    closed = correction.find('viewerController.endWaitWindow(w)')
    again = correction.find('if corrected { _ = viewerController.computeInterval() }')
    if closed < 0 or again < closed or 'corrected = true' not in correction:
        failures.append('a corrected series is left without its slice interval')
if '!viewer.titledGantry' not in policy:
    failures.append('a reverted series still says it is corrected')
navigation = (root / 'Horos/Sources/ViewerController+StudyNavigation.swift').read_text()
revert = navigation[navigation.index('    func revert() -> Bool {'):navigation.index('    func revertUnlessPostprocessed()')]
order = [revert.find(step) for step in ('let rois = GantryTiltROIs(of: viewer)', 'pix.revert()', 'viewer.checkEverythingLoaded()\n        rois.follow()',
                                        'ViewerController.correctGangtryTilt(viewer)')]
if -1 in order or order != sorted(order):
    failures.append('the ROIs do not go back with the slices when the series is reverted, before it is corrected again')
if 'GantryTiltPolicy.clearCorrection(of: viewer)' not in revert:
    failures.append('a series read from its files again keeps its correction recorded')
# The slices made of corrected ones are copies of them; one read again from its file is tilted.
if 'copy.gantryTiltDegrees = gantryTiltDegrees' not in (root / 'Horos/Sources/DCMPix.swift').read_text() \
        or 'copy.gantryTiltShift = gantryTiltShift' not in (root / 'Horos/Sources/DCMPix.swift').read_text() \
        or 'self.gantryTiltShift = .zero' not in (root / 'Horos/Sources/DCMPix+Loading.swift').read_text() \
        or 'self.gantryTiltDegrees = nil' not in (root / 'Horos/Sources/DCMPix+Loading.swift').read_text():
    failures.append('the correction does not go with the copies of a slice, or stays when it is read again')
if 'GantryTiltCorrectionPolicy' not in defaults:
    failures.append('the policy is not registered')
# The VR view asks the policy; its VTK adapter makes the text and deletes it.
vr_pipeline = (root / 'Horos/Sources/Adapters/VTK/IsiXVTKVolumePipeline.mm').read_text()
vr_release = (root / 'Horos/Sources/Adapters/VTK/IsiXVTKVolumeView.mm').read_text()
asks_policy = 'GantryTiltPolicy.correctedDegrees(in: horos_controller)' in vr
hands_text = 'tilt: tiltText error:' in vr or 'tilt: tiltText) }' in vr or 'tilt: tiltMarkText()) }' in vr
if 'o->textTilt = vtkTextActor::New();' not in vr_pipeline or not asks_policy \
        or not hands_text or 'o->textTilt->Delete();' not in vr_release:
    failures.append('the VR views do not draw the mark, or leak it')
# The text is made with the view; each frame brings it up to the series, which
# Revert Series leaves tilted again.
frame = (root / 'Horos/Sources/VRView+Render.swift').read_text()
frame = frame[frame.index('    func horosRenderFrame() -> Bool {'):]
if 'self.updateTiltMark()' not in frame[:frame.index('rendered = (try?')] \
        or 'horos_vtk.setTiltText(tiltMarkText(), corner: isViewportResizable())' not in vr \
        or 'o->aRenderer->RemoveViewProp(o->textTilt);' not in vr_pipeline:
    failures.append('a 3D view keeps the mark it was made with after its series is reverted')
if 'GantryTiltPolicy.correctedDegrees(in: self.windowController() as? Window3DController)' not in text \
        or 'GantryTiltPolicy.label(degrees:' not in text or 'lowerLeftTop' not in text or '!self.is2DViewer()' not in text:
    failures.append('the MPR views do not draw the mark above their lower left lines')
row = pane[pane.index('private func addGantryTiltRow()'):]
if 'popup.bind(.selectedTag' not in row or 'GantryTiltPolicy.defaultsKey' not in row or row.count('popup.addItem') != 1 \
        or '.alwaysCorrect' not in row or '.neverCorrect' not in row:
    failures.append('the 3D preferences do not show the policy')
if 'addGantryTiltRow()' not in pane[pane.index('public override func mainViewDidLoad()'):]:
    failures.append('the row is not added')

keys = ['Tilt corrected (%0.1f°)', 'Gantry tilt:', 'Ask before opening a 3D viewer', 'Always correct', 'Never correct', 'Do not ask again']
for language in ('en', 'it-IT', 'es', 'ja-JP', 'pt-BR', 'fr', 'de', 'ko', 'hi', 'ar', 'ru', 'zh-Hans'):
    path = root / f'Horos/Resources/{language}.lproj/Localizable.strings'
    present = json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(path)]))
    missing = [k for k in keys if k not in present]
    if missing:
        failures.append('%s lacks %s' % (language, missing))

if failures:
    print('FAIL')
    for failure in failures:
        print(' -', failure)
    sys.exit(1)
print('PASS: the gantry tilt question can be answered once for all, and corrected series say so in their 3D views')
