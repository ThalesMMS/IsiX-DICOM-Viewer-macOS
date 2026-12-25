#!/usr/bin/env python3
"""ROI > Export ROIs as CSV… and the ROI Manager's Export CSV… write the
series' ROIs through IsiXROI's format.

The format (header, numbers, quoting) is IsiXROI's ROICSVExport, tested in
the module (`swift test --package-path Modules --filter ROICSVExportTests`).
This checks what the module cannot see:

- the item is in the ROI menu right after "Save All ROIs of this Series...",
  sent to the study commands object of the nib, which validates it, and the
  JSON export the app adds goes after it;
- the ROI Manager's button runs the same export;
- the controller's direct URL action writes the same files on repeated
  exports without driving a remote save panel or replacing any ROI;
- the real ViewerROICSVExport.swift, compiled with IsiXROI over stand-ins of
  the viewer, its images and ROIs, reads one row per ROI of the series: an oval's area and pixel statistics, a Length's length, a
  rectangle on an image without pixel spacing in pixels, a text whose name
  needs quoting, a ROI shown on every image once, a length between images by
  its patient ends, no layer; and writes the points file beside the ROI file;
- a 4D series exports the ROIs of all its time points, whichever is on screen,
  each with its time point and the statistics of its own pixels, numbered on
  through the file, and has ROIs to export when any time point does;
- a Cobb's Angle and an Angle have the angle of their label in the file and in
  the ROI Manager, whichever way the lines were drawn, and Perpendicular Lines
  have neither area nor statistics (the real measuredAngle of
  ROI+Geometry.swift and measureText of ROIManagerController.swift);
- the file is compiled by the app's target.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402

failures = []
ACTION = 'roiExportCSV:'
TITLE = 'Export ROIs as CSV…'

# --- The menu item ----------------------------------------------------------
menu = ET.parse(root / 'Horos/Resources/en.lproj/MainMenu.xib').getroot()
roi_menu = next((m for m in menu.iter('menu') if m.get('id') == '1400'), None)
if roi_menu is None or roi_menu.get('title') != 'ROI':
    failures.append('the ROI menu (id 1400) is missing from MainMenu.xib')
else:
    items = roi_menu.findall('items/menuItem')
    actions = [[a.get('selector') for a in item.iter('action')] for item in items]
    if ['roiSaveSeries:'] not in actions:
        failures.append('the ROI menu has no "Save All ROIs of this Series..."')
    else:
        following = items[actions.index(['roiSaveSeries:']) + 1]
        action = next(following.iter('action'), None)
        if following.get('title') != TITLE or action is None or action.get('selector') != ACTION:
            failures.append(f'the item after "Save All ROIs of this Series..." is {following.get("title")!r}, not {TITLE!r}')
        elif action.get('target') != 'Vsc-cm-Obj':
            failures.append('the item is not sent to the study commands object of the nib')

commands = (root / 'Horos/Sources/ViewerStudyCommands.swift').read_text()
for needed in ('@objc(roiExportCSV:)', 'ViewerROICSVExport.runExportPanel(for: viewer)',
               'case #selector(roiExportCSV(_:)):', 'ViewerROICSVExport.hasROIs(',
               '@objc(exportROIsOfViewer:asCSVToURL:includingPoints:error:)'):
    if needed not in commands:
        failures.append(f'ViewerStudyCommands no longer has {needed}')

interchange = (root / 'Horos/Sources/ViewerROIInterchange.swift').read_text()
install = interchange[interchange.index('static func installMenuItems()'):]
install = install[:install.index('\n    }\n')]
if install.find('ViewerStudyCommands.roiExportCSV') < 0 or \
        install.find('ViewerStudyCommands.roiExportCSV') > install.find('ViewerController.roiSaveSeries'):
    failures.append('the JSON export item is not put after the CSV one')

manager = (root / 'Horos/Sources/ROIManagerController.swift').read_text()
if 'NSLocalizedString("Export CSV…"' not in manager or '#selector(saveCSV(_:))' not in manager:
    failures.append('the ROI Manager has no Export CSV… button')
save = manager[manager.index('@objc func saveCSV('):]
if 'ViewerROICSVExport.runExportPanel(for: viewer, sheetOn: window)' not in save[:save.index('\n    }\n')]:
    failures.append("the ROI Manager's button does not run the series export")

export = (root / 'Horos/Sources/ViewerROICSVExport.swift').read_text()
if re.search(r'Export ROIs\b(?! as)', export) or 'ExportROIs' in export:
    failures.append('the export takes a name of the plugin it replaces, which may still be loaded')

project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
if project.count('ViewerROICSVExport.swift in Sources') != 2:
    failures.append('ViewerROICSVExport.swift is not in the Sources phase of the app')

# --- The values, through the real file ----------------------------------------
DOUBLES = r'''
import AppKit
import IsiXROI

public enum ToolMode: Int16 {
    case tMesure = 5, tROI = 6, tOval = 9, tOPolygon = 10, tCPolygon = 11, tAngle = 12, tText = 13
    case tArrow = 14, tPencil = 15, t2DPoint = 19, tPlain = 20, tLayerROI = 24, tAxis = 26, tDynAngle = 27
}

public class MyPoint: NSObject {
    public var point: NSPoint
    init(_ p: NSPoint) { point = p }
}

public class ROI: NSObject {
    public var type: ToolMode
    public var name: String!
    public var rect: NSRect = .zero
    public var stored: [NSPoint] = []
    public var points: NSMutableArray! { NSMutableArray(array: stored.map { MyPoint($0) }) }
    public var isAliased = false
    public var originalIndexForAlias: Int32 = 0
    public var pixelSpacingX: Double
    public var pixelSpacingY: Double
    public var hasPhysicalScale: Bool { pixelSpacingX > 0 && pixelSpacingY > 0 }
    public var measurementScaleCode: String { type == .tText ? "" : hasPhysicalScale ? "Detector" : "Pixels" }
    /// What the image answers for the pixels inside.
    public var samples: [Float] = []
    public var areaCm2: Float = 0
    public var pixels2: Float = 0
    public var lengthCm: Float = 0
    init(_ type: ToolMode, _ name: String, spacing: Double = 0.5) {
        self.type = type; self.name = name; pixelSpacingX = spacing; pixelSpacingY = spacing
    }
    public func roiArea() -> Float { areaCm2 }
    public func ellipseArea() -> Float { pixels2 }
    public func plainArea() -> Float { pixels2 }
    public func area() -> Float { pixels2 }
    public func mesureLength(_ pixels: UnsafeMutablePointer<Float>!) -> Float { lengthCm }
}

/// The angle of a ROI, the application's.
extension ROI {
    var _type: ToolMode { type }
    var _points: [NSPoint] { stored }
    var _pixelSpacingX: Double { pixelSpacingX }
    var _pixelSpacingY: Double { pixelSpacingY }
    func myPoint(_ i: Int) -> MyPoint { MyPoint(stored[i]) }
@@ANGLE@@
}

enum LengthPresentation {
    static func string(millimetres: Double) -> String { "" }
    static func string(centimetres: Double) -> String { "" }
    static func string(pixels: Double) -> String { "" }
}
/// The Measure column of the ROI Manager, the application's.
@MainActor final class ManagerMeasures {
    let areas = NSMapTable<ROI, NSNumber>.weakToStrongObjects()
    func measure(_ roi: ROI) -> String { measureText(roi) }
@@MEASURE@@
}

public class HorosVolumeLengthROI: ROI {
    public var volumeLength: [AnyHashable: Any]!
    public var distanceMM: Double = 0
    public class func validPayload(_ payload: [AnyHashable: Any]!) -> Bool { payload["a"] != nil }
}

public final class VolumePathROI: HorosVolumeLengthROI {
    public var path: ROIPatientSpacePath?
}

public class DicomSeries: NSObject {
    public var name: String! = "Abdomen, portal"
    public var seriesDICOMUID: String! = ""
    public var seriesInstanceUID: String! = "3 1.2.840.99"
}

public class DicomImage: NSObject {
    public var series: DicomSeries!
    public var instanceNumber: NSNumber!
    init(_ series: DicomSeries, _ number: Int) { self.series = series; instanceNumber = NSNumber(value: number) }
}

/// An axial image, 0.5 mm pixels, at z.
public class DCMPix: NSObject {
    let image: DicomImage
    let z: Float
    init(_ image: DicomImage, z: Float) { self.image = image; self.z = z }
    public func imageObj() -> DicomImage? { image }
    struct Mapped {
        let minimum = -2.25, maximum = Double(1).nextUp, mean = 0.000012, deviation = 0.7
        let unit = "mm", quantity = "Length", count = 4, requested = 6, ambiguous = false
    }
    var map: Mapped?
    public var originIsFirstPixelCentre = true
    func quantitativeStatistics(for roi: ROI?) -> Mapped? { map }
    public func getROIValue(_ count: UnsafeMutablePointer<Int>?, _ roi: ROI?,
                            _ locations: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?) -> UnsafeMutablePointer<Float>! {
        let samples = roi?.samples ?? []
        count?.pointee = samples.count
        let values = UnsafeMutablePointer<Float>.allocate(capacity: max(samples.count, 1))
        for (i, v) in samples.enumerated() { values[i] = v }
        return values
    }
    public func convertX(_ x: Float, pixY y: Float, toDICOMCoords d: UnsafeMutablePointer<Float>, pixelCenter: Bool) {
        let back: Float = pixelCenter ? 0.5 : 0
        d[0] = -100 + (x - back) * 0.5; d[1] = -50 + (y - back) * 0.5; d[2] = z
    }
}

public class DCMViewDouble: NSObject { public var flippedData = false }

/// The series of this test has no ratio of two lengths: tests/test-roi-length-ratio.py has them.
@MainActor enum ViewerLengthRatio {
    struct Label { let roi: ROI; let numerator: ROI?; let denominator: ROI? }
    static func labels(of viewer: ViewerController, movie: Int) -> [Label] { [] }
    static func measured(_ roi: ROI) -> ROILengthRatio.Length? { nil }
}

public enum HorosAlertPanel {
    @discardableResult
    static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { 0 }
}

@MainActor public class ViewerController: NSObject {
    public var window: NSWindow? = nil
    var pixes = NSMutableArray()
    var files = NSMutableArray()
    var rois = NSMutableArray()
    let view = DCMViewDouble()
    /// The other time points of a 4D series, each with its lists.
    var later: [ViewerController] = []
    public var horos_curMovieIndex: Int16 = 0
    public var horos_maxMovieIndex: Int16 { Int16(1 + later.count) }
    private func phase(_ i: Int) -> ViewerController { i == 0 ? self : later[i - 1] }
    public func horos_pixList(at i: Int) -> NSMutableArray? { phase(i).pixes }
    public func horos_fileList(at i: Int) -> NSMutableArray? { phase(i).files }
    public func horos_roiList(at i: Int) -> NSMutableArray? { phase(i).rois }
    public var horos_imageView: DCMViewDouble? { view }
    public func fileList() -> NSMutableArray! { files }
}
'''

MAIN = r'''
import AppKit
import IsiXROI

var failures: [String] = []
func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { failures.append(message()) } }

let work = URL(fileURLWithPath: CommandLine.arguments[1])
let series = DicomSeries()
let images = (0..<3).map { DicomImage(series, 10 + $0) }
let viewer = ViewerController()
viewer.files = NSMutableArray(array: images)
viewer.pixes = NSMutableArray(array: images.enumerated().map { DCMPix($0.element, z: Float($0.offset) * 5) })

let oval = ROI(.tOval, "liver \"left\"")
oval.areaCm2 = 12.5; oval.samples = [10, 20, 30, 40]; oval.stored = [NSMakePoint(10.5, 20.5), NSMakePoint(0.5, 0.5)]
let length = ROI(.tMesure, "span")
length.lengthCm = 4.25; length.stored = [NSMakePoint(0, 0), NSMakePoint(17, 0)]
let layer = ROI(.tLayerROI, "fusion")
let text = ROI(.tText, "a, b\nc")
text.rect = NSMakeRect(4, 6, 30, 14)
let square = ROI(.tROI, "no spacing", spacing: 0)
square.rect = NSMakeRect(1, 2, 3, 4); square.samples = [5]
let alias = ROI(.tCPolygon, "everywhere")
alias.isAliased = true; alias.originalIndexForAlias = 1; alias.areaCm2 = 2; alias.samples = [1, 3]
let between = HorosVolumeLengthROI(.tMesure, "3D")
between.originalIndexForAlias = 2; between.distanceMM = 25
between.volumeLength = ["a": [1.0, 2.0, 3.0], "b": [4.0, 6.0, 3.0], "id": "x"]
let traced = VolumePathROI(.tOPolygon, "path")
traced.originalIndexForAlias = 2; traced.distanceMM = 170
traced.path = ROIPatientSpacePath(vertices: [SIMD3(0, 0, 0), SIMD3(30, 40, 0), SIMD3(30, 40, 120)], smoothed: false)
let pathless = VolumePathROI(.tOPolygon, "no path")
pathless.originalIndexForAlias = 2
viewer.rois = NSMutableArray(array: [NSMutableArray(array: [oval, length, layer, alias, traced]),
                                      NSMutableArray(array: [text, square, alias, between, traced]),
                                      NSMutableArray(array: [alias, between, traced, pathless])])

check(ViewerROICSVExport.hasROIs(viewer), "the series has ROIs")
let entries = ViewerROICSVExport.entries(of: viewer)
check(entries.map(\.name) == ["liver \"left\"", "span", "a, b\nc", "no spacing", "everywhere", "3D", "path"], "the rows are \(entries.map(\.name))")
check(entries.map(\.image) == [1, 1, 2, 2, 2, 3, 3] && entries.first?.instanceNumber == 10, "the images are \(entries.map(\.image))")
check(entries.allSatisfy { $0.seriesDescription == "Abdomen, portal" && $0.seriesInstanceUID == "1.2.840.99" }, "the series")
let o = entries[0]
check(o.area == 12.5 && o.unit == .centimetre && o.statistics?.mean == 25 && o.statistics?.minimum == 10 && o.statistics?.maximum == 40,
      "the oval: \(o)")
check(abs((o.statistics?.deviation ?? 0) - (500.0 / 3).squareRoot()) < 1e-4, "the oval's sample deviation")
check(o.points == [ROICSVExport.Point(x: 10.5, y: 20.5, patient: [-95, -40, 0]), ROICSVExport.Point(x: 0.5, y: 0.5, patient: [-100, -50, 0])],
      "the centre of a pixel is where the image has it, that of the first one at the image's position: \(o.points)")
check(entries[1].length == 4.25 && entries[1].area == nil && entries[1].statistics == nil, "the Length: \(entries[1])")
check(entries[2].points.first?.x == 4 && entries[2].points.first?.y == 6, "the text's anchor is its point")
check(entries[3].unit == .pixel && entries[3].area == 12 && entries[3].statistics?.mean == 5, "the rectangle without spacing: \(entries[3])")
check(entries[5].length == 2.5 && entries[5].unit == .centimetre && entries[5].points.map(\.patient) == [[1, 2, 3], [4, 6, 3]]
      && entries[5].points.allSatisfy { $0.x == nil }, "the length between images: \(entries[5])")
// A path through the volume: its length along the path and its vertices in the patient, once.
check(entries[6].length == 17 && entries[6].unit == .centimetre && entries[6].area == nil
      && entries[6].points.map(\.patient) == [[0, 0, 0], [30, 40, 0], [30, 40, 120]]
      && entries[6].points.allSatisfy { $0.x == nil }, "the path through the volume: \(entries[6])")

let url = work.appendingPathComponent("Abdomen ROIs.csv")
let pointsURL = try! ViewerROICSVExport.write(entries, to: url, points: true)
check(pointsURL?.lastPathComponent == "Abdomen ROIs points.csv", "the points go to \(String(describing: pointsURL))")
let csv = String(decoding: try! Data(contentsOf: url).dropFirst(3), as: UTF8.self)
check(csv.hasPrefix(ROICSVExport.csv([ROICSVExport.roiHeader]))
      && csv.contains("1,\"Abdomen, portal\",1.2.840.99,1,10,Oval,\"liver \"\"left\"\"\",12.5000,,cm,25.000,12.910,10.000,40.000,,,,Detector,,1\r\n"),
      "the ROI file:\n\(csv)")
let points = String(decoding: try! Data(contentsOf: pointsURL!).dropFirst(3), as: UTF8.self)
check(points.contains("6,3,3D,2,,,4.000,6.000,3.000,1\r\n"), "the points file:\n\(points)")
let identities = { (source: NSMutableArray) in
    source.compactMap { $0 as? NSArray }.map { slice in
        slice.map { ObjectIdentifier($0 as! ROI) }
    }
}
let original = identities(viewer.rois)
let expectedCSV = try! Data(contentsOf: url)
let expectedPoints = try! Data(contentsOf: pointsURL!)
let command = ViewerStudyCommands()
for attempt in 1...2 {
    let next = work.appendingPathComponent("repeat-\(attempt).csv")
    let nextPoints = work.appendingPathComponent("repeat-\(attempt) points.csv")
    try! command.exportROIs(of: viewer, asCSVTo: next, includingPoints: true)
    check(identities(viewer.rois) == original, "repeating an export changed the ROIs or the slices they belong to")
    check((try! Data(contentsOf: next)) == expectedCSV, "different summary on repeat export")
    check((try! Data(contentsOf: nextPoints)) == expectedPoints, "different points on repeat export")
}
try! ViewerROICSVExport.write(entries, to: work.appendingPathComponent("only.csv"), points: false)
check(!FileManager.default.fileExists(atPath: work.appendingPathComponent("only points.csv").path), "a points file nobody asked for")

// The name beside a new summary is only a suggestion, even when the
// directory is writable. No save panel is available through the command.
let summary = work.appendingPathComponent("synthetic.csv")
let sibling = ROICSVExport.pointsFileURL(for: summary)
let sentinel = Data("keep this file".utf8)
try! sentinel.write(to: sibling)
do {
    try command.exportROIs(of: viewer, asCSVTo: summary, includingPoints: true)
    failures.append("export silently accepted a collision")
} catch {
    check(ViewerROICSVExport.needsPointsPanel(error), "unexpected collision error: \(error)")
}
check(try! Data(contentsOf: sibling) == sentinel, "command replaced an existing points file")
var suggestions: [URL] = []
let cancelled = try! ViewerROICSVExport.write(entries, to: summary, points: true) { suggested in
    suggestions.append(suggested)
    return nil
}
check(suggestions == [sibling] && cancelled == nil, "the second save panel must allow cancellation")
check(try! Data(contentsOf: sibling) == sentinel, "cancelling replaced the existing points file")
check(try! Data(contentsOf: summary) == expectedCSV, "cancelling lost the requested summary")
let alternate = work.appendingPathComponent("alternate.csv")
let chosen = try! ViewerROICSVExport.write(entries, to: summary, points: true) { _ in alternate }
check(chosen == alternate, "alternate destination ignored")
check(try! Data(contentsOf: alternate) == expectedPoints, "points missing at the chosen destination")
check(try! Data(contentsOf: sibling) == sentinel, "alternate destination still replaced the sibling")
do {
    try ViewerROICSVExport.write(entries, to: summary, points: true) { _ in summary }
    failures.append("the points can replace their own summary")
} catch {
    check(try! Data(contentsOf: summary) == expectedCSV, "choosing the summary overwrote it")
}
try! ViewerROICSVExport.write(entries, to: summary, points: true) { _ in sibling }
check(try! Data(contentsOf: sibling) == expectedPoints, "explicitly approved replacement failed")
let competing = work.appendingPathComponent("simultaneous", isDirectory: true)
try! FileManager.default.createDirectory(at: competing, withIntermediateDirectories: false)
let contested = competing.appendingPathComponent("points.csv")
DispatchQueue.concurrentPerform(iterations: 8) { index in
    let payload = Data("writer \(index)".utf8)
    do {
        try ROICSVExport.createPointsFile(payload, at: contested)
        try! payload.write(to: competing.appendingPathComponent("winner-\(index)"))
    } catch {
        precondition((error as NSError).domain == NSPOSIXErrorDomain && (error as NSError).code == Int(EEXIST))
    }
}
let winners = try! FileManager.default.contentsOfDirectory(at: competing, includingPropertiesForKeys: nil)
    .filter { $0.lastPathComponent.hasPrefix("winner-") }
check(winners.count == 1, "competing exports succeeded \(winners.count) times")
if let first = winners.first {
    check(try! Data(contentsOf: contested) == Data(contentsOf: first), "lost the first export")
}
check(!(try! FileManager.default.contentsOfDirectory(atPath: work.path)).contains { $0.hasSuffix(".tmp") },
      "companion staging file left behind")

// Two lines are no polygon, though -roiArea answers the area of one.
func lines(_ type: ToolMode, _ points: (Double, Double)...) -> ROI {
    let roi = ROI(type, "lines", spacing: 0.143)
    roi.stored = points.map { NSPoint(x: $0.0, y: $0.1) }
    roi.areaCm2 = 4.85; roi.samples = [1, 2]
    return roi
}
let measures = ManagerMeasures()
func exported(_ roi: ROI) -> (row: [String: String], measure: String) {
    let series = ViewerController()
    series.files = viewer.files; series.pixes = viewer.pixes
    series.rois = NSMutableArray(array: [NSMutableArray(array: [roi]), NSMutableArray(), NSMutableArray()])
    let rows = ROICSVExport.roiRows(ViewerROICSVExport.entries(of: series))
    return (Dictionary(uniqueKeysWithValues: zip(rows[0], rows[1])), measures.measure(roi))
}
for (what, roi, angle, measure) in [
    ("a Cobb's Angle", lines(.tDynAngle, (800, 600), (1300, 700), (830, 1500), (1270, 1380)), "26.565", "26.57°"),
    ("a Cobb's Angle, its second line the other way", lines(.tDynAngle, (800, 600), (1300, 700), (1270, 1380), (830, 1500)), "26.565", "26.57°"),
    ("a Cobb's Angle of one line", lines(.tDynAngle, (800, 600), (1300, 700)), "", "—"),
    ("an Angle", lines(.tAngle, (100, 0), (0, 0), (0, 50)), "90.000", "90.000°"),
    ("Perpendicular Lines", lines(.tAxis, (0, 0), (10, 0), (5, -5), (5, 5)), "", "—"),
] {
    let (row, shown) = exported(roi)
    check(row["Angle (°)"] == angle && shown == measure, "\(what): \(row["Angle (°)"] ?? "no column") in the file, \(shown) in the ROI Manager")
    check(["Area", "Length", "Mean", "SD", "Min", "Max"].allSatisfy { row[$0] == "" }, "\(what) has an area or statistics: \(row)")
}
check(exported(oval).row["Angle (°)"] == "" && measures.measure(oval) == "12.50 cm²", "an oval: \(measures.measure(oval))")

let quantitative = viewer.pixes[0] as! DCMPix
quantitative.map = .init()
let mappedRows = ROICSVExport.roiRows(ViewerROICSVExport.entries(of: viewer))
check(mappedRows[1][10] == String(0.000012) && mappedRows[1][13] == String(Double(1).nextUp), "precision of the mapped samples")
check(mappedRows[1].suffix(5) == ["Length", "mm", "4", "6", ""], "quantity, unit and valid samples")
check(mappedRows.allSatisfy { $0.count == mappedRows[0].count } && mappedRows[4][10] == "5.000", "mixed series")

// A 4D series of three time points: the first with two ROIs, the second with
// none, the third with an oval over other pixels and a ROI on every image.
let phases = (0..<3).map { phase in
    let each = ViewerController()
    let own = DicomSeries()
    let files = (0..<2).map { DicomImage(own, 100 * (phase + 1) + $0) }
    each.files = NSMutableArray(array: files)
    each.pixes = NSMutableArray(array: files.map { DCMPix($0, z: 0) })
    each.rois = NSMutableArray(array: [NSMutableArray(), NSMutableArray()])
    return each
}
let systole = ROI(.tOval, "systole"), diastole = ROI(.tOval, "diastole"), wall = ROI(.tCPolygon, "wall"), span4D = ROI(.tMesure, "span")
systole.samples = [10, 30]; systole.stored = [NSMakePoint(1, 1)]
diastole.samples = [100, 300]; diastole.stored = [NSMakePoint(2, 2)]
wall.isAliased = true; wall.originalIndexForAlias = 1; wall.samples = [7]
phases[0].rois = NSMutableArray(array: [NSMutableArray(array: [systole]), NSMutableArray(array: [span4D])])
phases[2].rois = NSMutableArray(array: [NSMutableArray(array: [diastole, wall]), NSMutableArray(array: [wall])])
let gated = phases[0]
gated.later = [phases[1], phases[2]]
for shown in 0..<3 {
    gated.horos_curMovieIndex = Int16(shown)
    check(ViewerROICSVExport.hasROIs(gated), "with time point \(shown + 1) on screen the series has no ROIs")
    let rows = ViewerROICSVExport.entries(of: gated)
    check(rows.map(\.name) == ["systole", "span", "diastole", "wall"] && rows.map(\.timePoint) == [1, 1, 3, 3]
          && rows.map(\.image) == [1, 2, 1, 2] && rows.map(\.instanceNumber) == [100, 101, 300, 301],
          "with time point \(shown + 1) on screen the rows are \(rows.map { ($0.name, $0.timePoint, $0.image, $0.instanceNumber) })")
    check(rows.map { $0.statistics?.mean } == [20, nil, 200, 7], "each ROI has the pixels of its time point: \(rows.map { $0.statistics?.mean })")
    let points = ROICSVExport.pointRows(rows)
    check(points[1][0] == "1" && points[1].last == "1" && points[2][0] == "3" && points[2][2] == "diastole" && points[2].last == "3",
          "the points name their ROI and its time point: \(points)")
}
gated.rois = NSMutableArray(array: [NSMutableArray(), NSMutableArray()])
gated.horos_curMovieIndex = 1
check(ViewerROICSVExport.hasROIs(gated), "ROIs on the last time point only")
phases[2].rois = gated.rois
check(!ViewerROICSVExport.hasROIs(gated) && ViewerROICSVExport.entries(of: gated).isEmpty, "no time point has a ROI")

viewer.rois = NSMutableArray(array: [NSMutableArray(array: [layer]), NSMutableArray(), NSMutableArray()])
check(!ViewerROICSVExport.hasROIs(viewer) && ViewerROICSVExport.entries(of: viewer).isEmpty, "a series with a layer only has nothing to export")

for failure in failures { print("FAIL: \(failure)") }
if failures.isEmpty { print("PASS: one row per ROI of the series, read from the ROIs and their images, and the points beside them") }
exit(failures.isEmpty ? 0 : 1)
'''


def extract(text, signature):
    start = text.index(signature)
    return text[start:text.index('\n    }\n', start) + 7]


if not shutil.which('xcrun'):
    print('SKIP: xcrun is not available')
    sys.exit(2)

state = (root / 'Horos/Sources/ViewerController+ROIState.swift').read_text()
start = state.index('@MainActor struct ViewerROISlices {')
slices = state[start:state.index('\n}\n', start) + 3]
moved = ('@MainActor enum ViewerROIInterchange {\n'
         + extract(interchange, '    static func volumeLengthEndpoints(')
         + extract(interchange, '    static func seriesInstanceUID(of series: DicomSeries?)')
         + '}\n')
direct = ('@MainActor final class ViewerStudyCommands: NSObject {\n'
          + extract(commands, '    @objc(exportROIsOfViewer:asCSVToURL:includingPoints:error:)')
          + '}\n')

with tempfile.TemporaryDirectory(prefix='horos-roi-csv-') as tmp:
    tmp = Path(tmp)
    shutil.copy(root / 'Horos/Sources/ViewerROICSVExport.swift', tmp / 'ViewerROICSVExport.swift')
    geometry = (root / 'Horos/Sources/ROI+Geometry.swift').read_text()
    doubles = (DOUBLES.replace('@@ANGLE@@', extract(geometry, '    var measuredAngle: Float? {') + extract(geometry, '    public func angle(_ p2: NSPoint'))
               .replace('@@MEASURE@@', extract(manager, '    private func area(of roi: ROI)') + extract(manager, '    private func measureText(')
                        + extract(manager, '    private static func areaText(')))
    # What the file writes is measured by the application's own function, over the doubles' values.
    measure = (root / 'Horos/Sources/DCMPix+ROIMeasure.swift').read_text(encoding='utf-8')
    measured = measure[measure.index('extension DCMPix {\n    /// The values the file maps the pixels to'):]
    (tmp / 'Doubles.swift').write_text(doubles + slices + moved + direct + 'typealias QuantitativeStatistics = DCMPix.Mapped\n' + measured)
    (tmp / 'main.swift').write_text(MAIN)
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-default-isolation', 'MainActor',
                            *isix_modules.module_flags('IsiXROI', tmp / 'modules'),
                            str(tmp / 'ViewerROICSVExport.swift'), str(tmp / 'Doubles.swift'), str(tmp / 'main.swift'),
                            '-o', str(tmp / 'harness')], capture_output=True, text=True)
    if build.returncode != 0:
        failures.append('the harness does not compile:\n' + (build.stdout + build.stderr)[-4000:])
    else:
        warnings = [line for line in build.stderr.splitlines() if 'ViewerROICSVExport.swift' in line and 'warning:' in line]
        if warnings:
            failures.append('ViewerROICSVExport.swift compiles with warnings:\n' + '\n'.join(warnings))
        run = subprocess.run([str(tmp / 'harness'), str(tmp)], capture_output=True, text=True)
        print(run.stdout.strip())
        if run.returncode != 0:
            failures.append('the harness failed' + (': ' + run.stderr.strip()[-2000:] if run.stderr.strip() else ''))

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: ROI > Export ROIs as CSV… follows Save All ROIs of this Series..., the ROI Manager exports the same, and the app file reads the ROIs')
