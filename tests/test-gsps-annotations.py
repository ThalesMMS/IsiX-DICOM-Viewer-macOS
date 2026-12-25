#!/usr/bin/env python3
"""The annotations of a presentation state are part of the view, not ROIs of the user.

The arrows, texts and circles of a DICOM presentation state are drawn as ROIs
in the lists of the images. They went on as the user's: saved with the exam
when the viewer closed, a second copy of each over the first when the state was
applied again, and those of two states together when another one was.

ViewerPresentationState applies the states, removes and keeps their marks here
as it stands, over stand-ins of the viewer, its view and its slices, with the
viewer's own ROI lists (ViewerROISlices) and the announced removal of
ViewerROIEdits. That the marks are left out of a save, at once and deferred, is
in test-dicom-tag-sorting.py, which runs the application's storage; that the
undo copies stay marks is read from the sources.

`--as-rois` compiles the states without the mark: the run fails.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import isix_modules  # noqa: E402
from sources import source_text  # noqa: E402

root = Path(__file__).resolve().parents[1]
states = source_text('ViewerPresentationState')


def member(text, start):
    """The declaration that begins with `start`, to its closing brace."""
    at = text.index(start)
    return text[at:text.index('\n    }\n', at) + 7]


# The sheet that tells what was not applied is not shown here.
MEMBERS = ('    static func annotations(of viewer', '    private static func dropAnnotations(', '    static func removeAnnotations(of viewer',
           '    static func keepAnnotations(of viewer', '    private static func shown(', '    private static func applyWindow(',
           '    static func choice(of documents', '    static func apply(_ documents: [GSPSDocument], notices',
           '    private static func turn(', '    private static func frame(')
edits = source_text('ViewerController+ROI')
edits = edits[edits.index('@MainActor enum ViewerROIEdits {'):]
state = source_text('ViewerController+ROIState')
code = r'''
import AppKit
import IsiXImaging

var failures = 0
func check(_ condition: Bool, _ what: String) { if !condition { failures += 1; print("FAIL: " + what) } }

final class ROI {
    let name: String
    var isPresentationAnnotation = false
    init(_ name: String) { self.name = name }
}
struct WindowState { mutating func mirror(level: Float, width: Float, suvConverted: Bool, factor: () -> Double) {} }
final class DCMPix {
    let fImage: UnsafeMutablePointer<Float>? = { let p = UnsafeMutablePointer<Float>.allocate(capacity: 1); p.pointee = 7; return p }()
    let frameNo = 0, pwidth = 8, pheight = 8, pixelRatio = 1.0, wl: Float = 0, ww: Float = 0, suvConverted = false
    func imageObj() -> DicomImage? { nil }
    func changeWLWW(_ level: Float, _ width: Float) {}
}
final class DicomImage {
    let uid: String
    init(_ uid: String) { self.uid = uid }
    func sopInstanceUID() -> String? { uid }
}
final class DCMView {
    var curDCM: DCMPix?, rotation: Float = 0, xFlipped = false, yFlipped = false, scaleValue: Float = 1, needsDisplay = false
    var bounds = NSRect(x: 0, y: 0, width: 80, height: 80), windowLevelState = WindowState()
    func convertToBacking(_ rect: NSRect) -> NSRect { rect }
    func setOriginX(_ x: Float, y: Float) {}
    func setWLWW(_ level: Float, _ width: Float) {}
    func windowSUVFactor() -> Double { 1 }
    func loadTextures() {}
}
enum ViewerSettingsPropagator { static func reframed(_ view: DCMView) {} }
@MainActor enum ViewerFusedPair { static func frame(with viewer: ViewerController, fresh: Bool, leads: Bool) {} }
extension NSNotification.Name {
    static let OsirixRemoveROI = NSNotification.Name("remove"), OsirixROIChange = NSNotification.Name("change")
}

@MainActor enum NSSound {
    static var beeps = 0
    static func beep() { beeps += 1 }
}

/// Two time points of two images.
@MainActor final class ViewerController {
    let view = DCMView(), window: NSWindow? = nil
    let files = [["A", "B"], ["C", "D"]].map { $0.map(DicomImage.init) }, slices = (0..<2).map { _ in [DCMPix(), DCMPix()] }
    let lists = (0..<2).map { _ in NSMutableArray(array: [NSMutableArray(), NSMutableArray()]) }
    var horos_curMovieIndex: Int16 = 0, undo = 0
    var horos_movieCount: Int { 2 }
    var horos_imageView: DCMView? { view }
    func imageView() -> DCMView { view }
    func pixList() -> [Any]? { slices[Int(horos_curMovieIndex)] }
    func fileList() -> [Any]? { files[Int(horos_curMovieIndex)] }
    func horos_roiList(at movie: Int) -> NSMutableArray? { lists[movie] }
    func add(toUndoQueue kind: String) { undo += 1 }
    func horos_reportGSPSResult(_ result: GSPSApplicationResult) {}
    func horos_presentation(_ result: GSPSApplicationResult, sop: String, frames: [NSNumber]) -> GSPSImagePresentation? {
        result.presentations.first { $0.sopInstanceUID == sop }
    }
    func horos_roi(fromAnnotation annotation: GSPSAnnotation, pix: DCMPix) -> ROI? { ROI(annotation.text ?? "") }

    init() { view.curDCM = slices[0][0] }
    func draw(_ name: String, movie: Int = 0, image: Int = 0) { (lists[movie][image] as! NSMutableArray).add(ROI(name)) }
    var names: [[String]] { lists.flatMap { list in (0..<2).map { ((list[$0] as! NSMutableArray) as! [ROI]).map(\.name) } } }
    var marks: [String] { ViewerPresentationState.annotations(of: self).map(\.name) }
}

''' + state[state.index('/// The ROI lists of one time point of a viewer'):] + r'''
@MainActor enum ViewerROIEdits {
''' + member(edits, '    static func post(') + '    @discardableResult\n' + member(edits, '    static func remove(from viewer') + r'''
}
@MainActor enum ViewerPresentationState {
    static func presentSheet(_ alert: NSAlert, on window: NSWindow) {}
''' + '\n'.join(member(states, start).replace('private ', '') for start in MEMBERS) + r'''
}

func state(_ uid: String, on sops: [String], _ texts: String...) -> GSPSDocument {
    let references = sops.map { ["ReferencedSOPInstanceUID": $0] }
    return GSPSDocument(dictionary: [
        "SOPClassUID": GSPSDocument.grayscaleSoftcopySOPClassUID, "SOPInstanceUID": uid, "ReferencedImageSequence": references,
        "GraphicAnnotationSequence": [["ReferencedImageSequence": references, "TextObjectSequence": texts.map {
            ["UnformattedTextValue": $0, "AnchorPoint": [2, 3], "AnchorPointAnnotationUnits": "PIXEL"]
        }]]])!
}

@MainActor func run() {
    var removed: [String] = [], changed: [String] = []
    let observers = [(NSNotification.Name.OsirixRemoveROI, true), (.OsirixROIChange, false)].map { name, isRemoval in
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
            let roi = (note.object as! ROI).name
            if isRemoval { removed.append(roi) } else { changed.append(roi) }
        }
    }
    defer { observers.forEach(NotificationCenter.default.removeObserver) }

    let viewer = ViewerController(), a = state("9.1", on: ["A", "B"], "arrow", "note"), b = state("9.2", on: ["A"], "other")
    viewer.draw("before")
    ViewerPresentationState.apply([a], notices: [], to: viewer)
    viewer.draw("after")
    check(viewer.names == [["before", "arrow", "note", "after"], ["arrow", "note"], [], []], "a state applied: \(viewer.names)")
    check(removed.isEmpty, "a first state removed \(removed)")

    ViewerPresentationState.apply([a], notices: [], to: viewer)
    check(viewer.names == [["before", "after", "arrow", "note"], ["arrow", "note"], [], []], "the same state twice: \(viewer.names)")
    check(removed.sorted() == ["arrow", "arrow", "note", "note"], "the marks replaced were not announced: \(removed)")

    ViewerPresentationState.apply([b], notices: [], to: viewer)
    check(viewer.names == [["before", "after", "other"], [], [], []], "another state: \(viewer.names)")

    // One that refers to none of the images changes nothing; on another time point, the marks of the first go.
    ViewerPresentationState.apply([state("9.3", on: ["Z"], "elsewhere")], notices: [], to: viewer)
    check(viewer.names[0] == ["before", "after", "other"], "a state of other images: \(viewer.names)")
    viewer.horos_curMovieIndex = 1
    ViewerPresentationState.apply([state("9.4", on: ["D"], "late")], notices: [], to: viewer)
    check(viewer.names == [["before", "after"], [], [], ["late"]], "a state of another time point: \(viewer.names)")
    check(viewer.undo == 0 && viewer.marks == ["late"], "the marks are \(viewer.marks)")

    ViewerPresentationState.removeAnnotations(of: viewer)
    check(viewer.names == [["before", "after"], [], [], []] && viewer.undo == 1, "Remove Presentation State Annotations: \(viewer.names)")
    ViewerPresentationState.removeAnnotations(of: viewer)
    ViewerPresentationState.keepAnnotations(of: viewer)
    check(viewer.undo == 1 && NSSound.beeps == 2, "a command without marks took an undo step, or said nothing")

    // Kept, they are the user's: the next state leaves them.
    viewer.horos_curMovieIndex = 0
    ViewerPresentationState.apply([a], notices: [], to: viewer)
    ViewerPresentationState.keepAnnotations(of: viewer)
    check(changed.sorted() == ["arrow", "arrow", "note", "note"] && viewer.undo == 2, "the marks kept were not announced: \(changed)")
    ViewerPresentationState.apply([b], notices: [], to: viewer)
    check(viewer.names == [["before", "after", "arrow", "note", "other"], ["arrow", "note"], [], []], "a state after the marks were kept: \(viewer.names)")
    check(viewer.marks == ["other"], "the marks are \(viewer.marks)")
}
MainActor.assumeIsolated { run() }
exit(failures == 0 ? 0 : 1)
'''
if '--as-rois' in sys.argv:
    code = code.replace('roi.isPresentationAnnotation = true', '')

failures = []
roi = source_text('ROI')
if 'snapshot?.isPresentationAnnotation = isPresentationAnnotation' not in member(roi, '    final func undoCopy() -> ROI? {'):
    failures.append('an undo brings the marks of a state back as ROIs of the user')
menu = member(states, '    static func installMenuItems() {')
for action in ('removePresentationStateAnnotations', 'keepPresentationStateAnnotations'):
    if '#selector(ViewerController.%s(_:))' % action not in menu or '@objc func %s(_ sender: Any?) {' % action not in states:
        failures.append('%s is not in the ROI menu' % action)

with tempfile.TemporaryDirectory(prefix='horos-gsps-marks-') as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(code)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(root / 'Horos/Sources/VOILookupTable.swift'),
                            str(root / 'Horos/Sources/GSPSDocument.swift'), str(work / 'main.swift'),
                            *isix_modules.module_flags('IsiXImaging', work / 'modules'), '-o', str(work / 'marks')], capture_output=True, text=True)
    if built.returncode:
        failures.append('the states do not compile over the stand-ins:\n' + '\n'.join(re.findall(r'[^\n]*error:[^\n]*', built.stderr)[:12]))
    else:
        ran = subprocess.run([str(work / 'marks')], capture_output=True, text=True, timeout=60)
        if ran.returncode:
            failures.append(ran.stdout or 'exit %d' % ran.returncode)
if failures:
    print('\n'.join('FAIL: ' + failure.removeprefix('FAIL: ') for failure in failures))
    sys.exit(1)
print('PASS: the annotations of a presentation state go with it, and are ROIs of the user only once kept')
