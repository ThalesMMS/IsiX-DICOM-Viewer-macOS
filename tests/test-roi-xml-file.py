#!/usr/bin/env python3
"""ROI Info's Export to XML, with "All with same name", writes the values of
every image, and the import puts each ROI back on its image.

The entries the export writes are made here by the application's own code
(ROIXMLExport and addROIValues of ROIWindow.swift, the summary and the values a
ROI answers, the copies the propagation makes), and read by its import
(-roiLoadFromXMLFiles: of DCMView+ROIEditing.swift), compiled over doubles of
the viewer, its view, its images and its ROIs. The images hold another value
each, so that a ROI measured on another image than its own is seen. It is
checked that:

* copies propagated to images not shown yet, a brush no image was given to and
  a ROI that was measured on the image shown before get the mean, deviation,
  extremes and values of their own image, those of the CSV export;
* a ROI shown on every image is measured on each one, and keeps the image and
  the statistics it had;
* the keys of an entry are the ones the format has;
* a file written with the stack in one order and read in the same order or in
  the other puts each ROI on the image it was on, in the four combinations;
* so does a file that names no image, as they were written before;
* a file that names an image the series does not have makes no ROI and says so,
  and one that names an image of another time point goes there;
* a file that cannot be read, and one without a ROI, say so by their name, and
  the others chosen with them are read, without a word of theirs;
* every kind of ROI but a brush comes back as the same kind, with its points,
  its area and its smoothing, and a file without the kinds, as they were
  written before, is read as then but for the rectangle, told by its corners;
* the import is one undo step, and one that makes nothing is none.

    python3 tests/test-roi-xml-file.py
"""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
import isix_modules  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
SKIPPED = 2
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


# What the application's code asks of the parts of it that are not brought here.
DOUBLES = r'''
import AppKit
import IsiXImaging
import IsiXROI

public enum ToolMode: Int16 {
    case tMesure = 5, tROI = 6, tOval = 9, tOPolygon = 10, tCPolygon = 11, tAngle = 12, tText = 13, tArrow = 14
    case tPencil = 15, t2DPoint = 19, tPlain = 20, tLayerROI = 24, tAxis = 26, tDynAngle = 27, tTAGT = 29
}

public class MyPoint: NSObject {
    public var point: NSPoint
    init(point: NSPoint) { self.point = point }
    static func point(_ p: NSPoint) -> MyPoint { MyPoint(point: p) }
}

public class DicomImage {
    let uid: String?
    init(_ uid: String?) { self.uid = uid }
    func sopInstanceUID() -> String! { uid }
}

/// An image whose pixels all hold `value`, but for the one a ROI starts on.
public class DCMPix: NSObject {
    let value: Float
    public var pixelSpacingX = 0.5, pixelSpacingY = 0.5
    var rescaleType: String? = "HU"
    func valueUnit() -> String { rescaleType ?? "" }
    let frameNo = 0
    let image: DicomImage
    init(_ value: Float) { self.value = value; image = DicomImage("1.2.\(Int(value))") }
    func imageObj() -> DicomImage? { image }
    static func originCorrected(accordingToOrientation pix: DCMPix?) -> NSPoint { .zero }

    func samples(_ roi: ROI) -> [Float] {
        let count = Int(roi.rect.width * roi.rect.height)
        return (0..<count).map { $0 == 0 ? value + 3 : value }
    }
    func quantitativeStatistics(for roi: ROI?) -> Mapped? { nil }
    typealias QuantitativeStatistics = Mapped
MEASURED_MEMBERS
    struct Mapped { let mean, deviation, minimum, maximum: Double, quantity, unit: String, count, requested: Int, ambiguous: Bool }
    func getROIValue(_ count: UnsafeMutablePointer<Int>?, _ roi: ROI?, _ locations: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?) -> UnsafeMutablePointer<Float>? {
        let samples = roi.map(self.samples) ?? []
        count?.pointee = samples.count
        let values = UnsafeMutablePointer<Float>.allocate(capacity: max(samples.count, 1))
        for (i, v) in samples.enumerated() { values[i] = v }
        return values
    }
    func getLineROIValue(_ count: UnsafeMutablePointer<Int>?, _ roi: ROI?) -> UnsafeMutablePointer<Float>? { getROIValue(count, roi, nil) }
    func computeROI(_ roi: ROI, _ mean: inout Float, _ total: inout Float, _ dev: inout Float, _ min: inout Float, _ max: inout Float,
                    _ skewness: inout Float, _ kurtosis: inout Float) {
        let values = samples(roi)
        values.withUnsafeBufferPointer {
            let s = ROIPixelStatistics(samples: ROIPixelSamples(values: $0.baseAddress!, count: $0.count), deviation: true, higherMoments: false)
            mean = Float(s.mean); total = values.reduce(0, +); dev = Float(s.deviation); min = Float(s.minimum); max = Float(s.maximum)
        }
        roi.median = Double(value)
    }
}

public class DCMView: NSObject {
    public var curImage = 0
    public var horos_flippedData = false
    public var flippedData: Bool { horos_flippedData }
    public var needsDisplay = false
    weak var viewer: ViewerController?
    var curDCM: DCMPix! { horos_dcmPixList?[curImage] as? DCMPix }
    var horos_dcmPixList: NSMutableArray? { viewer?.pixList() }
    var horos_curRoiList: NSMutableArray? { viewer?.list(curImage) }
    var curRoiList: NSMutableArray? { horos_curRoiList }
    func setIndex(_ index: Int) { curImage = index }
    func is2DViewer() -> Bool { true }
    func sendSyncMessage(_ inc: Int) {}
    static func setDefaults() {}
    private var roiEditingViewer: ViewerController? { viewer }
    private func markROIImageAsKeyImageIfAsked() {}
    private func sendToWindowController(_ selector: String, _ argument: Any?) {
        if selector == "addToUndoQueue:", argument as? String == "roi" { undoSteps.append(viewer!.named) }
    }
IMPORT_MEMBERS
}
enum AnnotationLevel { static func revealROIs() -> Bool { false } }
enum ROIEventEmitter { static func selected(_ roi: ROI) {} }
let ROI_sleep = 0, ROI_selected = 2
enum ROIAssociationStatus: Int { case missingReference = 3 }
enum ROIArchiveKind: Int { case empty = 4, unknown }
var refusals: [String] = [], refusedFiles: [String] = [], undoSteps: [[Int: [String]]] = []
@MainActor enum ViewerROIInterchange {
    static func importError(_ code: Int, _ reason: String?) -> NSError { NSError(domain: "ROI", code: code, userInfo: [NSLocalizedDescriptionKey: reason ?? ""]) }
    static func presentImportError(forPath path: String, error: Error?) {
        refusals.append((error as NSError?)?.localizedDescription ?? "")
        refusedFiles.append((path as NSString).lastPathComponent)
    }
INTERCHANGE_MEMBERS
}
@MainActor enum ViewROIEditing {
EDITING_MEMBERS
}

/// The ROI: its image, statistics, summary and values are the application's.
public class ROI {
    var _type: ToolMode
    var _points = NSMutableArray()
    var _rect: NSRect = .zero
    public var rect: NSRect { get { _rect } set { _rect = newValue } }
    public var name: String!, comments: String!
    public var isAliased = false
    var _pix: DCMPix?
    weak var view: DCMView?
    var curView: DCMView? { get { view } set { view = newValue } }
    var roImode = 0
    var rmean: Float = -1, rtotal: Float = -1, rdev: Float = -1, rmin: Float = -1, rmax: Float = -1, rskewness: Float = 0, rkurtosis: Float = 0
    var Brtotal: Float = -1
    var median = 0.0
    var quantitativeResult: Any?, fusedQuantitativeResult: Any?
    var areaSpacing: (x: Double, y: Double) { (0.5, 0.5) }

    init(_ type: ToolMode, _ name: String, _ rect: NSRect) { _type = type; self.name = name; self.rect = rect }
    init?(type: ToolMode, _ spacingX: Float, _ spacingY: Float, _ origin: NSPoint) { _type = type }
    public func copy() -> Any {
        let c = ROI(_type, name, rect)
        c.comments = comments; c.isAliased = isAliased
        return c
    }
    public var type: ToolMode { _type }
    public var points: NSMutableArray! {
        get {
            switch _type {
            case .tROI, .tPlain: return ROI.myPoints(ROIPlanarGeometry.outline(ofRectangle: rect))
            case .tOval: return ROI.myPoints(ROIPlanarGeometry.outline(ofOval: rect, resolution: 200))
            case .t2DPoint: return ROI.myPoints([rect.origin])
            default: return _points
            }
        }
        set { if ![.tROI, .tOval, .t2DPoint].contains(_type) { _points = newValue } }
    }
    /// The preference is on.
    var isSpline = true
    static func points(of list: NSArray?) -> [NSPoint] { (list ?? []).map { ($0 as! MyPoint).point } }
    static func myPoints(_ points: [NSPoint]) -> NSMutableArray { NSMutableArray(array: points.map(MyPoint.point)) }
    func splinePoints() -> NSMutableArray! { points }
    func area() -> Float { Float(rect.width * rect.height) }
    func ellipseArea() -> Float { area() }
    func roiArea(spacing: (x: Double, y: Double)) -> Float { Float(Double(area()) * spacing.x * spacing.y / 100) }
    func perimeter(of points: [NSPoint], closed: Bool, spacing: (x: Double, y: Double)) -> Float { 0 }
    func angle(_ a: NSPoint, _ b: NSPoint, _ c: NSPoint) -> Float { 0 }
    func mesureLength(_ pixels: UnsafeMutablePointer<Float>?) -> Float { 0 }
ROI_MEMBERS
}


@MainActor public class ViewerController: NSObject {
    var pixes: [NSMutableArray], rois: [NSMutableArray]
    var horos_curMovieIndex: Int16 = 0
    let view = DCMView()
    init(_ movies: [Float]...) {
        pixes = movies.map { NSMutableArray(array: $0.map(DCMPix.init)) }
        rois = movies.map { NSMutableArray(array: $0.map { _ in NSMutableArray() }) }
        super.init()
        view.viewer = self
    }
    /// The lists of a stack prepared for a 3D view, and the way its numbers go then.
    func flip() {
        for list in pixes + rois { list.setArray(list.reversed()) }
        view.horos_flippedData.toggle()
    }
    var horos_imageView: DCMView? { view }
    func imageView() -> DCMView! { view }
    func horos_pixList(at movie: Int) -> NSMutableArray? { pixes[movie] }
    func horos_roiList(at movie: Int) -> NSMutableArray? { rois[movie] }
    func pixList(_ movie: Int) -> NSMutableArray! { pixes[movie] }
    func pixList() -> NSMutableArray! { pixes[Int(horos_curMovieIndex)] }
    func roiList() -> NSMutableArray! { rois[Int(horos_curMovieIndex)] }
    func list(_ i: Int) -> NSMutableArray { roiList()[i] as! NSMutableArray }
    func maxMovieIndex() -> Int16 { Int16(pixes.count) }
    func curMovieIndex() -> Int16 { horos_curMovieIndex }
    func setMovieIndex(_ i: Int16) { horos_curMovieIndex = i }
    func adjustSlider() {}
    /// The names of the ROIs of each image, by the value the image holds.
    var named: [Int: [String]] {
        var found: [Int: [String]] = [:]
        for (pixes, rois) in zip(pixes, rois) {
            for (pix, list) in zip(pixes, rois) {
                let names = (list as! [ROI]).map { $0.name ?? "" }
                if !names.isEmpty { found[Int((pix as! DCMPix).value)] = names }
            }
        }
        return found
    }
}
@MainActor func viewerArrayAdd(_ object: Any?, to list: NSMutableArray) { list.add(object!) }

enum Export { typealias Statistics = ROICSVExport.Statistics }
@MainActor enum ViewerROICSVExport {
CSV_MEMBERS
}
@MainActor enum ViewerROIPropagation {
PROPAGATION_MEMBERS
}
@MainActor class ROIWindow: NSObject {
WINDOW_MEMBERS
}
'''

MAIN = r'''
var failures: [String] = []
func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { failures.append(message()) } }

/// The values of `entry` are those of the CSV export for the image that holds `value`.
@MainActor func measured(_ entry: NSDictionary, _ roi: ROI, on pix: DCMPix, _ what: String) {
    let summary = entry["DataSummary"] as! NSDictionary, csv = ViewerROICSVExport.statistics(of: roi, on: pix)!
    let xml = ["Mean", "Dev", "Min", "Max"].map { (summary[$0] as! NSNumber).doubleValue }
    check(xml == [csv.mean, csv.deviation, csv.minimum, csv.maximum],
          "\(what): the XML has \(xml), the CSV \([csv.mean, csv.deviation, csv.minimum, csv.maximum])")
    check(csv.minimum == Double(pix.value), "\(what): the CSV is of another image")
    let values = (entry["DataValues"] as! [NSNumber]).map(\.floatValue)
    check(values == pix.samples(roi), "\(what): the values are \(values.prefix(3))")
    check((summary["Median"] as! NSNumber).floatValue == pix.value, "\(what): the median is \(summary["Median"]!)")
}

let viewer = ViewerController([10, 20, 30, 40, 50])
let pixes = viewer.pixList() as! [DCMPix]
let frame = NSRect(x: 4, y: 6, width: 5, height: 4)

// Drawn on the first image, propagated to the series; no other image is shown.
let drawn = ROI(.tROI, "Lesion", frame)
drawn.view = viewer.view
viewer.list(0).add(drawn)
viewer.list(1).add(ROI(.tROI, "Another", frame))
ViewerROIPropagation.apply(.series(movie: 0, current: 0, range: 0..<4, copies: true), [drawn], in: viewer)
check((1..<4).allSatisfy { ((viewer.list($0).lastObject as! ROI)._pix) === pixes[$0] }, "a copy is not given the image it goes to")
// A mask made without an image, and one measured on the image shown then.
let mask = ROI(.tPlain, "Lesion", frame)
viewer.list(4).add(mask)
let elsewhere = ROI(.tROI, "Lesion", frame)
elsewhere.view = viewer.view
_ = elsewhere.dataString()
viewer.list(4).add(elsewhere)

let entries = ROIXMLExport.entries(ofROIsNamed: "Lesion", in: viewer)
check(entries.map { ($0["Slice"] as! NSNumber).intValue } == [1, 2, 3, 4, 5, 5], "the slices are \(entries.map { $0["Slice"]! })")
for (entry, slice) in zip(entries, [0, 1, 2, 3, 4, 4]) {
    measured(entry, drawn, on: pixes[slice], "image \(slice + 1)")
    KEYS_CHECK
}

// One ROI on every image.
let everywhere = ROI(.tROI, "Everywhere", frame)
everywhere.isAliased = true
everywhere.view = viewer.view
everywhere.pix = pixes[2]
for i in 0..<5 { viewer.list(i).add(everywhere) }
let shared = ROIXMLExport.entries(ofROIsNamed: "Everywhere", in: viewer)
check(shared.count == 5, "the ROI on every image has \(shared.count) entries")
for (i, entry) in shared.enumerated() { measured(entry, everywhere, on: pixes[i], "the ROI on every image, on \(i + 1)") }
check(everywhere._pix === pixes[2], "the ROI on every image is left on another one")
check((everywhere.dataString()["Min"] as! NSNumber).floatValue == 30, "the ROI on every image keeps the statistics of the last one")

// The file, written and read with the stack in either order.
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
func write(_ list: Any, _ name: String) -> String {
    let url = folder.appendingPathComponent(name)
    try! PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0).write(to: url)
    return url.path
}
func unnamed(_ entry: NSDictionary) -> NSDictionary {
    let old = entry.mutableCopy() as! NSMutableDictionary
    old.removeObjects(forKeys: ["SOPInstanceUID", "Frame"])
    return old
}
for written in [false, true] {
    let source = ViewerController([10, 20, 30, 40, 50])
    source.list(0).add(ROI(.tROI, "Lesion", frame))
    source.list(1).add(ROI(.tROI, "Lesion", frame))
    if written { source.flip() }
    let entries = ROIXMLExport.entries(ofROIsNamed: "Lesion", in: source)
    check(Set(entries.map { ($0["Slice"] as! NSNumber).intValue }) == [1, 2], "the numbers are not those shown: \(entries.map { $0["Slice"]! })")
    for (kind, list) in [("named", entries), ("unnamed", entries.map(unnamed))] {
        for read in [false, true] {
            let target = ViewerController([10, 20, 30, 40, 50])
            if read { target.flip() }
            target.view.roiLoad(fromXMLFiles: [write(["ROI array": list], "file.xml")])
            check(target.named == [10: ["Lesion"], 20: ["Lesion"]] && refusals.isEmpty,
                  "\(kind) images, written \(written ? "flipped" : "as read"), read \(read ? "flipped" : "as read"): the ROIs are on \(target.named)")
            for (pix, list) in zip(target.pixList() as! [DCMPix], target.roiList() as! [NSMutableArray]) {
                check((list as! [ROI]).allSatisfy { $0._pix === pix }, "a ROI read is not given its image, \(Int(pix.value))")
            }
        }
    }
    // Another series, and one that has the first of the two images only: nothing is made.
    for values: [Float] in [[60, 70, 80, 90, 100], [10, 70, 80, 90, 100]] {
        let other = ViewerController(values)
        other.view.roiLoad(fromXMLFiles: [write(["ROI array": entries], "file.xml")])
        for entry in entries where entry["SOPInstanceUID"] as? String == "1.2.20" { other.view.roiLoad(fromXML: entry as? [AnyHashable: Any]) }
        check(other.named.isEmpty && refusals.count == 1 && refusals[0].hasPrefix("The file holds ROIs of images"), "another series: \(other.named), \(refusals)")
        refusals = []
    }
    // The images are those of the second time point: that is where the ROIs go.
    let timed = ViewerController([60, 70, 80, 90, 100], [10, 20, 30, 40, 50])
    timed.view.roiLoad(fromXMLFiles: [write(["ROI array": entries], "file.xml")])
    check(timed.named == [10: ["Lesion"], 20: ["Lesion"]] && timed.horos_curMovieIndex == 1, "another time point: \(timed.named)")
}
// A file of one ROI says no image: it goes on the one shown.
let single = ViewerController([10, 20, 30]), one = NSMutableDictionary()
ROIWindow.addROIValues(drawn, dictionary: one)
single.view.setIndex(2)
single.view.roiLoad(fromXMLFiles: [write(one, "file.xml")])
check(single.named == [30: ["Lesion"]], "a file of one ROI: \(single.named)")

// Each kind, written and read alone, with its smoothing and without it.
let vertices = [NSPoint(x: 1.25, y: 2), NSPoint(x: 9, y: 3.1), NSPoint(x: 8, y: 12), NSPoint(x: 5, y: 17), NSPoint(x: 2, y: 13), NSPoint(x: 0.5, y: 7)]
func reread(_ roi: ROI, without keys: [String] = []) -> ROI? {
    let entry = NSMutableDictionary(), target = ViewerController([10])
    ROIWindow.addROIValues(roi, dictionary: entry)
    entry.removeObjects(forKeys: keys)
    target.view.roiLoad(fromXMLFiles: [write(entry, "kind.xml")])
    return target.list(0).firstObject as? ROI
}
func kind(_ type: ToolMode, _ count: Int = 0, smoothed: Bool = true) -> ROI {
    let roi = ROI(type, "Kind", NSRect(x: 10.25, y: 20.1, width: 40.3, height: 30))
    roi.points = ROI.myPoints(Array(vertices.prefix(count)))
    roi.isSpline = smoothed
    return roi
}
func same(_ a: [NSPoint], _ b: [NSPoint]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 1e-9 } }
let kinds: [(ToolMode, Int)] = [(.tROI, 0), (.tOval, 0), (.t2DPoint, 0), (.tMesure, 2), (.tAngle, 3), (.tArrow, 2), (.tOPolygon, 5), (.tCPolygon, 6),
                                (.tCPolygon, 4), (.tPencil, 6), (.tAxis, 4), (.tDynAngle, 4), (.tTAGT, 6)]
for (type, count) in kinds {
    for smoothed in [true, false] {
        let roi = kind(type, count, smoothed: smoothed), back = reread(roi)
        check(back?.type == type && same(ROI.points(of: back?.points), ROI.points(of: roi.points)),
              "\(type) came back as \(String(describing: back?.type)) with \(back?.points.count ?? 0) points")
        if ![.tMesure, .t2DPoint].contains(type) { check(back?.isSpline == smoothed, "\(type) came back \(smoothed ? "not " : "")smoothed") }
        if type == .tROI || type == .tOval {
            check(back.map { abs($0.rect.width - roi.rect.width) < 1e-9 && abs($0.rect.height - roi.rect.height) < 1e-9 } == true, "the frame of \(type)")
        }
    }
}
// Without the keys: the rectangle by its corners, the rest by the number of points, smoothed as the preference says.
let old = ["Type", "Smoothed"], former: [(ToolMode, Int, ToolMode)] = [(.tROI, 0, .tROI), (.tOval, 0, .tCPolygon), (.t2DPoint, 0, .t2DPoint), (.tMesure, 2, .tMesure),
    (.tAngle, 3, .tCPolygon), (.tArrow, 2, .tMesure), (.tOPolygon, 5, .tCPolygon), (.tCPolygon, 4, .tCPolygon), (.tPencil, 6, .tCPolygon)]
for (type, count, read) in former {
    let back = reread(kind(type, count, smoothed: false), without: old)
    check(back?.type == read && back?.isSpline == true, "an old file of \(type) is read as \(String(describing: back?.type))")
}
check(reread(kind(.tPlain))?.type == .tCPolygon, "the contour of a brush is a polygon")

// One step for all the files, taken before any ROI is made; none when nothing is.
undoSteps = []
let undone = ViewerController([10, 20, 30, 40, 50]), stranger = ViewerController([60])
undone.list(4).add(kind(.tROI))
undone.view.roiLoad(fromXMLFiles: [write(["ROI array": entries], "first.xml"), write(one, "second.xml")])
check(undoSteps == [[50: ["Kind"]]] && undone.named.count > 1, "the undo steps of an import are \(undoSteps)")
stranger.view.roiLoad(fromXMLFiles: [folder.appendingPathComponent("first.xml").path])
check(undoSteps.count == 1 && stranger.named.isEmpty, "a refused import is an undo step")
let broken = folder.appendingPathComponent("broken.xml")
try! Data("not a property list".utf8).write(to: broken)
let unpointed = one.mutableCopy() as! NSMutableDictionary
unpointed["ROIPoints"] = [String]()
let silent = [(broken.path, "The file could not be read"), (folder.appendingPathComponent("gone.xml").path, "The file could not be read"),
              (write([1, 2], "list.xml"), "The file could not be read"), (write(["ROI array": [NSDictionary]()], "none.xml"), "The file contains no ROIs"),
              (write(["Another": "list"], "other.xml"), "The file contains no ROIs"), (write(["ROI array": [unpointed]], "unpointed.xml"), "The file contains no ROIs")]
for (path, reason) in silent {
    (refusals, refusedFiles) = ([], [])
    undone.view.roiLoad(fromXMLFiles: [path])
    let name = (path as NSString).lastPathComponent
    check(refusedFiles == [name] && refusals.first?.hasPrefix(reason) == true, "\(name) was refused with \(refusedFiles) \(refusals)")
    check(undoSteps.count == 1, "\(name), which makes no ROI, is an undo step")
}
(refusals, refusedFiles) = ([], [])
let among = ViewerController([10, 20, 30, 40, 50])
among.view.roiLoad(fromXMLFiles: [broken.path, folder.appendingPathComponent("first.xml").path])
check(refusedFiles == ["broken.xml"] && !among.named.isEmpty, "a valid file beside a broken one: \(refusedFiles), \(among.named)")
(refusals, refusedFiles) = ([], [])
undone.view.roiLoad(fromXMLFiles: [write(["ROI array": entries + [unpointed]], "mixed.xml"), folder.appendingPathComponent("second.xml").path])
check(refusedFiles.isEmpty, "a valid file is refused: \(refusedFiles) \(refusals)")
'''

END = r'''
for failure in failures { print("FAIL: \(failure)") }
exit(failures.isEmpty ? 0 : 1)
'''
KEYS = ['Slice', 'SOPInstanceUID', 'Frame', 'Name', 'Type', 'Smoothed', 'ROIPoints', 'DataSummary', 'DataValues']


def sources():
    window = members('ROIWindow.swift', 'private func objcEqualStrings(', '@MainActor enum ROIXMLExport {')
    parts = {
        'ROI_MEMBERS': members('ROI.swift', '@objc public dynamic var pix: DCMPix! {', 'final func forgetStatistics() {')
                       + members('ROI+Geometry.swift', 'public func dataValues(asFloatPointer', '@objc public func dataValues() -> NSMutableArray! {',
                                 '@objc public func dataString() -> NSMutableDictionary! {', 'func computeStatistics(of pix: DCMPix?) {'),
        'CSV_MEMBERS': members('ViewerROICSVExport.swift', 'static func statistics(of roi: ROI, on pix: DCMPix)'),
        'MEASURED_MEMBERS': members('DCMPix+ROIMeasure.swift', 'enum ROIMeasured {', 'final func measured(_ roi: ROI?)'),
        'PROPAGATION_MEMBERS': members('ViewerController+ROI+Editing.swift', 'static func apply(_ plan: ROIPropagationPlan, _ rois: [ROI]'),
        'WINDOW_MEMBERS': members('ROIWindow.swift', 'class func addROIValues(_ r: ROI!, dictionary d: NSMutableDictionary!) {'),
        'IMPORT_MEMBERS': members('DCMView+ROIEditing.swift', 'public dynamic func roiLoad(fromXML xml:', 'private func loadROI(fromXML xml:',
                                  '@IBAction public dynamic func roiLoad(fromXMLFiles filenames:'),
        'INTERCHANGE_MEMBERS': members('ViewerROIInterchange.swift', 'static func integerValue(_ value: Any?) -> Int {', 'static func myPoints(_ points: [NSPoint])'),
        'EDITING_MEMBERS': members('ViewROIEditing.swift', 'static func propertyList(atPath path: String)', 'struct XMLImages {', 'enum XMLRefusal {', 'static func placedXML(ofFiles files:',
                                   'static func presentRefusedXML(', 'static func roi(fromXML xml:'),
    }
    doubles = DOUBLES
    for name, text in parts.items():
        doubles = doubles.replace(name, text)
    return (doubles + members('ROIInterchange.swift', '@objc public enum ROIInterchangeType: Int') + members('ViewerController+ROIState.swift', '@MainActor struct ViewerROISlices {')
            + members('ViewerController+ROI+Editing.swift', '@MainActor fileprivate func viewerPix(') + window)


if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)

keys = 'check(Set(entry.allKeys.map { $0 as! String }) == %s, "the keys of image \\(slice + 1) are \\(entry.allKeys)")' % str(KEYS).replace("'", '"')
with tempfile.TemporaryDirectory(prefix='horos-roi-xml-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(sources() + MAIN.replace('KEYS_CHECK', keys) + END, encoding='utf-8')
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-default-isolation', 'MainActor', '-Onone',
                            *isix_modules.module_flags('IsiXImaging', folder / 'modules'),
                            *isix_modules.module_flags('IsiXROI', folder / 'modules'),
                            str(folder / 'main.swift'), '-o', str(folder / 'test')], capture_output=True, text=True)
    if build.returncode:
        print('FAIL: the export and the import do not compile over the doubles:\n' + (build.stdout + build.stderr)[-6000:])
        sys.exit(1)
    run = subprocess.run([str(folder / 'test'), str(folder)], capture_output=True, text=True, timeout=120)
    if run.stdout.strip():
        print(run.stdout.strip())
    if run.returncode:
        print('FAIL: the XML file' + (': ' + run.stderr.strip()[-2000:] if run.returncode != 1 else ''))
        sys.exit(1)
print('PASS: every ROI of the XML file is measured on its own image and goes back on it, whichever way the stack is')
