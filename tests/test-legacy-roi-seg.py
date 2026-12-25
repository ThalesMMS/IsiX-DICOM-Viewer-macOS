#!/usr/bin/env python3
"""Legacy Horos/OsiriX ROI archives become an editable derived SEG.

Brush and closed-polygon ROIs that already carry SOP/patient geometry become a
binary DICOM SEG that reuses the shared DICOM SEG model. Typedstream archives have no SOP
fields, so they are refused rather than matched by patient name. Lengths and
text are not regions. The original ROI name/type/colour stay recoverable so the
conversion can be reversed. Re-converting the same source keeps the tracking
UID. Atlas conversion and Metal surfaces stay on their own types.
An oval is filled around the centre and by the radii its rect holds.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
source = root / 'Horos/Sources/HorosLegacyROISeg.swift'
seg = root / 'Horos/Sources/DicomSEG.swift'
interchange = root / 'Horos/Sources/ROIInterchange.swift'
archive = root / 'Horos/Sources/ROIArchiveFormat.swift'
pbx = (root / 'Horos.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources  # noqa: E402
import isix_modules  # noqa: E402  - ROIInterchange.swift writes IsiXROI's ROIInterchangeDocument
database = sources.class_text('DicomDatabase')  # DicomDatabase is Swift
failures = []

if not source.is_file():
    print('FAIL: Horos/Sources/HorosLegacyROISeg.swift is missing')
    sys.exit(1)
if 'HorosLegacyROISeg.swift' not in pbx:
    failures.append('HorosLegacyROISeg.swift is not in the Xcode project')
if 'HorosLegacyROISeg.swift in Sources' not in pbx:
    failures.append('HorosLegacyROISeg.swift is not in a Sources build phase')
if 'HorosLegacyROISeg' in database:
    failures.append('legacy ROI→SEG must not be wired as the incoming-folder indexer')
if (root / 'Scripts/test_plugin_cleanup.py').exists() or (root / 'tests/test_plugin_cleanup.py').exists():
    failures.append('the donor test_plugin_cleanup.py was copied; plugin removal is out of scope')

archive_src = archive.read_text(encoding='utf-8') if archive.is_file() else ''
for field in ('sopInstanceUID', 'seriesInstanceUID', 'frameOfReferenceUID', 'frame'):
    if field not in archive_src:
        failures.append('ROIArchiveFormat no longer names the identity %s a typedstream lacks' % field)

driver = r'''
import Foundation
import AppKit
import IsiXROI

func expect(_ ok: Bool, _ message: String) {
    if !ok { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

func point(_ x: Double, _ y: Double) -> NSValue {
    NSValue(point: NSPoint(x: x, y: y))
}

func brushSeries(includeSOP: Bool) -> ROIInterchangeSeries {
    let series = ROIInterchangeSeries()
    series.studyInstanceUID = "1.2.840.10008.1.2.377.study"
    series.seriesInstanceUID = "1.2.840.10008.1.2.377.series"
    series.frameOfReferenceUID = "1.2.840.10008.1.2.377.for"
    let image = ROIInterchangeImage()
    image.index = 0
    image.sopInstanceUID = includeSOP ? "1.2.840.10008.1.2.377.sop" : nil
    image.rows = 8
    image.columns = 8
    image.pixelSpacingX = 1
    image.pixelSpacingY = 1
    image.sliceThickness = 2
    image.imagePosition = [0, 0, 0]
    image.imageOrientation = [1, 0, 0, 0, 1, 0]
    let roi = ROIInterchangeROI()
    roi.name = "kidney brush"
    roi.typeCode = ROIInterchangeType.brush.rawValue
    roi.red = 0.2; roi.green = 0.8; roi.blue = 0.1
    roi.brushWidth = 3
    roi.brushHeight = 3
    roi.brushOriginX = 2
    roi.brushOriginY = 2
    roi.brushMask = Data([1, 1, 0, 1, 1, 0, 0, 0, 0])
    image.rois = [roi]
    series.images = [image]
    return series
}

func polygonSeries() -> ROIInterchangeSeries {
    let series = brushSeries(includeSOP: true)
    let roi = ROIInterchangeROI()
    roi.name = "closed square"
    roi.typeCode = ROIInterchangeType.closedPolygon.rawValue
    roi.red = 1; roi.green = 0; roi.blue = 0
    roi.points = [point(1, 1), point(4, 1), point(4, 4), point(1, 4)]
    series.images[0].rois = [roi]
    return series
}

func lengthSeries() -> ROIInterchangeSeries {
    let series = brushSeries(includeSOP: true)
    let roi = ROIInterchangeROI()
    roi.name = "ruler"
    roi.typeCode = ROIInterchangeType.length.rawValue
    roi.points = [point(0, 0), point(3, 0)]
    series.images[0].rois = [roi]
    return series
}

expect(HorosLegacyROISeg.usesSharedSEGModel, "the conversion reuses the shared SEG model, it does not invent a second ROI store")
expect(HorosLegacyROISeg.mayGuessIdentityFromPatientName == false, "no patient-name matcher")
expect(ROIArchiveFormat.absentROIArchiveIdentityFields.contains("sopInstanceUID"),
       "typedstream still lacks SOP identity")

switch HorosLegacyROISeg.convert(brushSeries(includeSOP: false)) {
case .success:
    expect(false, "a payload without SOP must not become a SEG")
case .failure(let refusal):
    expect(refusal == .missingIdentity, "missing SOP is missingIdentity, not a guessed match: \(refusal)")
}

expect(HorosLegacyROISeg.convertTypedstreamArchive(Data([0x04, 0x0b]) + Data("streamtyped".utf8)) == .missingIdentity,
       "typedstream archives cannot be associated by SOP they do not store")

switch HorosLegacyROISeg.convert(lengthSeries()) {
case .success:
    expect(false, "a length is not a region")
case .failure(let refusal):
    expect(refusal == .unsupportedType, "length/text stay measurements: \(refusal)")
}

let mrImageStorage = "1.2.840.10008.5.1.4.1.1.4"
let first = try { () -> DicomSEGDocument in
    switch HorosLegacyROISeg.convert(brushSeries(includeSOP: true), sopClassUIDs: ["1.2.840.10008.1.2.377.sop": mrImageStorage]) {
    case .success(let document): return document
    case .failure(let refusal):
        expect(false, "identified brush must convert: \(refusal)")
        exit(1)
    }
}()
expect(first.kind == .binary, "brush becomes binary SEG")
expect(first.previewKind == "segmentation", "derived SEG is not a scalar preview")
expect(first.identity.sourceSOPInstanceUIDs == ["1.2.840.10008.1.2.377.sop"], "source SOP preserved")
expect(first.identity.frameOfReferenceUID == "1.2.840.10008.1.2.377.for", "FoR preserved")
expect(first.identity.studyInstanceUID == "1.2.840.10008.1.2.377.study", "study preserved")
expect(first.geometry.rows == 8 && first.geometry.columns == 8, "mask is in image space")
expect(first.segments.count == 1, "one brush, one segment")
let kidney = first.segments[0]
expect(kidney.label == "kidney brush", "name")
expect(abs(kidney.color.g - 0.8) < 1e-9, "colour")
expect(kidney.kind == .binary, "binary")
expect(kidney.algorithm == "MANUAL", "manual provenance")
expect(kidney.occupiedVoxels == 4, "four painted brush pixels, not the empty 3x3")
expect(kidney.frames[0][2 * 8 + 2] == 1, "mask origin lands on the image")
expect(kidney.frames[0][2 * 8 + 4] == 0, "unpainted brush column stays empty")
expect(kidney.provenance.contains("derived-from-legacy-roi"), "derived, not a second native SEG")
expect(kidney.provenance.contains("brush"), "type survives in provenance")
let restored = HorosLegacyROISeg.originalROI(from: kidney)!
expect(restored.name == "kidney brush", "reversible name")
expect(restored.typeCode == ROIInterchangeType.brush.rawValue, "reversible type")
expect(abs(restored.green - 0.8) < 1e-9, "reversible colour")
expect(restored.brushWidth == 3 && restored.brushHeight == 3, "reversible brush size")
expect(restored.brushMask == Data([1, 1, 0, 1, 1, 0, 0, 0, 0]), "mask round-trips")

let encoded = try DicomSEGCodec.encode(first)
let decoded = DicomSEGCodec.decode(encoded)
expect(decoded.segments[0].label == "kidney brush", "SEG bytes keep the label")
expect(decoded.segments[0].frames[0][2 * 8 + 2] == 1, "SEG bytes keep the mask")
expect(decoded.identity.sourceSOPInstanceUIDs == ["1.2.840.10008.1.2.377.sop"], "source SOP in DICOM")
expect(decoded.identity.sourceSeries.flatMap(\.instances).map(\.sopClassUID) == [mrImageStorage]
    && decoded.segments[0].frameReferences.map { $0.map(\.sopClassUID) } == [[mrImageStorage]], "the class of the image in DICOM")

let second = try { () -> DicomSEGDocument in
    switch HorosLegacyROISeg.convert(brushSeries(includeSOP: true)) {
    case .success(let document): return document
    case .failure(let refusal):
        expect(false, "second convert failed: \(refusal)")
        exit(1)
    }
}()
expect(second.segments[0].trackingUID == kidney.trackingUID, "reimport is idempotent")
expect(second.identity.sopInstanceUID != first.identity.sopInstanceUID, "each derived file still gets its own SOP")

let polygon = try { () -> DicomSEGDocument in
    switch HorosLegacyROISeg.convert(polygonSeries()) {
    case .success(let document): return document
    case .failure(let refusal):
        expect(false, "closed polygon must fill: \(refusal)")
        exit(1)
    }
}()
let square = polygon.segments[0]
expect(square.occupiedVoxels >= 9, "filled 3x3 interior of the square, got \(square.occupiedVoxels)")
expect(square.frames[0][2 * 8 + 2] == 1, "interior pixel is inside")
expect(square.frames[0][0] == 0, "outside stays empty")
let restoredPoly = HorosLegacyROISeg.originalROI(from: square)!
expect(restoredPoly.typeCode == ROIInterchangeType.closedPolygon.rawValue, "polygon type reversible")
expect(restoredPoly.points.count == 4, "vertices reversible")

// A smoothed outline is the curve through its vertices, which the viewer draws and measures: the mask has the area of
// the curve, not that of the vertices joined by lines, up to a third less. Without smoothing the lines are the outline.
func ring(_ vertices: Int, smoothed: Bool, type: ROIInterchangeType = .closedPolygon) -> ROIInterchangeSeries {
    let series = polygonSeries()
    series.images[0].rows = 512; series.images[0].columns = 512
    let roi = series.images[0].rois[0]
    roi.typeCode = type.rawValue; roi.isSpline = smoothed
    roi.points = (0..<vertices).map { index in
        let angle = Double(index) * 2 * Double.pi / Double(vertices) + 0.3
        return point(250.25 + 40 * cos(angle), 260.75 + 40 * sin(angle))
    }
    return series
}
func area(_ points: [NSPoint]) -> Double {
    abs(zip(points, points.dropFirst() + [points[0]]).reduce(0) { $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y }) / 2
}
func converted(_ series: ROIInterchangeSeries) -> DicomSEGSegment {
    guard case .success(let document) = HorosLegacyROISeg.convert(series) else { expect(false, "an outline must convert"); exit(1) }
    return document.segments[0]
}
for type in [ROIInterchangeType.closedPolygon, .pencil] {
    for vertices in [5, 6, 8, 12] {
        let series = ring(vertices, smoothed: true, type: type), corners = series.images[0].rois[0].points.map(\.pointValue)
        let curve = area(ROISpline.smooth(corners + [corners[0]], scale: 5).points)
        let segment = converted(series)
        expect(abs(Double(segment.occupiedVoxels) - curve) <= 0.01 * curve, "\(vertices) vertices: \(segment.occupiedVoxels) pixels for a curve of \(curve)")
        let back = HorosLegacyROISeg.originalROI(from: segment)!
        expect(back.isSpline && back.points == series.images[0].rois[0].points && back.typeCode == type.rawValue, "\(vertices) vertices and the smoothing reversible")
        // As before: every pixel centre tested against every side.
        let straight = converted(ring(vertices, smoothed: false, type: type))
        var plane = Data(repeating: 0, count: 512 * 512)
        for y in 200..<320 {
            for x in 200..<300 {
                var inside = false
                for (a, b) in zip(corners, [corners[corners.count - 1]] + corners.dropLast()) where (a.y > Double(y) + 0.5) != (b.y > Double(y) + 0.5) {
                    if Double(x) + 0.5 < (b.x - a.x) * (Double(y) + 0.5 - a.y) / (b.y - a.y) + a.x { inside.toggle() }
                }
                if inside { plane[y * 512 + x] = 1 }
            }
        }
        expect(straight.frames[0] == plane, "\(vertices) vertices without smoothing: the pixels inside the polygon")
        expect(HorosLegacyROISeg.originalROI(from: straight)?.isSpline == false, "no smoothing to restore")
    }
}
// Partly outside the image, and with a vertex repeated at the end, which no curve goes through.
let clipped = ring(4, smoothed: false)
clipped.images[0].rois[0].points = [point(-10, -10), point(3, -10), point(3, 2), point(-10, 2)]
expect(converted(clipped).occupiedVoxels == 6, "the part of a polygon inside the image")
let repeated = ring(4, smoothed: true)
repeated.images[0].rois[0].points = [point(10, 10), point(20, 10), point(20, 20), point(10, 20), point(10, 10)]
expect(converted(repeated).occupiedVoxels == 100, "an outline that cannot be smoothed is its vertices")
let many = ring(8, smoothed: true), one = many.images[0].rois[0]
many.images[0].rois = (0..<20).map { index in
    let roi = ROIInterchangeROI()
    roi.name = "outline \(index)"; roi.typeCode = one.typeCode; roi.isSpline = true; roi.points = one.points
    return roi
}
let clock = ContinuousClock()
let took = clock.measure { _ = converted(many) }
expect(took < .seconds(0.5), "20 smoothed outlines took \(took)")

// The rect of an oval, as the viewer exports it, is its centre and its radii; that of a rectangle its bounding box.
func boxed(_ type: ROIInterchangeType, _ rect: NSRect) throws -> (pixels: Int, centre: NSPoint, width: Int, height: Int) {
    let series = polygonSeries(), roi = series.images[0].rois[0]
    series.images[0].rows = 64; series.images[0].columns = 64
    roi.typeCode = type.rawValue; roi.points = []; roi.hasRect = true; roi.rect = rect
    let plane = converted(try ROIInterchange.decode(ROIInterchange.encode(series, generator: nil))).frames[0]
    let inside = plane.indices.filter { plane[$0] > 0 }, xs = inside.map { $0 % 64 }, ys = inside.map { $0 / 64 }
    func middle(_ values: [Int]) -> Double { Double(values.reduce(0, +)) / Double(values.count) + 0.5 }
    return (inside.count, NSPoint(x: middle(xs), y: middle(ys)), xs.max()! - xs.min()! + 1, ys.max()! - ys.min()! + 1)
}
for (rect, width, height) in [(NSRect(x: 32, y: 32, width: 10, height: 10), 20, 20), (NSRect(x: 32, y: 30, width: 12, height: 5), 24, 10),
                              (NSRect(origin: NSPoint(x: 32, y: 30), size: NSSize(width: -12, height: 5)), 24, 10)] {
    let oval = try boxed(.oval, rect), ellipse = Double.pi * abs(rect.size.width * rect.size.height)
    expect(abs(Double(oval.pixels) - ellipse) <= 0.03 * ellipse, "oval \(rect): \(oval.pixels) pixels, not about \(ellipse)")
    expect(abs(oval.centre.x - rect.origin.x) < 1e-9 && abs(oval.centre.y - rect.origin.y) < 1e-9, "oval \(rect): centred on \(oval.centre)")
    expect(oval.width == width && oval.height == height, "oval \(rect): \(oval.width) by \(oval.height) pixels")
}
let rectangle = try boxed(.rectangle, NSRect(x: 32, y: 30, width: 12, height: 5))
expect(rectangle == (60, NSPoint(x: 38, y: 32.5), 12, 5), "the pixels of a rectangle: \(rectangle)")

// A document lists only the images that have ROIs, each with its index in the series: a plane is where the ROI's image is
// and names that image, wherever the ROIs start and whatever slices are between them.
func onSlices(_ slices: [Int], frame: (Int) -> Int = { _ in 0 }) throws -> ROIInterchangeSeries {
    let series = brushSeries(includeSOP: true)
    let brush = series.images[0].rois[0]
    series.images = (0..<60).map { index in
        let image = ROIInterchangeImage()
        image.index = index; image.sopInstanceUID = "1.2.3.\(index)"; image.frame = frame(index); image.rows = 8; image.columns = 8
        image.pixelSpacingX = 1; image.pixelSpacingY = 1; image.sliceThickness = 1
        image.imagePosition = [0, 0, Double(index)]; image.imageOrientation = [1, 0, 0, 0, 1, 0]
        if slices.contains(index) { image.rois = [brush] }
        return image
    }
    return try ROIInterchange.decode(ROIInterchange.encode(series, generator: nil))
}
func planes(_ series: ROIInterchangeSeries) throws -> [(z: Double, sources: [DicomSEGSourceReference])] {
    let classes = Dictionary(series.images.map { ($0.sopInstanceUID!, mrImageStorage) }, uniquingKeysWith: { first, _ in first })
    guard case .success(let document) = HorosLegacyROISeg.convert(series, sopClassUIDs: classes) else { expect(false, "ROIs on some slices must convert"); exit(1) }
    let back = DicomSEGCodec.decode(try DicomSEGCodec.encode(document))
    expect(back.diagnoses.isEmpty, "\(back.diagnoses)")
    for segment in back.segments {
        expect(segment.referencedSOPInstanceUIDs == back.geometry.frameOrigins.map { "1.2.3.\(Int($0[2]))" }, "each plane names its image: \(segment.referencedSOPInstanceUIDs)")
    }
    return back.segments.map { segment in
        let occupied = segment.frames.indices.filter { index in segment.frames[index].contains { $0 > 0 } }
        expect(occupied.count == 1, "a ROI on one plane")
        return (back.geometry.frameOrigins[occupied[0]][2], segment.frameReferences[occupied[0]])
    }
}
for slices in [[0, 1, 2, 3], [40, 41, 42, 43], [1, 2, 3, 4], [10, 11, 12, 40], [0, 20], [10, 20, 50], [59]] {
    let found = try planes(onSlices(slices))
    expect(found.map(\.z) == slices.map(Double.init), "ROIs on the slices \(slices) are on \(found.map(\.z))")
    expect(found.allSatisfy { $0.sources.count == 1 && $0.sources[0].sopInstanceUID == "1.2.3.\(Int($0.z))" && $0.sources[0].frameNumbers.isEmpty }, "the image of each plane: \(found)")
}
// A frame of a file of several is named by its number, from 1.
let frames = try planes(onSlices([7, 9], frame: { $0 }))
expect(frames.map(\.sources[0].frameNumbers) == [[8], [10]], "the frame of each plane: \(frames)")
// Two time points have their images at the same positions: one segmentation does not hold both.
let phases = try onSlices([5, 6])
phases.images[1].temporalIndex = 1
guard case .failure(.severalTimePoints) = HorosLegacyROISeg.convert(phases) else { expect(false, "ROIs of two time points in one segmentation"); exit(1) }

// Written and read back whatever its size: the text of a mask or of a long
// outline does not fit a Long String, neither its length field nor its 64
// characters.
func longStrings(_ elements: [DicomBinary.Element]) -> [String] {
    elements.flatMap { element -> [String] in
        (element.vr == "LO" ? [String(decoding: element.value, as: UTF8.self)] : []) + element.items.flatMap(longStrings)
    }
}
func reread(_ series: ROIInterchangeSeries, _ what: String) throws -> ROIInterchangeROI {
    guard case .success(let document) = HorosLegacyROISeg.convert(series) else { expect(false, "\(what) must convert"); exit(1) }
    let bytes = try DicomSEGCodec.encode(document)
    let long = longStrings(DicomBinary.parse(bytes)).filter { $0.count > 64 }
    expect(long.isEmpty, "\(what): a Long String of \(long.first?.count ?? 0) characters")
    let back = DicomSEGCodec.decode(bytes)
    expect(back.diagnoses.isEmpty, "\(what): \(back.diagnoses)")
    return HorosLegacyROISeg.originalROI(from: back.segments[0])!
}
for (width, height, x, y) in [(3, 3, 2, 2), (300, 300, 100, 150), (512, 512, 0, 0), (300, 300, -20, 400)] {
    let series = brushSeries(includeSOP: true)
    series.images[0].rows = 512; series.images[0].columns = 512
    let roi = series.images[0].rois[0]
    roi.brushWidth = width; roi.brushHeight = height; roi.brushOriginX = x; roi.brushOriginY = y
    let mask = Data((0..<width * height).map { $0 % 7 == 0 || $0 % 11 == 3 ? 1 : 0 })
    roi.brushMask = mask
    let back = try reread(series, "brush \(width)x\(height)")
    expect(back.brushWidth == width && back.brushHeight == height && back.brushOriginX == x && back.brushOriginY == y,
           "brush \(width)x\(height): rectangle")
    expect(back.brushMask == mask, "brush \(width)x\(height) at \(x),\(y): mask")
}
let outline = polygonSeries()
outline.images[0].rows = 64; outline.images[0].columns = 64
outline.images[0].rois[0].name = "outline of a structure whose name takes more than the characters a Long String holds"
outline.images[0].rois[0].points = (0..<5000).map { index in
    let angle = Double(index) * 2 * Double.pi / 5000
    return point(32 + 20 * cos(angle), 32 + 20 * sin(angle))
}
let restoredOutline = try reread(outline, "outline of 5000 vertices")
expect(restoredOutline.points == outline.images[0].rois[0].points, "5000 vertices reversible")
expect(restoredOutline.name == outline.images[0].rois[0].name, "long name")

// Objects written before hold everything in the Long String.
var before = kidney
before.provenance = "derived-from-legacy-roi;brush;t=\(ROIInterchangeType.brush.rawValue);b=3x3@2,2;m=110110000"
expect(HorosLegacyROISeg.originalROI(from: before)?.brushMask == Data([1, 1, 0, 1, 1, 0, 0, 0, 0]), "mask written before")

// A rectangle that is not in the image, as a damaged file may state, has no mask in it.
for rectangle in ["2x2@9223372036854775807,0", "2x2@7,0", "9223372036854775807x2@0,0", "2x2@0,-1"] {
    before.provenance = "derived-from-legacy-roi;brush;t=\(ROIInterchangeType.brush.rawValue);b=\(rectangle);c=8"
    expect(HorosLegacyROISeg.originalROI(from: before)?.brushMask == nil, "a mask for \(rectangle)")
}
// A program that renames a segment may leave the private text of its former name.
var renamed = first
renamed.segments[0].label = outline.images[0].rois[0].name
var renamedElements = DicomBinary.parse(try DicomSEGCodec.encode(renamed)).filter { $0.group != 2 }
let segmentSequence = renamedElements.firstIndex { $0.group == 0x0062 && $0.element == 0x0002 }!
let segmentLabel = renamedElements[segmentSequence].items[0].firstIndex { $0.group == 0x0062 && $0.element == 0x0005 }!
func labelReread() throws -> String {
    DicomSEGCodec.decode(try DicomBinary.file(classUID: DicomSEGCodec.sopClassUID, instanceUID: "1.2.3", dataset: renamedElements)).segments[0].label
}
expect(try labelReread() == renamed.segments[0].label, "whole name")
renamedElements[segmentSequence].items[0][segmentLabel] = DicomBinary.lo(0x0062, 0x0005, "liver")
expect(try labelReread() == "liver", "the name another program gave: \(try labelReread())")

// A value its VR cannot hold is refused.
func refuses(_ what: String, _ change: (inout DicomSEGDocument) -> Void) {
    var document = first
    change(&document)
    do { _ = try DicomSEGCodec.encode(document); expect(false, "\(what) was written") } catch {
        expect(error as? DicomSEGDiagnosis == .valueTooLong, "\(what): \(error)")
    }
}
refuses("a list of 20000 frame numbers") {
    $0.segments[0].frameReferences = [[DicomSEGSourceReference(sopInstanceUID: "1.2.3", sopClassUID: "1.2.3", frameNumbers: Array(1...20000))]]
}
refuses("an identifier of 70000 characters") { $0.identity.studyInstanceUID = String(repeating: "1", count: 70000) }
refuses("70000 rows") { $0.geometry.rows = 70000 }

print("PASS: legacy brush/polygon ROIs become derived SEG without guessing identity, a smoothed outline with the area of its curve")
'''

with tempfile.TemporaryDirectory(prefix='horos-legacy-roi-seg-') as tmp:
    path = Path(tmp)
    (path / 'main.swift').write_text(driver)
    built = subprocess.run(
        ['xcrun', '--sdk', 'macosx', 'swiftc',
         '-O', '-o', str(path / 'test'),  # optimized, as the conversion is timed
         *isix_modules.module_flags('IsiXROI', path / 'modules'), *isix_modules.module_flags('IsiXDICOMFile', path / 'modules'),
         str(source), str(seg), str(interchange), str(archive),
         str(path / 'main.swift')],
        capture_output=True, text=True)
    if built.returncode != 0:
        failures.append('HorosLegacyROISeg.swift did not compile:\n%s' % built.stderr[-2000:])
    else:
        ran = subprocess.run([str(path / 'test')], capture_output=True, text=True, timeout=300)
        print(ran.stdout.strip())
        if ran.returncode != 0:
            failures.append('the conversion contract failed: %s' % (ran.stderr or ran.stdout)[-1500:])

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: identified brush and closed-polygon ROIs become derived SEG; archives without SOP are refused')
