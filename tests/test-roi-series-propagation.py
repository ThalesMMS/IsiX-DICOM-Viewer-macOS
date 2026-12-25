#!/usr/bin/env python3
"""A ROI drawn on one series is shown on the series propagated with it.

Checks the geometry that places it (which image, which points) by compiling
ROISeriesTransfer.swift with a driver, the copy itself by running
ROISeriesPropagation.swift over doubles of two sagittal series (its points and
the origin it keeps, by which a paste moves it; the place, the length and the
lock of the copy of a locked ROI; no copy in another frame of reference; which
ROI follows which after an undo or a redo in either viewer, after a paste, and
once the series are opened again, with the link in their ROIs or, for those of
earlier versions, without; the copies left where they are when the viewer that
drew the ROIs shows another series or closes, and not when a ROI is deleted; the
copies made in the series the other viewer goes on to, and only once in each),
and the wiring: the observer starts at launch, and the choice is in the Propagate Between Series submenu, in ROI >
Propagate and in the Propagate button's pull-down, all on the same default.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

from isix_modules import module_flags

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'


def fail(message):
    print('FAIL:', message)
    raise SystemExit(1)


driver = r'''
import Foundation

func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); exit(1) }
}

// The nearest plane within half a slice.
check(ROISeriesTransfer.targetImage(distances: [-6, -3, 0.2, 3, 6], current: 0, tolerance: 1.5) == 2,
      "the image whose plane holds the ROI")
check(ROISeriesTransfer.targetImage(distances: [-6, -3, -1.6, 3], current: 0, tolerance: 1.5) == nil,
      "no image when the ROI is beyond the other series")
// Three phases stacked in one series repeat every position: each viewer keeps
// the ROI in the phase it shows.
let stacked: [Double] = [-3, 0, 3, -3, 0, 3, -3, 0, 3]
check(ROISeriesTransfer.targetImage(distances: stacked, current: 0, tolerance: 1.5) == 1, "first phase")
check(ROISeriesTransfer.targetImage(distances: stacked, current: 4, tolerance: 1.5) == 4, "second phase")
check(ROISeriesTransfer.targetImage(distances: stacked, current: 8, tolerance: 1.5) == 7, "third phase")
// A nearer plane still wins over the phase.
check(ROISeriesTransfer.targetImage(distances: [0.9, 0.1, 0.9], current: 0, tolerance: 1.5) == 1, "nearer plane first")

// Points carried into the other series must lie on one plane parallel to it.
check(ROISeriesTransfer.isFlat(depths: [0.2, 0.25, 0.21], tolerance: 1.5), "parallel planes")
check(!ROISeriesTransfer.isFlat(depths: [-4, 0, 4], tolerance: 1.5), "oblique planes")
check(!ROISeriesTransfer.isFlat(depths: [], tolerance: 1.5), "no points")

// A rectangle or an oval is probed along both axes, at least 20 mm away: on a
// plane across its own, one of the three points is that far in depth.
let probe = ROISeriesTransfer.planeProbe(rect: NSRect(x: 100, y: 80, width: 4, height: -6), spacingX: 0.5, spacingY: 2)
check(probe == [NSPoint(x: 100, y: 80), NSPoint(x: 140, y: 80), NSPoint(x: 100, y: 90)], "a small ROI reaches 20 mm: \(probe)")
let wide = ROISeriesTransfer.planeProbe(rect: NSRect(x: 0, y: 0, width: -300, height: 50), spacingX: 0.5, spacingY: 0)
check(wide == [NSPoint(x: 0, y: 0), NSPoint(x: 300, y: 0), NSPoint(x: 0, y: 50)], "a large ROI reaches its own extent: \(wide)")
// Sagittal onto coronal: the depth there is the source's x, in millimetres.
check(!ROISeriesTransfer.isFlat(depths: probe.map { Double($0.x) * 0.5 }, tolerance: 1.5), "an orthogonal plane is refused")
check(ROISeriesTransfer.isFlat(depths: probe.map { _ in 0.3 }, tolerance: 1.5), "a parallel plane is taken")

// A series with half the pixel size and its origin 10 pixels further.
let map: (NSPoint) -> NSPoint = { NSPoint(x: $0.x * 2 + 10, y: $0.y * 2 + 10) }
let oval = ROISeriesTransfer.mapRect(NSRect(x: 20, y: 30, width: 5, height: 8), kind: .centreAndRadii, map: map)
check(oval == NSRect(x: 50, y: 70, width: 10, height: 16), "oval: centre and radii \(oval)")
let rectangle = ROISeriesTransfer.mapRect(NSRect(x: 20, y: 30, width: -5, height: 8), kind: .cornerAndExtent, map: map)
check(rectangle == NSRect(x: 50, y: 70, width: -10, height: 16), "rectangle: corner and signed extent \(rectangle)")
let text = ROISeriesTransfer.mapRect(NSRect(x: 20, y: 30, width: 40, height: 12), kind: .point, map: map)
check(text == NSRect(x: 50, y: 70, width: 40, height: 12), "text: the position moves, its box does not \(text)")
let polygon = NSRect(x: 1, y: 2, width: 3, height: 4)
check(ROISeriesTransfer.mapRect(polygon, kind: .pointsOnly, map: map) == polygon, "points-only ROI keeps its rect")
// What says where a ROI is, and when two are in one place.
check(ROISeriesTransfer.outline(points: [NSPoint(x: 1, y: 2)], rect: polygon, kind: .pointsOnly) == [NSPoint(x: 1, y: 2)]
      && ROISeriesTransfer.outline(points: [], rect: polygon, kind: .centreAndRadii) == [NSPoint(x: 1, y: 2), NSPoint(x: 4, y: 6)]
      && ROISeriesTransfer.outline(points: [], rect: polygon, kind: .point) == [NSPoint(x: 1, y: 2)], "the outline of each kind")
check(ROISeriesTransfer.isSamePlace([NSPoint(x: 1, y: 2)], [NSPoint(x: 1.00001, y: 2)]), "single precision moves a ROI")
check(!ROISeriesTransfer.isSamePlace([NSPoint(x: 1, y: 2)], [NSPoint(x: 1.5, y: 2)]) && !ROISeriesTransfer.isSamePlace([], [])
      && !ROISeriesTransfer.isSamePlace([NSPoint(x: 1, y: 2)], [NSPoint(x: 1, y: 2), NSPoint(x: 1, y: 2)]), "two places are taken for one")
// A plane turned a quarter turn sends each radius onto the other axis.
let turned = ROISeriesTransfer.mapRect(NSRect(x: 0, y: 0, width: 5, height: 8), kind: .centreAndRadii,
                                       map: { NSPoint(x: -$0.y, y: $0.x) })
check(turned == NSRect(x: 0, y: 0, width: 8, height: 5), "turned oval \(turned)")
print("PASS: target image, flatness and mapped rectangles")
'''

copy_driver = r'''
import AppKit
import IsiXROI

extension Notification.Name {
    static let OsirixROIChange = Notification.Name("roiChange")
    static let OsirixRemoveROI = Notification.Name("removeROI")
    static let OsirixAddROI = Notification.Name("addROI")
}
let OsirixROIChangeUserInfoChangeKey = "change", OsirixROIChangeUserInfoROIModeValue = "ROIMode"
struct RGBColor { var red: UInt16 = 0, green: UInt16 = 0, blue: UInt16 = 0 }
/// The undo of the application, as it tells of what it does (tests/test-roi-undo-calibration.py runs the real one).
@MainActor enum ViewerUndoQueue {
    static let restoredROIs = Notification.Name("restored")
    static weak var restoring: ViewerController?
    typealias State = (rois: [[ROI]], recorded: TimeInterval)
    static func state(of viewer: ViewerController) -> State {
        ((viewer.rois as! [[ROI]]).map { $0.map { $0.undoCopy() } }, ProcessInfo.processInfo.systemUptime)
    }
    static func restore(_ state: State, in viewer: ViewerController) {
        restoring = viewer
        defer { restoring = nil }
        for case let list as NSMutableArray in viewer.rois {
            for roi in list { NotificationCenter.default.post(name: .OsirixRemoveROI, object: roi) }
            list.removeAllObjects()
        }
        for (list, rois) in zip(viewer.rois, state.rois) {
            for roi in rois {
                (roi.isUnlistedCopy, roi.pix, roi.curView) = (false, viewer.pix[0] as? DCMPix, viewer.view)
                (list as! NSMutableArray).add(roi)
                NotificationCenter.default.post(name: .OsirixROIChange, object: roi)
            }
        }
        NotificationCenter.default.post(name: restoredROIs, object: viewer, userInfo: ["rois": state.rois.flatMap { $0 }, "recorded": state.recorded])
    }
}
enum ToolMode { case tOval, tROI, t2DPoint, tText, tMesure, tOPolygon, tCPolygon, tAngle, tArrow, tPencil, tAxis, tDynAngle, tPlain }
let ROI_sleep = 0
enum ViewerPreferences {
    static let propagateROIsBetweenSeries = (name: "ROIs", key: 0), copySettings = (name: "settings", key: 1), useFrameofReferenceUID = (name: "frames", key: 2)
}
/// Every choice is on but those named here.
enum Choices { static var off: Set<String> = [] }
struct PreferencesSource {
    static let process = PreferencesSource()
    struct Everything { subscript(_ key: (name: String, key: Int)) -> Bool { !Choices.off.contains(key.name) } }
    let preferences = Everything()
}
final class MyPoint: NSObject {
    let point: NSPoint
    init(point: NSPoint) { self.point = point }
}
final class ROI: NSObject, NSCopying {
    var type = ToolMode.tCPolygon, rect = NSRect.zero, pix: DCMPix?, curView: DCMView?
    var isAliased = false, name: String? = "R", rgbcolor = RGBColor(), thickness: Float = 1, opacity: Float = 1
    var pixelSpacingX = 0.0, pixelSpacingY = 0.0, imageOrigin = NSPoint.zero
    /// As the application's: a hidden ROI answers that it is locked, a locked one takes no points, and a copy has the points and the lock.
    var _locked = false, hidden = false, _points: NSMutableArray! = []
    var locked: Bool { get { hidden || _locked } set { _locked = newValue } }
    var points: NSMutableArray! { get { _points } set { if !_locked { _points = newValue } } }
    func recompute() {}
    /// Selecting a ROI tells of a change, and so does letting go of one that was in a list of its removal.
    var roImode = 0 {
        didSet { if roImode != oldValue { NotificationCenter.default.post(name: .OsirixROIChange, object: self, userInfo: [OsirixROIChangeUserInfoChangeKey: OsirixROIChangeUserInfoROIModeValue]) } }
    }
    var isUnlistedCopy = false, seriesTie: ROISeriesTie?
    deinit { if !isUnlistedCopy { autoreleasepool { NotificationCenter.default.post(name: .OsirixRemoveROI, object: self) } } }
    func undoCopy() -> ROI {
        let c = copy() as! ROI
        if seriesTie == nil { seriesTie = ROISeriesTie() }
        (c.name, c.isUnlistedCopy, c.seriesTie) = (name, true, seriesTie)
        return c
    }
    func copy(with zone: NSZone? = nil) -> Any {
        let c = ROI()
        (c.type, c.rect, c.imageOrigin, c._points, c._locked) = (type, rect, imageOrigin, NSMutableArray(array: _points), _locked)
        return c
    }
}
/// A sagittal image: y of the patient along the row, down the body along the column.
final class DCMPix: NSObject {
    let originX: Double, originY: Double, originZ: Double, pixelSpacingX: Double, pixelSpacingY: Double
    let sliceThickness = 1.0, sliceInterval = 1.0
    var originIsFirstPixelCentre = true
    var frameofReferenceUID: String?
    init(_ x: Double, _ y: Double, _ z: Double, spacing: Double) {
        originX = x; originY = y; originZ = z; pixelSpacingX = spacing; pixelSpacingY = spacing
    }
    static func originCorrected(accordingToOrientation pix: DCMPix!) -> NSPoint { NSPoint(x: pix.originY, y: -pix.originZ) }
    func convertDoubleX(_ x: Double, pixY y: Double, toDICOMCoords d: UnsafeMutablePointer<Double>, pixelCenter: Bool) {
        let back = pixelCenter ? 0.5 : 0
        d[0] = originX; d[1] = originY + (x - back) * pixelSpacingX; d[2] = originZ - (y - back) * pixelSpacingY
    }
    func convertDICOMCoordsDouble(_ d: UnsafeMutablePointer<Double>, toSliceCoords s: UnsafeMutablePointer<Double>, pixelCenter: Bool) {
        let half = pixelCenter ? 0.5 : 0
        s[0] = d[1] - originY + half * pixelSpacingX; s[1] = originZ - d[2] + half * pixelSpacingY; s[2] = d[0] - originX
    }
}
final class DCMView: NSObject {
    weak var viewer: ViewerController?
    let horos_lengthPendingMarker: ROI? = nil, curImage: Int16 = 0
    var needsDisplay = false
    func is2DViewer() -> Bool { true }
    func windowController() -> AnyObject? { viewer }
}
final class ViewerController: NSObject {
    static var displayed = NSMutableArray()
    static func getDisplayed2DViewers() -> NSMutableArray! { displayed }
    let view = DCMView(), pix: NSMutableArray, rois: NSMutableArray
    var series: String
    let horos_curMovieIndex: Int16 = 0, horos_maxMovieIndex: Int16 = 1
    init(_ series: String, _ pix: [DCMPix]) {
        self.series = series
        self.pix = NSMutableArray(array: pix)
        rois = NSMutableArray(array: pix.map { _ in NSMutableArray() })
        super.init()
        view.viewer = self
        Self.displayed.add(self)
    }
    var isClosing = false
    func windowWillClose() -> Bool { isClosing }
    weak var registered: ViewerController?
    func registeredViewer() -> ViewerController? { registered }
    func imageView() -> DCMView? { view }
    func fileList() -> NSMutableArray? { [["series": ["seriesInstanceUID": series, "study": ["studyInstanceUID": "1"]]] as NSDictionary] }
    func horos_pixList(at i: Int) -> NSMutableArray? { pix }
    func horos_roiList(at i: Int) -> NSMutableArray? { rois }
}

func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL: " + message); exit(1) } }

MainActor.assumeIsolated {
    ROISeriesPropagation.start()
    let first = DCMPix(-40, -120, 130, spacing: 0.5), second = DCMPix(-40, -100, 110, spacing: 1)
    let source = ViewerController("1", [first]), other = ViewerController("2", [second])
    let roi = ROI()
    roi.pix = first
    roi.curView = source.view
    roi.points = NSMutableArray(array: [(100.5, 100.5), (140.5, 100.5), (140.5, 120.5)].map { MyPoint(point: NSPoint(x: $0.0, y: $0.1)) })
    NotificationCenter.default.post(name: .OsirixROIChange, object: roi)
    guard let copy = (other.rois[0] as! NSMutableArray).firstObject as? ROI else { print("FAIL: no copy"); exit(1) }
    // y -70 mm and z 80 mm are 30 mm from the centre of the other image's first pixel both ways: the centre of pixel 30.
    check((copy.points as! [MyPoint]).map(\.point) == [NSPoint(x: 30.5, y: 30.5), NSPoint(x: 50.5, y: 30.5), NSPoint(x: 50.5, y: 40.5)],
          "the copy is at \((copy.points as! [MyPoint]).map(\.point))")
    check(copy.imageOrigin == NSPoint(x: -100, y: -110), "the copy keeps the origin \(copy.imageOrigin), and a paste would move it")

    // An outline around the pixels 60 to 63 of a PET of 4.07 mm, on a CT of 0.977 mm: the edges where the guided copy
    // puts them (tests/test-longitudinal-registration.py).
    ViewerController.displayed.removeAllObjects()
    let pet = DCMPix(-40, -260, 260, spacing: 4.07), ct = DCMPix(-40, -250, 250, spacing: 0.977)
    let coarse = ViewerController("3", [pet]), fine = ViewerController("4", [ct])
    let outline = ROI()
    outline.pix = pet
    outline.curView = coarse.view
    outline.points = NSMutableArray(array: [(60, 60), (64, 60), (64, 64), (60, 64)].map { MyPoint(point: NSPoint(x: $0.0, y: $0.1)) })
    NotificationCenter.default.post(name: .OsirixROIChange, object: outline)
    let carried = ((fine.rois[0] as! NSMutableArray).firstObject as? ROI)?.points as? [MyPoint] ?? []
    check(carried.count == 4 && abs(carried[0].point.x - 238.131) < 0.001 && abs(carried[0].point.y - 238.131) < 0.001
          && abs(carried[2].point.x - 254.794) < 0.001 && abs(carried[2].point.y - 254.794) < 0.001,
          "a PET outline is on the CT at \(carried.map(\.point))")

    // Locked before it was propagated, from pixels of 0.5 mm to pixels of 0.8 mm.
    ViewerController.displayed.removeAllObjects()
    let small = DCMPix(-40, -120, 130, spacing: 0.5), large = DCMPix(-40, -120, 130, spacing: 0.8)
    let left = ViewerController("5", [small]), right = ViewerController("6", [large])
    func patient(_ roi: ROI?, _ pix: DCMPix) -> [[Double]] {
        (roi?.points as? [MyPoint] ?? []).map { p in
            var d = [0.0, 0, 0]
            pix.convertDoubleX(p.point.x, pixY: p.point.y, toDICOMCoords: &d, pixelCenter: true)
            return d
        }
    }
    func near(_ a: [[Double]], _ b: [[Double]]) -> Bool { a.count == b.count && zip(a.joined(), b.joined()).allSatisfy { abs($0 - $1) < 1e-9 } }
    let length = ROI()
    (length.type, length.pix, length.curView) = (.tMesure, small, left.view)
    length.points = NSMutableArray(array: [MyPoint(point: NSPoint(x: 20, y: 40)), MyPoint(point: NSPoint(x: 60, y: 40))])
    length.locked = true
    NotificationCenter.default.post(name: .OsirixROIChange, object: length)
    let follower = (right.rois[0] as! NSMutableArray).firstObject as? ROI
    check(near(patient(follower, large), patient(length, small)), "a locked length is copied at \(patient(follower, large)), not \(patient(length, small))")
    let ends = (follower?.points as? [MyPoint] ?? []).map(\.point)
    check(ends.count == 2 && abs((ends[1].x - ends[0].x) * 0.8 - 20) < 1e-9, "a locked length of 20 mm is copied at \(ends)")
    check(follower?._locked == true, "the copy of a locked length is not locked")
    length.locked = false
    length.points = NSMutableArray(array: [MyPoint(point: NSPoint(x: 30, y: 50)), MyPoint(point: NSPoint(x: 60, y: 50))])
    NotificationCenter.default.post(name: .OsirixROIChange, object: length)
    check(near(patient(follower, large), patient(length, small)) && follower?._locked == false, "unlocked and moved, the length leaves its copy at \(patient(follower, large))")
    length.hidden = true
    NotificationCenter.default.post(name: .OsirixROIChange, object: length)
    check(follower?._locked == false, "hiding a ROI locks its copy")
    // The kinds kept as a rectangle go where they went, locked or not.
    for (type, size) in [(ToolMode.tOval, NSSize(width: 5, height: 5)), (.tROI, NSSize(width: 5, height: 5)), (.t2DPoint, NSSize(width: 8, height: 8)), (.tText, NSSize(width: 8, height: 8))] {
        for locked in [false, true] {
            (right.rois[0] as! NSMutableArray).removeAllObjects()
            let roi = ROI()
            (roi.type, roi.pix, roi.curView, roi.rect) = (type, small, left.view, NSRect(x: 16.5, y: 32.5, width: 8, height: 8))
            roi.locked = locked
            NotificationCenter.default.post(name: .OsirixROIChange, object: roi)
            let made = ((right.rois[0] as! NSMutableArray).firstObject as? ROI)?.rect ?? .zero
            check(abs(made.minX - 10.5) < 1e-9 && abs(made.minY - 20.5) < 1e-9 && abs(made.width - size.width) < 1e-9 && abs(made.height - size.height) < 1e-9,
                  "a \(type), locked \(locked), is copied at \(made)")
        }
    }

    // A place in the patient is the same place in one frame of reference only.
    func isCopied(from sourceFrame: String?, to frame: String?, registered: Bool = false) -> Bool {
        ViewerController.displayed.removeAllObjects()
        (small.frameofReferenceUID, large.frameofReferenceUID) = (sourceFrame, frame)
        let supine = ViewerController("7", [small]), prone = ViewerController("8", [large])
        if registered { prone.registered = supine }
        let roi = ROI()
        (roi.type, roi.pix, roi.curView, roi.rect) = (.tOval, small, supine.view, NSRect(x: 16.5, y: 32.5, width: 8, height: 8))
        NotificationCenter.default.post(name: .OsirixROIChange, object: roi)
        return (prone.rois[0] as! NSMutableArray).count == 1
    }
    check(!isCopied(from: "1.2", to: "1.3"), "a ROI is copied in a series of another frame of reference")
    check(isCopied(from: "1.2", to: "1.2"), "a ROI is not copied in a series of its frame of reference")
    check(isCopied(from: nil, to: "1.2") && isCopied(from: "1.2", to: "") && isCopied(from: nil, to: nil), "a ROI is not copied when a series has no frame of reference")
    check(isCopied(from: "1.2", to: "1.3", registered: true), "a ROI is not copied in a series registered with its own")
    Choices.off = ["frames"]
    check(isCopied(from: "1.2", to: "1.3"), "a ROI is not copied in another frame of reference with the frames left out of account")
    Choices.off = []
    // The condition gone, the next change takes the copy out.
    ViewerController.displayed.removeAllObjects()
    let supine = ViewerController("9", [small]), prone = ViewerController("10", [large]), moved = ROI()
    (small.frameofReferenceUID, large.frameofReferenceUID, prone.registered) = ("1.2", "1.3", supine)
    (moved.type, moved.pix, moved.curView, moved.rect) = (.tOval, small, supine.view, NSRect(x: 16.5, y: 32.5, width: 8, height: 8))
    NotificationCenter.default.post(name: .OsirixROIChange, object: moved)
    check((prone.rois[0] as! NSMutableArray).count == 1, "a ROI is not copied in the registered series")
    prone.registered = nil
    NotificationCenter.default.post(name: .OsirixROIChange, object: moved)
    check((prone.rois[0] as! NSMutableArray).count == 0, "the copy stays once the series are no longer registered")
    (small.frameofReferenceUID, large.frameofReferenceUID) = (nil, nil)
}
/// The ROIs of two series side by side, by what their windows, their files and their undo do to them.
@MainActor func links() {
    let small = DCMPix(-40, -120, 130, spacing: 0.5), large = DCMPix(-40, -120, 130, spacing: 0.8)
    var series = 100
    func pair() -> (ViewerController, ViewerController) {
        ViewerController.displayed.removeAllObjects()
        series += 2
        return (ViewerController("\(series)", [small]), ViewerController("\(series + 1)", [large]))
    }
    func list(_ viewer: ViewerController) -> NSMutableArray { viewer.rois[0] as! NSMutableArray }
    func rois(_ viewer: ViewerController) -> [ROI] { list(viewer) as! [ROI] }
    func roi(_ viewer: ViewerController, _ name: String) -> ROI? { rois(viewer).first { $0.name == name } }
    func names(_ viewer: ViewerController) -> [String] { rois(viewer).map { $0.name ?? "" }.sorted() }
    func changed(_ roi: ROI) { NotificationCenter.default.post(name: .OsirixROIChange, object: roi) }
    func ends(_ x: Double) -> NSMutableArray { [MyPoint(point: NSPoint(x: x, y: 40)), MyPoint(point: NSPoint(x: x + 40, y: 40))] }
    func draw(_ name: String, _ x: Double, in viewer: ViewerController) {
        let roi = ROI()
        (roi.type, roi.name, roi.pix, roi.curView) = (.tMesure, name, viewer.pix[0] as? DCMPix, viewer.view)
        roi.points = ends(x)
        list(viewer).add(roi)
        changed(roi)
    }
    func move(_ name: String, _ x: Double, in viewer: ViewerController) {
        roi(viewer, name)!.points = ends(x)
        changed(roi(viewer, name)!)
    }
    func click(_ name: String, in viewer: ViewerController) { for mode in [2, 0] { roi(viewer, name)!.roImode = mode } }
    func delete(_ name: String, in viewer: ViewerController) {
        NotificationCenter.default.post(name: .OsirixRemoveROI, object: roi(viewer, name)!)
        list(viewer).remove(roi(viewer, name)!)
    }
    /// Where the ROI starts along the rows of its series, in mm.
    func place(_ name: String, in viewer: ViewerController) -> Double {
        guard let roi = roi(viewer, name), let point = (roi.points as? [MyPoint])?.first?.point else { return .nan }
        return (Double(point.x) - 0.5) * (viewer.pix[0] as! DCMPix).pixelSpacingX
    }
    func together(_ name: String, _ a: ViewerController, _ b: ViewerController) -> Bool { abs(place(name, in: a) - place(name, in: b)) < 1e-9 }
    /// The viewer closed and its series opened again, the ROIs read from their archives; `linked` unless an earlier version wrote them.
    func reopen(_ viewer: ViewerController, linked: Bool = true) -> ViewerController {
        let saved = rois(viewer).map { roi in (roi.name, roi.points!, roi.seriesTie?.link?.archived(originalLink: nil)) }
        viewer.isClosing = true
        ViewerController.displayed.remove(viewer)
        let opened = ViewerController(viewer.series, [viewer.pix[0] as! DCMPix])
        for (name, points, link) in saved {
            let roi = ROI()
            (roi.type, roi.name, roi.pix, roi.curView, roi.points) = (.tMesure, name, viewer.pix[0] as? DCMPix, opened.view, NSMutableArray(array: points))
            roi.seriesTie = linked ? ROISeriesLink.read(link).map { ROISeriesTie($0.link) } : nil
            list(opened).add(roi)
        }
        return opened
    }

    // An undo and a redo where the copies are.
    do {
        let (a, b) = pair()
        draw("lesion", 20, in: a)
        let before = ViewerUndoQueue.state(of: b)
        draw("other", 60, in: b)
        check(names(a) == ["lesion", "other"] && names(b) == ["lesion", "other"], "drawn in both: \(names(a)) and \(names(b))")
        let after = ViewerUndoQueue.state(of: b)
        ViewerUndoQueue.restore(before, in: b)
        check(names(a) == ["lesion"] && names(b) == ["lesion"], "an undo in the viewer of the copies leaves \(names(a)) and \(names(b))")
        move("lesion", 30, in: a)
        check(together("lesion", a, b) && names(a) == ["lesion"] && names(b) == ["lesion"], "after an undo the copy no longer follows, at \(place("lesion", in: b))")
        ViewerUndoQueue.restore(after, in: b)
        check(names(a) == ["lesion", "other"] && names(b) == ["lesion", "other"], "a redo in the viewer of the copies leaves \(names(a)) and \(names(b))")
        move("lesion", 35, in: a)
        move("other", 65, in: b)
        check(together("lesion", a, b) && together("other", a, b) && rois(a).count == 2 && rois(b).count == 2, "after a redo the copies no longer follow")
        // Deleted after it, the ROI takes its copy.
        delete("lesion", in: a)
        check(names(b) == ["other"], "the ROI deleted after an undo leaves its copy: \(names(b))")
    }
    // A state of the other viewer older than the copy takes nothing from it.
    do {
        let (a, b) = pair(), before = ViewerUndoQueue.state(of: b)
        draw("lesion", 20, in: a)
        ViewerUndoQueue.restore(before, in: b)
        check(names(b) == ["lesion"] && names(a) == ["lesion"], "the undo of another ROI takes the copy: \(names(b))")
        move("lesion", 30, in: a)
        check(together("lesion", a, b) && rois(b).count == 1, "the copy made again does not follow")
        // Deleted there it comes back with an undo, goes with a redo, and is not made again.
        let kept = ViewerUndoQueue.state(of: b)
        delete("lesion", in: b)
        move("lesion", 35, in: a)
        check(rois(b).isEmpty, "a copy deleted comes back")
        let deleted = ViewerUndoQueue.state(of: b)
        ViewerUndoQueue.restore(kept, in: b)
        move("lesion", 40, in: a)
        check(together("lesion", a, b) && rois(b).count == 1, "a copy that came back with an undo does not follow")
        ViewerUndoQueue.restore(deleted, in: b)
        move("lesion", 45, in: a)
        check(rois(b).isEmpty && rois(a).count == 1, "a copy deleted again by a redo comes back")
    }
    // An undo and a redo where the ROIs were drawn.
    do {
        let (a, b) = pair()
        Choices.off = ["ROIs"]
        draw("earlier", 10, in: a)
        Choices.off = []
        for (name, x) in [("adjusted", 20.0), ("deleted", 30), ("moved", 40)] { draw(name, x, in: a) }
        delete("deleted", in: b)
        move("adjusted", 5, in: b)
        let adjusted = place("adjusted", in: b), first = place("moved", in: a), before = ViewerUndoQueue.state(of: a)
        move("moved", 50, in: a)
        draw("last", 60, in: a)
        let after = ViewerUndoQueue.state(of: a)
        ViewerUndoQueue.restore(before, in: a)
        check(names(a) == ["adjusted", "deleted", "earlier", "moved"] && names(b) == ["adjusted", "moved"], "an undo where the ROIs were drawn leaves the copies \(names(b))")
        check(place("adjusted", in: b) == adjusted, "an undo puts back a copy adjusted by hand")
        check(together("moved", a, b) && abs(place("moved", in: b) - first) < 1e-9, "the copy of the ROI undone is at \(place("moved", in: b))")
        ViewerUndoQueue.restore(after, in: a)
        check(names(b) == ["adjusted", "last", "moved"] && together("moved", a, b) && together("last", a, b), "a redo where the ROIs were drawn leaves the copies \(names(b))")
        check(place("adjusted", in: b) == adjusted, "a redo puts back a copy adjusted by hand")
        delete("moved", in: a)
        check(names(b) == ["adjusted", "last"], "deleted after an undo and a redo, the ROI leaves its copy")
        ViewerUndoQueue.restore(after, in: a)
        check(names(b) == ["adjusted", "last", "moved"], "the ROI back, its copy is not: \(names(b))")
        // The state without any ROI.
        ViewerUndoQueue.restore(([[]], 0), in: a)
        check(names(b).isEmpty, "with no ROI left, the copies stay: \(names(b))")
    }
    // Opened again, with the link in the archives and without.
    for linked in [true, false] {
        let what = linked ? "opened again" : "saved by an earlier version"
        var (a, b) = pair()
        draw("lesion", 20, in: a)
        (a, b) = (reopen(a, linked: linked), reopen(b, linked: linked))
        for viewer in [a, b] {
            click("lesion", in: viewer)
            check(rois(a).count == 1 && rois(b).count == 1, "\(what), a click makes \(rois(a).count) and \(rois(b).count) ROIs")
        }
        click("lesion", in: a)
        let before = ViewerUndoQueue.state(of: a), start = place("lesion", in: a)
        move("lesion", 30, in: a)
        check(together("lesion", a, b) && rois(b).count == 1, "\(what), the copy is \(rois(b).count) and at \(place("lesion", in: b))")
        ViewerUndoQueue.restore(before, in: a)
        check(together("lesion", a, b) && abs(place("lesion", in: b) - start) < 1e-9 && rois(b).count == 1, "\(what), an undo leaves the copy at \(place("lesion", in: b))")
        b = reopen(b, linked: linked)
        click("lesion", in: a)
        move("lesion", 35, in: a)
        check(together("lesion", a, b) && rois(a).count == 1 && rois(b).count == 1, "\(what), the viewer of the copy alone: \(rois(b).count) copies")
    }
    // The ROI moved at once, without a click, and one that only looks like another.
    do {
        var (a, b) = pair()
        draw("lesion", 20, in: a)
        (a, b) = (reopen(a), reopen(b))
        move("lesion", 30, in: a)
        check(together("lesion", a, b) && rois(b).count == 1, "opened again and moved, the ROI has \(rois(b).count) copies")
        draw("node", 60, in: a)
        roi(b, "node")!.name = "lesion 2"
        b = reopen(b, linked: false)
        click("node", in: a)
        check(roi(b, "lesion 2")!.seriesTie?.link == nil && rois(b).count == 2, "a ROI of another name is taken for the copy")
    }
    // A ROI pasted is another one: it leads its own copy.
    for source in [true, false] {
        let (a, b) = pair()
        draw("lesion", 20, in: a)
        let viewer = source ? a : b, copied = roi(viewer, "lesion")!, pasted = ROI()
        (pasted.type, pasted.name, pasted.pix, pasted.curView, pasted.points) = (.tMesure, "lesion", copied.pix, viewer.view, copied.points)
        pasted.seriesTie = ROISeriesTie(copied.seriesTie?.link)
        list(viewer).add(pasted)
        NotificationCenter.default.post(name: .OsirixAddROI, object: viewer.view, userInfo: ["ROI": pasted])
        pasted.name = "pasted"
        pasted.points = ends(60)
        changed(pasted)
        check(names(a) == ["lesion", "pasted"] && names(b) == ["lesion", "pasted"] && together("pasted", a, b) && together("lesion", a, b),
              "a ROI pasted among the \(source ? "drawn" : "copies"): \(names(a)) and \(names(b))")
        move("lesion", 25, in: a)
        check(together("lesion", a, b) && together("pasted", a, b) && rois(b).count == 2, "the ROI pasted moves with the one copied")
    }
    // Pasted in a series that shares no place with these, it stays there; one drawn, told of as added too, keeps leading.
    do {
        let (a, b) = pair()
        draw("lesion", 20, in: a)
        NotificationCenter.default.post(name: .OsirixAddROI, object: a.view, userInfo: ["ROI": roi(a, "lesion")!])
        move("lesion", 22, in: a)
        check(together("lesion", a, b) && rois(b).count == 1, "a ROI told of as added has \(rois(b).count) copies")
        let prior = DCMPix(-40, -120, 130, spacing: 0.5)
        (small.frameofReferenceUID, large.frameofReferenceUID, prior.frameofReferenceUID) = ("1.2", "1.2", "1.3")
        let c = ViewerController("prior", [prior]), pasted = ROI()
        (pasted.type, pasted.name, pasted.pix, pasted.curView, pasted.points) = (.tMesure, "lesion", prior, c.view, ends(60))
        pasted.seriesTie = ROISeriesTie(roi(b, "lesion")!.seriesTie?.link)
        list(c).add(pasted)
        NotificationCenter.default.post(name: .OsirixAddROI, object: c.view, userInfo: ["ROI": pasted])
        click("lesion", in: c)
        move("lesion", 30, in: a)
        check(rois(c).first === pasted && place("lesion", in: c) == 29.75, "a copy pasted in an unrelated series goes, or moves, with the ROI copied")
        (small.frameofReferenceUID, large.frameofReferenceUID) = (nil, nil)
    }
    // Registered series opened again without their registration: the copy stays as it is, on images of the same place or not.
    for far in [false, true] {
        ViewerController.displayed.removeAllObjects()
        let image = DCMPix(-40, -120, 130, spacing: 0.5), other = DCMPix(-40, -120, 130, spacing: 0.8), moved = DCMPix(far ? 400 : -40, -120, 130, spacing: 0.8)
        (image.frameofReferenceUID, other.frameofReferenceUID, moved.frameofReferenceUID) = ("1.2", "1.3", "1.3")
        var a = ViewerController("left", [image])
        let b = ViewerController("right", [other])
        b.registered = a
        draw("lesion", 20, in: a)
        let saved = roi(b, "lesion")!, copy = ROI()
        b.isClosing = true
        ViewerController.displayed.remove(b)
        a = reopen(a)
        let opened = ViewerController("right", [moved])
        (copy.type, copy.name, copy.pix, copy.curView, copy.points) = (.tMesure, "lesion", moved, opened.view, saved.points)
        copy.seriesTie = ROISeriesTie(saved.seriesTie?.link)
        list(opened).add(copy)
        click("lesion", in: opened)
        let start = place("lesion", in: opened)
        move("lesion", 30, in: a)
        check(rois(opened).first === copy && place("lesion", in: opened) == start, "the copy of a series not registered any more goes, or moves, once the ROI does")
    }
    // The viewer that drew the ROIs shows another series, or closes: the copies stay. A ROI deleted takes its own.
    do {
        /// As the load of a series: the removals are told while the viewer is as if closing, and what the notification
        /// center kept of the ROIs goes once it shows the other series.
        func show(_ series: String, in viewer: ViewerController, reading saved: [(String, NSMutableArray, ROISeriesLink?)] = []) {
            autoreleasepool {
                var kept: [ROI] = rois(viewer)
                viewer.isClosing = true
                ROISeriesPropagation.seriesLeaves(viewer)
                for roi in kept { NotificationCenter.default.post(name: .OsirixRemoveROI, object: roi) }
                list(viewer).removeAllObjects()
                viewer.series = series
                for (name, points, link) in saved {
                    let roi = ROI()
                    (roi.type, roi.name, roi.pix, roi.curView, roi.points) = (.tMesure, name, viewer.pix[0] as? DCMPix, viewer.view, points)
                    roi.seriesTie = link.map { ROISeriesTie($0) }
                    list(viewer).add(roi)
                }
                viewer.isClosing = false
                kept = []
            }
        }
        func saved(_ viewer: ViewerController) -> [(String, NSMutableArray, ROISeriesLink?)] {
            rois(viewer).map { ($0.name!, NSMutableArray(array: $0.points), $0.seriesTie?.link) }
        }
        var (a, b) = pair()
        for (name, x) in [("lesion", 20.0), ("node", 40), ("cyst", 60)] { draw(name, x, in: a) }
        let series = a.series, file = saved(a), all = ["cyst", "lesion", "node"]
        delete("cyst", in: b)
        draw("cyst 2", 60, in: a)
        delete("cyst 2", in: a)
        check(names(b) == ["lesion", "node"], "a ROI deleted leaves its copy: \(names(b))")
        weak var gone = roi(a, "lesion")
        show("another", in: a)
        check(gone == nil && names(b) == ["lesion", "node"], "another series where the ROIs were drawn leaves the copies \(names(b))")
        let before = ViewerUndoQueue.state(of: a)
        draw("elsewhere", 10, in: a)
        ViewerUndoQueue.restore(before, in: a)
        check(names(b) == ["lesion", "node"], "an undo in the other series leaves the copies \(names(b))")
        b = reopen(b)
        check(names(b) == ["lesion", "node"], "opened again, the series of the copies has \(names(b))")
        // Back in its series, the ROI leads its copy, and deleted takes it.
        show(series, in: a, reading: file)
        check(names(a) == all && names(b) == ["lesion", "node"], "back in its series, the ROIs are \(names(a)) and the copies \(names(b))")
        move("lesion", 30, in: a)
        check(together("lesion", a, b) && rois(b).count == 2, "back in its series, the ROI leaves its copy at \(place("lesion", in: b))")
        let shown = ViewerUndoQueue.state(of: a)
        click("node", in: a)
        delete("node", in: a)
        check(names(b) == ["lesion"], "deleted once back in its series, the ROI leaves its copy: \(names(b))")
        ViewerUndoQueue.restore(shown, in: a)
        check(names(b) == ["lesion", "node"], "the ROI back in its series and undeleted, its copy is not: \(names(b))")
        delete("lesion", in: a)
        check(names(b) == ["node"], "deleted, the ROI leaves its copy: \(names(b))")
        a = reopen(a)
        check(names(b) == ["node"], "closed, the viewer of the ROIs takes the copies: \(names(b))")
        // Deleted from the list of ROIs as soon as it is back, without a click on it.
        (a, b) = pair()
        draw("lesion", 20, in: a)
        let home = a.series, read = saved(a)
        show("another", in: a)
        show(home, in: a, reading: read)
        check(names(b) == ["lesion"], "another series and back leaves the copies \(names(b))")
        delete("lesion", in: a)
        check(names(b).isEmpty, "deleted at once, the ROI back in its series leaves its copy")

        // The viewer of the copies shows another series: the ROIs get copies there once they change, one deleted by the
        // user stays deleted in the series it was deleted in, and back in the first series its copies follow again.
        (a, b) = pair()
        for (name, x) in [("lesion", 20.0), ("node", 40)] { draw(name, x, in: a) }
        delete("node", in: b)
        move("node", 42, in: a)
        check(names(b) == ["lesion"], "a copy deleted comes back: \(names(b))")
        let firstSeries = b.series, firstFile = saved(b)
        show("next", in: b)
        check(names(a) == ["lesion", "node"], "another series where the copies were leaves the ROIs \(names(a))")
        click("lesion", in: a)
        check(rois(b).isEmpty, "a click makes a copy in the series shown since")
        move("lesion", 30, in: a)
        move("node", 45, in: a)
        check(names(b) == ["lesion", "node"] && together("lesion", a, b) && together("node", a, b),
              "the ROIs moved have the copies \(names(b)) in the series shown since")
        // An undo there has the copies of that series only.
        let nextState = ViewerUndoQueue.state(of: b)
        ViewerUndoQueue.restore(nextState, in: b)
        delete("lesion", in: b)
        move("lesion", 32, in: a)
        check(names(b) == ["node"], "a copy deleted in the series shown since comes back: \(names(b))")
        let nextFile = saved(b)
        show(firstSeries, in: b, reading: firstFile)
        for (name, x) in [("lesion", 34.0), ("node", 47)] { move(name, x, in: a) }
        check(names(b) == ["lesion"] && together("lesion", a, b), "back in the first series, the copies are \(names(b)), at \(place("lesion", in: b))")
        show("next", in: b, reading: nextFile)
        for (name, x) in [("lesion", 36.0), ("node", 49)] { move(name, x, in: a) }
        check(names(b) == ["node"] && together("node", a, b), "in the second series again, the copies are \(names(b))")
        check(names(a) == ["lesion", "node"], "the ROIs drawn are \(names(a))")
        // Back in its series, a copy deleted without a click on it or a change of its ROI, as with every ROI of the series,
        // stays deleted; an undo brings it back, and it follows again.
        (a, b) = pair()
        draw("lesion", 20, in: a)
        let copySeries = b.series, copyFile = saved(b)
        show("next", in: b)
        show(copySeries, in: b, reading: copyFile)
        let undeleted = ViewerUndoQueue.state(of: b)
        delete("lesion", in: b)
        move("lesion", 30, in: a)
        check(rois(b).isEmpty, "a copy deleted as soon as it is back with its series comes back")
        ViewerUndoQueue.restore(undeleted, in: b)
        move("lesion", 35, in: a)
        check(rois(b).count == 1 && together("lesion", a, b), "the copy back with its series and undeleted does not follow")
        // Another plane of the same series, whose ROIs are other ones: the copy that left with the first plane is not deleted.
        (a, b) = pair()
        draw("lesion", 20, in: a)
        show(b.series, in: b)
        move("lesion", 30, in: a)
        check(names(b) == ["lesion"] && together("lesion", a, b), "in another plane of the series, the ROI moved has the copies \(names(b))")
    }
    // The lock, which changes without a notice, is seen as the ROI is selected.
    do {
        let (a, b) = pair()
        draw("lesion", 20, in: a)
        roi(b, "lesion")!.points = ends(5)
        let adjusted = place("lesion", in: b)
        roi(a, "lesion")!.locked = true
        click("lesion", in: a)
        check(roi(b, "lesion")!._locked && place("lesion", in: b) == adjusted, "the copy of a ROI locked since is not locked, or moved")
    }
}
MainActor.assumeIsolated { links() }
print("PASS: a copy on a sagittal series has the points and the origin of its image, locked or not, and follows its ROI through undo, paste and reopening")
'''

with tempfile.TemporaryDirectory(prefix='horos-roi-series-') as tmp:
    work = Path(tmp)
    (work / 'main.swift').write_text(driver)
    build = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', str(sources / 'ROISeriesTransfer.swift'),
                            str(work / 'main.swift'), '-o', str(work / 'check')])
    if build.returncode:
        fail('ROISeriesTransfer.swift does not build with the driver')
    if subprocess.run([str(work / 'check')]).returncode:
        raise SystemExit(1)
    (work / 'copy').mkdir()
    (work / 'copy/main.swift').write_text(copy_driver)
    (work / 'copy/Propagation.swift').write_text(
        (sources / 'ROISeriesPropagation.swift').read_text(encoding='utf-8').replace('import IsiXPreferences\n', ''))
    build = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', *module_flags('IsiXROI', work / 'modules'),
                            str(sources / 'ROISeriesTransfer.swift'), str(sources / 'ViewerReferenceLines.swift'),
                            str(work / 'copy/Propagation.swift'), str(work / 'copy/main.swift'), '-o', str(work / 'copies')])
    if build.returncode:
        fail('ROISeriesPropagation.swift does not build with its doubles')
    if subprocess.run([str(work / 'copies')], timeout=60).returncode:
        raise SystemExit(1)

glue = (sources / 'ROISeriesPropagation.swift').read_text(encoding='utf-8')
for needle, why in (
    ('name: .OsirixROIChange', 'follows the ROI changes'),
    ('name: .OsirixRemoveROI', 'follows the ROI deletions'),
    ('static let defaultsKey = ViewerPreferences.propagateROIsBetweenSeries.name', 'reads its default'),
    ('preferences[ViewerPreferences.copySettings]', 'only while settings are propagated between series'),
    ('Self.seriesUID(other) != Self.seriesUID(viewer)', 'leaves a viewer of the same series alone'),
    ('registeredViewer()', 'accepts registered series'),
    ('preferences[ViewerPreferences.useFrameofReferenceUID]', 'follows the choice of telling the frames of reference apart'),
    ('ROISeriesTransfer.targetImage(', 'places the ROI with the shared rule'),
    ('ROISeriesTransfer.isFlat(', 'refuses planes that are not parallel'),
    ('guard let link = link(of: roi, in: viewer) else { return }', 'does not propagate a copy back'),
    ('viewer !== ViewerUndoQueue.restoring', 'waits for an undo to put every ROI back'),
    ('!viewer.windowWillClose()', 'keeps the copies when the viewer that drew the ROI closes'),
    ('ROISeriesTransfer.planeProbe(', 'probes the plane of a ROI kept as a rectangle'),
    ('roi !== view.horos_lengthPendingMarker', 'leaves the hint of a two-click Length in its own view'),
):
    if needle not in glue:
        fail(f'the propagation no longer {why}: {needle!r} is missing')

undo = (sources / 'ViewerUndoQueue.swift').read_text(encoding='utf-8')
if '\n        postViewerNotification(restoredROIs, viewer, ["rois": restored, "recorded": state.recorded])\n' not in undo:
    fail('an undo does not tell of the ROIs it put back, or not when it leaves none, or not since when its state is')

load = (sources / 'ViewerSeriesLoad.swift').read_text(encoding='utf-8')
release = load[load.index('    func finalize(viewerStays: Bool) {'):]
if not 0 < release.find('\n        ROISeriesPropagation.seriesLeaves(viewer)\n') < release.index('postViewerNotification(.OsirixRemoveROI, roi)'):
    fail('the ROIs of a series that leaves its viewer are announced as removed before the propagation knows it leaves')

# The launch is ApplicationLifecycle's didFinishLaunching().
app = (sources / 'ApplicationLifecycle.swift').read_text(encoding='utf-8')
start = app.index('    func didFinishLaunching() {')
if 'ROISeriesPropagation.start()' not in app[start:start + 4000]:
    fail('the ROI propagation is not started at launch')

menu = (root / 'Horos/Resources/en.lproj/MainMenu.xib').read_text(encoding='utf-8')
for item in ('Prp-ro-Itm', 'Rpr-sy-Itm'):
    at = menu.index(f'id="{item}"')
    block = menu[at:menu.index('</menuItem>', at)]
    if 'keyPath="values.PropagateROIsBetweenSeries"' not in block:
        fail(f'{item} is not bound to PropagateROIsBetweenSeries')
    if 'name="enabled" keyPath="values.COPYSETTINGS"' not in block:
        fail(f'{item} is not dimmed while settings are not propagated')
pb = menu[menu.index('id="Ppb-sm-Mnu"'):]
pb = pb[:pb.index('</menu>')]
if pb.index('id="Prp-rt-Itm"') > pb.index('id="Prp-ro-Itm"'):
    fail('ROIs comes after Rotation in Propagate Between Series')

toolbar = (sources / 'ViewerToolbarItemViews.swift').read_text(encoding='utf-8')
if 'key: ViewerPreferences.propagateROIsBetweenSeries, negated: false, needsPropagation: true' not in toolbar:
    fail("the Propagate button's pull-down has no ROIs choice")

pbx = (root / 'Horos.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
for name in ('ROISeriesTransfer.swift', 'ROISeriesPropagation.swift'):
    if f'{name} in Sources' not in pbx:
        fail(f'{name} is not compiled into the app')
print('PASS: ROIs follow the propagated series from the menu bar, ROI menu and toolbar')
