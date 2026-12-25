#!/usr/bin/env python3
"""The brush ROIs the 2D viewer makes from other ROIs and from masks.

ViewerBrushROIs.swift and the brushes ViewerROICreation makes from a mask are
compiled as they are over doubles of the viewer, its images and its ROIs, with
the real mask arithmetic of IsiXROI. On images that are sagittal, coronal,
oblique and axial it is checked that:

* a brush keeps the origin of its image as the ROIs drawn on it have it, taken
  along the rows and the columns: a paste or a file read on the same image
  moves a ROI by the difference of the two origins, so it does not move. The
  brushes made from a mask of the whole series have the origin of their own
  image each, and so do the brushes and the polygons -convertBrushPolygon:
  puts on images the viewer does not show, and each of these ROIs is of the
  image whose list it is in. No source gives a ROI the first two
  patient coordinates instead;
* the ROI a brush is made from is left as it was, locked or not, and no ROI is
  told as removed for it;
* -convertBrushPolygon: replaces the ROIs chosen and keeps those locked, and
  says how many it kept;
* it makes a polygon of each region of a brush, of the area, the name, the
  comments and the colour the brush had, even where a region touches the edge
  of the mask; a brush of one region becomes what the plug-ins' conversion
  answers; and the holes of a brush are filled only when the user agrees;
* a brush filter leaves the locked brushes as they are and says how many: before
  its sheet opens when the brush selected is locked, and once it ran on the others
  when it is for all of one name;
* the brush that stays after a merge has the statistics of the union to compute
  and is told as changed;
* the merge of the selected brushes records the ROIs as they were, once, for undo,
  and nothing when there are not two, or when the caller has recorded them;
* a brush whose mask is painted up to its edge, on every side or on one,
  becomes a closed polygon of its area, one with a margin the polygon it always
  became, and a brush with a region that has no contour stays;
* the points of such a brush, which exports and plug-ins read, and its contour in
  the surface of a ROI volume are closed and around all its pixels; those of a
  brush with a margin are the ones traced on its mask.

The contour of a mask is VTK's in the application: here the largest region is
outlined along the edges of its pixels.

    python3 tests/test-brush-roi-conversions.py
"""
from pathlib import Path
import re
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


def block(name, marker, end='\n}\n'):
    source = (SOURCES / name).read_text(encoding='utf-8')
    start = source.index(marker)
    return source[start:source.index(end, start) + len(end)]


DOUBLES = r"""
import AppKit
import IsiXROI

enum ToolMode { case tPlain, tROI, tOval, tText, tCPolygon, tOPolygon, tPencil, t2DPoint }
let ROI_sleep = 0, ROI_selected = 2
struct RGBColor: Equatable { var red: UInt16 = 0, green: UInt16 = 0, blue: UInt16 = 0 }
extension Notification.Name {
    static let OsirixROIChange = Notification.Name("roiChange")
    static let OsirixRemoveROI = Notification.Name("removeROI")
}
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}

final class MyPoint: NSObject {
    private(set) var point: NSPoint
    init(point: NSPoint) { self.point = point }
    var x: Float { Float(point.x) }
    var y: Float { Float(point.y) }
    func move(_ x: Float, _ y: Float) { point.x += CGFloat(x); point.y += CGFloat(y) }
}

final class DCMPix: NSObject {
    let origin: SIMD3<Double>, row: SIMD3<Double>, column: SIMD3<Double>
    var pixelSpacingX = 0.5, pixelSpacingY = 0.5
    let pwidth = 64, pheight = 64
    init(_ origin: SIMD3<Double>, _ row: SIMD3<Double>, _ column: SIMD3<Double>) {
        self.origin = origin; self.row = row; self.column = column
    }
    var originX: Double { origin.x }
    var originY: Double { origin.y }
    static func originCorrected(accordingToOrientation pix: DCMPix!) -> NSPoint {
        pix.map { NSPoint(x: ($0.origin * $0.row).sum(), y: ($0.origin * $0.column).sum()) } ?? .zero
    }
    /// The pixel itself, for the contour of a ROI volume.
    func convertX(_ x: Float, pixY y: Float, toDICOMCoords location: UnsafeMutablePointer<Float>, pixelCenter: Bool) {
        (location[0], location[1], location[2]) = (x, y, 0)
    }
    /// The box of the outline, filled where a pixel's centre is inside it.
    static func mapFromPolygonROI(_ roi: ROI, size: inout NSSize, origin: inout NSPoint) -> UnsafeMutablePointer<UInt8>? {
        let points = roi.outline
        guard points.count > 2 else { return nil }
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        let box = path.boundingBox.integral.insetBy(dx: -2, dy: -2)
        size = box.size
        origin = box.origin
        let map = calloc(Int(box.width) * Int(box.height), 1)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<Int(box.height) {
            for x in 0..<Int(box.width) where path.contains(CGPoint(x: box.minX + CGFloat(x) + 0.5, y: box.minY + CGFloat(y) + 0.5), using: .evenOdd) {
                map[y * Int(box.width) + x] = 0xFF
            }
        }
        return map
    }
}

/// A ROI: its mask is the module's; as in the application, an oval makes its
/// points from its rectangle, and a locked ROI takes no points.
final class ROI: NSObject, NSCopying {
    var type: ToolMode, rect = NSRect.zero, name: String?, comments: String? = "", locked = false, roImode = ROI_sleep
    var isUnlistedCopy = false, curView: DCMView?, pix: DCMPix?, mask = ROIBrushMask()
    var pixelSpacingX = 0.5, pixelSpacingY = 0.5, imageOrigin = NSPoint.zero
    private(set) var rgbcolor = RGBColor()
    private var stored: [NSPoint] = []

    init(_ type: ToolMode, _ name: String, _ outline: [NSPoint] = [], rect: NSRect = .zero) {
        self.type = type; self.name = name; stored = outline; self.rect = rect
    }
    init!(texture: UnsafeMutablePointer<UInt8>!, textWidth: Int32, textHeight: Int32, textName: String!,
          positionX: Int32, positionY: Int32, spacingX: Float, spacingY: Float, imageOrigin: NSPoint) {
        type = .tPlain
        name = textName
        self.imageOrigin = imageOrigin
        (pixelSpacingX, pixelSpacingY) = (Double(spacingX), Double(spacingY))
        let bytes = malloc(Int(textWidth * textHeight))!.assumingMemoryBound(to: UInt8.self)
        memcpy(bytes, texture, Int(textWidth * textHeight))
        (mask.buffer, mask.width, mask.height, mask.upLeftX, mask.upLeftY) = (bytes, textWidth, textHeight, positionX, positionY)
        (mask.downRightX, mask.downRightY) = (positionX + textWidth - 1, positionY + textHeight - 1)
        super.init()
        reduceTextureIfPossible()
    }
    /// The names of the ROIs told as removed when they went, as the application tells those not marked as copies.
    static var toldRemoved: [String?] = []
    deinit {
        if !isUnlistedCopy { ROI.toldRemoved.append(name) }
        free(mask.buffer)
    }

    var outline: [NSPoint] { (points as! [MyPoint]).map(\.point) }
    var points: NSMutableArray! {
        get {
            let oval = { ROIPlanarGeometry.outline(ofOval: self.rect, resolution: 200) }
            return NSMutableArray(array: (type == .tOval ? oval() : stored).map { MyPoint(point: $0) })
        }
        set { if !locked, type != .tOval { stored = (newValue as! [MyPoint]).map(\.point) } }
    }
    func copy(with zone: NSZone? = nil) -> Any {
        let copy = ROI(type, name ?? "", stored, rect: rect)
        (copy.comments, copy.locked, copy.imageOrigin, copy.rgbcolor, copy.mask) = (comments, locked, imageOrigin, rgbcolor, mask)
        if let bytes = mask.buffer {
            let count = Int(mask.width * mask.height)
            copy.mask.buffer = malloc(count)!.assumingMemoryBound(to: UInt8.self)
            memcpy(copy.mask.buffer!, bytes, count)
        }
        return copy
    }
    func undoCopy() -> ROI? { copy() as? ROI }
    func setColor(_ color: RGBColor, globally: Bool) { rgbcolor = color; precondition(!globally, "the colour of the next ROIs changes") }

    var textureBuffer: UnsafeMutablePointer<UInt8>! { mask.buffer }
    var textureWidth: Int32 { mask.width }
    var textureHeight: Int32 { mask.height }
    var textureUpLeftCornerX: Int32 { mask.upLeftX }
    var textureUpLeftCornerY: Int32 { mask.upLeftY }
    @discardableResult func reduceTextureIfPossible() -> Bool { mask.reduceIfPossible().empty }
    func addMargin(toBuffer margin: Int32) { mask.addMargin(margin) }
    // What the application's merge(withTexture:) reads and tells.
    var measured = false
    func textureBufferHasChanged() {}
    func recompute() { measured = false }
MERGE
    func editByHand() {}
    // What pointsValue() of ROI+Geometry.swift reads.
    static let circleResolution = 200
    var _type: ToolMode { type }
    var _rect: NSRect { rect }
    var _points: NSMutableArray { NSMutableArray(array: stored.map { MyPoint(point: $0) }) }
    static func myPoints(_ points: [CGPoint]) -> NSMutableArray { NSMutableArray(array: points.map { MyPoint(point: $0) }) }
    func splinePoints() -> NSMutableArray! { points }
    static func pointBetweenPoint(_ a: NSPoint, and b: NSPoint, ratio: Float) -> NSPoint { ROIPlanarGeometry.point(between: a, and: b, ratio: ratio) }
}

struct ITKBrushROIFilter: Sendable {
    func close(_ roi: ROI, withStructuringElementRadius r: Int32) {}
    func open(_ roi: ROI, withStructuringElementRadius r: Int32) {}
    func dilate(_ roi: ROI, withStructuringElementRadius r: Int32) {}
    func erode(_ roi: ROI, withStructuringElementRadius r: Int32) {}
}
final class WaitRendering {
    init?(_ text: String) {}
    func showWindow(_ sender: Any?) {}
    func close() {}
}
enum ViewerSender { static func tag(_ sender: Any?) -> Int { sender as? Int ?? 0 } }
enum ITKSegmentation3D {
    /// How many more contours are found.
    static var found = Int.max
    static func extractContour(_ map: UnsafeMutablePointer<UInt8>?, width: Int, height: Int) -> NSMutableArray! {
        extractContour(map, width: width, height: height, numPoints: 100)
    }
    static func extractContour(_ map: UnsafeMutablePointer<UInt8>?, width: Int, height: Int, numPoints: Int, largestRegion: Bool) -> NSMutableArray! {
        // The brushes given here are of one region.
        extractContour(map, width: width, height: height, numPoints: numPoints)
    }
    static func extractContour(_ map: UnsafeMutablePointer<UInt8>?, width: Int, height: Int, numPoints: Int) -> NSMutableArray! {
        if found == 0 { return [] }
        found -= 1
        guard let region = BrushROIOperations.regions(of: map, width: width, height: height).first else { return [] }
        let pixels = Set(region), side = width + 1
        var next: [Int: Int] = [:]
        for pixel in region {
            let x = pixel % width, y = pixel / width, corner = y * side + x
            if y == 0 || !pixels.contains(pixel - width) { next[corner] = corner + 1 }
            if x == width - 1 || !pixels.contains(pixel + 1) { next[corner + 1] = corner + side + 1 }
            if y == height - 1 || !pixels.contains(pixel + width) { next[corner + side + 1] = corner + side }
            if x == 0 || !pixels.contains(pixel - 1) { next[corner + side] = corner }
            // The application's contour is open there.
            precondition(x > 0 && y > 0 && x < width - 1 && y < height - 1, "a region touches the edge of its mask")
        }
        let first = region.min()!, start = first / width * side + first % width
        var outline = [start]
        while let corner = next[outline.last!], corner != start { outline.append(corner) }
        return NSMutableArray(array: outline.map { MyPoint(point: NSPoint(x: $0 % side, y: $0 / side)) })
    }
}

@MainActor final class DCMView: NSObject {
    var curImage: Int16 = 0, curDCM: DCMPix?
    func roiSet(_ roi: ROI) { roi.curView = self }
    func stopROIEditingForce(_ force: Bool) {}
    func setIndex(_ index: Int16) {}
}

@MainActor final class ViewerController: NSObject {
    let images: NSMutableArray, lists: NSMutableArray
    let horos_curMovieIndex: Int16 = 0, horos_maxMovieIndex: Int16 = 1
    let horos_imageView: DCMView? = DCMView(), horos_roiLock: NSRecursiveLock? = nil
    let horos_brushROIFilterOptionsWindow: NSWindow? = nil, horos_structuringElementRadiusSlider: NSSlider? = nil
    let horos_brushROIFilterOptionsAllWithSameName: NSButton? = NSButton(checkboxWithTitle: "", target: nil, action: nil), window: NSWindow? = nil
    var horos_morphoFunction: String?
    /// What the "apply to" window answers.
    var chosen: [ROI] = []
    var undoSteps = 0

    init(_ pixes: [DCMPix]) {
        images = NSMutableArray(array: pixes)
        lists = NSMutableArray(array: pixes.map { _ in NSMutableArray() })
        horos_imageView?.curDCM = pixes[0]
    }
    func horos_pixList(at movie: Int) -> NSMutableArray? { images }
    func horos_roiList(at movie: Int) -> NSMutableArray? { lists }
    func pixList() -> NSMutableArray! { images }
    func rois(_ image: Int) -> [ROI] { lists[image] as! [ROI] }
    func add(_ roi: ROI, to image: Int = 0) { (lists[image] as! NSMutableArray).add(roi) }
    /// The first image as the last undo step has it: copies, as the application records them.
    var undone: [ROI] = []
    func add(toUndoQueue kind: String) {
        undoSteps += 1
        undone = rois(0).compactMap { $0.undoCopy() }
    }
    func selectedROIs() -> NSMutableArray! { NSMutableArray(array: selected) }
    func mergeBrushROI(_ sender: Any!, rois: [Any]!, roiList: NSMutableArray!) { ViewerBrushROIs.merge(rois ?? []) { roiList.remove($0) } }
    func saveROI(_ movie: Int) {}
    func horosLoadViewerPanels() {}
    var selected: [ROI] = []
    func selectedROI() -> ROI? { selected.first }
    func rois(withName name: String?, in4D: Bool) -> NSArray? { (lists as! [[ROI]]).joined().filter { $0.name == name } as NSArray }
    func roiApplyWindow(_ sender: Any?) -> NSArray! { chosen as NSArray }
    /// The comments of the ROIs each filter ran on.
    var filtered: [[String?]] = []
    func applyMorphology(_ rois: [Any]!, action: String!, radius: Int, sendNotification: Bool) { filtered.append((rois as! [ROI]).map(\.comments)) }
    /// As the application, for the image shown.
    func horosMakeROI(_ type: ToolMode) -> ROI! {
        let made = ROI(type, ""), shown = horos_imageView!.curDCM!
        (made.pixelSpacingX, made.pixelSpacingY) = (shown.pixelSpacingX, shown.pixelSpacingY)
        made.imageOrigin = DCMPix.originCorrected(accordingToOrientation: shown)
        return made
    }
    func imageIndexOfROI(_ roi: ROI!) -> Int32 { ViewerBrushROIs.imageIndex(of: roi, in: self) }
    func convertPolygonROItoBrush(_ roi: ROI!) -> ROI! { ViewerBrushROIs.brush(from: roi, in: self) }
    func convertBrushROItoPolygon(_ roi: ROI!, numPoints: Int32) -> ROI! { ViewerBrushROIs.polygon(from: roi, numPoints: numPoints, in: self) }
}
extension NSWindow { func orderOutAndEndSheet() {} }

@MainActor enum ViewerROIEdits {
    static var told: [(name: Notification.Name, roi: ROI?)] = []
    static func post(_ name: Notification.Name, _ roi: Any?) { told.append((name, roi as? ROI)) }
}
@MainActor enum ViewerROIInterchange {
    static func myPoints(_ points: [NSPoint]) -> NSMutableArray { NSMutableArray(array: points.map { MyPoint(point: $0) }) }
}
/// The alerts shown, and what the next one answers.
let HorosAlertDefaultResponse = 1
@MainActor enum HorosAlertPanel {
    static var shown: [String] = [], answer = HorosAlertDefaultResponse
    @discardableResult
    static func runCritical(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        shown.append(message ?? "")
        return answer
    }
    @discardableResult
    static func runInformational(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        runCritical(title: title, message: message, defaultButton: defaultButton, alternateButton: alternateButton, otherButton: otherButton)
    }
}
"""

# The application's own: it adds the masks and forgets what was measured on the former one.
MERGE = block('ROI+Brush.swift', '    public func merge(withTexture', '\n    }\n').replace('_type', 'type')

DRIVER = r"""
import AppKit
import IsiXROI

var failures = 0
func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { print("FAIL: " + message()); failures += 1 } }
let square = [NSPoint(x: 10, y: 10), NSPoint(x: 30, y: 10), NSPoint(x: 30, y: 30), NSPoint(x: 10, y: 30)]

@MainActor func origins() {
    let X = SIMD3<Double>(1, 0, 0), Y = SIMD3<Double>(0, 1, 0), Z = SIMD3<Double>(0, 0, 1)
    let half = 0.5.squareRoot()
    for (label, row, column) in [("axial", X, Y), ("sagittal", Y, -Z), ("coronal", X, -Z), ("oblique", X, half * (Y - Z))] {
        // The second image is moved inside its own plane too, as a tilted gantry leaves it.
        let images = [DCMPix(SIMD3(-40, -120, 130), row, column), DCMPix(SIMD3(-39, -118, 133), row, column)]
        let viewer = ViewerController(images)
        func check(_ made: ROI?, on image: DCMPix, _ what: String) {
            guard let made else { return main.check(false, "\(label): no \(what)") }
            let shift = ROIPlanarGeometry.translation(from: made.imageOrigin, spacing: CGSize(width: 0.5, height: 0.5),
                                                      to: DCMPix.originCorrected(accordingToOrientation: image),
                                                      newSpacing: CGSize(width: 0.5, height: 0.5), centres: true)
            // What is put in the list of an image is of that image, shown or not.
            main.check(!viewer.rois(0).contains(made) && !viewer.rois(1).contains(made) || made.pix === image, "\(label): the \(what) is of another image")
            main.check(shift == .zero, "\(label): the \(what) moves by \(shift) pixels when it is pasted on its own image")
        }
        let brush = ViewerBrushROIs.brush(from: ROI(.tCPolygon, "square", square), in: viewer)
        check(brush, on: images[0], "brush of a polygon")
        main.check(brush.map { ($0.textureUpLeftCornerX, $0.textureUpLeftCornerY) }.map { $0 == (8, 8) } == true, "\(label): the brush is not where the polygon was")

        var mask = [UInt8](repeating: 0, count: 2 * 64 * 64)
        for i in 0..<9 { mask[20 * 64 + 20 + i] = 1; mask[64 * 64 + 30 * 64 + 20 + i] = 1 }
        ViewerROICreation.addBrushes(to: viewer, from: &mask, label: 1, colour: RGBColor(), name: "mask", fullStack: true)
        for i in 0..<2 { check(viewer.rois(i).first, on: images[i], "brush of a mask on image \(i)") }
        ViewerROICreation.addBrushes(to: viewer, from: &mask, label: 1, colour: RGBColor(), name: "mask", fullStack: false)
        check(viewer.rois(0).last, on: images[0], "brush of a mask of one image")

        // The ROIs of a whole series, over the first image: to brushes, and back to polygons.
        let series = images + [DCMPix(images[0].origin + SIMD3(row.y * column.z - row.z * column.y, row.z * column.x - row.x * column.z,
                                                               row.x * column.y - row.y * column.x) * 5, row, column)]
        series[1].pixelSpacingX = 0.75
        let whole = ViewerController(series)
        for i in 0..<3 { whole.add(ROI(.tCPolygon, "square", square), to: i) }
        for type in [ToolMode.tPlain, .tCPolygon] {
            whole.chosen = (0..<3).flatMap(whole.rois)
            ViewerBrushROIs.convertBrushPolygon(in: whole)
            for (i, image) in series.enumerated() {
                main.check(whole.rois(i).map(\.type) == [type], "\(label): image \(i) has \(whole.rois(i).map(\.type)), not a \(type)")
                check(whole.rois(i).first, on: image, "\(type) converted on image \(i)")
                main.check(whole.rois(i).first?.pix === image, "\(label): the \(type) converted on image \(i) is of another image")
                main.check(whole.rois(i).first.map { ($0.pixelSpacingX, $0.pixelSpacingY) }.map { $0 == (image.pixelSpacingX, 0.5) } == true,
                           "\(label): the \(type) converted on image \(i) has the pixel size of another image")
            }
            // Only the position along the normal is another: nothing to tell the images apart.
            main.check(ROIPlanarGeometry.length(between: whole.rois(2)[0].imageOrigin, and: whole.rois(0)[0].imageOrigin) < 1e-9,
                       "\(label): the \(type) of an image straight behind the one shown has another origin")
        }
    }
}

@MainActor func conversions() {
    let viewer = ViewerController([DCMPix(SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0))])
    let frame = NSRect(x: 30, y: 30, width: 10, height: 8), area = Double.pi * 80
    func oval(_ name: String, locked: Bool) -> ROI {
        let roi = ROI(.tOval, name, rect: frame)
        roi.locked = locked
        return roi
    }
    func pixels(_ roi: ROI) -> Int { (0..<Int(roi.textureWidth * roi.textureHeight)).filter { roi.textureBuffer[$0] != 0 }.count }
    for locked in [false, true] {
        ROI.toldRemoved = []
        let given = oval("oval", locked: locked), brush = ViewerBrushROIs.brush(from: given, in: viewer)
        check(!ROI.toldRemoved.contains("oval"), "the copy of an oval, locked \(locked), is told as a ROI removed")
        check(given.type == .tOval && given.rect == frame && given.locked == locked, "the oval a brush is made from changes, locked \(locked)")
        check(brush.map { abs(Double(pixels($0)) - area) < area * 0.03 } == true, "the brush of an oval, locked \(locked), has \(brush.map(pixels) ?? 0) pixels")
    }

    let free = oval("free", locked: false), kept = oval("kept", locked: true), text = ROI(.tText, "text")
    text.locked = true
    viewer.chosen = [free, kept, text]
    viewer.chosen.forEach { viewer.add($0) }
    ViewerBrushROIs.convertBrushPolygon(in: viewer)
    check(viewer.rois(0).map(\.name) == ["kept", "text", "free"] && viewer.rois(0)[2].type == .tPlain, "the ROIs after the conversion are \(viewer.rois(0).map(\.name))")
    check(viewer.rois(0)[0] === kept && kept.type == .tOval && kept.rect == frame && kept.locked, "the locked oval is not as it was")
    check(HorosAlertPanel.shown.count == 1 && HorosAlertPanel.shown[0].contains(": 1."), "the locked oval is told as \(HorosAlertPanel.shown)")
    HorosAlertPanel.shown = []
    viewer.chosen = [viewer.rois(0)[2]]
    ViewerBrushROIs.convertBrushPolygon(in: viewer)
    check(HorosAlertPanel.shown.isEmpty && viewer.undoSteps == 2, "a conversion of no locked ROI tells \(HorosAlertPanel.shown)")
}

/// A brush of the pixels `painted` accepts in a mask of `size` pixels, at (20, 30) in the image.
@MainActor func brush(_ size: (width: Int, height: Int), _ painted: (Int, Int) -> Bool) -> ROI {
    var bytes = (0..<size.width * size.height).map { painted($0 % size.width, $0 / size.width) ? UInt8(255) : 0 }
    let roi = ROI(texture: &bytes, textWidth: Int32(size.width), textHeight: Int32(size.height), textName: "kidneys", positionX: 20, positionY: 30,
                  spacingX: 0.5, spacingY: 0.5, imageOrigin: .zero)!
    roi.comments = "both"
    roi.setColor(RGBColor(red: 1, green: 2, blue: 3), globally: false)
    return roi
}

/// The brush that stays after a merge is measured again and told as changed, once the others left the list.
@MainActor func merge() {
    let one = brush((20, 6)) { _, _ in true }, two = brush((6, 12)) { _, _ in true }, polygon = ROI(.tCPolygon, "square", square)
    let list = NSMutableArray(array: [one, polygon, two])
    func pixels(_ roi: ROI) -> Int { (0..<Int(roi.textureWidth * roi.textureHeight)).filter { roi.textureBuffer[$0] != 0 }.count }
    two.measured = true
    ViewerROIEdits.told = []
    ViewerBrushROIs.merge([one, polygon, two]) { list.remove($0) }
    check(pixels(two) > 72, "the union has \(pixels(two)) pixels")
    check(!two.measured, "the union keeps the statistics of the brush it was")
    check(list.count == 2 && list[1] as? ROI === two, "the merge leaves \(list.count) ROIs")
    check(ViewerROIEdits.told.map(\.name) == [.OsirixRemoveROI, .OsirixROIChange] && ViewerROIEdits.told[0].roi === one && ViewerROIEdits.told[1].roi === two,
          "the merge tells \(ViewerROIEdits.told.map(\.name.rawValue))")
    two.measured = true
    ViewerROIEdits.told = []
    ViewerBrushROIs.merge([two, polygon]) { list.remove($0) }
    check(two.measured && ViewerROIEdits.told.isEmpty && list.count == 2, "a brush alone changes in a merge")

    // The menu's: one step, with the brushes apart, their names, colours and pixels.
    func told(_ rois: [ROI]) -> [String] {
        rois.map { "\($0.name ?? "") \($0.rgbcolor) \(pixels($0)) at \($0.textureUpLeftCornerX),\($0.textureUpLeftCornerY)" }
    }
    for (recordsUndo, steps) in [(true, 1), (false, 0)] {
        let viewer = ViewerController([DCMPix(.zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0))])
        let brushes = [(20, 6), (6, 12), (3, 3)].enumerated().map { index, size in
            let roi = brush(size) { _, _ in true }
            roi.name = "brush \(index)"
            roi.setColor(RGBColor(red: UInt16(index)), globally: false)
            viewer.add(roi)
            return roi
        }
        viewer.selected = brushes
        let before = told(brushes)
        ViewerBrushROIs.mergeSelected(in: viewer, recordsUndo: recordsUndo)
        check(viewer.rois(0).count == 1 && viewer.rois(0)[0] === brushes[2], "the merge of the selected brushes leaves \(told(viewer.rois(0)))")
        check(viewer.undoSteps == steps && (steps == 0 || told(viewer.undone) == before),
              "the merge records \(viewer.undoSteps) steps, of \(told(viewer.undone)), not of \(before)")
        viewer.selected = [brushes[2], ROI(.tCPolygon, "square", square)]
        ViewerBrushROIs.mergeSelected(in: viewer)
        check(viewer.undoSteps == steps, "a brush alone makes an undo step")
    }
}

/// Erosion, dilatation, closing and opening leave a locked brush as it is, and say so.
@MainActor func filters() {
    let pix = DCMPix(.zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0)), viewer = ViewerController([pix, pix, pix])
    func add(_ comments: String, locked: Bool, to images: [Int]) -> ROI {
        let roi = brush((6, 6)) { _, _ in true }
        (roi.comments, roi.locked) = (comments, locked)
        images.forEach { viewer.add(roi, to: $0) }
        return roi
    }
    let free = add("free", locked: false, to: [0]), shut = add("shut", locked: true, to: [0])
    _ = add("free too", locked: false, to: [1])
    _ = add("on two images", locked: true, to: [1, 2])
    let box = viewer.horos_brushROIFilterOptionsAllWithSameName!
    HorosAlertPanel.shown = []
    for (tag, action) in [(0, "erode"), (1, "dilate"), (2, "close"), (3, "open")] {
        // The brush selected is locked: told before the sheet, which does not open.
        (viewer.selected, viewer.undoSteps) = ([shut], 0)
        ViewerBrushROIs.beginFilterSheet(tag, in: viewer)
        check(viewer.undoSteps == 0 && HorosAlertPanel.shown.count == 1 && HorosAlertPanel.shown[0].contains(": 1."),
              "\(action) of a locked brush tells \(HorosAlertPanel.shown) and opens the sheet \(viewer.undoSteps) times")
        HorosAlertPanel.shown = []

        viewer.selected = [free]
        ViewerBrushROIs.beginFilterSheet(tag, in: viewer)
        check(viewer.undoSteps == 1 && viewer.horos_morphoFunction == action, "\(action) of a brush that is not locked does not open the sheet")
        (box.state, viewer.filtered) = (.off, [])
        ViewerBrushROIs.endFilterSheet(1, in: viewer)
        check(viewer.filtered == [["free"]] && HorosAlertPanel.shown.isEmpty, "\(action) runs on \(viewer.filtered) and tells \(HorosAlertPanel.shown)")

        // All of its name: the two locked ones are told, one of them on two images.
        (box.state, viewer.filtered) = (.on, [])
        ViewerBrushROIs.endFilterSheet(1, in: viewer)
        check(viewer.filtered == [["free", "free too"]], "\(action) of all the name runs on \(viewer.filtered)")
        check(HorosAlertPanel.shown.count == 1 && HorosAlertPanel.shown[0].contains(": 2."), "\(action) of all the name tells \(HorosAlertPanel.shown)")
        HorosAlertPanel.shown = []
    }
}

@MainActor func regions() {
    func within(_ x: Int, _ y: Int, _ cx: Double, _ cy: Double, _ radius: Double) -> Bool { hypot(Double(x) - cx, Double(y) - cy) < radius }
    func pixels(_ roi: ROI) -> Int { (0..<Int(roi.textureWidth * roi.textureHeight)).filter { roi.textureBuffer[$0] != 0 }.count }
    func area(_ roi: ROI) -> Double { roi.outline.withUnsafeBufferPointer { Double(ROIPlanarGeometry.area(ofPolygon: $0.baseAddress, count: $0.count)) } }
    func convert(_ roi: ROI) -> [ROI] {
        let viewer = ViewerController([DCMPix(SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0))])
        HorosAlertPanel.shown = []
        viewer.add(roi)
        viewer.chosen = [roi]
        ViewerBrushROIs.convertBrushPolygon(in: viewer)
        check(viewer.undoSteps == 1, "the conversion takes \(viewer.undoSteps) undo steps")
        return viewer.rois(0)
    }

    // Two discs that touch the edges of their mask, and a third region.
    let two = brush((71, 33)) { x, y in within(x, y, 16, 16, 16.5) || within(x, y, 60, 16, 10.5) || (x == 38 && y < 12) }
    let made = convert(two)
    check(made.count == 3 && made.allSatisfy { $0.type == .tCPolygon && $0.name == "kidneys" && $0.comments == "both" && $0.rgbcolor == two.rgbcolor && $0.roImode == ROI_selected },
          "the three regions become \(made.map { ($0.type, $0.name ?? "") })")
    let total = made.map(area).reduce(0, +)
    check(abs(total - Double(pixels(two))) <= Double(pixels(two)) * 0.03, "the polygons cover \(total) of \(pixels(two)) pixels")
    check(HorosAlertPanel.shown.isEmpty, "a brush without holes tells \(HorosAlertPanel.shown)")
    check(made.last.map { NSRect(x: 57, y: 29, width: 3, height: 14).contains($0.outline[0]) } == true, "the smallest region is at \(made.last?.outline.first ?? .zero)")

    // One region: the ROI the plug-ins' conversion answers, of the colour of a new polygon.
    let one = brush((41, 41)) { x, y in within(x, y, 20, 20, 12.5) }, viewer = ViewerController([DCMPix(.zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0))])
    let expected = viewer.convertBrushROItoPolygon(one, numPoints: 100)!, single = convert(one)
    check(single.count == 1 && single[0].outline == expected.outline && single[0].rgbcolor == RGBColor(), "a brush of one region changes: \(single.count)")

    // The contour as it was traced, on the mask itself, where that has a margin.
    let contour = (ITKSegmentation3D.extractContour(one.textureBuffer, width: Int(one.textureWidth), height: Int(one.textureHeight), numPoints: 100) as! [MyPoint]).map(\.point)
    check(BrushROIOperations.polygonPoints(contour: contour, maskCorner: (one.textureUpLeftCornerX, one.textureUpLeftCornerY), numPoints: 100) == single[0].outline,
          "the polygon of a brush with a margin changes")

    // Painted up to the edge of the mask: everywhere, on one side, on one pixel.
    func painted(_ roi: ROI, _ side: (Int, Int) -> Bool) -> Bool {
        let width = Int(roi.textureWidth)
        return (0..<width * Int(roi.textureHeight)).contains { roi.textureBuffer[$0] != 0 && side($0 % width, $0 / width) }
    }
    let full = brush((20, 12)) { _, _ in true }, left = brush((24, 16)) { x, y in x < 20 && (2..<14).contains(y) }
    check(pixels(full) == Int(full.textureWidth * full.textureHeight), "the full brush has a margin")
    check(painted(left) { x, _ in x == 0 } && !painted(left) { x, y in x == Int(left.textureWidth) - 1 || y == 0 || y == Int(left.textureHeight) - 1 },
          "the brush does not touch the left side alone")
    for (what, roi, frame) in [("full", full, NSRect(x: 20, y: 30, width: 20, height: 12)), ("touching the left side", left, NSRect(x: 20, y: 32, width: 20, height: 12)),
                               ("of one pixel", brush((1, 1)) { _, _ in true }, NSRect(x: 20, y: 30, width: 1, height: 1))] {
        let made = convert(roi)
        check(made.map(\.type) == [.tCPolygon] && abs(area(made[0]) - Double(pixels(roi))) <= Double(pixels(roi)) * 0.03
              && made[0].outline.allSatisfy { frame.insetBy(dx: -1e-9, dy: -1e-9).contains($0) },
              "the brush \(what) of \(pixels(roi)) pixels becomes \(made.map { ($0.type, area($0)) })")
    }

    // No contour, for the only region or for one of three: the brush stays.
    for (roi, found) in [(brush((20, 12)) { _, _ in true }, 0), (brush((30, 5)) { x, _ in x % 11 < 5 }, 2)] {
        ITKSegmentation3D.found = found
        let after = convert(roi)
        check(after.count == 1 && after[0] === roi && roi.type == .tPlain, "the brush is lost, with \(found) contours: \(after.map(\.type))")
    }
    ITKSegmentation3D.found = .max

    // A hole.
    let ring = { brush((41, 41)) { x, y in within(x, y, 20, 20, 12.5) && !within(x, y, 20, 20, 5) } }
    HorosAlertPanel.answer = 0
    let refused = ring(), after = convert(refused)
    check(after.count == 1 && after[0] === refused && refused.type == .tPlain, "the brush is not kept when the user cancels")
    check(HorosAlertPanel.shown.count == 1 && HorosAlertPanel.shown[0].contains(": 1."), "the hole is asked about as \(HorosAlertPanel.shown)")
    HorosAlertPanel.answer = HorosAlertDefaultResponse
    check(convert(ring()).map(\.type) == [.tCPolygon] && HorosAlertPanel.shown.count == 1, "the brush with a hole is not converted when the user agrees")
    let locked = ring()
    locked.locked = true
    check(convert(locked)[0] === locked && HorosAlertPanel.shown.count == 1 && HorosAlertPanel.shown[0].contains("Locked"), "a locked brush is told as \(HorosAlertPanel.shown)")
}

/// The points of a brush, and its contour in the surface of a ROI volume.
@MainActor func outlines() {
    let pix = DCMPix(.zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0))
    func both(_ roi: ROI) -> [(String, [CGPoint])] {
        [("points", (roi.pointsValue() as! [MyPoint]).map(\.point)),
         ("contour", ViewerROIVolume.contour(of: roi, on: pix).map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })]
    }
    /// Along the sides of the pixels, and back to where it starts.
    func isClosed(_ points: [CGPoint]) -> Bool {
        points.count > 3 && zip(points, points.dropFirst() + points.prefix(1)).allSatisfy { abs($0.x - $1.x) + abs($0.y - $1.y) == 1 }
    }
    for (what, size, frame) in [("full", (20, 12), NSRect(x: 20, y: 30, width: 20, height: 12)), ("of one pixel", (1, 1), NSRect(x: 20, y: 30, width: 1, height: 1))] {
        for (name, points) in both(brush(size) { _, _ in true }) {
            let xs = points.map(\.x), ys = points.map(\.y)
            let box = NSRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
            check(isClosed(points) && box == frame && points.count == Int(2 * (frame.width + frame.height)),
                  "the \(name) of the brush \(what) are \(points.count), in \(box)")
        }
    }
    let disc = brush((41, 41)) { x, y in hypot(Double(x) - 20, Double(y) - 20) < 12.5 }
    let traced = (ITKSegmentation3D.extractContour(disc.textureBuffer, width: Int(disc.textureWidth), height: Int(disc.textureHeight)) as! [MyPoint])
        .map { CGPoint(x: $0.point.x + CGFloat(disc.textureUpLeftCornerX), y: $0.point.y + CGFloat(disc.textureUpLeftCornerY)) }
    for (name, points) in both(disc) { check(isClosed(points) && points == traced, "the \(name) of a brush with a margin change") }
}

MainActor.assumeIsolated {
    origins()
    outlines()
    conversions()
    merge()
    filters()
    regions()
}
print(failures == 0 ? "ok" : "\(failures) failures")
exit(failures == 0 ? 0 : 1)
"""


def main():
    raw = re.compile(r'imageOrigin(?::| =) NSPoint\(x: [^\n]*originX\b[^\n]*originY')
    named = [path.name for path in sorted(SOURCES.glob('*.swift')) if raw.search(path.read_text(encoding='utf-8', errors='replace'))]
    if named:
        print('FAIL: the origin of a ROI is given in patient coordinates in ' + ', '.join(named))
        return 1
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return SKIPPED
    creation = ('import AppKit\nimport IsiXROI\n' + block('ViewerController+ROIState.swift', '@MainActor struct ViewerROISlices {')
                + '@MainActor enum ViewerROICreation {\n'
                + block('ViewerController+ROI.swift', '    private static func currentImage(of viewer:', '\n    }\n')
                + block('ViewerController+ROI.swift', '    static func addBrushes(to viewer:', '\n    }\n') + '}\n'
                + 'extension ROI {\n' + block('ROI+Brush.swift', '    final func takePixels(', '\n    }\n')
                + block('ROI+Geometry.swift', '    func pointsValue() ', '\n    }\n') + '}\n'
                + '@MainActor enum ViewerROIVolume {\n' + block('ViewerROIVolume.swift', '    static func contour(of roi:', '\n    }\n') + '}\n')
    with tempfile.TemporaryDirectory(prefix='horos-brush-conversions-') as directory:
        work = Path(directory)
        files = {'guards.swift': 'import Foundation\n' + objc_exception_guards.STAND_IN, 'doubles.swift': DOUBLES.replace('MERGE\n', MERGE), 'main.swift': DRIVER,
                 'creation.swift': creation.replace('roi.rgbcolor = colour', 'roi.setColor(colour, globally: false)'),
                 'ViewerBrushROIs.swift': (SOURCES / 'ViewerBrushROIs.swift').read_text(encoding='utf-8')}
        for name, text in files.items():
            (work / name).write_text(text, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-module-name', 'main',
                                '-module-cache-path', str(work / 'cache'), *module_flags('IsiXROI', work / 'modules'),
                                *(str(work / name) for name in files), '-o', str(work / 'check')], capture_output=True, text=True, timeout=400)
        if built.returncode:
            print('FAIL: the brush conversions do not compile with their doubles\n' + built.stderr[-5000:])
            return 1
        run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout.strip() or run.stderr.strip()[-1500:]) + f'\nFAIL: exit {run.returncode}')
            return 1
    print('PASS: brushes made from polygons and masks keep the origin of their image, the ROIs they come from stay, every region of a brush becomes a polygon, and a brush painted to its edge has a closed outline')
    return 0


if __name__ == '__main__':
    sys.exit(main())
