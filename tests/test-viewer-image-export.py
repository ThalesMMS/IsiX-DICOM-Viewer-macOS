#!/usr/bin/env python3
"""Run the image export of the 2D viewer (JPEG, TIFF, Photos, Mail and RAW) with real encoding and files.

openImageSheet, endImageSheet and exportRAW of ViewerImageExporter.swift are compiled as they
stand, with the helpers they use, and with ExportFolderQuestion.swift, over
doubles of the viewer, its sheet, the panels and alerts, Photos and Mail. The pictures are noise, which any further JPEG compression changes.

- An exported JPEG, a copy handed to Photos and one attached in Mail hold the
  pixels of one compression at 0.9, with the EXIF comment and the study's date:
  the EXIF used to be added to the file by a second compression.
- The files are numbered in the order the viewer shows the images, and the
  viewer shows again the image it showed.
- What AppKit makes of an image is gone before the next one is made, and 40
  images of 1500 x 1500 do not make the memory grow: a long series kept the
  pictures of every image until the end.
- Several images show a progress window whose Cancel stops the export: the
  files written stay, nothing goes to Photos or Mail, nothing opens.
- Several images, and any RAW export, go to a folder the user chooses under a
  name typed there. When a file they would write exists, one question comes
  before the first is written: Cancel leaves every file as it was, another name
  leaves them too, Replace tells how many images of a longer export stay. The
  save panel asked about the name typed alone, and the numbered files of an
  earlier export were replaced without a word.
- A failed write over an earlier file raises one alert and leaves the file. A
  RAW export, which ended without a word, stops at the first image it cannot
  write and says why and how many are in the folder.
- "Key images only", remembered by the preference the sheet's matrix is bound
  to, is not the choice of a series without key images: the sheet, and the
  export without it, start from the image shown, and the preference keeps the
  user's choice for a series that has some. When no image of the viewer is of
  the choice, an alert says so before any panel, folder or file, and an earlier
  file is not opened as the one exported.

--source takes another ViewerImageExporter.swift, the negative control.
"""
import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
import argparse
import harness_defaults
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
parser = argparse.ArgumentParser()
parser.add_argument('--source', type=Path, default=sources / 'ViewerImageExporter.swift')
export = parser.parse_args().source.read_text(encoding='utf-8')


def block(signature, end='\n    }\n'):
    a = export.index(signature)
    return export[a:export.index(end, a) + len(end)]


formats = block('enum ViewerImageFormat: Int {', '\n}\n')
members = ''.join(block(signature) for signature in (
    '    private static func jpegProperties(', '    private static func exifProperties(',
    '    func openImageSheet(', '    func endImageSheet(', '    func exportRAW(', '    private func reportRAWFailure(', '    private func displayImageViews('))
question = (sources / 'ExportFolderQuestion.swift').read_text(encoding='utf-8').replace('import IsiXImaging\n', '')
question = question.replace('NSOpenPanel()', 'TestOpenPanel()').replace('NSAlert()', 'TestAlert()')
members = members.replace('NSSavePanel()', 'TestSavePanel()').replace('NSWorkspace.shared.open(', 'Log.opened.append(')

program = harness_defaults.DOMAINS + r'''
import AppKit
import ImageIO
import UniformTypeIdentifiers

var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }

/// What the user does at a folder panel or an alert, in order.
@MainActor enum User {
    /// The folder chosen at every panel, and the names typed, one for each panel; the one proposed without any.
    static var folder: URL?, names: [String] = []
    static var answers: [NSApplication.ModalResponse] = []
}
@MainActor final class TestOpenPanel {
    var canChooseDirectories = false, canChooseFiles = true, canCreateDirectories = false, allowsMultipleSelection = true
    var message = "", prompt = "", accessoryView: NSView?, isAccessoryViewDisclosed = false, directoryURL: URL?
    var url: URL? { User.folder }
    func makeFirstResponder(_ responder: NSResponder?) {}
    func runModal() -> NSApplication.ModalResponse {
        Log.panels += 1
        check(canChooseDirectories && !canChooseFiles, "the panel does not ask for a folder")
        func field(_ view: NSView?) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view?.subviews.lazy.compactMap(field).first
        }
        if !User.names.isEmpty { field(accessoryView)!.stringValue = User.names.removeFirst() }
        return User.folder == nil ? .cancel : .OK
    }
}
@MainActor final class TestAlert {
    var alertStyle = NSAlert.Style.informational, messageText = "", informativeText = ""
    func addButton(withTitle title: String) -> NSButton { NSButton(title: title, target: nil, action: nil) }
    func runModal() -> NSApplication.ModalResponse { Log.questions.append(informativeText); return User.answers.isEmpty ? .abort : User.answers.removeFirst() }
}

/// What the export asked, showed and handed on.
@MainActor enum Log {
    static var alerts: [String] = [], questions: [String] = []
    static var panels = 0
    static var handed: [String: Data] = [:]
    static var opened: [URL] = []
    static var chosen: URL?
    static var temporary = ""
    /// The windows of progress shown, the steps they took, and the one at which the user presses Cancel.
    static var waits = 0, steps = 0, cancelAt = 0, waitsOpen = 0
    static var liveImages = 0, peakImages = 0
    /// Runs as each image is captured.
    static var captured: ((Int) -> Void)?
}
@MainActor final class Wait {
    init?(string: String) {}
    func showWindow(_ sender: Any?) { Log.waits += 1; Log.waitsOpen += 1 }
    func progress() -> NSProgressIndicator? { nil }
    func setCancel(_ value: Bool) {}
    func increment(by delta: Double) { Log.steps += 1 }
    func pollCancellation() -> Bool { Log.steps == Log.cancelAt }
    func close() { Log.waitsOpen -= 1 }
}
/// Goes with a picture, and counts those alive.
final class Life {
    init() { MainActor.assumeIsolated { Log.liveImages += 1; Log.peakImages = max(Log.peakImages, Log.liveImages) } }
    deinit { MainActor.assumeIsolated { Log.liveImages -= 1 } }
}
enum HorosAlertPanel {
    @MainActor @discardableResult static func run(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) -> Int {
        Log.alerts.append(message); return 1
    }
    @MainActor @discardableResult static func runCritical(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) -> Int {
        run(title: title, message: message, defaultButton: defaultButton, alternateButton: alternateButton, otherButton: otherButton)
    }
}
@MainActor final class TestSavePanel {
    var canSelectHiddenExtension = false, allowedContentTypes: [UTType] = [], nameFieldStringValue = ""
    var url: URL? { Log.chosen }
    func runModal() -> NSApplication.ModalResponse { Log.panels += 1; return Log.chosen == nil ? .cancel : .OK }
}
@MainActor func keep(_ paths: [String]) {
    for path in paths { Log.handed[(path as NSString).lastPathComponent] = try? Data(contentsOf: URL(fileURLWithPath: path)) }
}
@MainActor struct Photos {
    func importShowingFailure(_ paths: [String]) {
        for folder in paths { keep(try! FileManager.default.contentsOfDirectory(atPath: folder).map { folder + "/" + $0 }) }
    }
}
@MainActor enum MailDraftComposer {
    static let viewerImagesSubject = ""
    static func compose(subject: String, filePaths: [String], completion: (String?) -> Void) { keep(filePaths); completion(nil) }
}
@MainActor final class ProcessGraph {
    var currentBrowser: ProcessGraph? { self }
    var database: ProcessGraph? { self }
    func tempDirPath() -> String? { Log.temporary }
}
enum ReconstructionPreferences { static let opensViewer = "OPENVIEWER" }
enum ViewerPreferences { static let imageExportSelection = ["exportJPEGSelectionTag"] }
struct Preferences {
    subscript(_ key: String) -> Bool { true }
    subscript(_ key: [String]) -> Int { remembered.integer(forKey: key[0]) }
}
/// The preferences the matrix of the sheet is bound to, gone with the test.
let remembered = UserDefaults(suiteName: harnessDomainName("image-export"))!
@MainActor let rememberedController = NSUserDefaultsController(defaults: remembered, initialValues: nil)
/// The Selection of the sheet, as the nib has it: three radio buttons bound to the preference.
@MainActor func selectionMatrix() -> NSMatrix {
    let cell = NSButtonCell()
    cell.setButtonType(.radio)
    let matrix = NSMatrix(frame: NSRect(x: 0, y: 0, width: 200, height: 80), mode: .radioModeMatrix, prototype: cell, numberOfRows: 3, numberOfColumns: 1)
    for tag in 0..<3 { matrix.cell(atRow: tag, column: 0)!.tag = tag }
    matrix.bind(.selectedTag, to: rememberedController, withKeyPath: "values.exportJPEGSelectionTag")
    return matrix
}
@MainActor final class Registry { var displayedViewers: [ViewerController] = [] }
enum DICOMCalendarDate { static func string(from date: Any?, calendarFormat: String) -> String? { date == nil ? nil : "2026:09:08 12:00:00" } }
enum DCMView {
    static func horosResetCaptureFailure() {}
    static func horosCaptureFailure() -> String? { nil }
}
/// Only an export that adds the EXIF to a file it has written calls it.
enum JPEGExif { static func addExif(_ url: URL!, properties: [AnyHashable: Any]!, format: String!) { check(false, "the EXIF is added by writing \(url.lastPathComponent) again") } }

final class DicomStudy { var date: Date? = Date() }
final class DicomSeries { var name: String? = "Series", study: DicomStudy? = DicomStudy(), keyImages = 0
    func keyImagesSet() -> NSSet? { NSSet(array: Array(0..<keyImages)) } }
final class DicomImage: NSObject {
    let series: DicomSeries? = DicomSeries()
    var marked = false
    func isKeyImage() -> NSNumber! { NSNumber(value: marked) }
}
/// An image in memory, of the value of its place.
final class DCMPix: NSObject {
    let isRGB = false, pwidth = 4, pheight = 2, suvConverted = false, units: String? = nil, rescaleType: String? = "HU", calculatedUnit: String? = nil, missingPixelsReason: String? = nil
    let pixelSpacingX = 1.0, pixelSpacingY = 1.0, sliceInterval = 1.0
    let fImage: UnsafeMutablePointer<Float>!
    init(_ value: Int) { fImage = .allocate(capacity: 8); fImage.initialize(repeating: Float(value), count: 8) }
}
/// The bytes and the text have a test of their own (RawSeriesExportTests).
struct RawSeriesExport {
    var count = 0
    mutating func add(_ values: UnsafePointer<Float>, columns: Int, rows: Int) { count += 1 }
    func data(_ values: UnsafePointer<Float>, columns: Int, rows: Int) -> Data { Data(repeating: UInt8(values[0]), count: columns * rows) }
    static func unit(suvConverted: Bool, petUnits: String?, rescaleType: String?, calculated: String?) -> String { "" }
    func description(name: String, spacing: (Double, Double, Double), unit: String) -> String { "\(count) images of \(name)" }
}
final class Cell { var tag = 0 }
final class Matrix { let cell = Cell(); func selectedCell() -> Cell? { cell }; func selectCell(withTag tag: Int) { cell.tag = tag } }
final class Check { var state = NSControl.StateValue.off, isEnabled = true }
final class Window { var sheets = 0; func beginSheet(_ sheet: Sheet, completionHandler: (() -> Void)?) { sheets += 1 } }
final class Sheet { func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse) {} }
final class SeriesView { func imageViews() -> NSArray? { [] } }
final class Sender { let tag: Int; init(_ tag: Int) { self.tag = tag } }
@MainActor func viewerActionTag(_ sender: Any?) -> Int { (sender as? Sender)?.tag ?? 0 }

@MainActor var side = 64
/// The picture of an image of the series: noise of its own.
@MainActor func picture(_ index: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: side * 3, bitsPerPixel: 24)!
    if side > 64 { memset(rep.bitmapData!, Int32(index), side * side * 3); return rep }
    var seed = UInt32(index + 1)
    for i in 0..<(side * side * 3) { seed = seed &* 1103515245 &+ 12345; rep.bitmapData![i] = UInt8(truncatingIfNeeded: seed >> 16) }
    return rep
}
@MainActor final class ImageView {
    var curImage = 0, flippedData = false, series = DicomSeries()
    func flagsChanged() {}
    func seriesObj() -> DicomSeries? { series }
    func setIndex(_ index: Int) { curImage = index }
    func sendSyncMessage(_ increment: Int) {}
    func nsimage(_ originalSize: Bool, allViewers: Bool) -> NSImage! {
        Log.captured?(curImage)
        let image = NSImage(size: NSSize(width: side, height: side))
        image.addRepresentation(picture(curImage))
        objc_setAssociatedObject(image, "life", Life(), .OBJC_ASSOCIATION_RETAIN)
        // Left to the pool, as what AppKit makes is.
        return Unmanaged.passRetained(image).autorelease().takeUnretainedValue()
    }
}
@MainActor final class ViewerController {
    let horos_imageView: ImageView? = ImageView()
    let horos_imageFormat: Matrix? = Matrix(), horos_imageSelection: NSMatrix? = selectionMatrix(), window: Window? = Window(), horos_imageAllViewers: Check? = Check()
    let horos_imageExportWindow: Sheet? = Sheet(), horos_seriesView: SeriesView? = SeriesView()
    let horos_curMovieIndex: Int16 = 0
    let images: NSArray, pixels: NSArray
    init(count: Int) {
        images = NSArray(array: (0..<count).map { _ in DicomImage() })
        pixels = NSArray(array: (0..<count).map { DCMPix($0 + 1) })
    }
    func horos_pixList(at index: Int) -> NSArray? { pixels }
    func horos_fileList(at index: Int) -> NSArray? { images }
    func fileList() -> NSArray? { images }
}
@MainActor final class ViewerImageExporter {
    let viewer: ViewerController
    let preferences = Preferences(), processGraph = ProcessGraph(), registry = Registry()
    init(viewer: ViewerController) { self.viewer = viewer }
MEMBERS
}

@MainActor func export(_ format: ViewerImageFormat, count: Int, all: Bool = true, shown: Int = 0, flipped: Bool = false,
                       to file: URL? = nil, into folder: URL? = nil, names: [String] = [], answers: [NSApplication.ModalResponse] = [],
                       sender: Sender? = nil, cancelAt: Int = 0) {
    (User.folder, User.names, User.answers, Log.questions) = (folder, names, answers, [])
    (Log.alerts, Log.panels, Log.handed, Log.chosen, Log.opened) = ([], 0, [:], file, [])
    (Log.waits, Log.steps, Log.cancelAt, Log.liveImages, Log.peakImages) = (0, 0, cancelAt, 0, 0)
    let viewer = ViewerController(count: count)
    viewer.horos_imageFormat!.cell.tag = format.rawValue
    _ = viewer.horos_imageSelection!.selectCell(withTag: all ? 1 : 0)
    viewer.horos_imageView!.curImage = shown
    viewer.horos_imageView!.flippedData = flipped
    ViewerImageExporter(viewer: viewer).endImageSheet(sender)
    // Stopped at the question: nothing was captured.
    if answers.last == .alertThirdButtonReturn { check(Log.waits == 0, "\(format): a cancelled question starts the export"); return }
    check(viewer.horos_imageView!.curImage == shown, "\(format): the viewer does not show again the image it showed")
    let exported = sender?.tag == 0 ? 0 : all ? count : 1
    check(Log.waits == (exported > 1 ? 1 : 0) && Log.waitsOpen == 0, "\(format): \(Log.waits) windows of progress for \(exported) images, \(Log.waitsOpen) left open")
    check(Log.steps == (exported > 1 ? (cancelAt > 0 ? cancelAt : exported) : 0), "\(format): \(Log.steps) steps for \(exported) images")
    check(Log.peakImages <= 1, "\(format): \(Log.peakImages) pictures alive at once")
}
func pixels(_ data: Data?) -> Data? {
    guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    return image.dataProvider?.data as Data?
}
@MainActor func compressedOnce(_ index: Int) -> Data? {
    pixels(NSBitmapImageRep.representationOfImageReps(in: [picture(index)], using: .jpeg, properties: [.compressionFactor: NSDecimalNumber(value: Float(0.9))]))
}
@MainActor func checkJPEG(_ data: Data?, _ index: Int, _ what: String) {
    check(data != nil && pixels(data) == compressedOnce(index), "\(what): the pixels are not those of one compression at 0.9")
    let source = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
    let exif = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [String: Any] }?[kCGImagePropertyExifDictionary as String] as? [String: Any]
    check(exif?[kCGImagePropertyExifUserComment as String] as? String == "Exported from IsiX DICOM Viewer"
          && exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String == "2026:09:08 12:00:00", "\(what): the EXIF is missing: \(exif ?? [:])")
}
@MainActor func folder(_ name: String) -> URL {
    let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name, isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
/// The memory of this process, in MB. The allocator holds the blocks a TIFF
/// export freed: 6.6 MB for each of the first images, and no more past some
/// 400 MB, however many images follow.
func footprint() -> Double {
    var info = task_vm_info_data_t()
    var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size) } }
    return Double(info.phys_footprint) / 1_048_576
}
func names(_ folder: URL) -> [String] { try! FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
@MainActor func run() {
Log.temporary = folder("temporary").path

// MARK: One image
let single = folder("single")
export(.jpeg, count: 3, all: false, shown: 1, to: single.appendingPathComponent("knee.jpg"))
check(names(single) == ["knee.jpg"] && Log.panels == 1 && Log.alerts.isEmpty, "one JPEG: \(names(single)) \(Log.alerts)")
checkJPEG(try? Data(contentsOf: single.appendingPathComponent("knee.jpg")), 1, "one JPEG")
export(.tiff, count: 3, all: false, shown: 2, to: single.appendingPathComponent("knee.tif"))
check(pixels(try? Data(contentsOf: single.appendingPathComponent("knee.tif"))) == pixels(picture(2).tiffRepresentation), "one TIFF: other pixels")

// MARK: Every image, handed on
for format in [ViewerImageFormat.photos, .mail] {
    export(format, count: 3, shown: 1, flipped: true)
    check(Log.handed.keys.sorted() == ["0001.jpg", "0002.jpg", "0003.jpg"] && Log.panels == 0 && Log.alerts.isEmpty, "\(format): \(Log.handed.keys.sorted()) \(Log.alerts)")
    for n in 0..<3 { checkJPEG(Log.handed["000\(n + 1).jpg"], 2 - n, "\(format), image \(n + 1)") }
}
export(.mail, count: 3, sender: Sender(0))
check(Log.handed.isEmpty, "Cancel of the sheet exports")

// MARK: Key images only, and none
do {
    let selection = remembered
    selection.set(2, forKey: "exportJPEGSelectionTag")
    let viewer = ViewerController(count: 3), exporter = ViewerImageExporter(viewer: viewer), matrix = viewer.horos_imageSelection!
    viewer.horos_imageView!.curImage = 1
    func clear(_ file: URL? = nil) { (Log.alerts, Log.panels, Log.handed, Log.opened, Log.chosen) = ([], 0, [:], [], file) }
    check(matrix.selectedCell()?.tag == 2, "the matrix does not take the choice remembered")

    for format in [ViewerImageFormat.photos, .mail] {
        clear()
        exporter.openImageSheet(format: format)
        check(matrix.selectedCell()?.tag == 0 && matrix.cell(withTag: 2)?.isEnabled == false, "\(format): without key images the sheet starts from \(matrix.selectedCell()?.tag ?? -1)")
        check(selection.integer(forKey: "exportJPEGSelectionTag") == 2, "\(format): the sheet changed the choice of the user")
        exporter.endImageSheet(Sender(1))
        check(Log.handed.keys.sorted() == ["0001.jpg"] && Log.alerts.isEmpty, "\(format): \(Log.handed.keys.sorted()) \(Log.alerts)")
        checkJPEG(Log.handed["0001.jpg"], 1, "\(format), the image shown")
    }
    // A series with key images opens on the choice of the user again, in the same nib.
    viewer.horos_imageView!.series.keyImages = 1
    exporter.openImageSheet(format: .jpeg)
    check(matrix.selectedCell()?.tag == 2 && matrix.cell(withTag: 2)?.isEnabled == true && viewer.window!.sheets == 3, "with key images the sheet does not start from them")

    // Its key images are not among those of the viewer: nothing is asked, made or opened.
    let earlier = single.appendingPathComponent("knee.jpg"), before = try? Data(contentsOf: earlier), made = names(folder("temporary"))
    for format in [ViewerImageFormat.jpeg, .tiff, .photos, .mail] {
        for sender in [Sender(1), nil] {
            clear(earlier)
            viewer.horos_imageFormat!.cell.tag = format.rawValue
            exporter.endImageSheet(sender)
            check(Log.alerts == ["No key images have been selected in this series."] && Log.panels == 0 && Log.handed.isEmpty && Log.opened.isEmpty,
                  "\(format), no key image: \(Log.alerts), \(Log.panels) panels, opened \(Log.opened)")
        }
    }
    check((try? Data(contentsOf: earlier)) == before && names(folder("temporary")) == made, "an export of no image left a file or a folder")
    clear()
    exporter.endImageSheet(Sender(0))
    check(Log.alerts.isEmpty, "Cancel says there is no key image")
    // And one that is: it alone goes.
    (viewer.images[2] as! DicomImage).marked = true
    clear()
    exporter.endImageSheet(Sender(1))
    check(Log.handed.keys.sorted() == ["0001.jpg"] && Log.alerts.isEmpty, "the key image: \(Log.handed.keys.sorted()) \(Log.alerts)")
    checkJPEG(Log.handed["0001.jpg"], 2, "the key image")
}

// MARK: Every image, to files
SEVERAL

// MARK: The files of an earlier export
/// Runs an export of `count` images in one of the three formats.
func exportFiles(_ ext: String, _ count: Int, into folder: URL, names: [String], answers: [NSApplication.ModalResponse]) {
    guard ext.isEmpty else {
        return export(ext == "jpg" ? .jpeg : .tiff, count: count, into: folder, names: names, answers: answers)
    }
    (Log.alerts, Log.panels, Log.questions) = ([], 0, [])
    (User.folder, User.names, User.answers) = (folder, names, answers)
    ViewerImageExporter(viewer: ViewerController(count: count)).exportRAW()
}
/// The files of a folder and what they hold.
func contents(_ folder: URL) -> [String: Data] {
    Dictionary(uniqueKeysWithValues: names(folder).map { ($0, try! Data(contentsOf: folder.appendingPathComponent($0))) })
}
for (ext, typed) in [("jpg", "Series.0001.jpg"), ("tif", "Series.0001.tif"), ("", "Series")] {
    let files = folder("earlier-\(ext)"), what = ext.isEmpty ? "RAW" : ext
    let old = (1...5).map { ext.isEmpty ? "Series.\($0 - 1)" : "Series.000\($0).\(ext)" } + (ext.isEmpty ? ["Series.raw.txt"] : [])
    for name in old { try! Data("sentinel \(name)".utf8).write(to: files.appendingPathComponent(name)) }
    let before = contents(files)

    exportFiles(ext, 3, into: files, names: [typed], answers: [.alertThirdButtonReturn])
    check(Log.questions.count == 1 && Log.panels == 1 && Log.alerts.isEmpty, "\(what): \(Log.questions.count) questions, \(Log.panels) panels, \(Log.alerts)")
    check(contents(files) == before, "\(what): Cancel changes the files of the earlier export: \(names(files))")

    exportFiles(ext, 3, into: files, names: [typed, "Other"], answers: [.alertFirstButtonReturn])
    let other = ext.isEmpty ? ["Other.0", "Other.1", "Other.2", "Other.raw.txt"] : (1...3).map { "Other.000\($0).\(ext)" }
    check(Log.questions.count == 1 && Log.panels == 2 && names(files) == (old + other).sorted(), "\(what), another name: \(Log.questions.count) questions, \(names(files))")
    check(contents(files).filter { $0.key.hasPrefix("Series") } == before, "\(what): another name changes the files of the earlier export")

    exportFiles(ext, 3, into: files, names: [typed], answers: [.alertSecondButtonReturn])
    let kept = contents(files).filter { before[$0.key] == $0.value }.keys.sorted()
    check(Log.questions.count == 1 && Log.alerts.isEmpty && kept == Array(old[3..<5]), "\(what), Replace: \(Log.questions.count) questions, left \(kept) \(Log.alerts)")
    check(Log.questions.first?.contains("will stay in the folder, after the new ones: 2.") == true, "\(what): the images left over are not told: \(Log.questions)")
}
check((try? String(contentsOf: folder("earlier-").appendingPathComponent("Series.raw.txt"), encoding: .utf8)) == "3 images of Series", "RAW: the description")
// A file that comes after the question is not replaced.
let late = folder("late"), intruder = late.appendingPathComponent("Series.0002.jpg")
Log.captured = { if $0 == 1 { try! Data("late".utf8).write(to: intruder) } }
export(.jpeg, count: 3, into: late)
Log.captured = nil
check((try? Data(contentsOf: intruder)) == Data("late".utf8) && Log.alerts.count == 1, "a file made during the export is replaced: \(Log.alerts)")

// MARK: Cancel
STOPPED
let shared = names(folder("temporary"))
for format in [ViewerImageFormat.photos, .mail] {
    export(format, count: 5, shown: 3, cancelAt: 2)
    check(Log.handed.isEmpty && Log.alerts.isEmpty, "\(format): a cancelled export hands \(Log.handed.keys.sorted()) \(Log.alerts)")
}
check(names(folder("temporary")) == shared, "a cancelled export leaves its copies of the images")

// MARK: Memory
side = 1500
for format in [ViewerImageFormat.jpeg, .tiff] {
    autoreleasepool { MEMORY(format, 2) }
    let before = footprint()
    // Without a pool of its own for each image, what is made goes when this one ends.
    autoreleasepool {
        MEMORY(format, 40)
        let growth = (footprint() - before) / 40
        print(String(format: "\(format): %.1f MB for each image of 1500 x 1500", growth))
        check(growth < (format == .jpeg ? 1 : 13), "\(format): the memory grows \(growth) MB with each image")
    }
}
side = 64

// MARK: A failed write
for (format, ext) in [(ViewerImageFormat.jpeg, "jpg"), (.tiff, "tif")] {
    let locked = folder("locked-\(ext)"), old = locked.appendingPathComponent("image.\(ext)")
    try! Data("earlier file".utf8).write(to: old)
    try! FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: old.path)
    try! FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
    export(format, count: 1, all: false, to: old)
    try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
    check(Log.alerts.count == 1, "a failed .\(ext) write over an earlier file: \(Log.alerts)")
    check((try? Data(contentsOf: old)) == Data("earlier file".utf8), "a failed .\(ext) write changed the earlier file")
}
let raw = folder("locked-raw")
try! FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: raw.path)
exportFiles("", 3, into: raw, names: [], answers: [])
try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: raw.path)
let refused = "0 of 3 images were written. "
check(Log.alerts.count == 1 && Log.alerts[0].hasPrefix(refused) && Log.alerts[0].count > refused.count, "RAW to a folder that refuses it: \(Log.alerts)")
let partial = folder("partial-raw")
try! FileManager.default.createDirectory(at: partial.appendingPathComponent("Series.1"), withIntermediateDirectories: false)
exportFiles("", 3, into: partial, names: [], answers: [.alertSecondButtonReturn])
check(Log.alerts.count == 1 && Log.alerts[0].hasPrefix("1 of 3 images were written. ") && names(partial) == ["Series.0", "Series.1"],
      "RAW that fails at the second image: \(Log.alerts) \(names(partial))")

}
MainActor.assumeIsolated { run() }
if failed { exit(1) }
print("PASS: one compression with its EXIF, names and order, image shown, memory, progress and Cancel, one question for files that exist, failed writes, key images only without any")
'''

stopped = r'''
let stopped = folder("stopped")
export(.jpeg, count: 5, shown: 3, into: stopped, cancelAt: 2)
check(names(stopped) == ["Series.0001.jpg", "Series.0002.jpg"] && Log.alerts.isEmpty && Log.opened.isEmpty,
      "a cancelled export: \(names(stopped)) \(Log.alerts) \(Log.opened)")
'''
memory = r'''
@MainActor func exportLarge(_ format: ViewerImageFormat, _ count: Int) {
    export(format, count: count, into: folder("memory-\(format)-\(count)"))
}
'''
several = r'''
for (format, ext) in [(ViewerImageFormat.jpeg, "jpg"), (.tiff, "tif")] {
    let files = folder("several-\(ext)")
    export(format, count: 3, shown: 1, flipped: true, into: files)
    check(names(files) == (1...3).map { "Series.000\($0).\(ext)" } && Log.alerts.isEmpty, "three .\(ext): \(names(files)) \(Log.alerts)")
    check(Log.panels == 1 && Log.questions.isEmpty, "three .\(ext) without a collision: \(Log.panels) panels, \(Log.questions)")
    check(Log.opened.map(\.lastPathComponent) == ["Series.0001.\(ext)"], "three .\(ext): opens \(Log.opened)")
    for n in 0..<3 {
        let data = try? Data(contentsOf: files.appendingPathComponent("Series.000\(n + 1).\(ext)"))
        if format == .jpeg { checkJPEG(data, 2 - n, "JPEG \(n + 1)") } else {
            check(data != nil && pixels(data) == pixels(picture(2 - n).tiffRepresentation), "TIFF \(n + 1): other pixels")
        }
    }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-viewer-image-export-') as directory:
    d = Path(directory)
    (d / 'main.swift').write_text(program.replace('MEMBERS', members).replace('SEVERAL', several).replace('STOPPED', stopped).replace('MEMORY(', 'exportLarge(') + formats + memory)
    (d / 'question.swift').write_text(question)
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-target', 'arm64-apple-macos15.0', str(d / 'main.swift'), str(d / 'question.swift'),
                    str(root / 'Modules/IsiXImaging/Sources/ViewerExport/ViewerExportRange.swift'),
                    str(root / 'Modules/IsiXImaging/Sources/ViewerExport/NumberedExportFiles.swift'), '-o', str(d / 'test')], check=True)
    subprocess.run([str(d / 'test'), str(d / 'files')], check=True, timeout=300)
