#!/usr/bin/env python3
"""The window of changed pixels is not recorded as the window of their series.

Invert Pixel Values, Normalize Series by ROI Mean and the conversions to RGB
and to BW change the pixels in memory alone, and move the window with them: a
normalized MR in 500/1000 goes to 1/2. That window was written to the series,
and the file's pixels, read again by Revert Series or when the series was
opened again, came up white.

An image now says when its values are not those of its file (DCMPix's
hasOtherValues), and while a viewer shows one its windows stay with it, as those
of a mask do. Compiled here over stand-ins of the viewer, the view and the
database objects: what -setWLWW:: records (DCMView+WindowLevel.swift), the
store it records with (ImagePresentationStore.swift), where the viewer keeps
its windows (ViewerController+ImageViews.swift), and the lines of DCMPix that
say, copy and drop the mark. Checked, for each way of changing the values:

- neither the window of the command nor one set afterwards reaches the series
  or its image, and both are found again on the changed pixels;
- the same in the slices copied from these, and in another plane;
- read from the files again, the images have the window of before the command,
  and the next one set is recorded;
- one image left as it was among changed ones does not record their window;
- a window dragged on the planes of the PET-CT and of the endoscopy window, which
  keep none for a viewer, does not reach the series of changed pixels either
  (OrthogonalMPRView.swift);
- a saved layout, which opens the images of the files, takes the window the
  series keeps (ViewerWorkspaceArchiver.swift), also while a mask is subtracted.

Every operation that gives an image other values sets the mark, the maps, the
masks and the series of a plugin among them, and before their viewer opens.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import isix_modules

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'


def text(name):
    return (SOURCES / f'{name}.swift').read_text(encoding='utf-8')


def part(source, signature, indent=''):
    if indent + signature not in source:
        sys.exit(f'FAIL: {signature!r} is no longer in the source; this test needs a new look')
    start = source.index(indent + signature)
    return source[start:source.index(f'\n{indent}}}\n', start) + len(indent) + 3]


pix, views = text('DCMPix'), text('ViewerController+ImageViews')
MARK = re.compile(r'^ *(?:self\.|copy\.)?(?:calculatedUnit|valuesWereReplaced) = [^\n]*\n', re.M)
declared = ''.join(re.findall(r'^    @nonobjc final var (?:calculatedUnit|valuesWereReplaced|hasOtherValues)\b[^\n]*\n', pix, re.M))
copied = ''.join(MARK.findall(pix[pix.index('copy.initParameters()'):pix.index('return copy\n')]))
dropped = ''.join(MARK.findall(part(text('DCMPix+Loading'), 'final func revertLoading(', '    ')))
taken = ''.join(MARK.findall(part(text('DCMPix+SUV'), 'final func copySUV(', '    ')))
record = part(text('DCMView+WindowLevel'), 'private func storeWindowLevelInPresentationState(').replace('private func', '@MainActor func', 1)
archiver = text('ViewerWorkspaceArchiver')
saved = archiver[archiver.index('        let pix = view.curDCM\n'):archiver.index('        var seriesUIDs')]
planes = text('OrthogonalMPRView')
dragged = planes[planes.index('            HorosObjCException.logged("-[OrthogonalMPRView mouseDraggedWindowLevel:]") {'):]
dragged = dragged[:dragged.index('\n            }\n') + 15]
members = part(views, '@MainActor static func hasOtherValues(', '    ') + part(views, '@MainActor static func derivedWindows(', '    ')

failures = []
display = text('DCMPix+Display')
for name, body in (
        ('Invert Pixel Values', part(text('ViewerPixelValues'), 'func invert()', '    ')),
        ('the conversion to BW', part(display, 'public dynamic func convert(toBW mode: Int)', '    ')),
        ('the conversion to RGB', part(display, 'private func makeColour(', '    ')),
        ('a mask series', part(text('ROIMaskSeries'), 'private func fillMask(', '    ')),
        ('the T1 map', part(text('T1FitMap'), 'private func open(', '    ')),
        ('the T2 map', text('ViewerController+T2FitMap')),
        ('a series of a plugin', part(text('IsiXViewerAdapter'), 'func openDerivedSeries(', '    '))):
    marked = body.find('.valuesWereReplaced = true')
    if marked < 0:
        marked = body.find('        valuesWereReplaced = true')
    opened = max(body.find('newWindow:::"'), body.find('ViewerController.newWindow('))
    if marked < 0 or 0 <= opened < marked:
        failures.append(f'{name} does not say that its values are not those of the files')
if 'calculatedUnit = ""' not in part(text('ViewerPixelValues'), 'func normalize(by factor: Float)', '    '):
    failures.append('a normalized series does not say that its values are calculated')
if 'hasOtherValues: ViewerImageViews.hasOtherValues(viewer)' not in text('ViewerSettingsPropagator'):
    failures.append('the propagation of the settings is not told of the images with other values')
for failure in failures:
    print('FAIL:', failure)

PROGRAM = r'''
import Foundation
import IsiXImaging

final class DicomSeries: NSObject {
    var windowWidth: NSNumber?, windowLevel: NSNumber?, scale: NSNumber?, displayStyle: NSNumber?, rotationAngle: NSNumber?
    var xFlipped: NSNumber?, yFlipped: NSNumber?, xOffset: NSNumber?, yOffset: NSNumber?
}
final class DicomImage: NSObject {
    var windowWidth: NSNumber?, windowLevel: NSNumber?, scale: NSNumber?, rotationAngle: NSNumber?
    var xFlipped: NSNumber?, yFlipped: NSNumber?, xOffset: NSNumber?, yOffset: NSNumber?
}
enum HorosObjCException { static func logged(_ context: String, _ body: () -> Void) { body() } }
final class DCMPix: NSObject {
<DECLARED>
    var suvConverted = false
    var subtractedfImage: UnsafeMutablePointer<Float>? // tests/test-subtraction-window.py is about those that have
    func storedWindowLevel(forCalibratedLevel level: Float) -> Float { level }
    func appliedFactorPET2SUV() -> Float { 1 }
    func copied() -> DCMPix {
        let copy = DCMPix()
<COPIED>
        return copy
    }
    func revert() {
<DROPPED>
    }
    /// What a resampled or a reformatted slice takes of its source.
    func take(from other: DCMPix?) {
<TAKEN>
    }
}
final class Geometry { weak var planeChangedSeries: AnyObject? }
@MainActor final class ViewerImageViews {
    lazy var derivedWindows = DerivedSeriesWindows()
<MEMBERS>
}
@MainActor final class ViewerController {
    var pixels: NSMutableArray, horos_postprocessed = false
    let geometryState = Geometry(), imageViewsState = ViewerImageViews()
    init(_ images: [DCMPix]) { pixels = NSMutableArray(array: images) }
    func horos_pixList(at index: Int) -> NSMutableArray? { pixels }
    var images: [DCMPix] { pixels.compactMap { $0 as? DCMPix } }
}
@MainActor final class OrthogonalMPRViewer {
    func viewer() -> ViewerController! { nil }
}
@MainActor final class DCMView {
    let controller: ViewerController, series: DicomSeries, image = DicomImage()
    var windowLevelState = WindowLevelState(level: 0, width: 0), horos_curImage: Int32 = 0, horos_COPYSETTINGSINSERIES = true
    init(_ controller: ViewerController, _ series: DicomSeries) { (self.controller, self.series) = (controller, series) }
    var curDCM: DCMPix? { controller.images[Int(horos_curImage)] }
    func is2DViewer() -> Bool { true }
    func windowSUVFactor() -> Float { 1 }
    func windowController() -> Any! { controller }
    func seriesObj() -> DicomSeries! { series }
    func imageObj() -> DicomImage! { image }
    /// What -setWLWW:: does of the window once it is the view's.
    func set(_ level: Float, _ width: Float) {
        windowLevelState = WindowLevelState(level: level, width: width)
        storeWindowLevelInPresentationState(self, "set")
    }
    var curWL: Float { windowLevelState.level }
    var curWW: Float { windowLevelState.width }
    /// The window of a saved layout: [level, width].
    var saved: [Float?] {
        let view = self
<SAVED>
        return [windowLevel, windowWidth]
    }
    /// The window -updatePresentationStateFromSeries restores: [level, width].
    var restored: [Float?] {
        let window = ImagePresentationStore(series: series, image: image, derivedWindows: ViewerImageViews.derivedWindows(in: controller)).storedWindow(imageOnly: false)
        return [window.storedLevel, window.width]
    }
}
<RECORD>
/// The planes, and the window of a PET-CT or of an endoscopy, which is no OrthogonalMPRViewer.
@MainActor final class PlaneController {
    let source: DCMPix
    init(_ source: DCMPix) { self.source = source }
    func firtsDCMPixInOriginalDCMPixList() -> DCMPix! { source }
}
@MainActor final class PlaneView {
    let planes: PlaneController, series: DicomSeries, window: NSObject? = NSObject(), curDCM: DCMPix? = DCMPix()
    var windowLevelState = WindowLevelState(level: 0, width: 0)
    init(_ source: DCMPix, _ series: DicomSeries) { (planes, self.series) = (PlaneController(source), series) }
    func controller() -> PlaneController! { planes }
    func is2DViewer() -> Bool { false }
    func windowSUVFactor() -> Float { 1 }
    func windowController() -> Any! { window }
    func seriesObj() -> DicomSeries! { series }
    func drag(_ level: Float, _ width: Float) {
        windowLevelState = WindowLevelState(level: level, width: width)
<DRAGGED>
    }
}

@main @MainActor struct Test {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) {
        if !condition { failed = true; print("FAIL:", message) }
    }
    static func main() {
        let ways: [(String, @MainActor ([DCMPix]) -> Void)] = [
            ("inverted or made colour", { $0.forEach { $0.valuesWereReplaced = true } }),
            ("normalized", { $0.forEach { $0.calculatedUnit = "" } }),
            ("divided, but for the first image", { $0.dropFirst().forEach { $0.calculatedUnit = "" } }),
        ]
        for (name, change) in ways {
            for ownWindows in [false, true] {
                let series = DicomSeries(), viewer = ViewerController([DCMPix(), DCMPix()]), view = DCMView(viewer, series)
                view.horos_COPYSETTINGSINSERIES = !ownWindows
                var kept: [Float?] { [series.windowLevel?.floatValue, series.windowWidth?.floatValue] }
                var own: [Float?] { [view.image.windowLevel?.floatValue, view.image.windowWidth?.floatValue] }
                view.set(500, 1000)
                check(view.saved == [500, 1000], "premise: a layout is saved with the window \(view.saved)")
                let before = own
                check(kept == [500, 1000], "premise: the window of a series is not recorded")
                // The gamma of a mask subtraction, then the window of before.
                viewer.images[0].subtractedfImage = .allocate(capacity: 1)
                view.set(128, 256)
                check(view.saved == [500, 1000] && kept == [500, 1000], "subtracted: a layout is saved with the window \(view.saved)")
                viewer.images[0].subtractedfImage = nil
                view.set(500, 1000)
                change(viewer.images)
                check(view.restored == [500, 1000], "\(name): without a window of its own the series is drawn in \(view.restored)")
                for window in [[1, 2], [1.5, 3]] as [[Float]] {
                    view.set(window[0], window[1])
                    check(kept == [500, 1000] && own == before, "\(name): \(window) is recorded with the series as \(kept), with the image as \(own)")
                    view.horos_curImage = 1
                    check(view.saved == [500, 1000], "\(name): a layout is saved with the window \(view.saved)")
                    view.horos_curImage = 0
                    check(view.restored == window, "\(name): the changed pixels are drawn in \(view.restored), not in \(window)")
                }

                PlaneView(viewer.images[1], series).drag(6, 7)
                check(kept == [500, 1000], "\(name): a window set on the planes of a PET-CT is recorded with the series as \(kept)")

                // A duplicate of the viewer, and slices made of its own.
                let sliced = viewer.images.map { source in let slice = DCMPix(); slice.take(from: source); return slice }
                for (copies, made) in [("copied", viewer.images.map { $0.copied() }), ("resampled", sliced)] {
                    let copy = DCMView(ViewerController(made), series)
                    copy.set(7, 8)
                    check(kept == [500, 1000] && copy.restored == [7, 8], "\(name) and \(copies): the window is recorded with the series")
                }
                // Another plane, whose window goes with the series when it has the values of the files.
                viewer.pixels = NSMutableArray(array: viewer.images.map { $0.copied() })
                (viewer.horos_postprocessed, viewer.geometryState.planeChangedSeries) = (true, viewer.pixels)
                view.set(2, 4)
                check(kept == [500, 1000], "\(name), in another plane: the window is recorded with the series")
                (viewer.horos_postprocessed, viewer.geometryState.planeChangedSeries) = (false, nil)

                viewer.images.forEach { $0.revert() }
                check(view.restored == [500, 1000], "\(name), then reverted: the series is drawn in \(view.restored)")
                view.set(400, 900)
                check(kept == [400, 900], "\(name), then reverted: a window set afterwards is not recorded")
                PlaneView(viewer.images[1], series).drag(410, 910)
                check(kept == [410, 910], "a window set on the planes of a PET-CT of a series as its files is not recorded")
                view.set(400, 900)
                change(viewer.images)
                check(view.restored == [400, 900], "\(name) again: the window is \(view.restored), of the first time")
            }
        }
        if failed { exit(1) }
        print("PASS: the window of changed pixels stays with them, and the series keeps its own")
    }
}
'''
for name, value in (('DECLARED', declared), ('COPIED', copied), ('DROPPED', dropped), ('TAKEN', taken), ('MEMBERS', members), ('RECORD', record),
                    ('SAVED', saved), ('DRAGGED', dragged)):
    if not value:
        sys.exit(f'FAIL: no line of the sources for {name}')
    PROGRAM = PROGRAM.replace(f'<{name}>', value.rstrip('\n'))

with tempfile.TemporaryDirectory(prefix='changed-window-') as folder:
    folder = Path(folder)
    (folder / 'Test.swift').write_text(PROGRAM, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-parse-as-library', str(folder / 'Test.swift'),
                            str(SOURCES / 'ImagePresentationStore.swift'), *isix_modules.module_flags('IsiXImaging', folder / 'module'),
                            '-o', str(folder / 'test')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the windows do not compile over the stand-ins:\n' + built.stderr[-5000:])
    ran = subprocess.run([str(folder / 'test')], timeout=60).returncode
sys.exit(1 if failures else ran)
