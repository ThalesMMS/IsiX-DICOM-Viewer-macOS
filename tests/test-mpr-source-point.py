#!/usr/bin/env python3
"""A point marked in a plane of the 3D MPR or of the curved MPR.

The point becomes a point ROI of the 2D viewer the window was opened from
(MPRSourcePoint, in the app), and each plane reads the points of the series
back. These things of that path are checked:

* the point goes to the time point the window shows, the one the planes read
  back, not to the one the viewer shows: in a series in 4D the two differ;
* a point deleted in a plane is removed from that same time point: removed
  from the one the viewer shows, it stayed. The window of that plane does it,
  not another MPR window, which hears of it too, and its three planes then
  make their points again: they had, while the series still had this one;
* Delete All in a plane removes its points from the time point of the window
  too, in both windows: it looked in the one the viewer shows, and the planes
  made their marks again;
* a click on a point leaves the point of the series as it is, and dragging it
  moves that same ROI along the plane, at its depth in the slab: it was removed
  at every press and made again from its mark, at the middle of the slab and
  without its name, colour and comments. MPRSourcePoint.swift is compiled for
  it, over stand-ins of the viewer, its images and its ROIs;
* the mark a plane draws of a point has the name and the colour of the point,
  so that several are told apart, and takes the new ones when the point is
  renamed or recoloured in the 2D viewer, on an image it shows or not. The
  colour of the next ROI drawn stays what it was;
* a point removed in the 2D viewer leaves the three planes with it, whichever
  image it was on, one the viewer has shown or not, and the marks of the other
  points stay; one put in its place, as an undo puts a copy, has its mark. The
  viewer tells of a removal while the series still has the point, and the
  planes, which looked for the points at once, made its mark again;
* Delete and Cut of the mark of a locked point leave the point and its marks,
  whether the lock came before the mark or after it, and take both once the
  point is unlocked, or were it never locked: the mark had no lock of its own,
  and its deletion took the locked point with it. The planes' own code for
  their marks, in both windows, the view's for Delete and Cut, and the lock of
  ROI.swift run for it;
* the new ROI is announced as added, then as changed, through ROIEventEmitter,
  so that a plugin is given the ROI before it is told of its change, and
  neither view posts a notification of its own for it;
* the plane converts a position in its picture from the corner it has for an
  origin (MPRPlaneRules.originIsFirstPixelCentre, whose arithmetic the tests
  of IsiXImaging check), on the way to the patient and on the way back, while
  the image of the series, read from a file, keeps the centre. The position
  of the mouse a plane gives the window, and the mark each plane draws of
  it, go by the same rule: no conversion of a plane's own picture takes its
  origin for the centre of a first pixel.

    python3 tests/test-mpr-source-point.py [<git revision>]

A revision reads the lock of a ROI from it instead of the tree: the negative control.
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import objc_exception_guards  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []


def code(name):
    """A source without its comments, so that what they recall is not taken for code."""
    text = (root / 'Horos/Sources' / name).read_text(encoding='utf-8')
    return '\n'.join(line.split('//')[0] for line in text.split('\n'))


def block(text, signature):
    at = text.find(signature)
    if at < 0:
        return ''
    opening = text.index('{', at)
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[opening:index + 1]
    return ''


def member(text, signature):
    """The declaration of `signature` in a source, from its line through its closing brace."""
    body = block(text, signature)
    assert body, 'not found: ' + signature
    start = text.rindex('\n', 0, text.index(signature)) + 1
    return text[start:text.index(body, start) + len(body)] + '\n'


point = block(code('MPRSourcePoint.swift'), 'static func add(at patient: UnsafePointer<Float>, to viewer: ViewerController, phase: Int)')
if not point:
    failures.append('MPRSourcePoint.swift: no add(at:to:phase:)')
else:
    if 'movieIndex(phase,' not in point or point.count('at: movie') + point.count('movie: movie') < 2:
        failures.append('the point does not take the images and the ROI lists of the time point it is given')
    for current in ('horos_curMovieIndex', 'curMovieIndex', '.pixList()', '.roiList()'):
        if current in point:
            failures.append('the point reads the time point the viewer shows (%s)' % current)
    added, changed = point.find('ROIEventEmitter.added(roi,'), point.find('ROIEventEmitter.changed(roi)')
    listed = point.find('viewerArrayAdd(roi,')
    if not 0 < listed < added < changed:
        failures.append('the point is not put in its list, then announced as added, then as changed')
    placed = block(code('MPRSourcePoint.swift'), 'static func place(_ patient: SIMD3<Float>, in images: [DCMPix])')
    if 'pixelCenter: true' not in placed or 'originIsFirstPixelCentre' in placed:
        failures.append('the image of the series, read from a file, is not converted from the centre of its first pixel')

removal = block(code('MPRSourcePoint.swift'), 'static func remove(_ roi: ROI, from viewer: ViewerController, phase: Int)')
if 'movieIndex(phase,' not in removal or 'ViewerROIEdits.remove(from: viewer, movie: movie)' not in removal:
    failures.append('MPRSourcePoint.swift: a point is not removed from the time point it is given')
edits = code('ViewerController+ROI.swift')
if 'ViewerROISlices(viewer, movie: movie ?? Int(viewer.horos_curMovieIndex))' not in block(edits, 'static func remove(from viewer: ViewerController, movie: Int? = nil,'):
    failures.append('ViewerController+ROI.swift: the removal does not look in the time point it is given')

for name in ('MPRController.swift', 'CPRController.swift'):
    everything = block(code(name), 'func roiDeleteAll(_ sender: Any!)')
    if 'viewer2D.map { MPRSourcePoint.remove(point, from: $0, phase: Int(_curMovieIndex)) }' not in everything or '.delete(' in everything:
        failures.append('%s: Delete All does not remove the points from the time point of the window' % name)

for name in ('MPRDCMView.swift', 'CPRMPRDCMView.swift'):
    text = code(name)
    if '.delete(parent)' in text or text.count('MPRSourcePoint.remove(parent, from: $0, phase: Int(windowControllerIvar?.curMovieIndex ?? 0))') != 1:
        failures.append('%s: a click removes the point of the series, or one deleted in a plane is not removed from the time point of its window' % name)
    if 'pressedPoints = MPRSourcePoint.pressed(in: self)' not in block(text, 'func mouseDown(with theEvent: NSEvent)') or \
            'MPRSourcePoint.released(pressedPoints, in: self, picture: _pix,' not in block(text, 'func mouseUp(with theEvent: NSEvent)'):
        failures.append('%s: a drag does not move the point of the series when it ends' % name)
    removed = block(text, 'func removeROI(_ note: Notification!)')
    if 'r?.type == .t2DPoint, r?.curView === self, let parent = r?.parent' not in removed:
        failures.append('%s: a point deleted in a plane is taken by whichever MPR window hears of it first' % name)
    if not 0 < removed.find('MPRSourcePoint.remove(') < removed.find('{ plane?.detect2DPointInThisSlice() }'):
        failures.append('%s: a point deleted in a plane stays drawn in the other two' % name)
    add = block(text, 'func add2DPoint(_ r: UnsafeMutablePointer<Float>)')
    if 'MPRSourcePoint.add(at: r, to: viewer2D, phase: Int(windowControllerIvar?.curMovieIndex ?? 0))' not in add:
        failures.append('%s: the point is not added at the time point of its window' % name)
    if 'post(' in add or 'ROI(type:' in add:
        failures.append('%s: the view makes or announces the point itself' % name)
    if re.search(r'_pix\?\.convert[^\n]*pixelCenter: true', text):
        failures.append('%s: a conversion of the plane\'s picture takes its origin for the centre of a first pixel' % name)
    if 'toDICOMCoords: &location, pixelCenter: MPRPlaneRules.originIsFirstPixelCentre)' not in block(text, 'func updateMousePosition(_ theEvent: NSEvent!)'):
        failures.append('%s: the position of the mouse is not converted from the plane\'s corner' % name)
    detect = block(text, 'func detect2DPointInThisSlice()')
    if detect.count('windowControllerIvar?.curMovieIndex') != 2:
        failures.append('%s: the points are not read back from the time point of the window' % name)
    # The image of the series first, then the plane.
    if not re.search(r'p\?\.convertX\([^\n]*pixelCenter: true\)', detect):
        failures.append('%s: a point of the series is not converted from the centre of its image\'s first pixel' % name)
    if '_pix?.convertDICOMCoords(&location, toSliceCoords: &sc, pixelCenter: MPRPlaneRules.originIsFirstPixelCentre)' not in detect:
        failures.append('%s: a point of the series is not placed in the plane from the plane\'s corner' % name)
    marked = re.search(r'_pix\?\.convertX\(Float\(r\.rect\.origin\.x\), pixY: Float\(r\.rect\.origin\.y\), toDICOMCoords: &location, '
                       r'pixelCenter: ([\w.]+)\)\s*self\.add2DPoint\(&location\)', text)
    if not marked or marked.group(1) != 'MPRPlaneRules.originIsFirstPixelCentre':
        failures.append('%s: a point marked in the plane is not converted from the plane\'s corner' % name)

rules = (root / 'Modules/IsiXImaging/Sources/ViewerReconstruction/MPRPlaneRules.swift').read_text(encoding='utf-8')
if 'public static let originIsFirstPixelCentre = false' not in rules:
    failures.append('MPRPlaneRules: the origin of a plane is no longer said to be the corner of its picture')

STANDINS = '''
import AppKit
import simd

enum ToolMode { case t2DPoint, tOval }
struct RGBColor: Equatable { var red: UInt16 = 0, green: UInt16 = 65535, blue: UInt16 = 0 }

let ROI_sleep = 0, ROI_drawing = 1, ROI_selected = 2, ROI_selectedModify = 3

extension Notification.Name {
    static let OsirixROIChange = Notification.Name("ROIChange")
    static let OsirixRemoveROI = Notification.Name("removeROI"), OsirixROIRemovedFromArray = Notification.Name("removedFromArray")
}

@MainActor class ROI: NSObject {
    /// The colour a new ROI takes: the one last chosen for them all.
    static var next = RGBColor()
    var type: ToolMode, rect = NSRect.zero, comments = "", rgbcolor = ROI.next
    var name: String! = "Unnamed" { didSet { if name != oldValue { inputPost(.OsirixROIChange, object: self) } } }
    func setColor(_ color: RGBColor, globally: Bool) { rgbcolor = color; if globally { ROI.next = color } }
    var pixelSpacingX: Double, pixelSpacingY: Double, imageOrigin: NSPoint
    var roImode = ROI_sleep, groupID: TimeInterval = 0, persistentID: UUID?, seriesTie: NSObject?, isUnlistedCopy = false
    weak var curView: DCMView?
    var hidden: Bool { _hidden }
    let isAliased = false
    var _hidden = false, _locked = false, _parentROI: ROI?
    func deleteSelectedPoint() -> Bool { false }
@@ROI@@
    init!(type: ToolMode, _ x: Float, _ y: Float, _ origin: NSPoint) {
        self.type = type; pixelSpacingX = Double(x); pixelSpacingY = Double(y); imageOrigin = origin
    }
    func editByHand(_ work: ((ROI) -> Void)? = nil) { work?(self) }
    func recompute() {}
}

final class HorosVolumeLengthROI: ROI {}

/// An image of 0.5 mm pixels, its origin the centre of the first one.
final class DCMPix: NSObject {
    var origin: SIMD3<Double>, cosines: [Double], sliceInterval = 2.0, sliceThickness = 2.0
    let pixelSpacingX = 0.5, pixelSpacingY = 0.5
    var originX: Double { origin.x }
    var originY: Double { origin.y }
    var originZ: Double { origin.z }
    init(_ origin: SIMD3<Double>, _ cosines: [Double]) { self.origin = origin; self.cosines = cosines }
    private func axis(_ i: Int) -> SIMD3<Double> { SIMD3(cosines[i], cosines[i + 1], cosines[i + 2]) }
    func orientation(_ o: UnsafeMutablePointer<Float>!) { for i in 0..<9 { o[i] = Float(cosines[i]) } }
    func convertX(_ x: Float, pixY y: Float, toDICOMCoords d: UnsafeMutablePointer<Float>!, pixelCenter: Bool) {
        let half = pixelCenter ? 0.5 : 0
        let p = origin + (Double(x) - half) * 0.5 * axis(0) + (Double(y) - half) * 0.5 * axis(3)
        for i in 0..<3 { d[i] = Float(p[i]) }
    }
    func convertDICOMCoords(_ d: UnsafeMutablePointer<Float>!, toSliceCoords s: UnsafeMutablePointer<Float>!, pixelCenter: Bool) {
        let half = pixelCenter ? 0.25 : 0
        let v = SIMD3(Double(d[0]), Double(d[1]), Double(d[2])) - origin
        s[0] = Float(simd_dot(v, axis(0)) + half); s[1] = Float(simd_dot(v, axis(3)) + half); s[2] = Float(simd_dot(v, axis(6)))
    }
    static func originCorrected(accordingToOrientation pix: DCMPix!) -> NSPoint { NSPoint(x: pix.origin.x, y: pix.origin.y) }
}

@MainActor class DCMView: NSObject {
    var curRoiList: NSMutableArray! = NSMutableArray()
    var horos_curRoiList: NSMutableArray? { curRoiList }
    var horos_dcmRoiList: NSMutableArray? { nil }
    var horos_curROI: ROI?, horos_drawingROI = false, needsDisplay = false
    static let horos_static_drawLock: NSRecursiveLock? = NSRecursiveLock()
    func roiSet(_ roi: ROI!) { roi.curView = self }
    @objc(roiChange:) dynamic func roiChange(_ note: Notification!) {}
    func stopROIEditingForce(_ force: Bool) {}
    func is2DViewer() -> Bool { false }
    func copy(_ sender: Any!) {}
    func selectSuccessorOfDeletedROIs() {}
    static func pbase_Plane(_ point: UnsafeMutablePointer<Float>!, _ origin: UnsafeMutablePointer<Float>!, _ normal: UnsafeMutablePointer<Float>!,
                            _ base: UnsafeMutablePointer<Float>!) -> Float {
        abs((0..<3).reduce(0) { $0 + (point[$1] - origin[$1]) * normal[$1] })
    }
@@VIEW@@
}

@MainActor enum ViewerUndoQueue {
    static func gestureBegan(on view: DCMView) {}
    static func gestureEnded(on view: DCMView) {}
}
func inputPost(_ name: Notification.Name, object: Any?) { NotificationCenter.default.post(name: name, object: object) }
func inputLogException(_ exception: NSException?, _ function: String) {}
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) { RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(body) } }
func logROIEditingException(_ exception: NSException, _ function: String) {}

@MainActor final class ViewerController: NSObject {
    let view = DCMView(), images: [NSMutableArray], rois: [NSMutableArray]
    var horos_imageView: DCMView? { view }
    let horos_curMovieIndex: Int16 = 0
    var horos_maxMovieIndex: Int32 { Int32(images.count) }
    init(phases: Int, slices: Int) {
        images = (0..<phases).map { _ in NSMutableArray(array: (0..<slices).map { DCMPix(SIMD3(-40, -40, Double($0) * 2), [1, 0, 0, 0, 1, 0, 0, 0, 1]) }) }
        rois = (0..<phases).map { _ in NSMutableArray(array: (0..<slices).map { _ in NSMutableArray() }) }
    }
    func imageView() -> DCMView? { view }
    func horos_pixList(at movie: Int) -> NSMutableArray? { images[movie] }
    func horos_roiList(at movie: Int) -> NSMutableArray? { rois[movie] }
    func pixList(_ movie: Int) -> NSMutableArray! { images[movie] }
    func roiList(_ movie: Int) -> NSMutableArray! { rois[movie] }
}

func viewerArrayAdd(_ object: Any?, to array: NSMutableArray) { array.add(object!) }
enum ROIPropagationPlan { static func movieIndex(_ index: Int, movieCount: Int) -> Int { min(max(index, 0), movieCount - 1) } }
@MainActor enum ROIEventEmitter {
    static func added(_ roi: ROI, to view: DCMView, slice: Int32) {}
    static func changed(_ roi: ROI) {}
    static func willRemove(_ roi: ROI) { inputPost(.OsirixRemoveROI, object: roi) }
    static func removedFromList() { inputPost(.OsirixROIRemovedFromArray, object: nil) }
}
@MainActor enum ViewerROIEdits {
@@EDITS@@
}

/// A window with three planes, at the second time point.
@MainActor protocol PlaneWindow: AnyObject {
    init(_ viewer: ViewerController)
    var planes: [DCMView] { get }
}
@@PLANES@@

@main @MainActor struct Probe {
    static func check(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL:", message); failed = true }
    }
    static var failed = false

    /// The one point of the series: its image, and its place in the patient.
    static func found(_ viewer: ViewerController, phase: Int) -> (roi: ROI, slice: Int, place: SIMD3<Float>)? {
        var all: [(ROI, Int, SIMD3<Float>)] = []
        for slice in 0..<viewer.images[phase].count {
            for case let roi as ROI in viewer.rois[phase][slice] as! NSMutableArray {
                var d = [Float](repeating: 0, count: 3)
                (viewer.images[phase][slice] as! DCMPix).convertX(Float(roi.rect.origin.x), pixY: Float(roi.rect.origin.y), toDICOMCoords: &d, pixelCenter: true)
                all.append((roi, slice, SIMD3(d[0], d[1], d[2])))
            }
        }
        return all.count == 1 ? all[0] : nil
    }

    /// A named point 15 mm from the middle of a 40 mm slab, pressed in `plane` and dragged by `pixels`.
    static func press(_ plane: DCMPix, dragging pixels: CGVector, locked: Bool = false) -> (point: ROI, viewer: ViewerController) {
        let viewer = ViewerController(phases: 2, slices: 20)
        MPRSourcePoint.add(at: [3, 4, 15.9], to: viewer, phase: 1)
        let point = found(viewer, phase: 1)!.roi
        point.name = "Nodule 1"; point.comments = "follow"; point.locked = locked
        plane.sliceThickness = 40
        let view = DCMView(), mark = ROI(type: .t2DPoint, 0.5, 0.5, .zero)!
        mark.rect.origin = NSPoint(x: 100, y: 60)
        mark.parent = point
        view.curRoiList.add(mark)
        let pressed = MPRSourcePoint.pressed(in: view)
        mark.rect.origin.x += pixels.dx; mark.rect.origin.y += pixels.dy
        MPRSourcePoint.released(pressed, in: view, picture: plane, viewer: viewer, phase: 1)
        return (point, viewer)
    }

    /// Delete, or Cut, of the mark a plane of `window` draws of a point of the series.
    static func deletion<W: PlaneWindow>(in window: W.Type, cutting: Bool) {
        let what = "\\(window), \\(cutting ? "Cut" : "Delete")"
        func planesOf(_ viewer: ViewerController) -> [DCMView] { W(viewer).planes }
        func delete(in plane: DCMView) {
            (plane.curRoiList.firstObject as? ROI)?.roImode = ROI_selected
            if cutting { plane.cut(nil) } else { plane.deleteSelectedROIs() }
        }
        for (when, lockedFirst) in [("locked before its mark was drawn", true), ("locked after it", false)] {
            let viewer = ViewerController(phases: 2, slices: 20)
            MPRSourcePoint.add(at: [3, 4, 15.9], to: viewer, phase: 1)
            let point = found(viewer, phase: 1)!.roi
            if lockedFirst { point.locked = true }
            let planes = planesOf(viewer)
            func marks() -> [Int] { planes.map { $0.curRoiList.count } }
            check(marks() == [1, 1, 1], "\\(what): the planes draw \\(marks()) marks")
            point.locked = true
            delete(in: planes[1])
            check(found(viewer, phase: 1)?.roi === point && marks() == [1, 1, 1],
                  "\\(what) of the mark of a point \\(when) took it: \\(marks()) marks, the point \\(found(viewer, phase: 1) == nil ? "gone" : "there")")
            point.locked = false
            delete(in: planes[1])
            check(found(viewer, phase: 1) == nil && marks() == [0, 0, 0], "\\(what) left a point unlocked, or its marks: \\(marks())")
        }
        let viewer = ViewerController(phases: 2, slices: 20)
        MPRSourcePoint.add(at: [3, 4, 15.9], to: viewer, phase: 1)
        let planes = planesOf(viewer)
        delete(in: planes[1])
        check(found(viewer, phase: 1) == nil && planes.allSatisfy { $0.curRoiList.count == 0 }, "\\(what) left a point never locked")
    }

    /// The marks the planes of `window` draw of two points of the series, as they are and once they are changed.
    static func styles<W: PlaneWindow>(in window: W.Type) {
        let viewer = ViewerController(phases: 2, slices: 20)
        for x in [Float(3), 10] { MPRSourcePoint.add(at: [x, 4, 15.9], to: viewer, phase: 1) }
        let points = viewer.rois[1].flatMap { ($0 as! NSMutableArray).compactMap { $0 as? ROI } }
        func style(_ point: ROI, _ name: String, _ red: UInt16) { point.name = name; point.setColor(RGBColor(red: red, green: 0, blue: 0), globally: false) }
        style(points[0], "Nodule 1", 1000)
        style(points[1], "Nodule 2", 2000)
        // On an image the 2D viewer has not shown.
        points[1].curView = nil
        let next = ROI.next, planes = W(viewer).planes
        func follow(_ when: String) {
            for plane in planes {
                let marks = plane.curRoiList.compactMap { $0 as? ROI }
                check(marks.count == 2 && marks.allSatisfy { $0.name == $0.parent.name && $0.rgbcolor == $0.parent.rgbcolor },
                      "\\(window), \\(when): the marks are \\(marks.map { "\\($0.name!) \\($0.rgbcolor.red)" }), of \\(points.map { "\\($0.name!) \\($0.rgbcolor.red)" })")
            }
        }
        follow("as it opens")
        for (index, point) in points.enumerated() {
            point.name = "Renamed \\(index)"
            follow("point \\(index) renamed")
            point.setColor(RGBColor(red: UInt16(index) + 1, green: 0, blue: 9), globally: false)
            inputPost(.OsirixROIChange, object: point)
            follow("point \\(index) recoloured")
        }
        check(ROI.next == next, "\\(window): a mark changed the colour of the next ROI")
    }

    /// Points of the series removed in the 2D viewer, on the image it shows and on one it has not shown.
    static func removals<W: PlaneWindow>(in window: W.Type) {
        for (image, shown) in [("the image shown", true), ("an image never shown", false)] {
            let viewer = ViewerController(phases: 2, slices: 20)
            for x in [Float(3), 10] { MPRSourcePoint.add(at: [x, 4, 15.9], to: viewer, phase: 1) }
            let list = viewer.rois[1][8] as! NSMutableArray, points = list.compactMap { $0 as? ROI }
            for point in points { point.curView = shown ? viewer.view : nil }
            let planes = W(viewer).planes
            func check(_ expected: [ROI], _ when: String) {
                // The removal is told before it is done: the planes read the points in the next turn of the run loop.
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                let marked = planes.map { $0.curRoiList.compactMap { ($0 as? ROI)?.parent } }
                self.check(marked.allSatisfy { $0.count == expected.count && zip($0, expected).allSatisfy { $0 === $1 } },
                           "\\(window), \\(image), \\(when): the planes draw \\(marked.map { $0.count }) marks, of \\(expected.count) points")
            }
            check(points, "as it opens")
            ViewerROIEdits.remove(from: viewer, movie: 1) { $0 === points[0] }
            check([points[1]], "a point removed")
            let copy = ROI(type: .t2DPoint, 0.5, 0.5, .zero)!
            copy.rect = points[1].rect
            ViewerROIEdits.remove(from: viewer, movie: 1) { $0 === points[1] }
            list.add(copy)
            check([copy], "a point replaced by its copy")
            ViewerROIEdits.remove(from: viewer, movie: 1) { _ in true }
            check([], "all removed")
        }
    }

    static func main() {
        styles(in: MPRDCMViewWindow.self)
        styles(in: CPRMPRDCMViewWindow.self)
        removals(in: MPRDCMViewWindow.self)
        removals(in: CPRMPRDCMViewWindow.self)
        for cutting in [false, true] {
            deletion(in: MPRDCMViewWindow.self, cutting: cutting)
            deletion(in: CPRMPRDCMViewWindow.self, cutting: cutting)
        }

        let axial = DCMPix(SIMD3(0, 0, 1), [1, 0, 0, 0, 1, 0, 0, 0, 1])
        let coronal = DCMPix(SIMD3(0, 19, 0), [1, 0, 0, 0, 0, -1, 0, 1, 0])
        for (name, plane, pixels, slice, place) in [
            ("a click", axial, CGVector.zero, 8, SIMD3<Float>(3, 4, 16)),
            ("a drag in an axial slab", axial, CGVector(dx: 10, dy: -4), 8, SIMD3<Float>(8, 2, 16)),
            ("a drag in a coronal slab", coronal, CGVector(dx: 2, dy: 8), 6, SIMD3<Float>(4, 4, 12)),
            ("a drag past the end of the series", coronal, CGVector(dx: 2, dy: 80), 8, SIMD3<Float>(3, 4, 16))] {
            let (point, viewer) = press(plane, dragging: pixels)
            guard let now = found(viewer, phase: 1) else { check(false, name + ": the series has not one point"); continue }
            check(now.roi === point && point.name == "Nodule 1" && point.comments == "follow", name + " made another point")
            check(now.slice == slice && simd_distance(now.place, place) < 0.001, "\\(name) left the point at \\(now.place), image \\(now.slice)")
            check(found(viewer, phase: 0) == nil, name + " put the point in another time")
        }
        let locked = press(axial, dragging: CGVector(dx: 10, dy: 0), locked: true)
        check(simd_distance(found(locked.viewer, phase: 1)!.place, SIMD3(3, 4, 16)) < 0.001, "a locked point was moved")

        axial.sliceThickness = 20
        let image = DCMPix(.zero, [1, 0, 0, 0, 1, 0, 0, 0, 1])
        check(MPRSourcePoint.shows(axial, pointOf: image, at: 9.9) && !MPRSourcePoint.shows(axial, pointOf: image, at: 10.1),
              "a slab shows points it does not hold")
        exit(failed ? 1 : 0)
    }
}
'''

# A window of three planes, with what its planes do with the marks of the points.
PLANE = '''
@MainActor final class @@NAME@@: DCMView {
    weak var windowControllerIvar: @@NAME@@Window?
    let _pix: DCMPix?
    var dontCheckRoiChange = false
    init(_ window: @@NAME@@Window, _ pix: DCMPix) {
        windowControllerIvar = window
        _pix = pix
        super.init()
        NotificationCenter.default.addObserver(self, selector: NSSelectorFromString("removeROI:"), name: .OsirixRemoveROI, object: nil)
        NotificationCenter.default.addObserver(self, selector: NSSelectorFromString("roiChange:"), name: .OsirixROIChange, object: nil)
    }
@@OWN@@
}
@MainActor final class @@NAME@@Window: PlaneWindow {
    let source: ViewerController, curMovieIndex: Int16 = 1
    var mprView1: @@NAME@@?, mprView2: @@NAME@@?, mprView3: @@NAME@@?
    static var open: [AnyObject] = []
    func viewer() -> ViewerController? { source }
    var planes: [DCMView] { [mprView1, mprView2, mprView3].compactMap { $0 } }
    init(_ viewer: ViewerController) {
        source = viewer
        Self.open.append(self)
        func plane() -> @@NAME@@ { @@NAME@@(self, DCMPix(SIMD3(0, 0, 16), [1, 0, 0, 0, 1, 0, 0, 0, 1])) }
        (mprView1, mprView2, mprView3) = (plane(), plane(), plane())
        for view in [mprView1, mprView2, mprView3] { view?.detect2DPointInThisSlice() }
    }
}
'''

if not failures:
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        states = (root / 'Horos/Sources/ViewerController+ROIState.swift').read_text(encoding='utf-8')
        slices = '@MainActor struct ViewerROISlices ' + block(states, '@MainActor struct ViewerROISlices')
        roi = code('ROI.swift')
        if len(sys.argv) > 1:
            roi = subprocess.check_output(['git', '-C', str(root), 'show', sys.argv[1] + ':Horos/Sources/ROI.swift']).decode('utf-8')
        editing = code('DCMView+ROIEditing.swift')
        view = member(code('DCMView+Keyboard.swift'), 'private func deleteSelectedROIs()').replace('private ', '')
        for signature in ('public dynamic func cut(_ sender: Any!)', 'public dynamic func removeROI(fromSliceOrVolume', 'public dynamic func deleteROIGroupID('):
            view += member(editing, signature)
        planes = ''
        for name in ('MPRDCMView', 'CPRMPRDCMView'):
            own = member(code(name + '.swift'), 'func detect2DPointInThisSlice()') + '    @objc(removeROI:)\n' + \
                member(code(name + '.swift'), 'func removeROI(_ note: Notification!)') + \
                member(code(name + '.swift'), 'func roiChange(_ note: Notification!)')
            planes += PLANE.replace('@@NAME@@', name).replace('@@OWN@@', own)
        edit = member(edits, 'static func post(_ name: NSNotification.Name') + member(edits, 'static func remove(from viewer: ViewerController, movie: Int? = nil,')
        doubles = STANDINS
        for mark, text in (('@@ROI@@', member(roi, 'public dynamic var locked: Bool') + '@objc ' + member(roi, 'public dynamic var parent: ROI!').strip() + '\n'),
                           ('@@VIEW@@', view), ('@@EDITS@@', edit), ('@@PLANES@@', planes)):
            doubles = doubles.replace(mark, text)
        (folder / 'StandIns.swift').write_text(doubles + slices + objc_exception_guards.STAND_IN, encoding='utf-8')
        subject = (root / 'Horos/Sources/MPRSourcePoint.swift').read_text(encoding='utf-8')
        (folder / 'MPRSourcePoint.swift').write_text(re.sub(r'(?m)^import IsiX\w+\n', '', subject), encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-parse-as-library', '-o', folder / 'probe', folder / 'StandIns.swift',
                                folder / 'MPRSourcePoint.swift', root / 'Modules/IsiXImaging/Sources/ViewerReconstruction/MPRPlaneRules.swift'],
                               capture_output=True, text=True)
        if built.returncode:
            failures.append('the probe does not compile:\n' + built.stderr)
        else:
            ran = subprocess.run([folder / 'probe'], capture_output=True, text=True, timeout=60)
            if ran.returncode:
                failures.append(ran.stdout + ran.stderr)

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: a point marked in an MPR plane goes to the window\'s time point, and leaves it from there, takes its marks with it when the 2D viewer removes it, is announced as added, is left alone by a click and moved along the plane by a drag, stays when locked, and is converted '
      'from the plane\'s corner both ways')
