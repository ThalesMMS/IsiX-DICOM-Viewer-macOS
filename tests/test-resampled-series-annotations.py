#!/usr/bin/env python3
"""The viewer of a registered or resampled series tells what its values are.

ITKTransform's -createNewViewerWithBuffer:length:resampleOnViewer:rescale:,
which Registration and Resample both end in, makes the images of the new series
from copies of the reference's. The lines of the corners are built when an image
is read from its file, and these have their pixels already, so the lines have to
come from the moving series and stay. So do the modality, the unit and the SUV of
its values, which are not the reference's. The real ITKTransform+Viewer.swift and
DCMPix+SUV.swift, the real annotations members of DCMPix+Annotations.swift, and
from DCMPix.swift and DCMPix+ImageAttributes.swift the SUV fields, their copy and
the shutter, are compiled over doubles of the image, the viewer and the alert. It
is checked that:

* every image made has the lines of the moving series, those the reference has
  replaced, in a dictionary of its own: emptying that of one image changes
  neither the others nor the moving series;
* the fields the view reads as it draws (position, thickness, location,
  orientation, spacing) are those of the reference's slice, not the moving's;
* the DICOM fields of the lines that say where an image is and what its grid is
  (thickness, position, location, number, orientation, pixel spacing, spacing
  between slices, rows, columns), which the real reading of a layout notes, are
  those of the slice, or empty; the planes of the 3D MPR, of the curved MPR and of
  the orthogonal MPR, whose place changes, have them empty; a series whose plane
  was changed, reoriented or resampled, and the empty slices that fill a gap, ask
  for them with their new geometry; the slices of a reduced series tell their new
  interval and keep their number; the other fields and a layout without them stay;
* an image turned in its own plane tells its new corner, axes, spacing, rows and
  columns, keeps the number, the thickness, the location and what the file does
  not say, and has what it had when it is turned back; a copy of it keeps its own;
* the window is the moving series';
* a PET resampled on a CT, a MR on a CT and a CT on a PET or a MR keep their own
  modality, repetition and echo times, image type, unit, rescale and SUV, take the place, the interval and (when
  rescaled) the matrix of the reference, have no shutter of the reference's, and
  measure the range of their own values;
* on the grid of an ultrasound series, an image has none of its calibrated regions
  and says that its scale is not theirs; that series keeps them;
* the new viewer, opened in place of the moving series' or beside it with the
  Option key, is marked post-processed before it is given a window or a
  registration, and neither of the two source viewers is: its pixels are no
  file's, so a revert or a key image would go to the moving series' first image.

    python3 tests/test-resampled-series-annotations.py [<git revision>]

A revision reads the application's files from it instead of the tree: the negative control.
"""
import importlib.util
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import isix_modules  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SKIPPED = 2
wiring_failed = False
revision = sys.argv[1] if len(sys.argv) > 1 else None
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def read(path):
    if revision:
        data = subprocess.run(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout
    else:
        data = (ROOT / path).read_bytes()
    return data.decode('utf-8', errors='replace')


def member(source, signature):
    """The declaration of `signature`, from its line through its closing brace."""
    code = indicator.swift_code(source)
    at = source.rindex('\n', 0, source.index(signature)) + 1
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


DOUBLES = r'''
import Cocoa
import IsiXDICOMFile
import IsiXImaging

enum HorosObjCException { static func locked(_ lock: NSRecursiveLock, _ body: () -> Void) { lock.lock(); body(); lock.unlock() } }
enum DCMPixParsedFileCache { static let lock = NSRecursiveLock() }
enum HorosAlertPanel {
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) {}
}
enum ViewerPreferences { static let autoTiling = 0 }
enum TemporaryPreferenceWork { static func during(_ key: Int, at value: Bool, _ body: () -> Void) { body() } }

/// An image with the fields the new series takes from one series or the other.
class DCMPix: NSObject, NSCopying {
    var pwidth = 2, pheight = 2, fImage: UnsafeMutablePointer<Float>?
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0
    var originX = 0.0, originY = 0.0, originZ = 0.0, sliceThickness = 0.0, sliceLocation = 0.0, sliceInterval = 0.0, orientation: [Double] = []
    var wl: Float = 0, ww: Float = 0, savedWL: Float = 0, savedWW: Float = 0
    var minValueOfSeries: Float = 0, maxValueOfSeries: Float = 0, gantryTiltDegrees: Float?
    var isRGB: Bool { horos_isRGB }
    var repetitiontime: String?, echotime: String?, imageType: String?
    var imageObjectID: NSObject?, srcFile: String?, yearOld: String?, yearOldAcquisition: String?
    // The number of the pixels, for the commits of the plug-ins: read by none here.
    func renewPixelsVersion() {}
STORAGE
MEMBERS
    override init() {}
    func copy(with zone: NSZone? = nil) -> Any {
        let c = DCMPix()
        c.pwidth = pwidth; c.pheight = pheight; c.pixelSpacingX = pixelSpacingX; c.pixelSpacingY = pixelSpacingY
        c.originX = originX; c.originY = originY; c.originZ = originZ
        c.sliceThickness = sliceThickness; c.sliceLocation = sliceLocation; c.sliceInterval = sliceInterval; c.orientation = orientation
        c.annotationsDictionary = annotationsDictionary; c.annotationsDBFields = annotationsDBFields
        c.minValueOfSeries = minValueOfSeries; c.maxValueOfSeries = maxValueOfSeries; c.modalityString = modalityString
        c.repetitiontime = repetitiontime; c.echotime = echotime; c.imageType = imageType
        c.gantryTiltDegrees = gantryTiltDegrees
        c.horos_usRegions = horos_usRegions; c.measurementScaleSource = measurementScaleSource
        copyShutter(to: c)
        fill(c)
        return c
    }
    private func fill(_ copy: DCMPix) {
COPIED
    }
    func kill8bitsImage() {}
    func changeWLWW(_ l: Float, _ w: Float) { wl = l; ww = w }
    func checkLoad() {}
    func orientationDouble(_ c: UnsafeMutablePointer<Double>!) { for (i, cosine) in orientation.enumerated() { c[i] = cosine } }
ANNOTATIONS
}

// What the reading of a layout asks of the application: a parsed file, the layouts and the formats of dates.
struct DCMAttribute { let vr: String, values: [Any]? }
struct DICOMAttributeTag: Hashable { let group: Int32, element: Int32 }
final class DCMObject {
    let attributes: [DICOMAttributeTag: DCMAttribute]
    init(_ attributes: [DICOMAttributeTag: DCMAttribute]) { self.attributes = attributes }
    func attribute(for tag: DICOMAttributeTag) -> DCMAttribute? { attributes[tag] }
}
enum DCMPixSettings { nonisolated(unsafe) static var customImageAnnotations: NSDictionary? }
enum AnnotationDatabaseFields { static func key(field: String?, level: String?) -> String { "\(field ?? "") \(level ?? "")" } }
let DCMPixAnnotationPatientNamePrefix = "PN"
enum BrowserController {
    static func compressionString(_ value: String?) -> String? { value }
    static func dateTime(withSecondsFormat date: Date) -> String { "" }
    static func time(withSecondsFormat date: Date) -> String { "" }
}
extension UserDefaults { static func dateFormatter() -> DateFormatter { DateFormatter() } }
FILE

class ViewerController: NSObject {
    let pixes: NSMutableArray, files: NSMutableArray, window: NSWindow? = nil
    nonisolated(unsafe) static var made: ViewerController?
    init(_ pixes: NSMutableArray, _ files: NSMutableArray) { self.pixes = pixes; self.files = files }
    static func newWindow(_ p: NSMutableArray, _ f: NSMutableArray, _ v: NSData) -> ViewerController? { made = ViewerController(p, f); return made }
    static func newWindow(_ p: NSMutableArray, _ f: NSMutableArray, _ v: NSData, frame: NSRect) -> ViewerController? {
        let viewer = newWindow(p, f, v)
        viewer?.replaces = true
        return viewer
    }
    var replaces = false, marked = false, markedFirst = true
    func setPostprocessed(_ v: Bool) { marked = v }
    func pixList() -> NSMutableArray! { pixes }
    func fileList() -> NSMutableArray! { files }
    func setWL(_ wl: Float, ww: Float) { markedFirst = markedFirst && marked }
    func propagateSettings() {}
    func setRegisteredViewer(_ viewer: ViewerController?) { markedFirst = markedFirst && marked }
}
class ITKTransform: NSObject {
    let originalViewer: ViewerController?
    init(_ viewer: ViewerController) { originalViewer = viewer }
}
'''

MAIN = r'''
var failures: [String] = []
func check(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }
_ = NSApplication.shared

func lines(_ name: String) -> NSMutableDictionary {
    ["TopRight": [[name, "ID"]], "TopLeft": [["Window Level / Window Width"]], "LowerLeft": [["Image Position"], ["Thickness / Location / Position"]],
     "MiddleLeft": [["Orientation"]]]
}
func series(_ name: String, count: Int, thickness: Double, orientation: [Double]) -> ViewerController {
    let pixes = NSMutableArray()
    for i in 0..<count {
        let pix = DCMPix()
        pix.originZ = thickness * Double(i); pix.sliceLocation = pix.originZ; pix.sliceThickness = thickness
        pix.pixelSpacingX = thickness / 2; pix.pixelSpacingY = thickness / 2
        pix.orientation = orientation; pix.wl = Float(thickness * 10); pix.ww = Float(thickness * 100)
        pix.annotationsDictionary = lines(name)
        pix.annotationsDBFields = ["study.name": name]
        pixes.add(pix)
    }
    return ViewerController(pixes, NSMutableArray(array: (0..<count).map { "\(name) \($0)" }))
}

let moving = series("MOVING", count: 2, thickness: 5, orientation: [0, 1, 0, 0, 0, 1])
let reference = series("REFERENCE", count: 3, thickness: 2, orientation: [1, 0, 0, 0, 1, 0])
let length = 3 * 4 * MemoryLayout<Float>.size
let voxels = calloc(1, length)!.assumingMemoryBound(to: Float.self)
let viewer = ITKTransform(moving).createNewViewer(withBuffer: voxels, length: length, resampleOnViewer: reference)
let made = viewer?.pixList() as? [DCMPix] ?? [], slices = reference.pixList() as! [DCMPix]
check(made.count == 3, "the new series has \(made.count) images")
for (i, (pix, slice)) in zip(made, slices).enumerated() {
    check(pix.annotationsDictionary == lines("MOVING"), "image \(i) has the lines \(String(describing: pix.annotationsDictionary))")
    check(pix.annotationsDBFields == ["study.name": "MOVING"], "image \(i) has the database fields \(String(describing: pix.annotationsDBFields))")
    check(pix.originZ == slice.originZ && pix.sliceThickness == 2 && pix.sliceLocation == slice.sliceLocation
          && pix.orientation == slice.orientation && pix.pixelSpacingX == 1, "image \(i) is not placed as the reference's slice")
    check(pix.wl == 50 && pix.ww == 500, "image \(i) has the window \(pix.wl) \(pix.ww)")
}
made.first?.reloadAnnotations()
check(made.dropFirst().allSatisfy { $0.annotationsDictionary == lines("MOVING") }
      && (moving.pixList() as! [DCMPix]).allSatisfy { $0.annotationsDictionary == lines("MOVING") }, "the images share one dictionary")

/// Three slices of a series of `modality`, as it is read: a PET not converted
/// has what its SUV needs, only a CT has Hounsfield units.
func typed(_ modality: String, count: Int, matrix: Int) -> ViewerController {
    let viewer = series(modality, count: count, thickness: Double(matrix), orientation: [1, 0, 0, 0, 1, 0])
    for case let pix as DCMPix in viewer.pixList() {
        (pix.pwidth, pix.pheight, pix.sliceInterval) = (matrix, matrix, Double(matrix))
        pix.modalityString = modality
        (pix.repetitiontime, pix.echotime, pix.imageType) = modality == "MR" ? ("550", "9.1", "ORIGINAL\\PRIMARY") : (nil, nil, "DERIVED\\\(modality)")
        (pix.minValueOfSeries, pix.maxValueOfSeries) = (-Float(matrix), Float(matrix))
        pix.shutterRect = NSRect(x: 0, y: 0, width: 1, height: 1)
        pix.shutterEnabled = true
        switch modality {
        case "CT": (pix.rescaleType, pix.slope, pix.offset) = ("HU", 1, -1024)
        case "PT":
            (pix.rescaleType, pix.slope, pix.offset, pix.units, pix.decayCorrection) = ("BQML", 2.5, 3, "BQML", "START")
            (pix.patientsWeight, pix.halflife, pix.radionuclideTotalDose, pix.decayFactor) = (70, 6586.2, 3.7e8, 1.2)
            pix.acquisitionTime = Date(timeIntervalSinceReferenceDate: 3600)
            pix.radiopharmaceuticalStartTime = Date(timeIntervalSinceReferenceDate: 0)
            pix.computeTotalDoseCorrected()
            pix.checkSUV()
        default: (pix.rescaleType, pix.slope, pix.offset) = ("US", 1, 0)
        }
    }
    return viewer
}

for (kind, base) in [("PT", "CT"), ("MR", "CT"), ("CT", "PT"), ("CT", "MR")] {
    for rescale in [true, false] {
        let what = "\(kind) on \(base), \(rescale ? "rescaled" : "not rescaled")"
        let moving = typed(kind, count: 2, matrix: 2), reference = typed(base, count: 3, matrix: 4)
        let source = moving.pixList().firstObject as! DCMPix, matrix = rescale ? 4 : 2
        check(source.hasSUV == (kind == "PT") && (source.bodyWeightScale != nil) == (kind == "PT"), "\(what): the moving series is not what it should be")
        let length = 3 * matrix * matrix * MemoryLayout<Float>.size
        let voxels = calloc(1, length)!.assumingMemoryBound(to: Float.self)
        let viewer = ITKTransform(moving).createNewViewer(withBuffer: voxels, length: length, resampleOnViewer: reference, rescale: rescale)
        let made = viewer?.pixList() as? [DCMPix] ?? []
        check(made.count == 3, "\(what): \(made.count) images")
        for (i, (pix, slice)) in zip(made, reference.pixList() as! [DCMPix]).enumerated() {
            let image = "\(what), image \(i)"
            check(pix.modalityString == kind, "\(image): modality \(pix.modalityString ?? "none")")
            check(pix.repetitiontime == source.repetitiontime && pix.echotime == source.echotime && pix.imageType == source.imageType,
                  "\(image): TR \(pix.repetitiontime ?? "none"), TE \(pix.echotime ?? "none"), type \(pix.imageType ?? "none")")
            check(pix.rescaleType == source.rescaleType && pix.units == source.units,
                  "\(image): rescale type \(pix.rescaleType ?? "none"), units \(pix.units ?? "none")")
            check(pix.slope == source.slope && pix.offset == source.offset, "\(image): rescale \(pix.slope) \(pix.offset)")
            check(pix.hasSUV == source.hasSUV && pix.bodyWeightScale == source.bodyWeightScale,
                  "\(image): SUV \(pix.hasSUV), scale \(String(describing: pix.bodyWeightScale)) for \(String(describing: source.bodyWeightScale))")
            check(pix.minValueOfSeries == 0 && pix.maxValueOfSeries == 0, "\(image): has the range of a series that is not its own")
            check(!pix.shutterEnabled && pix.shutterRect == .zero && pix.shutterPolygonal == nil, "\(image): has the reference's shutter")
            check(pix.originZ == slice.originZ && pix.sliceInterval == slice.sliceInterval && pix.orientation == slice.orientation,
                  "\(image): is not placed as the reference's slice")
            check(pix.pwidth == matrix && pix.pheight == matrix && pix.fImage == voxels + i * matrix * matrix
                  && pix.pixelSpacingX == (rescale ? slice : source).pixelSpacingX, "\(image): matrix or voxels")
        }
    }
}

// The mark of a gantry tilt correction is that of the volume shown, not of the series that gives the grid.
for (tilt, gridTilt) in [(nil, 20), (20, nil)] as [(Float?, Float?)] {
    let moving = typed("MR", count: 2, matrix: 2), reference = typed("CT", count: 3, matrix: 4)
    for case let pix as DCMPix in moving.pixList() { pix.gantryTiltDegrees = tilt }
    for case let pix as DCMPix in reference.pixList() { pix.gantryTiltDegrees = gridTilt }
    let voxels = calloc(3 * 16, MemoryLayout<Float>.size)!.assumingMemoryBound(to: Float.self)
    let viewer = ITKTransform(moving).createNewViewer(withBuffer: voxels, length: 3 * 16 * 4, resampleOnViewer: reference)
    let made = viewer?.pixList() as? [DCMPix] ?? []
    check(made.count == 3 && made.allSatisfy { $0.gantryTiltDegrees == tilt },
          "a series corrected by \(tilt ?? 0) degrees, on the grid of one corrected by \(gridTilt ?? 0), says \(made.map(\.gantryTiltDegrees))")
}

// The calibrated regions of an ultrasound series that gives the grid stay with it. Its lengths come from the
// spacing the series was resampled with, which has the source it had unless that was a region.
for (scale, now) in [(.ultrasound, .unknown), (.manual, .manual), (.calibrated, .calibrated)] as [(ImageScaleSource, ImageScaleSource)] {
    for rescale in [true, false] {
        let moving = typed("CT", count: 2, matrix: 2), reference = typed("US", count: 3, matrix: 4), region = USRegion()
        for case let pix as DCMPix in reference.pixList() { (pix.horos_usRegions, pix.measurementScaleSource) = ([region], scale) }
        let voxels = calloc(3 * 16, MemoryLayout<Float>.size)!.assumingMemoryBound(to: Float.self)
        let viewer = ITKTransform(moving).createNewViewer(withBuffer: voxels, length: 3 * 16 * 4, resampleOnViewer: reference, rescale: rescale)
        let made = viewer?.pixList() as? [DCMPix] ?? []
        check(made.count == 3 && made.allSatisfy { ($0.horos_usRegions?.count ?? 0) == 0 && $0.measurementScaleSource == now },
              "on the grid of an ultrasound series (\(scale)) the images have \(made.map { $0.horos_usRegions?.count ?? 0 }) regions, \(made.map(\.measurementScaleSource))")
        check((reference.pixList() as! [DCMPix]).allSatisfy { $0.horos_usRegions == [region] && $0.measurementScaleSource == scale },
              "the ultrasound series lost its regions")
    }
}

// The command's own matrix when the series keeps its pixel spacing: as many pixels as cover the reference.
do {
    let moving = typed("PT", count: 2, matrix: 2), reference = typed("CT", count: 3, matrix: 4)
    let (width, height) = (7, 5), length = 3 * width * height * MemoryLayout<Float>.size
    let voxels = calloc(1, length)!.assumingMemoryBound(to: Float.self)
    let viewer = ITKTransform(moving).createNewViewer(withBuffer: voxels, length: length, resampleOnViewer: reference, movingMatrix: (width, height))
    let made = viewer?.pixList() as? [DCMPix] ?? [], source = moving.pixList().firstObject as! DCMPix
    check(made.count == 3, "the covering series has \(made.count) images")
    for (i, (pix, slice)) in zip(made, reference.pixList() as! [DCMPix]).enumerated() {
        check(pix.pwidth == width && pix.pheight == height && pix.fImage == voxels + i * width * height
              && pix.pixelSpacingX == source.pixelSpacingX && pix.pixelSpacingY == source.pixelSpacingY
              && pix.originZ == slice.originZ, "image \(i) of the covering series: matrix, voxels, spacing or place")
    }
}

for option in [false, true] {
    let moving = typed("MR", count: 2, matrix: 2), reference = typed("CT", count: 3, matrix: 4)
    let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: option ? .option : [], timestamp: 0,
                                   windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!
    NSApp.postEvent(event, atStart: true)
    _ = NSApp.nextEvent(matching: .applicationDefined, until: nil, inMode: .default, dequeue: true)
    let voxels = calloc(3 * 16, MemoryLayout<Float>.size)!.assumingMemoryBound(to: Float.self)
    let viewer = ITKTransform(moving).createNewViewer(withBuffer: voxels, length: 3 * 16 * 4, resampleOnViewer: reference)
    let what = option ? "opened with the Option key" : "opened in place of the moving series"
    check(viewer?.replaces == !option, "the viewer was not \(what)")
    check(viewer?.marked == true && viewer?.markedFirst == true, "the viewer \(what) is not marked post-processed")
    check(!moving.marked && !reference.marked, "a source viewer was marked post-processed (\(what))")
}

// A layout with the fields of the place and of the grid, alone in a line, after a typed text and beside the patient's ID.
func dicom(_ group: Int, _ element: Int) -> [String: Any] { ["type": "DICOM", "group": group, "element": element] }
func typedText(_ text: String) -> [String: Any] { ["type": "Manual", "field": text] }
func layout(_ positions: [String: [[[String: Any]]]]) -> NSDictionary { ["Default": positions.mapValues { $0.map { ["fullContent": $0] } }] }
let window: [String: Any] = ["type": "Special", "field": "Window Level / Window Width"]
let parsed = DCMObject([DICOMAttributeTag(group: 0x10, element: 0x10): DCMAttribute(vr: "PN", values: ["DOE"]),
                        DICOMAttributeTag(group: 0x10, element: 0x20): DCMAttribute(vr: "LO", values: ["ID7"]),
                        DICOMAttributeTag(group: 0x8, element: 0x103e): DCMAttribute(vr: "LO", values: ["T1"]),
                        DICOMAttributeTag(group: 0x18, element: 0x50): DCMAttribute(vr: "DS", values: ["5"]),
                        DICOMAttributeTag(group: 0x20, element: 0x32): DCMAttribute(vr: "DS", values: ["1", "2", "3.5"]),
                        DICOMAttributeTag(group: 0x20, element: 0x1041): DCMAttribute(vr: "DS", values: ["77"]),
                        DICOMAttributeTag(group: 0x20, element: 0x13): DCMAttribute(vr: "IS", values: [NSNumber(value: 9)]),
                        DICOMAttributeTag(group: 0x20, element: 0x37): DCMAttribute(vr: "DS", values: ["0", "1", "0", "0", "0", "-1"]),
                        DICOMAttributeTag(group: 0x28, element: 0x30): DCMAttribute(vr: "DS", values: ["0.7", "0.7"]),
                        DICOMAttributeTag(group: 0x18, element: 0x88): DCMAttribute(vr: "DS", values: ["4.5"]),
                        DICOMAttributeTag(group: 0x28, element: 0x10): DCMAttribute(vr: "US", values: [NSNumber(value: 512)]),
                        DICOMAttributeTag(group: 0x28, element: 0x11): DCMAttribute(vr: "US", values: [NSNumber(value: 256)])])
func readSeries(_ template: NSDictionary) -> ViewerController {
    DCMPixSettings.customImageAnnotations = template
    let viewer = series("READ", count: 2, thickness: 5, orientation: [0, 1, 0, 0, 0, 1])
    for case let pix as DCMPix in viewer.pixList() {
        pix.annotationsDictionary = [:]
        pix.loadCustomImageAnnotationsPapyLink(-1, dcmLink: parsed)
    }
    return viewer
}
let placed = readSeries(layout(["TopLeft": [[dicom(0x10, 0x10)], [dicom(0x10, 0x20), dicom(0x20, 0x13)], [dicom(0x8, 0x103e)]],
                                "LowerLeft": [[typedText("Thickness"), dicom(0x18, 0x50)], [dicom(0x20, 0x32)], [dicom(0x20, 0x1041)],
                                              [typedText("No."), dicom(0x20, 0x13)], [window]],
                                "TopRight": [[dicom(0x20, 0x37)], [dicom(0x28, 0x30)], [dicom(0x18, 0x88)], [dicom(0x28, 0x10), dicom(0x28, 0x11), dicom(0x10, 0x20)]]]))
let source = placed.pixList().firstObject as! DCMPix, windowText = "Window Level / Window Width"
let read: NSDictionary = ["TopLeft": [["PNDOE"], ["ID7", "9"], ["T1"]],
                          "LowerLeft": [["Thickness ", "5"], ["1 / 2 / 3.5"], ["77"], ["No. ", "9"], [windowText]],
                          "TopRight": [["0 / 1 / 0 / 0 / 0 / -1"], ["0.7 / 0.7"], ["4.5"], ["512", "256", "ID7"]]]
check(source.annotationsDictionary == read, "the layout reads \(source.annotationsDictionary!)")
for case let slice as DCMPix in reference.pixList() { (slice.pwidth, slice.pixelSpacingY, slice.sliceInterval) = (3, 1.5, -2) }
let grid = ITKTransform(placed).createNewViewer(withBuffer: calloc(1, length)!.assumingMemoryBound(to: Float.self), length: length, resampleOnViewer: reference)
let gridImages = grid?.pixList() as? [DCMPix] ?? []
check(gridImages.count == 3, "the series of the layout has \(gridImages.count) images")
for (i, pix) in gridImages.enumerated() {
    let own: NSDictionary = ["TopLeft": [["PNDOE"], ["ID7", "-"], ["T1"]],
                             "LowerLeft": [["Thickness ", "2"], ["0 / 0 / \(2 * i)"], ["\(2 * i)"], [windowText]],
                             "TopRight": [["1 / 0 / 0 / 0 / 1 / 0"], ["1.5 / 1"], ["2"], ["2", "3", "ID7"]]]
    check(pix.annotationsDictionary == own, "image \(i) of the new series says \(pix.annotationsDictionary!)")
}
let empty: NSDictionary = ["TopLeft": [["PNDOE"], ["ID7", "-"], ["T1"]], "LowerLeft": [[windowText]], "TopRight": [["-", "-", "ID7"]]]
for (name, from) in [("the series read", source), ("the resampled series", gridImages.last ?? source)] {
    let plane = DCMPix()
    (plane.originZ, plane.sliceThickness) = (3, 1)
    plane.takeAnnotations(from: from, placed: false)
    check(plane.annotationsDictionary == empty, "a plane cut in \(name) says \(plane.annotationsDictionary!)")
}
let keptSlice = DCMPix()
(keptSlice.originZ, keptSlice.sliceLocation, keptSlice.sliceThickness, keptSlice.sliceInterval) = (3, 3, 5, 9)
(keptSlice.pwidth, keptSlice.pheight, keptSlice.pixelSpacingX, keptSlice.pixelSpacingY, keptSlice.orientation) = (4, 2, 1, 1, [1, 0, 0, 0, 1, 0, 0, 0, 1])
keptSlice.takeAnnotations(from: source, placed: true, numbered: true)
let kept: NSDictionary = ["TopLeft": [["PNDOE"], ["ID7", "9"], ["T1"]],
                          "LowerLeft": [["Thickness ", "5"], ["0 / 0 / 3"], ["3"], ["No. ", "9"], [windowText]],
                          "TopRight": [["1 / 0 / 0 / 0 / 1 / 0"], ["1 / 1"], ["9"], ["2", "4", "ID7"]]]
check(keptSlice.annotationsDictionary == kept, "a slice of a reduced series says \(keptSlice.annotationsDictionary!)")
check(source.annotationsDictionary == read, "the source lost its own fields: \(source.annotationsDictionary!)")

// Turned a quarter in its plane and back, with the rounding of the way. The transform of the 2D viewer gives the geometry.
let turned = DCMPix()
turned.annotationsDictionary = source.annotationsDictionary
func place(_ pix: DCMPix, _ position: [Double], _ orientation: [Double], _ spacing: (Double, Double), _ size: (Int, Int)) {
    (pix.originX, pix.originY, pix.originZ, pix.orientation) = (position[0], position[1], position[2], orientation)
    (pix.pixelSpacingX, pix.pixelSpacingY, pix.pwidth, pix.pheight) = (spacing.0, spacing.1, size.0, size.1)
}
let beforeTurning = turned.copy() as! DCMPix
place(turned, [1, 2, -354.2], [0, 0, 1, 0, 1, 0, -1, 0, 0], (0.7, 0.7), (512, 256))
turned.turnAnnotations()
let turnedLines: NSDictionary = ["TopLeft": [["PNDOE"], ["ID7", "9"], ["T1"]],
                                 "LowerLeft": [["Thickness ", "5"], ["1 / 2 / -354.2"], ["77"], ["No. ", "9"], [windowText]],
                                 "TopRight": [["0 / 0 / 1 / 0 / 1 / 0"], ["0.7 / 0.7"], ["4.5"], ["256", "512", "ID7"]]]
check(turned.annotationsDictionary == turnedLines, "a turned image says \(turned.annotationsDictionary!)")
check(beforeTurning.annotationsDictionary == read && source.annotationsDictionary == read, "turning an image changed the lines of another")
place(turned, [1, 2.0000000000001, 3.5], [1e-17, 1, 0, 0, 0, -1, -1, 0, 0], (0.7, 0.7), (256, 512))
turned.turnAnnotations()
check(turned.annotationsDictionary == read, "an image turned back says \(turned.annotationsDictionary!)")

// The factory's layout has no DICOM field of the place: the same lines, which the curved MPR adds its own to and takes off.
let factory = readSeries(layout(["TopLeft": [[dicom(0x10, 0x10)]], "LowerLeft": [[["type": "Special", "field": "Thickness / Location / Position"]]]]))
let factorySource = factory.pixList().firstObject as! DCMPix, factoryPlane = DCMPix()
factoryPlane.takeAnnotations(from: factorySource, placed: false)
check(factoryPlane.annotationsDictionary == factorySource.annotationsDictionary && factoryPlane.annotationsDictionary["TopLeft"] is NSMutableArray,
      "the factory's layout says \(factoryPlane.annotationsDictionary!)")
factoryPlane.turnAnnotations()
check(factoryPlane.annotationsDictionary == factorySource.annotationsDictionary && factoryPlane.annotationsDictionary["TopLeft"] is NSMutableArray,
      "the factory's layout of a turned image says \(factoryPlane.annotationsDictionary!)")

for failure in failures { print("FAIL: \(failure)") }
exit(failures.isEmpty ? 0 : 1)
'''

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)

annotations = read('Horos/Sources/DCMPix+Annotations.swift')
taken = '\n'.join(member(annotations, signature) for signature in (
    'public dynamic var annotationsDictionary:', 'public dynamic var annotationsDBFields:', 'private func lockedCopy(',
    'public dynamic func reloadAnnotations()', 'private func annotationTemplate()', 'private func annotationLines(', 'private func intValue(',
    'public dynamic func loadCustomImageAnnotationsPapyLink(', 'private func placeField(', 'private func annotationText(',
    'public dynamic func getDICOMFieldValue(', 'final func takeAnnotations(', 'final func turnAnnotations(', 'private var imagePlace:',
    'private func takeAnnotations(of') if signature in annotations)
if 'takeAnnotations' not in taken:  # a revision that hands the lines over as they are
    taken += '    final func takeAnnotations(from source: DCMPix?, placed: Bool, numbered: Bool = false) { annotationsDictionary = source?.annotationsDictionary }\n'
in_file = '\n'.join(member(annotations, signature) for signature in (
    'private enum TemplateKey {', 'private enum LocalizedAge {', 'private extension NSMutableArray {') if signature in annotations)

if 'turnAnnotations' not in taken:  # a revision that leaves the lines of a turned image
    taken += '    final func turnAnnotations() {}\n'

# The planes of the 3D MPR, those of the curved MPR and its two pictures of the path have no place of their own when they are made.
for name, planes in (('MPRController', 4), ('CPRController', 1), ('CPRStraightenedView', 1), ('CPRStretchedView', 1)):
    text = indicator.swift_code(read(f'Horos/Sources/{name}.swift'))
    if re.search(r'annotationsDictionary = ', text) or len(re.findall(r'\.takeAnnotations\(from: .*, placed: false\)', text)) != planes:
        print(f'FAIL: {name} hands over the lines of the source with the place of the source')
        wiring_failed = True
# The reformatted views of the orthogonal MPR write one image again for every plane.
orthogonal = indicator.swift_code(read('Horos/Sources/OrthogonalReslice.swift'))
if len(re.findall(r'copySUVfrom\(firstPix\)\s+curPix\.takeAnnotations\(from: firstPix, placed: false\)', orthogonal)) != 2:
    print('FAIL: OrthogonalReslice hands over the lines of the first image with its place')
    wiring_failed = True
# The slices of a changed plane, of a reoriented, a resampled and a reduced series, and the empty ones that fill a gap, ask for
# theirs once they have their geometry.
GEOMETRY = r'\.(?:(?:pwidth|pheight|pixelSpacingX|pixelSpacingY|sliceThickness|sliceInterval) = |(?:setOrientationDouble|setOriginDouble|setOrigin|computeSliceLocation)\()'
for name, signature, pix, origin, numbered in (('ViewerSeriesReslice', 'private static func frame(', 'curPix', 'firstPix', ''),
                                               ('ViewerSeriesReorientation', 'private func reorientedCopy(', 'pix', 'source', ''),
                                               ('ViewerController+Resampling', 'nonisolated static func resample(', 'copyPix', 'curPix', ''),
                                               ('ViewerSeriesReduction', 'private static func reducedCopy(', 'pix', 'source', ', numbered: true'),
                                               ('ViewerSpacingGapFill', 'private func filledFrame(', 'copy', 'pixList[template]', '')):
    made = indicator.swift_code(member(read(f'Horos/Sources/{name}.swift'), signature))
    taking = made.find(f'{pix}.takeAnnotations(from: {origin}, placed: true{numbered})')
    if taking < 0 or any(found.start() > taking for found in re.finditer(rf'\b{pix}{GEOMETRY}', made)):
        print(f'FAIL: {name} leaves the lines of the source slice with its place')
        wiring_failed = True
source = read('Horos/Sources/ITKTransform+Viewer.swift').replace('import IsiXPreferences\n', '')
pix, attributes, suv = (read(f'Horos/Sources/{name}.swift') for name in ('DCMPix', 'DCMPix+ImageAttributes', 'DCMPix+SUV'))
members = pix[pix.index('    var factorPET2SUV: Float {'):pix.index('    // MARK: - Settings: DCMPixSettings.swift.')] + ''.join(
    member(pix, f'    {signature}') for signature in (
        'var acquisitionDate: String! {', 'var rescaleType: String! {', 'var modalityString: String! {', 'var slope: Float {', 'var offset: Float {',
        'var shutterEnabled: Bool {', 'var shutterRect: NSRect {', 'var shutterPolygonal: ', 'final func horos_olderShutterFieldsFollow() {'))
members += ''.join(member(attributes, signature) for signature in (
    'final func copyShutter(to', 'final func removeShutter() {', 'final func placeInjectionOnReferenceDay() {') if signature in attributes)
copied = pix[pix.index('        copy.horos_patientsWeight = '):pix.index('        copyShutter(to: copy)\n')]
# The fields these use, as DCMPix.swift declares them.
used = set(re.findall(r'\b\w+', members + copied + suv + taken)) | {'horos_checking', 'horos_generated', 'horos_usRegions', 'measurementScaleSource'}
storage = ''.join(line + '\n' for line in pix.splitlines()
                  if (found := re.match(r'    (?:@nonobjc )?final var (\w+)\b', line)) and found.group(1) in used and not line.endswith('{'))
with tempfile.TemporaryDirectory(prefix='horos-resampled-annotations-') as folder:
    folder = Path(folder)
    doubles = DOUBLES
    for name, text in (('ANNOTATIONS\n', taken), ('FILE\n', in_file), ('STORAGE\n', storage), ('MEMBERS\n', members), ('COPIED\n', copied)):
        doubles = doubles.replace(name, text, 1)
    (folder / 'Doubles.swift').write_text(doubles, encoding='utf-8')
    (folder / 'SUV.swift').write_text(suv, encoding='utf-8')
    (folder / 'Viewer.swift').write_text(source, encoding='utf-8')
    (folder / 'main.swift').write_text('import Cocoa\nimport IsiXImaging\n' + MAIN, encoding='utf-8')
    target, flags = ['-target', 'arm64-apple-macos15.0'], []
    for module in ('IsiXDICOMFile', 'IsiXImaging'):
        flags += [flag for flag in isix_modules.module_flags(module, folder / 'modules', target) if flag not in flags]
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-Onone', *target, *flags, *map(str, sorted(folder.glob('*.swift'))),
                            '-o', str(folder / 'test')], capture_output=True, text=True)
    if build.returncode:
        print('FAIL: the new series does not compile over the doubles:\n' + (build.stdout + build.stderr)[-6000:])
        sys.exit(1)
    run = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=120)
    if run.stdout.strip():
        print(run.stdout.strip())
    if run.returncode:
        print('FAIL: the texts of the corners or what the values are' + (': ' + run.stderr.strip()[-2000:] if run.returncode != 1 else ''))
        sys.exit(1)
if wiring_failed:
    sys.exit(1)
print('PASS: a registered or resampled series has the lines, the unit and the SUV of its source and the place of its grid')
