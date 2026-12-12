#!/usr/bin/env python3
"""A DICOMExport whose source must be decompressed first writes its image once.

DICOMExport writes its pixels over the attributes of the source file and
writes the result in explicit little endian. When that cannot be done with the
codecs of the process (here: an RLE pixel data left in a private sequence of
the source, which no codec registered in the harness decodes), the write is
made again, once, over a copy of the source that the database's decompression
rewrote. That second try went through the whole write again: the pixels of a
curved reformation, which the export turns a quarter turn itself
(rotateRawDataBy90degrees), were turned a second time, the instance number
skipped one, the exporter kept the deleted copy as its source and never tried
again, and a write that failed still answered the path it was given.

DICOMExport.swift and DICOMExport+Dataset.swift are compiled as they are
written (tests/dicom_export_harness.py; exit 2 without the DCMTK of the Debug
build), the decompression standing in as a copy of an explicit little endian
version of the source. The driver:

- gives one exporter 16-bit pixels of 8 x 6 to turn, twice, over the
  compressed source: each file is 6 columns by 8 rows holding the pixels
  turned once clockwise, numbered 1 then 2, written over the decompressed
  copy, which is decompressed once a write and is gone afterwards;
- writes once more where the copy cannot be decompressed: no path, no file;
- over the decompressed source, writes an image with an orientation, a
  position, a slice location and a thickness, then clears them: the second
  file has none of them.
"""
import struct
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dicom_export_harness  # noqa: E402

dicom_export_harness.requirements()

WIDTH, HEIGHT = 8, 6
VALUES = [100 + 3 * index for index in range(WIDTH * HEIGHT)]
LONG_VRS = {b'OB', b'OW', b'OF', b'SQ', b'UT', b'UN'}


def element(group, number, vr, value):
    """One element in explicit VR little endian, padded to an even length."""
    if len(value) % 2:
        value += b'\0' if vr in (b'UI', b'OB') else b' '
    head = struct.pack('<HH', group, number) + vr
    if vr in LONG_VRS:
        return head + struct.pack('<HI', 0, len(value)) + value
    return head + struct.pack('<H', len(value)) + value


def undefined(group, number, vr, body):
    """An element of undefined length, its body closed by a sequence delimiter."""
    return (struct.pack('<HH', group, number) + vr + struct.pack('<HI', 0, 0xFFFFFFFF) + body
            + struct.pack('<HHI', 0xFFFE, 0xE0DD, 0))


def item(body, defined=True):
    if defined:
        return struct.pack('<HHI', 0xFFFE, 0xE000, len(body)) + body
    return struct.pack('<HHI', 0xFFFE, 0xE000, 0xFFFFFFFF) + body + struct.pack('<HHI', 0xFFFE, 0xE00D, 0)


def rle_frame(values):
    """One RLE frame of 16-bit values: the high bytes, then the low bytes, each a literal run."""
    segments = [bytes(value >> 8 for value in values), bytes(value & 0xFF for value in values)]
    encoded = [bytes([len(segment) - 1]) + segment for segment in segments]
    header = struct.pack('<16I', len(encoded), 64, 64 + len(encoded[0]), *([0] * 13))
    frame = header + b''.join(encoded)
    return frame + (b'\0' if len(frame) % 2 else b'')


def encapsulated(values):
    """Pixel data in fragments: an empty offset table and one RLE frame."""
    return undefined(0x7FE0, 0x0010, b'OB', item(b'') + item(rle_frame(values)))


def write_dicom(path, transfer_syntax, manufacturer, compressed):
    uid = '1.2.826.0.1.3680043.8.498.6100.1'
    meta_body = b''.join([
        element(0x0002, 0x0001, b'OB', b'\0\1'),
        element(0x0002, 0x0002, b'UI', b'1.2.840.10008.5.1.4.1.1.2'),
        element(0x0002, 0x0003, b'UI', uid.encode()),
        element(0x0002, 0x0010, b'UI', transfer_syntax.encode()),
        element(0x0002, 0x0012, b'UI', b'1.2.826.0.1.3680043.8.498.1'),
    ])
    meta = element(0x0002, 0x0000, b'UL', struct.pack('<I', len(meta_body))) + meta_body
    # A private sequence holds an image of its own: compressed, no codec of the process
    # writes it in explicit little endian; decompressed, a plain value.
    nested = encapsulated(VALUES) if compressed else element(0x0009, 0x1011, b'LO', b'DECODED')
    native = struct.pack('<%dH' % len(VALUES), *VALUES)
    dataset = b''.join([
        element(0x0008, 0x0016, b'UI', b'1.2.840.10008.5.1.4.1.1.2'),
        element(0x0008, 0x0018, b'UI', uid.encode()),
        element(0x0008, 0x0060, b'CS', b'CT'),
        element(0x0008, 0x0070, b'LO', manufacturer.encode()),
        element(0x0009, 0x0010, b'LO', b'ISIX TEST'),
        undefined(0x0009, 0x1010, b'SQ', item(nested, defined=False)),
        element(0x0010, 0x0010, b'PN', b'QA^Retry'),
        element(0x0010, 0x0020, b'LO', b'LOCAL-EXPORT-QA'),
        element(0x0018, 0x0050, b'DS', b'1'),
        element(0x0020, 0x000D, b'UI', b'1.2.826.0.1.3680043.8.498.6100.10'),
        element(0x0020, 0x000E, b'UI', b'1.2.826.0.1.3680043.8.498.6100.20'),
        element(0x0020, 0x0013, b'IS', b'1'),
        element(0x0020, 0x0032, b'DS', b'0\\0\\0'),
        element(0x0020, 0x0037, b'DS', b'1\\0\\0\\0\\1\\0'),
        element(0x0020, 0x1041, b'DS', b'0'),
        element(0x0028, 0x0002, b'US', struct.pack('<H', 1)),
        element(0x0028, 0x0004, b'CS', b'MONOCHROME2'),
        element(0x0028, 0x0010, b'US', struct.pack('<H', HEIGHT)),
        element(0x0028, 0x0011, b'US', struct.pack('<H', WIDTH)),
        element(0x0028, 0x0030, b'DS', b'0.5\\0.5'),
        element(0x0028, 0x0100, b'US', struct.pack('<H', 16)),
        element(0x0028, 0x0101, b'US', struct.pack('<H', 16)),
        element(0x0028, 0x0102, b'US', struct.pack('<H', 15)),
        element(0x0028, 0x0103, b'US', struct.pack('<H', 0)),
        encapsulated(VALUES) if compressed else element(0x7FE0, 0x0010, b'OW', native),
    ])
    path.write_bytes(b'\0' * 128 + b'DICM' + meta + dataset)


# The decompression stands in as a copy of the decompressed version over each
# file it is given, counted; nothing when there is none.
STUBS = dicom_export_harness.STUBS.replace(
    'func convertNow(_ paths: [String], mode: FileConversionMode, into destination: String?) -> Bool { true }',
    '''func convertNow(_ paths: [String], mode: FileConversionMode, into destination: String?) -> Bool {
        decompressions += 1
        guard let copy = decompressedCopy else { return true }
        for path in paths {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.copyItem(atPath: copy, toPath: path)
        }
        return true
    }''') + '''
nonisolated(unsafe) var decompressions = 0
nonisolated(unsafe) var decompressedCopy: String?
'''
if STUBS == dicom_export_harness.STUBS:
    print('FAIL: the stand-in of the decompression is no longer where this test replaces it')
    raise SystemExit(1)
dicom_export_harness.STUBS = STUBS

DRIVER = r'''
import Foundation

func fail(_ reason: String) -> Never { print("FAIL: " + reason); exit(1) }

func text(_ file: IsiXDCMTKFile, _ tag: UInt32) -> String {
    file.dataset.string(forTag: tag).map { String(cString: $0).trimmingCharacters(in: .whitespaces) } ?? "-"
}

// What a written file carries: its matrix, its number, its pixels, the source
// it was written over (its manufacturer) and what places it.
func read(_ path: String) -> String {
    let file = IsiXDCMTKFile()
    guard (try? file.read(fileAtPath: path)) != nil else { fail("\(path) cannot be read back") }
    file.loadAllDataIntoMemory()
    var rows: UInt16 = 0, columns: UInt16 = 0
    _ = file.dataset.getUInt16(&rows, forTag: 0x0028_0010, index: 0)
    _ = file.dataset.getUInt16(&columns, forTag: 0x0028_0011, index: 0)
    let pixels = file.dataset.bytes(forTag: 0x7fe0_0010).map { data in
        data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }.map(String.init).joined(separator: ",")
    } ?? "-"
    let placed = [UInt32(0x0020_0032), 0x0020_0037, 0x0020_1041, 0x0018_0050].filter { file.dataset.hasElement(forTag: $0, length: nil) }.count
    return "\(columns)x\(rows) instance=\(text(file, 0x0020_0013)) over=\(text(file, 0x0008_0070)) placed=\(placed) pixels=\(pixels)"
}

// The pixels given to each write, in a buffer of their own: the export turns them in place.
func pixels(_ values: [UInt16]) -> UnsafeMutablePointer<UInt8> {
    let buffer = UnsafeMutablePointer<UInt16>.allocate(capacity: values.count)
    buffer.initialize(from: values, count: values.count)
    return UnsafeMutableRawPointer(buffer).assumingMemoryBound(to: UInt8.self)
}

// retry <compressed> <decompressed> <folder>
let arguments = CommandLine.arguments
UserDefaults.standard.set(true, forKey: "useDCMTKForDicomExport")
let compressed = arguments[2], folder = arguments[4]
let values: [UInt16] = (0..<48).map { UInt16(100 + 3 * $0) }
let copy = (FileManager.default.tmpDirPath() as NSString).appendingPathComponent((compressed as NSString).lastPathComponent)

let exporter = DICOMExport()
exporter.setSourceFile(compressed)
exporter.rotateRawDataBy90degrees = true
for index in 1...3 {
    // The third write finds nothing to decompress the copy with.
    decompressedCopy = index == 3 ? nil : arguments[3]
    _ = exporter.setPixelData(pixels(values), samplesPerPixel: 1, bitsPerSample: 16, width: 8, height: 6)
    exporter.setSigned(false)
    exporter.setOffset(0)
    exporter.setModalityAsSource(true)
    let path = folder + "/turned-\(index).dcm"
    let written = exporter.writeDCMFile(path)
    let exists = FileManager.default.fileExists(atPath: path)
    print("turned-\(index): returned=\(written == path ? "path" : written == nil ? "nil" : written!) "
          + "decompressions=\(decompressions) copy-left=\(FileManager.default.fileExists(atPath: copy)) "
          + (exists ? read(path) : "no file"))
}

// The geometry of one image, then none, over the decompressed source.
let plain = DICOMExport()
plain.setSourceFile(arguments[3])
for (index, clears) in [(1, false), (2, true)] {
    var orientation: [Float] = [0, 1, 0, 0, 0, -1]
    var position: [Float] = [10, 20, 30]
    if clears {
        plain.clearGeometry()
    } else {
        plain.setOrientation(&orientation)
        plain.setPosition(&position)
        plain.setSlicePosition(30)
        plain.setSliceThickness(2)
    }
    _ = plain.setPixelData(pixels(values), samplesPerPixel: 1, bitsPerSample: 16, width: 8, height: 6)
    plain.setSigned(false)
    plain.setOffset(0)
    plain.setModalityAsSource(true)
    let path = folder + "/geometry-\(index).dcm"
    guard plain.writeDCMFile(path) == path else { fail("geometry-\(index) was not written") }
    print("geometry-\(index): " + read(path))
}
'''


def turned_clockwise(values, width, height):
    """The pixels of a width x height image turned a quarter turn clockwise: height columns, width rows."""
    return [values[(height - 1 - column) * width + row] for row in range(width) for column in range(height)]


TURNED = ','.join(map(str, turned_clockwise(VALUES, WIDTH, HEIGHT)))
STORED = ','.join(map(str, VALUES))
EXPECTED = {
    'turned-1': 'returned=path decompressions=1 copy-left=false 6x8 instance=1 over=DECOMPRESSED placed=0 pixels=' + TURNED,
    'turned-2': 'returned=path decompressions=2 copy-left=false 6x8 instance=2 over=DECOMPRESSED placed=0 pixels=' + TURNED,
    'turned-3': 'returned=nil decompressions=3 copy-left=false no file',
    'geometry-1': '8x6 instance=1 over=DECOMPRESSED placed=4 pixels=' + STORED,
    'geometry-2': '8x6 instance=2 over=DECOMPRESSED placed=0 pixels=' + STORED,
}

failures = []
with tempfile.TemporaryDirectory(prefix='isix-export-retry-') as directory:
    work = Path(directory)
    check = dicom_export_harness.build(work, DRIVER)
    sources = work / 'sources'
    sources.mkdir()
    write_dicom(sources / 'retry-source.dcm', '1.2.840.10008.1.2.5', 'COMPRESSED', compressed=True)
    write_dicom(sources / 'decompressed.dcm', '1.2.840.10008.1.2.1', 'DECOMPRESSED', compressed=False)
    output = work / 'out'
    output.mkdir()
    said = dicom_export_harness.driver(check, 'retry', sources / 'retry-source.dcm', sources / 'decompressed.dcm', output)
    carried = dict(line.split(': ', 1) for line in said.splitlines() if ': ' in line)
    for name, expected in EXPECTED.items():
        if carried.get(name) != expected:
            failures.append('%s is\n    %s\nnot\n    %s' % (name, carried.get(name), expected))

if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    raise SystemExit(1)
print('PASS: a write retried over the decompressed copy of its source turns its pixels once, keeps its instance '
      'number, gives the exporter its source back for the next write, answers no path when nothing was written, '
      'and an exporter cleared of its geometry places its next image nowhere')
