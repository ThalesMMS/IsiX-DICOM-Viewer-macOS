#!/usr/bin/env python3
"""A mask subtraction has one gamma and one zero for the whole run, and no record of them.

The level and the width of a subtracted image are not values of its pixels:
they are the gamma and the zero of the subtraction. Where each image keeps its
own window, the change of image gave the next one the window of its file:
2048/4096 of a 12-bit run drew every difference black, and only the frame on
which the subtraction was switched on had a picture. The window of that frame
was recorded as 128/256, which showed it white without the subtraction, and the
window in use before was lost when the subtraction ended.

The production methods run here over doubles of the view, the images and the
viewer: the change of image (DCMView+ImageList.swift), the window
(DCMView+WindowLevel.swift, DCMView+Viewer.swift), what the presentation
restores (DCMView+Geometry.swift), the switch of the propagation
(DCMView+SeriesSettings.swift), the session of the subtraction
(MaskSubtractionSession.swift) and the windows it keeps
(SubtractionWindow.swift), with the real store of the presentation and
IsiXImaging. In both modes of propagation, on a run of 12 bits in two tiles:
every image has the same gamma and zero, also after the contrast and the
brightness are changed; no image and no series is written; and the window in
use before comes back when the subtraction is switched off, on the same image
or on another, when the viewer closes or shows another series, and between two
phases.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import isix_modules

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'


def text(name):
    return (sources / name).read_text(encoding='utf-8')


def part(source, signature, indent='    '):
    if source.count(indent + signature) != 1:
        sys.exit('FAIL: `%s` is not there once' % signature)
    start = source.index(indent + signature)
    return source[start:source.index('\n%s}\n' % indent, start) + len(indent) + 3]


images, window, geometry, session = (text(name) for name in ('DCMView+ImageList.swift', 'DCMView+WindowLevel.swift',
                                                            'DCMView+Geometry.swift', 'MaskSubtractionSession.swift'))
VIEW = ''.join([
    part(images, 'public dynamic func setIndex(_ index: Int)'),
    part(images, 'private func applyWindowLevelOfImage()'),
    part(text('DCMView+Viewer.swift'), 'public dynamic func reapplyWindowLevel()'),
    part(window, 'public dynamic func getWLWW('),
    part(window, '@objc(changeWLWW:)'),
    part(window, 'public dynamic func setWLWW('),
    part(geometry, 'public dynamic func updatePresentationState(fromSeriesOnlyImageLevel onlyImage: Bool) {'),
    part(geometry, 'public dynamic func updatePresentationState(fromSeriesOnlyImageLevel onlyImage: Bool, scale: Bool, offset: Bool) {'),
    part(text('DCMView+SeriesSettings.swift'), 'public dynamic func writeCopySettingsInSeries('),
])
RECORD = part(window, 'private func storeWindowLevelInPresentationState(', '').replace('private func', '@MainActor func', 1)
SESSION = ''.join(part(session, signature) for signature in (
    'func switchOnOff(', 'private func apply(', 'private func switchOff()', 'private func endSubtraction()', 'func seriesLeaves()',
    'func stepSliders('))
for name in ('ViewerSessionGraph+WindowLife.swift', 'ViewerSeriesLoad.swift'):
    if text(name).count('viewer.maskSubtraction.seriesLeaves()') != 1 or 'setWLWW(0, 0)' in text(name):
        sys.exit('FAIL: %s does not end the subtraction of the series that leaves' % name)

PROBE = r'''
import AppKit
import IsiXImaging

final class DicomSeries: NSObject {
    var windowWidth: NSNumber?, windowLevel: NSNumber?, scale: NSNumber?, displayStyle: NSNumber?, rotationAngle: NSNumber?
    var xFlipped: NSNumber?, yFlipped: NSNumber?, xOffset: NSNumber?, yOffset: NSNumber?
}
final class DicomImage: NSObject {
    var windowWidth: NSNumber?, windowLevel: NSNumber?, scale: NSNumber?, rotationAngle: NSNumber?
    var xFlipped: NSNumber?, yFlipped: NSNumber?, xOffset: NSNumber?, yOffset: NSNumber?
    @objc let modality = "XA"
    func completePath() -> String? { nil }
}
enum HorosObjCException {
    static func logged(_ context: String, _ body: () -> Void) { body() }
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}
func inputLogException(_ exception: NSException?, _ context: String) {}
func objcID(_ object: Any?) -> AnyObject? { object as AnyObject? }
final class ROI: NSObject { weak var curView: DCMView?; func recompute() {} }

final class DCMPix: NSObject {
    let file: DicomImage, pwidth = 4, pheight = 4, suvConverted = false, isRGB = false, fullww: Float = 4095, maxValueOfSeries: Float = 4095
    let savedWL: Float = 2048, savedWW: Float = 4096
    var wl: Float = 2048, ww: Float = 4096, subtractedfImage: UnsafeMutablePointer<Float>!, horos_subMinMax = NSPoint.zero
    let fImage: UnsafeMutablePointer<Float>! = .allocate(capacity: 16)
    private var mask = 0, time: Float = 0
    init(_ file: DicomImage) { self.file = file }
    func checkLoad() {}
    func isLoaded() -> Bool { true }
    func imageObj() -> DicomImage! { file }
    func updateToApply() -> Bool { true }
    func checkImageAvailble(_ width: Float, _ level: Float) { (ww, wl) = (width, level) }
    func changeWLWW(_ level: Float, _ width: Float) { (wl, ww) = width == 0 ? (2047.5, 4095) : (level, width) }
    func storedWindowLevel(forCalibratedLevel level: Float) -> Float { level }
    func calibratedWindowLevel(forStoredLevel level: Float) -> Float { level }
    func windowToShow(level: Float, width: Float) -> (level: Float, width: Float) { (level, width) }
    func fImageTime() -> Float { 0 }
    func maskID() -> Int { mask }
    func maskID(_ id: Int) { mask = id }
    func maskTime() -> Float { time }
    func maskTime(_ value: Float) { time = value }
    func setSubtractedfImage(_ image: UnsafeMutablePointer<Float>!, _ range: NSPoint) { (subtractedfImage, horos_subMinMax) = (image, range) }
    func setSubSlidersPercent(_ percent: Float) {}
    /// The gamma and the zero it is drawn with, as -compute8bitRepresentation takes them.
    var drawn: [Float] {
        let window = SubtractionSliders.window(level: wl, width: ww)
        return [window.gamma, window.zero]
    }
}

struct StackNavigation { var current = -1 }
enum ViewerThickSlab { @MainActor static func imageChanged(in view: DCMView) {} }
@MainActor enum ViewROIEditing {
    static func stopEditing(_ view: DCMView, beforeShowing index: Int) -> ROI? { nil }
    static func settleCurrentROI(_ view: DCMView, kept: Bool, carried: ROI?) {}
}
enum SeriesOpeningWindow { @MainActor static func settle(_ view: DCMView?) {} }
@MainActor enum ViewerFusedPair {
    static func base(under view: DCMView) -> DCMView? { nil }
    static func frameAlong(with view: DCMView, fresh: Bool) {}
}
enum ViewerPreferences { static let alwaysScaleToFit = false }
struct Preferences { subscript(_ value: Bool) -> Bool { value } }
struct PreferencesSource { static let process = PreferencesSource(); let preferences = Preferences() }
enum DCMViewSettings {
    nonisolated(unsafe) static var avoidSetWLWWReentry = false
    static func petWindowing(forModality modality: String?) -> (Bool, PETWindowing) { (false, .unchanged) }
}
extension Notification.Name {
    static let OsirixDCMViewIndexChanged = Notification.Name("OsirixDCMViewIndexChanged"), OsirixChangeWLWW = Notification.Name("OsirixChangeWLWW")
}

@MainActor class DCMView: NSObject {
    weak var controller: ViewerController?
    let series: DicomSeries
    var horos_dcmPixList: NSMutableArray!, horos_dcmFilesList: NSArray?, horos_dcmRoiList: NSMutableArray?
    var horos_curRoiList: NSMutableArray!, horos_curROI: ROI?, curDCM: DCMPix!, window: NSWindow?, horos_blending: DCMView?
    var stackNavigation = StackNavigation(), windowLevelState = WindowLevelState(), viewport = ViewportState()
    var horos_noScale = false, horos_COPYSETTINGSINSERIES = true, avoidChangeWLWWRecursive = false, horos_firstTimeDisplay = false
    let horos_stringID: String? = nil, savedFraming = SavedFraming(points: CGSize(width: 10, height: 10), pixels: CGSize(width: 10, height: 10))
    var xFlipped = false, yFlipped = false, scaleValue: Float = 1, rotation: Float = 0, origin = NSPoint.zero, needsDisplay = false
    init(_ controller: ViewerController, _ series: DicomSeries, _ images: [DCMPix]) {
        (self.controller, self.series) = (controller, series)
        super.init()
        show(images)
        NotificationCenter.default.addObserver(self, selector: #selector(changeWLWW(_:)), name: .OsirixChangeWLWW, object: nil)
    }
    /// -setPixels:files:… without a reset.
    func show(_ images: [DCMPix]) {
        curDCM = nil
        horos_dcmPixList = NSMutableArray(array: images)
        horos_dcmFilesList = images.map(\.file) as NSArray
        horos_dcmRoiList = NSMutableArray(array: images.map { _ in NSMutableArray() })
    }
    var horos_curImage: Int { stackNavigation.current }
    var curImage: Int { stackNavigation.current }
    var dcmPixList: NSMutableArray! { horos_dcmPixList }
    var curWL: Float { windowLevelState.level }
    var curWW: Float { windowLevelState.width }
    func windowController() -> Any? { controller }
    func is2DViewer() -> Bool { true }
    func windowSUVFactor() -> Float { 1 }
    func seriesObj() -> DicomSeries! { series }
    func imageObj() -> DicomImage! { horos_curImage < 0 ? nil : horos_dcmFilesList?.object(at: horos_curImage) as? DicomImage }
    func listedROIs() -> NSMutableArray { NSMutableArray() }
    func scaleToFit() {}
    func isScaledFit() -> Bool { true }
    func loadTextures() {}
    func updateYearOld() {}
    func updateTilingViews() {}
    func mouseMovedEvent(_ event: NSEvent?) {}
    static func findWLWWPreset(_ level: Float, _ width: Float, _ pix: DCMPix?) -> String { "" }
}
@MainActor extension DCMView {
VIEW
}
RECORD

final class ViewerImageViews {
    @MainActor lazy var subtractionWindow = SubtractionWindow()
    @MainActor static func derivedWindows(in controller: Any?) -> DerivedSeriesWindows? { nil }
}
@MainActor final class SeriesView {
    var views: [DCMView] = []
    func imageViews() -> NSMutableArray! { NSMutableArray(array: views) }
}
enum HorosAlertPanel {
    static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) {}
}
enum ViewerSender { static func tag(_ sender: Any?) -> Int { sender as? Int ?? 0 } }
struct Percent { let floatValue: Float = 1 }
@MainActor final class Button { var state = NSControl.StateValue.off, isEnabled = true }
@MainActor final class ViewerController {
    let imageViewsState = ViewerImageViews(), horos_enableSubtraction = true, horos_maxMovieIndex: Int16 = 2
    var phases: [[DCMPix]] = [], horos_imageView: DCMView?, horos_seriesView: SeriesView? = SeriesView()
    var horos_subCtrlOnOff: Button? = Button(), horos_subCtrlView = 0, horos_subCtrlMaskID = 1, horos_subCtrlMinMax = NSPoint.zero
    let horos_subCtrlPercent: Percent? = Percent()
    func horos_pixList(at phase: Int) -> NSMutableArray? { NSMutableArray(array: phases[phase]) }
    func checkEverythingLoaded() {}
    func subtractionUnavailableReason() -> String? { nil }
    func computeSubCtrlMinMax() {}
    func check(_ view: Int, _ shown: Bool) {}
    func subSumSlider(_ sender: Any?) {}
    func setCurWLWWMenu(_ name: String) {}
    var maskSubtraction: MaskSubtractionSession { MaskSubtractionSession(viewer: self) }
}
@MainActor struct MaskSubtractionSession {
    unowned let viewer: ViewerController
SESSION
    func off() { switchOff() }
}

@main @MainActor struct Test {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) {
        if !condition { failed = true; print("FAIL:", message) }
    }

    /// A viewer of a run of four images of 12 bits, and of a second phase, in two tiles.
    @MainActor final class Run {
        let viewer = ViewerController(), series = DicomSeries(), first: DCMView, second: DCMView
        init(propagated: Bool) {
            viewer.phases = (0..<2).map { _ in (0..<4).map { _ in DCMPix(DicomImage()) } }
            first = DCMView(viewer, series, viewer.phases[0])
            second = DCMView(viewer, series, viewer.phases[0])
            viewer.horos_seriesView!.views = [first, second]
            viewer.horos_imageView = first
            viewer.phases[0][2].file.xFlipped = true
            for (index, view) in [first, second].enumerated() {
                view.horos_COPYSETTINGSINSERIES = propagated
                view.setIndex(index)
            }
            // The window of the user on the first image, which every image takes where they have one.
            first.setWLWW(1000, 1500)
        }
        func shows(_ view: DCMView, _ level: Float, _ width: Float) -> Bool {
            view.curWL == level && view.curWW == width && view.curDCM.wl == level && view.curDCM.ww == width
        }
        var recorded: [Float?] {
            [series.windowLevel, series.windowWidth].map { $0?.floatValue }
                + viewer.phases.joined().flatMap { [$0.file.windowLevel?.floatValue, $0.file.windowWidth?.floatValue] }
        }
        /// The gammas and the zeros of the images as the two tiles go through them.
        func played() -> Set<[Float]> {
            var drawn = Set<[Float]>()
            for index in [0, 1, 2, 3, 0] {
                first.setIndex(index); second.setIndex((index + 1) % 4)
                drawn.insert(first.curDCM.drawn); drawn.insert(second.curDCM.drawn)
            }
            return drawn
        }
        func toggle() { viewer.maskSubtraction.switchOnOff(0) }
        var hasMask: Bool { viewer.phases.joined().contains { $0.subtractedfImage != nil } }
    }

    static func main() {
        let plain = SubtractionSliders.window(level: 128, width: 256), file = SubtractionSliders.window(level: 2048, width: 4096)
        check(file.gamma == 4 && file.zero < -1.5 && plain.zero > 0, "the window of the file is not the one that draws every difference black")
        for propagated in [true, false] {
            let name = propagated ? "the settings of the series" : "each image with its own window"
            let run = Run(propagated: propagated)
            let before = run.recorded
            check(run.shows(run.first, 1000, 1500) && run.shows(run.second, propagated ? 1000 : 2048, propagated ? 1500 : 4096),
                  "\(name): the run is not shown through its windows")

            run.toggle()
            check(run.first.curDCM.drawn == [plain.gamma, plain.zero] && run.second.curDCM.drawn == [plain.gamma, plain.zero],
                  "\(name): the tiles do not start the subtraction alike")
            check(run.played() == [[plain.gamma, plain.zero]], "\(name): an image of the run has another gamma or zero")
            run.first.setIndex(2)
            check(run.first.xFlipped || propagated, "\(name): the image shown subtracted lost its own flip")
            for tag in [34, 34, 37] { run.viewer.maskSubtraction.stepSliders(tag) }
            let window = SubtractionSliders.window(level: 123, width: 246)
            check(run.played() == [[window.gamma, window.zero]], "\(name): the contrast and the brightness are not those of the whole run")
            // The mask taken again starts over, and does not take the gamma for a window.
            run.viewer.maskSubtraction.switchOnOff(15)
            check(run.played() == [[plain.gamma, plain.zero]], "\(name): a new mask does not start over")
            check(run.recorded == before, "\(name): the gamma of the subtraction is recorded: \(run.recorded)")

            run.toggle()
            check(!run.hasMask && run.shows(run.first, 1000, 1500), "\(name): the image has \(run.first.curWL)/\(run.first.curWW), not its window from before")
            check(!run.recorded.contains(128) && !run.recorded.contains(256) && run.series.windowWidth != nil, "\(name): a window of the subtraction is left")

            // Switched off on another image, then back to the first one.
            run.toggle(); run.first.setIndex(3); run.toggle()
            check(run.shows(run.first, propagated ? 1000 : 2048, propagated ? 1500 : 4096), "\(name): another image has \(run.first.curWL)/\(run.first.curWW)")
            run.first.setIndex(0)
            check(run.shows(run.first, 1000, 1500), "\(name): the image the subtraction began on has \(run.first.curWL)/\(run.first.curWW)")

            // The switch of the propagation, while the images are subtracted.
            run.toggle()
            run.first.horos_COPYSETTINGSINSERIES = false
            run.first.writeCopySettingsInSeries(forPixels: run.first.horos_dcmPixList)
            check(!run.recorded.contains(256), "\(name): the switch of the propagation records the gamma")
            run.first.horos_COPYSETTINGSINSERIES = propagated
            run.toggle()

            // The viewer closes, or shows another series.
            run.toggle(); run.first.setIndex(1); run.first.setIndex(0)
            run.viewer.maskSubtraction.seriesLeaves()
            check(!run.hasMask && run.shows(run.first, 1000, 1500) && !run.recorded.contains(256), "\(name): the series leaves with the gamma")
            run.viewer.horos_subCtrlOnOff!.state = .off
            run.first.setWLWW(900, 1100)
            run.viewer.maskSubtraction.seriesLeaves()
            check(run.shows(run.first, 900, 1100), "\(name): a series without a subtraction leaves with another window")
            run.first.setWLWW(1000, 1500)

            // It ends between two phases, when the mask is not in the next one.
            run.toggle()
            for view in [run.first, run.second] { view.show(run.viewer.phases[1]) }
            run.viewer.maskSubtraction.off()
            run.first.setIndex(0)
            check(run.shows(run.first, propagated ? 1000 : 2048, propagated ? 1500 : 4096),
                  "\(name): the next phase has \(run.first.curWL)/\(run.first.curWW)")
            check(!run.recorded.contains(256), "\(name): the next phase records the gamma")
        }
        if failed { exit(1) }
        print("PASS: every image of a subtracted run has one gamma and one zero, nothing records them, and the window before comes back")
    }
}
'''.replace('VIEW\n}', VIEW + '}').replace('\nRECORD\n', '\n' + RECORD + '\n').replace('\nSESSION\n', '\n' + SESSION + '\n')

with tempfile.TemporaryDirectory(prefix='subtraction-window-') as folder:
    folder = Path(folder)
    (folder / 'Test.swift').write_text(PROBE)
    module = isix_modules.module_flags('IsiXImaging', folder / 'module')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-parse-as-library', str(folder / 'Test.swift'),
                            str(sources / 'SubtractionWindow.swift'), str(sources / 'ImagePresentationStore.swift'), *module, '-o', str(folder / 'test')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        sys.exit('FAIL: the probe does not compile:\n' + built.stderr[-5000:])
    sys.exit(subprocess.run([str(folder / 'test')], timeout=120).returncode)
