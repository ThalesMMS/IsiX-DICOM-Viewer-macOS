#!/usr/bin/env python3
"""Exercise the viewer's missing contour generation and cleanup on synthetic planes.

The slice lists, pairing, insertion, removal, and physical volume calculation
are production code. The viewer double morphs axis-aligned squares linearly.
Where a structure splits, merges or moves away nothing is generated: the
statistics asked for hold the partial volume and the images left without a
contour, and the text of the ROI Volume window (ROIVolumeText) says so, where
it used to show zeros.

A brush can hold several separate regions: those of the brushes on the two
sides of a gap are paired each on its own, the regions and their union being
the production code over real masks, and every image between them gets one
brush with all of them.

A generated contour has the origin and the pixel size of its own image, which
is not the one shown: a paste on that image leaves it where it is.

A generated contour the user corrects stays when the generation runs again,
however it was corrected: the drag of the view (moved, rotated, resized), the
flip, the vertex a click adds or Delete removes and the brush filters are
production code too, over a double of the view. A contour only its label was
moved on, or that was moved without the user, is generated again, and so is a
brush the user tried to rotate, resize or flip: its pixels do not change.
"""
from pathlib import Path
import subprocess
import tempfile

import private_tmpdir  # noqa: F401

root = Path(__file__).resolve().parents[1]
app = root / 'Horos/Sources'
module = root / 'Modules/IsiXROI/Sources'


def block(file, marker, end='\n}\n'):
    source = (app / file).read_text()
    start = source.index(marker)
    return source[start:source.index(end, start) + len(end)]


driver = r'''
import AppKit

final class MyPoint: NSObject {
    var point: NSPoint
    var x: Float { Float(point.x) }
    var y: Float { Float(point.y) }
    init(point: NSPoint) { self.point = point }
    func isNear(to a: NSPoint, _ scale: Float, _ ratio: Float) -> Bool { hypot(a.x - point.x, a.y - point.y) < 1 }
}
enum ToolMode { case tPlain, tROI, tOval, tText, t2DPoint, tMesure, tArrow, tCPolygon, tOPolygon, tPencil, tDynAngle, tAxis, tTAGT }
let ROI_sleep = 0, ROI_selected = 2, ROI_selectedModify = 3
final class ROI: NSObject, NSCopying {
    static var empty: NSString { "" }
    var name: String?, pix: DCMPix?
    var _comments: NSString?
    var comments: String? { get { _comments as String? } set { _comments = newValue as NSString? } }
    var _type = ToolMode.tCPolygon, _locked = false, _hidden = false, _rect = NSRect.zero, isSpline = false
    var _points: NSMutableArray, _zPositions = NSMutableArray()
    var mode = ROI_sleep, selectedModifyPoint = -1, clickInTextBox = false, labelOffset = NSPoint.zero
    let backingScaleFactor: Float = 1, viewPixelRatio: Float = 1, view: View? = nil
    init(_ center: Float, _ name: String = "Twin") {
        _points = NSMutableArray(array: [(-10, 10), (10, 10), (10, 30), (-10, 30)].map {
            MyPoint(point: NSPoint(x: Double(center) + $0.0, y: $0.1))
        })
        self.name = name
    }
    // A brush of squares, by the left edge and the side of each, all from row 10 of the image.
    var mask = ROIBrushMask(), isUnlistedCopy = false
    // Those of the image shown, for which the viewer makes every ROI.
    var pixelSpacingX = 0.5, pixelSpacingY = 0.5, imageOrigin = DCMPix.originCorrected(accordingToOrientation: DCMPix(0))
    convenience init(squares: [(x: Int, side: Int)]) {
        self.init(0)
        _type = .tPlain
        let left = squares.map(\.x).min()!, right = squares.map { $0.x + $0.side }.max()!, height = squares.map(\.side).max()!
        mask.buffer = calloc((right - left) * height, 1)!.assumingMemoryBound(to: UInt8.self)
        (mask.width, mask.height, mask.upLeftX, mask.upLeftY) = (Int32(right - left), Int32(height), Int32(left), 10)
        (mask.downRightX, mask.downRightY) = (mask.upLeftX + mask.width - 1, mask.upLeftY + mask.height - 1)
        for square in squares {
            for y in 0..<square.side { for x in 0..<square.side { mask.buffer![y * (right - left) + square.x - left + x] = 255 } }
        }
    }
    func copy(with zone: NSZone? = nil) -> Any {
        let copy = ROI(squares: [(0, 1)])
        copy.name = name
        copy.mask = mask
        copy.mask.buffer = calloc(Int(mask.width * mask.height), 1)!.assumingMemoryBound(to: UInt8.self)
        memcpy(copy.mask.buffer!, mask.buffer!, Int(mask.width * mask.height))
        return copy
    }
    /// The squares of the mask, the largest first, in the image.
    var squares: [(x: Int, side: Int)] {
        let width = Int(mask.width)
        return BrushROIOperations.regions(of: mask.buffer, width: width, height: Int(mask.height)).map { region in
            let columns = region.map { $0 % width }, side = columns.max()! - columns.min()! + 1
            precondition(region.count == side * side && region.min()! / width + Int(mask.upLeftY) == 10, "a region is not whole")
            return (Int(mask.upLeftX) + columns.min()!, side)
        }
    }
    var textureBuffer: UnsafeMutablePointer<UInt8>! { mask.buffer }
    var textureWidth: Int32 { mask.width }
    var textureHeight: Int32 { mask.height }
    func undoCopy() -> ROI? { copy() as? ROI }
    func reduceTextureIfPossible() -> Bool { mask.reduceIfPossible().empty }
    func addMargin(toBuffer margin: Int32) { mask.addMargin(margin) }
    func merge(withTexture other: ROI!) { mask.merge(with: other.mask) }
    var type: ToolMode { _type }
    var locked: Bool { get { _locked } set { _locked = newValue } }
    var roImode: Int { get { mode } set { mode = newValue } }
    // The points of a brush are a contour made from its mask each time.
    var points: NSMutableArray! { _type == .tPlain ? NSMutableArray(array: corners.map { MyPoint(point: $0) }) : _points }
    var corners: [NSPoint] { _points.map { ($0 as! MyPoint).point } }
    var center: Float {
        get { Float(centroid().x) }
        set { move(NSPoint(x: Double(newValue - center), y: 0)) }
    }
    func move(_ o: NSPoint) { for case let p as MyPoint in _points { p.point.x += o.x; p.point.y += o.y } }
    // The transformations as pasting, resampling and a plane also use them.
    func roiMove(_ offset: NSPoint) { move(offset) }
    func rotate(_ angle: Float, _ center: NSPoint) { precondition(angle != 0); if _type != .tPlain { move(NSPoint(x: 1, y: 1)) } }
    func resize(_ factor: Float, _ center: NSPoint) { precondition(factor != 1); if _type != .tPlain { move(NSPoint(x: 2, y: 2)) } }
    func setTextBoxOffset(_ o: NSPoint) { labelOffset = o }
    func isValidForVolume() -> Bool { true }
    func splinePoints() -> NSMutableArray! {
        guard mask.buffer != nil, let (x, side) = squares.first else { return NSMutableArray(array: _points) }
        return NSMutableArray(array: [(x, 10), (x + side, 10), (x + side, 10 + side), (x, 10 + side)].map { MyPoint(point: NSPoint(x: $0.0, y: $0.1)) })
    }
    func splinePoints(_ scale: Float, correspondingSegmentArray: inout NSMutableArray?) -> NSMutableArray! { splinePoints() }
    static func point(_ list: NSArray, _ i: Int) -> MyPoint { list[i] as! MyPoint }
    func roiArea() -> Float { 4 }
    func centroid() -> CGPoint {
        CGPoint(x: corners.map(\.x).reduce(0, +) / Double(corners.count), y: corners.map(\.y).reduce(0, +) / Double(corners.count))
    }
    func valid() -> Bool { true }
    var measured = false
    func forgetStatistics() { measured = false }
    func postChange() {}
ROI_METHODS
}
final class DCMPix: NSObject {
    let pixelRatio = 1.0
    let originX = 0, originY = 0, spacingBetweenSlices = 5
    let originZ: Int, pixelSpacingX: Double, pixelSpacingY = 0.5
    init(_ i: Int) { originZ = 5 * i; pixelSpacingX = 0.5 + 0.25 * Double(i) }
    // Each image is moved inside its own plane too, as a tilted gantry leaves it.
    static func originCorrected(accordingToOrientation pix: DCMPix!) -> NSPoint { NSPoint(x: -120, y: -90 + 0.25 * Double(pix.originZ)) }
    func orientation(_ v: inout [Float]) { v[8] = 1 }
    func convertX(_ x: Float, pixY: Float, toDICOMCoords: inout [Float], pixelCenter: Bool) { fatalError() }
}
final class View {
    let curImage = 0
    // What the drag of the view reads.
    var horos_curRoiList: NSMutableArray?, horos_mouseDraggedForROIUndo = false, horos_resizeTotal = 1.0
    var horos_start = NSPoint.zero, horos_previous = NSPoint.zero, current = NSPoint(x: 6, y: 0)
    let horos_scaleValue: Float = 1, horos_rotation: Float = 0, horos_xFlipped = false, horos_yFlipped = false
    static let horos_static_deg2rad = Double.pi / 180
    struct Window { let backingScaleFactor = 1.0 }
    let window: Window? = Window(), curDCM: DCMPix? = DCMPix(0)
    func draggingAddToUndoQueue(_ what: String) {}
    func currentPoint(inView event: NSEvent!) -> NSPoint { current }
    func convert(fromNSView2GL p: NSPoint) -> NSPoint { p }
VIEW_DRAG
    func setIndex(_ index: Int) {}
    func roiSet(_ roi: ROI) {}
    func stopROIEditingForce(_ force: Bool) {}
}
typealias DCMView = View
let kRoi = "roi", HorosObjCExceptionKey = "exception"
func windowControllerOf(_ view: View) -> View? { view }
func asROI(_ object: Any) -> ROI { object as! ROI }
enum HorosObjCException {
    static func perform(_ body: () -> Void) throws { body() }
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}
func _N2LogExceptionImpl(_ e: NSException, _ stack: Bool, _ name: String) {}
final class ITKBrushROIFilter: @unchecked Sendable {
    func close(_ roi: ROI, withStructuringElementRadius r: Int32) { roi.move(NSPoint(x: 0, y: Double(r))) }
    func open(_ roi: ROI, withStructuringElementRadius r: Int32) { close(roi, withStructuringElementRadius: r) }
    func dilate(_ roi: ROI, withStructuringElementRadius r: Int32) { close(roi, withStructuringElementRadius: r) }
    func erode(_ roi: ROI, withStructuringElementRadius r: Int32) { close(roi, withStructuringElementRadius: r) }
}
extension Notification.Name {
    static let OsirixROIChange = Self("changeROI")
    static let OsirixAddROI = Self("addROI")
    static let OsirixRemoveROI = Self("removeROI")
}
@MainActor func postViewerNotification(_ name: Notification.Name, _ viewer: ViewerController, _ info: [String: Any]) {
    let index = (info["sliceNumber"] as! NSNumber).intValue
    let roi = info["ROI"] as! ROI
    precondition(name == .OsirixAddROI && roi.pix === viewer.images[index])
    precondition(viewer.rois(index).contains { $0 === roi })
    // A paste on the image, and a .roi file, move a ROI by what it has of another one.
    let pix = viewer.images[index]
    precondition(roi.imageOrigin == DCMPix.originCorrected(accordingToOrientation: pix) && (roi.pixelSpacingX, roi.pixelSpacingY) == (pix.pixelSpacingX, 0.5),
                 "the contour made on image \(index) has the pixels of another image")
    viewer.events.append(index)
}
@MainActor final class ViewerController {
    let images: [DCMPix], lists: NSMutableArray
    let horos_imageView: View? = View()
    let horos_curMovieIndex = 0, horos_maxMovieIndex = 1, horos_roiLock: NSLock? = NSLock()
    var events: [Int] = []
    var sessionGraph: ViewerController { self }
    var preferences: Bool { false }
    init(_ planes: [[ROI]]) {
        images = planes.indices.map(DCMPix.init)
        lists = NSMutableArray(array: planes.map { NSMutableArray(array: $0) })
    }
    func horos_pixList(at movie: Int) -> NSArray? { images as NSArray }
    func horos_roiList(at movie: Int) -> NSMutableArray? { lists }
    func saveROI(_ movie: Int) {}
    func add(toUndoQueue: String) {}
    func roiDeleteGeneratedROIs(forName name: String?) { _ = ViewerROIEdits.deleteGenerated(named: name, in: self) }
    func roiMorphingBetween(_ a: ROI, and b: ROI, ratio: Float) -> ROI? {
        // As the application, a brush is morphed by its largest region.
        if let from = a.mask.buffer.flatMap({ _ in a.squares.first }), let to = b.mask.buffer.flatMap({ _ in b.squares.first }) {
            func between(_ p: Int, _ q: Int) -> Int { p + Int((Float(q - p) * ratio).rounded()) }
            return ROI(squares: [(between(from.x, to.x), between(from.side, to.side))])
        }
        return ROI(a.center + (b.center - a.center) * ratio)
    }
    func rois(_ index: Int) -> [ROI] { ViewerROISlices(self, movie: 0)!.rois(at: index) }
    func generate(_ source: ROI, volume: Float? = nil, keep: Bool = true) -> [ROI] {
        events.removeAll()
        var made: [ROI] = []
        let m = ViewerROIVolume.measure(source, in: self, surface: false, values: false,
                                       generateMissingROIs: true, keepsGenerated: keep, generated: { made.append($0) })
        if let volume { precondition(m.failure == nil && m.volume == volume) }
        precondition(events.count == made.count)
        return made
    }
}
''' + block('ViewerWindowLevel.swift', 'func viewerIsEqualToString(') + block(
    'ViewerController+ROIState.swift', '@MainActor struct ViewerROISlices {'
) + '@MainActor enum ViewerROIEdits {\n' + ''.join(
    block('ViewerController+ROI.swift', '    static func ' + method, '\n    }\n')
    for method in ('post(', 'remove(', 'deleteGenerated(')
) + '}\n' + block('ViewerBrushROIs.swift', 'private struct ViewerBrushFiltering') + '@MainActor enum ViewerBrushROIs {\n' + block(
    'ViewerBrushROIs.swift', '    static func applyMorphology(', '\n    }\n'
) + block('ViewerBrushROIs.swift', '    static func regions(of', '\n    }\n') + '}\n'
driver = driver.replace('ROI_METHODS', ''.join(
    block('ROI+Interaction.swift', marker, '\n    }\n').replace('@objc ', '')
    for marker in ('    final func editByHand(', '    private func becomePolygon(', '    public func flipVertically(',
                   '    public func addPointUnderMouse(', '    @objc public func deleteSelectedPoint(')
) + block('ROI+Brush.swift', '    final func takePixels(', '\n    }\n')).replace('VIEW_DRAG', block('DCMView+MouseDragging.swift', '    public dynamic func mouseDragged(forROIs', '\n    }\n').replace('public dynamic ', ''))

measure = (app / 'ViewerROIVolume.swift').read_text()
driver += measure[measure.index('@MainActor enum ViewerROIVolume {'):measure.index('    static func contour(')]
driver = driver.replace('import AppKit\n', 'import AppKit\n' + block('ROIVolumeController.swift', 'struct ROIVolumeText {'), 1)
driver += r'''
    static func contour(of: ROI, on: DCMPix) -> [ROIVolumeJob.Point] { fatalError() }
    static func statistics(of: [(roi: ROI, pix: DCMPix)], volume: Double, preferences: Bool) -> [String: Any] {
        ["volume": NSNumber(value: volume), "mean": 7, "dev": 1.5, "total": 70, "min": 3, "max": 9]
    }
}
for left in [[20, 70], [70, 20]] {
    for right in [[20, 70], [70, 20]] {
        let a = left.map { ROI(Float($0)) }, b = right.map { ROI(Float($0)) }
        let viewer = ViewerController([a, [], b])
        let made = viewer.generate(a[0], volume: 8)
        precondition(made.map(\.center).sorted() == [20, 70] && viewer.events == [1, 1])
        precondition(viewer.rois(0) == a && viewer.rois(2) == b)
        precondition(viewer.generate(a[0], volume: 8).isEmpty)
        let retained = made[0]
        retained.locked = true
        let replacement = viewer.generate(a[0], volume: 8, keep: false)
        precondition(replacement.count == 1 && replacement[0].center == made[1].center)
        precondition(viewer.rois(1).contains { $0 === retained } && retained.locked)
    }
}
let a = (0..<9).map { ROI(20, "Square-\($0)") }
let b = (0..<9).map { ROI(28, "Square-\($0)") }
let viewer = ViewerController([a, [], b])
let nine = a.map { viewer.generate($0, volume: 4)[0] }
let protected = nine[0]
protected.locked = true
precondition(viewer.generate(a[0], volume: 4, keep: false).isEmpty)
precondition(viewer.rois(1) == nine && protected.locked && protected.center == 24)
precondition(ViewerROIEdits.deleteGenerated(named: nil, in: viewer) == 8)
precondition(viewer.rois(1) == [protected] && protected.locked && protected.center == 24)
precondition(viewer.rois(0) == a && viewer.rois(2) == b)
// A protected contour that moved away from its anchors still fills the plane.
protected.center = 90
precondition(viewer.generate(a[0], volume: 4, keep: false).isEmpty)
precondition(viewer.rois(1) == [protected] && protected.locked && protected.center == 90)
protected.locked = false
precondition(ViewerROIEdits.deleteGenerated(named: protected.name, in: viewer) == 1)

let first = ROI(20)
let longGap = ViewerController([[first], [], [], [], [ROI(28)]])
precondition(longGap.generate(first, volume: 8).map(\.center) == [22, 24, 26])
precondition(longGap.events == [1, 2, 3])
for ends in [[ROI(70)], [ROI(40)], [ROI(9), ROI(31)]] {
    precondition(ViewerController([[first], [], ends]).generate(first).isEmpty)
    precondition(ViewerController([ends, [], [first]]).generate(first).isEmpty)
}
let partial = ViewerController([[first, ROI(70)], [], [ROI(20), ROI(120)]])
precondition(partial.generate(first).map(\.center) == [20])

// Two regions in each brush, moving and growing apart: one brush with both on every image between.
@MainActor func brushes(_ first: [(x: Int, side: Int)], _ last: [(x: Int, side: Int)]) -> [[[Int]]] {
    let source = ROI(squares: first), end = ROI(squares: last)
    let viewer = ViewerController([[source], [], [], [], [end]])
    let made = viewer.generate(source)
    precondition(made.count == 3 && viewer.events == [1, 2, 3] && (1...3).allSatisfy { viewer.rois($0) == [made[$0 - 1]] })
    precondition(source.squares.count == first.count && end.squares.count == last.count, "a source brush changes")
    precondition(viewer.generate(source).isEmpty, "what was generated is generated again")
    return made.map { $0.squares.map { [$0.x, $0.side] } }
}
precondition(brushes([(10, 20), (100, 12)], [(14, 20), (104, 12)]) == [[[11, 20], [101, 12]], [[12, 20], [102, 12]], [[13, 20], [103, 12]]])
// The largest region changes side.
precondition(brushes([(10, 20), (100, 12)], [(10, 12), (100, 20)]) == [[[10, 18], [100, 14]], [[10, 16], [100, 16]], [[100, 18], [10, 14]]])
precondition(brushes([(10, 20)], [(14, 20)]) == [[[11, 20]], [[12, 20]], [[13, 20]]])
// An image with a brush is left as it is drawn.
let whole = ROI(squares: [(10, 20), (100, 12)])
precondition(ViewerController([[whole], [ROI(squares: [(10, 20)])], [ROI(squares: [(10, 20), (100, 12)])]]).generate(whole).isEmpty)

// What the user does to a generated contour: it stays as it was left when the
// generation runs again, and Delete Generated ROIs leaves it alone. The other
// generated contours are made again.
@MainActor func afterEdit(_ edit: (ROI, View) -> Void) -> (kept: Bool, comments: String?) {
    let source = ROI(20), viewer = ViewerController([[source], [], [], [ROI(26)]])
    let made = viewer.generate(source), edited = made[0], before = edited.corners
    precondition(made.count == 2 && made.allSatisfy { $0.comments == "morphing generated" })
    let view = viewer.horos_imageView!
    edited.mode = ROI_selected
    view.horos_curRoiList = viewer.lists[1] as? NSMutableArray
    edit(edited, view)
    let after = edited.corners
    _ = viewer.generate(source, keep: false)
    let kept = viewer.rois(1)[0] === edited
    precondition(viewer.rois(1).count == 1 && viewer.rois(2).count == 1 && viewer.rois(2)[0] !== made[1])
    precondition(edited.corners == after && (!kept || after != before))
    precondition(ViewerROIEdits.deleteGenerated(named: "Twin", in: viewer) == (kept ? 1 : 2))
    return (kept, edited.comments)
}
@MainActor func drag(_ view: View, _ flags: NSEvent.ModifierFlags = []) {
    let event = NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    precondition(view.mouseDragged(forROIs: event))
}
@MainActor func filter(_ roi: ROI, _ action: String) {
    roi._type = .tPlain
    ViewerBrushROIs.applyMorphology([roi], action: action, radius: 2, sendNotification: true, in: ViewerController([]))
}
let edits: [(String, (ROI, View) -> Void)] = [
    ("dragged", { drag($1) }),
    ("resized", { drag($1, .command) }),
    ("rotated", { drag($1, [.command, .option]) }),
    ("flipped vertically", { roi, _ in roi._points.removeObject(at: 0); roi.flipVertically(true) }),
    ("flipped horizontally", { roi, _ in roi._points.removeObject(at: 0); roi.flipVertically(false) }),
    ("given a vertex", { roi, _ in
        roi.measured = true
        roi.addPointUnderMouse(NSPoint(x: Double(roi.center), y: 10), scale: 1)
        precondition(roi._points.count == 5 && !roi.measured, "the label keeps the statistics from before the vertex")
    }),
    ("deprived of a vertex", { roi, _ in
        (roi.mode, roi.selectedModifyPoint, roi.measured) = (ROI_selectedModify, 2, true)
        _ = roi.deleteSelectedPoint()
        precondition(roi._points.count == 3 && !roi.measured, "the label keeps the statistics of the deleted vertex")
    }),
    ("eroded", { roi, _ in filter(roi, "erode") }),
    ("dilated", { roi, _ in filter(roi, "dilate") }),
]
for (name, edit) in edits {
    let result = afterEdit(edit)
    precondition(result.kept && result.comments == "", "the contour \(name) is lost")
}
let untouched: [(String, (ROI, View) -> Void)] = [
    ("untouched", { _, _ in }),
    ("with its label moved", { $0.clickInTextBox = true; drag($1); precondition($0.labelOffset.x == 6) }),
    ("moved by a paste or a resampling", { roi, _ in roi.roiMove(NSPoint(x: 1, y: 1)); roi.rotate(3, .zero); roi.resize(2, .zero) }),
    ("of a brush, which is not turned, resized or flipped,", { roi, view in
        let before = roi.corners
        roi._type = .tPlain
        drag(view, .command)
        drag(view, [.command, .option])
        roi.flipVertically(true)
        precondition(roi.corners == before)
    }),
    ("clicked next to a vertex", { roi, _ in roi.addPointUnderMouse(roi.corners[0], scale: 1); precondition(roi._points.count == 4) }),
]
for (name, edit) in untouched {
    let result = afterEdit(edit)
    precondition(!result.kept && result.comments == "morphing generated", "the contour \(name) is no longer generated")
}
// A locked contour is not edited: it stays generated for when it is unlocked.
let shut = ROI(20), dragged = View()
(shut.comments, shut.locked, shut.mode) = ("morphing generated", true, ROI_selected)
dragged.horos_curRoiList = [shut]
drag(dragged, .command)
shut.flipVertically(true)
// Nor does a click on its outline add a vertex to it, whatever its kind.
for kind in [ToolMode.tCPolygon, .tOPolygon, .tPencil] {
    shut._type = kind
    for x in [14, 20, 26] { shut.addPointUnderMouse(NSPoint(x: x, y: 10), scale: 1) }
    precondition(shut._points.count == 4, "a click on a locked outline adds a vertex")
}
precondition(shut.comments == "morphing generated")
// In a picture shown very reduced, a click beside none of its segments adds no
// vertex to an outline, and one on a segment still does.
for kind in [ToolMode.tCPolygon, .tOPolygon, .tPencil] {
    let reduced = ROI(20)
    reduced._type = kind
    reduced.addPointUnderMouse(NSPoint(x: 90, y: 110), scale: 0.04)
    precondition(reduced._points.count == 4, "a click beyond every segment of an outline adds a vertex")
    reduced.addPointUnderMouse(NSPoint(x: 20, y: 10), scale: 0.04)
    precondition(reduced._points.count == 5, "a click on a reduced outline adds no vertex")
}

// The statistics of a structure with a gap that cannot be filled, and what the window tells.
@MainActor func measured(_ planes: [[ROI]]) -> [String: Any] {
    let m = ViewerROIVolume.measure(planes.joined().first, in: ViewerController(planes), surface: false, values: true,
                                    generateMissingROIs: true, keepsGenerated: true, generated: { _ in })
    precondition(m.failure == nil && m.statistics?["volume"] as? Float == m.volume)
    return m.statistics!
}
@MainActor func told(_ planes: [[ROI]]) -> ROIVolumeText { ROIVolumeText(name: "Twin", data: measured(planes)) { $0 + 1 } }
let one = { [ROI(40)] }, two = { [ROI(32), ROI(48)] }, away = { [ROI(90)] }
for (planes, volume, missing) in [([one(), one(), one(), [], two(), two(), two()], Float(12), [3]),
                                  ([two(), two(), two(), [], [], one(), one(), one()], 12, [3, 4]),
                                  ([one(), one(), [], away(), away()], 4, [2])] {
    let data = measured(planes)
    precondition(data["volume"] as? Float == volume && data["missingImages"] as? [Int] == missing && data["mean"] == nil)
}
let split = told([one(), one(), one(), [], two(), two(), two()])
precondition(split.volume == "Volume : 12.0000 cm³ (partial)")
precondition(split.all == "Twin\rVolume : 12.0000 cm³ (partial)\rImages without a contour, left out of the volume: 4"
             + "\rNot available with these gaps: Mean, SDev, Total, Min, Max")
// Without a gap, or with one that is filled, the text is the one it was.
for planes in [[one(), one(), one()], [one(), [], one()]] {
    let whole = told(planes)
    precondition(whole.volume == "Volume : 4.0000 cm³")
    precondition(whole.all == "Twin\rVolume : 4.0000 cm³\rMean: 7.0000 SDev: 1.5000 Total: 70.0000\rMin: 3.0000 Max: 9.0000 ")
}
// A measure that never came is no zero either.
precondition(ROIVolumeText(name: nil, data: [:]) { $0 }.all == "Not possible to compute a volume!")
print("PASS: paired components, 8 cm³, actual slices, ambiguous gaps, partial planes, locked regeneration/cleanup, "
      + "\(edits.count) edits by hand kept and \(untouched.count) contours made again, and the partial volume told where a gap stays")
'''

with tempfile.TemporaryDirectory(prefix='roi-missing-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(driver)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', module / 'MeasuredValueFormat.swift',
                    module / 'ROIMissingGeneration.swift', module / 'ROIVolumeJob.swift',
                    module / 'ROIValueStatistics.swift', module / 'BrushROIOperations.swift', module / 'ROIBrushMask.swift',
                    module / 'ROIBrushConversion.swift',
                    module / 'ROIOutlineInsertion.swift', module / 'ROIPlanarGeometry.swift', app / 'VRMeasurementGeometry.swift',
                    app / 'ROILineGeometry.swift', app / 'ROIIntersliceGeometry.swift',
                    app / 'ROIVolumeGeometry.swift', work / 'main.swift', '-o', work / 'test'], check=True)
    result = subprocess.run([work / 'test'], stderr=subprocess.PIPE, text=True)
    if result.returncode:
        raise SystemExit(result.stderr)
