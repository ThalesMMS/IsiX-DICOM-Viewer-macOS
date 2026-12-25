#!/usr/bin/env python3
"""A DICOM series exported from the 2D viewer stops at the first file it cannot write.

endDICOMSheet and exportAllImages of ViewerImageExporter.swift are compiled as
they stand, with the part of writeDICOM that answers a failed write, the batch
of the module (SeriesExportBatch) and its question, over doubles of the viewer,
its sheet, the alerts and the import. The writer fails at the third image, as on
a full disk.

- In a range, the ROIs and key images, a 4D series and "all images", the export
  stops there: one alert says how many images were written and how many the
  series was to have. Each image after it used to raise an alert of its own.
- The files written are imported only when the user asks for it; discarded, they
  are deleted. The incomplete series used to be imported without a word.
- The current image, and a call from outside the exports, keep their own alert.
- An image that gives no picture does not stop the series: it is told at the end.
"""
import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/ViewerImageExporter.swift').read_text(encoding='utf-8')


def block(signature, end='\n    }\n'):
    a = source.index(signature)
    return source[a:source.index(end, a) + len(end)]


failure = source[source.index('            if f == nil, let series = Self.series {'):]
failure = failure[:failure.index('\n            }\n') + len('\n            }\n')]
members = ''.join(line + '\n' for line in source.splitlines() if line.startswith(('    private static var captureFailure', '    private static var series:'))) \
    + ''.join(block(signature) for signature in (
        '    private func reportCaptureFailure()', '    private static func writtenFile(', '    private func filesToImport(of ',
        '    func exportAllImages(', '    func endDICOMSheet('))
question = (root / 'Horos/Sources/SeriesExportBatch+Import.swift').read_text(encoding='utf-8').replace('import IsiXDICOMFile\n', '')

PROGRAM = r'''
import AppKit

var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }

let HorosAlertDefaultResponse = 1
@MainActor enum Log {
    static var alerts: [String] = [], imports = false, writes = 0, failsAt = 0, blankAt = 0, waitsOpen = 0
    static var imported: [String]?
    static var folder = ""
}
enum HorosAlertPanel {
    @MainActor @discardableResult static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        check(Log.waitsOpen == 0, "an alert over the window of progress")
        Log.alerts.append(message)
        return alternateButton == nil || Log.imports ? 1 : 0
    }
}
@MainActor final class GeneratedSeriesImport {
    static let process = GeneratedSeriesImport()
    @discardableResult func add(_ paths: [Any], marksKeyImages: Bool = true) -> [Any]? {
        if !paths.isEmpty { Log.imported = paths.map { ($0 as! String as NSString).lastPathComponent } }
        return nil
    }
}
final class Progress { var maxValue = 0.0 }
@MainActor final class Wait: NSObject {
    init?(string: String) {}
    func showWindow(_ sender: Any?) { Log.waitsOpen += 1 }
    func progress() -> Progress? { Progress() }
    func setCancel(_ value: Bool) {}
    func increment(by step: Int) {}
    func aborted() -> Bool { false }
    func close() { Log.waitsOpen -= 1 }
}
enum SeriesExportSettings {
    enum SeriesBase { case sheet, series }
    enum Format: Int32 { case memory = 0, screenCapture = 1 }
}
final class Cell { var tag = 0 }
final class Matrix { let cell = Cell(); func selectedCell() -> Cell? { cell } }
final class Field { var stringValue = "Series", intValue: Int32 = 1 }
final class Check { var state = NSControl.StateValue.off }
final class Sheet {
    func makeFirstResponder(_ responder: NSResponder?) {}
    func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse) {}
}
final class Sender { let tag = 1 }
func viewerActionTag(_ sender: Any?) -> Int { (sender as? Sender)?.tag ?? 0 }
final class ImageView {
    var curImage = 0, flippedData = false, needsDisplay = false
    func setIndex(_ index: Int) { curImage = index }
    func sendSyncMessage(_ increment: Int) {}
}
@MainActor final class Registry { var displayedViewers: [ViewerController] = [] }
@MainActor final class ViewerController {
    let horos_imageView: ImageView? = ImageView(), horos_dcmExportWindow: Sheet? = Sheet()
    let horos_dcmFormat: Matrix? = Matrix(), horos_dcmSelection: Matrix? = Matrix(), horos_dcmAllViewers: Check? = Check()
    let horos_dcmSeriesName: Field? = Field(), horos_dcmFrom: Field? = Field(), horos_dcmTo: Field? = Field(), horos_dcmInterval: Field? = Field()
    var horos_curMovieIndex: Int16 = 0
    let horos_maxMovieIndex: Int16 = 6
    lazy var exporter = ViewerImageExporter(viewer: self)
    func horos_pixList(at index: Int) -> NSArray? { fileList() }
    func fileList() -> NSArray? { NSArray(array: Array(0..<10)) }
    func setMovieIndex(_ index: Int16) { horos_curMovieIndex = index }
    func adjustSlider() {}
    func imageView() -> ImageView? { horos_imageView }
    func exportDICOMFileInt(_ format: Int32, withName name: String?, allViewers: Bool) -> [AnyHashable: Any]! {
        exporter.writeDICOM()
    }
}
@MainActor final class ViewerImageExporter {
    unowned let viewer: ViewerController
    let registry = Registry()
    init(viewer: ViewerController) { self.viewer = viewer }
MEMBERS
    func beginDICOMExportSeries(_ base: SeriesExportSettings.SeriesBase, name: String?) {}
    /// Five of the ten images.
    func keyImagesAndROIsTakeImage(at index: Int) -> Bool { index % 2 == 1 }
    func writeDICOM() -> [AnyHashable: Any] {
        Log.writes += 1
        if Log.writes == Log.blankAt { Self.captureFailure = "no picture"; return [:] }
        let path = Log.folder + "/\(Log.writes).dcm"
        let f: String? = Log.failsAt > 0 && Log.writes >= Log.failsAt ? nil : path
        if f != nil { FileManager.default.createFile(atPath: path, contents: Data([1])) }
FAILURE
        if let f { return ["file": f] }
        return [:]
    }
}

@MainActor func run() {
    Log.folder = CommandLine.arguments[1]
    func files() -> [String] { try! FileManager.default.contentsOfDirectory(atPath: Log.folder).sorted() }
    func export(_ selection: ViewerExportRange.DICOMSelection?, failsAt: Int = 0, blankAt: Int = 0, imports: Bool = false) {
        for file in files() { try! FileManager.default.removeItem(atPath: Log.folder + "/" + file) }
        (Log.alerts, Log.imported, Log.writes, Log.failsAt, Log.blankAt, Log.imports) = ([], nil, 0, failsAt, blankAt, imports)
        let viewer = ViewerController()
        viewer.horos_dcmTo?.intValue = 8
        guard let selection else { return viewer.exporter.exportAllImages(seriesName: "All") }
        viewer.horos_dcmSelection?.cell.tag = selection.rawValue
        viewer.exporter.endDICOMSheet(Sender())
    }
    let series: [(String, ViewerExportRange.DICOMSelection?, Int)] = [
        ("a range", .range, 8), ("the key images", .keyImagesAndROIs, 5), ("a 4D series", .frames4D, 6), ("all the images", nil, 10)]
    for (name, selection, total) in series {
        for imports in [true, false] {
            export(selection, failsAt: 3, imports: imports)
            check(Log.writes == 3, "\(name): \(Log.writes) images tried, the third fails")
            check(Log.alerts.count == 1 && Log.alerts[0].contains(": 2 of \(total) images"), "\(name): alerts \(Log.alerts)")
            check(Log.imported == (imports ? ["1.dcm", "2.dcm"] : nil), "\(name): imported \(Log.imported ?? [])")
            check(files() == (imports ? ["1.dcm", "2.dcm"] : []), "\(name): the folder holds \(files())")
        }
        export(selection, failsAt: 1)
        check(Log.alerts.count == 1 && Log.alerts[0].contains(": 0 of \(total) images") && Log.imported == nil, "\(name), no image written: \(Log.alerts)")
        export(selection)
        check(Log.alerts.isEmpty && Log.imported?.count == total, "\(name) without a failure: \(Log.alerts) \(Log.imported ?? [])")
        export(selection, blankAt: 2)
        check(Log.alerts.count == 1 && Log.alerts[0].hasSuffix("no picture") && Log.imported?.count == total - 1, "\(name), an image without a picture: \(Log.alerts)")
    }
    let alone = "Error during the creation of the DICOM File!"
    export(.currentImage, failsAt: 1)
    check(Log.alerts == [alone] && Log.imported == nil, "the current image: \(Log.alerts)")
    Log.alerts = []
    _ = ViewerController().exportDICOMFileInt(1, withName: nil, allViewers: false)
    check(Log.alerts == [alone], "a call from outside the exports: \(Log.alerts)")
}
MainActor.assumeIsolated { run() }
if failed { exit(1) }
print("PASS: a series of the 2D viewer stops at the first image not written, one alert, imported only when asked")
'''

with tempfile.TemporaryDirectory(prefix='horos-dicom-series-') as directory:
    folder = Path(directory)
    (folder / 'files').mkdir()
    (folder / 'main.swift').write_text(PROGRAM.replace('MEMBERS', members).replace('FAILURE', failure), encoding='utf-8')
    (folder / 'question.swift').write_text(question, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'), str(folder / 'question.swift'),
                    str(root / 'Modules/IsiXDICOMFile/Sources/SeriesExportBatch.swift'),
                    str(root / 'Modules/IsiXImaging/Sources/ViewerExport/ViewerExportRange.swift'), '-o', str(folder / 'test')], check=True)
    raise SystemExit(subprocess.run([str(folder / 'test'), str(folder / 'files')], timeout=60).returncode)
