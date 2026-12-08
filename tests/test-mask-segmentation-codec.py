#!/usr/bin/env python3
"""Mask layers travel through DICOM segmentation objects unchanged.

Horos/Sources/MaskSegmentationStorage.swift writes a mask layer as a Label Map
or a BINARY segmentation object with the DICOM library the application links
(DicomSEG of DICOM-Swift, at the revision Package.resolved pins), and reads such
objects back as layers, with the matching and layering rules of
Modules/IsiXSegmentation (MaskSegmentationExchange.swift). A probe compiled
with that file, those module sources and the library's sources checks, on
volumes made here and never stored:

  - 64 x 64 x 20 with five labels, as a label map and as BINARY: the header
    says the kind, the five segments and the source series; read back, one
    layer with the same voxels, names and colours;
  - sixteen-bit labels (300) as a label map: the same;
  - a BINARY object the library builds with two segments that overlap: two
    layers, each with its segment's voxels; a FRACTIONAL one: inside from
    half the maximum value;
  - an object whose frames lie between the images: refused as another grid.

Skipped (exit 2) without a checkout of the library at the pinned revision:
pass --dicom-swift, or set ISIX_DICOM_SWIFT, to one.
"""
import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
resolved = root / 'Horos.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
parser = argparse.ArgumentParser()
parser.add_argument('--dicom-swift', type=Path, default=os.environ.get('ISIX_DICOM_SWIFT'))
parser.add_argument('--work', type=Path, default=root / 'build/test-mask-segmentation-codec')
args = parser.parse_args()


def pinned_revision():
    pins = json.loads(resolved.read_text()).get('pins', [])
    for pin in pins:
        if pin.get('identity', '').lower() == 'dicom-swift':
            return pin['state']['revision']
    return None


def head(path):
    try:
        return subprocess.run(['git', '-C', str(path), 'rev-parse', 'HEAD'], capture_output=True, text=True,
                              timeout=30).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return None


revision = pinned_revision()
candidates = [args.dicom_swift] if args.dicom_swift else [
    root / 'build/SourcePackages/checkouts/DICOM-Swift', Path.home() / 'DICOM-Swift',
    *sorted(Path.home().glob('Library/Developer/Xcode/DerivedData/*/SourcePackages/checkouts/DICOM-Swift'))]
library = next((Path(c) for c in candidates
                if c and (Path(c) / 'Sources/DicomSEG').is_dir() and head(c) == revision), None)
if revision is None or library is None:
    print(f'skipped: no DICOM-Swift checkout at the pinned revision {revision}; pass --dicom-swift', file=sys.stderr)
    sys.exit(2)

package = args.work / 'package'
sources = package / 'Sources'
for target in ['DicomData', 'DicomCodecs', 'DicomObjects', 'DicomSEG']:
    link = sources / target
    link.parent.mkdir(parents=True, exist_ok=True)
    if link.is_symlink() or link.exists():
        link.unlink()
    link.symlink_to(library / 'Sources' / target, target_is_directory=True)
for target in ['IsiXROI', 'IsiXSegmentation']:
    link = sources / target
    if link.is_symlink() or link.exists():
        link.unlink()
    link.symlink_to(root / 'Modules' / target / 'Sources', target_is_directory=True)
probe = sources / 'Probe'
probe.mkdir(parents=True, exist_ok=True)
adapter = probe / 'MaskSegmentationStorage.swift'
if adapter.is_symlink() or adapter.exists():
    adapter.unlink()
adapter.symlink_to(root / 'Horos/Sources/MaskSegmentationStorage.swift')

(package / 'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "MaskSegmentationCodecProbe",
    defaultLocalization: "en",
    platforms: [.macOS("15.0")],
    targets: [
        .target(name: "DicomData", resources: [.process("Resources")], linkerSettings: [.linkedLibrary("z")]),
        .target(name: "DicomCodecs"),
        .target(name: "DicomObjects", dependencies: ["DicomData"]),
        .target(name: "DicomSEG", dependencies: ["DicomData", "DicomCodecs", "DicomObjects"]),
        .target(name: "IsiXROI"),
        .target(name: "IsiXSegmentation", dependencies: ["IsiXROI"]),
        .executableTarget(name: "Probe", dependencies: ["DicomData", "DicomObjects", "DicomSEG", "IsiXSegmentation"]),
    ]
)
''')

(probe / 'main.swift').write_text(r'''
import DicomData
import DicomObjects
import DicomSEG
import Foundation
import IsiXSegmentation

nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if ok { print("ok \(name)") } else { failures += 1; print("FAIL \(name) \(detail())") }
}

let columns = 64, rows = 64, count = 20
let axial = [1.0, 0, 0, 0, 1, 0]
let seriesUID = "2.25.1001", studyUID = "2.25.1000", frameUID = "2.25.1002"
let slices = (0..<count).map { MaskSourceSlice(sopInstanceUID: "2.25.2\($0)", frameNumber: nil,
                                               origin: SIMD3(-32, -40, Double($0) * 2.5), orientation: axial) }
let source = MaskSegmentationSource(studyInstanceUID: studyUID, seriesInstanceUID: seriesUID,
                                    frameOfReferenceUID: frameUID, slices: slices,
                                    sopClassUID: "1.2.840.10008.5.1.4.1.1.2", columnSpacing: 0.8, rowSpacing: 0.8,
                                    sliceThickness: 2.5, headerFile: nil)
let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mask-seg-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }

func labels(_ values: [Int]) -> [MaskLabel] {
    values.enumerated().map { index, value in
        MaskLabel(value: value, name: "structure \(value)", red: Double(index % 3) / 2, green: 0.25 + Double(index) / 10,
                  blue: 1 - Double(index) / 8)
    }
}

/// Spheres of each label in turn, overlapping as a label map allows.
func volume(_ values: [Int], wide: Bool) throws -> MaskLabelVolume {
    var voxels = [Int](repeating: 0, count: columns * rows * count)
    for (index, value) in values.enumerated() {
        let centre = SIMD3(Double(12 + index * 9), Double(20 + index * 5), Double(4 + index * 3))
        for z in 0..<count { for y in 0..<rows { for x in 0..<columns {
            let d = SIMD3(Double(x), Double(y), Double(z) * 3) - SIMD3(centre.x, centre.y, centre.z * 3)
            if (d * d).sum() < 100 { voxels[(z * rows + y) * columns + x] = value }
        } } }
    }
    let storage: MaskLabelVolume.Storage = wide ? .uint16(voxels.map { UInt16($0) }.withUnsafeBytes { Data($0) })
                                                : .uint8(Data(voxels.map { UInt8($0) }))
    return try MaskLabelVolume(columns: columns, rows: rows, slices: count, storage: storage)
}

func write(_ file: MaskSegmentationFile, _ name: String) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try file.data.write(to: url)
    return url
}

func roundTrip(_ name: String, values: [Int], wide: Bool, binary: Bool) throws {
    let original = try volume(values, wide: wide)
    let made = labels(values)
    var options = MaskSegmentationWriteOptions()
    options.binary = binary
    options.seriesDescription = "Mask \(name)"
    var reported: [Double] = []
    let file = try MaskSegmentationStorage.encode(volume: original, labels: made, name: name, source: source,
                                                  options: options, report: { reported.append($0) })
    check(reported == reported.sorted() && !reported.isEmpty, "\(name) progress rises", "\(reported)")
    check(file.sopClassUID == (binary ? "1.2.840.10008.5.1.4.1.1.66.4" : "1.2.840.10008.5.1.4.1.1.66.7"),
          "\(name) SOP class")
    let url = try write(file, "\(name).dcm")
    // Content Date and Time in local time: a DA and a TM without a Timezone
    // Offset From UTC are read so, and the panel lists the object by them.
    let meta = try DicomPart10FileMetaParser.parse(file.data)
    let written = try DicomDataSetParser.dataSet(
        from: file.data, startingAt: meta.dataSetOffset,
        transferSyntax: DicomTransferSyntax(uid: meta.transferSyntaxUID ?? "") ?? .explicitVRLittleEndian,
        throughTag: 0x0008_0033)
    let local = DateFormatter()
    local.locale = Locale(identifier: "en_US_POSIX")
    local.timeZone = .current
    local.dateFormat = "yyyyMMddHHmmss"
    let content = local.date(from: (written.string(for: 0x0008_0023) ?? "") + (written.string(for: 0x0008_0033) ?? ""))
    check(content.map { abs($0.timeIntervalSinceNow) < 120 } == true, "\(name) content time is local",
          "\(String(describing: written.string(for: 0x0008_0033)))")
    let header = MaskSegmentationStorage.header(of: url)
    check(header?.kind == (binary ? .binary : .labelMap), "\(name) header kind", "\(String(describing: header))")
    check(header?.segmentCount == values.count, "\(name) header segments", "\(String(describing: header?.segmentCount))")
    check(header?.referencedSeries.contains(seriesUID) == true, "\(name) header names the series")
    check(header?.referencedInstances.contains("2.25.25") == true, "\(name) header names the images")
    let read = try MaskSegmentationStorage.read(files: [url], name: "", columns: columns, rows: rows, slices: slices)
    check(read.layers.count == 1 && !read.overlapped, "\(name) one layer", "\(read.layers.count)")
    guard let layer = read.layers.first else { return }
    check(layer.volume.bytesPerLabel == original.bytesPerLabel, "\(name) label width")
    check(layer.volume.storage.data == original.storage.data, "\(name) voxels equal")
    check(layer.labels.map(\.value) == values && layer.labels.map(\.name) == made.map(\.name), "\(name) labels",
          "\(layer.labels.map { ($0.value, $0.name) })")
    let colours = zip(layer.labels, made).allSatisfy { abs($0.red - $1.red) < 2e-3 && abs($0.green - $1.green) < 2e-3
                                                      && abs($0.blue - $1.blue) < 2e-3 }
    check(colours, "\(name) colours")
}

try roundTrip("labelmap", values: [1, 2, 3, 4, 5], wide: false, binary: false)
try roundTrip("binary", values: [1, 2, 3, 4, 5], wide: false, binary: true)
try roundTrip("labelmap16", values: [7, 300], wide: true, binary: false)

// The patient and study attributes come from the series' own image, the
// study description included: an object without it would leave its study
// unnamed once imported.
let headerURL = directory.appendingPathComponent("source.dcm")
let sourceHeader = DicomDataSet(elements: [
    DicomDataElement(tag: 0x0008_0020, vr: .DA, value: .strings(["20261207"])),
    DicomDataElement(tag: 0x0008_0080, vr: .LO, value: .strings(["Probe Hospital"])),
    DicomDataElement(tag: 0x0008_1030, vr: .LO, value: .strings(["Grid study"])),
    DicomDataElement(tag: 0x0010_0010, vr: .PN, value: .strings(["Probe^Grid"])),
    DicomDataElement(tag: 0x0010_0020, vr: .LO, value: .strings(["P-1"])),
    DicomDataElement(tag: 0x0010_1010, vr: .AS, value: .strings(["042Y"])),
])
try DicomDataSetWriter.part10Data(from: sourceHeader, options: DicomPart10WriterOptions(
    transferSyntax: .explicitVRLittleEndian, mediaStorageSOPClassUID: "1.2.840.10008.5.1.4.1.1.2",
    mediaStorageSOPInstanceUID: "2.25.20")).write(to: headerURL)
var withHeader = source
withHeader.headerFile = headerURL
for binary in [false, true] {
    var options = MaskSegmentationWriteOptions()
    options.binary = binary
    let file = try MaskSegmentationStorage.encode(volume: try volume([1, 2], wide: false), labels: labels([1, 2]),
                                                  name: "study", source: withHeader, options: options)
    let meta = try DicomPart10FileMetaParser.parse(file.data)
    let written = try DicomDataSetParser.dataSet(from: file.data, startingAt: meta.dataSetOffset,
                                                 transferSyntax: DicomTransferSyntax(uid: meta.transferSyntaxUID ?? "")!,
                                                 throughTag: 0x0020_1040)
    let found = [0x0008_1030, 0x0008_0080, 0x0010_1010, 0x0010_0010, 0x0010_0020, 0x0008_0020].map {
        written.string(for: $0)?.trimmingCharacters(in: .whitespaces) ?? ""
    }
    check(found == ["Grid study", "Probe Hospital", "042Y", "Probe^Grid", "P-1", "20261207"],
          "study attributes copied (binary \(binary))", "\(found)")
}

// Overlapping segments, as another application writes them.
func segment(_ number: Int) -> DicomSegment {
    DicomSegment(number: number, label: "overlap \(number)", algorithmType: "MANUAL",
                 propertyCategory: DicomCodedConcept(codeValue: "85756007", codingSchemeDesignator: "SCT", codeMeaning: "Tissue"),
                 propertyType: DicomCodedConcept(codeValue: "85756007", codingSchemeDesignator: "SCT", codeMeaning: "Tissue"))
}
func frame(_ index: Int, segment: Int, slice: Int, offset: Double = 0, pixels: DicomSegmentationPixelData) -> DicomSegmentationFrame {
    DicomSegmentationFrame(index: index, segmentNumber: segment,
        geometry: DicomFrameGeometry(frameIndex: index, imagePositionPatient: slices[slice].origin + SIMD3(0, 0, offset),
                                     imageOrientationPatient: DicomPlaneOrientation(row: SIMD3(1, 0, 0), column: SIMD3(0, 1, 0)),
                                     pixelMeasures: DicomPixelMeasures(pixelSpacing: SIMD2(0.8, 0.8), sliceThickness: 2.5,
                                                                       spacingBetweenSlices: 2.5)),
        pixelData: pixels)
}
func built(_ type: DicomSegmentationType, _ frames: [DicomSegmentationFrame], maximum: Int = 255) throws -> URL {
    let segmentation = DicomSegmentation(frameOfReferenceUID: frameUID, segmentationType: type,
                                         fractionalType: type == .fractional ? .probability : nil,
                                         maximumFractionalValue: maximum, rows: rows, columns: columns,
                                         referencedSeriesInstanceUIDs: [seriesUID], segments: [segment(1), segment(2)],
                                         frames: frames)
    let encoded = try DicomSegmentationBuilder.encodedDataSet(from: segmentation, studyInstanceUID: studyUID,
                                                              seriesInstanceUID: "2.25.3000", encoding: .native)
    let data = try DicomDataSetWriter.part10Data(from: encoded.dataSet, options: DicomPart10WriterOptions(
        transferSyntax: encoded.transferSyntax, mediaStorageSOPClassUID: DicomSegmentationBuilder.segmentationStorageSOPClassUID,
        mediaStorageSOPInstanceUID: DicomDataSetWriter.makeUID()))
    let url = directory.appendingPathComponent("\(type.rawValue)-\(UUID().uuidString).dcm")
    try data.write(to: url)
    return url
}
let plane = columns * rows
let left = (0..<plane).map { UInt8($0 % columns < 40 ? 1 : 0) }, right = (0..<plane).map { UInt8($0 % columns >= 30 ? 1 : 0) }
let overlapping = try built(.binary, [frame(0, segment: 1, slice: 3, pixels: .binary(left)),
                                      frame(1, segment: 2, slice: 3, pixels: .binary(right)),
                                      frame(2, segment: 2, slice: 4, pixels: .binary(right))])
let split = try MaskSegmentationStorage.read(files: [overlapping], name: "overlap", columns: columns, rows: rows, slices: slices)
check(split.layers.count == 2 && !split.overlapped, "overlap two layers", "\(split.layers.count)")
if split.layers.count == 2 {
    let first = [UInt8](split.layers[0].volume.plane(3)), second = [UInt8](split.layers[1].volume.plane(3))
    check(first == left, "overlap first layer holds segment 1")
    check(second == right.map { $0 * 2 } && [UInt8](split.layers[1].volume.plane(4)) == right.map { $0 * 2 },
          "overlap second layer holds segment 2")
    check(split.layers.map { $0.labels.map(\.value) } == [[1], [2]], "overlap labels")
}

let fractions = (0..<plane).map { UInt8($0 % 256) }
let fractional = try built(.fractional, [frame(0, segment: 1, slice: 0, pixels: .fractional(values: fractions, maximumFractionalValue: 255))])
let thresholded = try MaskSegmentationStorage.read(files: [fractional], name: "", columns: columns, rows: rows, slices: slices)
check(thresholded.layers.count == 1 && [UInt8](thresholded.layers[0].volume.plane(0)) == fractions.map { $0 >= 128 ? 1 : 0 },
      "fractional from half the maximum")

let between = try built(.binary, [frame(0, segment: 1, slice: 2, offset: 1.25, pixels: .binary(left))])
do {
    _ = try MaskSegmentationStorage.read(files: [between], name: "", columns: columns, rows: rows, slices: slices)
    check(false, "another grid refused")
} catch MaskSegmentationStorageError.dimensionMismatch(let message) {
    check(message.contains("another grid"), "another grid refused", message)
}
do {
    _ = try MaskSegmentationStorage.read(files: [overlapping], name: "", columns: 32, rows: rows, slices: slices)
    check(false, "another size refused")
} catch MaskSegmentationStorageError.dimensionMismatch {
    check(true, "another size refused")
}

// The read of the object itself reports its frames, in the first part of the
// file's share, before the frames are placed; Cancel stops it there.
var reported: [Double] = []
_ = try MaskSegmentationStorage.read(files: [overlapping], name: "", columns: columns, rows: rows, slices: slices,
                                     report: { reported.append($0) })
check(reported.count > 1 && reported.last == 1 && zip(reported, reported.dropFirst()).allSatisfy { $0 <= $1 }
      && reported.dropLast().allSatisfy { $0 >= 0 && $0 <= 0.8 }, "read reports its frames", "\(reported)")
var whileReading: [Double] = []
do {
    _ = try MaskSegmentationStorage.read(files: [overlapping], name: "", columns: columns, rows: rows, slices: slices,
                                         isCancelled: { !whileReading.isEmpty }, report: { whileReading.append($0) })
    check(false, "Cancel stops the read", "\(whileReading)")
} catch MaskSegmentationStorageError.cancelled {
    check(whileReading.count == 1 && whileReading[0] < 0.8, "Cancel stops the read", "\(whileReading)")
}

print("\(failures) failures")
exit(failures == 0 ? 0 : 1)
''')

build = subprocess.run(['swift', 'build', '--package-path', str(package), '--product', 'Probe'],
                       capture_output=True, text=True, timeout=1500)
if build.returncode != 0:
    lines = (build.stdout + build.stderr).splitlines()
    errors = [line for line in lines if 'error:' in line and not line.startswith('error: Build failed')]
    print('\n'.join(errors[:40]) or '\n'.join(lines[-40:]))
    sys.exit(1)
binary = subprocess.run(['swift', 'build', '--package-path', str(package), '--show-bin-path'],
                        capture_output=True, text=True, timeout=120).stdout.strip()
run = subprocess.run([str(Path(binary) / 'Probe')], capture_output=True, text=True, timeout=600)
print(run.stdout, run.stderr[-4000:])
sys.exit(0 if run.returncode == 0 else 1)
