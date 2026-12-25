#!/usr/bin/env python3
"""A ROI drawn on a section across the path of the curved MPR stays with its section.

Each picture of a section took the ROIs of the one before, wherever the section
had gone: a diameter measured at a stenosis was shown, with its length, over
another cut of the vessel, and the mean of an oval was made again there. The
section now follows the rule of the planes of the window: its ROIs wait for it
when it goes along the path, and come back with it.

What the section does with its ROIs is compiled from CPRTransverseView.swift
with ReconstructionPlaneROIs.swift, PlaneMeasurementShelf.swift and the Delete
All of the window, over stand-ins of the view, the picture and the ROI, for a
section that goes along a curve of 20 mm of radius:
- scrolled away the ruler and the oval leave the screen, and within half a
  millimeter they are back, as long and as large, as far from the vessel;
- another zoom or size of the view keeps them, and so does a small step;
- turned about the path they stay over the same points of the patient;
- a path cut short and back, and a turn exported, leave them as they were;
- Delete All at another point of the path, and another time of a 4D series,
  leave nothing to come back.

`<git revision>` as an optional argument reads the sources of the app from that
revision, the negative control.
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
        return (root / path).read_text(encoding='utf-8')
    return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'], text=True)


def declaration(text, signature):
    """What `signature` begins, up to its closing brace; nothing when it is not there."""
    at = text.find(signature)
    if at < 0:
        return ''
    depth = 0
    for index in range(text.index('{', at), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[at:index + 1]
    return ''


failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


view = read('Horos/Sources/CPRTransverseView.swift')
controller = read('Horos/Sources/CPRController.swift')
pieces = [declaration(view, signature) for signature in (
    'private struct Section', 'private var planeVolume: ReconstructionPlaneROIs.Volume', 'private func takeROIs(to section: Section?)',
    'private func showROIs(_ staying: [ROI], from previous: Section?)', 'private func countROIs(from origin: NSPoint)',
    'var shownPlane: PlaneInPatient?', 'func leftScreen(_ roi: ROI)', 'func showKeptROIs(of volume: ReconstructionPlaneROIs.Volume)',
    'func lendROICopies()')]
check(all(pieces), 'the sections do not hand their ROIs over when they go along the path')
delete_all = declaration(controller, 'private dynamic func roiDeleteAll(_ sender: Any!)')

# The picture of another section comes with its ROIs, and a cleared view keeps those it had.
received = re.sub(r'\s+', ' ', declaration(view, 'func generator(_ generator: CPRGenerator?, didGenerateVolume'))
check(re.search(r'let previous = shownSection, staying = self\.takeROIs\(to: Section\(volume, cutting: _volumeData\)\) self\.setPixels\(pixArray.*'
                r'self\.showROIs\(staying, from: previous\)', received), 'a new picture of the section does not come with its own ROIs')
check(re.search(r'takeROIs\(to: nil\)\s+self\.setPixels\(nil', declaration(view, 'private func _sendNewRequest()')),
      'a path cut short drops the ROIs of the section')
check('planeROIs.removeAll()' in declaration(controller, 'func windowWillClose('), 'a closed window keeps the ROIs of the sections')
turned = controller[controller.find('func present(_ path: CPRCurvedPath?)'):]
check(re.search(r'lendROICopies\(\).*?defer \{.*?present\(_curvedPath\) \}\s+for putBack in putROIsBack \{ putBack\(\) \}', turned[:1500], re.S),
      'a rotation exported turns the ROIs of the sections for good')

STANDINS = r'''
import AppKit
import simd

enum ToolMode {
    case tText, tROI, tOval, tMesure, tArrow, tAngle, tDynAngle, tAxis, tTAGT, tCPolygon, tOPolygon, tPencil, tPlain, tLayerROI, t2DPoint
}
let ROI_sleep = 0

// The transform of a picture, kept as what its inverse is made of: a corner and the steps of a row and of a column.
typealias N3Vector = SIMD3<Double>
struct N3AffineTransform { var corner = N3Vector(), row = N3Vector(), column = N3Vector() }
func N3AffineTransformInvert(_ transform: N3AffineTransform) -> N3AffineTransform { transform }
func N3VectorMake(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> N3Vector { N3Vector(x, y, z) }
func N3VectorApplyTransform(_ v: N3Vector, _ t: N3AffineTransform) -> N3Vector { t.corner + v.x * t.row + v.y * t.column }

final class CPRVolumeData {
    let volumeTransform: N3AffineTransform, pixelsWide: UInt, pixelsHigh: UInt, pixelSpacingX: CGFloat, minPixelSpacing: CGFloat = 0.4
    var pixelSpacingY: CGFloat { pixelSpacingX }
    let row: N3Vector, column: N3Vector
    /// The section `along` mm on the curve, turned about it, in a view of `size` pixels.
    init(along: Double, degrees: Double = 0, size: Int = 400, spacing: Double = 0.1) {
        let a = along / 20, turn = degrees * .pi / 180
        let out = N3Vector(cos(a), sin(a), 0), up = N3Vector(0, 0, 1), middle = N3Vector(140, -90, 610) + 20 * out
        row = cos(turn) * out + sin(turn) * up
        column = cos(turn) * up - sin(turn) * out
        volumeTransform = N3AffineTransform(corner: middle - Double(size) / 2 * spacing * (row + column), row: spacing * row, column: spacing * column)
        (pixelsWide, pixelsHigh, pixelSpacingX) = (UInt(size), UInt(size), spacing)
    }
}

/// The picture of a section, whose origin is counted from its middle.
final class DCMPix: NSObject {
    let originX, originY: Double, originZ = 0.0, sliceThickness = 0.0, pixelSpacingX, pixelSpacingY: Double, pwidth, pheight: Int
    let row, column: N3Vector
    init(_ volume: CPRVolumeData) {
        (pwidth, pheight, pixelSpacingX, pixelSpacingY) = (Int(volume.pixelsWide), Int(volume.pixelsHigh), volume.pixelSpacingX, volume.pixelSpacingY)
        (originX, originY) = (-pixelSpacingX * Double(pwidth) / 2, -pixelSpacingY * Double(pheight) / 2)
        (row, column) = (volume.row, volume.column)
    }
    static func originCorrected(accordingToOrientation pix: DCMPix!) -> NSPoint {
        let origin = N3Vector(pix.originX, pix.originY, 0)
        return NSPoint(x: simd_dot(origin, pix.row), y: simd_dot(origin, pix.column))
    }
}

final class MyPoint: NSObject {
    var point: NSPoint
    init(_ x: Double, _ y: Double) { point = NSPoint(x: x, y: y) }
}

/// A ruler, with two points, or an oval, with its middle and half its axes.
final class ROI: NSObject {
    var type: ToolMode, rect = NSRect.zero, own = NSMutableArray(), isSpline = false
    var hidden = false, locked = false, parent: ROI?, isUnlistedCopy = false
    var roImode = 1, pixelSpacingX, pixelSpacingY: Double, imageOrigin: NSPoint, pix: DCMPix!
    weak var curView: DCMView?
    var points: NSMutableArray! {
        get {
            type != .tOval ? own : NSMutableArray(array: (0..<40).map {
                let a = Double($0) / 40 * 2 * .pi
                return MyPoint(rect.origin.x + rect.width * cos(a), rect.origin.y + rect.height * sin(a))
            })
        }
        set { own = newValue }
    }
    init(_ type: ToolMode, on pix: DCMPix) {
        (self.type, self.pix) = (type, pix)
        (pixelSpacingX, pixelSpacingY, imageOrigin) = (pix.pixelSpacingX, pix.pixelSpacingY, DCMPix.originCorrected(accordingToOrientation: pix))
    }
    override func copy() -> Any {
        let copy = ROI(type, on: pix)
        (copy.rect, copy.locked, copy.imageOrigin, copy.pixelSpacingX, copy.pixelSpacingY) = (rect, locked, imageOrigin, pixelSpacingX, pixelSpacingY)
        copy.own = NSMutableArray(array: own.map { MyPoint(($0 as! MyPoint).point.x, ($0 as! MyPoint).point.y) })
        return copy
    }
    func valid() -> Bool { true }
    func recompute() {}
    func moveImageOrigin(by offset: NSPoint) { imageOrigin.x += offset.x; imageOrigin.y += offset.y }
    func setOriginAndSpacing(_ x: Float, _ y: Float, _ origin: NSPoint, _ notify: Bool, _ check: Bool) {
        func moved(_ p: NSPoint) -> NSPoint {
            NSPoint(x: (p.x * pixelSpacingX + imageOrigin.x - origin.x) / Double(x), y: (p.y * pixelSpacingY + imageOrigin.y - origin.y) / Double(y))
        }
        for case let point as MyPoint in own { point.point = moved(point.point) }
        rect.origin = moved(rect.origin)
        rect.size = NSSize(width: rect.width * pixelSpacingX / Double(x), height: rect.height * pixelSpacingY / Double(y))
        (pixelSpacingX, pixelSpacingY, imageOrigin) = (Double(x), Double(y), origin)
    }
}

class DCMView: NSObject {
    var curRoiList: NSMutableArray! = NSMutableArray(), curDCM: DCMPix!, horos_curROI: ROI!, horos_drawingROI = false, needsDisplay = false, curImage = 0
    func roiSet(_ roi: ROI!) { roi.curView = self }
    func stopROIEditingForce(_ force: Bool) {}
    /// As the view does for pictures of no series: each time a new list.
    func setIndex(_ index: Int) { curRoiList = NSMutableArray() }
}
/// The undo of a deletion, which tests/test-mpr-roi-deletion-undo.py runs.
@MainActor protocol ReconstructionROIPlane { var planeROIs: ReconstructionPlaneROIs { get } }
@MainActor final class ReconstructionROIDeletions {
    func recording(on view: DCMView, in window: Any, _ edit: () -> Void) { edit() }
}
final class CPRMPRDCMView: DCMView, ReconstructionROIPlane {
    let planeROIs = ReconstructionPlaneROIs()
    func detect2DPointInThisSlice() {}
}
final class CPRView: NSObject { func reformationView() -> DCMView! { nil } }
final class Viewer {}
enum MPRSourcePoint { static func remove(_ roi: ROI, from viewer: Viewer, phase: Int) {} }

@MainActor final class CPRController {
    var originalPix: DCMPix?, curMovieIndex: Int32 = 0, selected: DCMView?
    var _curMovieIndex: Int32 { curMovieIndex }
    let viewer2D: Viewer? = nil, mprView1: CPRMPRDCMView? = nil, mprView2: CPRMPRDCMView? = nil, mprView3: CPRMPRDCMView? = nil
    func add(toUndoQueue what: String) {}
    func selectedViewOnlyMPRView(_ only: Bool) -> Any? { selected }
    let roiDeletions = ReconstructionROIDeletions()
    func showSeriesPoints() {}
    @@DELETEALL@@
}

@MainActor final class CPRTransverseView: DCMView, ReconstructionROIPlane {
    let planeROIs = ReconstructionPlaneROIs(), window = CPRController(), _volumeData: CPRVolumeData? = CPRVolumeData(along: 0)
    private var shownSection: Section?, asked: CPRVolumeData?
    var cprController: CPRController? { window }
    @@PIECES@@

    /// The section goes to the picture `volume` once the view draws, or to none.
    func ask(_ volume: CPRVolumeData) { asked = volume }
    func _sendNewRequestIfNeeded() {
        guard let volume = asked else { return }
        asked = nil
        let previous = shownSection, staying = takeROIs(to: Section(volume, cutting: _volumeData))
        curDCM = DCMPix(volume)
        setIndex(0)
        showROIs(staying, from: previous)
    }
    func show(_ volume: CPRVolumeData) { ask(volume); _sendNewRequestIfNeeded() }
    func clear() { _ = takeROIs(to: nil); curDCM = nil; curRoiList = nil }
    func patient(_ p: NSPoint) -> N3Vector { shownSection!.plane.patient(shownSection!.grid.inPlane(SIMD2(p.x, p.y))) }
    /// Millimeters from the middle of the picture, where the vessel is.
    func fromMiddle(_ p: NSPoint) -> SIMD2<Double> {
        SIMD2(p.x - Double(curDCM.pwidth) / 2, p.y - Double(curDCM.pheight) / 2) * curDCM.pixelSpacingX
    }
}

@main @MainActor struct Probe {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL:", message); failed = true } }

    /// A section 30 mm along the path, with a ruler across the vessel and an oval in it.
    static func measured() -> (view: CPRTransverseView, ruler: ROI, oval: ROI) {
        let view = CPRTransverseView()
        view.show(CPRVolumeData(along: 30))
        let ruler = ROI(.tMesure, on: view.curDCM), oval = ROI(.tOval, on: view.curDCM)
        ruler.points = [MyPoint(185, 190), MyPoint(215, 212)]
        oval.rect = NSRect(x: 203, y: 198, width: 14, height: 11)
        view.curRoiList.addObjects(from: [ruler, oval])
        return (view, ruler, oval)
    }
    static func ends(_ roi: ROI) -> [NSPoint] { roi.own.map { ($0 as! MyPoint).point } }
    static func length(_ roi: ROI) -> Double { hypot(ends(roi)[0].x - ends(roi)[1].x, ends(roi)[0].y - ends(roi)[1].y) * roi.pixelSpacingX }
    static func area(_ roi: ROI) -> Double { .pi * roi.rect.width * roi.rect.height * roi.pixelSpacingX * roi.pixelSpacingY }

    static func main() {
        do {
            let (view, ruler, oval) = measured()
            let size = (length(ruler), area(oval)), places = (ends(ruler) + [oval.rect.origin]).map(view.fromMiddle)
            func asDrawn(_ when: String) {
                check(view.curRoiList.count == 2 && view.curRoiList.contains(ruler) && view.curRoiList.contains(oval), "\(when): \(view.curRoiList.count) of the two ROIs are on screen")
                check(abs(length(ruler) - size.0) < 1e-4 && oval.type == .tOval && abs(area(oval) - size.1) < 1e-4, "\(when): a ROI changed its size")
                for (now, then) in zip((ends(ruler) + [oval.rect.origin]).map(view.fromMiddle), places) {
                    check(simd_distance(now, then) < 1e-3, "\(when): a ROI is \(simd_distance(now, then)) mm away from its place")
                }
                let origin = DCMPix.originCorrected(accordingToOrientation: view.curDCM)
                check(abs(ruler.imageOrigin.x - origin.x) + abs(ruler.imageOrigin.y - origin.y) < 1e-6 && ruler.pix === view.curDCM, "\(when): a ROI has not the origin of its picture")
            }
            for step in 1...10 {
                view.show(CPRVolumeData(along: 30 + 0.3 * Double(step)))
                if step == 1 { asDrawn("0.3 mm away") } else {
                    check(view.curRoiList.count == 0, "\(0.3 * Double(step)) mm away \(view.curRoiList.count) ROIs of the section are on screen")
                }
            }
            for near in [30.4, 29.6, 30.0] {
                view.show(CPRVolumeData(along: near))
                asDrawn("back at \(near) mm")
                view.show(CPRVolumeData(along: 40))
                check(view.curRoiList.count == 0, "a ROI that came back at \(near) mm does not leave again")
            }
            view.show(CPRVolumeData(along: 30))
            // The view zoomed, made larger, and both as it was.
            for (pixels, spacing) in [(400, 0.05), (900, 0.05), (400, 0.1)] {
                view.show(CPRVolumeData(along: 30, size: pixels, spacing: spacing))
                asDrawn("in \(pixels) pixels of \(spacing) mm")
            }
            view.clear()
            view.show(CPRVolumeData(along: 30))
            asDrawn("after a path cut short")
            // Deleted, and the deletion undone (ReconstructionROIDeletion): here, and with the section away meanwhile.
            for away in [nil, 45.0] as [Double?] {
                let volume = ReconstructionPlaneROIs.Volume(of: view.window.originalPix, time: 0)
                let kept = view.planeROIs.state(of: [ruler, oval], on: view.shownPlane, volume: volume) { $0 } ?? []
                for roi in [ruler, oval] {
                    view.curRoiList.remove(roi)
                    view.planeROIs.remove(roi)
                    view.leftScreen(roi)
                }
                if let away { view.show(CPRVolumeData(along: away)) }
                for entry in kept { view.planeROIs.keep(entry, volume: volume) }
                view.showKeptROIs(of: volume)
                if away != nil {
                    check(view.curRoiList.count == 0, "a deletion undone puts the ROIs of a section on another")
                    view.show(CPRVolumeData(along: 30))
                }
                asDrawn("after a deletion undone")
            }
            // A rotation exported: it turns the section under the ROIs.
            let putBack = view.lendROICopies()
            for step in 1...8 { view.show(CPRVolumeData(along: 30, degrees: Double(step) * 45)) }
            view.ask(CPRVolumeData(along: 30))
            putBack()
            asDrawn("after a turn exported")
        }
        do {
            let (view, ruler, oval) = measured()
            let there = ends(ruler).map(view.patient) + [view.patient(oval.rect.origin)]
            for degrees in stride(from: 0.5, through: 60, by: 0.5) { view.show(CPRVolumeData(along: 30, degrees: degrees)) }
            let outline = ends(oval), middle = outline.reduce(NSPoint.zero) { NSPoint(x: $0.x + $1.x / 40, y: $0.y + $1.y / 40) }
            check(view.curRoiList.count == 2 && oval.type == .tCPolygon && outline.count == 40, "a turn of the path does not turn the oval")
            for (now, then) in zip(ends(ruler).map(view.patient) + [view.patient(middle)], there) {
                check(simd_distance(now, then) < 1e-3, "turned with the path a ROI is \(simd_distance(now, then)) mm away from what it was drawn on")
            }
        }
        do {
            let (view, ruler, oval) = measured()
            oval.locked = true
            view.show(CPRVolumeData(along: 45))
            view.window.selected = view
            view.window.roiDeleteAll(nil)
            view.show(CPRVolumeData(along: 30))
            check(!view.curRoiList.contains(ruler), "a ROI comes back after Delete All at another point of the path")
            check(view.curRoiList.contains(oval), "Delete All at another point of the path deletes a locked ROI")
        }
        do {
            let (view, _, _) = measured()
            view.show(CPRVolumeData(along: 45))
            view.window.curMovieIndex = 1
            view.show(CPRVolumeData(along: 30))
            check(view.curRoiList.count == 0, "a ROI drawn at one time of the series comes back at another")
        }
        exit(failed ? 1 : 0)
    }
}
'''

if not failures:
    with tempfile.TemporaryDirectory(prefix='cpr-section-rois-') as folder:
        folder = Path(folder)
        (folder / 'StandIns.swift').write_text(STANDINS.replace('@@PIECES@@', '\n    '.join(pieces)).replace(
            '@@DELETEALL@@', delete_all.replace('private dynamic ', '')), encoding='utf-8')
        for path in ('Horos/Sources/ReconstructionPlaneROIs.swift', 'Modules/IsiXImaging/Sources/ViewerReconstruction/PlaneMeasurementShelf.swift'):
            (folder / Path(path).name).write_text(re.sub(r'(?m)^import IsiX\w+\n', '', read(path)), encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-parse-as-library', '-o', folder / 'probe', *sorted(folder.glob('*.swift'))],
                               capture_output=True, text=True)
        if built.returncode:
            check(False, 'the probe does not compile:\n' + built.stderr[-3500:])
        else:
            ran = subprocess.run([folder / 'probe'], capture_output=True, text=True, timeout=60)
            check(ran.returncode == 0, ran.stdout + ran.stderr)

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: a ROI drawn on a section across the path leaves the screen with its section and comes back with it, in its place')
