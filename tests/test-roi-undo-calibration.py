#!/usr/bin/env python3
"""An undo or a redo after a calibration leaves every ROI on the new scale, the
spacing typed in Calibrate Resolution is a calibration too, and a gesture that
changes no ROI leaves nothing to undo.

A calibration with a ruler changes the pixel spacing of every image of the
series and of every ROI on them. The states of the undo queue are copies with
the spacing of when they were recorded, and an undo put it back: only drawing a
ROI corrected it, so the ROIs of the images not shown kept lengths and areas of
the former scale in the ROI Manager, the CSV export and the volume.

The sheet of Calibrate Resolution gave the images a spacing and left the source
of their scale: an image without Pixel Spacing kept measuring in pixels.

The real undo queue (ViewerUndoQueue.swift, ViewerController+UndoQueue.swift),
the real spacing of the sheet (ViewerTypedSpacing.swift) and the real area, length and scale of a ROI are compiled over doubles of the
viewer, its view, its images and its ROIs. It is checked, on images that are
never shown, after an undo and after a redo, that:

* the area, the length and the source of the scale of each ROI, a ROI shown on
  every image among them, are those of the calibrated image, already when the
  ROI is announced;
* images of different spacing give each ROI the one of its own;
* the points, in pixels, do not move, and a length between two images, which
  is measured in the patient, keeps what it had;
* a ROI propagated as aliases is still one ROI on all its images, measured on
  the one shown, and those propagated as copies are still one on each;
* 0.2 mm typed for images without a spacing measure 100 pixels as 2 cm and the
  square as 4 cm², by hand, on the images not shown too; an image whose spacing
  the sheet leaves keeps its source, and so do the regions of an ultrasound image,
  with a message; the note of a measure between slices on them asks for the
  measure again in place of its millimetres, and a note of the user stays,
  also after an undo to a state recorded before it was typed; an interval, an
  origin or an orientation typed alone takes the millimetres off the notes too,
  on every image and in the states to undo, and a sheet closed as it opened
  leaves them;
* a press that changes no ROI, or only brings one to the front, records no step,
  pushes none out of a full queue and keeps the Redo; a contour of 25 points is
  one step, and what was deleted before it comes back with the next undo; an
  undo with the button down undoes that press;
* a length across slices drawn on another image, whose points are then where it
  shows there, has not changed, and neither has a ROI clicked on its label: the
  real signature and the real move of a label run here.

Which gestures keep a step is ROIUndoGesture's (IsiXROI), with its own tests.
The view is only read here: a press of a ROI tool or of the repulsor and the
Delete key begin a gesture, and the release of either button ends it.

    python3 tests/test-roi-undo-calibration.py
"""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
import objc_exception_guards  # noqa: E402
from isix_modules import module_flags  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
SKIPPED = 2
WHOLE = ['ViewerUndoQueue.swift', 'ViewerController+UndoQueue.swift', 'ViewerTypedSpacing.swift']
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def members(name, *signatures):
    """The declarations of `signatures` in the source `name`, each from its line through its closing brace."""
    source = (SOURCES / name).read_text(encoding='utf-8')
    code = indicator.swift_code(source)
    taken = []
    for signature in signatures:
        at = source.rindex('\n', 0, source.index(signature)) + 1
        depth, index = 0, code.index('{', at)
        while True:
            depth += {'{': 1, '}': -1}.get(code[index], 0)
            index += 1
            if depth == 0:
                break
        taken.append(source[at:index] + '\n')
    return '\n'.join(taken)


# What the real sources ask of the parts of the application not brought here.
DOUBLES = r'''
import AppKit
import IsiXImaging
import IsiXPreferences
import IsiXROI

public enum ToolMode: Int16 {
    case tMesure = 5, tROI = 6, tOval = 9, tOPolygon = 10, tCPolygon = 11, tText = 13, tPencil = 15, tPlain = 20, tAxis = 26, tDynAngle = 27, tTAGT = 29
}

func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}

extension Notification.Name {
    static let OsirixRemoveROI = Notification.Name("removeROI")
    static let OsirixROIChange = Notification.Name("roiChange")
    static let OsirixRecomputeROI = Notification.Name("recomputeROI")
}

public final class MyPoint: NSObject {
    let point: NSPoint
    var x: CGFloat { point.x }
    var y: CGFloat { point.y }
    init(_ x: CGFloat, _ y: CGFloat) { point = NSPoint(x: x, y: y) }
}

public final class DCMPix: NSObject {
    var pixelSpacingX: Double, pixelSpacingY: Double
    var measurementScaleSource = ImageScaleSource.detector
    var regions = 0
    var originX = 0.0, originY = 0.0, originZ = 0.0, sliceInterval = 3.0, spacingBetweenSlices = 0.0
    func orientation(_ vectors: UnsafeMutablePointer<Float>) { for (i, v) in [1, 0, 0, 0, 1, 0, 0, 0, 1].enumerated() { vectors[i] = Float(v) } }
    init(_ spacing: Double, at place: Int = 0) { pixelSpacingX = spacing; pixelSpacingY = spacing; originZ = Double(place) * 3 }
    func hasUSRegions() -> Bool { regions > 0 }
}

@MainActor enum HorosAlertPanel {
    static var messages = 0
    static func runInformational(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) { messages += 1 }
}

struct Region { var pixelSpacing: (x: Double, y: Double)? }
typealias USRegion = Region

struct RGBColor { var red: UInt16 = 0, green: UInt16 = 0, blue: UInt16 = 0 }
struct Mask {
    var width: Int32 = 0, height: Int32 = 0, upLeftX: Int32 = 0, upLeftY: Int32 = 0, downRightX: Int32 = 0, downRightY: Int32 = 0
    var buffer: UnsafeMutablePointer<UInt8>?
}
struct LabelView { func convertFromView2GL(_ point: NSPoint) -> NSPoint { point } }

/// The ROI: its area, its length, the source of its scale, its signature and
/// the move of its label are the application's.
public class ROI: NSObject {
    var _type: ToolMode
    var _rect: NSRect
    var _points: NSArray
    var _pixelSpacingX: Double, _pixelSpacingY: Double
    var pixelSpacingX: Double { get { _pixelSpacingX } set { _pixelSpacingX = newValue } }
    var pixelSpacingY: Double { get { _pixelSpacingY } set { _pixelSpacingY = newValue } }
    var name: String?
    var _name: String? { name }
    var type: ToolMode { _type }
    var comments: String? { get { _comments } set { _comments = newValue } }
    var _comments: String?, _thickness: Float = 1, _opacity: Float = 1, color = RGBColor(), _groupID = 0.0, mask = Mask()
    var fill = false, _locked = false, _selectable = true, _isSpline = false
    var _isAliased: Bool { isAliased }
    /// The label, shown away from its anchor by the edge of the view.
    var offsetTextBox_x: Float = 0, offsetTextBox_y: Float = 0
    let view: LabelView? = LabelView(), drawRect = NSRect(x: 38, y: 28, width: 50, height: 20), originAnchor = NSPoint(x: 10, y: 10)
    static func isEmptyRect(_ rect: NSRect) -> Bool { rect.isEmpty }
    var isAliased = false, isUnlistedCopy = false
    var persistentID: UUID?
    var pix: DCMPix?

    required init(_ type: ToolMode, _ name: String, spacing: Double, rect: NSRect = .zero, points: [MyPoint] = []) {
        _type = type; self.name = name; _rect = rect; _points = points as NSArray
        _pixelSpacingX = spacing; _pixelSpacingY = spacing
    }

    func undoCopy() -> ROI? {
        let copy = Swift.type(of: self).init(_type, name!, spacing: _pixelSpacingX, rect: _rect, points: _points as! [MyPoint])
        copy.isAliased = isAliased
        (copy.offsetTextBox_x, copy.offsetTextBox_y) = (offsetTextBox_x, offsetTextBox_y)
        (copy as? HorosVolumeLengthROI)?.payload = (self as? HorosVolumeLengthROI)?.payload
        return copy
    }
    static func releasingAnnounced(_ body: () -> Void) { body() }

    var hasUltrasoundRegions: Bool { false }
    var ultrasoundRegions: [USRegion] { [] }
    var ultrasoundAreaCorners: (NSPoint, NSPoint)? { nil }
    func ultrasound2DRegion(holding a: NSPoint, _ b: NSPoint) -> USRegion? { nil }
    func ultrasoundRegion(holding a: NSPoint, _ b: NSPoint, in regions: [USRegion]) -> USRegion? { nil }
    func ultrasoundScale(in region: USRegion?) -> (source: ImageScaleSource, index: Int?) { (.pixels, nil) }
    func myPoint(_ i: Int) -> MyPoint { _points[i] as! MyPoint }
    func area() -> Float { 0 }
    func ellipseArea() -> Float { 0 }
    func plainArea() -> Int { 0 }
@@ROI@@
}

public final class HorosVolumeLengthROI: ROI {
    var volumeIdentifier: String?
    var payload: NSDictionary?
    func volumeLengthDictionary() -> NSDictionary? { payload }
}

@MainActor public final class DCMView: NSObject {
    var curImage: Int16 = 0
    func setIndex(_ index: Int16) { curImage = index }
    func roiSet(_ roi: ROI?) {}
    func cancelLengthPlacement() {}
    func stopROIEditing() {}
}

struct Session {
    let preferences: any PreferenceStore = {
        let preferences = MemoryPreferences([:])
        preferences.set(20, for: ReconstructionPreferences.undoQueueSize)
        return preferences
    }()
}

@MainActor public class OSIWindowController: NSObject {
    @objc dynamic public func undo(_ sender: Any!) {}
    @objc dynamic public func redo(_ sender: Any!) {}
    @objc dynamic public func add(toUndoQueue string: String!) {}
}

@MainActor public final class ViewerController: OSIWindowController {
    var horos_maxMovieIndex: Int16 = 1, horos_curMovieIndex: Int16 = 0
    var horos_undoQueue: NSMutableArray? = NSMutableArray()
    var horos_redoQueue: NSMutableArray? = NSMutableArray()
    var horos_imageView: DCMView? = DCMView()
    let sessionGraph = Session()
    let images: NSMutableArray, lists: NSMutableArray

    init(_ spacings: [Double]) {
        images = NSMutableArray(array: spacings.enumerated().map { DCMPix($0.element, at: $0.offset) })
        lists = NSMutableArray(array: spacings.map { _ in NSMutableArray() })
    }
    func horos_pixList(at index: Int) -> NSMutableArray? { images }
    func horos_roiList(at index: Int) -> NSMutableArray? { lists }
    func volumeLengthROIs(forMovieIndex index: Int) -> [HorosVolumeLengthROI]! { [] }
    func register(_ roi: HorosVolumeLengthROI!, movieIndex: Int, anchor: AnyObject?) {}
    func attach(_ roi: HorosVolumeLengthROI!, movieIndex: Int) {}

    func add(_ roi: ROI, to image: Int) {
        (lists[image] as! NSMutableArray).add(roi)
        if !roi.isAliased { roi.pix = pix(image) }
    }
    func pix(_ image: Int) -> DCMPix { images[image] as! DCMPix }
    func roi(_ name: String, on image: Int) -> ROI? { (lists[image] as! [ROI]).first { $0.name == name } }

    /// What the Recalibrate button of a ruler does to the images and their ROIs.
    func calibrate(by factor: Double) {
        for i in 0..<images.count {
            pix(i).pixelSpacingX *= factor
            pix(i).pixelSpacingY *= factor
            pix(i).measurementScaleSource = .manual
            for roi in lists[i] as! [ROI] {
                roi.pixelSpacingX = pix(i).pixelSpacingX
                roi.pixelSpacingY = pix(i).pixelSpacingY
            }
        }
    }
}

@MainActor enum ViewerROIEdits {
    /// Called for each ROI announced after a change.
    static var changed: (ROI) -> Void = { _ in }
    static func post(_ name: Notification.Name, _ roi: Any?) { if name == .OsirixROIChange, let roi = roi as? ROI { changed(roi) } }
}
@MainActor var recomputed = 0
@MainActor func postViewerNotification(_ name: Notification.Name, _ object: Any?, _ info: [AnyHashable: Any]? = nil) {
    if name == .OsirixRecomputeROI { recomputed += 1 }
}
@@FILESCOPE@@
@MainActor enum ViewerIntersliceMeasure {
@@INTERSLICE@@
}
'''

DRIVER = r'''
import AppKit
import IsiXROI

@MainActor func run() {
    var failures = 0
    func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { print("FAIL: " + message()); failures += 1 } }

    // Image 0 is the one shown; image 3 has another spacing.
    let viewer = ViewerController([0.5, 0.5, 0.5, 0.25])
    let square = NSRect(x: 10, y: 10, width: 100, height: 100), ends = [MyPoint(0, 0), MyPoint(100, 0)]
    let everywhere = ROI(.tROI, "everywhere", spacing: 0.5, rect: square)
    everywhere.isAliased = true
    let physical = HorosVolumeLengthROI(.tMesure, "physical", spacing: 0.4, points: ends)
    physical.volumeIdentifier = "1"
    for i in 1...3 { viewer.add(ROI(.tROI, "square", spacing: viewer.pix(i).pixelSpacingX, rect: square), to: i) }
    for i in 1...2 { viewer.add(everywhere, to: i) }
    viewer.add(ROI(.tMesure, "length", spacing: 0.5, points: ends), to: 2)
    viewer.add(physical, to: 1)
    check(viewer.roi("square", on: 1)!.roiArea() == 25, "the area before the calibration is \(viewer.roi("square", on: 1)!.roiArea())")

    viewer.add(toUndoQueue: "roi")
    viewer.add(ROI(.tMesure, "ruler", spacing: 0.5, points: ends), to: 0)
    viewer.calibrate(by: 2)

    func calibrated(_ step: String) {
        for (image, area) in [(1, Float(100)), (2, 100), (3, 25)] {
            let roi = viewer.roi("square", on: image)!
            check(roi.roiArea() == area, "\(step): the area on image \(image) is \(roi.roiArea()), not \(area)")
            check(roi.measurementScaleCode == "Manual ruler" || roi.measurementScaleCode == ImageScaleSource.manual.rawValue,
                  "\(step): the scale on image \(image) is \(roi.measurementScaleCode)")
            check(roi._rect == square, "\(step): the square of image \(image) moved")
        }
        let length = viewer.roi("length", on: 2)!, shared = viewer.roi("everywhere", on: 1)!, between = viewer.roi("physical", on: 1)!
        check(length.mesureLength(nil) == 10, "\(step): the length is \(length.mesureLength(nil)), not 10")
        check((length._points as! [MyPoint]).map(\.point) == ends.map(\.point), "\(step): the ends of the length moved")
        check(shared === viewer.roi("everywhere", on: 2) && shared.roiArea() == 100, "\(step): the area of the ROI on every image is \(shared.roiArea()), not 100")
        check(between.pixelSpacingX == between.pixelSpacingY && between.pixelSpacingX == expectedPhysical, "\(step): the length between images has the spacing \(between.pixelSpacingX)")
    }
    // The calibration itself sets it on every ROI; the state has the one recorded.
    var expectedPhysical = 1.0
    calibrated("calibrated")

    // Whoever is told of a ROI measures it then.
    ViewerROIEdits.changed = { roi in
        if roi._type == .tROI { check(roi.roiArea() == (roi.pix === viewer.pix(3) ? 25 : 100), "announced with an area of \(roi.roiArea())") }
    }
    viewer.undo(nil)
    expectedPhysical = 0.4
    check(viewer.roi("ruler", on: 0) == nil, "the ruler is still there")
    calibrated("undone")
    expectedPhysical = 1
    viewer.redo(nil)
    check(viewer.roi("ruler", on: 0)?.mesureLength(nil) == 10, "the ruler done again has not the new scale")
    calibrated("done again")

    // A ROI propagated as aliases, which nothing marks, and one propagated as copies.
    ViewerROIEdits.changed = { _ in }
    let propagated = ViewerController([0.5, 0.25, 0.5]), linked = ROI(.tROI, "linked", spacing: 0.25, rect: square)
    propagated.horos_imageView?.curImage = 1
    for i in 0...2 {
        propagated.add(linked, to: i)
        propagated.add(ROI(.tROI, "copy", spacing: 0.5, rect: square), to: i)
    }
    propagated.add(toUndoQueue: "roi")
    propagated.add(ROI(.tMesure, "length", spacing: 0.25, points: ends), to: 1)
    for (step, act) in [("undone", { propagated.undo(nil) }), ("done again", { propagated.redo(nil) })] {
        act()
        let shared = (0...2).map { propagated.roi("linked", on: $0)! }, copies = (0...2).map { propagated.roi("copy", on: $0)! }
        check(propagated.roi("length", on: 1) != nil || step == "undone", "\(step): the length is not back")
        check(shared[0] !== linked && shared.allSatisfy { $0 === shared[0] }, "\(step): the linked ROI is no longer one")
        shared[2]._rect.size.width = 40
        check(shared[0]._rect.size.width == 40, "\(step): resizing the linked ROI on an image leaves the others")
        check(shared[0].pix === propagated.pix(1) && shared[0].pixelSpacingX == 0.25, "\(step): the linked ROI is not on the image shown")
        copies[0]._rect.size.width = 50
        check(copies[1]._rect.size.width == 100 && copies.indices.allSatisfy { copies[$0].pix === propagated.pix($0) }, "\(step): the copies are not apart")
        (copies[0]._rect.size.width, shared[0]._rect.size.width) = (100, 100) // As the step left them, for the Redo.
    }
    // The gestures of a view, on the first of two images.
    let clicked = ViewerController([1, 1]), list = clicked.lists[0] as! NSMutableArray
    func names() -> [String] { (list as! [ROI]).map { $0.name! } }
    func press(on drawn: ROI? = nil, leaving: ROI? = nil, _ edit: () -> Void = {}) {
        ViewerUndoQueue.gestureBegan(in: clicked, drawing: drawn)
        edit()
        ViewerUndoQueue.gestureEnded(in: clicked, drawing: leaving)
    }
    func steps() -> Int { clicked.horos_undoQueue!.count }
    for name in ["a", "b"] { clicked.add(ROI(.tMesure, name, spacing: 1), to: 0) }
    let toFront = { list.exchangeObject(at: 0, withObjectAt: 1) }
    for _ in 0..<25 { press(toFront) }
    check(steps() == 0 && names() == ["b", "a"], "25 clicks that select leave \(steps()) steps")
    press { list.removeObject(at: 0) }
    let contour = ROI(.tCPolygon, "contour 1", spacing: 1)
    press(leaving: contour) { clicked.add(contour, to: 0) }
    for point in 2...25 { press(on: contour, leaving: contour) { contour.name = "contour \(point)" } }
    press(on: contour)
    check(steps() == 2, "a deletion and a contour of 25 points are \(steps()) steps")
    clicked.undo(nil)
    check(names() == ["a"], "the undo of the contour leaves \(names())")
    clicked.undo(nil)
    check(names() == ["b", "a"], "the undo of the deletion leaves \(names())")
    press(toFront)
    clicked.redo(nil)
    clicked.redo(nil)
    check(names() == ["a", "contour 25"], "done again after a click that selects: \(names())")
    ViewerUndoQueue.gestureBegan(in: clicked, drawing: nil)
    list.removeAllObjects()
    clicked.undo(nil)
    check(names() == ["a", "contour 25"], "an undo with the button down leaves \(names())")
    ViewerUndoQueue.gestureEnded(in: clicked, drawing: nil)
    for i in 0..<30 { press { (list[0] as! ROI).name = "a\(i)" } }
    let oldest = clicked.horos_undoQueue![0] as AnyObject
    press(toFront)
    check(steps() == 20 && clicked.horos_undoQueue![0] as AnyObject === oldest, "a click pushed a step out of a full queue: \(steps())")

    // A length across slices, whose points follow the image drawn, and the label of a ROI.
    let across = ViewerController([1, 1]), length = HorosVolumeLengthROI(.tMesure, "across", spacing: 1, points: ends)
    let labelled = ROI(.tROI, "labelled", spacing: 1, rect: square)
    length.payload = ["a": [0, 0, 0], "b": [0, 0, 9]]
    across.add(length, to: 0)
    across.add(length, to: 1)
    across.add(labelled, to: 0)
    func gesture(_ edit: () -> Void) -> Int {
        ViewerUndoQueue.gestureBegan(in: across, drawing: nil)
        edit()
        ViewerUndoQueue.gestureEnded(in: across, drawing: nil)
        return across.horos_undoQueue!.count
    }
    check(gesture { length._points = [MyPoint(7, 7), MyPoint(8, 8)] } == 0, "a length across slices drawn on another image is a step")
    check(gesture { labelled.setTextBoxOffset(.zero) } == 0, "a click on a label is a step")
    check(gesture { labelled.setTextBoxOffset(NSPoint(x: 3, y: 0)) } == 1 && labelled.offsetTextBox_x == 23, "the move of a label is no step")
    check(gesture { length.payload = ["a": [0, 0, 0], "b": [0, 0, 6]] } == 2, "the move of an end across slices is no step")
    across.undo(nil)
    let undone = across.roi("across", on: 0) as! HorosVolumeLengthROI
    undone._points = [MyPoint(7, 7), MyPoint(8, 8)]
    across.redo(nil)
    check(((across.roi("across", on: 1) as! HorosVolumeLengthROI).payload!["b"] as! [Int])[2] == 6, "the image drawn after an undo took the Redo")

    // The spacing typed in the sheet: two images without one, then one with its own, then an ultrasound image.
    let typed = ViewerController([0, 0, 0.13888888888889, 0.5]), square2 = ROI(.tROI, "square", spacing: 0, rect: square)
    for i in 0...1 { typed.pix(i).measurementScaleSource = .pixels }
    typed.pix(3).measurementScaleSource = .ultrasound
    typed.pix(3).regions = 1
    let rulers = (0...2).map { ROI(.tMesure, "ruler", spacing: typed.pix($0).pixelSpacingX, points: ends) }
    for i in 0...2 { typed.add(rulers[i], to: i) }
    typed.add(square2, to: 1)
    let measure = "12.00 mm projection / 14.00 mm 3D (oblique)", notes = [measure, "my note"].map { ROI(.tText, $0, spacing: 0, rect: square) }
    notes[0].comments = "12.00 mm proj / 14.00 mm 3D (oblique)\nT1 → T2"
    let kept = ROI(.tText, measure, spacing: 0.13888888888889, rect: square)
    for (note, image) in [(notes[0], 0), (notes[1], 0), (kept, 2)] { typed.add(note, to: image) }
    typed.add(toUndoQueue: "roi")
    func type(_ spacing: Float, on images: ClosedRange<Int>) {
        // The sheet has one spacing for the whole series: a stack here is one of the series of these images.
        let sheet = SliceIntervalCorrection.Sheet(interval: 3, spacingX: spacing, spacingY: spacing, vectors: [1, 0, 0, 0, 1, 0], origin: [0, 0, 0], sliceCount: 4)!
        let spacing = ViewerTypedSpacing(viewer: typed)
        let all = (0...3).map { typed.pix($0) }
        spacing.announce(spacing.apply(sheet, to: [all.enumerated().map { images.contains($0.offset) ? $0.element : DCMPix(Double(sheet.spacingX), at: $0.offset) }]))
    }
    check(!rulers[1].hasPhysicalScale, "an image without a spacing measures in cm")
    type(0.13888889, on: 2...2)
    check(rulers[2].measurementScaleCode == "Detector" && typed.pix(2).pixelSpacingX == 0.13888888888889 && recomputed == 0,
          "the interval alone makes the scale \(rulers[2].measurementScaleCode)")
    type(0.2, on: 0...1)
    for i in 0...1 {
        check(rulers[i].hasPhysicalScale && abs(rulers[i].mesureLength(nil) - 2) < 1e-5, "100 pixels of 0.2 mm on image \(i) are \(rulers[i].mesureLength(nil))")
        check(rulers[i].measurementScaleCode == "Manual", "typed, the scale on image \(i) is \(rulers[i].measurementScaleCode)")
    }
    check(notes[0].name == "Scale changed: measure between slices again" && notes[0].comments == "T1 → T2",
          "the note between slices still says \(notes[0].name!), \(notes[0].comments!)")
    check(notes[1].name == "my note" && kept.name == measure, "a note of the user, or on an image that keeps its spacing, says \(notes[1].name!), \(kept.name!)")
    check(square2.hasPhysicalScale && abs(square2.roiArea() - 4) < 1e-5, "the square of 20 mm has \(square2.roiArea())")
    check(recomputed == 1 && HorosAlertPanel.messages == 0, "the measurements were announced \(recomputed) times")
    // The state recorded before the spacing was typed has the note with the former millimetres.
    for (step, act) in [("undone", { typed.undo(nil) }), ("done again", { typed.redo(nil) })] {
        act()
        let texts = (0...2).map { (typed.lists[$0] as! [ROI]).filter { $0.type == .tText }.map { $0.name! } }
        check(texts == [["Scale changed: measure between slices again", "my note"], [], [measure]], "\(step) after the spacing was typed, the notes say \(texts)")
    }
    // The interval, the origin or the orientation typed alone: slices 3 mm apart, a note on the second and one deleted since.
    for (what, interval, origin, vectors) in [("nothing", Float(3), Float(0), [Float(1), 0, 0, 0, 1, 0]), ("the interval", 5, 0, [1, 0, 0, 0, 1, 0]),
                                              ("the origin", 3, 40, [1, 0, 0, 0, 1, 0]), ("the orientation", 3, 0, [1, 0, 0, 0, 0, 1])] {
        let stack = ViewerController([0.5, 0.5, 0.5])
        for i in 0...1 {
            let note = ROI(.tText, measure, spacing: 0.5, rect: square)
            note.comments = "12.00 mm proj / 14.00 mm 3D (oblique)"
            stack.add(note, to: i)
        }
        stack.add(toUndoQueue: "roi")
        (stack.lists[0] as! NSMutableArray).removeAllObjects()
        let sheet = SliceIntervalCorrection.Sheet(interval: interval, spacingX: 0.5, spacingY: 0.5, vectors: vectors, origin: [0, 0, origin], sliceCount: 3)!
        check(ViewerTypedSpacing(viewer: stack).apply(sheet, to: [(0...2).map { stack.pix($0) }]) == .unchanged, "\(what) typed is a calibration")
        let expected = what == "nothing" ? measure : "Scale changed: measure between slices again"
        func names() -> [String] { (0...2).flatMap { (stack.lists[$0] as! [ROI]).map { $0.name! } } }
        check(names() == [expected], "with \(what) typed the note says \(names())")
        stack.undo(nil)
        check(names() == [expected, expected], "undone after \(what) typed, the notes say \(names())")
    }
    type(0.2, on: 3...3)
    check(typed.pix(3).measurementScaleSource == .ultrasound && HorosAlertPanel.messages == 1, "ultrasound regions are taken for calibrated")

    print(failures == 0 ? "ok" : "\(failures) failures")
    exit(failures == 0 ? 0 : 1)
}

MainActor.assumeIsolated { run() }
'''


def view_gestures():
    """What the view leaves out of the gestures."""
    mouse = 'DCMView+Mouse.swift'
    press = members(mouse, 'private func mouseDownWithImages(')
    began, ended = 'ViewerUndoQueue.gestureBegan(on: self)', 'ViewerUndoQueue.gestureEnded(on: self)'
    delete = members('DCMView+Keyboard.swift', 'private func deleteSelectedROIs() {')
    wired = {
        'a press records a step of its own': press.count(began) == 2 and 'inputAddToUndoQueue' not in press,
        'the release of the left button ends no gesture': 'defer { ' + ended in members(mouse, 'func mouseUp(with event: NSEvent) {'),
        'the release of the right button ends no gesture': ended in members(mouse, 'func rightMouseUp(with event: NSEvent) {'),
        'Delete is no gesture': began in delete and 'defer { ' + ended in delete and 'inputAddToUndoQueue' not in delete,
    }
    return [what for what, right in wired.items() if not right]


def main():
    for wrong in view_gestures():
        print('FAIL: ' + wrong)
        return 1
    roi = (members('ROI+Geometry.swift', 'public func mesureLength(_ pixels: UnsafeMutablePointer<Float>?, pointA',
                   'public func mesureLength(_ pixels: UnsafeMutablePointer<Float>!) -> Float', 'private var areaSpacing:',
                   '@objc public func roiArea() -> Float', 'private func roiArea(spacing:', '@objc public var editSignature: Int')
           + members('ROI+Interaction.swift', 'public func setTextBoxOffset(')
           + members('ROI+Label.swift', 'private var measurementScale:', 'var hasPhysicalScale: Bool', '@objc var measurementScaleCode: String',
                     'func spacing(measuring a: NSPoint'))
    doubles = (DOUBLES.replace('@@ROI@@', roi)
               .replace('@@INTERSLICE@@', members('ViewerController+ROIGeometry.swift', 'private static var namePattern', 'static func expire(_ roi: ROI) {')
                        + next(line for line in (SOURCES / 'ViewerController+ROIGeometry.swift').read_text(encoding='utf-8').splitlines()
                               if 'private static let summaryPattern' in line))
               .replace('@@FILESCOPE@@', members('ViewerController+ROIState.swift', '@MainActor struct ViewerROISlices {')))
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return SKIPPED

    with tempfile.TemporaryDirectory(prefix='horos-undo-calibration-') as directory:
        work = Path(directory)
        files = {'guards.swift': 'import Foundation\n' + objc_exception_guards.STAND_IN, 'doubles.swift': doubles,
                 'main.swift': DRIVER.replace('import IsiXROI', 'import IsiXImaging\nimport IsiXROI', 1),
                 **{name: (SOURCES / name).read_text(encoding='utf-8') for name in WHOLE}}
        for name, text in files.items():
            (work / name).write_text(text, encoding='utf-8')
        flags = [flag for module in ('IsiXImaging', 'IsiXROI', 'IsiXPreferences') for flag in module_flags(module, work / 'modules')]
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', '-module-name', 'UndoCalibration',
                                '-module-cache-path', str(work / 'cache'), *flags, *(str(work / name) for name in files),
                                '-o', str(work / 'check')], capture_output=True, text=True, timeout=300)
        if built.returncode:
            print('FAIL: the undo queue does not compile with its doubles\n' + built.stderr[-4000:])
            return 1
        run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout.strip() or run.stderr.strip()[-1500:]) + f'\nFAIL: exit {run.returncode}')
            return 1
    print('undo after a calibration, by a ruler or typed: every ROI has the scale of its image, shown or not, and its points where they were; '
          'a gesture is one step, and none when it changes no ROI')
    return 0


if __name__ == '__main__':
    sys.exit(main())
