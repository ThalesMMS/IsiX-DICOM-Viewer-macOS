#!/usr/bin/env python3
"""One image written over a source whose class states it by frame.

DICOMExport writes one image over the attributes of its source file.

- An Enhanced MR states its repetition time, its flip angle and its echo time
  in the functional groups, which an export does not have. The image is of the
  single-frame class, in the dataset and in the file meta, and takes the three
  from the groups: the echo time of the frame it is, or, when the caller does
  not know the frame, the one its first and last frames agree on.
- An RT Dose states what its samples are worth in Dose Grid Scaling. The image
  states that of its own samples, and none of the rescale of other images nor
  of the offsets of the frames of its source; samples shifted by an offset are
  written without it. A picture of it is a secondary capture without scaling.
- A Real World Value Mapping measures the stored samples of its source. The
  image states what its own samples are worth in their rescale, and no mapping.
- A CT is in the unit its Rescale Type says, in the dataset or in the group of
  the frame: a map of iodine is not in Hounsfield units, and a CT that states
  none is. What the exporter is told of the image shown comes first, for one write.
- A Parametric Map has its pixels in floating point, all its frames. The image
  has its own pixels alone, and is a secondary capture.

The exporter is compiled as it is written (tests/dicom_export_harness.py; exit
2 without the DCMTK of the Debug build). The driver writes the synthetic
sources and reads the exports back through DCMTK.
"""
import tempfile
from pathlib import Path

from dicom_export_harness import build, driver

DRIVER = r'''
import Foundation
import IsiXDICOMFile

func fail(_ reason: String) -> Never { print("FAIL: " + reason); exit(1) }
func check(_ condition: Bool, _ reason: String) { if !condition { fail(reason) } }
let folder = CommandLine.arguments[1]
UserDefaults.standard.set(true, forKey: "useDCMTKForDicomExport")

func text(_ item: IsiXDCMTKItem, _ tag: UInt32) -> String? {
    item.string(forTag: tag).map { String(cString: $0).trimmingCharacters(in: .whitespaces) }
}

/// A source of 4 x 2 pixels and two frames, with `more` attributes. `pixels`, an
/// element of group 7FE0 in explicit little endian, takes the place of its Pixel Data.
@MainActor func source(_ name: String, _ more: [(UInt32, String)], pixels: Data? = nil, groups: (IsiXDCMTKItem) throws -> Void = { _ in }) throws -> String {
    let file = IsiXDCMTKFile(), data = file.dataset
    for (tag, value) in [(UInt32(0x0008_0018), "1.2.826.0.1.3680043.8.498.101.1"), (0x0010_0010, "QA^FRAMES"), (0x0010_0020, "FRAMES-QA"),
                         (0x0020_000d, "1.2.826.0.1.3680043.8.498.101.2"), (0x0020_000e, "1.2.826.0.1.3680043.8.498.101.3"),
                         (0x0028_0002, "1"), (0x0028_0004, "MONOCHROME2"), (0x0028_0008, "2"), (0x0028_0010, "2"),
                         (0x0028_0011, "4"), (0x0028_0100, "16"), (0x0028_0101, "16"), (0x0028_0102, "15"), (0x0028_0103, "0")] + more {
        try data.putString(value, forTag: tag)
    }
    try groups(data)
    if pixels == nil { try data.putUInt16Array(Data(count: 32), forTag: 0x7fe0_0010) }
    let path = folder + "/" + name + ".dcm"
    try file.write(toPath: path, transferSyntax: "1.2.840.10008.1.2.1", removingPadding: true)
    if let pixels { try (Data(contentsOf: URL(fileURLWithPath: path)) + pixels).write(to: URL(fileURLWithPath: path)) }
    return path
}

/// `samples` written over `path`, and read back.
@MainActor func export(_ path: String, _ samples: [UInt16], frame: Int? = nil, samplesPerPixel: Int32 = 1, modalityAsSource: Bool = true,
                       offset: Int32 = 0, slope: Float = 1, unit: String? = nil, exporter: DICOMExport = DICOMExport()) throws -> IsiXDCMTKFile {
    exporter.valueUnit = unit
    exporter.setSourceFile(path)
    exporter.anatomyFrame = frame
    var words = samples
    let written = words.withUnsafeMutableBytes { bytes -> String? in
        _ = exporter.setPixelData(bytes.bindMemory(to: UInt8.self).baseAddress, samplesPerPixel: samplesPerPixel,
                                  bitsPerSample: samplesPerPixel == 3 ? 8 : 16, width: 4, height: 2)
        exporter.setSigned(false)
        exporter.setOffset(offset)
        exporter.setSlope(slope)
        exporter.setModalityAsSource(modalityAsSource)
        exporter.setPixelSpacing(0.5, 0.5)
        return exporter.writeDCMFile(folder + "/written.dcm")
    }
    guard let written else { fail("no file was written over " + path) }
    let file = IsiXDCMTKFile()
    try file.read(fileAtPath: written)
    file.loadAllDataIntoMemory()
    return file
}

let stored: [UInt16] = [0, 1, 2, 3, 400, 500, 600, 65535]

// MARK: - An enhanced MR

let enhancedMR = "1.2.840.10008.5.1.4.1.1.4.1", singleMR = "1.2.840.10008.5.1.4.1.1.4"
@MainActor func magneticResonance(_ name: String, echoes: [String]) throws -> String {
    try source(name, [(0x0008_0016, enhancedMR), (0x0008_0060, "MR")]) { data in
        let timing = try data.findOrCreateItem(at: 0, ofSequence: 0x5200_9229).findOrCreateItem(at: 0, ofSequence: 0x0018_9112)
        try timing.putString("2500", forTag: 0x0018_0080)
        try timing.putString("12.5", forTag: 0x0018_1314)
        for (frame, echo) in echoes.enumerated() {
            try data.findOrCreateItem(at: frame, ofSequence: 0x5200_9230).findOrCreateItem(at: 0, ofSequence: 0x0018_9114)
                .putString(echo, forTag: 0x0018_9082)
        }
    }
}
let twoEchoes = try magneticResonance("two-echoes", echoes: ["11.25", "92.3"])
let oneEcho = try magneticResonance("one-echo", echoes: ["80", "80"])
for (path, frame, echo) in [(twoEchoes, 0, "11.25"), (twoEchoes, 1, "92.3"), (twoEchoes, nil, nil), (oneEcho, nil, "80")] as [(String, Int?, String?)] {
    let file = try export(path, stored, frame: frame)
    let data = file.dataset
    check(text(data, 0x0008_0016) == singleMR && text(file.metaInfo, 0x0002_0002) == singleMR && text(data, 0x0008_0060) == "MR",
          "an image of an enhanced MR is \(text(data, 0x0008_0016) ?? "-"), and \(text(file.metaInfo, 0x0002_0002) ?? "-") in its file meta")
    check(!data.hasElement(forTag: 0x5200_9229, length: nil) && !data.hasElement(forTag: 0x5200_9230, length: nil),
          "it kept the functional groups")
    check(text(data, 0x0018_0080) == "2500" && text(data, 0x0018_1314) == "12.5", "it lost its repetition time or its flip angle")
    check(text(data, 0x0018_0081) == echo, "the echo time of frame \(frame.map(String.init) ?? "-") is \(text(data, 0x0018_0081) ?? "-")")
}
let picture = try export(oneEcho, [UInt16](repeating: 0x1414, count: 12), samplesPerPixel: 3)
check(text(picture.dataset, 0x0008_0016) == SecondaryCaptureExport.secondaryCaptureStorage
      && text(picture.metaInfo, 0x0002_0002) == SecondaryCaptureExport.secondaryCaptureStorage, "a picture is not a secondary capture")
print("PASS: an image of an enhanced MR is a single-frame MR with the times of its frame")

// MARK: - A dose grid

let dose = "1.2.840.10008.5.1.4.1.1.481.2"
let grid = try source("dose", [(0x0008_0016, dose), (0x0008_0060, "RTDOSE"), (0x3004_0002, "GY"),
                               (0x3004_000C, "0\\2.5"), (0x3004_000E, "0.001")])
func words(_ file: IsiXDCMTKFile) -> [UInt16] {
    file.dataset.bytes(forTag: 0x7fe0_0010)?.withUnsafeBytes { bytes in
        stride(from: 0, to: bytes.count, by: 2).map { bytes.loadUnaligned(fromByteOffset: $0, as: UInt16.self) }
    } ?? []
}
let whole: [UInt16] = [0, 1, 2, 3, 40, 50, 59, 60]
for (samples, offset, slope, scaling) in [(stored, 0, 0.000_915_541, "0.000915541023"), (whole.map { $0 + 1024 }, -1024, 1, "1")] as [([UInt16], Int32, Float, String)] {
    let file = try export(grid, samples, offset: offset, slope: slope)
    let data = file.dataset
    check(text(data, 0x0008_0016) == dose && text(data, 0x0008_0060) == "RTDOSE" && text(data, 0x3004_0002) == "GY", "the dose is of another class")
    check(text(data, 0x3004_000E) == scaling, "Dose Grid Scaling is \(text(data, 0x3004_000E) ?? "-"), not \(scaling)")
    check(words(file) == (offset == 0 ? stored : whole), "the samples of the dose are \(words(file))")
    for tag in [UInt32(0x3004_000C), 0x0028_1052, 0x0028_1053, 0x0028_1054] {
        check(!data.hasElement(forTag: tag, length: nil), "the dose of one frame has \(String(tag, radix: 16))")
    }
}
let capture = try export(grid, whole, modalityAsSource: false)
check(text(capture.dataset, 0x0008_0016) == SecondaryCaptureExport.secondaryCaptureStorage
      && !capture.dataset.hasElement(forTag: 0x3004_000E, length: nil) && text(capture.dataset, 0x0028_1053) == "1",
      "a capture of a dose is scaled as the grid")
print("PASS: an image of a dose grid has the scaling of its own samples")

// MARK: - A mapping of the stored samples to a measure

let mapped = try source("mapped", [(0x0008_0016, singleMR), (0x0008_0060, "MR"), (0x0028_1052, "0"), (0x0028_1053, "2.37")]) { data in
    let mapping = try data.findOrCreateItem(at: 0, ofSequence: 0x0040_9096)
    try mapping.putString("0", forTag: 0x0040_9224)
    try mapping.putString("2.37", forTag: 0x0040_9225)
}
let measured = [0, 1, 10, 100, 1000, 2000, 4000, 4095].map { $0 * 2.37 }
for (samplesPerPixel, keepsModality) in [(1, true), (1, false), (3, true)] as [(Int32, Bool)] {
    let samples = samplesPerPixel == 3 ? [UInt16](repeating: 0x1414, count: 12) : measured.map { UInt16(($0 / 0.25).rounded()) + 1024 }
    let file = try export(mapped, samples, samplesPerPixel: samplesPerPixel, modalityAsSource: keepsModality, offset: -256, slope: 0.25)
    let data = file.dataset
    check(!data.hasElement(forTag: 0x0040_9096, length: nil), "an image kept the mapping of its source")
    guard samplesPerPixel == 1 else { continue }
    guard let slope = text(data, 0x0028_1053).flatMap(Double.init), let intercept = text(data, 0x0028_1052).flatMap(Double.init) else {
        fail("an image of measured values has no rescale")
    }
    let read = words(file).map { Double($0) * slope + intercept }
    check(zip(read, measured).allSatisfy { abs($0 - $1) <= 0.13 } && read.count == measured.count, "the values are \(read), not \(measured)")
}
print("PASS: an image of mapped samples is worth what its rescale says")

// MARK: - A parametric map in floating point

let map: [Double] = [-1.5, -0.25, 0, 0.5, 1, 2.75, 10, 30.25]
func element(_ number: UInt8, _ vr: String, _ values: Data) -> Data {
    Data([0xE0, 0x7F, number, 0]) + Data(vr.utf8) + Data([0, 0]) + withUnsafeBytes(of: UInt32(values.count).littleEndian) { Data($0) } + values
}
// 1000 frames of the same eight values.
let volume = (0..<1000).flatMap { _ in map }
let floats = volume.map { Float($0) }.withUnsafeBytes { Data($0) }, doubles = volume.withUnsafeBytes { Data($0) }
for (name, pixels, bits, number) in [("float", element(8, "OF", floats), "32", UInt32(8)), ("double", element(9, "OD", doubles), "64", UInt32(9))] {
    let path = try source(name, [(0x0008_0016, "1.2.840.10008.5.1.4.1.1.30"), (0x0008_0060, "MR"), (0x0028_0008, "1000"),
                                 (0x0028_0100, bits)], pixels: pixels)
    let read = try IsiXDCMTKFile.file(atPath: path)
    check(read.dataset.hasElement(forTag: 0x7fe0_0000 | number, length: nil), "the source has no \(name) pixels")
    for (samplesPerPixel, keepsModality) in [(1, true), (1, false), (3, true)] as [(Int32, Bool)] {
        let samples = samplesPerPixel == 3 ? [UInt16](repeating: 0x1414, count: 12) : map.map { UInt16($0 * 4 + 8) }
        let file = try export(path, samples, samplesPerPixel: samplesPerPixel, modalityAsSource: keepsModality, offset: -2, slope: 0.25)
        let data = file.dataset
        for other in [UInt32(0x7fe0_0001), 0x7fe0_0002, 0x7fe0_0003, 0x7fe0_0008, 0x7fe0_0009] {
            check(!data.hasElement(forTag: other, length: nil), "an image of a \(name) map has \(String(other, radix: 16))")
        }
        check(text(data, 0x0008_0016) == SecondaryCaptureExport.secondaryCaptureStorage && text(data, 0x0008_0060) == "SC"
              && text(file.metaInfo, 0x0002_0002) == SecondaryCaptureExport.secondaryCaptureStorage, "an image of a \(name) map is \(text(data, 0x0008_0016) ?? "-")")
        let size = try FileManager.default.attributesOfItem(atPath: folder + "/written.dcm")[.size] as? Int ?? .max
        check(size < 4096, "the file of an image of 8 pixels has \(size) bytes")
        guard samplesPerPixel == 1 else { continue }
        check(words(file).map { Double($0) * 0.25 - 2 } == map && text(data, 0x0028_1053) == "0.25" && text(data, 0x0028_1052) == "-2",
              "the values of a \(name) map are not those of the image")
    }
}
print("PASS: an image of a floating point map has its own pixels alone")

// MARK: - The unit of a CT

let singleCT = "1.2.840.10008.5.1.4.1.1.2", rescale: [(UInt32, String)] = [(0x0028_1052, "0"), (0x0028_1053, "1")]
for (index, (type, keepsModality, samplesPerPixel, expected)) in ([
    ("MGML", true, 1, "MGML"), ("Z_EFF", true, 1, "Z_EFF"), ("US", true, 1, "US"), ("HU", true, 1, "HU"), (nil, true, 1, "HU"),
    ("MGML", false, 1, "US"), ("MGML", true, 3, nil),
] as [(String?, Bool, Int32, String?)]).enumerated() {
    let stated = type.map { [(UInt32(0x0028_1054), $0)] } ?? []
    let path = try source("ct\(index)", [(0x0008_0016, singleCT), (0x0008_0060, "CT")] + rescale + stated)
    let file = try export(path, samplesPerPixel == 3 ? [UInt16](repeating: 0x1414, count: 12) : stored, samplesPerPixel: samplesPerPixel,
                          modalityAsSource: keepsModality)
    let written = text(file.dataset, 0x0028_1054)
    check(written == expected, "a CT of \(type ?? "no unit") is exported in \(written ?? "none"), not \(expected ?? "none")")
}
@MainActor func enhancedCT(_ name: String, shared: String?, frames: [String]) throws -> String {
    try source(name, [(0x0008_0016, "1.2.840.10008.5.1.4.1.1.2.1"), (0x0008_0060, "CT")]) { data in
        func put(_ type: String, _ group: IsiXDCMTKItem) throws {
            let values = try group.findOrCreateItem(at: 0, ofSequence: 0x0028_9145)
            for (tag, value) in rescale + [(0x0028_1054, type)] { try values.putString(value, forTag: tag) }
        }
        if let shared { try put(shared, data.findOrCreateItem(at: 0, ofSequence: 0x5200_9229)) }
        for (frame, type) in frames.enumerated() { try put(type, data.findOrCreateItem(at: frame, ofSequence: 0x5200_9230)) }
    }
}
let iodine = try enhancedCT("iodine", shared: "MGML", frames: []), mixed = try enhancedCT("mixed", shared: nil, frames: ["HU", "MGML"])
for (path, frame, expected) in [(iodine, nil, "MGML"), (iodine, 1, "MGML"), (mixed, 0, "HU"), (mixed, 1, "MGML"), (mixed, nil, "US")] as [(String, Int?, String)] {
    let written = text(try export(path, stored, frame: frame).dataset, 0x0028_1054)
    check(written == expected, "frame \(frame.map(String.init) ?? "-") of an enhanced CT is exported in \(written ?? "none"), not \(expected)")
}
let kept = DICOMExport()
check(text(try export(folder + "/ct3.dcm", stored, unit: "MGML", exporter: kept).dataset, 0x0028_1054) == "MGML", "the unit of the image shown is not the one written")
check(kept.valueUnit == nil, "the unit of one write is left for the next")
print("PASS: an image of a CT is in the unit of its values")
'''

with tempfile.TemporaryDirectory(prefix='isix-export-frames-') as directory:
    work = Path(directory)
    print(driver(build(work, DRIVER), work), end='')
