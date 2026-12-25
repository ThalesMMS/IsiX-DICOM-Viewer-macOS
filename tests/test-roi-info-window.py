#!/usr/bin/env python3
"""ROI Info edits and calibrates the ROI it shows, in the viewer that has it,
and writes to it only what was typed in the window.

The whole ROIWindow.swift runs over doubles of the viewers and their ROIs
(roi_edit_harness.py), with its fields made here in place of the nib, the
-roiSelected: of the views (DCMView+WindowLevel.swift), ROIEditSteps.swift and
ROIEventEmitter.swift. It is checked that:

* a ROI selected is shown with the viewer that lists it, whichever of the views
  hears of the selection first: a Recalibrate and a name given to all of the
  same name reach that viewer only, and a ruler the viewer does not list
  calibrates nothing and asks for no length;
* a calibration gives every time point the new spacing and the manual source,
  with the ROIs already there; an image two time points share, and an ultrasound
  region two images share, are scaled once; an image that would have no valid
  spacing, in any time point, leaves all as they were;
* a name or a comment given to the ROI elsewhere, as a contour joined to the
  object of the next image, a renaming in the ROI Manager or a generated contour
  corrected by hand, is still there after a while, after another ROI is selected
  and after the window or the viewer closes, and is shown in the window; what is
  typed in the window is stored;
* a calibration takes the millimetres off the note of a measure between slices,
  and off no other text;
* with "All with same name", a name typed through that of another group leaves
  that group as it is; the ROIs of the group edited have the name when the
  editing ends, and one undo step has all their former names. A group given the
  name of another on purpose leaves the look of that one as it is.

    python3 tests/test-roi-info-window.py
"""
import sys

import roi_edit_harness
from roi_edit_harness import SOURCES, members


def patched(text, *changes):
    for old, new in changes:
        assert text.count(old) == 1, f'{old!r} is there {text.count(old)} times; this test needs a new look'
        text = text.replace(old, new)
    return text


# What ROI Info reads besides the ROI Manager. The name of a ROI announces its
# change, as the application's does, and its comments do not.
roi_edit_harness.DOUBLES = patched(
    roi_edit_harness.DOUBLES,
    ('case tPlain = 20,', 'case tPlain = 20, tLayerROI = 24,'),
    ('public class DCMPix: NSObject {', '''public class DCMPix: NSObject {
    var pixelSpacingX = 0.5, pixelSpacingY = 0.5, measurementScaleSource = ImageScaleSource.unknown
    var usRegions: NSMutableArray!
    func hasUSRegions() -> Bool { (usRegions?.count ?? 0) > 0 }
'''),
    ('    var name: String!, comments: String!\n', '''    var name: String! { didSet { if name != oldValue { NotificationCenter.default.post(name: .OsirixROIChange, object: self) } } }
    var comments: String!
    var pixelSpacingX = 0.5, pixelSpacingY = 0.5, hasUltrasoundRegions = false, isAliased = false, isSpline = false
    var pix: DCMPix!
    func forgetStatistics() {}
    func dataString() -> String? { nil }
    func dataValues() -> NSMutableArray? { nil }
    static func saveDefaultSettings() {}
'''),
    ('    func horos_roiList(at index: Int)', '    func horos_pixList(at index: Int) -> NSMutableArray? { pixList() }\n    func horos_roiList(at index: Int)'),
    ('    @objc func curROI() -> ROI! { nil }\n', ''))

INFO = patched(
    (SOURCES / 'ROIWindow.swift').read_text(encoding='utf-8'),
    ('self.init(windowNibName: "ROI")', 'self.init(window: managerWindow())\n        makeFields()'),
    ('        window?.setFrameAutosaveName("ROIInfoWindow")\n', ''),
    ('    private var roiNames: NSArray?\n', '    private var roiNames: NSArray?\n    public override var windowNibName: NSNib.Name? { "ROI" }\n'))

MORE = r'''
import AppKit
import IsiXImaging
import IsiXROI

typealias MyNSTextView = NSTextView
extension NSNotification.Name { static let OsirixAddROI = NSNotification.Name("addROI") }
func roiChartUInt16(_ value: Double) -> UInt16 { UInt16(min(max(value, 0), 65535)) }
final class HistoWindow: NSWindowController { convenience init(roi: ROI!) { self.init(window: nil) } }
final class PlotWindow: NSWindowController { convenience init(roi: ROI!) { self.init(window: nil) } }
@MainActor enum ViewerROIInterchange {
    static func saveArchive(_ rois: NSMutableArray, toFile path: String) {}
    static func saveXML(_ xml: NSMutableDictionary, to url: URL) {}
}
struct ROIInterchangeType { init?(rawValue: Int) { nil }; var name: String { "" } }
enum ViewROIEditing { enum XMLImages { static func image(of pix: DCMPix?) -> ROIXMLPlacement.Image? { nil } } }
@MainActor enum HorosAlertPanel {
    static var shown = 0
    @discardableResult static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { shown += 1; return 0 }
    @discardableResult static func runInformational(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { shown += 1; return 0 }
    @discardableResult static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { shown += 1; return 0 }
}
extension ViewerController { func generateROINamesArray() -> NSArray? { nil } }

@MainActor enum ViewerIntersliceMeasure {
''' + members('ViewerController+ROIGeometry.swift', 'private static let summaryPattern', 'static func expire(_ roi: ROI) {') + r'''
}

extension DCMView {
    func is2DViewer() -> Bool { true }
''' + members('DCMView+WindowLevel.swift', 'public dynamic func roiSelected(').replace('public dynamic ', '') + r'''
}

extension ROIWindow {
    /// What the nib gives the window.
    func makeFields() {
        let owner = unsafeBitCast(self, to: NSComboBoxDelegate.self)
        name = NSComboBox(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        name.delegate = owner
        name.target = self
        name.action = #selector(setTextData(_:))
        (name.cell as! NSComboBoxCell).sendsActionOnEndEditing = true
        comments = NSTextView(frame: NSRect(x: 10, y: 50, width: 200, height: 80))
        window!.contentView!.addSubview(name)
        window!.contentView!.addSubview(comments)
        window!.delegate = unsafeBitCast(self, to: NSWindowDelegate.self)
        setAllWithSameName(NSButton(checkboxWithTitle: "", target: nil, action: nil))
        recalibrateWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80), styleMask: [.titled], backing: .buffered, defer: true)
        recalibrateWindow.isReleasedWhenClosed = false
        recalibrateValue = NSTextField()
    }
}

/// A Length of 100 pixels.
final class Ruler: ROI {
    override init(_ name: String, _ comments: String? = nil) {
        super.init(name, comments)
        type = .tMesure
        points = NSMutableArray(array: [MyPoint(0, 0), MyPoint(100, 0)])
    }
    override func mesureLength(_ pixels: UnsafeMutablePointer<Float>?) -> Float {
        pixels?.pointee = 100
        return Float(100 * pixelSpacingX / 10)
    }
}

/// A viewer of several time points, each of images with their ROIs.
final class Series: ViewerController {
    let phases: [(pixes: NSMutableArray, rois: NSMutableArray)]
    init(_ phases: [[(DCMPix, [ROI])]]) {
        self.phases = phases.map { (NSMutableArray(array: $0.map(\.0)), NSMutableArray(array: $0.map { NSMutableArray(array: $0.1) })) }
        super.init([])
        horos_maxMovieIndex = Int16(phases.count)
    }
    required init?(coder: NSCoder) { nil }
    override var rois: [ROI] { phases.flatMap { ($0.rois as! [[ROI]]).flatMap { $0 } } }
    var pixes: [DCMPix] { phases.flatMap { $0.pixes as! [DCMPix] } }
    override func horos_pixList(at index: Int) -> NSMutableArray? { phases[index].pixes }
    override func horos_roiList(at index: Int) -> NSMutableArray? { phases[index].rois }
    override func pixList() -> NSMutableArray! { phases[Int(horos_curMovieIndex)].pixes }
    override func roiList() -> NSMutableArray! { phases[Int(horos_curMovieIndex)].rois }
    var spacings: [Double] { pixes.map(\.pixelSpacingX) + rois.map(\.pixelSpacingX) }
    var names: [String] { rois.map { $0.name } }
}
'''

DRIVER = r'''
import AppKit
import IsiXImaging

@MainActor func open(_ roi: ROI, _ viewer: ViewerController) -> ROIWindow {
    let window = Unmanaged.passRetained(ROIWindow(roi: roi, viewer)).takeUnretainedValue()
    window.window!.orderFront(nil)
    return window
}
/// The timer of the window has gone off a few times.
@MainActor func wait() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35)) }
/// Replaces the name by `keys`, one after another, as they are typed.
@MainActor func type(_ keys: String, in window: ROIWindow) {
    if window.name.currentEditor() == nil { window.window!.makeFirstResponder(window.name) }
    guard let editor = window.name.currentEditor() as? NSTextView else { return check(false, "the name is not edited") }
    editor.selectAll(nil)
    for key in keys {
        editor.insertText(String(key), replacementRange: editor.selectedRange())
        window.getName(nil)
    }
}
@MainActor func enter(_ window: ROIWindow) { window.window!.makeFirstResponder(nil) }
/// Every view hears of the selection, in this order.
@MainActor func select(_ roi: ROI, _ viewers: ViewerController...) {
    let note = NSNotification(name: .OsirixROISelected, object: roi)
    for viewer in viewers { viewer.first.roiSelected(note) }
}
/// Recalibrate, with `text` for the length; whether it was asked for.
@MainActor func recalibrate(_ window: ROIWindow, to text: String) -> Bool {
    var asked = false
    let answer = Timer(timeInterval: 0.1, repeats: false) { _ in
        MainActor.assumeIsolated {
            guard NSApp.modalWindow != nil else { return }
            asked = true
            window.recalibrateValue.stringValue = text
            NSApp.stopModal(withCode: NSApplication.ModalResponse(rawValue: 1))
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                               context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    RunLoop.main.add(answer, forMode: .modalPanel)
    window.recalibrate(nil)
    answer.invalidate()
    return asked
}

// Two radiographs side by side, the ruler of each named alike.
@MainActor func twoViewers() {
    for newestFirst in [false, true] {
        let a = Ruler("Length 1"), b = Ruler("Length 1"), others = [ROI("Length 1"), ROI("Length 1")]
        let left = Series([[(DCMPix(), [a]), (DCMPix(), [others[0]])]]), right = Series([[(DCMPix(), [b]), (DCMPix(), [others[1]])]])
        let window = open(a, left)
        if newestFirst { select(b, right, left) } else { select(b, left, right) }
        check(window.curROI() === b, "the ROI selected is not shown")
        check(recalibrate(window, to: "10"), "no length was asked for")
        check(left.spacings == [0.5, 0.5, 0.5, 0.5] && left.pixes.allSatisfy { $0.measurementScaleSource == .unknown },
              "the other viewer was calibrated: \(left.spacings)")
        check(right.spacings == [1, 1, 1, 1] && right.pixes.allSatisfy { $0.measurementScaleSource == .manual }, "the viewer of the ruler: \(right.spacings)")
        window.allWithSameNameButton!.state = .on
        type("Marker", in: window)
        enter(window)
        check(left.names == ["Length 1", "Length 1"] && right.names == ["Marker", "Marker"], "renamed: \(left.names), \(right.names)")

        // With the viewer of another: nothing is calibrated, until it is clicked in its own.
        window.setROI(a, right)
        check(!recalibrate(window, to: "20") && left.spacings == [0.5, 0.5, 0.5, 0.5] && right.spacings == [1, 1, 1, 1], "a ruler that is not of the viewer")
        window.setROI(a, left)
        select(a, right, left)
        check(recalibrate(window, to: "20") && left.spacings == [2, 2, 2, 2] && right.spacings == [1, 1, 1, 1], "clicked in its own viewer: \(left.spacings)")
        window.window!.close()
    }
}

@MainActor func timePoints() {
    func region() -> USRegion {
        let region = USRegion()
        region.regionSpatialFormat = 1
        region.physicalUnitsXDirection = 3
        region.physicalUnitsYDirection = 3
        region.physicalDeltaX = 0.05
        region.physicalDeltaY = 0.05
        return region
    }
    let shared = DCMPix(), first = DCMPix(), second = DCMPix(), ruler = Ruler("Length"), there = Ruler("Length")
    second.pixelSpacingY = 1
    let viewer = Series([[(first, [ruler]), (shared, [])], [(second, [there]), (shared, [ROI("Oval")])]])
    let window = open(ruler, viewer)
    check(recalibrate(window, to: "10"), "no length was asked for")
    check(viewer.spacings.allSatisfy { $0 == 1 } && viewer.pixes.allSatisfy { $0.measurementScaleSource == .manual }, "the time points: \(viewer.spacings)")
    check(second.pixelSpacingY == 2 && there.pixelSpacingY == 2 && there.mesureLength(nil) == 10, "the proportion of an image of the other time point")

    // The copy of an ultrasound image has its very regions.
    let probe = DCMPix(), copy = DCMPix(), regions = NSMutableArray(array: [region()])
    (probe.usRegions, copy.usRegions) = (regions, regions)
    let echo = Series([[(probe, []), (shared, [])], [(copy, []), (probe, []), (shared, [])]])
    check(ViewerRulerCalibration(viewer: echo).apply(resolution: 3, factor: 2), "ultrasound: refused")
    let deltas = regions.map { ($0 as! USRegion).physicalDeltaX }
    check(probe.pixelSpacingX == 1 && copy.pixelSpacingX == 1 && deltas == [0.1] && shared.pixelSpacingX == 3, "ultrasound: \(echo.spacings), \(deltas)")

    second.pixelSpacingX = 1e-300
    let before = viewer.spacings
    check(!ViewerRulerCalibration(viewer: viewer).apply(resolution: 5, factor: 2) && viewer.spacings == before, "an image of the other time point without a valid spacing")
    window.window!.close()
}

@MainActor func editedElsewhere() {
    func shown() -> (Series, ROIWindow, ROI, ROI) {
        let roi = ROI("Oval 2", "first"), other = ROI("Other"), viewer = Series([[(DCMPix(), [roi, other])]])
        return (viewer, open(roi, viewer), roi, other)
    }
    typealias Leaving = (String, (Series, ROIWindow, ROI) -> Void)
    let leavings: [Leaving] = [
        ("a while", { _, _, _ in wait() }),
        ("another ROI", { viewer, window, other in window.setROI(other, viewer) }),
        ("a while and another ROI", { viewer, window, other in wait(); window.setROI(other, viewer); wait() }),
        ("the window left", { _, window, _ in NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window.window) }),
        ("the window closed", { _, window, _ in window.window!.close() }),
        ("the viewer closed", { viewer, _, _ in NotificationCenter.default.post(name: .OsirixCloseViewer, object: viewer) }),
    ]
    for (what, leave) in leavings {
        // A contour joined to the object of the next image, or a ROI renamed; and a comment, which is not announced.
        let (viewer, window, roi, other) = shown()
        roi.name = "Oval 1"
        roi.comments = "second"
        leave(viewer, window, other)
        check(roi.name == "Oval 1" && roi.comments == "second", "\(what): \(describe(roi))")
        check(other.name == "Other" && other.comments == nil && viewer.steps.isEmpty, "\(what): the other ROI, or \(viewer.steps.count) steps")
        if window.curROI() === roi, !window.closing {
            wait()
            check(window.name.stringValue == "Oval 1" && window.comments.string == "second", "\(what): the window shows \(window.name.stringValue), \(window.comments.string)")
        }
        if !window.closing { window.window!.close() }

        // A generated contour corrected by hand is no longer marked as generated.
        let generated = ROI("Lesion", "morphing generated"), next = ROI("Next"), series = Series([[(DCMPix(), [generated, next])]])
        let info = open(generated, series)
        generated.comments = ""
        leave(series, info, next)
        check(generated.comments == "", "\(what): marked \(generated.comments ?? "nil") again")
        if !info.closing { info.window!.close() }

        // What is typed in the window is the ROI's, with what was given elsewhere to the other field.
        let (own, typed, edited, last) = shown()
        type("Cyst", in: typed)
        edited.comments = "elsewhere"
        leave(own, typed, last)
        check(edited.name == "Cyst" && edited.comments == "elsewhere", "\(what): a name typed: \(describe(edited))")
        if !typed.closing { typed.window!.close() }
        let (its, commented, noted, after) = shown()
        commented.comments.string = "stable"
        noted.name = "Lesion"
        leave(its, commented, after)
        if !commented.closing { commented.window!.close() }
        check(noted.name == "Lesion" && noted.comments == "stable", "\(what): a comment typed: \(describe(noted))")
    }
    // A text with line breaks, or made of combined characters, is not taken for one typed.
    let text = ROI("e\u{301}\nb\rc", "x\r\ny"), viewer = Series([[(DCMPix(), [text])]]), window = open(text, viewer)
    wait()
    window.window!.close()
    check(viewer.steps.isEmpty && (text.name as NSString).isEqual(to: "e\u{301}\nb\rc") && text.comments == "x\r\ny", "a text of several lines: \(describe(text))")
}

@MainActor func notes() {
    let outdated = "Scale changed: measure between slices again"
    func note(_ name: String, _ comments: String?) -> ROI { let roi = ROI(name, comments); roi.type = .tText; return roi }
    let made = "12.30 mm projection / 14.05 mm 3D (axial)", summary = "12.30 mm proj / 14.05 mm 3D (axial)"
    let rois = [note(made, summary), note(made, summary + "\nT1 → T2"), note("Projeção 12.30 mm / 14.05 mm 3D (axial)", summary), note("Gap", summary),
                note(made, "seen"), note("Tumour of 12.30 mm", "12.30 mm"), ROI(made, summary)]
    let viewer = Series([[(DCMPix(), Array(rois[..<3]))], [(DCMPix(), Array(rois[3...]))]])
    check(ViewerRulerCalibration(viewer: viewer).apply(resolution: 1, factor: 2), "refused")
    let texts = rois.map { "\($0.name!)|\($0.comments!)" }
    check(texts == ["\(outdated)|", "\(outdated)|T1 → T2", "\(outdated)|", "Gap|\(outdated)", "\(outdated)|seen", "Tumour of 12.30 mm|12.30 mm", "\(made)|\(summary)"],
          "the notes: \(texts)")
}

@MainActor func groups() {
    func series() -> (Series, [ROI], [ROI]) {
        let mets = (0..<3).map { _ in ROI("Polygon 5") }, livers = (0..<3).map { _ in ROI("Liver") }
        mets[0].rgbcolor.red = 100
        for liver in livers { liver.rgbcolor.red = 500; liver.thickness = 7; liver.opacity = 0.3 }
        return (Series([zip(mets, livers).map { (DCMPix(), [$0, $1]) }]), mets, livers)
    }
    let endings: [(String, (Series, ROIWindow, ROI) -> Void)] = [
        ("the field left", { _, window, _ in enter(window) }),
        ("the action", { _, window, _ in window.setTextData(window.name) }),
        ("another ROI", { viewer, window, other in window.setROI(other, viewer) }),
        ("the window left", { _, window, _ in NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window.window) }),
        ("the window closed", { _, window, _ in window.window!.close() }),
    ]
    for (what, end) in endings {
        let (viewer, mets, livers) = series(), former = viewer.rois.map(describe), untouched = livers.map(describe)
        let window = open(mets[0], viewer)
        window.allWithSameNameButton!.state = .on
        type("Liver met", in: window)
        check(livers.map(describe) == untouched, "\(what): typed through the name of another group: \(livers.map(describe))")
        end(viewer, window, livers[1])
        check(mets.allSatisfy { $0.name == "Liver met" && $0.rgbcolor.red == 100 }, "\(what): the group is \(mets.map(describe))")
        check(livers.map(describe) == untouched, "\(what): the other group is \(livers.map(describe))")
        check(viewer.steps == [former], "\(what): \(viewer.steps.count) undo steps, not one with the former names")
        if !window.closing { window.window!.close() }
        check(viewer.steps.count == 1 && livers.map(describe) == untouched, "\(what): changed as the window closed")
    }
    // The window is left with the name of the other group, and the typing goes on.
    let (viewer, mets, livers) = series(), untouched = livers.map(describe), window = open(mets[0], viewer)
    window.allWithSameNameButton!.state = .on
    type("Liver", in: window)
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window.window)
    check(mets.allSatisfy { $0.name == "Liver" }, "the window left: \(mets.map(describe))")
    (window.name.currentEditor() as? NSTextView)?.insertText(" met", replacementRange: NSRange(location: 5, length: 0))
    enter(window)
    check(mets.allSatisfy { $0.name == "Liver met" } && livers.map(describe) == untouched, "typed after the window was left: \(viewer.names)")
    // Renamed as another group on purpose, that group keeps its look, also when the field is left after the name was entered or chosen.
    for chosen in [false, true] {
        let (viewer, mets, livers) = series(), former = viewer.rois.map(describe), untouched = livers.map(describe), window = open(mets[0], viewer)
        window.allWithSameNameButton!.state = .on
        type("Liver", in: window)
        if chosen { window.setTextData(window.name) }
        enter(window)
        check(mets.allSatisfy { $0.name == "Liver" && $0.rgbcolor.red == 100 } && livers.map(describe) == untouched, "given the name of another group: \(viewer.rois.map(describe))")
        check(viewer.steps == [former], "given the name of another group: \(viewer.steps.count) undo steps")
        window.window!.close()
    }
    // The ROI is renamed elsewhere while its name is edited here: the others stay as they are.
    do {
        let (viewer, mets, _) = series(), window = open(mets[0], viewer)
        window.allWithSameNameButton!.state = .on
        type("Cyst", in: window)
        mets[0].name = "Lesion"
        wait()
        enter(window)
        check(mets.map { $0.name } == ["Lesion", "Polygon 5", "Polygon 5"] && window.name.stringValue == "Lesion", "renamed elsewhere while edited: \(viewer.names)")
        window.window!.close()
    }
    // A thickness given while the name is typed: the group takes both, in a step each.
    do {
        let (viewer, mets, livers) = series(), untouched = livers.map(describe), window = open(mets[0], viewer)
        window.allWithSameNameButton!.state = .on
        type("Cyst", in: window)
        window.setThickness(NSSlider(value: 9, minValue: 1, maxValue: 20, target: nil, action: nil))
        check(mets.allSatisfy { $0.name == "Cyst" && $0.thickness == 9 } && livers.map(describe) == untouched, "a thickness while the name is typed: \(mets.map(describe))")
        enter(window)
        check(viewer.steps.count == 2, "a thickness while the name is typed: \(viewer.steps.count) undo steps")
        window.window!.close()
    }
    // Without the check, the ROI alone.
    window.allWithSameNameButton!.state = .off
    type("Cyst", in: window)
    enter(window)
    check(mets.map { $0.name } == ["Cyst", "Liver met", "Liver met"], "one ROI renamed: \(mets.map(describe))")
    window.window!.close()
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    twoViewers()
    timePoints()
    editedElsewhere()
    notes()
    groups()
    print(failures == 0 ? "ok" : "\(failures) failures")
    exit(failures == 0 ? 0 : 1)
}
'''

if __name__ == '__main__':
    emitter = (SOURCES / 'ROIEventEmitter.swift').read_text(encoding='utf-8')
    status = roi_edit_harness.run('roi-info-window', DRIVER, {'ROIWindow.swift': INFO, 'more.swift': MORE, 'emitter.swift': emitter})
    if status == 0:
        print('PASS: ROI Info edits and calibrates its ROI in the viewer that has it, and writes only what was typed in it')
    sys.exit(status)
