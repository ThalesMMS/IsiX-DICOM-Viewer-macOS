#!/usr/bin/env python3
"""A secondary capture stays in the study of the image it is made from, or is
not written: a source that is missing or cut short gives no patient, by the
database image or by its path, and no file of an unknown one is made. Only an
export that names no source takes the header its caller gives.

The viewers name their image by setSource(of:), which fetches the file of a
shared database again when it left the folder of its copies, and an image that
cannot be read is not captured: its picture is a notice."""
import json
import tempfile
from pathlib import Path

from dicom_export_harness import ROOT, build, driver

DRIVER = r'''
import Foundation

func fail(_ message: String) -> Never { print("FAIL: " + message); exit(1) }
let folder = CommandLine.arguments[1]
UserDefaults.standard.set(true, forKey: "useDCMTKForDicomExport")

let sourcePath = folder + "/selected.dcm"
let source = IsiXDCMTKFile()
let study = "1.2.826.0.1.3680043.8.498.100.1"
let series = study + ".1"
let instance = series + ".1"
try source.dataset.putString("1.2.840.10008.5.1.4.1.1.7", forTag: 0x0008_0016)
try source.dataset.putString(instance, forTag: 0x0008_0018)
try source.dataset.putString("QA^GRAPH", forTag: 0x0010_0010)
try source.dataset.putString("GRAPH-QA", forTag: 0x0010_0020)
try source.dataset.putString(study, forTag: 0x0020_000d)
try source.dataset.putString(series, forTag: 0x0020_000e)
try source.write(toPath: sourcePath, transferSyntax: "1.2.840.10008.1.2.1", removingPadding: true)

let exporter = DICOMExport()
let selector = NSSelectorFromString("setSourceDicomImage:")
guard exporter.responds(to: selector) else { fail("source image selector is unavailable") }
typealias Setter = @convention(c) (DICOMExport, Selector, DicomImage?) -> Void
let setImage = unsafeBitCast(exporter.method(for: selector), to: Setter.self)
let image = DicomImage()
image.path = sourcePath
image.frameID = 0
exporter.setSourceFile(folder + "/old.dcm")
setImage(exporter, selector, image)
guard exporter.anatomyFrame == 0 else { fail("the source frame was lost") }
exporter.setSeriesDescription("Synthetic graph")
let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: 36)
defer { pixels.deallocate() }
for i in 0..<36 { pixels[i] = UInt8(i) }
_ = exporter.setPixelData(pixels, samplesPerPixel: 3, bitsPerSample: 8, width: 4, height: 3)
let resultPath = folder + "/graph.dcm"
guard exporter.writeDCMFile(resultPath) != nil else { fail("no capture was written") }
let result = try IsiXDCMTKFile.file(atPath: resultPath)
@MainActor func field(_ tag: UInt32) -> String {
    result.dataset.string(forTag: tag).map { String(cString: $0).trimmingCharacters(in: .whitespaces) } ?? ""
}
guard field(0x0010_0010) == "QA^GRAPH", field(0x0010_0020) == "GRAPH-QA",
      field(0x0020_000d) == study else { fail("patient or study changed") }
guard !field(0x0020_000e).isEmpty, field(0x0020_000e) != series,
      !field(0x0008_0018).isEmpty, field(0x0008_0018) != instance,
      field(0x0008_103e) == "Synthetic graph" else { fail("no distinct graph series and instance") }
guard result.dataset.bytes(forTag: 0x7fe0_0010) == Data(bytes: pixels, count: 36) else {
    fail("the graph pixels changed")
}

let refused = folder + "/lost.dcm"
for path in [folder + "/missing.dcm", folder + "/truncated.dcm", nil] {
    image.path = path
    setImage(exporter, selector, image)
    guard exporter.writeDCMFile(refused) == nil, !FileManager.default.fileExists(atPath: refused)
        else { fail("an unreadable image produced an unrelated study") }
}
// The same by path, as the viewers, the 3D windows and the plugins name it.
let whole = try Data(contentsOf: URL(fileURLWithPath: sourcePath))
let cut = folder + "/cut.dcm"
try whole.prefix(whole.count - 20).write(to: URL(fileURLWithPath: cut))
for path in [folder + "/missing.dcm", folder + "/truncated.dcm", cut] {
    exporter.setSourceFile(path)
    guard exporter.writeDCMFile(refused) == nil, !FileManager.default.fileExists(atPath: refused)
        else { fail("a source by path that cannot be read, \(path), produced a study of an unknown patient") }
}
exporter.setSourceFile(sourcePath)
guard exporter.anatomyFrame == nil, exporter.writeDCMFile(folder + "/by-path.dcm") != nil
    else { fail("selecting a file did not replace the image") }
setImage(exporter, selector, nil)
guard exporter.horos_sourcePath == nil, exporter.writeDCMFile(folder + "/standalone.dcm") != nil
    else { fail("clearing the image did not restore standalone export") }
for path in ["", nil] as [String?] {
    let alone = folder + "/alone.dcm"
    exporter.metaDataDict?["patientsName"] = "Given^Name"
    exporter.setSourceFile(path)
    let written = exporter.writeDCMFile(alone) == nil ? nil : try IsiXDCMTKFile.file(atPath: alone)
    guard let written, let name = written.dataset.string(forTag: 0x0010_0010), String(cString: name) == "Given^Name"
        else { fail("an export without a source does not say what its caller gave") }
}
'''

SOURCES = ROOT / 'Horos/Sources'
for name, needed in [('ViewSecondaryCapture.swift', 'exportDCM?.setSource(of: Self.sourceImage(of: view))'),
                     ('ViewerImageExporter.swift', 'exportDCM?.setSource(of: viewer.horos_fileList('),
                     ('IndexedFileStudy.swift', 'path = image.completePathResolved() ?? known')]:
    assert needed in (SOURCES / name).read_text(), '%s lacks "%s"' % (name, needed)
capture = (SOURCES / 'DicomImage.swift').read_text()
capture = capture[capture.index('func imageAsDICOMScreenCaptureOnMainActor('):]
assert 0 < capture.find('!pix.notAbleToLoadImage') < capture.index('DCMView('), 'the notice of an unreadable image is captured'
assert 'DCMPix(path: self.completePathResolved()' in capture and 'roisImage?.completePathResolved()' in capture, \
    'an image of a shared database, or its ROIs, whose file is not here yet is left out'
assert 'imageAsDICOMScreenCaptureDictionary(exporter) ?? NSDictionary()' in (SOURCES / 'DicomImage.swift').read_text(), \
    'an image that cannot be read raises in the captures of a study, which go in an array'

with tempfile.TemporaryDirectory(prefix='isix-export-source-image-') as folder:
    answers = json.loads((ROOT / 'Horos/Resources/LaterPluginSDKAnswers.json').read_text())
    assert '-setSourceDicomImage:' not in answers['classes']['DICOMExport']['neutral']
    (Path(folder) / 'truncated.dcm').write_bytes(bytes(128) + b'DICM')
    driver(build(Path(folder), DRIVER), folder)
    print('PASS: source image, patient and study, new graph series and pixels, missing and cleared sources')
