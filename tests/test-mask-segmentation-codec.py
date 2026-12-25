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
  - a layer laid on the series and written after its stack was resliced and
    brought back: each frame names its own image; laid on the resliced stack:
    no frame names one; the object earlier versions wrote then, every frame
    naming the first image, still loads by position on the series;
  - an object whose frames name no image cites the images of its series and is
    listed for it; one that cites nothing, as earlier versions wrote then, is
    listed for a series of its frame of reference and no other, and loads;
  - a label map and a BINARY object in a compression the library does not
    decode, or in RLE with one damaged frame: refused, naming the compression
    or the frame, not read as a mask without voxels; a segment declared
    without a frame still loads;
  - a BINARY frame and a label plane of a segment, 300, that the object does
    not declare, and a segment declared without a name: each has its own
    voxels under "Segment" and its number, and the read counts them;
  - a segmentation an algorithm made, read and written again as a label map
    and as BINARY, keeps the type, the name, the version and the family of the
    algorithm; edited, it says SEMIAUTOMATIC; made here by hand, MANUAL;
  - named images with conflicting geometry and frames between images:
    refused as another grid;
  - the object says who wrote it as DICOMImportRules.isMaskMadeHere asks: a
    rebuild tells a mask made here from one that came with the exam by it;
  - duplicate windows, changes in place and a replaced stack, with the
    viewer selection and target capture methods over small stand-ins; a
    window closed during a read is a cancel, and one that shows another
    series, phase or plane is not.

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


# The writer gives the name of the bundle, which the rule of the rebuild starts with.
for path, text in (('Horos/Sources/ViewerMaskLayers.swift', 'write.manufacturer = Bundle.main.object(forInfoDictionaryKey: "CFBundleName")'),
                   ('Horos.xcodeproj/project.pbxproj', 'PRODUCT_NAME = "IsiX DICOM Viewer";'),
                   ('Modules/IsiXDICOMFile/Sources/DICOMImportRules.swift', 'manufacturer.hasPrefix("IsiX DICOM Viewer")')):
    if text not in (root / path).read_text(encoding='utf-8'):
        sys.exit(f'FAIL: {path}: a rebuild no longer recognizes a mask saved by the application: {text}')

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
for name in ['MaskSegmentationStorage.swift', 'ReportSegmentReference.swift']:
    adapter = probe / name
    if adapter.is_symlink() or adapter.exists():
        adapter.unlink()
    adapter.symlink_to(root / 'Horos/Sources' / name)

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

viewer = (root / 'Horos/Sources/ViewerMaskLayers.swift').read_text()
start = viewer.index('    static func segmentationViewer(')
target = viewer[start:viewer.index('    /// Layers read back', start)]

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

enum IsiXPluginError: Error {
    case notFound(String), phaseOutOfRange(Int), hostFailure(String), dimensionMismatch
}
@MainActor final class Image {
    var numberOfFrames: NSNumber? = 2, frameID: NSNumber? = 0
    func sopInstanceUID() -> String? { "2.25.201" }
}
@MainActor final class DCMPix {
    var pwidth = 64, pheight = 64, pixelSpacingX = 0.8, pixelSpacingY = 0.5
    var frameofReferenceUID: String? = frameUID
    var axes = axial
    let image = Image()
    func imageObj() -> Image? { image }
}
@MainActor final class ViewerController {
    static var open = [ViewerController]()
    static func getDisplayed2DViewers() -> NSMutableArray? { NSMutableArray(array: open) }
    var seriesInstanceUID = seriesUID
    var pix = DCMPix()
    var closing = false, empty = false
    func windowWillClose() -> Bool { closing }
    func maxMovieIndex() -> Int { 2 }
    func pixList(_ phase: Int) -> NSMutableArray? { empty ? nil : NSMutableArray(object: pix) }
}
@MainActor enum ViewerMaskLayers {
    static func seriesKey(of viewer: ViewerController) -> ViewerController? { viewer }
    static func orientation(of pix: DCMPix) -> [Double] { pix.axes }
    static func origin(of pix: DCMPix) -> SIMD3<Double> { .zero }
''' + target + r'''
}
do {
    let a = ViewerController(), b = ViewerController()
    b.pix.axes = [1, 0, 0, 0, 0, -1]
    ViewerController.open = [a, b]
    let panel = try ViewerMaskLayers.segmentationViewer(series: seriesUID, preferred: b)
    let snapshot = try ViewerMaskLayers.segmentationTarget(viewer: panel, phase: 0)
    check(panel === b && snapshot.slices[0].orientation == b.pix.axes, "panel uses its own reoriented window")
    check(snapshot.slices[0].pixelSpacing == SIMD2(0.5, 0.8) && snapshot.slices[0].frameNumber == 1,
          "viewer captures DICOM spacing and frame")
    do {
        _ = try ViewerMaskLayers.segmentationViewer(series: seriesUID, preferred: nil)
        check(false, "ambiguous viewer refused")
    } catch IsiXPluginError.dimensionMismatch { check(true, "ambiguous viewer refused") }
    a.closing = true
    check(try ViewerMaskLayers.segmentationViewer(series: seriesUID, preferred: nil) === b, "one active viewer")
    b.pix.axes = axial
    check(try ViewerMaskLayers.segmentationTarget(viewer: b, phase: 0) != snapshot, "in-place geometry change")
    b.pix = DCMPix()
    b.pix.axes = snapshot.slices[0].orientation
    check(try ViewerMaskLayers.segmentationTarget(viewer: b, phase: 0) != snapshot, "same-size replacement stack")
    b.seriesInstanceUID = "2.25.99"
    do {
        _ = try ViewerMaskLayers.segmentationViewer(series: seriesUID, preferred: b)
        check(false, "stale panel refused")
    } catch is MaskTargetChanged { check(true, "stale panel refused") }

    // What a read finds when it ends: only a closed window is silent.
    func outcome(_ change: (ViewerController) -> Void) throws -> String {
        let viewer = ViewerController()
        let target = try ViewerMaskLayers.segmentationTarget(viewer: viewer, phase: 0)
        change(viewer)
        do {
            try ViewerMaskLayers.check(target, series: seriesUID, phase: 0, in: viewer, preferred: viewer)
            return "same"
        } catch is CancellationError { return "cancelled" } catch is MaskTargetChanged { return "changed" }
    }
    let outcomes = try [outcome { _ in }, outcome { $0.closing = true }, outcome { $0.seriesInstanceUID = "2.25.99" },
                        outcome { $0.pix.axes = [1, 0, 0, 0, 0, -1] }, outcome { $0.pix = DCMPix() }, outcome { $0.empty = true },
                        outcome { ($0.closing, $0.seriesInstanceUID) = (true, "2.25.99") }]
    check(outcomes == ["same", "cancelled", "changed", "changed", "changed", "changed", "cancelled"],
          "a cancel is told from images that changed", "\(outcomes)")
}

let slices = (0..<count).map { MaskSourceSlice(sopInstanceUID: "2.25.2\($0)", frameNumber: nil,
                                               origin: SIMD3(-32, -40, Double($0) * 2.5), orientation: axial,
                                               pixelSpacing: SIMD2(0.8, 0.8), frameOfReferenceUID: frameUID) }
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
    check(read.layers.count == 1 && !read.overlapped && read.undeclared == 0, "\(name) one layer", "\(read.layers.count)")
    guard let layer = read.layers.first else { return }
    let tracking = values.compactMap { layer.trackingUIDs[$0] }
    check(Set(tracking).count == values.count && tracking.allSatisfy { !$0.isEmpty }, "\(name) distinct tracking UIDs")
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

// A change of plane and back leaves a stack of copies of the first image.
do {
    let copies = slices.map { MaskSourceSlice(sopInstanceUID: slices[0].sopInstanceUID, frameNumber: nil, origin: $0.origin,
                                              orientation: axial, pixelSpacing: $0.pixelSpacing, frameOfReferenceUID: frameUID) }
    let voxels = try volume([1, 2, 3], wide: false)
    func laid(on stack: [MaskSourceSlice]) throws -> MaskSegmentationSource {
        let layer = try MaskLayer(
            name: "plane", key: MaskVolumeKey(studyInstanceUID: studyUID, seriesInstanceUID: seriesUID, frameOfReferenceUID: frameUID, phase: 0),
            volume: voxels, labels: labels([1, 2, 3]), placement: MaskPlacement(orientation: axial, origins: stack.map(\.origin)),
            sliceImages: stack.map { MaskSliceImage(sopInstanceUID: $0.sopInstanceUID, frameNumber: $0.frameNumber) })
        var made = source
        made.slices = layer.sourceSlices ?? []
        return made
    }
    var defective = source
    defective.slices = copies
    for binary in [false, true] {
        for (name, source, named) in [("laid on the series", try laid(on: slices), count), ("laid on copies", try laid(on: copies), 0),
                                      ("written by earlier versions", defective, 1)] {
            var options = MaskSegmentationWriteOptions()
            options.binary = binary
            let url = try write(MaskSegmentationStorage.encode(volume: voxels, labels: labels([1, 2, 3]), name: name, source: source,
                                                               options: options), "plane-\(binary)-\(named).dcm")
            let instances = Set(try (DicomSegmentationReader.description(contentsOf: url)?.frames ?? []).flatMap {
                ($0.sourceImageReferences + ($0.geometry?.sourceImageReferences ?? [])).compactMap(\.referencedSOPInstanceUID)
            })
            // A BINARY object has no frame for a slice without labels.
            check(binary && named == count ? instances.count > 1 && instances.isSubset(of: slices.compactMap(\.sopInstanceUID))
                                           : instances.count == named, "\(name): images named, binary \(binary)", "\(instances.count)")
            for (shown, stack) in [("series", slices), ("copies", copies), ("reversed series", slices.reversed())] {
                let read = try? MaskSegmentationStorage.read(files: [url], name: "", columns: columns, rows: rows, slices: stack)
                let expected = stack.compactMap { place in slices.firstIndex { $0.origin == place.origin } }
                check(read?.layers.first.map { layer in expected.indices.allSatisfy { layer.volume.plane($0) == voxels.plane(expected[$0]) } }
                      == true, "\(name): loads on the \(shown), binary \(binary)")
            }
        }
    }
}

do {
    let image = directory.appendingPathComponent("frame-of-reference.dcm")
    try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [
        DicomDataElement(tag: 0x0020_000E, vr: .UI, value: .strings([seriesUID])),
        DicomDataElement(tag: 0x0020_0052, vr: .UI, value: .strings([frameUID])),
    ]), options: DicomPart10WriterOptions(transferSyntax: .explicitVRLittleEndian, mediaStorageSOPClassUID: "1.2.840.10008.5.1.4.1.1.2",
                                          mediaStorageSOPInstanceUID: "2.25.21")).write(to: image)
    check(MaskSegmentationStorage.frameOfReferenceUID(of: image) == frameUID, "frame of reference of an image")
    let voxels = try volume([1, 2], wide: false)
    var unnamed = source
    unnamed.slices = slices.map { MaskSourceSlice(sopInstanceUID: nil, frameNumber: nil, origin: $0.origin, orientation: axial) }
    var cited = unnamed
    cited.seriesInstances = ["2.25.20", "2.25.21"]
    for binary in [false, true] {
        var options = MaskSegmentationWriteOptions()
        options.binary = binary
        func header(_ source: MaskSegmentationSource, _ name: String) throws -> (URL, MaskSegmentationHeader?) {
            let file = try MaskSegmentationStorage.encode(volume: voxels, labels: labels([1, 2]), name: name, source: source, options: options)
            let url = try write(file, "\(name)-\(binary).dcm")
            return (url, MaskSegmentationStorage.header(of: url))
        }
        func lists(_ header: MaskSegmentationHeader?, _ uid: String = seriesUID, _ instances: Set<String> = [], frame: String? = frameUID) -> Bool {
            header?.derives(fromSeries: uid, instances: instances, frameOfReferenceUID: { frame }) == true
        }
        let (citedFile, ofSeries) = try header(cited, "cited"), (oldFile, old) = try header(unnamed, "uncited")
        check(ofSeries?.referencedSeries == [seriesUID] && ofSeries?.referencedInstances == ["2.25.20", "2.25.21"],
              "slices without images cite the series, binary \(binary)", "\(String(describing: ofSeries))")
        check(lists(ofSeries, frame: nil) && lists(ofSeries, "2.25.1", ["2.25.20"]) && !lists(ofSeries, "2.25.1", ["2.25.9"]),
              "cited series listed, binary \(binary)")
        check(old?.referencedSeries.isEmpty == true && old?.referencedInstances.isEmpty == true && lists(old)
              && !lists(old, frame: "2.25.1003") && !lists(old, frame: nil), "uncited object listed by frame of reference, binary \(binary)")
        for url in [citedFile, oldFile] {
            let read = try MaskSegmentationStorage.read(files: [url], name: "", columns: columns, rows: rows, slices: slices)
            check(read.layers.first?.volume.storage.data == voxels.storage.data, "\(url.lastPathComponent) loads by position")
        }
    }
}

// The CT ventricular map may return to the same series in reversed order.
// Preserve laterality and recompute the edited volume from the decoded SEG.
do {
    let parts = ["frontal_horn", "occipital_horn", "body", "temporal_horn", "trigone"]
    let names = ["left", "right"].flatMap { side in parts.map { "ventricle_\($0)_\(side)" } }
        + ["third_ventricle", "fourth_ventricle"]
    let paired = ["30399003", "52943005", "34803007", "53118009", "217"]
    let codes = paired + paired + ["49841001", "35918002"]
    let terms = names.indices.map { i in
        MaskLabel(value: i + 1, name: names[i], red: 0, green: 1, blue: 0,
                  category: .init(value: "123037004", scheme: "SCT", meaning: "Anatomical Structure"),
                  type: .init(value: codes[i], scheme: codes[i] == "217" ? "NEU" : "SCT", meaning: names[i]))
    }
    let plane = columns * rows
    var voxels = Data(count: plane * count)
    for i in 0..<5 {
        let row = 5 * plane + (20 + i) * columns
        voxels[row + 44] = UInt8(i + 1)
        voxels[row + 45] = UInt8(i + 1)
        voxels[row + 20] = UInt8(i + 6)
    }
    voxels[5 * plane + 30 * columns + 32] = 11
    voxels[5 * plane + 31 * columns + 32] = 12
    var ventricular = try MaskLabelVolume(columns: columns, rows: rows, slices: count, storage: .uint8(voxels))
    for edited in [false, true] {
        var options = MaskSegmentationWriteOptions()
        if edited {
            var corrected = Data(ventricular.plane(5))
            corrected[20 * columns + 45] = 0
            try ventricular.replace(slices: 5..<6, with: .uint8(corrected))
        } else {
            options.algorithmName = "TotalSegmentator ventricle_parts"
            options.algorithmVersion = "2.18.0 MLX"
        }
        let file = try MaskSegmentationStorage.encode(volume: ventricular, labels: terms, name: "ventricle_parts",
                                                       source: source, options: options)
        let url = try write(file, edited ? "ventricles-edited.dcm" : "ventricles.dcm")
        let reversed = Array(slices.reversed())
        let read = try MaskSegmentationStorage.read(files: [url], name: "", columns: columns, rows: rows, slices: reversed)
        guard read.layers.count == 1, let result = read.layers.first else {
            check(false, "ventricular SEG returns one layer")
            continue
        }
        check(result.labels.map(\.name) == names && result.volume.plane(count - 6) == ventricular.plane(5),
              "ventricular SEG terms and reversed plane, edited \(edited)")
        check(edited ? result.algorithms.isEmpty : result.algorithms[1]?.version == options.algorithmVersion,
              "ventricular SEG method, edited \(edited)")
        let key = MaskVolumeKey(studyInstanceUID: studyUID, seriesInstanceUID: seriesUID, frameOfReferenceUID: frameUID, phase: 0)
        let placement = MaskPlacement(orientation: axial, origins: reversed.map(\.origin),
                                      columnSpacing: 0.8, rowSpacing: 0.8, sliceThickness: 2.5)
        let layer = try MaskLayer(name: "SEG", key: key, volume: result.volume, labels: result.labels, placement: placement)
        guard let profile = VentricularProfile(layer: layer, modality: "CT"),
              let volumes = try MaskLabelStatistics.ventricles(in: layer, profile: profile),
              let difference = volumes.leftMinusRight else {
            check(false, "ventricular SEG recognized by CT terms")
            continue
        }
        check(abs(difference - (edited ? 4 : 5) * 0.0016) < 1e-12,
              "ventricular SEG left minus right, edited \(edited)")
    }
}

// What an algorithm made is not said to be drawn by hand when it is saved again.
do {
    let byHand = MaskCodedConcept(value: "123109", scheme: "DCM", meaning: "Manual Processing")
    let made = [1: MaskSegmentAlgorithm(name: "organs", version: "2.1", kind: .automatic, family: MaskSegmentCodes.artificialIntelligence),
                3: MaskSegmentAlgorithm(name: "grower", version: "7", kind: .semiautomatic, family: byHand),
                4: MaskSegmentAlgorithm(name: "unversioned", version: nil, kind: .automatic),
                5: AnatomyReviewRecord.algorithm]
    let values = [1, 2, 3, 4, 5], voxels = try volume(values, wide: false)
    let key = MaskVolumeKey(studyInstanceUID: studyUID, seriesInstanceUID: seriesUID, frameOfReferenceUID: frameUID, phase: 0)
    func saved(_ layer: MaskLayer, binary: Bool, algorithm: String? = nil) throws
        -> (file: MaskSegmentationFile, segments: [DicomSegment], read: MaskSegmentationLayer?) {
        var options = MaskSegmentationWriteOptions()
        options.binary = binary
        options.algorithmName = algorithm
        options.origins = layer.segmentAlgorithms
        let file = try MaskSegmentationStorage.encode(volume: layer.volume, labels: layer.labels, name: "again", source: source, options: options)
        let url = try write(file, "again-\(UUID().uuidString).dcm")
        let segments = try DicomSegmentationReader.description(contentsOf: url)?.segments.filter { $0.number > 0 } ?? []
        return (file, segments, try MaskSegmentationStorage.read(files: [url], name: "", columns: columns, rows: rows, slices: slices).layers.first)
    }
    let types = ["AUTOMATIC", "MANUAL", "SEMIAUTOMATIC", "AUTOMATIC", "MANUAL"]
    for binary in [false, true] {
        var layer = try MaskLayer(name: "made", key: key, volume: voxels, labels: labels(values))
        layer.markRead(from: "2.25.7", complete: true, algorithms: made)
        for round in 1...2 {
            let again = try saved(layer, binary: binary)
            let expected = made.filter { $0.key != 5 }
            check(again.segments.map(\.algorithmType) == types && again.segments.map(\.algorithmName) == ["organs", nil, "grower", "unversioned", nil],
                  "algorithm written again, binary \(binary), round \(round)", "\(again.segments.map { ($0.algorithmType, $0.algorithmName) })")
            check(again.read?.algorithms == expected && again.file.algorithms == expected, "algorithm read again, binary \(binary), round \(round)",
                  "\(String(describing: again.read?.algorithms))")
            let snapshot = layer
            layer.markSaved(as: again.file.seriesInstanceUID, labelMap: !binary, snapshot: snapshot, algorithms: again.file.algorithms)
            check(layer.segmentAlgorithms == expected, "the open layer keeps the algorithm, binary \(binary), round \(round)")
        }
        let named = try saved(layer, binary: binary, algorithm: "other")
        check(named.segments.allSatisfy { $0.algorithmType == "AUTOMATIC" && $0.algorithmName == "other" }, "algorithm the caller names, binary \(binary)")
        try layer.replace(slices: 5..<6, with: .uint8(Data(layer.volume.plane(5).reversed())))
        let edited = try saved(layer, binary: binary)
        check(edited.segments.map(\.algorithmType) == ["SEMIAUTOMATIC", "MANUAL", "SEMIAUTOMATIC", "SEMIAUTOMATIC", "MANUAL"]
              && edited.read?.algorithms[1]?.name == "organs" && edited.read?.algorithms[1]?.version == "2.1",
              "edited segments, binary \(binary)", "\(edited.segments.map { ($0.algorithmType, $0.algorithmName) })")
    }
}

// A reviewed region keeps its decision, contrast phase, tracking UID and
// exact voxels. It must not be described as an automatic diagnosis.
let mask = try volume([1], wide: false)
let key = MaskVolumeKey(studyInstanceUID:studyUID,seriesInstanceUID:seriesUID,frameOfReferenceUID:frameUID,phase:0)
let placement = MaskPlacement(orientation:axial, origins:slices.map(\.origin),
                              columnSpacing:0.8, rowSpacing:0.8, sliceThickness:2.5)
let candidate = MaskLabel(value:1,name:"liver_lesion",red:1,green:0,blue:0)
let layer = try MaskLayer(name:"candidate",key:key,volume:mask,labels:[candidate],placement:placement)
let territory = MaskLabel(value:1,name:"liver_segment_2",red:1,green:0,blue:0)
let map = try MaskLayer(name:"map",key:key,volume:mask,labels:[territory],placement:placement)
var review = try AnatomyMaskReview(source:layer,label:candidate,context:map)
try review.revise(1,.accept(true))
let output = try review.output(contrast:.portal, frames:slices)
for binary in [false,true] {
    var options = MaskSegmentationWriteOptions()
    options.binary = binary
    options.review = output.record
    options.trackingUIDs = [1:"2.25.4343"]
    let file = try MaskSegmentationStorage.encode(volume:output.volume,labels:[candidate],name:"review",
                                                   source:source,options:options)
    let url = try write(file, binary ? "review-binary" : "review-map")
    let read = try MaskSegmentationStorage.read(files:[url],name:"review",columns:columns,rows:rows,slices:slices)
    let restored = read.layers.first
    check(restored?.review == output.record && restored?.review?.followUpEligible(label:1) == true,
          "review metadata and phase binary=\(binary)")
    check(restored?.algorithms[1] == AnatomyReviewRecord.algorithm && restored?.algorithms == file.algorithms,
          "review method and version binary=\(binary)")
    check(restored?.trackingUIDs[1] == "2.25.4343" && restored?.trackingUIDs == file.trackingUIDs,
          "review tracking binary=\(binary)")
    if let restored, let review = restored.review {
        let reopened = try MaskLayer(name:"review", key:key, volume:restored.volume,
                                     labels:restored.labels, placement:placement, anatomyReview:review)
        let targets = review.hepaticTargets(in:reopened, frames:slices)
        let first = targets.first
        check(targets.count == 1 && first?.slice == 4 && first?.columns == 3...21 && first?.rows == 11...29,
              "reviewed liver location binary=\(binary)")
        check(first?.segmentsMM3.count == 1 && first?.segmentsMM3["2"] == first?.volumeMM3,
              "reviewed liver segment volume binary=\(binary)")
    } else { check(false, "missing reviewed liver layer binary=\(binary)") }
}

// The patient and study attributes come from the series' own image, the
// study description included: an object without it would leave its study
// unnamed once imported.
let headerURL = directory.appendingPathComponent("source.dcm")
let sourceHeader = DicomDataSet(elements: [
    DicomDataElement(tag: 0x0008_0020, vr: .DA, value: .strings(["20261207"])),
    DicomDataElement(tag: 0x0008_0080, vr: .LO, value: .strings(["Probe Hospital"])),
    DicomDataElement(tag: 0x0008_1030, vr: .LO, value: .strings(["Grid study"])),
    DicomDataElement(tag: 0x0008_1050, vr: .PN, value: .strings(["Grid^Performer"])),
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
    options.manufacturer = "IsiX DICOM Viewer"
    let file = try MaskSegmentationStorage.encode(volume: try volume([1, 2], wide: false), labels: labels([1, 2]),
                                                  name: "study", source: withHeader, options: options)
    let meta = try DicomPart10FileMetaParser.parse(file.data)
    let written = try DicomDataSetParser.dataSet(from: file.data, startingAt: meta.dataSetOffset,
                                                 transferSyntax: DicomTransferSyntax(uid: meta.transferSyntaxUID ?? "")!,
                                                 throughTag: 0x0020_1040)
    let found = [0x0008_1030, 0x0008_0080, 0x0008_1050, 0x0010_1010, 0x0010_0010, 0x0010_0020, 0x0008_0020].map {
        written.string(for: $0)?.trimmingCharacters(in: .whitespaces) ?? ""
    }
    check(found == ["Grid study", "Probe Hospital", "Grid^Performer", "042Y", "Probe^Grid", "P-1", "20261207"],
          "study attributes copied (binary \(binary))", "\(found)")
    let writer = [0x0008_0070, 0x0008_1090].map { written.string(for: $0)?.trimmingCharacters(in: .whitespaces) }
    check(writer == ["IsiX DICOM Viewer", "IsiX DICOM Viewer"], "the application named as manufacturer and model (binary \(binary))", "\(writer)")
}

// TID 1500. Repeated labels and segment numbers in distinct instances,
// an illustration unrelated to the segment, and invalid/ambiguous links.
func sq(_ tag: Int, _ entries: [DicomDataSet]) -> DicomDataElement {
    .init(tag:tag,vr:.SQ,value:.sequence(entries.map { .init(dataSet:$0) }))
}
func cs(_ tag: Int, _ text: String, _ vr: DicomVR = .CS) -> DicomDataElement {
    .init(tag:tag,vr:vr,value:.strings([text]))
}
func item(_ code: String, _ type: String, _ elements: [DicomDataElement]) -> DicomDataSet {
    let name = DicomDataSet(elements:[cs(0x00080100,code,.SH),cs(0x00080102,"DCM",.SH)])
    return .init(elements:[sq(0x0040A043,[name]),cs(0x0040A040,type),cs(0x0040A010,"CONTAINS")] + elements)
}
func reportImage(_ code:String, _ uid:String, segment:UInt? = nil, frame:Int? = nil) -> DicomDataSet {
    var ref = DicomDataSet(elements:[cs(0x00081155,uid,.UI),cs(0x00081150,
        segment == nil ? "1.2.840.10008.5.1.4.1.1.2" : "1.2.840.10008.5.1.4.1.1.66.7",.UI)])
    if let segment { ref.set(.init(tag:0x0062000B,vr:.US,value:.unsignedIntegers([segment]))) }
    if let frame { ref.set(cs(0x00081160,String(frame),.IS)) }
    return item(code,"IMAGE",[sq(0x00081199,[ref])])
}
func group(_ children:[DicomDataSet]) -> DicomDataSet {
    item("125007","CONTAINER",[sq(0x0040A730,[item("112039","TEXT",[cs(0x0040A160,"structure 1",.UT)])]+children)])
}
let first = try MaskSegmentationStorage.encode(volume:volume([1],wide:false),labels:labels([1]),name:"A",source:source,options:.init())
let second = try MaskSegmentationStorage.encode(volume:volume([1],wide:false),labels:labels([1]),name:"A",source:source,options:.init())
let firstURL = try write(first,"one.dcm")
let a = reportImage("121191",first.sopInstanceUID,segment:1)
let b = reportImage("121191",second.sopInstanceUID,segment:1)
let explicit = reportImage("121233",slices[3].sopInstanceUID!)
let missing = reportImage("121233","2.25.404")
let wrongFrame = reportImage("121233",slices[3].sopInstanceUID!,frame:2)
let illustration = reportImage("121200","2.25.999")
let measurements = item("126010","CONTAINER",[sq(0x0040A730,[
    group([a,explicit]),group([b]),group([a,b]),group([a,illustration]),group([a,missing]),
    group([a,wrongFrame]),group([a,explicit,missing]),group([reportImage("121214",first.sopInstanceUID,segment:1,frame:0)]),
    group([reportImage("121214",first.sopInstanceUID,segment:1,frame:4)]),
    group([reportImage("121191",first.sopInstanceUID,segment:91)])
])])
let reportID = "2.25.1500", sop = "1.2.840.10008.5.1.4.1.1.88.33"
let sr = DicomDataSet(elements:[cs(0x0020000D,studyUID,.UI),cs(0x00080018,reportID,.UI),cs(0x00080016,sop,.UI),
    sq(0x0040A504,[.init(elements:[cs(0x00080105,"DCMR"),cs(0x0040DB00,"1500")])]),sq(0x0040A730,[measurements])])
let srURL = directory.appendingPathComponent("report.dcm")
let srData = try DicomDataSetWriter.part10Data(from:sr,options:.init(transferSyntax:.explicitVRLittleEndian,
    mediaStorageSOPClassUID:sop,mediaStorageSOPInstanceUID:reportID))
try srData.write(to:srURL)
let items = ReportSegmentReference.findings(at:srURL,study:studyUID,instance:reportID)
check(items.count == 10 && (try? Data(contentsOf:srURL)) == srData,"read measurement groups without changing the report")
check(ReportSegmentReference.findings(at:srURL,study:"2.25.42",instance:reportID).isEmpty,"stale study")
guard items.count == 10,let link=items[0].reference,let obj=link.object(at:firstURL,study:studyUID,series:first.seriesInstanceUID)
else { fatalError("missing SEG link") }
check(items[1].reference?.object(at:firstURL,study:studyUID,series:first.seriesInstanceUID) == nil,"different SOP, same number")
check(items[2].reference == nil && items[6].reference == nil && items[7].reference == nil,"ambiguous or malformed item")
check(items[9].reference?.object(at:firstURL,study:studyUID,series:first.seriesInstanceUID) == nil,"missing segment")
let spacing = SIMD2(0.8,0.8)
func location(_ index:Int) -> ReportSegmentReference.Location? {
    items[index].reference?.location(in:obj,slices:slices,spacing:spacing)
}
check(location(0) == .explicit(3) && location(3) == .representative,"explicit image wins and illustration ignored")
check(location(4) == nil && location(5) == nil,"no fallback for missing image or wrong frame")
check(location(8) == .explicit(3),"one-based referenced segmentation frame")
check(link.location(in:obj,slices:slices+[slices[3]],spacing:spacing) == nil,"ambiguous phase")
check(link.location(in:obj,slices:slices,spacing:SIMD2(1,1)) == nil,"incompatible spacing")
var shifted = slices
shifted[3] = .init(sopInstanceUID:slices[3].sopInstanceUID,frameNumber:nil,origin:.zero,orientation:axial)
check(link.location(in:obj,slices:shifted,spacing:spacing) == nil,"named slice with different position")

func rejectNamedImage(_ reason: String, on target: [MaskSourceSlice]) throws {
    do {
        _ = try MaskSegmentationStorage.read(files: [firstURL], name: "", columns: columns, rows: rows, slices: target)
        check(false, reason)
    } catch MaskSegmentationStorageError.dimensionMismatch {
        check(true, reason)
    }
}
try rejectNamedImage("SEG with shifted named image", on: shifted)
for (reason, axes, step, uid) in [
    ("reoriented named image", [0.0, 1, 0, 0, 0, 1], spacing, frameUID),
    ("different row spacing", axial, SIMD2(0.9, 0.8), frameUID),
    ("different column spacing", axial, SIMD2(0.8, 0.9), frameUID),
    ("other frame of reference", axial, spacing, "2.25.1003")
] {
    let changed = slices.map { MaskSourceSlice(sopInstanceUID: $0.sopInstanceUID, frameNumber: nil, origin: $0.origin,
                                              orientation: axes, pixelSpacing: step, frameOfReferenceUID: uid) }
    try rejectNamedImage(reason, on: changed)
}

// Overlapping segments, as another application writes them.
func segment(_ number: Int, label: String? = nil) -> DicomSegment {
    DicomSegment(number: number, label: label ?? "overlap \(number)", algorithmType: "MANUAL",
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
func built(_ type: DicomSegmentationType, _ frames: [DicomSegmentationFrame], maximum: Int = 255,
           segments: [DicomSegment] = [segment(1), segment(2)]) throws -> URL {
    let segmentation = DicomSegmentation(frameOfReferenceUID: frameUID, segmentationType: type,
                                         fractionalType: type == .fractional ? .probability : nil,
                                         maximumFractionalValue: maximum, rows: rows, columns: columns,
                                         referencedSeriesInstanceUIDs: [seriesUID], segments: segments,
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

// Numbers the object does not declare, or declares without a name.
do {
    func read(_ url: URL) throws -> (layers: [MaskSegmentationLayer], overlapped: Bool, undeclared: Int) {
        try MaskSegmentationStorage.read(files: [url], name: "", columns: columns, rows: rows, slices: slices)
    }
    func shown(_ layer: MaskSegmentationLayer?) -> [String] { layer?.labels.map { "\($0.value) \($0.name)" } ?? [] }
    func voxels(_ layer: MaskSegmentationLayer?, _ value: Int) -> Int {
        guard let layer else { return -1 }
        switch layer.volume.storage {
        case .uint8(let data): return data.reduce(0) { $0 + (Int($1) == value ? 1 : 0) }
        case .uint16(let data):
            return data.withUnsafeBytes { raw in raw.bindMemory(to: UInt16.self).reduce(0) { $0 + (Int($1) == value ? 1 : 0) } }
        }
    }
    let marks = (0..<plane).map { UInt8($0 % columns < 30 ? 1 : 0) }
    let stray = try read(built(.binary, [frame(0, segment: 1, slice: 3, pixels: .binary(marks)),
                                         frame(1, segment: 300, slice: 3, pixels: .binary(right))]))
    check(stray.layers.count == 1 && shown(stray.layers.first) == ["1 overlap 1", "300 Segment 300"] && stray.undeclared == 1,
          "undeclared BINARY segment", "\(stray.layers.map(shown)) \(stray.undeclared)")
    check(voxels(stray.layers.first, 1) == 30 * rows && voxels(stray.layers.first, 300) == 34 * rows, "undeclared BINARY voxels")

    let values = (0..<plane).map { index -> UInt16 in index % columns < 10 ? 44 : index % columns < 25 ? 300 : 0 }
    let map = try read(built(.labelmap, [frame(0, segment: 0, slice: 2, pixels: .labelmap(.uint16(values)))],
                             segments: [segment(44), segment(7)]))
    check(shown(map.layers.first) == ["7 overlap 7", "44 overlap 44", "300 Segment 300"] && map.undeclared == 1,
          "undeclared label", "\(map.layers.map(shown)) \(map.undeclared)")
    check(voxels(map.layers.first, 44) == 10 * rows && voxels(map.layers.first, 300) == 15 * rows, "an undeclared label is not another's")

    let unnamed = try read(built(.binary, [frame(0, segment: 1, slice: 3, pixels: .binary(marks)),
                                           frame(1, segment: 2, slice: 3, pixels: .binary(right))],
                                 segments: [segment(1), segment(2, label: "")]))
    check(shown(unnamed.layers.first) == ["1 overlap 1", "2 Segment 2"] && unnamed.undeclared == 1, "segment without a name",
          "\(unnamed.layers.map(shown)) \(unnamed.undeclared)")
    let unnamedLabel = try read(built(.labelmap, [frame(0, segment: 0, slice: 2, pixels: .labelmap(.uint8(marks)))],
                                      segments: [segment(1, label: ""), segment(2)]))
    check(shown(unnamedLabel.layers.first) == ["1 Segment 1", "2 overlap 2"] && unnamedLabel.undeclared == 1,
          "label without a name", "\(unnamedLabel.layers.map(shown)) \(unnamedLabel.undeclared)")
    check(split.undeclared == 0 && thresholded.undeclared == 0, "declared segments are not counted")
}

// Frames that cannot be decoded are an error, not a mask without voxels.
func encapsulated(_ type: DicomSegmentationType, _ syntax: DicomTransferSyntax, damaged: Int) throws -> URL {
    let pixels = (0..<3).map { index -> DicomSegmentationPixelData in
        type == .labelmap ? .labelmap(.uint8(left)) : .binary(left)
    }
    let segmentation = DicomSegmentation(frameOfReferenceUID: frameUID, segmentationType: type, rows: rows, columns: columns,
                                         referencedSeriesInstanceUIDs: [seriesUID], segments: [segment(1), segment(2)],
                                         frames: pixels.indices.map { frame($0, segment: type == .labelmap ? 0 : 1, slice: $0, pixels: pixels[$0]) })
    var dataSet = try DicomSegmentationBuilder.encodedDataSet(from: segmentation, studyInstanceUID: studyUID,
                                                              seriesInstanceUID: "2.25.3000", encoding: .native).dataSet
    // One RLE segment of literal runs a frame, one bit a pixel packed for a BINARY one.
    var frameBytes = left
    if type == .binary {
        frameBytes = [UInt8](repeating: 0, count: plane / 8)
        for pixel in 0..<plane where left[pixel] != 0 { frameBytes[pixel / 8] |= 1 << (pixel % 8) }
    }
    var run = Data()
    for start in stride(from: 0, to: frameBytes.count, by: 128) {
        run.append(127)
        run.append(contentsOf: frameBytes[start..<start + 128])
    }
    func words(_ values: [UInt32]) -> Data { values.map(\.littleEndian).withUnsafeBytes { Data($0) } }
    if run.count % 2 == 1 { run.append(0) }
    let good = words([1, 64] + [UInt32](repeating: 0, count: 14)) + run
    var items = words([0xE000FFFE, 0])
    for index in pixels.indices {
        let fragment = index == damaged ? Data(repeating: 0x5A, count: 96) : good
        items += words([0xE000FFFE, UInt32(fragment.count)]) + fragment
    }
    dataSet.set(DicomDataElement(tag: 0x7FE0_0010, vr: .OB, value: .bytes(items + words([0xE0DDFFFE, 0]))))
    let data = try DicomDataSetWriter.part10Data(from: dataSet, options: DicomPart10WriterOptions(
        transferSyntax: syntax, mediaStorageSOPClassUID: DicomSegmentationBuilder.segmentationStorageSOPClassUID,
        mediaStorageSOPInstanceUID: DicomDataSetWriter.makeUID()))
    let url = directory.appendingPathComponent("\(type.rawValue)-\(UUID().uuidString).dcm")
    try data.write(to: url)
    return url
}
for type in [DicomSegmentationType.labelmap, .binary] {
    func outcome(_ syntax: DicomTransferSyntax, damaged: Int = -1) throws -> String {
        let url = try encapsulated(type, syntax, damaged: damaged)
        do {
            let read = try MaskSegmentationStorage.read(files: [url], name: "", columns: columns, rows: rows, slices: slices)
            let voxels = read.layers.first.map { layer in layer.volume.storage.data.reduce(0) { $0 + ($1 == 0 ? 0 : 1) } } ?? 0
            return "\(read.layers.count) layers, \(voxels) voxels"
        } catch let error as MaskSegmentationStorageError {
            return error.message
        }
    }
    // Segment 2 has no frame: the object is a good one all the same.
    let whole = try outcome(.rleLossless), marked = 3 * 40 * rows
    check(whole == "1 layers, \(marked) voxels", "\(type.rawValue) in RLE loads", whole)
    for (syntax, name) in [(DicomTransferSyntax.jpeg2000Lossless, "JPEG 2000"), (.jpegLSLossless, "JPEG-LS")] {
        let refused = try outcome(syntax)
        check(refused.contains("not supported") && refused.contains(name), "\(type.rawValue) in \(name) refused", refused)
    }
    let refused = try outcome(.rleLossless, damaged: 1)
    check(refused.contains("Frame 2 ") && refused.contains("damaged"), "\(type.rawValue) with a damaged frame refused", refused)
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
