#!/usr/bin/env python3
"""The 3D MPR and its hidden 3D view stay on one phase of a 4D series.

The planes are resliced from the phase of the window's control
(MPRController's _curMovieIndex); a 16-bit DICOM export and Volume Rendering
come from the hidden view, whose phase VRView's -setCamera: takes from the
camera it is given. Two paths gave back cameras of another phase and left the
control where it was: the export of the 4th dimension, which ends on the last
phase and put back the cameras of the first image, and an undo or a redo of a
move made in another phase. The next export then wrote a phase the window did
not show.

The export (its branch of a rotation or a batch, which stays in one phase,
left out), the undo and the redo, the change of phase and the redraw of the
planes are compiled as MPRController.swift has them and run on stand-ins of
the views and of the hidden view, with two and with four phases: after each,
the phase of the control, of the hidden view and of the current image exported
in 16 bits are one, the phase shown before.

Read from the sources: a plane of a series of two phases, whose
maxMovieIndex, the phases after the first, is 1, prepares the full-depth
capture as one of more phases does, in the 3D MPR and in the curved MPR.

    python3 tests/test-mpr-phase-after-export-and-undo.py [<git revision>]

A revision reads the sources from it instead of the tree: the negative control.
"""
import re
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
        return subprocess.run(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')
    return (ROOT / path).read_text(encoding='utf-8')


def block(text, signature):
    """The braces, and what is between them, after `signature`."""
    at = text.find(signature)
    if at < 0:
        print(f'FAIL: {signature} is not in the sources')
        sys.exit(1)
    opening = text.index('{', at + len(signature))
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[opening:index + 1]
    raise ValueError(signature)


controller = read('Horos/Sources/MPRController.swift')
export = block(controller, 'public dynamic func endDCMExportSettings(_ sender: Any!)')
export = export.replace(block(export, '} else if _dcmMode == 0'), '{}')
PIECES = {
    'export': export,
    'execute': block(controller, 'private dynamic func executeUndo(_ u: NSMutableArray!)'),
    'prepare': block(controller, 'public dynamic func prepareObject(forUndo string: String!) -> Any!'),
    'undo': block(controller, '@IBAction public override dynamic func undo(_ sender: Any!)'),
    'redo': block(controller, '@IBAction public override dynamic func redo(_ sender: Any!)'),
    'phase': block(controller, 'private func setCurMovieIndexValue(_ m: Int32)'),
    'redraw': block(controller, 'public dynamic func updateViewsAccordingToFrame(_ sender: Any!)'),
    'redrawKeeping': block(controller, 'private func updateViewsAccordingToFrame(_ sender: Any!, keeping kept: MPRDCMView?)'),
}

HARNESS = r'''
import AppKit

final class Camera: NSObject, NSCopying {
    var place: Float = 0, movieIndexIn4D = 0, forceUpdate = false
    func copy(with zone: NSZone? = nil) -> Any {
        let camera = Camera()
        camera.place = place; camera.movieIndexIn4D = movieIndexIn4D
        return camera
    }
}
enum FourDSeriesGuard { static func wrappedIndex(_ index: Int, count: Int) -> Int { ((index %% count) + count) %% count } }
enum ROITemporalStatistics {
    static func cachedValuesRemainValid(previousTimeIndex: Int, currentTimeIndex: Int, geometryUnchanged: Bool) -> Bool { true }
}
final class ROI: NSObject { func recompute() {} }
class DCMPix: NSObject {
    var annotationsDBFields: NSDictionary?
    func takeAnnotations(from other: DCMPix?, placed: Bool) {}
    func takeValueUnit(from other: DCMPix?) {} // tests/test-mpr-value-unit.py
}
final class DICOMExport {
    func setSeriesDescription(_ text: String?) {}
    func beginSeries(withNumber number: Int) {}
    func setSeriesNumber(_ number: Int) {}
}
/// The files of a series: the phase written in each, for a name.
final class SeriesExportBatch {
    var total = 0, files: [String] = [], failed = false
    @discardableResult func take(_ file: String?) -> Bool { if let file { files.append(file) } else { failed = true }; return !failed }
    func filesToImport() -> [String] { files }
}
struct ViewSecondaryCapture {
    let view: MPRDCMView
    func write(through export: DICOMExport?, size: Int32, views: [Any]?, viewsRect: [Any]?, exportSpacingAndOrigin: Bool, reportsFailure: Bool) -> [AnyHashable: Any] { [:] }
}
typealias VRView = HiddenView
/// VRView: a camera of another phase takes the view to it, and a camera read from it has its phase.
final class HiddenView {
    var phase = 0, place: Float = 0
    var exportDCM: DICOMExport?, dcmSeriesString: String?, bestRenderingMode = true
    func setCamera(_ camera: Camera?) { if let camera { phase = camera.movieIndexIn4D; place = camera.place } }
    func camera() -> Camera { let camera = Camera(); camera.movieIndexIn4D = phase; camera.place = place; return camera }
    func setLOD(_ lod: Float) {}
    func setViewSizeToMatrix3DExport() {}
    func restoreViewSizeAfterMatrix3DExport() {}
    func endRenderImageWithBestQuality() {}
    func prepareFullDepthCapture() {}
    func restoreFullDepthCapture() {}
    func exportDCMCurrentImage() -> [AnyHashable: Any]? { ["file": "\(phase)"] }
    func writeDCMCurrentImage(in16bit: Bool) -> String? { "\(phase)" }
}
final class HiddenController {
    let view: HiddenView
    init(_ view: HiddenView) { self.view = view }
    func setMovieFrame(_ phase: Int) { view.phase = phase }
}
final class MPRDCMView: NSView {
    var camera: Camera? = Camera(), angleMPR: Float = 0, pix: DCMPix? = DCMPix()
    var vrView: HiddenView?
    var viewExport: Int32 = 0, LOD: Float = 1, dontUseAutoLOD = false, curRoiList: NSMutableArray? = []
    @objc func restoreCamera() { vrView?.setCamera(camera) }
    @objc func updateViewMPR() { camera = vrView?.camera() }
    func updateViewMPR(_ computeCrossReferenceLines: Bool) { updateViewMPR() }
    func exportDCMCurrentImage(_ export: DICOMExport?, size: Int32, views: [Any]?, viewsRect: [Any]?) -> [AnyHashable: Any]? { nil }
    func exportNSImageCurrentImage(withSize size: Int32) -> NSImage? { nil }
    override func mouseMoved(with event: NSEvent?) {}
}
final class PhasedViewer { var phase = 0; func setMovieIndex(_ index: Int16) { phase = Int(index) } }
struct Key<Value> { let value: Value }
enum ReconstructionPreferences {
    static let exportMatrixFor3D = Key(value: 0), exportIncludesAllViews = Key(value: false), lastMPRExportMode = Key(value: 0)
}
struct Store {
    subscript<Value>(key: Key<Value>) -> Value { key.value }
    func set<Value>(_ value: Value, for key: Key<Value>) {}
}
final class Progress { var maxValue = 0.0 }
/// The wait window: the user cancels after `cancelsAfter` images.
final class Wait {
    static var cancelsAfter = Int.max
    var done = 0
    init?(string: String) {}
    func showWindow(_ sender: Any?) {}
    func progress() -> Progress? { Progress() }
    func increment(by step: Int) { done += step }
    func aborted() -> Bool { done >= Wait.cancelsAfter }
    func close() {}
}
enum Window3DController { static func horos_calendarMinuteOfHourPlusSecondOfMinute() -> Int { 0 } }
final class GeneratedSeriesImport {
    static let process = GeneratedSeriesImport()
    var phases: [Int] = []
    func add(_ files: [Any]) { phases = files.compactMap { Int($0 as? String ?? "") } }
}
final class QuicktimeExport {
    init?(selector target: Any, _ selector: Selector, _ count: Int) {}
    func createMovieQTKit(_ open: Bool, _ b: Bool, _ name: String?) {}
}
extension NSWindow { func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse) {} }
func addObject(_ array: NSMutableArray?, _ object: Any?) { if let object { array?.add(object) } }
final class Images { var object: NSArray?; init(_ object: NSArray?) { self.object = object } }
/// The windows of the planes and their cameras: tests/test-mpr-window-level-cameras.py runs them.
enum ReconstructionWindowLevel { static func giveToCameras(of planes: [Any?]) {}; static func giveToCameras(of planes: [Any?], inVolumeRendering: Bool) {} }
/// The slab of the cameras, which tests/test-mpr-undo-press.py runs.
enum ReconstructionSlab {
    static func inCameraUnits(_ thickness: Float, _ preferences: Store) -> Double { Double(thickness) }
    static func keepMiddle(of camera: Camera?, from thickness: Double, to newThickness: Double) {}
}
/// The deletions of ROIs, which tests/test-mpr-roi-deletion-undo.py runs.
@MainActor final class ReconstructionROIDeletion {
    func undo(in window: Any) -> Bool { false }
    func redo(in window: Any) -> Bool { false }
}
final class Button: NSObject { @objc var tag = 1 }

@MainActor final class MPRController: NSObject {
    let hidden = HiddenView()
    var hiddenVRView: HiddenView? { hidden }
    lazy var hiddenVRController: HiddenController? = HiddenController(hidden)
    let mprView1: MPRDCMView? = MPRDCMView(), mprView2: MPRDCMView? = MPRDCMView(), mprView3: MPRDCMView? = MPRDCMView()
    var curExportView: MPRDCMView?
    var window: NSWindow?, dcmWindow: NSWindow?, quicktimeWindow: NSWindow?
    var horos_windowWillClose = false, horos_FullScreenOn = false, horos_FullScreenWindow: NSWindow?
    let isInitializing = false
    var movieTimer: Timer?, quicktimeExportMode = false, qtFileArray: NSMutableArray?
    let filesListStorage = [Images(nil)]
    var _LOD: Float = 1
    var LOD: Float { get { _LOD } set { _LOD = newValue } }
    var dcmQuality: Int32 = 1, dcmFormat: Int32 = 1, _dcmMode: Int32 = 1, dcmSeriesName: String? = "phases"
    let preferenceStore = Store()
    var _maxMovieIndex: Int32, _curMovieIndex: Int32 = 0, _clippingRangeMode: Int32 = 1, _clippingRangeThickness: Float = 1
    var curMovieIndex: Int32 { get { _curMovieIndex } set { setCurMovieIndexValue(newValue) } }
    let pixListStorage: [Images]
    let fusedViewer2D: PhasedViewer? = nil, viewer2D: PhasedViewer? = PhasedViewer()
    var toolsMatrix: Any?
    var undoQueue: NSMutableArray? = [], redoQueue: NSMutableArray? = []

    init(phases: Int) {
        _maxMovieIndex = Int32(phases - 1)
        pixListStorage = (0..<phases).map { _ in Images([DCMPix()]) }
        super.init()
        for plane in [mprView1, mprView2, mprView3] { plane?.vrView = hidden }
        curExportView = mprView1
    }
    func moviePlayStop(_ sender: Any?) {}
    func setTool(_ sender: Any?) {}
    func selectedView() -> MPRDCMView? { mprView1 }
    /// The focus of a field being typed in: tests/test-mpr-scroll-reconstructions.py.
    var planeFollowedWhileTyping: MPRDCMView?
    func planePressEnded() {}
    @objc func image(forFrame cur: NSNumber!, maxFrame max: NSNumber!) -> NSImage! { nil }
    func restoreExportedROIs(_ rois: NSArray, in view: MPRDCMView?) {}

    func endDCMExportSettings(_ sender: Any!) %(export)s
    func executeUndo(_ u: NSMutableArray!) %(execute)s
    func prepareObject(forUndo string: String!) -> Any! %(prepare)s
    func undo(_ sender: Any!) %(undo)s
    func redo(_ sender: Any!) %(redo)s
    func setCurMovieIndexValue(_ m: Int32) %(phase)s
    func updateViewsAccordingToFrame(_ sender: Any!) %(redraw)s
    func updateViewsAccordingToFrame(_ sender: Any!, keeping kept: MPRDCMView?) %(redrawKeeping)s

    /// Exports the current image (1) or the 4th dimension (2): the phases of the files.
    func export(_ mode: Int32) -> [Int] {
        _dcmMode = mode
        endDCMExportSettings(Button())
        return GeneratedSeriesImport.process.phases
    }
    func move(to place: Float) {
        undoQueue?.add(prepareObject(forUndo: "mprCamera")!)
        for plane in [mprView1, mprView2, mprView3] { plane?.camera?.place = place }
        updateViewsAccordingToFrame(nil)
    }
}

var failures: [String] = []
@MainActor func expect(_ window: MPRController, phase: Int, place: Float, _ when: String) {
    let state = "\(window.pixListStorage.count) phases, \(when)"
    let planes = [window.mprView1, window.mprView2, window.mprView3].map { $0?.camera?.movieIndexIn4D ?? -1 }
    if Int(window.curMovieIndex) != phase || window.hidden.phase != phase || planes != [phase, phase, phase] {
        failures.append("\(state): the window shows phase \(window.curMovieIndex), the hidden view \(window.hidden.phase) and the cameras \(planes), not \(phase)")
    }
    if window.viewer2D?.phase != phase { failures.append("\(state): the 2D viewer is on phase \(window.viewer2D?.phase ?? -1), not \(phase)") }
    if window.mprView2?.camera?.place != place { failures.append("\(state): the planes are at \(window.mprView2?.camera?.place ?? -1), not \(place)") }
    let written = window.export(1)
    if written != [phase] { failures.append("\(state): the current image exported in 16 bits is of phase \(written), not \(phase)") }
}

@MainActor func run() {
    for phases in [2, 4] {
        for (first, cancelled) in [(0, false), (1, false), (0, true)] {
            let window = MPRController(phases: phases)
            window.move(to: 3)
            window.curMovieIndex = Int32(first)
            Wait.cancelsAfter = cancelled ? phases - 1 : .max
            let written = window.export(2)
            let expected = Array(0..<(cancelled ? phases - 1 : phases))
            if written != expected { failures.append("\(phases) phases: the 4th dimension exported \(written), not \(expected)") }
            // Cancelled on a later phase than the first when there are more than two.
            expect(window, phase: first, place: 3, "after the 4th dimension was \(cancelled ? "cancelled" : "exported") from phase \(first)")
        }
        let window = MPRController(phases: phases), last = phases - 1
        window.move(to: 5)
        window.curMovieIndex = Int32(last)
        window.undo(nil)
        expect(window, phase: last, place: 0, "after the undo of a move made in phase 0")
        window.curMovieIndex = 0
        window.redo(nil)
        expect(window, phase: 0, place: 5, "after its redo in phase 0")
    }
}
MainActor.assumeIsolated { run() }
for failure in failures { print("FAIL: " + failure) }
exit(failures.isEmpty ? 0 : 1)
'''

failures = []
for name, path in [('3D MPR', 'Horos/Sources/MPRDCMView.swift'), ('curved MPR', 'Horos/Sources/CPRMPRDCMView.swift')]:
    if not re.search(r'if \(windowControllerIvar\?\.maxMovieIndex \?\? 0\) > 0 && \(clippingRangeMode == 1[^\n]*\n\s*_vrView\?\.prepareFullDepthCapture\(\)', read(path)):
        failures.append(f'{name}: a plane of a series of two phases does not prepare its full-depth capture')

with tempfile.TemporaryDirectory(prefix='horos-mpr-phase-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(HARNESS % PIECES)
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'), '-o', str(folder / 'test')],
                           capture_output=True, text=True)
    if build.returncode:
        print(build.stderr[-5000:])
        print('FAIL: the export and the undo of the 3D MPR do not compile with the stand-ins')
        sys.exit(1)
    ran = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=120)
    failures += [line[6:] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
    if ran.returncode and not failures:
        failures.append(f'the harness ended with {ran.returncode}: ' + ran.stderr.strip()[-400:])

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: after an export of the 4th dimension, finished or cancelled, and after an undo or a redo from another phase, '
      'the 3D MPR, its hidden view and the next 16-bit export are on the phase shown')
