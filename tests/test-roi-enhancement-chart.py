#!/usr/bin/env python3
"""ROI Enhancement shows its curves, and says why a series has none.

The native filter measured the minimum, mean and maximum of each ROI at each
phase of a dynamic series and kept them: nothing drew them, and a series it
refused got the alert of a failed plugin, an error number without the reason.

The menu item sends -executeFilter: to the viewer, which runs
ROIEnhancementFilter. The filter now hands the viewer to the class the
application registers as ROIEnhancementChartPresenter: with curves, they go to
a chart window of that viewer; without, the reason is told in a sheet on the
viewer's window. Either way the filter answers 0, so the plugin alert does not
follow.

Compiled here, in the Swift 6 mode of the app, from the three sources -
ROIEnhancement.swift, ViewerController+ROIEnhancement.swift and
ROIEnhancementChartWindow.swift - with stand-ins for the viewer, its images
and its ROIs, and run:

* a series with one phase, and a dynamic series without a ROI: the filter
  answers 0, the reason is begun as a sheet on the viewer's window, the filter
  keeps the code and the reason, and no chart opens;
* a dynamic series with a ROI: a chart opens above the viewer's window with
  the ROI's name, colour and values, its times in seconds, the unit of the
  values, and the CSV of what it shows;
* the item chosen again: the same window, not a second one;
* the ROI changed, a ROI added, another image shown: the chart follows; the
  image without a ROI leaves the chart open with the reason in place of the
  curves, and nothing to export;
* another phase of the image, where the ROI was not drawn: the chart keeps the
  curves it measured, with their export, the item chosen there brings it
  forward without a sheet, and a ROI drawn there gives new curves; a ROI
  removed where the curves were measured leaves the reason, and a viewer that
  never had a ROI is told it on its window;
* the title of the chart drops the spaces a viewer pads its title with, and
  each sample counts the pixels it was measured from;
* a ROI of another viewer changed, added or removed: nothing is measured
  again;
* a second viewer has a chart of its own, and phases without dates are
  charted by their number, from 1 as the viewer counts them;
* the chart draws its curves in the ROI's colour; ROIs of one colour get a
  colour each from the chart's palette, and one with a colour of its own
  keeps it;
* the viewer's view announcing the image it already shows, as it does when
  it takes the zoom and pan another viewer hands on: nothing is measured;
* images that change one after the other, as in a scroll, are measured a few
  times a second and the last one always; while the viewer plays its phases or
  its images nothing is measured for them, a ROI edit still is, and the image
  it stops on is measured once;
* the viewer's window closes: its chart closes and is forgotten; the other
  viewer's stays;
* a viewer that is not one the application charts (no presenter answers) goes
  on through the selector, with the code it answers.

The sources are checked for what the test cannot run: the menu item of the ROI
tools runs the filter registered under its title and shows the title the
catalogs give it, the presenter has the name the filter looks for, the window
is built in code and the file is in the app.
What the user reads - the title and the reasons - is in the twelve catalogs,
in each language's own words, and says nothing of test frames.
"""
from pathlib import Path
import json
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

sources = [root / 'Horos/Sources' / name for name in
           ('ROIEnhancement.swift', 'ViewerController+ROIEnhancement.swift', 'ROIEnhancementChartWindow.swift')]
failures = []
for source in sources:
    if not source.is_file():
        raise SystemExit(f'FAIL: {source.relative_to(root)} is missing')
engine, viewer, chart = (source.read_text(encoding='utf-8') for source in sources)

menus = (root / 'Horos/Sources/NativeFilterMenus.swift').read_text(encoding='utf-8')
if '("ROI Enhancement", "ROIEnhancementFilter", true)' not in menus or 'NSSelectorFromString("executeFilter:")' not in menus:
    failures.append('the ROI tools menu has no ROI Enhancement item that runs the filter')
if 'NSLocalizedString("ROI Enhancement"' not in menus or 'item.attributedTitle = NSAttributedString(string: shown)' not in menus:
    failures.append('the menu item does not show the title of the catalogs, as the chart window does')
if 'public static let presenterClassName = "ROIEnhancementChartPresenter"' not in engine:
    failures.append('the filter does not look for ROIEnhancementChartPresenter')
if '@objc(ROIEnhancementChartPresenter)' not in chart or 'ROIEnhancementPresenting' not in chart:
    failures.append('the chart window does not register the presenter the filter looks for')
if 'HorosAlertPanel.begin(withTitle: ViewerROIEnhancement.title, message: measured.reason' not in chart or 'modalFor: viewerWindow' not in chart:
    failures.append('the reason of a refusal is not told on the viewer\'s window')
if 'NSSavePanel()' not in chart or 'ROIEnhancementChart.file(' not in chart:
    failures.append('the chart does not export its curves through a save panel')
if 'NSNib' in chart or 'windowNibName' in chart or list((root / 'Horos/Resources').glob('*.lproj/ROIEnhancement*.xib')):
    failures.append('the chart window is built in code, without a nib to localize')
if 'phantom' in viewer or 'phantom' in chart:
    failures.append('the user is told of phantom frames, which only a test prepares')
shown = ['ROI Enhancement'] + re.findall(r'NSLocalizedString\("((?:The curves|The image shown)[^"]*)"', viewer)
if len(shown) != 4 or 'NSLocalizedString("ROI Enhancement"' not in viewer:
    failures.append('the title and the three reasons are not localized: %r' % shown)
for language in ('ar', 'de', 'en', 'es', 'fr', 'hi', 'it-IT', 'ja-JP', 'ko', 'pt-BR', 'ru', 'zh-Hans'):
    catalog = json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-',
                                                  str(root / f'Horos/Resources/{language}.lproj/Localizable.strings')]))
    for key in shown:
        if key not in catalog:
            failures.append(f'{language}: {key!r} is not in the catalog')
        elif (catalog[key] == key) != (language == 'en'):
            failures.append(f'{language}: {key!r} reads {catalog[key]!r}')
project = (root / 'Horos.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
if project.count('/* ROIEnhancementChartWindow.swift in Sources */') != 2 or 'path = ROIEnhancementChartWindow.swift;' not in project:
    failures.append('ROIEnhancementChartWindow.swift is not built into the app')

STAND_INS = r'''
import AppKit

// What the three sources name of the application, reduced to what they use.
extension NSNotification.Name {
    static let OsirixROIChange = NSNotification.Name("OsirixROIChangeNotification")
    static let OsirixAddROI = NSNotification.Name("OsirixAddROINotification")
    static let OsirixRemoveROI = NSNotification.Name("OsirixRemoveROINotification")
    static let OsirixROIRemovedFromArray = NSNotification.Name("OsirixROIRemovedFromArrayNotification")
    static let OsirixDCMUpdateCurrentImage = NSNotification.Name("OsirixDCMUpdateCurrentImageNotification")
}

final class DicomSeries: NSObject {
    var name: String? = "Perfusion: 4D"
}

final class DicomImage: NSObject {
    var date: Date?
    var series: DicomSeries? = DicomSeries()
}

final class ROI: NSObject {
    var name: String! = "ROI"
    var nsColor: NSColor! = NSColor(calibratedRed: 1, green: 0, blue: 0, alpha: 0.5)
    var area: Float = 12
    /// What the ROI measures at the first phase; each phase adds 10.
    var level: Float = 100
    func roiArea() -> Float { area }
}

final class DCMPix: NSObject {
    var phase = 0
    var image: DicomImage? = DicomImage()
    var rescaleType: String! = "HU"
    var suvConverted = false
    @objc dynamic var acquisitionTime: NSDate?
    nonisolated(unsafe) static var measurements = 0

    func imageObj() -> DicomImage? { image }

    /// The pixels inside the ROI, malloc'd for the caller to free: as many as
    /// its area, their mean the ROI's level, 5 below it the least and 7.5
    /// above it the greatest.
    func getROIValue(_ numberOfValues: UnsafeMutablePointer<Int>?, _ roi: ROI?,
                     _ locations: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?) -> UnsafeMutablePointer<Float>! {
        DCMPix.measurements += 1
        let value = (roi?.level ?? 0) + Float(phase) * 10
        let count = Int(roi?.area ?? 0)
        numberOfValues?.pointee = count
        guard count >= 4, let values = malloc(count * MemoryLayout<Float>.size)?.assumingMemoryBound(to: Float.self) else {
            numberOfValues?.pointee = 0
            return nil
        }
        for index in 0..<count { values[index] = value }
        values[0] = value - 5
        values[1] = value + 7.5
        values[2] = value - 2.5
        return values
    }
}

final class DCMView: NSView {
    var curImage = 0
    weak var viewer: ViewerController?

    /// The image shown, of the viewer's current phase.
    var curDCM: DCMPix! {
        guard let viewer, Int(viewer.horos_curMovieIndex) < viewer.pixels.count else { return nil }
        let images = viewer.pixels[Int(viewer.horos_curMovieIndex)]
        return curImage >= 0 && curImage < images.count ? images[curImage] : nil
    }
}

/// A viewer of `phases` time points of two images each, the first phase's
/// images filed two seconds before the next when `dated`.
class ViewerController: NSWindowController {
    let view = DCMView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    var pixels: [[DCMPix]] = []
    /// The ROIs of each image of each phase.
    var rois: [[[ROI]]] = []
    var closing = false
    var horos_curMovieIndex: Int16 = 0
    /// The timer of a viewer playing its images, and whether it plays its phases.
    var horos_timer: Timer?
    var playing4D = false

    init(phases: Int, dated: Bool, title: String) {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 700, height: 500), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        super.init(window: window)
        for phase in 0..<phases {
            pixels.append((0..<2).map { _ in
                let pix = DCMPix()
                pix.phase = phase
                pix.image?.date = dated ? Date(timeIntervalSince1970: 1_000_000 + 2 * Double(phase)) : nil
                return pix
            })
            rois.append([[], []])
        }
        view.viewer = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func maxMovieIndex() -> Int16 { Int16(pixels.count) }
    func imageView() -> DCMView! { view }
    func pixList(_ movie: Int) -> NSMutableArray! { movie < pixels.count ? NSMutableArray(array: pixels[movie]) : nil }
    func pixList() -> NSMutableArray! { pixList(0) }
    func fileList() -> NSMutableArray! { NSMutableArray(array: pixels[0].compactMap(\.image)) }
    func windowWillClose() -> Bool { closing }
    func isPlaying4D() -> Bool { playing4D }
}

@MainActor struct ViewerROISlices {
    private let lists: [[ROI]]

    init?(_ viewer: ViewerController, movie: Int) {
        guard movie >= 0, movie < viewer.rois.count else { return nil }
        lists = viewer.rois[movie]
    }

    var count: Int { lists.count }

    func rois(at index: Int) -> [ROI] {
        index >= 0 && index < lists.count ? lists[index] : []
    }
}

@MainActor enum HorosAlertPanel {
    static var begun: [(title: String?, message: String, window: NSWindow)] = []

    static func begin(withTitle title: String?, message: String, defaultButton: String?, alternateButton: String?,
                      otherButton: String?, modalFor window: NSWindow, completionHandler: ((Int) -> Void)?) {
        begun.append((title, message, window))
    }
}

@MainActor enum ViewerROICSVExport {
    static func presentError(_ error: Error) {}
}
'''

DRIVER = r'''
import AppKit
import IsiXROI

var failed = false
@MainActor func expect(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); failed = true }
}
@MainActor func turn(_ seconds: Double = 0.15) {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
}
@MainActor func near(_ colour: NSColor, _ other: ROIEnhancementChart.Colour) -> Bool {
    guard let colour = colour.usingColorSpace(.sRGB) else { return false }
    return abs(Double(colour.redComponent) - other.red) < 0.01 && abs(Double(colour.greenComponent) - other.green) < 0.01
        && abs(Double(colour.blueComponent) - other.blue) < 0.01
}
func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let center = NotificationCenter.default
let filter = ROIEnhancementFilter()
let missingROI = ROIEnhancement.ErrorCode.missingROI.rawValue, tooFewPhases = ROIEnhancement.ErrorCode.tooFewPhases.rawValue

// A series with one phase: told on the viewer's window, not failed, no chart.
let still = ViewerController(phases: 1, dated: true, title: "Still")
expect(filter.prepareFilter(still) == 0, "the filter does not take the viewer")
expect(filter.filterImage("ROI Enhancement") == 0, "a refusal the user is told still fails the filter: the plugin alert follows")
expect(filter.lastCode == tooFewPhases && filter.lastReason.contains("single phase"), "the filter does not keep the refusal: \(filter.lastCode) \(filter.lastReason)")
expect(HorosAlertPanel.begun.count == 1, "the reason was not told once: \(HorosAlertPanel.begun.count)")
expect(HorosAlertPanel.begun.last?.window === still.window, "the reason is not told on the viewer's window")
expect(HorosAlertPanel.begun.last?.title == "ROI Enhancement" && HorosAlertPanel.begun.last?.message == filter.lastReason,
       "the sheet does not give the filter's reason: \(String(describing: HorosAlertPanel.begun.last))")
expect(ROIEnhancementChartPresenter.chart(of: still) == nil && (still.window?.childWindows ?? []).isEmpty, "a refused series opened a chart")

// A dynamic series without a ROI.
let dynamic = ViewerController(phases: 4, dated: true, title: "  Perfusion (1)         ")
dynamic.window?.orderFront(nil)
_ = filter.prepareFilter(dynamic)
expect(filter.filterImage("ROI Enhancement") == 0 && filter.lastCode == missingROI, "no ROI: \(filter.lastCode)")
expect(HorosAlertPanel.begun.count == 2 && HorosAlertPanel.begun.last?.window === dynamic.window && HorosAlertPanel.begun.last?.message.contains("ROI with an area") == true,
       "the missing ROI is not told on the viewer's window")
expect(ROIEnhancementChartPresenter.chart(of: dynamic) == nil, "a series without a ROI opened a chart")

// With a ROI, and one without an area beside it: the chart.
let vessel = ROI()
vessel.name = "vessel, left"
let line = ROI()
line.name = "line"
line.area = 0
for phase in 0..<4 { dynamic.rois[phase][0] = [vessel, line] }
expect(filter.filterImage("ROI Enhancement") == 0 && filter.lastCode == 0 && filter.lastReason.isEmpty, "the curves failed: \(filter.lastCode) \(filter.lastReason)")
expect(HorosAlertPanel.begun.count == 2, "curves were shown with an alert")
expect(filter.lastCurves.count == 1 && filter.lastCurves.first?.samples.count == 4, "the filter does not keep the curves it showed")
expect(filter.lastCurves.first?.samples.map(\.count) == [12, 12, 12, 12], "a sample does not count the pixels of its ROI: \(filter.lastCurves.first?.samples.map(\.count) ?? [])")
let outcome = dynamic.roiEnhancementProcessCurrentSeries()
let pixelCounts = ((outcome["curves"] as? [NSDictionary])?.first?["samples"] as? [NSDictionary])?.compactMap { ($0["count"] as? NSNumber)?.intValue }
expect(pixelCounts == [12, 12, 12, 12], "the outcome given by selector does not count the pixels: \(String(describing: pixelCounts))")
let chart = ROIEnhancementChartPresenter.chart(of: dynamic)
expect(chart != nil, "no chart window for the viewer")
if let chart, let window = chart.window {
    expect(window.isVisible, "the chart is not on the screen")
    expect(window.parent === dynamic.window && (dynamic.window?.childWindows ?? []).contains(window), "the chart is not above its viewer's window")
    expect(!window.canBecomeMain, "the chart takes the viewer's place as main window: the menu item would not reach the viewer")
    expect(window.title == "ROI Enhancement — Perfusion (1)", "the title keeps the spaces the viewer pads its own with: \"\(window.title)\"")
    let content = chart.chartView.content
    expect(content.series.map(\.name) == ["vessel, left"], "series: \(content.series.map(\.name))")
    expect(content.colours.count == 1 && content.colours[0].alphaComponent == 1 && content.colours[0].redComponent == 1, "the curve has not the ROI's colour, opaque")
    expect(content.timeAxis == .seconds && content.unit == "HU" && content.message.isEmpty, "axis \(content.timeAxis), unit \(content.unit)")
    let samples = content.series.first?.samples ?? []
    expect(samples.map(\.time) == [0, 2, 4, 6], "times: \(samples.map(\.time))")
    expect(samples.map(\.mean) == [100, 110, 120, 130] && samples.map(\.minimum) == [95, 105, 115, 125] && samples.map(\.maximum) == [107.5, 117.5, 127.5, 137.5],
           "values: \(samples)")
    expect(chart.exportButton.isEnabled, "curves that cannot be exported")
    let csv = String(decoding: ROIEnhancementChart.file(content.series, axis: content.timeAxis).dropFirst(3), as: UTF8.self)
    expect(csv == "Time (s),ROI,Min,Mean,Max\r\n0.000,\"vessel, left\",95.000,100.000,107.500\r\n2.000,\"vessel, left\",105.000,110.000,117.500\r\n"
           + "4.000,\"vessel, left\",115.000,120.000,127.500\r\n6.000,\"vessel, left\",125.000,130.000,137.500\r\n", "csv: \(csv)")

    // The curve is drawn in the ROI's colour.
    window.contentView?.layoutSubtreeIfNeeded()
    let view = chart.chartView
    if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var red = 0
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                // The ROI's red, as the screen's colour space gives it; the band behind it is fainter.
                if let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   colour.redComponent > 0.8, colour.greenComponent < 0.45, colour.blueComponent < 0.25 { red += 1 }
            }
        }
        expect(red > 200, "the chart drew \(red) pixels of the curve")
    } else {
        expect(false, "the chart view cannot be drawn")
    }

    // Chosen again: the same window.
    _ = filter.filterImage("ROI Enhancement")
    expect(ROIEnhancementChartPresenter.chart(of: dynamic) === chart && dynamic.window?.childWindows?.count == 1, "a second chart for the same viewer")

    // The ROI changes: measured again, once for a burst of changes.
    vessel.level = 300
    let before = DCMPix.measurements
    for _ in 0..<5 { center.post(name: .OsirixROIChange, object: vessel) }
    expect(chart.chartView.content.series.first?.samples.first?.mean == 100, "measured inside the notification, before the change is complete")
    turn()
    expect(chart.chartView.content.series.first?.samples.map(\.mean) == [300, 310, 320, 330], "the chart did not follow the ROI")
    expect(DCMPix.measurements - before == 4, "\(DCMPix.measurements - before) measurements for one ROI over four phases")

    // A ROI of another viewer: nothing to measure.
    let stranger = ROI()
    let untouched = DCMPix.measurements
    center.post(name: .OsirixROIChange, object: stranger)
    turn()
    expect(DCMPix.measurements == untouched, "a ROI of another viewer had the curves measured again")
    // A ROI added to another viewer, leaving it, deallocated or gone from its list: the ROIs
    // of the image this viewer shows are those the curves were measured from.
    center.post(name: .OsirixAddROI, object: NSObject(), userInfo: ["ROI": stranger])
    center.post(name: .OsirixRemoveROI, object: stranger)
    center.post(name: .OsirixROIRemovedFromArray, object: nil)
    turn()
    expect(DCMPix.measurements == untouched, "a ROI added to or removed from another viewer had the curves measured again")
    // The viewer's own view announces the image it already shows, as it does when it takes the
    // zoom and pan another viewer hands on while a ROI is drawn there: nothing to measure.
    let measuredSoFar = chart.measurementCount
    for _ in 0..<3 { center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view) }
    turn(0.45)
    expect(DCMPix.measurements == untouched && chart.measurementCount == measuredSoFar,
           "the viewer announced the image it already showed, and the curves were measured \(chart.measurementCount - measuredSoFar) times")

    // A ROI added.
    let muscle = ROI()
    muscle.name = "muscle"
    muscle.level = 50
    muscle.nsColor = NSColor(calibratedRed: 0, green: 0, blue: 1, alpha: 1)
    for phase in 0..<4 { dynamic.rois[phase][0].append(muscle) }
    center.post(name: .OsirixAddROI, object: dynamic.view, userInfo: ["ROI": muscle])
    turn()
    expect(chart.chartView.content.series.map(\.name) == ["vessel, left", "muscle"] && chart.chartView.content.colours.count == 2, "the chart did not take the new ROI")

    // A ROI removed: announced before it leaves its list.
    center.post(name: .OsirixRemoveROI, object: muscle)
    for phase in 0..<4 { dynamic.rois[phase][0].removeLast() }
    turn()
    expect(chart.chartView.content.series.map(\.name) == ["vessel, left"], "the chart kept the ROI removed")

    // Another image, without a ROI: the chart stays, with the reason, and nothing to export.
    dynamic.view.curImage = 1
    center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
    turn(0.45)
    expect(window.isVisible && chart.chartView.content.series.isEmpty && chart.chartView.content.message.contains("ROI with an area"), "the image without a ROI: \(chart.chartView.content)")
    expect(!chart.exportButton.isEnabled, "nothing to export, and the button is enabled")
    expect(HorosAlertPanel.begun.count == 2, "the chart following its viewer raised an alert")
    dynamic.view.curImage = 0
    center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
    turn(0.45)
    expect(chart.chartView.content.series.count == 1 && chart.exportButton.isEnabled, "back on the image with the ROI, the curves did not return")

    // ROIs of one colour are drawn in a colour each of the palette, in their order; the one
    // with a colour of its own keeps it. Alone again, the first ROI has its colour back.
    let twin = ROI(), purple = ROI()
    twin.name = "twin"
    purple.name = "purple"
    purple.nsColor = NSColor(srgbRed: 0.5, green: 0, blue: 0.5, alpha: 1)
    for phase in 0..<4 { dynamic.rois[phase][0] = [vessel, purple, twin] }
    center.post(name: .OsirixAddROI, object: dynamic.view, userInfo: ["ROI": twin])
    turn()
    let drawn = chart.chartView.curveColours
    let palette = ROIEnhancementChart.palette
    expect(chart.chartView.content.colours.count == 3 && drawn.count == 3, "three ROIs, \(drawn.count) colours")
    if drawn.count == 3 {
        expect(near(drawn[0], palette[0].light) || near(drawn[0], palette[0].dark), "the first of two ROIs of one colour is not in the palette's first colour: \(drawn[0])")
        expect(near(drawn[2], palette[1].light) || near(drawn[2], palette[1].dark), "the second is not in the palette's second colour: \(drawn[2])")
        expect(near(drawn[1], ROIEnhancementChart.Colour(red: 0.5, green: 0, blue: 0.5)), "the ROI with a colour of its own lost it: \(drawn[1])")
    }
    for phase in 0..<4 { dynamic.rois[phase][0] = [vessel] }
    center.post(name: .OsirixROIRemovedFromArray, object: nil)
    turn()
    expect(chart.chartView.curveColours.count == 1 && chart.chartView.curveColours[0].usingColorSpace(.sRGB) == chart.chartView.content.colours[0].usingColorSpace(.sRGB),
           "a ROI alone is not drawn in its own colour")

    // Images that change one after the other, twenty in less than half a second: measured
    // a few times, not twenty, and the last image is the one the chart ends on.
    turn(0.3)
    var counted = chart.measurementCount
    for step in 0..<20 {
        dynamic.view.curImage = step % 2 == 0 ? 1 : 0
        center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
        turn(0.02)
    }
    expect(dynamic.view.curImage == 0, "the scroll of the test does not end on the image with the ROI")
    turn(0.45)
    expect((1...4).contains(chart.measurementCount - counted), "\(chart.measurementCount - counted) measurements for twenty images in less than half a second")
    expect(chart.chartView.content.series.count == 1, "the chart did not end on the last image shown")

    // The viewer plays its phases: no measurement for its frames; a ROI edit is measured all
    // the same; and the phase it stops on is measured, once.
    turn(0.3)
    counted = chart.measurementCount
    dynamic.playing4D = true
    for step in 0..<12 {
        dynamic.horos_curMovieIndex = Int16((step + 1) % 4)
        center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
        turn(0.03)
    }
    turn(0.4)
    expect(chart.measurementCount == counted, "\(chart.measurementCount - counted) measurements while the viewer plays its phases")
    vessel.level = 500
    center.post(name: .OsirixROIChange, object: vessel)
    turn()
    expect(chart.measurementCount == counted + 1 && chart.chartView.content.series.first?.samples.first?.mean == 500, "a ROI edit waits for the viewer to stop playing")
    dynamic.horos_curMovieIndex = 1
    center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
    turn(0.6)
    expect(chart.measurementCount == counted + 1, "measured again while the viewer still plays")
    dynamic.playing4D = false
    turn(0.6)
    expect(chart.measurementCount == counted + 2, "\(chart.measurementCount - counted - 1) measurements once the viewer stopped, not one")
    turn(0.6)
    expect(chart.measurementCount == counted + 2, "the chart goes on measuring a viewer at rest")

    // The same while it plays its images; then back on the image of the ROI.
    counted = chart.measurementCount
    dynamic.horos_timer = Timer(timeInterval: 1000, repeats: false) { _ in }
    dynamic.view.curImage = 1
    center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
    turn(0.6)
    expect(chart.measurementCount == counted, "measured while the viewer plays its images")
    dynamic.horos_timer = nil
    turn(0.6)
    expect(chart.measurementCount == counted + 1, "not measured once the viewer stopped playing its images")
    dynamic.view.curImage = 0
    center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
    turn(0.45)
    vessel.level = 300
    center.post(name: .OsirixROIChange, object: vessel)
    turn()

    // The movie stops on a phase the ROI was not drawn in: the chart keeps the curves it
    // measured, with their export, and the item chosen there brings no sheet.
    for phase in 1..<4 { dynamic.rois[phase][0] = [] }
    dynamic.horos_curMovieIndex = 2
    center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
    turn(0.45)
    func keepsVessel() -> Bool {
        chart.chartView.content.series.map(\.name) == ["vessel, left"] && chart.chartView.content.series.first?.samples.map(\.mean) == [300, 310, 320, 330]
            && chart.chartView.content.message.isEmpty && chart.exportButton.isEnabled
    }
    expect(keepsVessel(), "on a phase without the ROI the chart lost its curves: \(chart.chartView.content)")
    let sheets = HorosAlertPanel.begun.count
    expect(filter.filterImage("ROI Enhancement") == 0 && filter.lastCode == missingROI, "the item on a phase without the ROI: \(filter.lastCode)")
    expect(HorosAlertPanel.begun.count == sheets && keepsVessel() && ROIEnhancementChartPresenter.chart(of: dynamic) === chart,
           "the item chosen where the chart keeps its curves raised a sheet, or cleared them")
    // A ROI removed elsewhere: nothing changed here.
    center.post(name: .OsirixRemoveROI, object: stranger)
    turn()
    expect(keepsVessel(), "a ROI removed elsewhere cleared the curves kept")
    // Another image has not those curves; back on theirs, in that phase, they are shown again.
    dynamic.view.curImage = 1
    center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
    turn(0.45)
    expect(chart.chartView.content.series.isEmpty && chart.chartView.content.message.contains("ROI with an area") && !chart.exportButton.isEnabled,
           "another image shows the curves of the first")
    dynamic.view.curImage = 0
    center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
    turn(0.45)
    expect(keepsVessel(), "back on the image of the curves, in a phase without the ROI, they did not return")
    // A ROI drawn in that phase gives new curves.
    let late = ROI()
    late.name = "late"
    late.level = 700
    dynamic.rois[2][0] = [late]
    center.post(name: .OsirixAddROI, object: dynamic.view, userInfo: ["ROI": late])
    turn()
    expect(chart.chartView.content.series.map(\.name) == ["late"] && chart.chartView.content.series.first?.samples.first?.mean == 700,
           "a ROI drawn where the curves were kept did not give new ones")
    // Removed where its curves were measured: the reason, and nothing to export.
    dynamic.rois[2][0] = []
    center.post(name: .OsirixROIRemovedFromArray, object: nil)
    turn()
    expect(chart.chartView.content.series.isEmpty && chart.chartView.content.message.contains("ROI with an area") && !chart.exportButton.isEnabled,
           "the curves of a ROI removed where they were measured are kept")
    // And they are not kept on another phase after that.
    dynamic.horos_curMovieIndex = 3
    center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
    turn(0.45)
    expect(chart.chartView.content.series.isEmpty, "curves of a ROI that was removed came back on another phase")
    dynamic.horos_curMovieIndex = 0
    for phase in 1..<4 { dynamic.rois[phase][0] = [vessel] }
    center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
    turn(0.45)
    expect(keepsVessel(), "back on the phase of the ROI its curves were not measured")

    // A second viewer, its phases without dates: a chart of its own, by phase.
    let undated = ViewerController(phases: 3, dated: false, title: "")
    undated.window?.orderFront(nil)
    let other = ROI()
    for phase in 0..<3 { undated.rois[phase][0] = [other] }
    let second = ROIEnhancementFilter()
    _ = second.prepareFilter(undated)
    expect(second.filterImage("ROI Enhancement") == 0 && second.lastCode == 0, "the second viewer: \(second.lastCode)")
    let otherChart = ROIEnhancementChartPresenter.chart(of: undated)
    expect(otherChart != nil && otherChart !== chart, "the second viewer has no chart of its own")
    expect(otherChart?.window?.title == "ROI Enhancement", "title without a viewer title: \(otherChart?.window?.title ?? "")")
    expect(otherChart?.chartView.content.timeAxis == .phase && otherChart?.chartView.content.series.first?.samples.map(\.time) == [1, 2, 3],
           "phases without dates are not charted by their number, from 1")
    let phaseCSV = String(decoding: ROIEnhancementChart.file(otherChart?.chartView.content.series ?? [], axis: .phase).dropFirst(3), as: UTF8.self)
    expect(phaseCSV.hasPrefix("Phase,ROI,Min,Mean,Max\r\n1,ROI,") && phaseCSV.contains("\r\n3,ROI,"), "the file does not count the phases from 1: \(phaseCSV)")
    expect(ROIEnhancementChartPresenter.chart(of: dynamic) === chart, "the first viewer lost its chart")

    // The viewer closes: its chart with it.
    dynamic.closing = true
    dynamic.window?.close()
    turn()
    expect(!window.isVisible, "the chart outlived its viewer")
    expect(ROIEnhancementChartPresenter.chart(of: dynamic) == nil && window.parent == nil, "the closed chart is still kept")
    expect(otherChart?.window?.isVisible == true, "the other viewer's chart closed too")
    // A closed chart measures no more, and the removal of a ROI that was never the other
    // viewer's does not have that viewer's chart measure again.
    let after = DCMPix.measurements
    vessel.level = 900
    center.post(name: .OsirixROIChange, object: vessel)
    center.post(name: .OsirixDCMUpdateCurrentImage, object: dynamic.view)
    turn()
    expect(DCMPix.measurements == after, "a closed chart goes on measuring")
    center.post(name: .OsirixRemoveROI, object: vessel)
    turn()
    expect(DCMPix.measurements == after, "after a removal in a closed viewer, \(DCMPix.measurements - after) measurements")
    expect(chart.chartView.content.series.first?.samples.first?.mean == 300, "a closed chart was drawn again")

    // Its own close button: forgotten, and opened again by the item.
    otherChart?.window?.performClose(nil)
    otherChart?.close()
    turn()
    expect(ROIEnhancementChartPresenter.chart(of: undated) == nil, "a chart closed by its user is still kept")
    expect(second.filterImage("ROI Enhancement") == 0 && ROIEnhancementChartPresenter.chart(of: undated)?.window?.isVisible == true,
           "the item does not open the chart again")
    ROIEnhancementChartPresenter.chart(of: undated)?.close()
}

// What is not a viewer of the application goes on through the selector.
final class Outsider: NSObject, ROIEnhancementViewerProcessing {
    func roiEnhancementProcessCurrentSeries() -> NSDictionary {
        ["code": NSNumber(value: Int32(2)), "reason": "no ROI here", "curves": [Any]()]
    }
}
let outside = ROIEnhancementFilter()
_ = outside.prepareFilter(Outsider())
let alerts = HorosAlertPanel.begun.count
expect(outside.filterImage("ROI Enhancement") == missingROI && outside.lastCode == missingROI && outside.lastReason == "no ROI here",
       "a viewer no presenter answers for: \(outside.lastCode) \(outside.lastReason)")
expect(HorosAlertPanel.begun.count == alerts, "an alert for a viewer that has no window")

// The time rule the axis is named by.
let dates: [Date?] = [Date(timeIntervalSince1970: 10), Date(timeIntervalSince1970: 12)]
expect(ROIEnhancement.phaseTimesAreSeconds(acquisition: dates, filed: [nil, nil]), "acquisition times are seconds")
expect(ROIEnhancement.phaseTimesAreSeconds(acquisition: [nil, dates[1]], filed: dates), "filed dates are seconds")
expect(!ROIEnhancement.phaseTimesAreSeconds(acquisition: [nil, dates[1]], filed: [dates[0], nil]), "a phase without a time leaves the index")
expect(!ROIEnhancement.phaseTimesAreSeconds(acquisition: [], filed: []), "no phase has no seconds")
expect(ROIEnhancement.phaseTimes(acquisition: [nil, dates[1]], filed: [dates[0], nil]) == [0, 1], "the index is the last resort")

if failed { exit(1) }
print("ok")
'''

with tempfile.TemporaryDirectory(prefix='horos-roi-enhancement-chart-') as folder:
    work = Path(folder)
    target = ['-target', 'arm64-apple-macos15.0']
    flags = []
    for module in ('IsiXROI', 'IsiXImaging'):
        for flag in isix_modules.module_flags(module, work / 'modules', target):
            if flag.startswith('-l') and flag in flags:
                continue
            flags.append(flag)
    (work / 'StandIns.swift').write_text(STAND_INS)
    (work / 'main.swift').write_text(DRIVER)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'Horos', *target, *flags,
                            *map(str, sources), str(work / 'StandIns.swift'), str(work / 'main.swift'), '-o', str(work / 'chart')],
                           capture_output=True, text=True)
    if built.returncode != 0:
        raise SystemExit('FAIL: the chart does not compile with its stand-ins\n' + built.stderr[-6000:])
    ran = subprocess.run([str(work / 'chart')], capture_output=True, text=True, timeout=120)
    failures += [line[len('FAIL: '):] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
    if ran.returncode != 0 and not failures:
        failures.append('the chart program ended with %d\n%s' % (ran.returncode, (ran.stdout + ran.stderr)[-3000:]))

for failure in failures:
    print('FAIL: ' + failure)
if failures:
    raise SystemExit(1)
print('ok: ROI Enhancement charts the curves of each viewer, follows its ROIs and images, closes with it, and tells a refusal on its window')
