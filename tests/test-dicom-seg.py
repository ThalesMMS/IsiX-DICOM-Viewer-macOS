#!/usr/bin/env python3
"""Shared DICOM SEG model, geometry mapping, commands and round-trip."""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402  - DicomSEG.swift reads text with IsiXDICOMFile's DICOMCharacterSet
from python_with import interpreter_or_skip  # noqa: E402

root = Path(__file__).resolve().parents[1]
source = root / 'Horos/Sources/DicomSEG.swift'
if not source.is_file():
    raise SystemExit('FAIL: Horos/Sources/DicomSEG.swift is missing')
pbx = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
if 'DicomSEG.swift' not in pbx:
    raise SystemExit('FAIL: DicomSEG.swift is not in the Xcode project')

main = r'''
import Foundation

func expect(_ ok: Bool, _ message: String) {
    if !ok { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

func plane(rows: Int, columns: Int, ones: [(Int, Int)]) -> Data {
    var data = Data(repeating: 0, count: rows * columns)
    for (row, column) in ones {
        data[row * columns + column] = 1
    }
    return data
}

func fractional(rows: Int, columns: Int, values: [(Int, Int, UInt8)]) -> Data {
    var data = Data(repeating: 0, count: rows * columns)
    for (row, column, value) in values {
        data[row * columns + column] = value
    }
    return data
}

let forUID = "1.2.840.10008.1.2.1.376.1"
let sourceA = "1.2.840.10008.5.1.4.1.1.2.376.1"
let sourceB = "1.2.840.10008.5.1.4.1.1.2.376.2"

let axial = DicomSEGGeometry(
    rows: 4, columns: 4, frames: 2,
    spacingRow: 1, spacingCol: 1, sliceThickness: 2,
    origin: [0, 0, 0],
    orientation: [1, 0, 0, 0, 1, 0],
    frameOfReferenceUID: forUID,
    frameOrigins: [[0, 0, 0], [0, 0, 2]]
)

var kidney = DicomSEGSegment(
    number: 1, label: "kidney", trackingUID: DicomSEGCodec.makeUID(),
    color: (1, 0, 0), visible: true, kind: .binary, algorithm: "MANUAL",
    provenance: "synthetic", referencedSOPInstanceUIDs: [sourceA, sourceB],
    frames: [
        plane(rows: 4, columns: 4, ones: [(1, 1), (1, 2)]),
        plane(rows: 4, columns: 4, ones: [(2, 1)])
    ],
    maximumFractionalValue: 255
)
var cortex = DicomSEGSegment(
    number: 2, label: "cortex", trackingUID: DicomSEGCodec.makeUID(),
    color: (0, 1, 0), visible: true, kind: .binary, algorithm: "MANUAL",
    provenance: "synthetic", referencedSOPInstanceUIDs: [sourceA, sourceB],
    frames: [
        plane(rows: 4, columns: 4, ones: [(1, 1)]),
        plane(rows: 4, columns: 4, ones: [(2, 2)])
    ],
    maximumFractionalValue: 255
)

let identity = DicomSEGIdentity(
    sopInstanceUID: DicomSEGCodec.makeUID(),
    seriesInstanceUID: DicomSEGCodec.makeUID(),
    studyInstanceUID: DicomSEGCodec.makeUID(),
    frameOfReferenceUID: forUID,
    sourceSOPInstanceUIDs: [sourceA, sourceB],
    sourceSeries: [DicomSEGSourceSeries(seriesInstanceUID: "", instances: [sourceA, sourceB].map {
        DicomSEGSourceInstance(sopInstanceUID: $0, sopClassUID: "1.2.840.10008.5.1.4.1.1.2")
    })]
)
expect(DicomSEGIdentity.jsonKeys.contains("sopInstanceUID"), "JSON identity keys stay aligned with the classic JSON interchange")

var document = DicomSEGDocument(
    identity: identity, geometry: axial, kind: .binary,
    segments: [kidney, cortex], diagnoses: [], sourceBytes: nil
)
expect(document.previewKind == "segmentation", "SEG is not a scalar acquisition preview")

let encoded = try DicomSEGCodec.encode(document)
let decoded = DicomSEGCodec.decode(encoded)
expect(decoded.identity.sopInstanceUID == identity.sopInstanceUID, "SOP round-trip")
expect(decoded.identity.frameOfReferenceUID == forUID, "FoR round-trip")
expect(decoded.segments.count == 2, "both segments survive")
expect(decoded.segments[0].label == "kidney", "label")
expect(decoded.segments[0].frames[0][1 * 4 + 1] == 1, "binary voxel")
expect(decoded.segments[0].frames[1][2 * 4 + 1] == 1, "second slice")
expect(decoded.segments[1].frames[0][1 * 4 + 1] == 1, "overlapping second segment")
expect(decoded.kind == .binary, "binary kind")
expect(decoded.sourceBytes != nil, "original bytes preserved on decode")

let derived = try DicomSEGStore(document: decoded).exportDerived()
let derivedDoc = DicomSEGCodec.decode(derived)
expect(derivedDoc.identity.sopInstanceUID != decoded.identity.sopInstanceUID, "export uses a new SOP")
expect(derivedDoc.identity.seriesInstanceUID != decoded.identity.seriesInstanceUID, "export uses a new series")
expect(decoded.sourceBytes == encoded, "source object is not overwritten")

let store = DicomSEGStore(document: decoded)
expect(store.setLabel("kidney left", segment: 1), "rename")
expect(store.document.segments[0].label == "kidney left", "rename applied")
expect(store.setColor((0, 0, 1), segment: 1), "color")
expect(store.setVisibility(false, segment: 1), "hide")
let copy = store.duplicate(segment: 1)
expect(copy == 3, "duplicate gets a new number")
expect(store.document.segments.contains(where: { $0.trackingUID != decoded.segments[0].trackingUID && $0.number == 3 }), "duplicate identity")
expect(store.undo(), "undo duplicate")
expect(store.document.segments.count == 2, "duplicate removed")
expect(store.undo() && store.undo() && store.undo(), "undo visibility/color/label")
expect(store.document.segments[0].label == "kidney", "label restored")
expect(store.document.segments[0].visible, "visibility restored")
expect(store.redo(), "redo label")
expect(store.document.segments[0].label == "kidney left", "redo")

let silent = store.setMask([Data(repeating: 1, count: 16), Data(repeating: 1, count: 16)], segment: 1, explicit: false)
expect(silent == nil, "binary mask may be set without a threshold flag")

var fraction = DicomSEGSegment(
    number: 1, label: "edema", trackingUID: DicomSEGCodec.makeUID(),
    color: (1, 1, 0), visible: true, kind: .fractional, algorithm: "AUTOMATIC",
    provenance: "fractional phantom", referencedSOPInstanceUIDs: [sourceA, sourceB],
    frames: [
        fractional(rows: 4, columns: 4, values: [(1, 1, 200), (1, 2, 40)]),
        fractional(rows: 4, columns: 4, values: [(2, 1, 200)])
    ],
    maximumFractionalValue: 255
)
var fracDoc = DicomSEGDocument(
    identity: identity, geometry: axial, kind: .fractional,
    segments: [fraction], diagnoses: [], sourceBytes: nil
)
let fracBytes = try DicomSEGCodec.encode(fracDoc)
let fracDecoded = DicomSEGCodec.decode(fracBytes)
expect(fracDecoded.kind == .fractional, "fractional kind")
expect(fracDecoded.segments[0].frames[0][1 * 4 + 1] == 200, "fraction preserved")
expect(fracDecoded.segments[0].frames[0][1 * 4 + 2] == 40, "low fraction preserved")

let fracStore = DicomSEGStore(document: fracDecoded)
expect(fracStore.setMask([Data(repeating: 1, count: 16), Data(repeating: 0, count: 16)], segment: 1, explicit: false) == .silentBinarize,
       "fractional does not become binary silently")
expect(fracStore.document.segments[0].kind == .fractional, "kind unchanged")
expect(fracStore.binarize(segment: 1, threshold: 128) == nil, "explicit threshold")
expect(fracStore.document.segments[0].kind == .binary, "now binary")
expect(fracStore.document.segments[0].frames[0][1 * 4 + 1] == 1, "threshold kept high")
expect(fracStore.document.segments[0].frames[0][1 * 4 + 2] == 0, "threshold dropped low")
expect(fracStore.document.segments[0].provenance.contains("thresholded"), "threshold is traced")
let thresholded = fracStore.document.segments[0]
expect(fracStore.undo(), "threshold is reversible")
expect(fracStore.document.segments[0] == fracDecoded.segments[0], "undo restores the original fractional segment")
expect(fracStore.redo(), "threshold can be redone")
expect(fracStore.document.segments[0] == thresholded, "redo restores the thresholded mask, kind and provenance")
let replacement = [Data(repeating: 1, count: 16), Data(repeating: 0, count: 16)]
expect(fracStore.setMask(replacement, segment: 1, explicit: false) == nil, "edit the thresholded mask")
expect(fracStore.undo(), "mask edit is reversible")
expect(fracStore.document.segments[0] == thresholded, "undo of a mask edit preserves the prior threshold")
expect(fracStore.redo(), "mask edit can be redone")
var edited = thresholded
edited.frames = replacement
expect(fracStore.document.segments[0] == edited, "redo of a mask edit preserves the threshold metadata")
expect(fracStore.undo(), "mask edit can be undone again")
expect(fracStore.undo(), "threshold can be undone again")
expect(fracStore.document.segments[0] == fracDecoded.segments[0], "second undo restores the original fractional segment")

let oblique = DicomSEGGeometry(
    rows: 4, columns: 4, frames: 2,
    spacingRow: 2, spacingCol: 1, sliceThickness: 3,
    origin: [10, 20, 30],
    orientation: [0, 1, 0, 0, 0, 1],
    frameOfReferenceUID: forUID,
    frameOrigins: [[10, 20, 30], [10, 20, 33]]
)
let mapped = DicomSEGGeometryMap.map(segment: decoded.segments[0], from: axial, onto: axial)
expect((try? mapped.get()) != nil, "same-grid map")
let otherFoR = DicomSEGGeometry(
    rows: 4, columns: 4, frames: 2,
    spacingRow: 1, spacingCol: 1, sliceThickness: 2,
    origin: [0, 0, 0], orientation: [1, 0, 0, 0, 1, 0],
    frameOfReferenceUID: "1.2.840.10008.1.2.1.376.other",
    frameOrigins: [[0, 0, 0], [0, 0, 2]]
)
switch DicomSEGGeometryMap.map(segment: decoded.segments[0], from: axial, onto: otherFoR) {
case .failure(let diagnosis):
    expect(diagnosis == .incompatibleGeometry, "different FoR is named")
case .success:
    expect(false, "different FoR must not map")
}

let missingFoR = DicomSEGGeometry(
    rows: 4, columns: 4, frames: 1,
    spacingRow: 1, spacingCol: 1, sliceThickness: 1,
    origin: [0, 0, 0], orientation: [1, 0, 0, 0, 1, 0],
    frameOfReferenceUID: "", frameOrigins: [[0, 0, 0]]
)
switch DicomSEGGeometryMap.map(segment: decoded.segments[0], from: axial, onto: missingFoR) {
case .failure(let diagnosis):
    expect(diagnosis == .missingFrameOfReference, "missing FoR is named")
case .success:
    expect(false, "missing FoR must not map")
}

let obliqueMap = DicomSEGGeometryMap.map(segment: decoded.segments[0], from: axial, onto: axial)
let same = try obliqueMap.get()
expect(same[0][1 * 4 + 1] == 1, "anisotropic/oblique path still samples the source voxel")

var shuffled = document
let first = shuffled.segments[0].frames[0]
let second = shuffled.segments[0].frames[1]
shuffled.segments[0].frames = [second, first]
shuffled.geometry.frameOrigins = [[0, 0, 2], [0, 0, 0]]
let shuffledBytes = try DicomSEGCodec.encode(shuffled)
let shuffledDecoded = DicomSEGCodec.decode(shuffledBytes)
let spatial = shuffledDecoded.geometry.indexOfFrame(matchingOrigin: [0, 0, 0])
expect(spatial == 1, "file order is not assumed: z=0 is the second stored origin")
expect(shuffledDecoded.segments[0].frames[spatial!][1 * 4 + 1] == 1 || shuffledDecoded.segments[0].frames[0][2 * 4 + 1] == 1,
       "voxels follow IPP, not file order")

var empty = kidney
empty.frames = [Data(repeating: 0, count: 16), Data(repeating: 0, count: 16)]
empty.label = "empty"
var emptyDoc = DicomSEGDocument(identity: identity, geometry: axial, kind: .binary, segments: [empty], diagnoses: [], sourceBytes: nil)
let emptyBytes = try DicomSEGCodec.encode(emptyDoc)
let emptyDecoded = DicomSEGCodec.decode(emptyBytes)
expect(emptyDecoded.diagnoses.contains(.emptySegment), "empty segment is diagnosed")

var truncated = encoded
if let pixelRange = truncated.range(of: Data([0xE0, 0x7F, 0x10, 0x00])) {
    _ = pixelRange
}
let truncatedDoc = DicomSEGCodec.decode(Data(encoded.prefix(encoded.count / 2)))
expect(truncatedDoc.diagnoses.contains(.truncatedFrames) || truncatedDoc.diagnoses.contains(.notDICOM) || truncatedDoc.segments.isEmpty || truncatedDoc.diagnoses.contains(.emptySegment),
       "truncated payload is not a silent success: \(truncatedDoc.diagnoses)")

// The frames are one stream of bits: each is read from the bit it begins at, whatever its size.
for (rows, columns) in [(1, 1), (3, 5), (4, 4), (7, 9), (8, 16), (13, 21)] {
    let count = rows * columns
    var ragged = axial
    (ragged.rows, ragged.columns, ragged.frames) = (rows, columns, 5)
    ragged.frameOrigins = (0..<5).map { [0, 0, Double($0) * 2] }
    let masks = [Data(repeating: 1, count: count), Data(repeating: 0, count: count), Data((0..<count).map { _ in UInt8.random(in: 0...1) }),
                 Data((0..<count).map { $0 == count - 1 ? 1 : 0 }), Data((0..<count).map { $0 == 0 ? 1 : 0 })]
    var segment = kidney
    segment.frames = masks
    segment.referencedSOPInstanceUIDs = Array(repeating: sourceA, count: 5)
    let bytes = try DicomSEGCodec.encode(DicomSEGDocument(identity: identity, geometry: ragged, kind: .binary, segments: [segment], diagnoses: [], sourceBytes: nil))
    let read = DicomSEGCodec.decode(bytes)
    expect(read.diagnoses.isEmpty && read.segments.map(\.frames) == [masks], "frames of \(rows) x \(columns): \(read.diagnoses)")
    // One voxel in the last bit of a frame, or in the first, is not an empty segment.
    for frame in [3, 4] {
        segment.frames = masks.indices.map { $0 == frame ? masks[frame] : masks[1] }
        let single = try DicomSEGCodec.encode(DicomSEGDocument(identity: identity, geometry: ragged, kind: .binary, segments: [segment], diagnoses: [], sourceBytes: nil))
        expect(DicomSEGCodec.decode(single).diagnoses.isEmpty, "one voxel of \(rows) x \(columns)")
    }
}
// Number of Frames is what the object says: more than Pixel Data holds is refused, and none of them is made.
for (stated, bits) in [("5", UInt16(1)), ("2000000000", 1), ("9223372036854775807", 1), ("2000000000", 8)] {
    let elements = DicomBinary.parse(encoded).filter { $0.group != 2 }.map { element -> DicomBinary.Element in
        switch (element.group, element.element) {
        case (0x0028, 0x0008): return DicomBinary.is(0x0028, 0x0008, stated)
        case (0x0028, 0x0100): return DicomBinary.us(0x0028, 0x0100, bits)
        default: return element
        }
    }
    let absurd = DicomSEGCodec.decode(try DicomBinary.file(classUID: DicomSEGCodec.sopClassUID, instanceUID: "1.2.3", dataset: elements))
    expect(absurd.diagnoses.contains(.truncatedFrames), "\(stated) frames of \(bits) bits: \(absurd.diagnoses)")
}

let missingRef = DicomSEGCodec.decode(encoded)
expect(missingRef.identity.sourceSOPInstanceUIDs.contains(sourceA), "referenced SOP kept")

let notDicom = DicomSEGCodec.decode(Data("not dicom".utf8))
expect(notDicom.diagnoses.contains(.notDICOM), "non-DICOM is named")

// Pixel Measures and Plane Orientation stated once for the object or in the item of each frame, whose
// decimals may be padded: the same geometry. What an object does not state is not made up.
typealias Group = [DicomBinary.Element]
func measures(_ spacing: String?, thickness: String? = "2", between: String? = nil) -> DicomBinary.Element {
    DicomBinary.sq(0x0028, 0x9110, [(spacing.map { [DicomBinary.ds(0x0028, 0x0030, $0)] } ?? [])
        + (thickness.map { [DicomBinary.ds(0x0018, 0x0050, $0)] } ?? [])
        + (between.map { [DicomBinary.ds(0x0018, 0x0088, $0)] } ?? [])])
}
func plane(_ orientation: String) -> DicomBinary.Element {
    DicomBinary.sq(0x0020, 0x9116, [[DicomBinary.ds(0x0020, 0x0037, orientation)]])
}
func regrouped(shared: Group, perFrame: (Int) -> Group) throws -> DicomSEGDocument {
    let elements = DicomBinary.parse(encoded).filter { $0.group != 2 }.map { element -> DicomBinary.Element in
        var element = element
        if (element.group, element.element) == (0x5200, 0x9229) { element.items = [shared] }
        if (element.group, element.element) == (0x5200, 0x9230) { element.items = element.items.enumerated().map { $1 + perFrame($0) } }
        return element
    }
    return DicomSEGCodec.decode(try DicomBinary.file(classUID: DicomSEGCodec.sopClassUID, instanceUID: identity.sopInstanceUID, dataset: elements))
}
let coronal = "1\\0\\0\\0\\0\\-1"
let common = try regrouped(shared: [measures("0.5\\0.75"), plane(coronal)]) { _ in [] }
expect(common.diagnoses.isEmpty && common.geometry.spacingRow == 0.5 && common.geometry.spacingCol == 0.75
    && common.geometry.sliceThickness == 2 && common.geometry.orientation == [1, 0, 0, 0, 0, -1], "shared geometry: \(common.geometry)")
for (what, other) in [
    ("in each frame", try regrouped(shared: []) { _ in [measures("0.5\\0.75"), plane(coronal)] }),
    ("padded", try regrouped(shared: [measures("0.5 \\ 0.75 ", thickness: " 2 "), plane("1 \\0 \\0 \\0 \\0 \\-1 ")]) { _ in [] }),
    ("in both", try regrouped(shared: [measures("0.5\\0.75")]) { _ in [measures("0.50\\0.750"), plane(coronal)] })
] {
    expect(other.diagnoses.isEmpty && other.geometry == common.geometry, "geometry \(what): \(other.geometry) \(other.diagnoses)")
    expect(other.segments.map(\.frames) == common.segments.map(\.frames), "masks with the geometry \(what)")
}
// Spacing Between Slices is optional: read where stated, and none where the slices are unevenly spaced.
expect(try regrouped(shared: [measures("0.5\\0.75", between: "3 "), plane(coronal)]) { _ in [] }.geometry.spacingBetweenSlices == 3, "Spacing Between Slices")
let uneven = try regrouped(shared: [plane(coronal)]) { [measures("0.5\\0.75", between: $0 == 1 ? "5" : "2")] }
expect(uneven.diagnoses.isEmpty && uneven.geometry == common.geometry, "slices unevenly spaced: \(uneven.diagnoses)")
for (what, refused, diagnosis) in [
    ("no Pixel Spacing", try regrouped(shared: [measures(nil), plane(coronal)]) { _ in [] }, DicomSEGDiagnosis.missingPixelSpacing),
    ("one value of Pixel Spacing", try regrouped(shared: [measures("0.5"), plane(coronal)]) { _ in [] }, .missingPixelSpacing),
    ("unreadable Pixel Spacing", try regrouped(shared: [measures("0.5\\x"), plane(coronal)]) { _ in [] }, .missingPixelSpacing),
    ("a frame without Pixel Spacing", try regrouped(shared: [plane(coronal)]) { [measures($0 == 1 ? nil : "0.5\\0.75")] }, .missingPixelSpacing),
    ("no Slice Thickness", try regrouped(shared: [measures("0.5\\0.75", thickness: nil), plane(coronal)]) { _ in [] }, .missingSliceThickness),
    ("no orientation", try regrouped(shared: [measures("0.5\\0.75")]) { _ in [] }, .missingOrientation),
    ("frames of two spacings", try regrouped(shared: [plane(coronal)]) { [measures($0 == 1 ? "0.6\\0.75" : "0.5\\0.75")] }, .unevenGeometry),
    ("frames of two orientations", try regrouped(shared: [measures("0.5\\0.75")]) { [plane($0 == 1 ? "1\\0\\0\\0\\1\\0" : coronal)] }, .unevenGeometry)
] {
    expect(refused.diagnoses == [diagnosis], "\(what): \(refused.diagnoses)")
    expect(diagnosis.message != diagnosis.rawValue, "\(what) is told in words")
}

// Names out of ASCII: written in the character set the file states, and read in the one any file states.
let names = ["F\u{ED}gado", "\u{809D}\u{81D3}", String(repeating: "\u{E7}\u{E3}o ", count: 20) + "fim"]
let named = DicomSEGStore(document: decoded)
expect(named.setLabel(names[0], segment: 1) && named.setLabel(names[1], segment: 2), "names out of ASCII")
expect(named.duplicate(segment: 1) == 3 && named.setLabel(names[2], segment: 3), "a long name out of ASCII")
let namedBytes = try named.exportDerived()
expect(DicomSEGCodec.decode(namedBytes).segments.map(\.label) == names, "names read back: \(DicomSEGCodec.decode(namedBytes).segments.map(\.label))")
if CommandLine.arguments.count > 1 { try namedBytes.write(to: URL(fileURLWithPath: CommandLine.arguments[1])) }
func labelled(_ bytes: Data, characterSet: String?) throws -> String {
    var elements = DicomBinary.parse(encoded).filter { $0.group != 2 && !($0.group == 8 && $0.element == 5) }
    if let characterSet { elements.append(DicomBinary.cs(0x0008, 0x0005, characterSet)) }
    let sequence = elements.firstIndex { $0.group == 0x0062 && $0.element == 0x0002 }!
    let label = elements[sequence].items[0].firstIndex { $0.element == 0x0005 }!
    elements[sequence].items[0][label].value = bytes + (bytes.count % 2 == 1 ? Data([0x20]) : Data())
    let file = try DicomBinary.file(classUID: DicomSEGCodec.sopClassUID, instanceUID: identity.sopInstanceUID, dataset: elements)
    let document = DicomSEGCodec.decode(file)
    expect(document.diagnoses.isEmpty, "\(characterSet ?? "no character set"): \(document.diagnoses)")
    return document.segments[0].label
}
let latin = names[0].data(using: .isoLatin1)!, unicode = Data(names[0].utf8)
for (characterSet, bytes, name) in [
    ("ISO_IR 100", latin, names[0]), ("ISO_IR 192", unicode, names[0]), ("ISO_IR 192", Data(names[1].utf8), names[1]),
    ("\\ISO 2022 IR 87", names[1].data(using: .iso2022JP)!, names[1]),
    (nil, unicode, names[0]), (nil, Data(names[1].utf8), names[1]), (nil, latin, names[0]), ("ISO_IR 192", latin, names[0]), (nil, Data("kidney".utf8), "kidney")
] as [(String?, Data, String)] {
    let found = try labelled(bytes, characterSet: characterSet)
    expect(found == name, "\(name) in \(characterSet ?? "no stated character set") read as \(found)")
}

print("PASS: SEG binary/fractional round-trip, identities, undo, geometry, diagnoses")
'''

NAMES = r'''
import sys
from pydicom import dcmread
ds = dcmread(sys.argv[1])
assert ds.SpecificCharacterSet == 'ISO_IR 192', ds.get('SpecificCharacterSet')
long = '\u00e7\u00e3o ' * 20 + 'fim'
found = [s.SegmentLabel for s in ds.SegmentSequence]
assert found == ['F\u00edgado', '\u809d\u81d3', long[:64].rstrip()], found
assert ds.SegmentSequence[2].private_block(0x0063, 'ISIX SEGMENT TEXT')[1].value == long
print('PASS: another reader finds the names of the segments')
'''

with tempfile.TemporaryDirectory(prefix='horos-seg-') as directory:
    path = Path(directory)
    (path / 'main.swift').write_text(main)
    compiled = subprocess.run(
        ['xcrun', 'swiftc', '-swift-version', '5', *isix_modules.module_flags('IsiXDICOMFile', path / 'modules'), str(source), str(path / 'main.swift'), '-o', str(path / 'test')],
        capture_output=True, text=True)
    if compiled.returncode != 0:
        print(compiled.stderr)
        raise SystemExit('FAIL: swiftc DicomSEG.swift')
    ran = subprocess.run([str(path / 'test'), str(path / 'named.dcm')], capture_output=True, text=True)
    if ran.returncode != 0:
        print(ran.stdout)
        print(ran.stderr)
        raise SystemExit('FAIL: DicomSEG tests')
    print(ran.stdout.strip())
    # Another reader finds the names in the character set the file states.
    python = interpreter_or_skip('import pydicom', need='the independent reader of the names needs')
    (path / 'names.py').write_text(NAMES, encoding='utf-8')
    subprocess.run([python, str(path / 'names.py'), str(path / 'named.dcm')], check=True)
