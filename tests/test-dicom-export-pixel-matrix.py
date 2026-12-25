#!/usr/bin/env python3
"""The images a plugin derives keep their rows, columns and values.

DICOMExport makes 16-bit pixels square when their rows and columns are not
spaced alike: it resamples them, which adds rows and, at an edge, values that
were not there. A viewer's export asks for that. The plugin interface says that
whole values are read back as they were given, and Pixel Spacing tells both
spacings, so its adapter asks the exporter to keep the matrix.

DICOMExport.swift and DICOMExport+Dataset.swift are compiled as they are written
(tests/dicom_export_harness.py; exit 2 without the DCMTK of the Debug build).
Over a source that lies nowhere in the patient (a report), the place a plugin gave
is written, and that of a viewer's export is not; a CT source gives its modality,
its class and its unit only when asked. A map of labels 0 and 3, of values from -1000 to 1000 at its edges, 0.7 mm
between columns and 1.25 mm between rows, is written both ways and read back.
"""
import tempfile
from pathlib import Path

from dicom_export_harness import ROOT, build, driver

DRIVER = r'''
import Foundation

func fail(_ message: String) -> Never { print("FAIL: " + message); exit(1) }
let folder = CommandLine.arguments[1] + "/"
UserDefaults.standard.set(true, forKey: "useDCMTKForDicomExport")

let side = 64
var given = [Int16](repeating: 0, count: side * side)
for y in 0..<side { for x in 0..<side where (20..<40).contains(y) { given[y * side + x] = x < 32 ? 3 : (x % 2 == 0 ? 1000 : -1000) } }

struct Written { var rows: UInt16 = 0, columns: UInt16 = 0, values: [Int16] = [], numbers: [UInt32: [Double]] = [:] }
@MainActor func write(_ name: String, keepingMatrix: Bool) throws -> Written {
    let exporter = DICOMExport()
    exporter.keepsPixelMatrix = keepingMatrix
    exporter.setPixelSpacing(0.7, 1.25)
    var orientation: [Float] = [1, 0, 0, 0, 0, -1], position: [Float] = [-10, 20.5, 30]
    exporter.setOrientation(&orientation)
    exporter.setPosition(&position)
    let path = folder + name
    let done = given.withUnsafeMutableBytes { bytes -> Bool in
        _ = exporter.setPixelData(bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), samplesPerPixel: 1, bitsPerSample: 16, width: side, height: side)
        exporter.setSigned(true)
        return exporter.writeDCMFile(path) != nil
    }
    guard done else { fail(name + " is not written") }
    let file = try IsiXDCMTKFile.file(atPath: path)
    var written = Written()
    guard file.dataset.getUInt16(&written.rows, forTag: 0x0028_0010, index: 0), file.dataset.getUInt16(&written.columns, forTag: 0x0028_0011, index: 0),
          let data = file.dataset.bytes(forTag: 0x7fe0_0010) else { fail(name + " has no image") }
    written.values = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    for (tag, count) in [(0x0028_0030, 2), (0x0020_0037, 6), (0x0020_0032, 3)] as [(UInt32, Int)] {
        var numbers = [Double](repeating: 0, count: count)
        guard file.dataset.getFloat64Values(&numbers, count: UInt(count), forTag: tag) == UInt(count) else { fail(name + " has no place") }
        written.numbers[tag] = numbers.map { ($0 * 1000).rounded() / 1000 }
    }
    return written
}

let kept = try write("kept.dcm", keepingMatrix: true)
guard kept.rows == 64, kept.columns == 64, kept.values == given else {
    fail("the matrix kept is \(kept.columns) x \(kept.rows), from \(kept.values.min() ?? 0) to \(kept.values.max() ?? 0)")
}
guard kept.numbers == [0x0028_0030: [1.25, 0.7], 0x0020_0037: [1, 0, 0, 0, 0, -1], 0x0020_0032: [-10, 20.5, 30]] else {
    fail("the matrix kept is placed by \(kept.numbers)")
}
let square = try write("square.dcm", keepingMatrix: false)
guard square.rows == 114, square.columns == 64, square.numbers[0x0028_0030] == [0.7, 0.7], square.values.count == 114 * 64 else {
    fail("the export of a viewer is \(square.columns) x \(square.rows), spaced by \(square.numbers[0x0028_0030] ?? [])")
}
// Sources of a study: a report, which has no place, and a CT.
@MainActor func source(_ name: String, _ values: [UInt32: String]) throws -> String {
    let file = IsiXDCMTKFile()
    for (tag, value) in values.merging([0x0008_0018: "1.2.3.4.5", 0x0010_0010: "SYNTH", 0x0020_000d: "1.2.3", 0x0020_000e: "1.2.3.4"], uniquingKeysWith: { own, _ in own }) {
        try file.dataset.putString(value, forTag: tag)
    }
    try file.write(toPath: folder + name, transferSyntax: "1.2.840.10008.1.2.1", removingPadding: true)
    return folder + name
}
let ct = "1.2.840.10008.5.1.4.1.1.2", capture = "1.2.840.10008.5.1.4.1.1.7"
let report = try source("report.dcm", [0x0008_0016: "1.2.840.10008.5.1.4.1.1.88.11", 0x0008_0060: "SR"])
let stored: [UInt32: String] = [0x0008_0016: ct, 0x0008_0060: "CT", 0x0020_0032: "0\\0\\0", 0x0020_0037: "1\\0\\0\\0\\1\\0"]
let slice = try source("slice.dcm", stored.merging([0x0028_1052: "-1024", 0x0028_1053: "1"]) { own, _ in own })
let unscaled = try source("unscaled.dcm", stored)
@MainActor func derive(_ name: String, from source: String, _ set: (DICOMExport) -> Void) throws -> (UInt32) -> String? {
    let exporter = DICOMExport()
    exporter.setSourceFile(source)
    var orientation: [Float] = [1, 0, 0, 0, 0, -1], position: [Float] = [-10, 20.5, 30]
    exporter.setOrientation(&orientation)
    exporter.setPosition(&position)
    exporter.setSlicePosition(30)
    set(exporter)
    let done = given.withUnsafeMutableBytes { bytes -> Bool in
        _ = exporter.setPixelData(bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), samplesPerPixel: 1, bitsPerSample: 16, width: side, height: side)
        exporter.setSigned(true)
        exporter.writeNextAsDerivedValues()
        return exporter.writeDCMFile(folder + name) != nil
    }
    guard done else { fail(name + " is not written") }
    let file = try IsiXDCMTKFile.file(atPath: folder + name)
    return { tag in file.dataset.string(forTag: tag).map { String(cString: $0).trimmingCharacters(in: .whitespaces) } }
}
let placed = try derive("placed.dcm", from: report) { $0.isPlaceGiven = true }
guard [0x0020_0032, 0x0020_0037, 0x0020_1041].allSatisfy({ placed($0) != nil }) else { fail("the place given is lost over a report") }
let viewer = try derive("viewer.dcm", from: report) { _ in }
guard [0x0020_0032, 0x0020_0037, 0x0020_1041].allSatisfy({ viewer($0) == nil }) else { fail("a viewer's export is placed over a report") }
let same = try derive("same.dcm", from: slice) { $0.setModalityAsSource(true) }
guard same(0x0008_0060) == "CT", same(0x0008_0016) == ct, same(0x0028_1054) == "HU" else { fail("a CT is not kept: \(same(0x0008_0060) ?? "-") \(same(0x0028_1054) ?? "-")") }
// A CT with no rescale to make Hounsfield values of its stored ones has no unit to keep.
let unitless = try derive("unitless.dcm", from: unscaled) { $0.setModalityAsSource(true) }
guard unitless(0x0008_0060) == "CT", unitless(0x0008_0016) == ct, unitless(0x0028_1054) == "US" else {
    fail("a CT without a rescale is kept as \(unitless(0x0008_0060) ?? "-") \(unitless(0x0028_1054) ?? "-")")
}
let plain = try derive("capture.dcm", from: slice) { _ in }
guard plain(0x0008_0060) == "SC", plain(0x0008_0016) == capture, plain(0x0028_1054) == "US" else { fail("a capture is \(plain(0x0008_0060) ?? "-")") }
'''

adapter = (ROOT / 'Horos/Sources/IsiXDatabaseAdapter.swift').read_text()
adapter = adapter[adapter.index('func writeDerivedSeriesNow('):]
assert 0 < adapter.find('exporter.keepsPixelMatrix = true') < adapter.index('exporter.writeDCMFile('), 'the images a plugin derives are made square'
for line in ('exporter.setModalityAsSource(request.keepsSourceModality)', 'exporter.isPlaceGiven = request.sourceSOPInstanceUID == nil || '):
    assert 0 < adapter.find(line) < adapter.index('exporter.writeDCMFile('), f'the adapter has no {line}'
with tempfile.TemporaryDirectory(prefix='isix-export-matrix-') as folder:
    driver(build(Path(folder), DRIVER), folder)
    print('PASS: a derived image keeps its matrix, the place given and the modality asked for, and a viewer exports as before')
