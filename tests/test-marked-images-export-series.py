#!/usr/bin/env python3
"""ROI and Key Images as a DICOM Series writes a series for each study selected.

The captures of a selection of two studies went each to its own study, with one
Series Instance UID for all and numbers that ran on from one study to the next.

The production captureFiles(of:with:), of BrowserController+DICOMExport.swift,
runs with DICOMExport as the app compiles it (tests/dicom_export_harness.py;
exit 2 without the DCMTK of the Debug build) and with an image that stands in
for the capture of a view: it hands the exporter its file and a picture. The
files written are read again for the study, the series and the image number:

- images of two studies that alternate: a series in each, numbered from 1;
- a selection of one study: one series;
- another export of the same images: other series;
- images whose files are gone: the others are captured, and it is said once.
"""
import re
import tempfile
from pathlib import Path

from dicom_export_harness import build, driver

ROOT = Path(__file__).resolve().parents[1]
source = (ROOT / 'Horos/Sources/BrowserController+DICOMExport.swift').read_text(encoding='utf-8')
start = source.index('    private func captureFiles(')
capture = source[start:source.index('\n    }\n', start) + 7].replace('private func', 'func', 1)
action = source[source.index('    func exportROIAndKeyImagesAsDICOMSeries('):start]
assert re.search(r'captureFiles\(of: .+, with: exporter\)', action), 'the command writes its captures another way'

DRIVER = r'''
import Foundation
import IsiXDatabase

UserDefaults.standard.set(true, forKey: "useDCMTKForDicomExport")
let folder = CommandLine.arguments[1] + "/"
var failed = false
@MainActor func check(_ value: Bool, _ what: String) { if !value { print("FAIL: " + what); failed = true } }

// An image of the index, of the study `studies` has for its file, whose capture is a picture of 4 x 3.
struct StudyRow { let objectID: String }
struct SeriesRow { let study: StudyRow? }
var studies: [String: String] = [:]
var written = 0
extension DicomImage {
    @MainActor var series: SeriesRow? { SeriesRow(study: studies[path ?? ""].map(StudyRow.init)) }
    @MainActor func imageAsDICOMScreenCaptureDictionary(_ exporter: DICOMExport) -> NSDictionary? {
        var pixels = [UInt8](repeating: 7, count: 12)
        exporter.setSourceFile(path)
        written += 1
        let target = folder + "capture\(written).dcm"
        return pixels.withUnsafeMutableBufferPointer { buffer in
            _ = exporter.setPixelData(buffer.baseAddress, samplesPerPixel: 1, bitsPerSample: 8, width: 4, height: 3)
            return exporter.writeDCMFile(target).map { ["file": $0] }
        }
    }
}
@MainActor enum ViewSecondaryCapture {
    static var failures = 0
    static func reportFailure() { failures += 1 }
}
@MainActor struct Command {
CAPTURE
}

@MainActor func text(_ tag: UInt32, of file: IsiXDCMTKFile) -> String { file.dataset.string(forTag: tag).map { String(cString: $0) } ?? "-" }
@MainActor func image(_ number: Int, ofStudy study: String) throws -> DicomImage {
    let path = folder + "\(study)-\(number).dcm"
    let file = IsiXDCMTKFile()
    for (tag, value) in [(0x0008_0016, "1.2.840.10008.5.1.4.1.1.2"), (0x0008_0018, "\(study).1.\(number)"), (0x0008_0060, "CT"),
                         (0x0010_0010, "PATIENT^\(study)"), (0x0010_0020, study), (0x0020_000d, study), (0x0020_000e, "\(study).1")] as [(UInt32, String)] {
        try file.dataset.putString(value, forTag: tag)
    }
    try file.write(toPath: path, transferSyntax: "1.2.840.10008.1.2.1", removingPadding: true)
    studies[path] = study
    let image = DicomImage()
    image.path = path
    return image
}
struct Capture: Equatable { let study, series, number: String }
@MainActor func captures(_ images: [DicomImage], _ exporter: DICOMExport) throws -> [Capture] {
    try Command().captureFiles(of: images, with: exporter).map {
        let file = try IsiXDCMTKFile.file(atPath: $0 as? String ?? "")
        return Capture(study: text(0x0020_000d, of: file), series: text(0x0020_000e, of: file), number: text(0x0020_0013, of: file))
    }
}

let first = try (1...3).map { try image($0, ofStudy: "1.2.3") }, second = try (1...2).map { try image($0, ofStudy: "1.2.4") }
let exporter = DICOMExport()
let both = try captures([first[0], second[0], first[1], second[1], first[2]], exporter)
check(both.map(\.study) == ["1.2.3", "1.2.3", "1.2.3", "1.2.4", "1.2.4"], "the captures are of \(both.map(\.study))")
check(both.map(\.number) == ["1", "2", "3", "1", "2"], "the captures are numbered \(both.map(\.number))")
let series = both.map(\.series)
check(Set(series[..<3]).count == 1 && Set(series[3...]).count == 1 && series[0] != series[3], "the series of two studies are \(series)")

let one = try captures(first, exporter)
check(one.map(\.number) == ["1", "2", "3"] && Set(one.map(\.series)).count == 1, "one study has the captures \(one)")
check(!series.contains(one[0].series), "another export goes into the series of the first")
check(ViewSecondaryCapture.failures == 0, "captures that were written are said to have failed")
for image in first[..<2] { try FileManager.default.removeItem(atPath: image.path ?? "") }
let left = try captures(first, exporter)
check(left.map(\.study) == ["1.2.3"], "with one file left of three the captures are \(left)")
check(ViewSecondaryCapture.failures == 1, "the images that cannot be read are said \(ViewSecondaryCapture.failures) times")
exit(failed ? 1 : 0)
'''.replace('CAPTURE\n', capture)

with tempfile.TemporaryDirectory(prefix='isix-marked-export-') as folder:
    driver(build(Path(folder), DRIVER), folder)
    print('PASS: the captures of the marked images are a series in each study, numbered from 1')
