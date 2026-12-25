#!/usr/bin/env python3
"""ROIs exported as JSON import back, text labels included.

A text ROI keeps its anchor in rect.origin and has no points. The exporter
wrote only roi.points, so a text label left as `points: []` with no rect, and
the decoder, which wants points for every type but rectangle, oval, 2D point
and brush, refused the whole file: "ROI 'GSPS label' on image 1 has no points".
Had it got a point, the importer set it as the label's points and left the
rect at (0, 0).

Now the exporter writes the anchor as the text ROI's one point (the format
already documented text as "1 point"), the importer puts that point back in
rect.origin, and a text ROI written by the old exporter, which has no position
left, is skipped with a reason while the rest of the file imports.

A brush is written with its mask and comes back with the same pixels at the same
place. One whose sides or origin no image can have is refused with a reason: the
product of two enormous sides used to stop the application, and the origin was
cut to 32 bits, which put the brush elsewhere.

The harness compiles the real ViewerController+ROIInterchange.swift,
ROIInterchange.swift, ROIAssociation.swift, ROIArchiveFormat.swift and
ROIIntersliceGeometry.swift with doubles for ViewerController, ROI, DCMPix and
MyPoint, puts the GSPS fixture's ROIs (a polyline, a 2D point and a text label)
and a Length on two images, exports, clears the ROIs and imports the file.
`<git revision>` as an optional argument reads the sources from that
revision, the negative control.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402  - ROIInterchange.swift writes IsiXROI's ROIInterchangeDocument
revision = sys.argv[1] if len(sys.argv) > 1 else None
sources = ['ViewerController+ROIInterchange.swift', 'ROIInterchange.swift', 'ROIAssociation.swift',
           'ROIArchiveFormat.swift', 'ROIIntersliceGeometry.swift']


def read(name):
    path = f'Horos/Sources/{name}'
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'])
    return (root / path).read_bytes()


# The .roi import decodes through the restricted unarchiver; the conversions
# are ViewerROIInterchange's, over the viewer's ROI lists (ViewerROISlices).
for optional in ('RestrictedUnarchiver.swift', 'ViewerROIInterchange.swift'):
    try:
        read(optional)
        sources.append(optional)
    except (subprocess.CalledProcessError, FileNotFoundError):
        pass


def roi_slices():
    """The ViewerROISlices of the viewer's ROI state, when the revision has it."""
    try:
        text = read('ViewerController+ROIState.swift').decode('utf-8')
    except (subprocess.CalledProcessError, FileNotFoundError):
        return ''
    start = text.find('@MainActor struct ViewerROISlices {')
    return text[start:text.index('\n}\n', start) + 3] if start >= 0 else ''


doubles = r'''
import AppKit

public enum ToolMode: Int16 {
    case tMesure = 5, tROI = 6, tOval = 9, tOPolygon = 10, tCPolygon = 11, tAngle = 12, tText = 13
    case tArrow = 14, tPencil = 15, t3Dpoint = 16, t2DPoint = 19, tPlain = 20, tLayerROI = 24
}

public struct RGBColor { public var red: UInt16 = 0; public var green: UInt16 = 0; public var blue: UInt16 = 0 }

extension Notification.Name {
    static let OsirixAddROI = Notification.Name("OsirixAddROINotification")
    static let OsirixROISelected = Notification.Name("OsirixROISelectedNotification")
}
let ROI_selected = 2

/// The saving of ROI files, which these checks do not reach.
enum HistoricalArchive { static func archiveRootObject(_ object: Any, toFile path: String) throws {} }
enum HorosAlertPanel {
    static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) {}
}
func onMainRunLoop(_ body: () -> Void) { body() }

/// The number a viewer writes on an image; the document does not have it.
enum ShownSliceNumber { static func of(_ index: Int, among count: Int, in viewer: ViewerController?) -> Int { index + 1 } }

let HorosObjCExceptionKey = "HorosObjCException"
enum HorosObjCException { static func perform(_ block: () -> Void) throws { block() } }

public class MyPoint: NSObject {
    public var point: NSPoint
    public var x: CGFloat { point.x }
    public var y: CGFloat { point.y }
    init(_ p: NSPoint) { point = p }
    public class func point(_ p: NSPoint) -> MyPoint { MyPoint(p) }
}

/// Only what the ROI does that the interchange reads: rectangle, oval and 2D point
/// ignore setPoints: and answer points from their rect; a text ROI keeps its
/// anchor in rect.origin and its size follows the label.
public class ROI: NSObject {
    public var type: ToolMode
    public var name: String? { didSet { if type == .tText { rect.size = NSMakeSize(CGFloat((name ?? "").count) * 7, 14) } } }
    public var comments: String?
    public var roImode = 0
    public var rect: NSRect = .zero
    private var stored = NSMutableArray()
    public var points: NSMutableArray? {
        get {
            switch type {
            case .t2DPoint: return NSMutableArray(array: [MyPoint(rect.origin)])
            case .tROI: return NSMutableArray(array: [MyPoint(NSMakePoint(rect.minX, rect.minY)), MyPoint(NSMakePoint(rect.minX, rect.maxY)),
                                                      MyPoint(NSMakePoint(rect.maxX, rect.maxY)), MyPoint(NSMakePoint(rect.maxX, rect.minY))])
            default: return stored
            }
        }
        set { if type != .tROI && type != .tOval && type != .t2DPoint { stored = newValue ?? NSMutableArray() } }
    }
    public var thickness: Float = 1
    public var opacity: Float = 1
    public var rgbcolor = RGBColor()
    public var isSpline = false
    public var groupID: Double = 0
    public var textureBuffer: UnsafeMutablePointer<UInt8>? = nil
    public var textureWidth: Int32 = 0
    public var textureHeight: Int32 = 0
    public var textureUpLeftCornerX: Int32 = 0
    public var textureUpLeftCornerY: Int32 = 0
    public var originalIndexForAlias: Int = 0
    public var imageOrigin: NSPoint
    public var pixelSpacingX: Double
    public var pixelSpacingY: Double
    public var pix: DCMPix?

    public init!(type: ToolMode, _ sx: Float, _ sy: Float, _ origin: NSPoint) {
        self.type = type; pixelSpacingX = Double(sx); pixelSpacingY = Double(sy); imageOrigin = origin
    }
    public init!(texture: UnsafeMutablePointer<UInt8>, textWidth: Int32, textHeight: Int32, textName: String,
                 positionX: Int32, positionY: Int32, spacingX: Float, spacingY: Float, imageOrigin: NSPoint) {
        type = .tPlain; pixelSpacingX = Double(spacingX); pixelSpacingY = Double(spacingY); self.imageOrigin = imageOrigin
        super.init()
        name = textName
        let count = Int(textWidth) * Int(textHeight)
        let mask = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        mask.update(from: texture, count: count)
        (textureBuffer, textureWidth, textureHeight, textureUpLeftCornerX, textureUpLeftCornerY) = (mask, textWidth, textHeight, positionX, positionY)
    }
    public func setOriginAndSpacing(_ sx: Float, _ sy: Float, _ origin: NSPoint) {
        pixelSpacingX = Double(sx); pixelSpacingY = Double(sy); imageOrigin = origin
    }
}

public class HorosVolumeLengthROI: ROI {
    public var volumeLength: [String: Any]?
    public var volumeIdentifier: String? { volumeLength?["id"] as? String }
    public class func validPayload(_ payload: [String: Any]) -> Bool { true }
    /// Where a point in the patient projects on the image, as on the axial doubles below.
    public class func projectPoint(_ point: [Any]!, pix: DCMPix!, depth: UnsafeMutablePointer<Double>!) -> NSPoint {
        let p = (point ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
        guard p.count == 3, let pix else { return .zero }
        depth?.pointee = p[2] - pix.originZ
        return NSMakePoint((p[0] - pix.originX) / pix.pixelSpacingX, (p[1] - pix.originY) / pix.pixelSpacingY)
    }
}

public final class VolumePathROI: HorosVolumeLengthROI {}

public class DicomStudy: NSObject {
    public var studyInstanceUID: String!
}

public class DicomSeries: NSObject {
    public var study: DicomStudy!
    public var seriesDICOMUID: String!
    public var seriesInstanceUID: String!
    public var modality: String!
    public var name: String!
}

public class DicomImage: NSObject {
    let sop: String
    let keys: [String: String]
    public var instanceNumber: NSNumber?
    public let series: DicomSeries! = DicomSeries()
    init(sop: String, number: Int, keys: [String: String]) {
        self.sop = sop; instanceNumber = NSNumber(value: number); self.keys = keys
        series.study = DicomStudy()
        series.study.studyInstanceUID = keys["series.study.studyInstanceUID"]
        series.seriesDICOMUID = keys["series.seriesDICOMUID"]
        series.seriesInstanceUID = keys["series.seriesInstanceUID"]
        series.modality = keys["series.modality"]
        series.name = keys["series.name"]
    }
    public func sopInstanceUID() -> String? { sop }
}

/// An axial 64 x 64 image, 0.5 mm pixels, at z.
public class DCMPix: NSObject {
    let image: DicomImage
    public var frameNo = 0
    public var pwidth = 64
    public var pheight = 64
    public var pixelSpacingX = 0.5
    public var pixelSpacingY = 0.5
    public var sliceThickness = 5.0
    public var sliceLocation: Double
    public var originX = -16.0
    public var originY = -16.0
    public var originZ: Double
    public var frameofReferenceUID: String? = "1.2.3.4.for"
    /// False for a plane the camera placed: its origin is its corner.
    public var originIsFirstPixelCentre = true
    init(sop: String, number: Int, z: Double) {
        image = DicomImage(sop: sop, number: number, keys: ["series.study.studyInstanceUID": "1.2.3.4.study",
                                                             "series.seriesDICOMUID": "1.2.3.4.series",
                                                             "series.modality": "CT", "series.name": "referenced CT"])
        sliceLocation = z; originZ = z
    }
    public func imageObj() -> DicomImage? { image }
    public func orientation(_ o: UnsafeMutablePointer<Float>) {
        for (i, v) in [Float(1), 0, 0, 0, 1, 0, 0, 0, 1].enumerated() { o[i] = v }
    }
    public func convertX(_ x: Float, pixY y: Float, toDICOMCoords d: UnsafeMutablePointer<Float>, pixelCenter: Bool) {
        let back: Float = pixelCenter ? 0.5 : 0
        d[0] = Float(originX) + (x - back) * Float(pixelSpacingX); d[1] = Float(originY) + (y - back) * Float(pixelSpacingY); d[2] = Float(originZ)
    }
    public class func originCorrected(accordingToOrientation pix: DCMPix) -> NSPoint { NSMakePoint(pix.originX, pix.originY) }
}

public class ImageViewDouble: NSObject {
    public var curImage = 0
    public var needsDisplay = false
    public func roiSet(_ roi: ROI) {}
    public func setIndex(_ index: Int) {}
}

/// The viewer is on the main actor, as AppKit's window controllers are.
@MainActor public class ViewerController: NSObject {
    public var window: NSWindow? = nil
    var pixes: [NSMutableArray] = []
    var rois: [NSMutableArray] = []
    let view = ImageViewDouble()
    public func pixList(_ i: Int) -> NSMutableArray! { pixes[i] }
    public func roiList(_ i: Int) -> NSMutableArray! { rois[i] }
    public func horos_roiList(at i: Int) -> NSMutableArray? { i < rois.count ? rois[i] : nil }
    public func maxMovieIndex() -> Int32 { Int32(pixes.count) }
    public func curMovieIndex() -> Int16 { 0 }
    public func fileList() -> NSMutableArray! { NSMutableArray() }
    public func add(toUndoQueue what: String) {}
    public func roiSelectDeselectAll(_ sender: Any?) {}
    @objc(roiSaveSeries:) public func roiSaveSeries(_ sender: Any?) {}
    public func imageView() -> ImageViewDouble { view }
    public var addedVolumeROIs: [(roi: HorosVolumeLengthROI, movieIndex: Int)] = []
    public func add(_ roi: HorosVolumeLengthROI, movieIndex: Int) { addedVolumeROIs.append((roi, movieIndex)) }
}

/// The target of ROI > Export ROIs as CSV…, after which the JSON item goes.
@MainActor public class ViewerStudyCommands: NSObject {
    @objc(roiExportCSV:) public func roiExportCSV(_ sender: Any?) {}
}

func postViewerNotification(_ name: Notification.Name, _ object: Any?, _ userInfo: [AnyHashable: Any]? = nil) {
    NotificationCenter.default.post(name: name, object: object, userInfo: userInfo)
}
'''

main = r'''
import AppKit

var failures: [String] = []
func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { failures.append(message()) } }
func finish() -> Never {
    for failure in failures { print("FAIL: \(failure)") }
    exit(failures.isEmpty ? 0 : 1)
}

let work = URL(fileURLWithPath: CommandLine.arguments[1])
let viewer = ViewerController()
let pixes = [DCMPix(sop: "1.2.3.4.1", number: 1, z: 0), DCMPix(sop: "1.2.3.4.2", number: 2, z: 5)]
// The second image is shifted in its plane, so that where a vertex projects
// tells which image it was projected on.
pixes[1].originX = -20; pixes[1].originY = -18
viewer.pixes = [NSMutableArray(array: pixes)]

func make(_ type: ToolMode, _ name: String, on pix: DCMPix) -> ROI {
    let roi: ROI = ROI(type: type, Float(pix.pixelSpacingX), Float(pix.pixelSpacingY), DCMPix.originCorrected(accordingToOrientation: pix))
    roi.name = name
    roi.pix = pix
    return roi
}
func fill() {
    let line = make(.tOPolygon, "GSPS", on: pixes[0])
    line.points = NSMutableArray(array: [MyPoint(NSMakePoint(10, 10)), MyPoint(NSMakePoint(30, 20)), MyPoint(NSMakePoint(40, 12))])
    let point = make(.t2DPoint, "GSPS", on: pixes[0])
    point.rect = NSMakeRect(12, 14, 0, 0)
    let text = make(.tText, "GSPS label", on: pixes[0])
    text.rect.origin = NSMakePoint(40.5, 22.25)
    text.comments = "anchored"
    let length = make(.tMesure, "Length", on: pixes[1])
    length.points = NSMutableArray(array: [MyPoint(NSMakePoint(5, 5)), MyPoint(NSMakePoint(20, 5))])
    // An open polygon placed on both images: the path through the volume,
    // anchored on image 2 as it is listed on every image.
    let path = VolumePathROI(type: .tOPolygon, 0.5, 0.5, NSMakePoint(-16, -16))!
    path.name = "Path"
    path.volumeLength = ["version": NSNumber(value: 1), "id": "path-1", "series": "1.2.3.4.series", "frameOfReference": "1.2.3.4.for",
                         "temporalIndex": NSNumber(value: 0), "smoothed": NSNumber(value: true),
                         "points": [[NSNumber(value: -11), NSNumber(value: -11), NSNumber(value: 0)],
                                    [NSNumber(value: -6), NSNumber(value: -6), NSNumber(value: 5)],
                                    [NSNumber(value: -1), NSNumber(value: -9), NSNumber(value: 5)]]]
    path.originalIndexForAlias = 1
    // Its smoothing is in its payload; a spline flag must not go with it.
    path.isSpline = true
    // A layer is an image: the format has no record for it.
    let layer = make(.tLayerROI, "Overlay", on: pixes[0])
    // A path with one vertex is no path: there is nothing to write.
    let broken = VolumePathROI(type: .tOPolygon, 0.5, 0.5, NSMakePoint(-16, -16))!
    broken.name = "Broken path"
    broken.volumeLength = ["version": NSNumber(value: 1), "id": "path-2", "series": "1.2.3.4.series", "frameOfReference": "1.2.3.4.for",
                           "temporalIndex": NSNumber(value: 0), "smoothed": NSNumber(value: false),
                           "points": [[NSNumber(value: -11), NSNumber(value: -11), NSNumber(value: 0)]]]
    // A path measured on another series of a 4D viewer: the file holds one
    // series, and its reader would refuse the whole file for it.
    let elsewhere = VolumePathROI(type: .tOPolygon, 0.5, 0.5, NSMakePoint(-16, -16))!
    elsewhere.name = "Other path"
    elsewhere.volumeLength = ["version": NSNumber(value: 1), "id": "path-3", "series": "1.2.3.4.other", "frameOfReference": "1.2.3.4.for",
                              "temporalIndex": NSNumber(value: 0), "smoothed": NSNumber(value: false),
                              "points": [[NSNumber(value: -11), NSNumber(value: -11), NSNumber(value: 0)], [NSNumber(value: -6), NSNumber(value: -6), NSNumber(value: 5)]]]
    viewer.rois = [NSMutableArray(array: [NSMutableArray(array: [line, point, text, path, layer, broken, elsewhere]),
                                          NSMutableArray(array: [length, path, broken, elsewhere])])]
}
func clear() { viewer.rois = [NSMutableArray(array: [NSMutableArray(), NSMutableArray()])] }
func slice(_ i: Int) -> [ROI] { (viewer.roiList(0).object(at: i) as! NSArray).map { $0 as! ROI } }
func points(_ roi: ROI?) -> [NSPoint] { (roi?.points ?? NSMutableArray()).map { ($0 as! MyPoint).point } }

// Export.
fill()
let exported = work.appendingPathComponent("rois780.json")
do { try viewer.exportROIInterchange(to: exported) } catch { failures.append("export refused the series: \(error)"); finish() }
let leftOut = viewer.interchangeSeries(includingROIs: true).skippedROIs
check(leftOut.count == 3, "the export left out \(leftOut.count) ROIs, not the layer, the broken path and the other series' path: \(leftOut)")
check(leftOut.contains { $0.contains("\"Overlay\" on image 1") && $0.contains("layer") }, "the export does not say it left the layer out: \(leftOut)")
check(leftOut.contains { $0.contains("\"Broken path\" on image 1") && $0.contains("incomplete geometry") },
      "the export does not say it left out the path without its vertices: \(leftOut)")
check(leftOut.contains { $0.contains("\"Other path\" on image 1") && $0.contains("another series") },
      "the export does not say it left out the path of another series: \(leftOut)")
let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: exported)) as! [String: Any]
let records = (json["images"] as! [[String: Any]]).flatMap { $0["rois"] as! [[String: Any]] }
let textRecord = records.first { $0["type"] as? String == "text" }
let textPoints = textRecord?["points"] as? [[Double]] ?? []
check(textPoints == [[40.5, 22.25]], "the text ROI is exported with points \(textPoints), not its anchor [[40.5, 22.25]]")
check((textRecord?["pointsPatient"] as? [[Double]])?.first == [4, -5.125, 0], "the text ROI's patient point is not its anchor in millimetres")
// The image's position is the centre of its first pixel, (0.5, 0.5) of a ROI's points.
func patientPoint(_ x: Double, _ y: Double, corner: Bool = false) -> [Double] {
    let pix = DCMPix(sop: "1.2.3.4.9", number: 9, z: 50)
    pix.originX = -100; pix.originY = -100; pix.originIsFirstPixelCentre = !corner
    let mark = make(.tMesure, "mark", on: pix)
    mark.points = NSMutableArray(array: [MyPoint(NSMakePoint(x, y))])
    return ViewerROIInterchange.record(for: mark, pix: pix)?.patientPoints.first ?? []
}
check(patientPoint(0.5, 0.5) == [-100, -100, 50], "the centre of the first pixel is at \(patientPoint(0.5, 0.5)), not at the image's position")
check(patientPoint(200.5, 200.5) == [0, 0, 50], "the centre of pixel (200, 200) is at \(patientPoint(200.5, 200.5))")
check(patientPoint(0, 0, corner: true) == [-100, -100, 50], "a plane whose origin is its corner has it at \(patientPoint(0, 0, corner: true))")
check(json["positionRevision"] as? Int == 2, "the document does not say how its millimetres were worked out")
check(json["version"] as? Int == 3, "a document with a path is version \(String(describing: json["version"])), not 3")
let pathRecords = records.filter { $0["volumePath"] != nil }
check(pathRecords.count == 1, "the path is exported \(pathRecords.count) times, not once")
let pathRecord = pathRecords.first ?? [:]
let pathPayload = pathRecord["volumePath"] as? [String: Any] ?? [:]
check(pathPayload["points"] as? [[Double]] == [[-11, -11, 0], [-6, -6, 5], [-1, -9, 5]], "the path's vertices are \(String(describing: pathPayload["points"]))")
check(pathPayload["smoothed"] as? Bool == true && pathPayload["id"] as? String == "path-1", "the path lost its smoothing or identity")
check(pathRecord["typeCode"] as? Int == 10 && pathRecord["isSpline"] == nil, "the path is not an open polygon without a spline flag")
check(pathRecord["points"] as? [[Double]] == [[18, 14], [28, 24], [38, 18]], "the path's preview is \(String(describing: pathRecord["points"])), not its vertices projected on image 2")
check(pathRecord["pointsPatient"] as? [[Double]] == [[-11, -11, 0], [-6, -6, 5], [-1, -9, 5]], "the path's patient points are not its vertices")
let pathImage = (json["images"] as! [[String: Any]]).first { ($0["rois"] as! [[String: Any]]).contains { $0["volumePath"] != nil } }
check(pathImage?["index"] as? Int == 1, "the path is listed under image \(String(describing: pathImage?["index"])), not its anchor, image 2")
check(!records.contains { ["Overlay", "Broken path", "Other path"].contains($0["name"] as? String ?? "") }, "a ROI left out was written")

// Import into the cleared series.
clear()
do {
    try viewer.importROIInterchange(fromPath: exported.path)
} catch {
    failures.append("import refused the exported file: \((error as NSError).localizedDescription)")
    finish()
}
let first = slice(0), second = slice(1)
check(first.map { $0.type } == [.tOPolygon, .t2DPoint, .tText], "image 1 holds \(first.map { $0.type.rawValue }), not polyline, 2D point and text")
check(second.map { $0.type } == [.tMesure], "image 2 holds \(second.map { $0.type.rawValue }), not the Length")
let text = first.first { $0.type == .tText }
check(text?.rect.origin == NSMakePoint(40.5, 22.25), "the text ROI is placed at \(String(describing: text?.rect.origin)), not its anchor (40.5, 22.25)")
check(points(text).isEmpty, "the text ROI got points \(points(text)); its anchor belongs in rect.origin")
check(text?.name == "GSPS label" && text?.comments == "anchored", "the text ROI lost its label or comments")
check(first.first { $0.type == .t2DPoint }?.rect.origin == NSMakePoint(12, 14), "the 2D point moved")
check(points(first.first { $0.type == .tOPolygon }) == [NSMakePoint(10, 10), NSMakePoint(30, 20), NSMakePoint(40, 12)], "the polyline changed")
check(points(second.first) == [NSMakePoint(5, 5), NSMakePoint(20, 5)], "the Length changed")
let importedPaths = viewer.addedVolumeROIs.filter { $0.roi is VolumePathROI }
check(importedPaths.count == 1 && importedPaths.first?.movieIndex == 0, "the import made \(importedPaths.count) paths, not one of time point 1")
let importedPath = importedPaths.first?.roi
let importedVertices = (importedPath?.volumeLength?["points"] as? [[Double]]) ?? []
check(importedVertices == [[-11, -11, 0], [-6, -6, 5], [-1, -9, 5]], "the imported path has vertices \(importedVertices)")
check(importedPath?.volumeLength?["smoothed"] as? Bool == true && importedPath?.isSpline == false && importedPath?.name == "Path",
      "the imported path lost its smoothing or name, or took a spline flag")

// A path record that says it is a spline: its smoothing is in its payload.
var splined = json
splined["images"] = (json["images"] as! [[String: Any]]).map { image -> [String: Any] in
    var image = image
    image["rois"] = (image["rois"] as! [[String: Any]]).map { roi -> [String: Any] in
        var roi = roi
        if roi["volumePath"] != nil { roi["isSpline"] = true }
        return roi
    }
    return image
}
let splinedURL = work.appendingPathComponent("rois-spline.json")
try! JSONSerialization.data(withJSONObject: splined).write(to: splinedURL)
clear(); viewer.addedVolumeROIs = []
do {
    try viewer.importROIInterchange(fromPath: splinedURL.path)
    let splinedPath = viewer.addedVolumeROIs.first { $0.roi is VolumePathROI }?.roi
    check(splinedPath != nil && splinedPath?.isSpline == false, "a path record with a spline flag imported a path that took it")
} catch {
    failures.append("a path record with a spline flag is refused: \((error as NSError).localizedDescription)")
}

// A series with nothing the format holds: the error says why, the first
// reasons listed and the rest counted, so that the alert fits the screen.
let only = ViewerController()
only.pixes = [NSMutableArray(array: pixes)]
only.rois = [NSMutableArray(array: [NSMutableArray(array: (1...6).map { make(.tLayerROI, "Layer \($0)", on: pixes[0]) }), NSMutableArray()])]
do {
    try only.exportROIInterchange(to: work.appendingPathComponent("layers.json"))
    failures.append("a series of layers only was exported")
} catch {
    let lines = (error as NSError).localizedDescription.components(separatedBy: "\n")
    check(lines.first == "None of the ROIs of this series can be exported." && lines.count == 6
          && lines[1].contains("\"Layer 1\"") && lines.last == "… and 2 more.",
          "the refusal of a series of layers reads \(lines)")
}

// An image without calibration has no pixel spacing: what is exported from it is imported back.
let uncalibrated = ViewerController()
let capture = DCMPix(sop: "1.2.3.4.7", number: 1, z: 0)
capture.pixelSpacingX = 0; capture.pixelSpacingY = 0
uncalibrated.pixes = [NSMutableArray(array: [capture])]
let arrow = make(.tArrow, "Arrow", on: capture)
arrow.points = NSMutableArray(array: [MyPoint(NSMakePoint(10, 12.5)), MyPoint(NSMakePoint(30, 20))])
let ellipse = make(.tOval, "Oval", on: capture)
ellipse.rect = NSMakeRect(20, 24, 5, 7)
uncalibrated.rois = [NSMutableArray(array: [NSMutableArray(array: [arrow, ellipse])])]
let captureURL = work.appendingPathComponent("capture.json")
do {
    try uncalibrated.exportROIInterchange(to: captureURL)
    uncalibrated.rois = [NSMutableArray(array: [NSMutableArray()])]
    try uncalibrated.importROIInterchange(fromPath: captureURL.path)
    let back = (uncalibrated.roiList(0).object(at: 0) as! NSArray).map { $0 as! ROI }
    check(back.map { $0.type } == [.tArrow, .tOval] && points(back.first) == [NSMakePoint(10, 12.5), NSMakePoint(30, 20)]
          && back.last?.rect == NSMakeRect(20, 24, 5, 7), "an image without calibration gets back \(back.map { ($0.type.rawValue, points($0), $0.rect) })")
} catch {
    failures.append("the ROIs of an image without calibration are not imported back: \((error as NSError).localizedDescription)")
}
if let text = try? String(contentsOf: captureURL, encoding: .utf8) {
    for (what, spacing) in [("a negative spacing", "-0.5, -0.5"), ("one spacing of 0", "0.5, 0"), ("the other", "0, 0.5"), ("a spacing without end", "1e999, 1e999"), ("one value", "0")] {
        let damaged = text.replacingOccurrences(of: #"("pixelSpacing" : \[)[^\]]*"#, with: "$1" + spacing, options: .regularExpression)
        do {
            _ = try ROIInterchange.decode(Data(damaged.utf8))
            failures.append("\(what) is taken")
        } catch {
            let reason = (error as NSError).localizedDescription
            check(damaged != text && !reason.isEmpty && (spacing.contains("e999") || reason.contains("invalid pixel spacing")), "\(what) is refused with \(reason)")
        }
    }
}

// A brush, partly out of the image, and the same file with sides and origins no image has.
let painted = ViewerController()
painted.pixes = [NSMutableArray(array: [pixes[0]])]
var paint: [UInt8] = [0, 255, 255, 255, 0, 255]
let brush: ROI = ROI(texture: &paint, textWidth: 3, textHeight: 2, textName: "Brush", positionX: -1, positionY: 62, spacingX: 0.5, spacingY: 0.5, imageOrigin: .zero)
painted.rois = [NSMutableArray(array: [NSMutableArray(array: [brush])])]
let brushURL = work.appendingPathComponent("brush.json")
do {
    try painted.exportROIInterchange(to: brushURL)
    painted.rois = [NSMutableArray(array: [NSMutableArray()])]
    try painted.importROIInterchange(fromPath: brushURL.path)
    let back = (painted.roiList(0).object(at: 0) as! NSArray).map { $0 as! ROI }
    check(back.count == 1 && back[0].type == .tPlain && back[0].textureWidth == 3 && back[0].textureHeight == 2
          && back[0].textureUpLeftCornerX == -1 && back[0].textureUpLeftCornerY == 62
          && Array(UnsafeBufferPointer(start: back[0].textureBuffer, count: 6)) == paint, "the brush comes back as \(back)")
} catch {
    failures.append("a brush is not imported back: \((error as NSError).localizedDescription)")
}
let brushFile = try! JSONSerialization.jsonObject(with: Data(contentsOf: brushURL)) as! [String: Any]
/// The reason the file is refused for with other values in its brush, and that of the inspection before an import.
func refusal(_ values: [String: Any]) -> [String] {
    var file = brushFile
    file["images"] = (brushFile["images"] as! [[String: Any]]).map { image -> [String: Any] in
        var image = image
        image["rois"] = (image["rois"] as! [[String: Any]]).map { roi -> [String: Any] in
            var roi = roi
            roi["brush"] = (roi["brush"] as! [String: Any]).merging(values) { $1 }
            return roi
        }
        return image
    }
    let data = try! JSONSerialization.data(withJSONObject: file)
    let inspected = ROIArchiveFormat.inspectJSON(data)
    do { _ = try ROIInterchange.decode(data); return ["taken"] } catch let error as ROIInterchangeError where error.code == .invalidROI {
        return [error.reason, inspected.canImport ? "inspected as good" : inspected.reason]
    } catch { return ["\(error)"] }
}
for (width, height) in [(1 << 40, 1 << 40), (1 << 62, 4), (65536, 1), (1, 65536), (0, 0), (-3, -2)] {
    let reasons = refusal(["width": width, "height": height, "maskBase64": Data(count: max(0, min(width, 65536) * min(height, 1))).base64EncodedString()])
    check(reasons.count == 2 && reasons.allSatisfy { $0.contains("mask size does not match \(width)x\(height)") }, "a brush of \(width) x \(height): \(reasons)")
}
for (key, value) in [("originX", 1 << 32), ("originY", -(1 << 32) - 5), ("originX", (1 << 24) + 1), ("originY", Int.min)] {
    let reasons = refusal([key: value])
    check(reasons.count == 2 && reasons.allSatisfy { $0.contains("origin is too far") }, "a brush with \(key) \(value): \(reasons)")
}
check(refusal(["originX": 1 << 24]) == ["taken"], "a brush at the limit is refused")

// A file written before the fix: the text ROI has no position left.
var legacy = json
legacy["images"] = (json["images"] as! [[String: Any]]).map { image -> [String: Any] in
    var image = image
    image["rois"] = (image["rois"] as! [[String: Any]]).map { roi -> [String: Any] in
        var roi = roi
        if roi["type"] as? String == "text" { roi["points"] = []; roi.removeValue(forKey: "pointsPatient") }
        return roi
    }
    return image
}
let legacyURL = work.appendingPathComponent("rois722.json")
try! JSONSerialization.data(withJSONObject: legacy).write(to: legacyURL)
clear()
do {
    try viewer.importROIInterchange(fromPath: legacyURL.path)
    check(slice(0).map { $0.type } == [.tOPolygon, .t2DPoint] && slice(1).map { $0.type } == [.tMesure],
          "an old file without the text position imports \(slice(0).map { $0.type.rawValue }) + \(slice(1).map { $0.type.rawValue })")
    let decoded = try ROIInterchange.decode(Data(contentsOf: legacyURL))
    let skipped = decoded.responds(to: NSSelectorFromString("skippedROIs")) ? decoded.value(forKey: "skippedROIs") as? [String] ?? [] : []
    check(skipped.count == 1 && skipped[0].contains("GSPS label"), "the skipped text ROI is not reported: \(skipped)")
} catch {
    failures.append("an old file whose text ROI has no position is refused whole: \((error as NSError).localizedDescription)")
}

if failures.isEmpty {
    print("PASS: polyline, 2D point, text label, Length and a path through the volume survive export and import; a layer, a path without vertices and a path of another series are left out and said, capped when many; a path takes no spline flag either way; a positionless text label from an old file is skipped and reported; an image without calibration gets its ROIs back; a brush comes back whole, and one with sides or an origin no image has is refused")
}
finish()
'''

if not shutil.which('xcrun'):
    print('SKIP: xcrun is not available')
    sys.exit(2)

with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    for name in sources:
        (tmp / name).write_bytes(read(name))
    (tmp / 'Doubles.swift').write_text(doubles + roi_slices())
    (tmp / 'main.swift').write_text(main)
    # The viewer and its ROI code are on the main actor, as the harness's top-level code is.
    build = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', '-default-isolation', 'MainActor',
                            *isix_modules.module_flags('IsiXROI', tmp / 'modules'),
                            *[str(tmp / n) for n in sources],
                            str(tmp / 'Doubles.swift'), str(tmp / 'main.swift'), '-o', str(tmp / 'harness')],
                           capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stdout + build.stderr)
        print('FAIL: the harness does not compile')
        sys.exit(1)
    run = subprocess.run([str(tmp / 'harness'), str(tmp)], capture_output=True, text=True)
    print(run.stdout.strip())
    if run.returncode != 0:
        if run.stderr.strip():
            print(run.stderr.strip()[-2000:])
        sys.exit(1)
