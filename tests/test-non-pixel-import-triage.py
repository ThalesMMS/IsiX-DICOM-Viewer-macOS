#!/usr/bin/env python3
"""Objects without a picture pass the incoming gate on their own terms.

The incoming triage refused any DICOM object without Rows/Columns as an image
"0 by 0 which the thumbnail stack cannot load" — Structured Reports excepted —
so a valid encapsulated PDF, presentation state, RT structure set or waveform
went to NOT READABLE instead of the database, while the DICOM reader itself
accepts them. Compiles the real triage with synthetic explicit-VR files built
in memory: an encapsulated PDF and a presentation state are merged, a zero-size
CT is still refused, and an image class without pixel data is still an image
with a problem, not a report. Raw data and the spatial registration family went
to NOT READABLE the same way, on every retrieve of a study that carries them;
they are merged. A segmentation is judged by its frames: a BINARY one, one
bit per pixel, and a label map are merged; one without a size is refused. The
other classes the listener accepts beside the images, spectroscopy and the
private objects of the equipment, are taken from its own list.

The ultrasound gate answers alone for what it applies to, so the same objects
with the modality of an ultrasound exam pass that one too, while a cine it was
made for is still refused.
"""
from pathlib import Path
import subprocess
import tempfile
import isix_modules

root = Path(__file__).resolve().parents[1]
sources = [root / 'Horos/Sources/EnhancedImportTriage.swift', root / 'Horos/Sources/DICOMTriageMetadata.swift',
           root / 'Horos/Sources/WrappedImageFragments.swift', root / 'Horos/Sources/IVUSImportTriage.swift']
failures = []

DRIVER = r'''
import Foundation
import IsiXDatabase
import IsiXDICOMFile
func expect(_ ok: Bool, _ reason: String) { if !ok { print("FAIL: " + reason); exit(1) } }

func element(_ group: UInt16, _ element: UInt16, _ vr: String, _ value: Data) -> Data {
    var out = Data()
    func le16(_ v: UInt16) { out.append(UInt8(v & 0xff)); out.append(UInt8(v >> 8)) }
    func le32(_ v: UInt32) { for i in 0..<4 { out.append(UInt8((v >> (8 * UInt32(i))) & 0xff)) } }
    var padded = value
    if padded.count % 2 == 1 { padded.append(vr == "UI" ? 0 : 0x20) }
    le16(group); le16(element); out.append(contentsOf: vr.utf8)
    if ["OB", "OW", "SQ", "UN", "UT"].contains(vr) { le16(0); le32(UInt32(padded.count)) } else { le16(UInt16(padded.count)) }
    out.append(padded)
    return out
}
func uiElement(_ g: UInt16, _ e: UInt16, _ s: String) -> Data { element(g, e, "UI", Data(s.utf8)) }
func usElement(_ g: UInt16, _ e: UInt16, _ v: UInt16) -> Data { element(g, e, "US", Data([UInt8(v & 0xff), UInt8(v >> 8)])) }
func file(_ dataset: Data) -> Data {
    var out = Data(count: 128); out.append(contentsOf: "DICM".utf8)
    out.append(uiElement(0x0002, 0x0010, "1.2.840.10008.1.2.1"))
    out.append(dataset)
    return out
}
let directory = FileManager.default.temporaryDirectory.appendingPathComponent("triage-" + UUID().uuidString)
try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }
func write(_ name: String, _ data: Data) -> String { let p = directory.appendingPathComponent(name).path; try! data.write(to: URL(fileURLWithPath: p)); return p }

let pdfBytes = Data("%PDF-1.4 synthetic".utf8)
let pdf = write("pdf.dcm", file(uiElement(0x0008, 0x0016, "1.2.840.10008.5.1.4.1.1.104.1") + element(0x0042, 0x0011, "OB", pdfBytes)))
let pdfAssessment = EnhancedImportTriage.assessPath(pdf)
// The incoming scan shares one open file and its metadata between triages.
let shared = DICOMTriageFile(path: pdf)
expect(shared.parsed != nil && !shared.isDeflated, "the shared file is parsed")
expect(EnhancedImportTriage.assess(shared).mayMergeIntoIncoming == pdfAssessment.mayMergeIntoIncoming, "the shared file assesses as the path does")
expect(EnhancedImportTriage.isDeflatedDICOM(atPath: pdf) == shared.isDeflated, "the deflate check reads as the path does")
expect(pdfAssessment.detectedDICOM, "the encapsulated PDF is DICOM")
expect(pdfAssessment.mayMergeIntoIncoming, "an encapsulated PDF is merged into incoming: \(pdfAssessment.recordedError ?? "")")
expect(pdfAssessment.thumbnailCompatible, "an encapsulated PDF does not claim a broken thumbnail")

let pr = write("pr.dcm", file(uiElement(0x0008, 0x0016, "1.2.840.10008.5.1.4.1.1.11.1")))
expect(EnhancedImportTriage.assessPath(pr).mayMergeIntoIncoming, "a presentation state is merged")

let sr = write("sr.dcm", file(uiElement(0x0008, 0x0016, "1.2.840.10008.5.1.4.1.1.88.11")))
expect(EnhancedImportTriage.assessPath(sr).mayMergeIntoIncoming, "a structured report is still merged")

let zeroCT = write("ct0.dcm", file(uiElement(0x0008, 0x0016, "1.2.840.10008.5.1.4.1.1.2") + usElement(0x0028, 0x0010, 0) + usElement(0x0028, 0x0011, 0) + usElement(0x0028, 0x0100, 16)))
let zero = EnhancedImportTriage.assessPath(zeroCT)
expect(!zero.mayMergeIntoIncoming, "a zero-size CT is still refused")
expect(zero.recordedError?.contains("0 by 0") == true, "the refusal still says why: \(zero.recordedError ?? "")")

let noPixelCT = write("ct-nopix.dcm", file(uiElement(0x0008, 0x0016, "1.2.840.10008.5.1.4.1.1.2") + usElement(0x0028, 0x0010, 8) + usElement(0x0028, 0x0011, 8) + usElement(0x0028, 0x0100, 16)))
let noPixel = EnhancedImportTriage.assessPath(noPixelCT)
expect(noPixel.mayMergeIntoIncoming && noPixel.recordedError == "carries no Pixel Data element", "an image class without pixels is kept with its problem recorded: \(noPixel.recordedError ?? "")")

let pdfWithPixels = write("pdf-pix.dcm", file(uiElement(0x0008, 0x0016, "1.2.840.10008.5.1.4.1.1.104.1") + usElement(0x0028, 0x0010, 0) + usElement(0x0028, 0x0011, 0) + element(0x7fe0, 0x0010, "OB", Data([1, 2]))))
expect(!EnhancedImportTriage.assessPath(pdfWithPixels).mayMergeIntoIncoming, "a PDF class that claims pixel data of size 0 by 0 is judged as an image")
// Raw data and the spatial registration family, without pixel data, are kept.
for (name, uid) in [("raw", "1.2.840.10008.5.1.4.1.1.66"), ("registration", "1.2.840.10008.5.1.4.1.1.66.1"),
                    ("fiducials", "1.2.840.10008.5.1.4.1.1.66.2"), ("deformable", "1.2.840.10008.5.1.4.1.1.66.3")] {
    let path = write(name + ".dcm", file(uiElement(0x0008, 0x0016, uid) + element(0x0008, 0x103e, "LO", Data("Bodyruler".utf8))))
    let assessment = EnhancedImportTriage.assessPath(path)
    expect(assessment.mayMergeIntoIncoming && assessment.recordedError == nil,
           "a \(name) object without pixel data is merged: \(assessment.recordedError ?? "")")
}
// Every class the listener accepts beside the images, by its own list; the
// object of a vendor root, and a spectroscopy that states its matrix.
let matrix = usElement(0x0028, 0x0010, 16) + usElement(0x0028, 0x0011, 16)
for uid in DICOMSOPClass.supportedPrivateClasses() + ["1.3.46.670589.11.0.0.12.4"] {
    for (name, rest) in [("", Data()), (" with a matrix", matrix)] {
        let path = write("kept.dcm", file(uiElement(0x0008, 0x0016, uid) + rest))
        let assessment = EnhancedImportTriage.assessPath(path)
        expect(assessment.mayMergeIntoIncoming && assessment.recordedError == nil,
               "an object of \(uid)\(name) and no pixel data is refused: \(assessment.recordedError ?? "")")
    }
    let empty = write("kept-pix.dcm", file(uiElement(0x0008, 0x0016, uid) + usElement(0x0028, 0x0010, 0) + usElement(0x0028, 0x0011, 0)
                                           + element(0x7fe0, 0x0010, "OB", Data())))
    expect(!EnhancedImportTriage.assessPath(empty).mayMergeIntoIncoming, "an object of \(uid) that declares empty pixel data is taken")
}
let vendorImage = write("vendor-image.dcm", file(uiElement(0x0008, 0x0016, "1.3.46.670589.11.0.0.12.3")))
expect(!EnhancedImportTriage.assessPath(vendorImage).mayMergeIntoIncoming, "an image class of a vendor root is taken with no size")
// A segmentation is an image, and a raw data object that claims pixel data is judged as one.
let emptySEG = write("seg0.dcm", file(uiElement(0x0008, 0x0016, "1.2.840.10008.5.1.4.1.1.66.4") + usElement(0x0028, 0x0010, 0) + usElement(0x0028, 0x0011, 0)))
expect(!EnhancedImportTriage.assessPath(emptySEG).mayMergeIntoIncoming, "a zero-size segmentation is still refused")
let segPixels = element(0x7fe0, 0x0010, "OB", Data(repeating: 0, count: 8))
for (name, uid, bits) in [("binary", "1.2.840.10008.5.1.4.1.1.66.4", UInt16(1)), ("labelmap", "1.2.840.10008.5.1.4.1.1.66.7", UInt16(8))] {
    let pixels = element(0x7fe0, 0x0010, "OB", Data(repeating: 0, count: 64 * Int(bits) / 8))
    let path = write("seg-\(name).dcm", file(uiElement(0x0008, 0x0016, uid) + usElement(0x0028, 0x0010, 8) + usElement(0x0028, 0x0011, 8)
                                            + usElement(0x0028, 0x0100, bits) + pixels))
    let assessment = EnhancedImportTriage.assessPath(path)
    expect(assessment.mayMergeIntoIncoming && assessment.recordedError == nil,
           "a \(name) segmentation is merged: \(assessment.recordedError ?? "")")
}
let oneBitCT = write("ct-1bit.dcm", file(uiElement(0x0008, 0x0016, "1.2.840.10008.5.1.4.1.1.2") + usElement(0x0028, 0x0010, 8) + usElement(0x0028, 0x0011, 8) + usElement(0x0028, 0x0100, 1) + segPixels))
expect(!EnhancedImportTriage.assessPath(oneBitCT).mayMergeIntoIncoming, "a 1-bit CT is still refused")
// A grey and native image of one bit per pixel, a scanned document, is drawn: its
// frames are packed without padding. Compressed or in colour, it is not.
func document(_ name: String, _ photometric: String, frames: Int = 1, samples: UInt16 = 1, _ pixels: Data) -> EnhancedImportAssessment {
    let path = write(name + ".dcm", file(uiElement(0x0008, 0x0016, "1.2.840.10008.5.1.4.1.1.7.1") + usElement(0x0028, 0x0002, samples)
        + element(0x0028, 0x0004, "CS", Data(photometric.utf8)) + element(0x0028, 0x0008, "IS", Data(String(frames).utf8))
        + usElement(0x0028, 0x0010, 3) + usElement(0x0028, 0x0011, 5) + usElement(0x0028, 0x0100, 1) + pixels))
    let ivus = IVUSImportTriage.assessPath(path)
    expect(!ivus.appliesToFile, "a scanned document is judged as an ultrasound image")
    return EnhancedImportTriage.assessPath(path)
}
func bytes(_ count: Int) -> Data { element(0x7fe0, 0x0010, "OB", Data(repeating: 0x55, count: count)) }
for photometric in ["MONOCHROME1", "MONOCHROME2"] {
    let whole = document("1bit", photometric, frames: 3, bytes(6)), cut = document("1bit-cut", photometric, frames: 3, bytes(4))
    expect(whole.mayMergeIntoIncoming && whole.recordedError == nil && whole.expectedPixelBytes == 6,
           "a 1-bit \(photometric) image is refused: \(whole.recordedError ?? "")")
    expect(cut.mayMergeIntoIncoming && cut.recordedError == "Pixel Data is 4 bytes where 6 are needed",
           "a short 1-bit image is not named: \(cut.recordedError ?? "")")
}
expect(!document("1bit-rgb", "RGB", samples: 3, bytes(6)).mayMergeIntoIncoming, "a 1-bit colour image is taken")
var fragments = Data([0xe0, 0x7f, 0x10, 0x00]) + Data("OB".utf8) + Data([0, 0, 0xff, 0xff, 0xff, 0xff])
fragments += Data([0xfe, 0xff, 0x00, 0xe0, 0, 0, 0, 0, 0xfe, 0xff, 0x00, 0xe0, 2, 0, 0, 0, 1, 2, 0xfe, 0xff, 0xdd, 0xe0, 0, 0, 0, 0])
expect(!document("1bit-coded", "MONOCHROME2", fragments).mayMergeIntoIncoming, "a compressed 1-bit image is taken")
let rawWithPixels = write("raw-pix.dcm", file(uiElement(0x0008, 0x0016, "1.2.840.10008.5.1.4.1.1.66") + usElement(0x0028, 0x0010, 0) + usElement(0x0028, 0x0011, 0) + element(0x7fe0, 0x0010, "OB", Data([1, 2]))))
expect(!EnhancedImportTriage.assessPath(rawWithPixels).mayMergeIntoIncoming, "a raw data object that claims pixel data of size 0 by 0 is judged as an image")

// What the incoming scan does with a file: both gates, and the rule that joins them.
func refusal(_ path: String) -> String? {
    let file = DICOMTriageFile(path: path)
    let stack = EnhancedImportTriage.assess(file), ivus = IVUSImportTriage.assess(file)
    return IncomingScanRules.triageRefusal(stackMayMerge: stack.mayMergeIntoIncoming, stackError: stack.recordedError,
                                           ivusApplies: ivus.appliesToFile, ivusMayMerge: ivus.mayMergeIntoIncoming, ivusError: ivus.recordedError)
}
func size(_ rows: UInt16, _ columns: UInt16, _ bits: UInt16 = 8) -> Data {
    usElement(0x0028, 0x0010, rows) + usElement(0x0028, 0x0011, columns) + usElement(0x0028, 0x0100, bits)
}
let pixels64 = element(0x7fe0, 0x0010, "OB", Data(repeating: 0, count: 64))
for modality in ["US", "IVUS", "OT"] {
    func object(_ name: String, _ uid: String, _ rest: Data = Data()) -> String {
        write("\(modality)-\(name).dcm", file(uiElement(0x0008, 0x0016, uid) + element(0x0008, 0x0060, "CS", Data(modality.utf8)) + rest))
    }
    for (name, uid) in [("pdf", "1.2.840.10008.5.1.4.1.1.104.1"), ("raw", "1.2.840.10008.5.1.4.1.1.66"),
                        ("sr", "1.2.840.10008.5.1.4.1.1.88.33"), ("gsps", "1.2.840.10008.5.1.4.1.1.11.1")] {
        let path = object(name, uid)
        expect(refusal(path) == nil, "a \(name) of modality \(modality) is refused: \(refusal(path) ?? "")")
        // The viewer and the thumbnail ask this gate alone.
        let ivus = IVUSImportTriage.assessPath(path)
        expect(!ivus.appliesToFile && ivus.recordedError == nil, "a \(name) of modality \(modality) is judged as an ultrasound image")
    }
    expect(refusal(object("raw-pixels", "1.2.840.10008.5.1.4.1.1.66", size(0, 0) + pixels64)) != nil,
           "raw data of modality \(modality) that claims pixel data of size 0 by 0 is taken")
    let cine = "1.2.840.10008.5.1.4.1.1.3.1", palette = element(0x0028, 0x0004, "CS", Data("PALETTE COLOR".utf8))
    expect(refusal(object("cine-zero", cine, size(0, 0) + pixels64)) != nil, "a cine of size zero is taken")
    expect(refusal(object("cine-empty", cine, size(8, 8))) != nil, "a cine without pixel data is taken")
    expect(refusal(object("cine-palette", cine, palette + size(8, 8) + pixels64)) != nil, "a cine whose palette has no table is taken")
    expect(refusal(object("cine", cine, size(8, 8) + pixels64)) == nil, "a sound cine is refused")
}
print("ok: non-pixel storage classes, raw data and spatial registrations included, pass the incoming gate; zero-size images still do not")
'''

with tempfile.TemporaryDirectory() as tmp:
    driver = Path(tmp) / 'main.swift'
    driver.write_text(DRIVER)
    binary = Path(tmp) / 'driver'
    build = subprocess.run(['xcrun', 'swiftc', *isix_modules.module_flags('IsiXDICOMFile', Path(tmp) / 'modules'),
                            *isix_modules.module_flags('IsiXDatabase', Path(tmp) / 'modules')]
                           + [str(s) for s in sources] + [str(driver), '-o', str(binary)], capture_output=True, text=True)
    if build.returncode != 0:
        failures.append('driver did not compile:\n' + build.stderr[-3000:])
    else:
        run = subprocess.run([str(binary)], capture_output=True, text=True)
        if run.returncode != 0:
            failures.append((run.stdout + run.stderr).strip() or 'driver failed without output')
        else:
            print(run.stdout.strip())

if failures:
    for failure in failures:
        print('FAIL:', failure)
    raise SystemExit(1)
