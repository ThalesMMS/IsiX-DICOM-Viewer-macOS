#!/usr/bin/env python3
"""What converting an RT structure set to ROIs does to the ROIs the images have.

Compiles DCMPix+RTStruct.swift with the IsiXROI module and stand-ins for the
rest of the application (the parsed objects, the database, the ROI and its
report, a file here), and converts a synthetic structure set of an outline and
a point on two slices:

* converted twice, there is one ROI for each contour, those the user drew stay,
  and those the user edited are made again; with outlines and with brushes, and
  when the ROIs have no identifier, as those of former versions;
* the question asked before says that there are ROIs to replace, and only then;
* what is left out is told, a complete conversion says nothing, and an image
  whose file cannot be read costs its own contours alone;
* a file of ROIs that cannot be read stays byte for byte as it is, and what an
  archive holds beside ROIs does not lose them, nor does a file of the former
  ROIs folder, which is no report.

    python3 tests/test-rtstruct-conversion.py
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import isix_modules  # noqa: E402

SKIPPED = 2
SOURCE = ROOT / 'Horos/Sources/DCMPix+RTStruct.swift'

DOUBLES = r'''
import AppKit
import CoreData
import IsiXROI

let folder = URL(fileURLWithPath: CommandLine.arguments[1])

class DCMAttribute: NSObject {}
final class DCMSequenceAttribute: DCMAttribute {
    let sequence: [Any]
    init(_ items: [DCMObject]) { sequence = items }
}
final class DCMObject: NSObject {
    let values: [String: Any]
    init(_ values: [String: Any]) { self.values = values }
    func attribute(withName name: String) -> DCMAttribute? { values[name] as? DCMAttribute }
    func attributeValue(withName name: String) -> Any? { (values[name] as? [Any])?.first ?? values[name] }
    func attributeArray(withName name: String) -> [Any]? { values[name] as? [Any] }
    /// The parsed image files, by name: one that is missing is not readable.
    nonisolated(unsafe) static var files: [String: DCMObject] = [:]
    class func object(contentsOfFile path: String) -> DCMObject? { files[path] }
}

struct RGBColor: Equatable { var red: UInt16, green: UInt16, blue: UInt16 }
enum ToolMode: Int { case tOval, tCPolygon, tOPolygon, tPencil, t2DPoint, tPlain, tText }
final class MyPoint: NSObject {
    let x: Float, y: Float
    init(_ point: CGPoint) { (x, y) = (Float(point.x), Float(point.y)) }
    static func point(_ point: CGPoint) -> MyPoint { MyPoint(point) }
}
final class ROI: NSObject {
    var type: ToolMode, name: String!, rgbcolor = RGBColor(red: 0, green: 0, blue: 0)
    var rect = NSRect.zero, points: NSMutableArray! = [], persistentID: UUID?
    var opacity: Float = 0, thickness: Float = 0, isSpline = true
    private(set) var textureBuffer: UnsafeMutablePointer<UInt8>!
    private(set) var textureWidth: Int32 = 0, textureHeight: Int32 = 0, textureUpLeftCornerX: Int32 = 0, textureUpLeftCornerY: Int32 = 0
    init!(type: ToolMode, _ x: Float, _ y: Float, _ origin: NSPoint) { self.type = type }
    init!(texture: UnsafeMutablePointer<UInt8>, textWidth: Int32, textHeight: Int32, textName: String!, positionX: Int32, positionY: Int32,
          spacingX: Float, spacingY: Float, imageOrigin: NSPoint) {
        (type, name) = (.tPlain, textName)
        textureBuffer = .allocate(capacity: Int(textWidth * textHeight))
        textureBuffer.update(from: texture, count: Int(textWidth * textHeight))
        (textureWidth, textureHeight, textureUpLeftCornerX, textureUpLeftCornerY) = (textWidth, textHeight, positionX, positionY)
    }
    func reduceTextureIfPossible() -> Bool { false }
}

/// The ROIs of each file written, by its contents: a report starts with SR.
nonisolated(unsafe) var archives: [Data: [Any]] = [:]
func store(_ rois: [Any], at path: String, as kind: String = "SR") {
    let contents = Data("\(kind) \(archives.count)".utf8)
    archives[contents] = rois
    try! contents.write(to: URL(fileURLWithPath: path))
}
func rois(at path: String) -> [ROI] {
    (FileManager.default.contents(atPath: path).flatMap { archives[$0] } ?? []).compactMap { $0 as? ROI }
}
enum SRAnnotation {
    nonisolated(unsafe) static var refused: Set<String> = []
    static func roi(fromDICOM path: String!) -> Data! {
        FileManager.default.contents(atPath: path).flatMap { $0.starts(with: Data("SR".utf8)) ? $0 : nil }
    }
    @discardableResult static func archiveROIs(asDICOM rois: [Any]!, toPath path: String!, forImage image: Any!) -> String! {
        if refused.contains(path) { return nil }
        store(rois, at: path)
        written[path] = image as? DicomImage
        return path
    }
}
enum RestrictedUnarchiver {
    static func unarchiveROIs(with data: Data?) -> NSArray? { data.flatMap { archives[$0] } as NSArray? }
}

final class DicomStudy: NSObject {
    /// The file of the ROIs of each image.
    @objc func roiPath(forImage image: DicomImage!, inArray reports: NSArray!) -> String! { image.report ?? image.former }
    func roiFile(toWriteOver path: String) throws -> String { path }
}
final class DicomSeries: NSObject { @objc let study = DicomStudy() }
final class DicomImage: NSObject {
    @objc let completePath: String, sopInstanceUID: String, series = DicomSeries()
    /// Its report, and its file of the ROIs folder of former versions.
    var report: String?, former: String?
    init(_ uid: String) { (completePath, sopInstanceUID) = (uid + ".dcm", uid) }
    func srPath() -> String! { former }
}
struct StudyROIReports { func reports(of image: DicomImage) -> [DicomImage]? { [] } }

final class ProbeContext {
    func __execute(_ request: NSFetchRequest<NSFetchRequestResult>) throws -> [Any] { images }
}
nonisolated(unsafe) var images: [DicomImage] = []
nonisolated(unsafe) var indexed: [String] = []
final class DicomDatabase: NSObject {
    var isShared = false
    let managedObjectContext: ProbeContext! = ProbeContext()
    func isLocal() -> Bool { !isShared }
    func uniquePathForNewDataFile(withExtension kind: String) -> String! { folder.appendingPathComponent(UUID().uuidString + "." + kind).path }
    func performBlockAndWait(_ body: () -> Void) { body() }
}
func privateQueueDatabase(_ database: DicomDatabase?) -> DicomDatabase? { database }
struct DatabaseIngest {
    enum Preset { case generated }
    static let process = DatabaseIngest()
    func index(_ paths: [Any]?, preset: Preset, in database: DicomDatabase) {
        indexed = paths as! [String]
        for path in indexed { written[path]?.report = path }
    }
}
/// The image each file was written for, whose report it is once it is indexed.
nonisolated(unsafe) var written: [String: DicomImage] = [:]

enum ViewerPreferences { case rtStructConvertsToBrush }
struct ProbePreferences {
    var convertsToBrush = false
    subscript(_ key: ViewerPreferences) -> Bool { convertsToBrush }
}
struct PreferencesSource {
    nonisolated(unsafe) static var process = PreferencesSource()
    var preferences = ProbePreferences()
}

final class DCMPix: NSObject {
    let database = DicomDatabase()
    func databaseOfImage() -> DicomDatabase? { database }
    /// A mask of the bounds of the outline.
    static func getMapFromRTSTRUCTROI(_ roi: ROI, width: Int32, height: Int32, size: inout NSSize, origin: inout NSPoint) -> UnsafeMutablePointer<UInt8>? {
        let points = roi.points as! [MyPoint]
        origin = NSPoint(x: Int(points.map(\.x).min()!), y: Int(points.map(\.y).min()!))
        size = NSSize(width: 4, height: 3)
        let mask = malloc(12).assumingMemoryBound(to: UInt8.self)
        mask.update(repeating: 255, count: 12)
        return mask
    }
}
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) { MainActor.assumeIsolated(body) }
extension Thread {
    var progress: CGFloat { get { 0 } set {} }
    var status: String? { get { nil } set {} }
    var supportsCancel: Bool { get { false } set {} }
}
final class ThreadsManager {
    static func `default`() -> ThreadsManager { ThreadsManager() }
    func addThreadAndStart(_ thread: Thread) { thread.start() }
}
/// What was shown, and the answer it gets.
nonisolated(unsafe) var shown: [String] = []
nonisolated(unsafe) var answer = 1
enum HorosAlertPanel {
    static let defaultResponse = 1
    @discardableResult static func runInformational(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        shown.append(message ?? "")
        return answer
    }
}
'''

DRIVER = r'''
import AppKit
import IsiXROI

nonisolated(unsafe) var failures: [String] = []
func check(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }

func imageFile(_ uid: String, z: Double) -> DCMObject {
    DCMObject(["SOPInstanceUID": uid, "SeriesInstanceUID": "1.1", "FrameofReferenceUID": "F", "PixelSpacing": ["1", "1"], "SliceThickness": "2",
               "ImagePositionPatient": ["0", "0", "\(z)"], "ImageOrientationPatient": ["1", "0", "0", "0", "1", "0"], "Rows": "64", "Columns": "64"])
}
func contour(_ type: String, _ points: [Double], count: Int? = nil) -> DCMObject {
    DCMObject(["ContourGeometricType": type, "ContourData": points.map { "\($0)" as Any }, "NumberofContourPoints": "\(count ?? points.count / 3)"])
}
func outline(z: Double) -> DCMObject { contour("CLOSED_PLANAR", [10, 10, z, 20, 10, z, 20, 20, z]) }

/// A structure set of an outline on each slice at `z`, the point on the first one, and `more` contours.
func structureSet(z: [Double] = [0, 5], more: [DCMObject] = []) -> DCMObject {
    let series = DCMSequenceAttribute([DCMObject(["SeriesInstanceUID": "1.1"])])
    let study = DCMSequenceAttribute([DCMObject(["RTReferencedSeriesSequence": series])])
    func name(_ name: String, _ number: String) -> DCMObject { DCMObject(["ROIName": name, "ROINumber": number, "ReferencedFrameofReferenceUID": "F"]) }
    func contours(_ number: String, _ items: [DCMObject]) -> DCMObject {
        DCMObject(["ReferencedROINumber": number, "ROIDisplayColor": ["255", "0", "0"], "ContourSequence": DCMSequenceAttribute(items)])
    }
    return DCMObject(["SOPInstanceUID": "7.1", "ReferencedFrameofReferenceSequence": DCMSequenceAttribute([DCMObject(["RTReferencedStudySequence": study])]),
                      "StructureSetROISequence": DCMSequenceAttribute([name("Liver", "1"), name("Marker", "2")]),
                      "ROIContourSequence": DCMSequenceAttribute([contours("1", z.map(outline) + more), contours("2", [contour("POINT", [5, 6, 0])])])])
}

/// Two slices, each with a file for its ROIs that does not exist yet.
func slices() {
    images = ["1.1.1", "1.1.2"].map(DicomImage.init)
    for (image, z) in zip(images, [0.0, 5]) {
        DCMObject.files[image.completePath] = imageFile(image.sopInstanceUID, z: z)
        image.report = folder.appendingPathComponent(UUID().uuidString + ".dcm").path
    }
    (indexed, shown) = ([], [])
}
func rois(_ slice: Int) -> [ROI] { rois(at: images[slice].report!) }
func names(_ slice: Int) -> [String] { rois(slice).map { $0.name ?? "" }.sorted() }

nonisolated(unsafe) let pix = DCMPix()
func convert(_ structure: DCMObject = structureSet()) {
    shown = []
    pix.createROIs(fromRTSTRUCT: ["dcmObject": structure], in: pix.database)
}
func drawn(_ name: String, _ points: [CGPoint]) -> ROI {
    let roi = ROI(type: .tCPolygon, 1, 1, .zero)!
    roi.name = name
    roi.points = NSMutableArray(array: points.map(MyPoint.init))
    return roi
}

func repeated() {
    for brush in [false, true] {
        let form = brush ? "brushes" : "outlines"
        PreferencesSource.process.preferences.convertsToBrush = brush
        slices()
        check(!pix.hasROIs(fromRTSTRUCT: structureSet(), in: pix.database), "\(form): images without ROIs are said to have those of the structure set")
        convert()
        check(names(0) == ["Liver", "Marker"] && names(1) == ["Liver"], "\(form): the first conversion made \(names(0)) \(names(1))")
        check(rois(1).first?.type == (brush ? .tPlain : .tCPolygon), "\(form): made as something else")
        convert()
        check(names(0) == ["Liver", "Marker"] && names(1) == ["Liver"], "\(form): two conversions leave \(names(0)) \(names(1))")

        // The user edits and renames one, and draws another with the name of the structure.
        let mine = drawn("Liver", [CGPoint(x: 30, y: 30), CGPoint(x: 40, y: 30), CGPoint(x: 40, y: 41)])
        rois(1)[0].name = "Edited"
        store(rois(1) + [mine], at: images[1].report!)
        check(pix.hasROIs(fromRTSTRUCT: structureSet(), in: pix.database), "\(form): the ROIs of the structure set are not found")
        convert()
        check(names(1) == ["Liver", "Liver"] && rois(1).contains { $0 === mine }, "\(form): with a ROI of the user there are \(names(1))")

        // Those of former versions, without identifiers.
        for slice in 0...1 { rois(slice).forEach { $0.persistentID = nil } }
        check(pix.hasROIs(fromRTSTRUCT: structureSet(), in: pix.database), "\(form): the ROIs of a former version are not found")
        convert()
        check(names(0) == ["Liver", "Marker"] && names(1) == ["Liver", "Liver"], "\(form): over those of a former version there are \(names(0)) \(names(1))")

        // The setting changed since.
        for slice in 0...1 { rois(slice).forEach { $0.persistentID = nil } }
        PreferencesSource.process.preferences.convertsToBrush = !brush
        convert()
        check(names(0) == ["Liver", "Marker"] && names(1) == ["Liver", "Liver"], "\(form): in the other form there are \(names(0)) \(names(1))")
    }
    PreferencesSource.process.preferences.convertsToBrush = false
}

@MainActor func asked() {
    func isAccepted(asksFirst: Bool) -> Bool { shown = []; return RTStructInvitation.isAccepted(for: structureSet(), on: pix, asksFirst: asksFirst) }
    slices()
    store([drawn("Liver", [.zero, CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)])], at: images[0].report!)
    check(isAccepted(asksFirst: false) && shown.isEmpty, "the command asks before the first conversion: \(shown)")
    check(isAccepted(asksFirst: true) && shown.count == 1 && !shown[0].contains("replaced"), "the first question is \(shown)")
    convert()
    for asksFirst in [true, false] {
        check(isAccepted(asksFirst: asksFirst) && shown.count == 1 && shown[0].contains("will be replaced"), "the second question is \(shown)")
    }
    answer = 0
    check(!isAccepted(asksFirst: false), "a refusal is not heard")
    answer = 1
}

func told() {
    slices()
    convert()
    check(shown.isEmpty, "a complete conversion says \(shown)")

    images = []
    convert()
    check(shown.count == 1 && shown[0].contains("Series Instance UID: 1.1"), "without the series, the user is told \(shown)")

    slices()
    convert(structureSet(z: [70, 80]))
    // The point is on the first slice.
    check(names(0) == ["Marker"] && shown.count == 1 && shown[0].contains("on no image of the series: 2"), "of contours on no image, the user is told \(shown)")

    slices()
    DCMObject.files["1.1.1.dcm"] = nil
    convert(structureSet(more: [contour("OPEN_PLANAR", [1, 1, 5, 2, 2, 5]), contour("CLOSED_PLANAR", [1, 1, 5, 2, 2, 5], count: 3)]))
    check(rois(0).isEmpty && names(1) == ["Liver"], "beside an unreadable image there are \(names(0)) \(names(1))")
    for part in ["ROIs generated: 1", "files that could not be read: 1", "(OPEN_PLANAR): 1", "missing points: 1"] {
        check(shown.count == 1 && shown[0].contains(part), "\(part) is not told: \(shown)")
    }

    // A former file is there, and is not written again.
    slices()
    convert()
    let former = images[0].report!
    SRAnnotation.refused = [former]
    indexed = []
    convert()
    check(indexed == [images[1].report!], "the file that was not written is indexed")
    check(shown.count == 1 && shown[0].contains("ROIs could not be saved: 1"), "of ROIs not saved, the user is told \(shown)")
    SRAnnotation.refused = []

    shown = []
    pix.database.isShared = true
    pix.createROIs(fromRTSTRUCT: structureSet())
    check(shown.count == 1 && shown[0].contains("shared database"), "in a shared database, the user is told \(shown)")
    pix.database.isShared = false
}

func existingFiles() {
    let square = [CGPoint(x: 1, y: 1), CGPoint(x: 9, y: 1), CGPoint(x: 9, y: 8)]
    // An archive the reader refuses, a report without one and no report at all.
    for contents in ["SR refused", "SR", "damaged"].map({ Data($0.utf8) }) {
        slices()
        try! contents.write(to: URL(fileURLWithPath: images[0].report!))
        convert()
        check(FileManager.default.contents(atPath: images[0].report!) == contents && !indexed.contains(images[0].report!),
              "a file of ROIs that cannot be read was written over")
        check(names(1) == ["Liver"], "beside a file that cannot be read the other image has \(names(1))")
        check(shown.count == 1 && shown[0].contains("existing ROIs could not be read: 1"), "of a file of ROIs that cannot be read, the user is told \(shown)")
    }

    slices()
    store([drawn("Mine", square), "a string", 7], at: images[0].report!)
    convert()
    check(names(0) == ["Liver", "Marker", "Mine"] && shown.isEmpty, "beside something else than ROIs there are \(names(0)), \(shown)")

    slices()
    let former = folder.appendingPathComponent("former.dcm").path
    (images[0].report, images[0].former) = (nil, former)
    store([drawn("Mine", square)], at: former, as: "archive")
    convert()
    check(images[0].report != nil && names(0) == ["Liver", "Marker", "Mine"], "of a file of the former folder there are \(images[0].report.map { rois(at: $0).count } ?? 0) ROIs")
    check(!FileManager.default.fileExists(atPath: former), "the former file stays beside the report that took its ROIs")
}

@main struct Probe {
    @MainActor static func main() {
        repeated()
        asked()
        told()
        existingFiles()
        print(failures.isEmpty ? "ok" : failures.map { "FAIL: " + $0 }.joined(separator: "\n"))
    }
}
'''


def main():
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return SKIPPED
    text = SOURCE.read_text(encoding='utf-8', errors='replace')
    for name in ('IsiXDICOMDataset', 'IsiXPreferences'):
        text = text.replace(f'import {name}\n', '')
    with tempfile.TemporaryDirectory(prefix='isix-rtstruct-') as directory:
        work = Path(directory)
        (work / 'files').mkdir()
        files = {'doubles.swift': DOUBLES, 'conversion.swift': text, 'driver.swift': DRIVER}
        for name, source in files.items():
            (work / name).write_text(source, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', '-module-cache-path', str(work / 'cache'),
                                *isix_modules.module_flags('IsiXROI', work / 'modules'), *(str(work / name) for name in files),
                                '-o', str(work / 'check')], capture_output=True, text=True, timeout=500)
        if built.returncode:
            print('FAIL: the conversion does not compile with its stand-ins\n' + built.stderr[-6000:])
            return 1
        ran = subprocess.run([str(work / 'check'), str(work / 'files')], capture_output=True, text=True, timeout=120)
    if ran.returncode or ran.stdout.strip() != 'ok':
        print(ran.stdout.strip() or f'FAIL: ended with {ran.returncode}: {ran.stderr[-2000:]}')
        return 1
    print('PASS: the ROIs of a structure set, converted again and beside those of the images, and what is told')
    return 0


if __name__ == '__main__':
    sys.exit(main())
