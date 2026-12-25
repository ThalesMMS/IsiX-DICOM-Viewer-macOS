#!/usr/bin/env python3
"""A cropped image is the rectangle asked for, and says where that rectangle is.

Cutting a rectangle out of a DICOM image and leaving Image Position (Patient)
alone puts the crop where the whole image was, so every measurement, reformat and
fusion against it is out by the offset of the corner. The position of the new
first pixel is the old position plus the two in-plane directions, each travelled
by the number of pixels dropped times the spacing along that direction.

The two names are easy to swap and the result still looks plausible, so they are
stated here as well as in the code: Image Orientation (Patient) gives the
direction of increasing column index first and of increasing row index second,
while Pixel Spacing gives the distance between rows first and between columns
second.

What else is given in pixels of the image goes with it: the planes of a color
image stored plane by plane, the calibrated regions of an ultrasound image, the
position of every frame of an enhanced object, the display shutter. The overlays
have the size of the whole image and do not stay. What cannot be cropped right
is refused before a file is written.

The arithmetic is checked here against an independent calculation, and the real
writer is run over a double of the DICOM file, which keeps what is put in it.
test-crop-export-result.py runs it over DCMTK and reads the files back.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []

# The writer is Swift (DicomFile+DICOMCrop.swift) over the DCMTK adapter; the
# adapter's encapsulation test is both DCMTK predicates together.
writer = (root / 'Horos/Sources/DicomFile+DICOMCrop.swift').read_text()
adapter = (root / 'Horos/Sources/Adapters/DCMTK/IsiXDCMTKFile.mm').read_text()
at = writer.find('class func writeCrop(ofFile source:')
body = writer[at:writer.find('private static func cropFailure', at)] if at >= 0 else ''
if not body:
    failures.append('the crop writer is gone')
else:
    for wanted, why in (
        ('CroppedImageGeometry.position(position:', 'nothing works out where the crop sits'),
        ('DicomFileTag.imagePositionPatient, in: dataset)', 'the crop keeps the position of the whole image'),
        ('cropHeight), forTag: DicomFileTag.rows', 'Rows is not set to the rectangle'),
        ('cropWidth), forTag: DicomFileTag.columns', 'Columns is not set to the rectangle'),
        ('IsiXDCMTKFile.generateUID(root: .instance)', 'the derived instance keeps the identity of the original'),
        ('DicomFileTag.sourceImageSequence', 'nothing says which image this came from'),
        ('DERIVED', 'the derived instance is not marked as one'),
    ):
        if wanted not in body:
            failures.append('%s (%s missing)' % (why, wanted))
    # Current DCMTK distinguishes encapsulated storage from compressed pixel
    # data. Require both predicates in the same refusal guard, before any pixel
    # read: checking that the method names merely occur would miss a bypass.
    encapsulated = adapter[adapter.find('- (BOOL)originalTransferSyntaxIsEncapsulated'):]
    encapsulated = encapsulated[:encapsulated.find('\n}\n')]
    compressed_guard = re.search(r'if\s+file\.originalTransferSyntaxIsEncapsulated\s*\{\s*throw\s+cropFailure\(', body)
    pixel_read = body.find('dataset.bytes(forTag: DicomFileTag.pixelData)')
    if (not compressed_guard or pixel_read < 0 or compressed_guard.start() >= pixel_read or
            not re.search(r'xfer\.usesEncapsulatedFormat\(\)\s*&&\s*xfer\.isPixelDataCompressed\(\)', encapsulated)):
        failures.append('compressed pixel data is not refused before the crop reads pixels')

    # It writes somewhere else, and the source is only ever read.
    if 'try file.write(toPath: destination' not in body:
        failures.append('the writer does not save to the destination it was given')
    if re.search(r'write\(toPath:\s*source', body):
        failures.append('the writer saves over the source')

for failure in failures:
    print('FAIL: %s' % failure)
reported = len(failures)

main = r'''import Foundation

func numbers(_ values: [Double]) -> [NSNumber] { values.map { NSNumber(value: $0) } }
func close(_ a: [NSNumber]?, _ b: [Double], _ what: String) {
    guard let a = a, a.count == b.count else { preconditionFailure("\(what): \(String(describing: a))") }
    for (x, y) in zip(a.map { $0.doubleValue }, b) {
        precondition(abs(x - y) < 1e-9, "\(what): \(a.map { $0.doubleValue }) against \(b)")
    }
}

// An axial image at the usual corner, 1 mm pixels: the crop moves by the pixels
// dropped, in millimetres.
let axial = numbers([-128, -128, 73])
let identity = numbers([1, 0, 0, 0, 1, 0])
let oneMillimetre = numbers([1, 1])
close(CroppedImageGeometry.position(position: axial, orientation: identity,
                                    spacing: oneMillimetre, column: 40, row: 30),
      [-88, -98, 73], "1 mm pixels")
close(CroppedImageGeometry.position(position: axial, orientation: identity,
                                    spacing: oneMillimetre, column: 0, row: 0),
      [-128, -128, 73], "no crop is no move")

// Spacing is between rows first, between columns second - so an image with
// different spacings moves differently along each axis, and swapping the two
// gives a different answer. This is the case that catches the swap.
let apart = numbers([0.5, 2.0])          // 0.5 mm between rows, 2 mm between columns
close(CroppedImageGeometry.position(position: axial, orientation: identity,
                                    spacing: apart, column: 10, row: 10),
      [-128 + 10 * 2.0, -128 + 10 * 0.5, 73], "spacing is rows first")

// Orientation is the column direction first. A sagittal image moves along Y and Z.
let sagittal = numbers([0, 1, 0, 0, 0, -1])
close(CroppedImageGeometry.position(position: numbers([10, -100, 50]), orientation: sagittal,
                                    spacing: numbers([1, 1]), column: 20, row: 5),
      [10, -80, 45], "sagittal")

// Geometry it cannot use is refused rather than guessed at.
precondition(CroppedImageGeometry.position(position: numbers([0, 0]), orientation: identity,
                                           spacing: oneMillimetre, column: 1, row: 1) == nil)
precondition(CroppedImageGeometry.position(position: axial, orientation: numbers([1, 0, 0]),
                                           spacing: oneMillimetre, column: 1, row: 1) == nil)
precondition(CroppedImageGeometry.position(position: axial, orientation: identity,
                                           spacing: numbers([Double.nan, 1]), column: 1, row: 1) == nil)

// A rectangle is brought inside the image rather than reading past its end.
func rect(_ c: Int, _ r: Int, _ w: Int, _ h: Int) -> [Int] {
    CroppedImageGeometry.rectangleInside(columns: 256, rows: 256, column: c, row: r,
                                         width: w, height: h).map { $0.intValue }
}
precondition(rect(40, 30, 100, 80) == [40, 30, 100, 80])
precondition(rect(200, 200, 100, 100) == [200, 200, 56, 56], "\(rect(200, 200, 100, 100))")
precondition(rect(-10, -10, 20, 20) == [0, 0, 10, 10], "\(rect(-10, -10, 20, 20))")
precondition(rect(300, 300, 10, 10) == [256, 256, 0, 0])
precondition(rect(0, 0, 0, 0) == [0, 0, 0, 0])
precondition(rect(10, 10, -5, -5) == [10, 10, 0, 0])

// Three planes of a 4 x 4 frame, 2 x 2 cut from (2, 2); then the same colors
// pixel by pixel, two frames, and 16 bits.
let inner = CropRectangle(column: 2, row: 2, width: 2, height: 2)
func cut(_ bytes: [UInt8], bytesPerSample: Int = 1, samples: Int, planar: Bool) -> [UInt8]? {
    bytes.withUnsafeBytes {
        CroppedImageGeometry.samples($0, columns: 4, rows: 4, bytesPerSample: bytesPerSample, samples: samples, planar: planar, rectangle: inner)
    }.map { Array($0) }
}
let red = Array(0 ..< 16) as [UInt8], planes = red + red.map { $0 + 100 } + red.map { $0 + 200 }
precondition(cut(planes, samples: 3, planar: true) == [10, 11, 14, 15, 110, 111, 114, 115, 210, 211, 214, 215])
precondition(cut(planes + planes, samples: 3, planar: true)! == cut(planes, samples: 3, planar: true)! + cut(planes, samples: 3, planar: true)!)
precondition(cut(red.flatMap { [$0, $0 + 100, $0 + 200] }, samples: 3, planar: false) == [10, 110, 210, 11, 111, 211, 14, 114, 214, 15, 115, 215])
precondition(cut(red.flatMap { [$0, 7] }, bytesPerSample: 2, samples: 1, planar: false) == [10, 7, 11, 7, 14, 7, 15, 7])
precondition(cut(Array(red.dropLast()), samples: 1, planar: false) == nil)

// A region wholly inside keeps its reference pixel; one the crop trims has it
// moved by what is trimmed, so that a pixel has the same physical position.
let region = CroppedUltrasoundRegion(minX: 10, minY: 20, maxX: 50, maxY: 60, referenceX: 5, referenceY: 0)
precondition(region.cropped(to: CropRectangle(column: 4, row: 6, width: 100, height: 100))
             == CroppedUltrasoundRegion(minX: 6, minY: 14, maxX: 46, maxY: 54, referenceX: 5, referenceY: 0))
let trimmed = region.cropped(to: CropRectangle(column: 30, row: 25, width: 10, height: 100))!
precondition(trimmed == CroppedUltrasoundRegion(minX: 0, minY: 0, maxX: 9, maxY: 35, referenceX: -15, referenceY: -5), "\(trimmed)")
precondition((35 - 30) - trimmed.minX - trimmed.referenceX! == 35 - region.minX - region.referenceX!)
precondition(region.cropped(to: CropRectangle(column: 51, row: 20, width: 10, height: 10)) == nil)
precondition(region.cropped(to: CropRectangle(column: 50, row: 60, width: 1, height: 1)) != nil)
precondition(CroppedUltrasoundRegion(minX: 0, minY: 0, maxX: 9, maxY: 9).cropped(to: CropRectangle(column: 5, row: 5, width: 2, height: 2))
             == CroppedUltrasoundRegion(minX: 0, minY: 0, maxX: 1, maxY: 1))

print("PASS: the crop moves by the pixels dropped, and its rectangle stays inside the image")
'''

# The writer itself, over a double of the file it reads and writes.
WRITER = r'''import Foundation

class DicomFile: NSObject {}
enum DCMPixParsedFileCache { static let lock = NSRecursiveLock() }
enum HorosObjCException {
    static func locked<T>(_ lock: NSRecursiveLock, _ body: () -> T) -> T { body() }
    static func lockedThrowing(_ lock: NSRecursiveLock, _ body: () throws -> Void) throws { try body() }
}
let IsiXDCMTKConditionTextKey = "text"

final class IsiXDCMTKItem {
    var values: [UInt32: String] = [:], sequences: [UInt32: [IsiXDCMTKItem]] = [:], pixels = Data()
    init(_ values: [UInt32: String] = [:], _ sequences: [UInt32: [IsiXDCMTKItem]] = [:]) { self.values = values; self.sequences = sequences }
    @discardableResult func getUInt16(_ value: UnsafeMutablePointer<UInt16>, forTag tag: UInt32, index: UInt) -> Bool {
        value.pointee = values[tag].flatMap { UInt16($0) } ?? 0
        return values[tag] != nil
    }
    func firstString(forTag tag: UInt32) -> Data? { values[tag].map { Data($0.utf8) } }
    func stringArray(forTag tag: UInt32) -> Data? { firstString(forTag: tag) }
    func bytes(forTag tag: UInt32) -> Data? { pixels }
    func item(at index: Int, ofSequence tag: UInt32) -> IsiXDCMTKItem? {
        guard let items = sequences[tag], items.indices.contains(index) else { return nil }
        return items[index]
    }
    func findOrCreateItem(at index: Int, ofSequence tag: UInt32) throws -> IsiXDCMTKItem {
        let item = IsiXDCMTKItem()
        sequences[tag, default: []].append(item)
        return item
    }
    func putString(_ value: UnsafePointer<CChar>, forTag tag: UInt32) throws { values[tag] = String(cString: value) }
    func putUInt16(_ value: UInt16, forTag tag: UInt32) throws { values[tag] = String(value) }
    func putBytes(_ data: Data, forTag tag: UInt32) throws { pixels = data }
    func removeElement(forTag tag: UInt32) { values[tag] = nil; sequences[tag] = nil }
    func removeItem(at index: Int, ofSequence tag: UInt32) { sequences[tag]?.remove(at: index) }
    func removeAllElements(ofGroup group: UInt16) { values = values.filter { $0.key >> 16 != UInt32(group) } }
}
final class IsiXDCMTKFile {
    enum Root { case instance }
    nonisolated(unsafe) static var read = IsiXDCMTKFile(IsiXDCMTKItem()), written = 0
    let dataset: IsiXDCMTKItem, metaInfo = IsiXDCMTKItem(), originalTransferSyntaxIsEncapsulated = false
    init(_ dataset: IsiXDCMTKItem) { self.dataset = dataset }
    static func file(atPath path: String) throws -> IsiXDCMTKFile { read }
    static func generateUID(root: Root) -> String { "1.2.3" }
    func write(toPath path: String, transferSyntax: String, removingPadding: Bool) throws { Self.written += 1 }
}
TAGS

/// An 8 x 6 image of these samples, cropped to 4 x 3 pixels from (2, 1); the reason when it is refused.
func crop(_ dataset: IsiXDCMTKItem, samples: Int = 1, frames: Int = 1) -> String? {
    dataset.values.merge([DicomFileTag.rows: "6", DicomFileTag.columns: "8", DicomFileTag.bitsAllocated: "8",
                          DicomFileTag.samplesPerPixel: "\(samples)"]) { own, _ in own }
    dataset.pixels = Data((0 ..< 48 * samples * frames).map { UInt8($0 % 251) })
    IsiXDCMTKFile.read = IsiXDCMTKFile(dataset)
    IsiXDCMTKFile.written = 0
    do {
        try DicomFile.writeCrop(ofFile: "in", toPath: "out", column: 2, row: 1, width: 4, height: 3, seriesUID: "1", seriesNumber: 1)
        precondition(IsiXDCMTKFile.written == 1)
        return nil
    } catch {
        precondition(IsiXDCMTKFile.written == 0, "a refused crop was written")
        return error.localizedDescription
    }
}
func same(_ text: String?, _ expected: [Double], _ what: String) {
    let values = (text ?? "").components(separatedBy: "\\").map { Double($0) ?? .nan }
    precondition(values.count == expected.count && zip(values, expected).allSatisfy { abs($0 - $1) < 1e-6 }, "\(what): \(text ?? "none") against \(expected)")
}

// Color stored plane by plane: each plane is cropped, and stays a plane.
let color = IsiXDCMTKItem([0x0028_0006: "1", DicomFileTag.photometricInterpretation: "RGB"])
precondition(crop(color, samples: 3) == nil)
let row = [10, 11, 12, 13, 18, 19, 20, 21, 26, 27, 28, 29]
precondition(color.pixels.map { Int($0) } == [0, 48, 96].flatMap { plane in row.map { $0 + plane } }, "\(Array(color.pixels))")
precondition(color.values[0x0028_0006] == "1" && color.values[DicomFileTag.rows] == "3" && color.values[DicomFileTag.columns] == "4")

// Shared color samples are not cropped, and nothing is written.
for photometric in ["YBR_FULL_422", "YBR_PARTIAL_420 "] {
    precondition(crop(IsiXDCMTKItem([DicomFileTag.photometricInterpretation: photometric]), samples: 3)?.contains("YBR_") == true, photometric)
}

// Ultrasound: a measure has the region, the unit and the scale it had in the whole image.
func region(_ limits: [Int], unit: Int, delta: Double, reference: (Int, Int)?) -> IsiXDCMTKItem {
    var values: [UInt32: String] = [0x0018_6018: "\(limits[0])", 0x0018_601A: "\(limits[1])", 0x0018_601C: "\(limits[2])", 0x0018_601E: "\(limits[3])",
                                    0x0018_6024: "\(unit)", 0x0018_602C: "\(delta)", 0x0018_6028: "7"]
    if let reference { (values[0x0018_6020], values[0x0018_6022]) = ("\(reference.0)", "\(reference.1)") }
    return IsiXDCMTKItem(values)
}
/// The unit, the length and the physical abscissa of the first point of a horizontal line.
func measure(_ dataset: IsiXDCMTKItem, from x: Int, to end: Int, row y: Int) -> [Double]? {
    for region in dataset.sequences[0x0018_6011] ?? [] {
        func value(_ tag: UInt32) -> Double { Double(region.values[tag] ?? "") ?? 0 }
        let columns = value(0x0018_6018) ... value(0x0018_601C), rows = value(0x0018_601A) ... value(0x0018_601E)
        guard columns.contains(Double(x)), columns.contains(Double(end)), rows.contains(Double(y)) else { continue }
        let delta = value(0x0018_602C)
        return [value(0x0018_6024), Double(end - x) * delta, value(0x0018_6028) + (Double(x) - columns.lowerBound - value(0x0018_6020)) * delta]
    }
    return nil
}
func ultrasound() -> IsiXDCMTKItem {
    IsiXDCMTKItem([:], [0x0018_6011: [region([0, 0, 3, 5], unit: 3, delta: 0.5, reference: (1, 2)), region([6, 4, 7, 5], unit: 3, delta: 9, reference: nil),
                                      region([4, 0, 7, 5], unit: 4, delta: 0.25, reference: nil)]])
}
let whole = ultrasound(), cut = ultrasound()
precondition(crop(cut) == nil)
for (x, end) in [(2, 3), (4, 5)] {
    let before = measure(whole, from: x, to: end, row: 2), after = measure(cut, from: x - 2, to: end - 2, row: 1)
    precondition(before != nil && before == after, "\(before ?? []) in the whole image, \(after ?? []) in the crop")
}
precondition(cut.sequences[0x0018_6011]?.count == 2, "a region outside the crop stays")
precondition(cut.sequences[0x0018_6011]?[0].values[0x0018_6020] == "-1" && cut.sequences[0x0018_6011]?[1].values[0x0018_6020] == nil)
let outside = IsiXDCMTKItem([:], [0x0018_6011: [region([7, 0, 7, 5], unit: 3, delta: 1, reference: nil)]])
precondition(crop(outside) == nil && outside.sequences[0x0018_6011] == nil, "an empty sequence of regions stays")

// Enhanced: each frame's position moves by its own orientation and spacing.
let axes = "1\\0\\0\\0\\1\\0", sagittal = "0\\1\\0\\0\\0\\-1"
func group(position: String? = nil, orientation: String? = nil, spacing: String? = nil) -> IsiXDCMTKItem {
    var groups: [UInt32: [IsiXDCMTKItem]] = [:]
    if let position { groups[DicomFileTag.planePositionSequence] = [IsiXDCMTKItem([DicomFileTag.imagePositionPatient: position])] }
    if let orientation { groups[DicomFileTag.planeOrientationSequence] = [IsiXDCMTKItem([DicomFileTag.imageOrientationPatient: orientation])] }
    if let spacing { groups[0x0028_9110] = [IsiXDCMTKItem([DicomFileTag.pixelSpacing: spacing])] }
    return IsiXDCMTKItem([:], groups)
}
func enhanced(shared: IsiXDCMTKItem, frames: [IsiXDCMTKItem]) -> IsiXDCMTKItem {
    IsiXDCMTKItem([:], [DicomFileTag.sharedFunctionalGroupsSequence: [shared], DicomFileTag.perFrameFunctionalGroupsSequence: frames])
}
func position(_ item: IsiXDCMTKItem?) -> String? { item?.sequences[DicomFileTag.planePositionSequence]?.first?.values[DicomFileTag.imagePositionPatient] }
let volume = enhanced(shared: group(orientation: axes, spacing: "0.5\\0.8"),
                      frames: [group(position: "2\\3\\0"), group(position: "2\\3\\5"), group(position: "2\\3\\10", orientation: sagittal, spacing: "1\\2")])
precondition(crop(volume, frames: 3) == nil)
precondition(volume.pixels.count == 36)
for (frame, expected) in zip(volume.sequences[DicomFileTag.perFrameFunctionalGroupsSequence]!, [[3.6, 3.5, 0], [3.6, 3.5, 5], [2, 7, 9]]) {
    same(position(frame), expected, "a frame of an enhanced object")
}
let cine = enhanced(shared: group(position: "2\\3\\0", spacing: "0.5\\0.8"), frames: [group(orientation: axes), group(orientation: axes)])
precondition(crop(cine, frames: 2) == nil)
same(position(cine.sequences[DicomFileTag.sharedFunctionalGroupsSequence]?.first), [3.6, 3.5, 0], "a position the frames share")

// A position that cannot be moved, or not alike for the frames that share it, refuses the file.
for (what, dataset) in [("no orientation", enhanced(shared: group(spacing: "1\\1"), frames: [group(position: "0\\0\\0")])),
                        ("no spacing", enhanced(shared: group(orientation: axes), frames: [group(position: "0\\0\\0")])),
                        ("two planes at one position", enhanced(shared: group(position: "0\\0\\0", spacing: "1\\1"),
                                                                frames: [group(orientation: axes), group(orientation: sagittal)]))] {
    precondition(crop(dataset)?.isEmpty == false, "\(what): written with the position of the whole image")
}
// An enhanced object without positions has none to move.
precondition(crop(enhanced(shared: group(spacing: "1\\1"), frames: [group(), group()]), frames: 2) == nil)

// The plane of an image of one frame, a detector's, the shutter, and the overlays.
let single = IsiXDCMTKItem([DicomFileTag.imagePositionPatient: "2\\3\\1", DicomFileTag.imageOrientationPatient: axes, DicomFileTag.pixelSpacing: "0.5\\0.8",
                            0x0018_1602: "3", 0x0018_1604: "5", 0x0018_1606: "1", 0x0018_1608: "4", 0x0018_1610: "4\\5",
                            0x0018_1620: "2\\3\\2\\6\\5\\4", 0x6000_0010: "6", 0x6002_0050: "1\\1"],
                           [0x0054_0022: [IsiXDCMTKItem([DicomFileTag.imagePositionPatient: "2\\3\\7", DicomFileTag.imageOrientationPatient: axes])]])
precondition(crop(single) == nil)
same(single.values[DicomFileTag.imagePositionPatient], [3.6, 3.5, 1], "an image of one frame")
same(single.sequences[0x0054_0022]?.first?.values[DicomFileTag.imagePositionPatient], [3.6, 3.5, 7], "a detector")
for (tag, expected) in [(0x0018_1602, [1]), (0x0018_1604, [3]), (0x0018_1606, [0]), (0x0018_1608, [3]), (0x0018_1610, [3, 3]),
                        (0x0018_1620, [1, 1, 1, 4, 4, 2])] as [(UInt32, [Double])] { same(single.values[tag], expected, "the shutter") }
precondition(!single.values.keys.contains { $0 >> 24 == 0x60 }, "an overlay of the whole image stays")
print("PASS: the writer moves what is given in pixels, and refuses what it cannot crop")
'''
reading = (root / 'Horos/Sources/DicomFile+DICOMReading.swift').read_text()
fields = (root / 'Horos/Sources/DicomFile+DCMTKFields.swift').read_text()
tags = (reading[reading.index('enum DicomFileTag'):reading.index('/// The value of a C string')]
        + fields[fields.index('func dicomFileString'):fields.index('/// The values other parts')])

with tempfile.TemporaryDirectory(prefix='horos-crop-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(main)
    build = subprocess.run(['swiftc', str(root / 'Horos/Sources/CroppedImageGeometry.swift'),
                            str(p / 'main.swift'), '-o', str(p / 'test')],
                           capture_output=True, text=True)
    if build.returncode:
        print(build.stderr.strip()[-2000:])
        sys.exit('the crop geometry did not compile')
    checks = subprocess.run([str(p / 'test')], capture_output=True, text=True)
    print((checks.stdout + checks.stderr).strip())
    if checks.returncode:
        failures.append('the crop geometry does not put the rectangle where it belongs')
    (p / 'main.swift').write_text(WRITER.replace('TAGS\n', tags))
    (p / 'Writer.swift').write_text('import Foundation\n' + writer[writer.index('@objc(DICOMCrop)'):].replace(
        '@objc(DICOMCrop) @implementation extension', 'extension').replace('@objc(writeCropOfFile:toPath:column:row:width:height:seriesUID:seriesNumber:error:)', ''))
    build = subprocess.run(['swiftc', str(root / 'Horos/Sources/CroppedImageGeometry.swift'), str(p / 'Writer.swift'),
                            str(p / 'main.swift'), '-o', str(p / 'writer')], capture_output=True, text=True)
    if build.returncode:
        print(build.stderr.strip()[-3000:])
        sys.exit('the crop writer did not compile over the double of the file')
    checks = subprocess.run([str(p / 'writer')], capture_output=True, text=True)
    print((checks.stdout + checks.stderr).strip()[-2000:])
    if checks.returncode:
        failures.append('the writer does not crop what is given in pixels of the image')

for failure in failures[reported:]:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: a crop is the rectangle asked for, at the position that rectangle has')
