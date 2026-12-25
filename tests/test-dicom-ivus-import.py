#!/usr/bin/env python3
"""Volcano-reported IVUS: detect, diagnose, thumbnail — never blame the vendor.

Upstream horosproject/horos#365 crashed while the first library row built its
series icon (thumbnail → DCMPix loadDICOMWithDCMTK) and then again on every
relaunch. The sample was requested and never published. A file that would crash
the thumbnail stack is refused before it is merged out of INCOMING, and a file
already in the database is given a placeholder icon so the next open does not
retry the crash. The manufacturer is a fact in the header, not a cause.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []

# DicomDatabase is Swift (DicomDatabase.swift and its DicomDatabase+*.swift
# extensions); the assertions read its Swift spelling.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources as dicom_database_sources  # noqa: E402
import isix_modules  # noqa: E402
database = dicom_database_sources.class_text('DicomDatabase')
if 'EnhancedImportTriage.assess(triageFile)' not in database or 'mayMergeIntoIncoming' not in database:
    failures.append('incoming scan no longer asks the Enhanced stack gate')
if 'IVUSImportTriage.assess(triageFile)' not in database or 'appliesToFile' not in database:
    failures.append('incoming scan still merges an IVUS/US object without asking the isolated IVUS gate')

# DicomSeries is Swift; the assertions read its Swift spelling.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources
series = sources.source_text('DicomSeries')
thumb_start = series.find('public func horosThumbnail()')
thumb_end = series.find('func modalities()', thumb_start) if thumb_start >= 0 else -1
if thumb_end < 0 and thumb_start >= 0:
    thumb_end = thumb_start + 12000
thumb = series[thumb_start:thumb_end] if thumb_start >= 0 else ''
if 'IVUSTriageCache.assessment(ofPath:' not in thumb:
    failures.append('DicomSeries thumbnail still opens DCMPix before asking the IVUS gate')
elif 'dcmPix?.checkLoad()' in thumb and thumb.find('IVUSTriageCache.assessment(ofPath:') > thumb.find('dcmPix?.checkLoad()'):
    failures.append('DicomSeries thumbnail still calls CheckLoad before the IVUS gate')

pix = sources.class_text('DCMPix')
load = pix[pix.find('final func loadDICOM() -> Bool {'):pix.find('final func loadDICOM() -> Bool {') + 2200]
if 'IVUSTriageCache.assessment(ofPath:' not in load:
    failures.append('loadDICOMWithDCMTK still decodes an unloadable IVUS before the isolated gate')
# The thumbnail is in DCMPix+Display.swift once it left DCMPix.m.
display = root / 'Horos/Sources/DCMPix+Display.swift'
display = display.read_text(encoding='utf-8') if display.is_file() else ''
if '- (NSImage*) generateThumbnailImageWithWW:' in pix:
    thumb_fn = pix[pix.find('- (NSImage*) generateThumbnailImageWithWW:'):pix.find('- (NSImage*) generateThumbnailImageWithWW:') + 900]
else:
    thumb_fn = display[display.find('func generateThumbnailImage(withWW'):display.find('func generateThumbnailImage(withWW') + 900]
if 'generateThumbnailImageWithWW' not in pix and 'func generateThumbnailImage(withWW' not in display:
    failures.append('generateThumbnailImageWithWW is gone')
elif 'width < 1' not in thumb_fn and 'width <= 0' not in thumb_fn:
    failures.append('thumbnail generation still divides a zero-size frame into PREVIEWSIZE')

if 'EnhancedImportTriage.swift' not in (root / 'Horos.xcodeproj/project.pbxproj').read_text():
    failures.append('EnhancedImportTriage.swift was removed from the Xcode project')
if 'GSPSDocument.swift' not in (root / 'Horos.xcodeproj/project.pbxproj').read_text():
    failures.append('GSPSDocument.swift was removed from the Xcode project')

source = root / 'Horos/Sources/IVUSImportTriage.swift'
if not source.is_file():
    failures.append('IVUSImportTriage.swift is missing')
    for failure in failures:
        print('FAIL: %s' % failure)
    sys.exit(1)

project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
if 'IVUSImportTriage.swift' not in project:
    failures.append('IVUSImportTriage.swift is not in the Xcode project')

generator = root / 'tools/generate-ivus-fixture.py'
if not generator.is_file():
    failures.append('the IVUS fixture generator is missing')


main = r'''
import Foundation
import Synchronization

let root = URL(fileURLWithPath: CommandLine.arguments[1])
func path(_ name: String) -> String { root.appendingPathComponent(name).path }

var failures = 0
func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("FAIL \(message)\n", stderr)
        failures += 1
    }
}

let compatible = IVUSImportTriage.assessPath(path("compatible.dcm"))
check(IVUSImportTriage.detectDICOM(atPath: path("compatible.dcm")), "detection missed a DICOM preamble")
check(compatible.detectedDICOM, "assessment did not mark the IVUS cine as DICOM")
check(compatible.appliesToFile, "Ultrasound Multi-frame was not treated as IVUS-shaped")
check(compatible.rows == 32 && compatible.columns == 32, "rows/columns \(compatible.rows)x\(compatible.columns)")
check(compatible.frames == 4, "frames \(compatible.frames)")
check(compatible.bitsAllocated == 8, "bits \(compatible.bitsAllocated)")
check(compatible.hasUltrasoundRegions, "Sequence of Ultrasound Regions was not read")
check(compatible.hasIVUSAcquisition, "IVUS Acquisition was not read")
check(abs(compatible.physicalDeltaX - 0.002) < 0.000001, "physical delta X \(compatible.physicalDeltaX)")
check(abs(compatible.physicalDeltaY - 0.002) < 0.000001, "physical delta Y \(compatible.physicalDeltaY)")
check(compatible.pixelDataBytes == 32 * 32 * 4, "pixel bytes \(compatible.pixelDataBytes)")
check(compatible.thumbnailCompatible, "a complete IVUS cine was refused a thumbnail")
check(compatible.mayMergeIntoIncoming, "a complete IVUS cine was kept out of incoming")
check(compatible.recordedError == nil || compatible.recordedError!.isEmpty, "a valid file recorded \(compatible.recordedError ?? "")")
check(compatible.manufacturer == "Synthetic Imaging", "manufacturer should be recorded as metadata, got \(compatible.manufacturer ?? "nil")")
check(!(compatible.recordedError ?? "").localizedCaseInsensitiveContains("volcano"), "a valid file blamed Volcano")

let volcano = IVUSImportTriage.assessPath(path("volcano-shaped.dcm"))
check(volcano.mayMergeIntoIncoming, "a Volcano-shaped but valid IVUS cine was blocked")
check(volcano.thumbnailCompatible, "a Volcano-shaped but valid IVUS cine was refused a thumbnail")
check(volcano.manufacturer == "Volcano Corporation", "Volcano manufacturer was dropped")
check(volcano.hasIVUSAcquisition, "Volcano-shaped fixture lost IVUS Acquisition")
check(!(volcano.incompatibilityReasons.joined()).localizedCaseInsensitiveContains("volcano"),
      "incompatibility blamed the manufacturer")

let zero = IVUSImportTriage.assessPath(path("zero-rows.dcm"))
check(zero.detectedDICOM && zero.appliesToFile, "a zero-row IVUS was not detected")
check(!zero.thumbnailCompatible, "zero rows were called thumbnail-safe")
check(!zero.mayMergeIntoIncoming, "a zero-row IVUS was merged into incoming")
check((zero.recordedError ?? "").contains("row") || (zero.recordedError ?? "").contains("size"),
      "zero-row error was vague: \(zero.recordedError ?? "nil")")
check(!(zero.recordedError ?? "").localizedCaseInsensitiveContains("volcano"),
      "zero-row error named the manufacturer")

// Replace US counts in a copy with UL values. Multiplying two maximum UL
// dimensions would overflow Int even with one byte per pixel.
let invalidCounts: [(String, [UInt8], UInt32, String)] = [
    ("oversized-dimensions", [0x10, 0x11], .max, "size"),
    ("oversized-samples", [0x02], .max, "SamplesPerPixel"),
    ("zero-samples", [0x02], 0, "SamplesPerPixel"),
]
for (name, elements, value, reason) in invalidCounts {
    var bytes = try Data(contentsOf: root.appendingPathComponent("compatible.dcm"))
    for element in elements {
        let tag = Data([0x28, 0, element, 0])
        let original = tag + Data("US".utf8) + Data([2, 0, element == 2 ? 1 : 32, 0])
        guard let range = bytes.range(of: original) else { fatalError("missing source tag for \(name)") }
        let encoded = withUnsafeBytes(of: value.littleEndian) { Data($0) }
        bytes.replaceSubrange(range, with: tag + Data("UL".utf8) + Data([4, 0]) + encoded)
    }
    let url = root.appendingPathComponent(name + ".dcm")
    try bytes.write(to: url)
    let result = IVUSImportTriage.assessPath(url.path)
    check(result.appliesToFile && !result.thumbnailCompatible && !result.mayMergeIntoIncoming,
          "\(name) was not refused by the IVUS gate")
    check(result.recordedError?.contains(reason) == true, "unexpected reason for \(name)")
}

let empty = IVUSImportTriage.assessPath(path("empty-pixels.dcm"))
check(empty.detectedDICOM && empty.appliesToFile, "empty-pixel IVUS was not read")
check(!empty.mayMergeIntoIncoming, "an IVUS without Pixel Data was merged into incoming")
check(empty.recordedError != nil && !(empty.recordedError!.isEmpty),
      "missing Pixel Data produced no specific error")
check(!(empty.recordedError ?? "").localizedCaseInsensitiveContains("volcano"),
      "missing pixels were blamed on the manufacturer")

let palette = IVUSImportTriage.assessPath(path("palette-without-lut.dcm"))
check(palette.detectedDICOM && palette.appliesToFile, "palette IVUS was not read")
check(!palette.hasPaletteLUT, "a file without LUT descriptors was said to have a palette")
check(!palette.thumbnailCompatible && !palette.mayMergeIntoIncoming,
      "PALETTE COLOR without a LUT was allowed into incoming")
check((palette.recordedError ?? "").localizedCaseInsensitiveContains("palette"),
      "palette error was vague: \(palette.recordedError ?? "nil")")

let implicit = IVUSImportTriage.assessPath(path("implicit-le.dcm"))
check(implicit.detectedDICOM && implicit.appliesToFile, "Implicit VR IVUS was not read")
check(implicit.rows == 16 && implicit.columns == 16, "implicit rows/columns \(implicit.rows)x\(implicit.columns)")
check(implicit.hasUltrasoundRegions && implicit.hasIVUSAcquisition, "implicit IVUS lost regions or acquisition")
check(implicit.mayMergeIntoIncoming && implicit.thumbnailCompatible,
      "a complete Implicit VR IVUS was kept out of incoming")
check(implicit.transferSyntaxUID == "1.2.840.10008.1.2",
      "implicit transfer syntax \(implicit.transferSyntaxUID ?? "nil")")

let ct = IVUSImportTriage.assessPath(path("ct-control.dcm"))
check(ct.detectedDICOM, "CT control was not recognised as DICOM")
check(!ct.appliesToFile, "a CT object was treated as IVUS-shaped")
check(ct.mayMergeIntoIncoming, "the IVUS gate blocked a CT that it does not apply to")

check(!IVUSImportTriage.detectDICOM(atPath: path("not-dicom.bin")), "a text file was called DICOM")
let noise = IVUSImportTriage.assessPath(path("not-dicom.bin"))
check(!noise.detectedDICOM && !noise.appliesToFile && !noise.mayMergeIntoIncoming,
      "noise was allowed into incoming")
let shortFile = DICOMTriageFile(path: path("not-dicom.bin"))
check(shortFile.parsed == nil && !shortFile.readFailed, "ordinary short input was treated as an I/O failure")
check(DICOMTriageFile(path: path("missing.dcm")).readFailed, "an open failure was treated as a format error")

// The same file is checked for deflate before the thumbnail gate sees it.
// Remove its backing bytes between the two reads, without a timing race.
let changing = path("truncated-in-place.dcm")
try FileManager.default.copyItem(atPath: path("compatible.dcm"), toPath: changing)
let writer = try FileHandle(forWritingTo: URL(fileURLWithPath: changing))
try writer.truncate(atOffset: 16 * 1024 * 1024)
let shared = DICOMTriageFile(path: changing)
let nextWindow = DICOMTriageFile(path: changing)
check(shared.transferSyntax == compatible.transferSyntaxUID && shared.transferSyntax != nil,
      "the transfer syntax was unavailable before truncation")
check(nextWindow.transferSyntax == shared.transferSyntax, "the second reader missed the transfer syntax")
try writer.truncate(atOffset: 0)
try writer.close()
let unavailable = try? nextWindow.reader?.bytes(at: 8192, count: 8)
check(unavailable == nil && nextWindow.readFailed, "short read passed beyond the truncated file")
check(!IVUSImportTriage.assess(shared).thumbnailCompatible && shared.readFailed,
      "the first window hid a truncation and the file kept its thumbnail")
check(!IVUSImportTriage.detectDICOM(atPath: changing), "a missing preamble was accepted")
check(!IVUSImportTriage.assessPath(changing).mayMergeIntoIncoming, "an empty file passed on retry")

// The frames of a file being loaded ask the gate one by one, and several at
// once: the header is read once for all of them, and again for another file
// under the same path.
let frames = path("frames.dcm")
try FileManager.default.copyItem(atPath: path("compatible.dcm"), toPath: frames)
let reads = Atomic<Int>(0)
func gate(_ path: String) -> IVUSImportAssessment {
    IVUSTriageCache.assessment(ofPath: path) { path in
        reads.wrappingAdd(1, ordering: .relaxed)
        return DICOMTriageFile(path: path)
    }
}
let differing = Atomic<Int>(0)
DispatchQueue.concurrentPerform(iterations: 200) { _ in
    if gate(frames).sopClassUID != compatible.sopClassUID { differing.wrappingAdd(1, ordering: .relaxed) }
}
check(reads.load(ordering: .relaxed) == 1 && differing.load(ordering: .relaxed) == 0,
      "200 frames of one file read its header \(reads.load(ordering: .relaxed)) times")
let replacement = path("replacement.dcm")
try FileManager.default.copyItem(atPath: path("zero-rows.dcm"), toPath: replacement)
check(rename(replacement, frames) == 0, "the file was not replaced")
check(!gate(frames).thumbnailCompatible && !gate(frames).thumbnailCompatible,
      "the file that replaced another passed on the assessment of the first")
check(gate(frames).recordedError == zero.recordedError, "the refusal lost its reason")
check(reads.load(ordering: .relaxed) == 2, "the replaced file was read \(reads.load(ordering: .relaxed) - 1) times")
let absent = path("absent.dcm")
check(!gate(absent).detectedDICOM, "a file that is not there was assessed as DICOM")
try FileManager.default.copyItem(atPath: path("compatible.dcm"), toPath: absent)
check(gate(absent).thumbnailCompatible, "a file that arrived later kept the refusal of its absence")

if failures > 0 { exit(1) }
print("PASS isolated IVUS detection, region read, thumbnail gate, one read per file loaded and incoming merge")
'''

with tempfile.TemporaryDirectory(prefix='horos-ivus-') as folder:
    work = Path(folder)
    if generator.is_file() and source.is_file():
        built = subprocess.run([sys.executable, str(generator), str(work)],
                               capture_output=True, text=True)
        if built.returncode:
            failures.append('fixture generator failed: %s' % (built.stderr or built.stdout)[-800:])
        else:
            (work / 'main.swift').write_text(main)
            compile_cmd = subprocess.run(
                ['xcrun', 'swiftc', *isix_modules.module_flags('IsiXDICOMFile', work / 'modules'),
                 str(root / 'Horos/Sources/DICOMTriageMetadata.swift'), str(source),
                 str(root / 'Horos/Sources/IVUSTriageCache.swift'), str(root / 'Horos/Sources/FileRevision.swift'), str(work / 'main.swift'), '-o', str(work / 'test')],
                capture_output=True, text=True)
            if compile_cmd.returncode:
                failures.append('IVUSImportTriage.swift does not compile:\n%s'
                                % compile_cmd.stderr[-1500:])
            else:
                ran = subprocess.run([str(work / 'test'), str(work)],
                                     capture_output=True, text=True)
                if ran.returncode:
                    failures.append(ran.stderr.strip() or ran.stdout.strip() or 'triage helper failed')
                else:
                    print(ran.stdout.strip())
    elif not source.is_file():
        print('skipped fixture helper until IVUSImportTriage.swift exists')

for failure in failures:
    print('FAIL: %s' % failure)
sys.exit(1 if failures else 0)
