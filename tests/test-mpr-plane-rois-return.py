#!/usr/bin/env python3
"""A ROI drawn on a plane of the 3D MPR or of the curved MPR comes back with its plane.

-updateViewMPR took every ROI but the mirrored points out of a view whose plane
moved, and dropped them: a length drawn on a slice was gone after one step of
the wheel, and scrolling back did not bring it. The view now hands them to its
ReconstructionPlaneROIs with the plane they were on, and asks for those of the
plane it shows once that plane's geometry is the image's. Whether a plane
shows a ROI again is PlaneInPatient, in IsiXImaging, whose rules
PlaneMeasurementShelfTests holds; here the sources of the two views and of
their controllers are read:
- every plane that is shown hands its ROIs over, with the geometry the view
  had before it and the one it takes, and leaves it to PlaneMeasurementShelf
  which of them go: the view compared the plane with the one of the step
  before, and a slab scrolled slowly took the ROIs along;
- the ROIs are asked for after the image took the plane's geometry and the
  view recorded it, and before the mirrored points are made again;
- the mirrored points are never handed over;
- closing the window empties what is kept;
- what is kept is the volume's and the 4D time's.

ReconstructionPlaneROIs.swift is then compiled over stand-ins of the view, the
image and the ROI: a slab is scrolled over a length in small steps, and a plane
is turned inside itself under a text, a locked length and a brush, which
-[ROI rotate::] left where they were on the screen. The marks of a hidden point
and of a locked one, whose lock ROI.swift takes from the point, turn with the
plane and leave the lock of each point as it was. Delete All ROIs of the two
controllers, compiled from their source, then runs over a plane with locked and
unlocked ROIs and marks: what is locked stays, on the plane, in the series and
on the planes that are not on screen, and the rest goes.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision is None:
        target = root / path
        return target.read_text(encoding='utf-8') if target.is_file() else ''
    done = subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True)
    return done.stdout.decode('utf-8') if done.returncode == 0 else ''


def code(text):
    """Without comments, so that what they recall is not taken for code."""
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


failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


KEEP = ('let previousPlane = ReconstructionPlaneROIs.plane(cosines: previousOrientation, pix: _pix) '
        'let plane = PlaneInPatient(cosines: orientation.map(Double.init), imageOrigin: porigin.map(Double.init), slabThickness: sliceThickness) '
        'planeROIs.keep(from: self, movedFrom: previousPlane, to: plane, volume: planeVolume)')
FOLLOW = 'planeROIs.follow(in: self, pix: _pix, from: previousPlane, to: plane)'
RESTORE = 'planeROIs.restore(to: self, pix: _pix, cosines: previousOrientation, volume: planeVolume)'

delete_all = {}
for name, controller in (('MPRDCMView', 'MPRController'), ('CPRMPRDCMView', 'CPRController')):
    view = code(read(f'Horos/Sources/{name}.swift'))
    update = block(view, 'func updateViewMPR(onLoading isLoading: Bool, _ computeCrossReferenceLines: Bool)')
    check(update, f'{name}: -updateViewMPROnLoading:: was not found')
    update = re.sub(r'\s+', ' ', update)
    check('let planeROIs = ReconstructionPlaneROIs()' in view, f'{name} holds no ReconstructionPlaneROIs')
    check(update.count(KEEP) == 1, f'{name}: the plane does not hand its ROIs over once, with the plane it leaves and the one it takes')
    check('previousOriginInPlane' not in update and 'cameraMoved' not in update,
          f'{name}: the last step decides whether the ROIs leave, not the plane they were drawn on')
    check(update.count(RESTORE) == 1, f'{name}: the plane shown does not ask for its ROIs once')
    check('curRoiList.removeObject(at:' not in update, f'{name}: -updateViewMPR still drops the ROIs of a plane that moved')

    known = update.find('_vrView?.getOrigin(&porigin, windowCentered: true, sliceMiddle: true)')
    kept = update.find(KEEP)
    geometry = update.find('_pix?.setOrigin(&porigin)')
    thickness = update.find('_pix?.sliceThickness = ')
    recorded = update.find('_pix?.orientation(&previousOrientation)')
    refreshed = update.find('r.recompute()')
    asked = update.find(RESTORE)
    points = update.find('self.detect2DPointInThisSlice()', asked)
    check(0 <= known < kept < geometry, f'{name}: the ROIs are not handed over before the image takes the new plane')
    check(0 <= geometry < asked and 0 <= thickness < asked and 0 <= recorded < asked,
          f'{name}: the ROIs are asked for before the image and the view have the plane shown')
    check(0 <= asked < points, f'{name}: the mirrored points are not made again after the ROIs came back')

    followed = update.find(FOLLOW)
    check(max(geometry, thickness) < followed < recorded and 'r.rotate(' not in update and 'r.setOriginAndSpacing(' not in update,
          f'{name}: the ROIs that stay do not go with the image through ReconstructionPlaneROIs')
    check(0 <= geometry < refreshed < asked, f'{name}: the ROIs that stay keep the statistics of the pixels of the plane before')

    volume = block(view, 'private var planeVolume: ReconstructionPlaneROIs.Volume')
    check('windowControllerIvar?.originalPix' in volume and 'windowControllerIvar?.curMovieIndex' in volume,
          f'{name}: what is kept is not the volume\'s and the 4D time\'s')
    check('planeROIs.removeAll()' in block(view, 'func detachFromWindowController()'),
          f'{name}: a closed window still keeps ROIs')
    delete_all[controller] = block(code(read(f'Horos/Sources/{controller}.swift')), 'func roiDeleteAll(_ sender: Any!)')
    check(delete_all[controller], f'{controller}: -roiDeleteAll: was not found')

kept = code(read('Horos/Sources/ReconstructionPlaneROIs.swift'))
check(kept, 'ReconstructionPlaneROIs.swift is missing')
keep = block(kept, 'func keep(from view: DCMView')
restore = block(kept, 'func restore(to view: DCMView')
check('filter { $0.type != .t2DPoint }' in keep, 'the mirrored points are handed over with the ROIs')
check('roi.roImode = ROI_sleep' in keep and 'view.horos_curROI = nil' in keep,
      'a ROI leaves the screen selected, or still the one a press edits')
check('roi.valid()' in keep, 'an unfinished ROI is kept')
check('firstOn: drawn.plane(of: roi)' in keep and 'drawn.set(entry.plane, for: roi)' in restore,
      'a ROI that came back is kept again with the plane that showed it, not the one it was drawn on')
check(keep.find('shelf.show(volume)') >= 0 and restore.find('shelf.show(volume)') >= 0,
      'another volume or time does not empty what is kept')
check('shelf.take(shownOn: shown)' in restore, 'the plane shown does not take its ROIs through the rule of IsiXImaging')
check('list.indexOfObjectIdentical(to: $0) != NSNotFound' in restore, 'a ROI put back by other means can come back twice')
check('roi.recompute()' in restore, 'a ROI comes back with the statistics of the pixels it left')
check('ReconstructionPlaneROIs.swift in Sources' in read('Horos.xcodeproj/project.pbxproj'),
      'project.pbxproj does not compile ReconstructionPlaneROIs.swift')
rule = code(read('Modules/IsiXImaging/Sources/ViewerReconstruction/PlaneMeasurementShelf.swift'))
check('abs(offset(of: kept)) < slabThickness / 2' in rule and 'isParallel(to: kept)' in rule,
      'the rule is not: parallel, and within half the thickness of the slab on screen')

# A ROI on screen goes with the image when the plane is moved inside itself,
# off the image too and whatever its lock: held back, it would be over another
# place of the patient when the image came back.
check('roi.setOriginAndSpacing(Float(image.spacing.x), Float(image.spacing.y), NSPoint(x: image.origin.x, y: image.origin.y), false, false)'
      in block(kept, 'func follow(in view: DCMView'), 'a ROI is held back at the edge of the image')
brush = code(read('Horos/Sources/ROI+Brush.swift'))
follow = brush[brush.index('public func setOriginAndSpacing(_ ipixelSpacingx: Float, _ ipixelSpacingy: Float, _ iimageOrigin: NSPoint, '
                           '_ sendNotification: Bool,'):]
freed, moved, back = follow.find('_locked = false'), follow.find('roiMove(offset, sendNotification)'), follow.rfind('_locked = lockSaved')
check('let modeSaved = mode, lockSaved = _locked' in follow and 0 <= freed < moved < back,
      'a locked ROI does not follow the image it is on')
check('brushReference?.made(mask, on: grid) != true' in follow and 'mask = followed' in follow and 'rescaled(' not in follow,
      'the mask of a brush is made from the one before it, not from the one last edited (ROIBrushReference, in IsiXROI)')

STANDINS = '''
import AppKit

enum ToolMode {
    case tText, tROI, tOval, tMesure, tArrow, tAngle, tDynAngle, tAxis, tTAGT, tCPolygon, tOPolygon, tPencil, tPlain, tLayerROI, t2DPoint
}
let ROI_sleep = 0

final class MyPoint: NSObject {
    var point: NSPoint
    init(_ x: Double, _ y: Double) { point = NSPoint(x: x, y: y) }
}

/// A ROI of points, a text or a brush, which here has a corner for a mask.
final class ROI: NSObject {
    var type: ToolMode, rect = NSRect.zero, points: NSMutableArray! = NSMutableArray(), isSpline = false
    var _hidden = false, _locked = false, _parentROI: ROI?
    var hidden: Bool { _hidden }
    var parent: ROI? { _parentROI }
@@LOCKED@@
    var roImode = 1, pixelSpacingX = 1.0, pixelSpacingY = 1.0, imageOrigin = NSPoint.zero, recomputed = 0
    var pix: DCMPix!
    init(_ type: ToolMode, on pix: DCMPix) {
        self.type = type
        pixelSpacingX = pix.pixelSpacingX; pixelSpacingY = pix.pixelSpacingY
        imageOrigin = DCMPix.originCorrected(accordingToOrientation: pix)
    }
    func valid() -> Bool { true }
    func recompute() { recomputed += 1 }
    func moveImageOrigin(by offset: NSPoint) { imageOrigin.x += offset.x; imageOrigin.y += offset.y }
    func setOriginAndSpacing(_ x: Float, _ y: Float, _ origin: NSPoint, _ notify: Bool, _ check: Bool) {
        func moved(_ p: NSPoint) -> NSPoint {
            NSPoint(x: (p.x * pixelSpacingX + imageOrigin.x - origin.x) / Double(x), y: (p.y * pixelSpacingY + imageOrigin.y - origin.y) / Double(y))
        }
        for case let point as MyPoint in points { point.point = moved(point.point) }
        rect.origin = moved(rect.origin)
        pixelSpacingX = Double(x); pixelSpacingY = Double(y); imageOrigin = origin
    }
}

final class DCMPix: NSObject {
    var cosines: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1], origin: [Float] = [0, 0, 0]
    var sliceThickness = 5.0, pixelSpacingX = 0.5, pixelSpacingY = 0.5, pwidth = 400, pheight = 400
    var originX: Double { Double(origin[0]) }
    var originY: Double { Double(origin[1]) }
    var originZ: Double { Double(origin[2]) }
    static func originCorrected(accordingToOrientation pix: DCMPix!) -> NSPoint {
        func along(_ i: Int) -> Double { (0..<3).reduce(0) { $0 + Double(pix.origin[$1]) * Double(pix.cosines[i + $1]) } }
        return NSPoint(x: along(0), y: along(3))
    }
}

class DCMView: NSObject {
    var curRoiList: NSMutableArray! = NSMutableArray(), horos_curROI: ROI!, horos_drawingROI = false, needsDisplay = false, curImage = 0
    func roiSet(_ roi: ROI!) {}
    func stopROIEditingForce(_ force: Bool) {}
    /// As the view does for images of no series: each time a new list.
    func setIndex(_ index: Int) { curRoiList = NSMutableArray() }
}

/// A plane of the 3D MPR or of the curved MPR, with a new mark for each point of the series at each call.
class PlaneView: DCMView {
    let planeROIs = ReconstructionPlaneROIs(), pix = DCMPix()
    weak var series: Viewer?
    func detect2DPointInThisSlice() {
        for case let roi as ROI in curRoiList.copy() as! NSArray where roi.type == .t2DPoint { curRoiList.removeObject(identicalTo: roi) }
        for point in series?.points ?? [] {
            let mark = ROI(.t2DPoint, on: pix)
            mark._parentROI = point
            curRoiList.add(mark)
        }
    }
}
final class CPRMPRDCMView: PlaneView, ReconstructionROIPlane {}
/// The undo of a deletion, which tests/test-mpr-roi-deletion-undo.py runs.
@MainActor protocol ReconstructionROIPlane { var planeROIs: ReconstructionPlaneROIs { get } }
@MainActor final class ReconstructionROIDeletions {
    func recording(on view: DCMView, in window: Any, _ edit: () -> Void) { edit() }
}
/// A section across the path, whose ROIs test-cpr-section-rois-return.py has.
final class CPRTransverseView: DCMView, ReconstructionROIPlane { let planeROIs = ReconstructionPlaneROIs() }
final class CPRView: NSObject {
    let shown = DCMView()
    func reformationView() -> DCMView! { shown }
}

/// The 2D viewer of a series of two phases, which shows the first; the
/// window shows the second. A point deleted makes the planes look for their marks again.
final class Viewer {
    var phases: [[ROI]] = [[], []], planes: [PlaneView] = []
    var points: [ROI] { get { phases[1] } set { phases[1] = newValue } }
    func remove(_ roi: ROI, phase: Int) {
        phases[phase].removeAll { $0 === roi }
        planes.forEach { $0.detect2DPointInThisSlice() }
    }
    func delete(_ roi: ROI!) { remove(roi, phase: 0) }
}
/// tests/test-mpr-source-point.py runs it.
enum MPRSourcePoint { static func remove(_ roi: ROI, from viewer: Viewer, phase: Int) { viewer.remove(roi, phase: phase) } }

@MainActor class Controller {
    let viewer2D: Viewer? = Viewer(), _curMovieIndex: Int32 = 1
    var mprView1: PlaneView?, mprView2: PlaneView?, mprView3: PlaneView?, selected: NSObject?
    func add(toUndoQueue what: String) {}
    func selectedView() -> PlaneView? { selected as? PlaneView }
    func selectedViewOnlyMPRView(_ only: Bool) -> Any? { selected }
    func roiDeleteAll(_ sender: Any!) {}
    let roiDeletions = ReconstructionROIDeletions()
    func showSeriesPoints() { for plane in [mprView1, mprView2, mprView3] { plane?.detect2DPointInThisSlice() } }
}
final class MPRController: Controller {
    override func roiDeleteAll(_ sender: Any!) @@MPRController@@
}
final class CPRController: Controller {
    override func roiDeleteAll(_ sender: Any!) @@CPRController@@
}

@MainActor struct Plane {
    var view = DCMView(), pix = DCMPix(), kept = ReconstructionPlaneROIs()
    let volume = ReconstructionPlaneROIs.Volume(of: nil, time: 0)

    /// The plane at `z` mm, turned by `degrees` about the middle of its
    /// picture: what the views do with a new plane.
    func show(z: Float, degrees: Float = 0) {
        let angle = degrees * .pi / 180, c = cos(angle), s = sin(angle)
        let cosines: [Float] = [c, s, 0, -s, c, 0, 0, 0, 1]
        let half = Float(Double(pix.pwidth) * pix.pixelSpacingX / 2)
        let origin: [Float] = [-half * c + half * s, -half * s - half * c, z]
        let previous = ReconstructionPlaneROIs.plane(cosines: pix.cosines, pix: pix)
        let next = PlaneInPatient(cosines: cosines.map(Double.init), imageOrigin: origin.map(Double.init), slabThickness: pix.sliceThickness)
        kept.keep(from: view, movedFrom: previous, to: next, volume: volume)
        pix.cosines = cosines
        pix.origin = origin
        kept.follow(in: view, pix: pix, from: previous, to: next)
        kept.restore(to: view, pix: pix, cosines: cosines, volume: volume)
    }

    func shows(_ roi: ROI) -> Bool { view.curRoiList.contains(roi) }

    /// Where a pixel of the picture is in the patient, on the plane.
    func patient(_ p: NSPoint) -> SIMD3<Double> {
        let x = pix.originX + Double(p.x) * 0.5 * Double(pix.cosines[0]) + Double(p.y) * 0.5 * Double(pix.cosines[3])
        let y = pix.originY + Double(p.x) * 0.5 * Double(pix.cosines[1]) + Double(p.y) * 0.5 * Double(pix.cosines[4])
        return SIMD3(x, y, pix.originZ)
    }
}

@main @MainActor struct Probe {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL:", message); failed = true }
    }

    static func length(on plane: Plane) -> ROI {
        let roi = ROI(.tMesure, on: plane.pix)
        roi.points.add(MyPoint(150, 220)); roi.points.add(MyPoint(180, 260))
        plane.view.curRoiList.add(roi)
        return roi
    }

    static func ends(_ roi: ROI) -> [NSPoint] { roi.points.map { ($0 as! MyPoint).point } }

    static func slowScroll() {
        let plane = Plane()
        plane.show(z: 40)
        let first = length(on: plane), place = ends(first).map(plane.patient)
        var second: ROI?, left: [Float] = []
        for step in 1...20 {
            let z = 40 + 0.5 * Float(step)
            let before = [first, second].filter { $0.map(plane.shows) == true }.count
            plane.show(z: z)
            if [first, second].filter({ $0.map(plane.shows) == true }).count < before { left.append(z) }
            if step == 4 { second = length(on: plane) }
        }
        // Drawn at 40 and 42 on a 5 mm slab.
        check(left == [42.5, 44.5], "the lengths leave a slab scrolled slowly at \\(left), not at 42.5 and 44.5 mm")
        for step in 1...20 { plane.show(z: 50 - 0.5 * Float(step)) }
        check(plane.shows(first) && plane.shows(second!), "the lengths did not come back with their planes")
        for (now, then) in zip(ends(first).map(plane.patient), place) {
            check(abs(now.x - then.x) < 0.01 && abs(now.y - then.y) < 0.01, "a length came back at another place")
        }
        plane.pix.sliceThickness = 1
        plane.show(z: 40)
        check(plane.shows(first) && !plane.shows(second!), "a thinner slab shows a length drawn 2 mm away")
    }

    /// A plane turned inside itself, there and back, a step at a time.
    static func turnedInPlace() {
        let plane = Plane()
        plane.show(z: 40)
        let locked = length(on: plane), text = ROI(.tText, on: plane.pix), brush = ROI(.tPlain, on: plane.pix)
        locked.locked = true
        text.locked = true
        text.rect = NSRect(x: 260, y: 90, width: 60, height: 20)
        brush.rect.origin = NSPoint(x: 120, y: 130)
        plane.view.curRoiList.add(text)
        plane.view.curRoiList.add(brush)
        // The marks of two points of the series, one hidden, one locked.
        let hidden = ROI(.t2DPoint, on: plane.pix), point = ROI(.t2DPoint, on: plane.pix)
        hidden._hidden = true
        point._locked = true
        for parent in [hidden, point] {
            let mark = ROI(.t2DPoint, on: plane.pix)
            mark._parentROI = parent
            plane.view.curRoiList.add(mark)
        }
        func places() -> [SIMD3<Double>] { ends(locked).map(plane.patient) + [plane.patient(text.rect.origin)] }
        let first = places(), corner = plane.patient(brush.rect.origin), onScreen = text.rect.origin
        for step in 1...90 {
            let degrees = Float(step <= 45 ? step : 90 - step)
            plane.show(z: 40, degrees: degrees)
            for (now, then) in zip(places(), first) {
                check(abs(now.x - then.x) < 0.01 && abs(now.y - then.y) < 0.01, "at \\(degrees) degrees \\(now) is over \\(then)")
            }
            check(plane.shows(brush) == (step == 90), "at \\(degrees) degrees the brush is \\(plane.shows(brush) ? "" : "not ")on screen")
            if step == 45 { check(abs(text.rect.origin.x - onScreen.x) > 10, "the text stayed where it was on the screen") }
        }
        check(locked.locked && text.locked, "a ROI lost its lock")
        check(!hidden._locked && point._locked, "turning the plane \\(hidden._locked ? "locked a point that is only hidden" : "unlocked a point")")
        let back = plane.patient(brush.rect.origin)
        check(abs(back.x - corner.x) < 0.01 && abs(back.y - corner.y) < 0.01, "the brush came back at another place")
    }

    /// Delete All on a plane at 40 mm, with ROIs kept from the plane at 20.
    static func deleteAll(_ controller: Controller, _ name: String, _ view: PlaneView) {
        let viewer = controller.viewer2D!, others = [PlaneView(), PlaneView()]
        (controller.mprView1, controller.mprView2, controller.mprView3, controller.selected) = (view, others[0], others[1], view)
        viewer.planes = [view] + others
        let plane = Plane(view: view, pix: view.pix, kept: view.planeROIs)
        func pair() -> (free: ROI, locked: ROI) {
            let two = (free: length(on: plane), locked: length(on: plane))
            two.locked._locked = true
            return two
        }
        plane.show(z: 20)
        let away = pair()
        plane.show(z: 40)
        let here = pair(), point = ROI(.t2DPoint, on: view.pix), locked = ROI(.t2DPoint, on: view.pix), hidden = ROI(.t2DPoint, on: view.pix)
        locked._locked = true
        hidden._hidden = true
        viewer.points = [locked, point, hidden]
        let elsewhere = ROI(.t2DPoint, on: view.pix)
        viewer.phases[0] = [elsewhere]
        for view in viewer.planes {
            view.series = viewer
            view.detect2DPointInThisSlice()
        }
        controller.roiDeleteAll(nil)

        check(!viewer.points.contains(point), "\\(name): an unlocked point of the phase the window shows stays in the series, whose viewer shows another")
        check(viewer.phases[0] == [elsewhere], "\\(name): a point of another phase is deleted")
        check(viewer.points == [locked, hidden], "\\(name): a locked or hidden point is deleted from the series")
        for view in viewer.planes {
            let marked = view.curRoiList.compactMap { ($0 as! ROI).parent }
            check(marked == [locked, hidden], "\\(name): the planes do not mark just the points left")
        }
        check(!plane.shows(here.free), "\\(name): an unlocked ROI stays on the plane")
        check(plane.shows(here.locked), "\\(name): a locked ROI is deleted from the plane")
        plane.show(z: 20)
        check(!plane.shows(away.free), "\\(name): an unlocked ROI of another plane comes back")
        check(plane.shows(away.locked), "\\(name): a locked ROI of another plane is deleted")
        plane.show(z: 40)
        check(plane.shows(here.locked) && !plane.shows(here.free), "\\(name): the plane does not come back with its locked ROI alone")
    }

    /// Delete All on a section or on the straightened view, which keep no planes.
    static func deleteAllOfReformation() {
        let controller = CPRController(), reformation = CPRView()
        let free = ROI(.tMesure, on: DCMPix()), locked = ROI(.tMesure, on: DCMPix())
        locked._locked = true
        reformation.shown.curRoiList.addObjects(from: [free, locked])
        controller.selected = reformation
        controller.roiDeleteAll(nil)
        check(reformation.shown.curRoiList == [locked], "curved MPR: the reformation is not left with its locked ROI alone")
    }

    static func main() {
        slowScroll()
        turnedInPlace()
        deleteAll(MPRController(), "3D MPR", PlaneView())
        deleteAll(CPRController(), "curved MPR", CPRMPRDCMView())
        deleteAllOfReformation()
        exit(failed ? 1 : 0)
    }
}
'''

lock = re.search(r'(?ms)^    @objc public dynamic var locked: Bool \{\n.*?^    \}$', read('Horos/Sources/ROI.swift'))
check(lock, 'ROI.swift has no -locked')

if not failures:
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        standins = STANDINS.replace('@@LOCKED@@', lock.group(0) if lock else '')
        for controller, body in delete_all.items():
            standins = standins.replace(f'@@{controller}@@', body)
        (folder / 'StandIns.swift').write_text(standins, encoding='utf-8')
        for path in ('Horos/Sources/ReconstructionPlaneROIs.swift', 'Modules/IsiXImaging/Sources/ViewerReconstruction/PlaneMeasurementShelf.swift'):
            (folder / Path(path).name).write_text(re.sub(r'(?m)^import IsiX\w+\n', '', read(path)), encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-o', folder / 'probe', *sorted(folder.glob('*.swift'))],
                               capture_output=True, text=True)
        if built.returncode:
            check(False, 'the probe does not compile:\n' + built.stderr)
        else:
            ran = subprocess.run([folder / 'probe'], capture_output=True, text=True, timeout=60)
            check(ran.returncode == 0, ran.stdout + ran.stderr)

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: the ROIs of a reconstructed plane are kept with it and come back with it, and Delete All leaves the locked ones')
