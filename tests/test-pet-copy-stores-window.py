#!/usr/bin/env python3
"""The window of a PET in SUV is kept in the values of its files, whichever viewer shows it.

A window set on a slice in SUV is stored divided by the factor of the
conversion, and read back multiplied by it. The factor was the viewer's, which
only a conversion made in that viewer changes from 1: the viewer that Duplicate
Series, Reduce Series, Reorient, Fill Spacing Gaps or a resampling opens takes
copies already converted, so its window of 0 to 5 SUV was stored as 5 Bq/ml, and
the series opened saturated the next time. The factor is now that of the slice
shown, which every copy carries.

Compiled here as they are, over stand-ins of the viewer, the view, the slices
and the series: what a window change records and the view's factor
(DCMView+WindowLevel.swift), what a presentation restores (DCMView+Geometry.swift),
and what a workspace saves (ViewerWorkspaceArchiver.swift) and gives back
(ViewerOpener.swift), with the store and the rules of the application. Checked,
in a viewer whose own factor is 1:

- a window in SUV is stored in the values of the files, and read back the same,
  in a copy as in the viewer where the PET was converted;
- the series opened again, not converted, gets that window in Bq/ml;
- slices with factors of their own each read the window in their own SUV;
- an image that keeps no window of its own, where each image has one, shows the
  default of its slice, which is in SUV already;
- a workspace saves and restores the same values;
- a series that is not in SUV is as before;
- the window of the file, kept when the image was still shown through it, is not
  restored on an image that has another in its place (DCMPix+Display.swift).
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

import isix_modules

sources = Path(__file__).resolve().parents[1] / 'Horos/Sources'


def text(name):
    return (sources / f'{name}.swift').read_text(encoding='utf-8')


def between(source, start, end):
    """From `start` up to `end`, once in the source."""
    if source.count(start) != 1:
        sys.exit(f'FAIL: {source.count(start)} of {start!r}')
    at = source.index(start)
    return source[at:source.index(end, at)]


window = text('DCMView+WindowLevel')
parts = {
    'RECORD': between(window, 'private func storeWindowLevelInPresentationState(', '\nextension DCMView {').replace('private func', '@MainActor func', 1),
    'FACTOR': between(window, 'final func windowSUVFactor() -> Float {', '\n    @objc(setFusion::)').replace('final func', 'func', 1),
    'RESTORE': between(text('DCMView+Geometry'), 'let kept = store.storedWindow(', '        if !onlyImage { SeriesOpeningWindow'),
    'SAVE': between(text('ViewerWorkspaceArchiver'), 'let pix = view.curDCM\n', '        var seriesUIDs'),
    'WINDOW_TO_SHOW': between(text('DCMPix+Display'), '    final func windowToShow(', '\n    /// Takes the window and makes'),
    'GIVE': between(text('ViewerOpener'), 'wl = v?.imageView()?.curDCM?.calibratedWindowLevel(', '\n            }\n\n            // The zoom'),
}

program = r'''
import Foundation
import IsiXImaging

final class DicomSeries: NSObject {
    var windowWidth: NSNumber?, windowLevel: NSNumber?, scale: NSNumber?, displayStyle: NSNumber?, rotationAngle: NSNumber?
    var xFlipped: NSNumber?, yFlipped: NSNumber?, xOffset: NSNumber?, yOffset: NSNumber?
}
final class DicomImage: NSObject {
    var windowWidth: NSNumber?, windowLevel: NSNumber?, scale: NSNumber?, rotationAngle: NSNumber?
    var xFlipped: NSNumber?, yFlipped: NSNumber?, xOffset: NSNumber?, yOffset: NSNumber?
    @objc let modality = "PT"
}
enum HorosObjCException { static func logged(_ context: String, _ body: () -> Void) { body() } }
enum ViewerImageViews { static func derivedWindows(in controller: Any?) -> DerivedSeriesWindows? { nil } }
enum DCMViewSettings {
    /// The default of the preference: the window kept with the series.
    static func petWindowing(forModality modality: String?) -> (Bool, PETWindowing) { (true, .stored) }
}
final class DCMPix {
    let suvConverted: Bool, factorPET2SUV: Float, maxValueOfSeries: Float = 0
    var savedWL: Float = 0, savedWW: Float = 0, replacedFileWindow: (level: Float, width: Float)?
WINDOW_TO_SHOW
    var horos_savedWL: Float { savedWL }
    var horos_savedWW: Float { savedWW }
    func checkLoad() {}
    let subtractedfImage: UnsafeMutablePointer<Float>? = nil // tests/test-subtraction-window.py is about those that have
    let hasOtherValues = false // tests/test-changed-pixels-keep-stored-window.py is about those that have
    init(factor: Float?) { suvConverted = factor != nil; factorPET2SUV = factor ?? 1 }
    func appliedFactorPET2SUV() -> Float { SUVComputation.appliedFactor(converted: suvConverted, factor: factorPET2SUV) }
    // A calibration of the level alone, as of the values of a file.
    func storedWindowLevel(forCalibratedLevel level: Float) -> Float { level + 100 }
    func calibratedWindowLevel(forStoredLevel level: Float) -> Float { level - 100 }
}
@MainActor final class ViewerController {
    let factor: Float
    var view: DCMView!
    init(factor: Float) { self.factor = factor }
    func factorPET2SUV() -> Float { factor }
    func imageView() -> DCMView? { view }
    func setWL(_ level: Float, ww width: Float) { view.setWLWW(level, width) }
}
@MainActor final class DCMView {
    let viewer: ViewerController?, series: DicomSeries, image = DicomImage(), slices: [DCMPix]
    var windowLevelState = WindowLevelState(level: 0, width: 0), horos_curImage: Int32 = 0, horos_COPYSETTINGSINSERIES = true
    init(_ slices: [DCMPix], of series: DicomSeries, viewerFactor: Float) {
        (self.slices, self.series, viewer) = (slices, series, ViewerController(factor: viewerFactor))
        viewer?.view = self
    }
    var curDCM: DCMPix? { slices[Int(horos_curImage)] }
    var curWL: Float { windowLevelState.level }
    var curWW: Float { windowLevelState.width }
    var horos_dcmPixList: NSArray { slices as NSArray }
    var horos_dcmFilesList: NSMutableArray? { NSMutableArray(array: slices.map { _ in image }) }
    func is2DViewer() -> Bool { true }
    func windowController() -> Any! { viewer }
    func seriesObj() -> DicomSeries! { series }
    func imageObj() -> DicomImage! { image }
    func setWLWW(_ level: Float, _ width: Float) {
        windowLevelState = WindowLevelState(level: level, width: width)
        storeWindowLevelInPresentationState(self, "set")
    }
    FACTOR
    func updatePresentationState(onlyImage: Bool = false) {
        let store = ImagePresentationStore(series: series, image: image, derivedWindows: nil)
        RESTORE
    }
    /// The window as a workspace saves it, and as it gives it back.
    func workspace() -> (level: Float, width: Float) {
        let view = self, viewer = self.viewer!
        _ = viewer
        SAVE
        return (windowLevel, windowWidth)
    }
    func restore(_ saved: (level: Float, width: Float)) {
        var wl = saved.level
        let ww = saved.width, v = viewer
        GIVE
    }
}
RECORD

@main @MainActor struct Test {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) {
        if !condition { failed = true; print("FAIL:", message) }
    }
    static func isClose(_ a: Float, _ b: Float) -> Bool { abs(a - b) <= max(abs(b), 1) * 1e-4 }
    static func main() {
        let factor: Float = 0.0002
        for (name, viewerFactor) in [("the viewer of a copy", Float(1)), ("the viewer that converted the PET", factor)] {
            let series = DicomSeries()
            func opened(_ factors: [Float?], viewer: Float = 1) -> DCMView {
                let view = DCMView(factors.map(DCMPix.init), of: series, viewerFactor: viewer)
                view.updatePresentationState()
                return view
            }
            func shows(_ view: DCMView, _ level: Float, _ width: Float) -> Bool { isClose(view.curWL, level) && isClose(view.curWW, width) }

            let view = DCMView([DCMPix(factor: factor)], of: series, viewerFactor: viewerFactor)
            view.setWLWW(2.5, 5)
            check(isClose(series.windowWidth?.floatValue ?? 0, 25_000) && isClose(series.windowLevel?.floatValue ?? 0, 12_600),
                  "\(name) stores a window of 5 SUV as \(series.windowWidth ?? 0) wide, not 25000 Bq/ml")
            check(shows(opened([factor], viewer: viewerFactor), 2.5, 5), "\(name) does not read back the window it stored")
            check(shows(opened([nil]), 12_500, 25_000), "after \(name), the series opens again with another window")
            // A slice of twice the factor shows the same activity in twice the SUV.
            let slices = opened([factor, factor * 2])
            slices.horos_curImage = 1
            slices.updatePresentationState()
            check(shows(slices, 5, 10), "a slice does not read the window in its own SUV")

            let own = DCMView([DCMPix(factor: factor)], of: series, viewerFactor: viewerFactor)
            own.horos_COPYSETTINGSINSERIES = false
            (own.slices[0].savedWL, own.slices[0].savedWW) = (3, 6)
            own.updatePresentationState(onlyImage: true)
            check(shows(own, 3, 6), "\(name) shows the default window of an image as \(own.curWL) \(own.curWW)")
            view.setWLWW(2.5, 5)

            let saved = view.workspace()
            check(isClose(saved.width, 25_000) && isClose(saved.level, 12_600), "\(name) saves a workspace with the window \(saved)")
            view.setWLWW(1, 1)
            view.restore(saved)
            check(shows(view, 2.5, 5), "\(name) does not give a workspace its window back: \(view.curWL) \(view.curWW)")
        }
        let series = DicomSeries(), plain = DCMView([DCMPix(factor: nil)], of: series, viewerFactor: 1)
        plain.setWLWW(40, 400)
        let saved = plain.workspace()
        check(series.windowWidth == 400 && series.windowLevel == 140 && saved == (140, 400), "a series that is not in SUV stores another window")
        plain.updatePresentationState()
        plain.restore(saved)
        check(plain.curWL == 40 && plain.curWW == 400, "a series that is not in SUV reads another window")
        // The window a file states and its image is not shown through, kept
        // when it still was, gives way to the image's own; the user's does not.
        plain.curDCM?.replacedFileWindow = (40, 400)
        (plain.curDCM!.savedWL, plain.curDCM!.savedWW) = (2047.5, 4096)
        plain.updatePresentationState()
        check(plain.curWL == 2047.5 && plain.curWW == 4096, "the window of the file is taken for the user's: \(plain.curWL) \(plain.curWW)")
        plain.setWLWW(50, 400)
        plain.updatePresentationState()
        check(plain.curWL == 50 && plain.curWW == 400, "the window of the user is lost")
        if failed { exit(1) }
        print("PASS: a window in SUV is stored in the values of the files by the factor of the slice shown, and read back by it")
    }
}
'''
for name, part in parts.items():
    program = program.replace(name, part, 1)

with tempfile.TemporaryDirectory(prefix='pet-copy-window-') as folder:
    folder = Path(folder)
    (folder / 'Test.swift').write_text(program)
    module = isix_modules.module_flags('IsiXImaging', folder / 'module')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', str(folder / 'Test.swift'),
                    str(sources / 'ImagePresentationStore.swift'), *module, '-o', str(folder / 'test')], check=True)
    sys.exit(subprocess.run([str(folder / 'test')]).returncode)
