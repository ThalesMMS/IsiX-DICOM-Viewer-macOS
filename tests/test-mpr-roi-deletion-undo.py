#!/usr/bin/env python3
"""Undo brings back what was deleted in a plane of the 3D MPR or of the curved MPR, and leaves the planes where they are.

The undo queue of these windows had the cameras alone. A measurement deleted
with the Delete key or with Delete All ROIs left no entry, so the next Cmd-Z
undid the last move of the planes, and the plane the measurement was on left
the screen. The point of the series a plane marks went from the 2D viewer too,
with no undo there either.

ReconstructionROIDeletion.swift, ReconstructionPlaneROIs.swift and
MPRSourcePoint.swift are compiled as they are, with the undo queue and Delete
All of both controllers, the marks of the points of both plane views, Delete
and Cut of DCMView and the gesture they are in, over stand-ins of the views,
the images and the 2D viewer of a series of two phases, which shows the first
while the window shows the second:

* a length deleted, or cut, comes back to its plane at the same place with one
  Cmd-Z, the planes unmoved, and goes again with the redo. One being edited,
  whose points Delete takes first, comes back whole;
* the point of a mark comes back to the viewer too, on its slice and phase, on
  its image when the slices were turned meanwhile, and goes again;
* Delete All is one step, with the ROIs of the planes not on screen and the
  points; on the picture of the curved view too, when it was made again since,
  where a redo takes one ROI of two with the same name, and a picture that
  comes during a click is no deletion;
* a turn of a plane and then a deletion are undone in the opposite order;
* Delete with nothing selected leaves no step and keeps the redo, and a ROI of
  the planes of another phase is not put on those shown;
* what observes the ROIs is told once of each that goes, and of each that comes back.

    python3 tests/test-mpr-roi-deletion-undo.py
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import objc_exception_guards  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'


def read(name):
    return (SOURCES / name).read_text(encoding='utf-8')


def member(text, signature):
    """The declaration of `signature`, from it through its closing brace, for a class that overrides nothing."""
    at = text.index(signature)
    depth = 0
    for index in range(text.index('{', at), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            found = text[at:index + 1]
            return '    ' + re.sub(r'^((@IBAction|@objc(\(\w+:*\))?|public|private|override|dynamic) )+', '', found) + '\n'
    raise AssertionError('not closed: ' + signature)


STANDINS = r'''
import AppKit
import simd

enum ToolMode {
    case tText, tROI, tOval, tMesure, tArrow, tAngle, tDynAngle, tAxis, tTAGT, tCPolygon, tOPolygon, tPencil, tPlain, tLayerROI, t2DPoint
}
struct RGBColor: Equatable { var red: UInt16 = 0, green: UInt16 = 65535, blue: UInt16 = 0 }
let ROI_sleep = 0, ROI_drawing = 1, ROI_selected = 2, ROI_selectedModify = 3

extension Notification.Name {
    static let OsirixROIChange = Notification.Name("ROIChange"), OsirixROISelected = Notification.Name("selected"), OsirixAddROI = Notification.Name("addROI")
    static let OsirixRemoveROI = Notification.Name("removeROI"), OsirixROIRemovedFromArray = Notification.Name("removedFromArray")
}
func inputPost(_ name: Notification.Name, object: Any?, userInfo: NSDictionary? = nil) { NotificationCenter.default.post(name: name, object: object) }
func inputLogException(_ exception: NSException?, _ function: String) {}
func logROIEditingException(_ exception: NSException, _ function: String) {}

final class MyPoint: NSObject {
    var point: NSPoint
    init(_ x: Double, _ y: Double) { point = NSPoint(x: x, y: y) }
}

/// A length, or a point.
@MainActor class ROI: NSObject {
    var type: ToolMode, rect = NSRect.zero, points: NSMutableArray! = NSMutableArray(), isSpline = false
    var name: String! = "Unnamed", rgbcolor = RGBColor(), persistentID: UUID?, seriesTie: NSObject?, isUnlistedCopy = false
    var hidden = false, locked = false, parent: ROI!, groupID: TimeInterval = 0, roImode = 0
    var pixelSpacingX, pixelSpacingY: Double, imageOrigin: NSPoint, pix: DCMPix!
    let isAliased = false
    weak var curView: DCMView?
    init!(type: ToolMode, _ x: Float, _ y: Float, _ origin: NSPoint) {
        (self.type, pixelSpacingX, pixelSpacingY, imageOrigin) = (type, Double(x), Double(y), origin)
    }
    func setColor(_ color: RGBColor, globally: Bool) { rgbcolor = color }
    func valid() -> Bool { type == .t2DPoint || points.count == 2 }
    /// Takes the point pressed, as the ROI does: a length has none left to keep.
    func deleteSelectedPoint() -> Bool { points.removeLastObject(); return false }
    func recompute() {}
    func editByHand(_ work: ((ROI) -> Void)? = nil) { work?(self) }
    func moveImageOrigin(by offset: NSPoint) { imageOrigin.x += offset.x; imageOrigin.y += offset.y }
    func followPath(from previous: DCMPix?, to next: DCMPix?) { followed = (previous, next); pix = next }
    var followed: (DCMPix?, DCMPix?)?
    func setOriginAndSpacing(_ x: Float, _ y: Float, _ origin: NSPoint, _ notify: Bool, _ check: Bool) {
        for case let point as MyPoint in points {
            point.point = NSPoint(x: (point.point.x * pixelSpacingX + imageOrigin.x - origin.x) / Double(x), y: (point.point.y * pixelSpacingY + imageOrigin.y - origin.y) / Double(y))
        }
        pixelSpacingX = Double(x); pixelSpacingY = Double(y); imageOrigin = origin
    }
}
final class HorosVolumeLengthROI: ROI {}
@MainActor enum ReconstructionROIUndo {
    static func copy(of roi: ROI) -> ROI? {
        let copy = ROI(type: roi.type, Float(roi.pixelSpacingX), Float(roi.pixelSpacingY), roi.imageOrigin)!
        for case let point as MyPoint in roi.points { copy.points.add(MyPoint(point.point.x, point.point.y)) }
        (copy.name, copy.pix, copy.isUnlistedCopy) = (roi.name, roi.pix, true)
        return copy
    }
    static func of(_ view: DCMView) -> Row? { nil }
    final class Row { @MainActor func gestureBegan(on view: DCMView) {}; @MainActor func gestureEnded(on view: DCMView) {} }
}

/// An image of 0.5 mm pixels.
final class DCMPix: NSObject {
    var origin: SIMD3<Double>, cosines: [Double], sliceInterval = 2.0, sliceThickness = 2.0, pwidth = 400, pheight = 400
    let pixelSpacingX = 0.5, pixelSpacingY = 0.5
    var originX: Double { origin.x }
    var originY: Double { origin.y }
    var originZ: Double { origin.z }
    init(_ origin: SIMD3<Double>, _ cosines: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]) { self.origin = origin; self.cosines = cosines }
    private func axis(_ i: Int) -> SIMD3<Double> { SIMD3(cosines[i], cosines[i + 1], cosines[i + 2]) }
    func orientation(_ o: UnsafeMutablePointer<Float>!) { for i in 0..<9 { o[i] = Float(cosines[i]) } }
    func convertX(_ x: Float, pixY y: Float, toDICOMCoords d: UnsafeMutablePointer<Float>!, pixelCenter: Bool) {
        let half = pixelCenter ? 0.5 : 0, p = origin + (Double(x) - half) * 0.5 * axis(0) + (Double(y) - half) * 0.5 * axis(3)
        for i in 0..<3 { d[i] = Float(p[i]) }
    }
    func convertDICOMCoords(_ d: UnsafeMutablePointer<Float>!, toSliceCoords s: UnsafeMutablePointer<Float>!, pixelCenter: Bool) {
        let half = pixelCenter ? 0.25 : 0, v = SIMD3(Double(d[0]), Double(d[1]), Double(d[2])) - origin
        s[0] = Float(simd_dot(v, axis(0)) + half); s[1] = Float(simd_dot(v, axis(3)) + half); s[2] = Float(simd_dot(v, axis(6)))
    }
    static func originCorrected(accordingToOrientation pix: DCMPix!) -> NSPoint {
        NSPoint(x: simd_dot(pix.origin, pix.axis(0)), y: simd_dot(pix.origin, pix.axis(3)))
    }
}

@MainActor class DCMView: NSObject {
    var curRoiList: NSMutableArray! = NSMutableArray(), curImage = 0, curDCM: DCMPix!
    var horos_curRoiList: NSMutableArray? { curRoiList }
    var horos_dcmRoiList: NSMutableArray? { nil }
    var horos_curROI: ROI?, horos_drawingROI = false, needsDisplay = false
    weak var window: Window?
    static let horos_static_drawLock: NSRecursiveLock? = NSRecursiveLock()
    func windowController() -> Any! { window }
    func roiSet(_ roi: ROI!) { roi.curView = self }
    @objc(roiChange:) dynamic func roiChange(_ note: Notification!) {}
    func stopROIEditingForce(_ force: Bool) {}
    /// As the view does for images of no series: each time a new list.
    func setIndex(_ index: Int) { curRoiList = NSMutableArray() }
    func is2DViewer() -> Bool { false }
    func copy(_ sender: Any!) {}
    func selectSuccessorOfDeletedROIs() {}
    static func pbase_Plane(_ point: UnsafeMutablePointer<Float>!, _ origin: UnsafeMutablePointer<Float>!, _ normal: UnsafeMutablePointer<Float>!,
                            _ base: UnsafeMutablePointer<Float>!) -> Float {
        abs((0..<3).reduce(0) { $0 + (point[$1] - origin[$1]) * normal[$1] })
    }
@@VIEW@@
}

struct ROIUndoQueuePolicy { var isEnabled = true, recordsROIs = true }
enum PreferencesSource { @MainActor static let process = Preferences() }
final class Preferences { var preferences: Store { Store() } }
@MainActor enum ViewerUndoQueue {
    static func policy(in preferences: Store) -> ROIUndoQueuePolicy { ROIUndoQueuePolicy() }
    static func gestureBegan(in viewer: ViewerController, drawing roi: ROI?) {}
    static func gestureEnded(in viewer: ViewerController, drawing roi: ROI?) {}
@@GESTURE@@
}
struct Asked { let window: Window?; @MainActor func inputAddToUndoQueue(_ what: String) { window?.add(toUndoQueue: what) } }
func inputMessages(_ controller: Any?) -> Asked? { Asked(window: controller as? Window) }

@MainActor final class ViewerController: NSObject {
    let view = DCMView(), images: [NSMutableArray], rois: [NSMutableArray]
    var horos_imageView: DCMView? { view }
    let horos_curMovieIndex: Int16 = 0
    var horos_maxMovieIndex: Int32 { Int32(images.count) }
    override init() {
        images = (0..<2).map { _ in NSMutableArray(array: (0..<20).map { DCMPix(SIMD3(-100, -100, Double($0) * 2)) }) }
        rois = (0..<2).map { _ in NSMutableArray(array: (0..<20).map { _ in NSMutableArray() }) }
    }
    func imageView() -> DCMView? { view }
    func horos_pixList(at movie: Int) -> NSMutableArray? { images[movie] }
    func horos_roiList(at movie: Int) -> NSMutableArray? { rois[movie] }
    func pixList(_ movie: Int) -> NSMutableArray! { images[movie] }
    func roiList(_ movie: Int) -> NSMutableArray! { rois[movie] }
}
func viewerArrayAdd(_ object: Any?, to array: NSMutableArray) { array.add(object!) }
enum ROIPropagationPlan { static func movieIndex(_ index: Int, movieCount: Int) -> Int { min(max(index, 0), movieCount - 1) } }
@MainActor enum ViewerROIEdits {
@@EDITS@@
}

final class Point3D: NSObject {
    let x: Float, y: Float, z: Float
    init(_ x: Float, _ y: Float, _ z: Float) { (self.x, self.y, self.z) = (x, y, z) }
    static func point(withX x: Float, y: Float, z: Float) -> Point3D { Point3D(x, y, z) }
}
final class Camera: NSObject {
    var position: Point3D! = Point3D(0, 0, 0), focalPoint: Point3D! = Point3D(0, 0, 1), movieIndexIn4D = 0
    override func copy() -> Any { let camera = Camera(); (camera.position, camera.focalPoint) = (position, focalPoint); return camera }
}
struct Key<Value: Sendable>: Sendable { let value: Value }
enum ReconstructionPreferences { static let undoQueueSize = Key(value: 20) }
struct Store { subscript<Value>(key: Key<Value>) -> Value { key.value } }
/// tests/test-mpr-undo-press.py has the slab, and tests/test-mpr-window-level-cameras.py the windows.
enum ReconstructionSlab {
    static func inCameraUnits(_ thickness: Float, _ preferences: Store) -> Double { Double(thickness) }
    static func keepMiddle(of camera: Camera?, from thickness: Double, to newThickness: Double) {}
}
enum ReconstructionWindowLevel { static func giveToCameras(of planes: [Any?], inVolumeRendering: Bool) {} }
func addObject(_ array: NSMutableArray?, _ object: Any?) { if let object { array?.add(object) } }
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) { RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(body) } }

/// A plane, whose camera has its angle in the place of its position.
@MainActor class PlaneView: DCMView {
    let planeROIs = ReconstructionPlaneROIs(), series = DCMPix(.zero)
    var camera: Camera? = Camera(), angleMPR: Float = 0, pix: DCMPix! = DCMPix(SIMD3(-100, -100, 16)), dontCheckRoiChange = false
    var _pix: DCMPix? { pix }
    func observe() {
        for (name, selector) in [(Notification.Name.OsirixRemoveROI, "removeROI:"), (.OsirixROIChange, "roiChange:")] {
            NotificationCenter.default.addObserver(self, selector: NSSelectorFromString(selector), name: name, object: nil)
        }
    }
    /// The plane at `z` mm, turned in itself by `degrees`: what the views do with a new plane.
    func show(z: Double, degrees: Double, in window: Window) {
        let a = degrees * .pi / 180, cosines = [cos(a), sin(a), 0, -sin(a), cos(a), 0, 0, 0, 1]
        let origin = SIMD3(-100 * cos(a) + 100 * sin(a), -100 * sin(a) - 100 * cos(a), z), volume = ReconstructionPlaneROIs.Volume(of: window.originalPix, time: Int(window.curMovieIndex))
        func plane(_ pix: DCMPix) -> PlaneInPatient? { ReconstructionPlaneROIs.plane(cosines: pix.cosines.map(Float.init), pix: pix) }
        let previous = plane(pix), next = plane(DCMPix(origin, cosines))
        planeROIs.keep(from: self, movedFrom: previous, to: next, volume: volume)
        (pix.origin, pix.cosines) = (origin, cosines)
        planeROIs.follow(in: self, pix: pix, from: previous, to: next)
        planeROIs.restore(to: self, pix: pix, cosines: cosines.map(Float.init), volume: volume)
        detect2DPointInThisSlice()
    }
    @objc(detect2DPointInThisSlice) dynamic func detect2DPointInThisSlice() {}
}
@MainActor final class CPRView: NSObject {
    let shown = DCMView()
    func reformationView() -> DCMView! { shown }
}
/// tests/test-cpr-section-rois-return.py has the sections.
final class CPRTransverseView: DCMView {}

@MainActor class Window: NSObject {
    let source = ViewerController(), originalPix: DCMPix! = DCMPix(.zero), preferenceStore = Store(), roiDeletions = ReconstructionROIDeletions()
    var viewer2D: ViewerController? { source }
    var _curMovieIndex: Int32 = 1, _clippingRangeThickness: Float = 2, _clippingRangeMode: Int32 = 1
    var curMovieIndex: Int32 { _curMovieIndex }
    var undoQueue: NSMutableArray? = NSMutableArray(), redoQueue: NSMutableArray? = NSMutableArray()
    var selected: NSObject?
    var planes: [PlaneView] { [] }
    func viewer() -> ViewerController! { source }
    func planePressEnded() {}
    func updateViewsAccordingToFrame(_ sender: Any?) {
        for plane in planes { plane.show(z: Double(plane.camera!.position.z), degrees: Double(plane.angleMPR), in: self) }
    }
    func opened() {
        for plane in planes { plane.window = self; plane.observe(); plane.camera!.position = Point3D(0, 0, 16); plane.camera!.focalPoint = Point3D(0, 0, 17) }
        selected = planes[0]
        updateViewsAccordingToFrame(nil)
    }
    func move(to z: Float, degrees: Float) {
        add(toUndoQueue: "mprCamera")
        for plane in planes { plane.camera!.position = Point3D(0, 0, z); plane.camera!.focalPoint = Point3D(0, 0, z + 1); plane.angleMPR = degrees }
        updateViewsAccordingToFrame(nil)
    }
    func add(toUndoQueue string: String!) {}
    func undo(_ sender: Any!) {}
    func redo(_ sender: Any!) {}
    func roiDeleteAll(_ sender: Any!) {}
}
final class MPRController: Window {
    var pressInPlane = false
    var mprView1: MPRDCMView? = MPRDCMView(), mprView2: MPRDCMView? = MPRDCMView(), mprView3: MPRDCMView? = MPRDCMView()
    override var planes: [PlaneView] { [mprView1, mprView2, mprView3].compactMap { $0 } }
    func selectedView() -> MPRDCMView! { selected as? MPRDCMView }
@@MPRController@@
}
final class CPRController: Window {
    var pressInPlane: (Any?, AnyObject?)?, _curvedPath: NSObject?, curvedPath: CPRCurvedPath?
    let pathLibrary = Library()
    var mprView1: CPRMPRDCMView? = CPRMPRDCMView(), mprView2: CPRMPRDCMView? = CPRMPRDCMView(), mprView3: CPRMPRDCMView? = CPRMPRDCMView()
    override var planes: [PlaneView] { [mprView1, mprView2, mprView3].compactMap { $0 } }
    func selectedViewOnlyMPRView(_ only: Bool) -> Any! { selected }
    func showChangedCurvedPath() {}
@@CPRController@@
}
final class CPRCurvedPath: NSObject {}
struct CurvedPathSet {}
final class Library { let paths = CurvedPathSet(); func bringBack(_ paths: CurvedPathSet) {} }

final class MPRDCMView: PlaneView {
    var windowControllerIvar: MPRController? { window as? MPRController }
@@MPRDCMView@@
}
final class CPRMPRDCMView: PlaneView {
    var windowControllerIvar: CPRController? { window as? CPRController }
@@CPRMPRDCMView@@
}

/// What is told of the ROIs that are no mark.
@MainActor final class Told: NSObject {
    static let all = Told()
    var gone: [ObjectIdentifier] = [], come: [ObjectIdentifier] = []
    func observe() {
        NotificationCenter.default.addObserver(forName: .OsirixRemoveROI, object: nil, queue: nil) { note in
            MainActor.assumeIsolated { if let roi = note.object as? ROI, roi.parent == nil, roi.name != "mark" { Told.all.gone.append(ObjectIdentifier(roi)) } }
        }
        NotificationCenter.default.addObserver(forName: .OsirixAddROI, object: nil, queue: nil) { note in
            MainActor.assumeIsolated { if let roi = note.userInfo?["ROI"] as? ROI { Told.all.come.append(ObjectIdentifier(roi)) } }
        }
    }
    func times(_ roi: ROI) -> [Int] { [gone.filter { $0 == ObjectIdentifier(roi) }.count, come.filter { $0 == ObjectIdentifier(roi) }.count] }
}

@main @MainActor struct Probe {
    static func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL: " + message) } }
    static func length(_ name: String, on view: DCMView, _ pix: DCMPix) -> ROI {
        let roi = ROI(type: .tMesure, 0.5, 0.5, DCMPix.originCorrected(accordingToOrientation: pix))!
        roi.points.add(MyPoint(150, 220)); roi.points.add(MyPoint(180, 260))
        (roi.name, roi.pix) = (name, pix)
        view.roiSet(roi)
        view.curRoiList.add(roi)
        return roi
    }
    static func ends(_ roi: ROI) -> [NSPoint] { roi.points.map { ($0 as! MyPoint).point } }
    static func near(_ a: [NSPoint], _ b: [NSPoint]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 0.01 } }
    static func lengths(_ view: DCMView) -> [ROI] { view.curRoiList.compactMap { $0 as? ROI }.filter { $0.type != .t2DPoint } }
    static func marks(_ window: Window) -> [Int] { window.planes.map { $0.curRoiList.filter { ($0 as? ROI)?.type == .t2DPoint }.count } }
    static func places(_ window: Window) -> [Float] { window.planes.flatMap { [Float($0.pix.origin.z), $0.angleMPR] } }
    /// The slice of `roi` in each phase of the series.
    static func slices(_ roi: ROI, _ viewer: ViewerController) -> [[Int]] {
        viewer.rois.map { phase in (0..<20).filter { (phase[$0] as! NSMutableArray).indexOfObjectIdentical(to: roi) != NSNotFound } }
    }
    static func delete(_ rois: [ROI], in view: DCMView, mode: Int = ROI_selected, cutting: Bool = false) {
        for case let roi as ROI in view.curRoiList { roi.roImode = rois.contains { $0 === roi } ? mode : ROI_sleep }
        if cutting { view.cut(nil) } else { view.deleteSelectedROIs() }
    }

    static func oneROI(_ window: Window, _ name: String) {
        let view = window.planes[0], roi = length("Length 1", on: view, view.pix), other = length("Length 2", on: view, view.pix), drawn = ends(roi)
        window.move(to: 16, degrees: 0)
        let place = places(window)
        delete([], in: view)
        check(window.undoQueue!.count == 1, "\(name): Delete with nothing selected leaves \(window.undoQueue!.count - 1) steps")
        for cutting in [false, true] {
            delete([roi], in: view, cutting: cutting)
            check(lengths(view) == [other] && window.undoQueue!.count == 2, "\(name): the deletion of a length leaves \(window.undoQueue!.count - 1) steps")
            window.undo(nil)
            check(lengths(view).contains(roi) && lengths(view).count == 2 && near(ends(roi), drawn) && places(window) == place,
                  "\(name): a length deleted does not come back in its place, with the planes unmoved")
            check(roi.curView === view && !roi.isUnlistedCopy && roi.roImode == ROI_sleep, "\(name): a length that came back is not one of the plane")
            window.redo(nil)
            check(lengths(view) == [other], "\(name): the redo does not delete the length again")
            delete([], in: view)
            window.undo(nil)
            check(lengths(view).contains(roi), "\(name): the second Cmd-Z does not bring the length back")
        }
        check(Told.all.times(roi) == [4, 4], "\(name): a length deleted 4 times and back 4 times was told of \(Told.all.times(roi)) times")
        // A length just drawn: its last point goes first.
        delete([roi], in: view, mode: ROI_selectedModify)
        window.undo(nil)
        check(lengths(view).count == 2 && lengths(view).contains { $0.name == "Length 1" && near(ends($0), drawn) }, "\(name): a length being edited does not come back whole")
        // Its plane away meanwhile, and back.
        let back = lengths(view).first { $0.name == "Length 1" }!
        delete([back], in: view)
        let entry = window.undoQueue!.lastObject!
        window.undoQueue!.removeLastObject()
        window.move(to: 30, degrees: 0)
        window.undoQueue!.add(entry)
        window.undo(nil)
        check(lengths(view).isEmpty, "\(name): a length comes back on another plane than its own")
        window.move(to: 16, degrees: 0)
        check(lengths(view).contains(back) && near(ends(back), drawn), "\(name): a length back with its plane away does not wait for it")
    }

    static func turnThenDeletion(_ window: Window, _ name: String) {
        let view = window.planes[0]
        window.move(to: 16, degrees: 30)
        let roi = length("Length 1", on: view, view.pix), turned = places(window)
        delete([roi], in: view)
        window.undo(nil)
        check(lengths(view) == [roi] && places(window) == turned, "\(name): the first Cmd-Z after a turn and a deletion does not undo the deletion alone")
        window.undo(nil)
        check(places(window) != turned && view.angleMPR == 0, "\(name): the second Cmd-Z does not undo the turn")
        window.redo(nil); window.redo(nil)
        check(places(window) == turned && lengths(view).isEmpty, "\(name): two redos do not turn the plane and delete the length")
    }

    static func points(_ window: Window, _ name: String) {
        let viewer = window.source
        MPRSourcePoint.add(at: [3, 4, 15.9], to: viewer, phase: 1)
        let point = viewer.rois[1].flatMap { ($0 as! NSMutableArray).compactMap { $0 as? ROI } }[0]
        point.name = "Nodule"
        check(marks(window) == [1, 1, 1] && slices(point, viewer) == [[], [8]], "\(name): the planes mark the point \(marks(window)) times")
        func mark() -> ROI { window.planes[1].curRoiList.compactMap { $0 as? ROI }.first { $0.type == .t2DPoint }! }
        delete([mark()], in: window.planes[1])
        check(slices(point, viewer) == [[], []] && marks(window) == [0, 0, 0] && window.undoQueue!.count == 1, "\(name): a point deleted in a plane leaves \(window.undoQueue!.count) steps")
        window.undo(nil)
        check(slices(point, viewer) == [[], [8]] && marks(window) == [1, 1, 1] && point.curView === viewer.view,
              "\(name): a point does not come back to the viewer and the planes: slices \(slices(point, viewer)), marks \(marks(window))")
        window.redo(nil)
        check(slices(point, viewer) == [[], []] && marks(window) == [0, 0, 0], "\(name): the redo leaves the point, or its marks \(marks(window))")
        // The slices turned in the viewer.
        for lists in [viewer.images[1], viewer.rois[1]] { lists.setArray(lists.reversed()) }
        window.undo(nil)
        check(slices(point, viewer) == [[], [11]], "\(name): the point is not back on its image, which moved: \(slices(point, viewer))")
        // Undone in the viewer first, which puts back a copy with the tie of the point.
        delete([mark()], in: window.planes[1])
        let copy = ROI(type: .t2DPoint, 0.5, 0.5, point.imageOrigin)!
        point.seriesTie = NSObject()
        (copy.rect, copy.seriesTie) = (point.rect, point.seriesTie)
        (viewer.rois[1][11] as! NSMutableArray).add(copy)
        window.undo(nil)
        check(slices(point, viewer) == [[], []] && slices(copy, viewer) == [[], [11]], "\(name): a point the viewer has again is there twice")
    }

    static func everything(_ window: Window, _ name: String) {
        let view = window.planes[0], viewer = window.source
        let away = length("Length 1", on: view, view.pix)
        window.move(to: 30, degrees: 0)
        MPRSourcePoint.add(at: [3, 4, 30], to: viewer, phase: 1)
        let point = viewer.rois[1].flatMap { ($0 as! NSMutableArray).compactMap { $0 as? ROI } }[0]
        let here = length("Length 2", on: view, view.pix), locked = length("Length 3", on: view, view.pix)
        locked.locked = true
        window.roiDeleteAll(nil)
        check(lengths(view) == [locked] && slices(point, viewer) == [[], []] && marks(window) == [0, 0, 0] && window.undoQueue!.count == 2,
              "\(name): Delete All leaves \(window.undoQueue!.count - 1) steps, \(lengths(view).count) lengths and the marks \(marks(window))")
        check(Told.all.times(here) == [1, 0] && Told.all.times(away) == [1, 0], "\(name): Delete All told of its ROIs \(Told.all.times(here)) and \(Told.all.times(away))")
        window.undo(nil)
        check(Set(lengths(view)) == [locked, here] && slices(point, viewer) == [[], [15]] && marks(window) == [1, 1, 1], "\(name): one Cmd-Z does not bring back all that Delete All took")
        window.undo(nil)
        check(lengths(view) == [away], "\(name): the length of another plane does not come back with it")
        window.redo(nil); window.redo(nil)
        check(lengths(view) == [locked] && slices(point, viewer) == [[], []], "\(name): the redo does not delete them all again")
        window.move(to: 16, degrees: 0)
        check(lengths(view).isEmpty, "\(name): after the redo a length of another plane comes back")
        // Another phase: its planes have none of these.
        let last = length("Length 4", on: view, view.pix)
        delete([last], in: view)
        window._curMovieIndex = 0
        window.updateViewsAccordingToFrame(nil)
        window.undo(nil)
        check(lengths(view).isEmpty && view.pix.origin.z == 30, "\(name): in another phase the undo of a deletion puts the length there, or undoes nothing")
    }

    /// The curved view, which makes its picture and its ROIs anew.
    static func curvedView() {
        let window = CPRController(), curved = CPRView(), first = DCMPix(.zero), second = DCMPix(.zero)
        window.opened()
        curved.shown.window = window
        curved.shown.curDCM = first
        window.selected = curved
        let roi = length("Length 1", on: curved.shown, first)
        window.roiDeleteAll(nil)
        check(lengths(curved.shown).isEmpty && window.undoQueue!.count == 1, "curved view: Delete All leaves \(window.undoQueue!.count) steps")
        curved.shown.curDCM = second
        window.undo(nil)
        check(lengths(curved.shown) == [roi] && roi.followed?.0 === first && roi.followed?.1 === second && roi.curView === curved.shown,
              "curved view: a length does not come back on the picture made since")
        curved.shown.curRoiList.setArray([ReconstructionROIUndo.copy(of: roi)!])
        window.redo(nil)
        check(lengths(curved.shown).isEmpty, "curved view: the redo does not delete the copy the view made of the length")
        // Two of the same name: one deletion is of one, put back or made anew.
        for madeAnew in [false, true] {
            let one = length("Unnamed", on: curved.shown, second), two = length("Unnamed", on: curved.shown, second)
            delete([one], in: curved.shown)
            window.undo(nil)
            if madeAnew { curved.shown.curRoiList.setArray(lengths(curved.shown).map { ReconstructionROIUndo.copy(of: $0)! }) }
            window.redo(nil)
            check(lengths(curved.shown).count == 1 && (madeAnew || lengths(curved.shown) == [two]),
                  "curved view: the redo of the deletion of one of two lengths of one name leaves \(lengths(curved.shown).count)")
            curved.shown.curRoiList.removeAllObjects()
        }
        // A picture that comes between the press and the release of a click.
        let clicked = length("Length 2", on: curved.shown, second), steps = window.undoQueue!.count
        ViewerUndoQueue.gestureBegan(on: curved.shown)
        curved.shown.curDCM = DCMPix(.zero)
        curved.shown.curRoiList.setArray([ReconstructionROIUndo.copy(of: clicked)!])
        ViewerUndoQueue.gestureEnded(on: curved.shown)
        check(window.undoQueue!.count == steps, "curved view: a picture made during a click leaves a deletion to undo")
    }

    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        Told.all.observe()
        for steps in [oneROI, turnThenDeletion, points, everything] {
            for (name, window) in [("3D MPR", MPRController() as Window), ("curved MPR", CPRController())] {
                (Told.all.gone, Told.all.come) = ([], [])
                window.opened()
                steps(window, name)
            }
        }
        curvedView()
        print("done")
    }
}
'''

ACTIONS = ['private dynamic func roiDeleteAll(_ sender: Any!)', 'public override dynamic func undo(_ sender: Any!)',
           'public override dynamic func redo(_ sender: Any!)', 'public override dynamic func add(toUndoQueue string: String!)']
OWN = ['func showSeriesPoints()', 'func pushUndoEntry(_ entry: Any?)', 'public dynamic func prepareObject(forUndo string: String!) -> Any!',
       'private dynamic func executeUndo(_ u: NSMutableArray!)']
texts = STANDINS
for name in ('MPRController', 'CPRController'):
    source = read(name + '.swift')
    own = OWN + (['private func apply(lastEntryOf queue: NSMutableArray?, keepingWhatItReplacesIn other: NSMutableArray?)'] if name == 'CPRController' else [])
    members = ''.join('    override ' + member(source, signature).lstrip() for signature in ACTIONS) + ''.join(member(source, signature) for signature in own)
    texts = texts.replace(f'@@{name}@@', members)
for name in ('MPRDCMView', 'CPRMPRDCMView'):
    source = read(name + '.swift')
    texts = texts.replace(f'@@{name}@@', '    override ' + member(source, 'public dynamic func detect2DPointInThisSlice()').lstrip()
                          + '    @objc(removeROI:) dynamic ' + member(source, 'public dynamic func removeROI(_ note: Notification!)').lstrip()
                          + '    override ' + member(source, 'public override dynamic func roiChange(_ note: Notification!)').lstrip())
editing, mouse, edits = read('DCMView+ROIEditing.swift'), read('DCMView+Mouse.swift'), read('ViewerController+ROI.swift')
texts = texts.replace('@@VIEW@@', member(read('DCMView+Keyboard.swift'), 'private func deleteSelectedROIs()') + ''.join(
    member(editing, signature) for signature in ('public dynamic func cut(_ sender: Any!)', 'public dynamic func removeROI(fromSliceOrVolume', 'public dynamic func deleteROIGroupID(')))
texts = texts.replace('@@GESTURE@@', member(mouse, 'static func gestureBegan(on view: DCMView)') + member(mouse, 'static func gestureEnded(on view: DCMView)'))
texts = texts.replace('@@EDITS@@', member(edits, 'static func post(_ name: NSNotification.Name') + member(edits, 'static func remove(from viewer: ViewerController, movie: Int? = nil,'))
texts += '@MainActor ' + member(read('ViewerController+ROIState.swift'), 'struct ViewerROISlices').lstrip()

with tempfile.TemporaryDirectory(prefix='isix-mpr-deletion-') as folder:
    folder = Path(folder)
    (folder / 'Probe.swift').write_text(texts + objc_exception_guards.STAND_IN, encoding='utf-8')
    for name in ('ReconstructionROIDeletion', 'ReconstructionPlaneROIs', 'MPRSourcePoint', 'ROIEventEmitter'):
        (folder / f'{name}.swift').write_text(re.sub(r'(?m)^import IsiX\w+\n', '', read(name + '.swift')), encoding='utf-8')
    rules = [ROOT / 'Modules/IsiXImaging/Sources/ViewerReconstruction' / f'{name}.swift' for name in ('PlaneMeasurementShelf', 'MPRPlaneRules')]
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-parse-as-library', '-o', folder / 'probe', *sorted(folder.glob('*.swift')), *rules],
                           capture_output=True, text=True)
    if built.returncode:
        print('\n'.join(line for line in built.stderr.splitlines() if 'error:' in line)[:6000])
        print('FAIL: the deletions do not compile with the stand-ins')
        sys.exit(1)
    ran = subprocess.run([folder / 'probe'], capture_output=True, text=True, timeout=60)

failures = [line for line in ran.stdout.splitlines() if line.startswith('FAIL')]
if 'done' not in ran.stdout:
    failures.append(f'FAIL: the probe ended with {ran.returncode}: {(ran.stdout + ran.stderr).strip()[-600:]}')
if failures:
    print('\n'.join(failures))
    sys.exit(1)
print('PASS: a measurement, a point of the series or all of them deleted in a plane of the 3D MPR or of the curved MPR come back with one undo, '
      'the point to the 2D viewer too, the planes stay, and a redo deletes them again')
