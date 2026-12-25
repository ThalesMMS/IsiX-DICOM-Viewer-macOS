#!/usr/bin/env python3
"""Wire selected-image insertion into the Pages/Word report menu.

The placement math lives in ReportImagePlacement.swift. This check is the host
contract: the File > Report action, the study-local report, and a refusal that
does not walk the Pages→PDF conversion path.

The insertion itself is compiled and run, with the editor stood in for, on
reports of the volume of the temporary folder and of another one, a disk image
made here: the copy with the images takes the place of the report on both, a
file and a package. What it did before, FileManager.replaceItemAt, is run too,
and does not reach another volume. A report that cannot be replaced stays, and
the message says why.

The action of StudyReports.swift is compiled and run too, with doubles around it,
on a report nobody opened in the session: the DICOM SR of the study, the copy an
exam leaves with, has the report with the images at once, and the report is
checked by the next activations. An insertion that fails leaves the SR as it was,
and with the archive turned off none is made.

The images it inserts are those of DicomImage.swift, compiled with it over a
double of DCMPix that has a picture for each frame of a file: the frames chosen
of a multiframe file, in their order, and not its first again; its thumbnails
too, which the web portal shows. Of twenty images the message says beforehand
that sixteen go in, and cancelling leaves the report as it was; an image without
a file or without pixels is left out, and counted at the end.
"""
from pathlib import Path
import plistlib
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from sources import source_text, class_text

root = Path(__file__).resolve().parents[1]
failures = []

swift = (root / 'Horos/Sources/ReportImagePlacement.swift').read_text()
for needle, reason in (
    ('tell d to make new page', 'the figures of a Pages report go on pages of their own, where they move no text'),
    ('make new image with properties {file:figure', 'a picture is made on a page, from a file object'),
    ('ReportImagePlacement.figures(', 'the place of each figure is computed, not left to Pages'),
    ('inline picture', 'Word must insert an inline picture, not a floating shape'),
    ('defaultBox', 'the figure size has to be one predictable box'),
    ('writeCopy', 'the source image has to be copied, not rewritten'),
    ('HorosReplaceReportFile(prepared.path, original.path', 'the original report is published only after a successful copy'),
    ('tell application id \\"\\(application)\\"', 'Pages is asked for by the identifier the script is given'),
    ('PagesApplication.target()', 'the Pages addressed is the one the report is opened in'),
    ('Microsoft Word', 'Word is a first-class report target, not a Pages leftover'),
    ('repeat with attempt from 1 to 60', 'the editor script must wait for the private copy'),
    ('on error errorMessage number errorNumber', 'a refused insert must capture the AppleScript number'),
    ('error -1712', 'a timeout is not swallowed as a generic insert failure'),
    ('error -609', 'a dropped Automation connection is not swallowed'),
    ('error -10024', 'a Pages container refusal must keep its number'),
):
    if needle not in swift:
        failures.append(reason)

browser = class_text('BrowserController')
# The action is the browser's (BrowserController+ReportImport.swift), declared
# for the Objective-C callers by the generated interface, which
# BrowserController.h imports; it forwards to StudyReports, which inserts the
# images and renders them.
report_import = (root / 'Horos/Sources/BrowserController+ReportImport.swift').read_text()
reports = (root / 'Horos/Sources/StudyReports.swift').read_text()
header = (root / 'Horos/Sources/BrowserController.h').read_bytes().decode('latin1')
if '#import "Horos-Swift.h"' not in header:
    failures.append('BrowserController.h does not expose the Swift actions')
if '@objc(insertSelectedImagesIntoReport:)' not in report_import:
    failures.append('BrowserController does not implement the insertion action')
start = report_import.find('@objc(insertSelectedImagesIntoReport:)')
if start < 0 or 'reports.insertSelectedImages(sender: sender)' not in report_import[start:report_import.find('\n    }\n', start)]:
    failures.append('the insertion action does not reach StudyReports')
start = reports.find('    func insertSelectedImages(sender: Any?)')
action = reports[start:reports.find('    // MARK: The toolbar item', start)] if start >= 0 else ''
if 'ReportImageInsertion.insert(' not in action:
    failures.append('the action does not call the Swift inserter')
if 'lastErrorMessage' not in action:
    failures.append('a failed insert does not show the captured AppleScript error')
if 'nsimage(false)' not in action:
    failures.append('a front viewer does not contribute the displayed image')
if 'files(forDatabaseMatrixSelection:' not in action:
    failures.append('database thumbnails are not the selected images when no viewer is open')
# -validateMenuItem: hands the browser's commands to BrowserToolbar.
menus = (root / 'Horos/Sources/BrowserToolbar.swift').read_text()
if '#selector(BrowserController.insertSelectedImagesIntoReport(_:))' not in menus or 'ReportImageInsertion.kind(ofReportPath: report) != .unsupported' not in menus:
    failures.append('validateMenuItem does not know the new action')

# Stay off the Pages→PDF files and the conversion selectors.
# The DicomStudy (Report) category is Swift: ReportImageInsertion
# is the Swift name of HorosReportImageInsertion, and matches both.
report_mm = source_text('DicomStudy+Report')
if 'ReportImageInsertion' in report_mm or 'insertSelectedImagesIntoReport' in report_mm:
    failures.append('image insertion was wired through DicomStudy+Report, the Pages→PDF path')
if 'convertReportToPDF' in action:
    failures.append('insertion calls the PDF converter')

pbx = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
if 'ReportImagePlacement.swift in Sources' not in pbx:
    failures.append('ReportImagePlacement.swift is not in the app target')

menus = list((root / 'Horos/Resources').glob('*.lproj/MainMenu.xib'))
if len(menus) < 4:
    failures.append('localized main menus are missing')
for menu in menus:
    tree = ET.parse(menu)
    report = tree.find('.//menu[@id="12354"]')
    if report is None:
        failures.append(f'{menu} has no Report submenu')
        continue
    actions = report.findall('.//action[@selector="insertSelectedImagesIntoReport:"]')
    if len(actions) != 1 or actions[0].attrib.get('target') != '898':
        failures.append(f'{menu} does not expose one insertion action on the browser')
    pdf = report.findall('.//action[@selector="convertReportToPDF:"]')
    if len(pdf) != 1:
        failures.append(f'{menu} lost the existing PDF conversion item')

PROGRAM = r'''
import AppKit

func check(_ value: Bool, _ what: String, line: Int = #line) {
    if !value { print("FAIL: \(what) (line \(line))"); exit(1) }
}
let files = FileManager.default
let here = URL(fileURLWithPath: CommandLine.arguments[1]), other = URL(fileURLWithPath: CommandLine.arguments[2])
func device(_ url: URL) -> Int { (try! files.attributesOfItem(atPath: url.path)[.systemNumber] as! NSNumber).intValue }
check(device(other) != device(files.temporaryDirectory), "the disk image is on the volume of the temporary folder")

let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 3,
                              hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let image = here.appendingPathComponent("image.png")
try! bitmap.representation(using: .png, properties: [:])!.write(to: image)

/// A report in `folder`: a file or, as a package, a folder with one.
func report(_ name: String, in folder: URL, isPackage: Bool) -> URL {
    let url = folder.appendingPathComponent(name)
    if isPackage { try! files.createDirectory(at: url, withIntermediateDirectories: true) }
    try! Data("original".utf8).write(to: isPackage ? url.appendingPathComponent("index") : url)
    return url
}
func contents(_ url: URL, isPackage: Bool) -> String? {
    try? String(contentsOf: isPackage ? url.appendingPathComponent("index") : url, encoding: .utf8)
}
/// The editor: it writes in the copy, and adds a file to a package.
func edit(_ path: String, isPackage: Bool) -> Bool {
    let url = URL(fileURLWithPath: path)
    try! Data("with images".utf8).write(to: isPackage ? url.appendingPathComponent("index") : url)
    if isPackage { try! Data("image".utf8).write(to: url.appendingPathComponent("image.jpg")) }
    return true
}

for folder in [here, other] {
    for (name, isPackage) in [("study.docx", false), ("study.doc", false), ("study.pages", false), ("package.pages", true)] {
        let url = report(name, in: folder, isPackage: isPackage)
        check(!ReportImageInsertion.insert(reportPath: url.path, sources: [image.path], runner: { _, _ in false })
              && contents(url, isPackage: isPackage) == "original", "\(name): a refused insertion changed the report")
        check(ReportImageInsertion.insert(reportPath: url.path, sources: [image.path], runner: { edit($1, isPackage: isPackage) }),
              "\(name) in \(folder.path): \(ReportImageInsertion.lastErrorMessage())")
        check(contents(url, isPackage: isPackage) == "with images"
              && (!isPackage || files.fileExists(atPath: url.appendingPathComponent("image.jpg").path)), "\(name) in \(folder.path) has no images")
    }
    check(try! files.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".horos-") }.isEmpty, "a copy was left in \(folder.path)")

    // The folder of the reports takes nothing: the report stays, and the message says why.
    let closed = folder.appendingPathComponent("closed")
    try! files.createDirectory(at: closed, withIntermediateDirectories: true)
    let kept = report("kept.pages", in: closed, isPackage: true)
    try! files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: closed.path)
    let done = ReportImageInsertion.insert(reportPath: kept.path, sources: [image.path], runner: { edit($1, isPackage: true) })
    try! files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed.path)
    let message = ReportImageInsertion.lastErrorMessage()
    check(!done && contents(kept, isPackage: true) == "original", "a report that could not be replaced did not stay")
    check(message.contains(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)).localizedDescription) && message.contains("preserved"),
          "the message does not say why: \(message)")
}

// What replaced the report before does not reach another volume.
let work = files.temporaryDirectory.appendingPathComponent("horos-" + UUID().uuidString)
try! files.createDirectory(at: work, withIntermediateDirectories: true)
let former = report("former.docx", in: work, isPackage: false)
check((try? files.replaceItemAt(other.appendingPathComponent("study.docx"), withItemAt: former)) == nil, "replaceItemAt crosses volumes")
try! files.removeItem(at: work)
print("ok")
'''

ACTION = r'''
import AppKit

func check(_ value: Bool, _ what: String) { if !value { print("FAIL: \(what)"); exit(1) } }

/// The study, whose archive copies its report into its SR, when archiving is on.
final class DicomStudy {
    nonisolated(unsafe) static var archives = true
    var reportURL: String?, studyInstanceUID: String? = "1.2"
    var sr: String?
    var written = 0
    func archiveReportAsDICOMSR() {
        guard Self.archives, let reportURL else { return }
        (sr, written) = (try? String(contentsOfFile: reportURL, encoding: .utf8), written + 1)
    }
}
final class OpenReports {
    var watched: [String] = []
    func watch(_ study: DicomStudy) { watched.append(study.reportURL ?? "none") }
}
struct ExportWorkspace {
    static let figures = ExportWorkspace()
    func location() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("figures-" + UUID().uuidString) }
}
enum ReportImageInsertion {
    enum Kind { case word, unsupported }
    nonisolated(unsafe) static var works = true
    static func kind(ofReportPath path: String) -> Kind { .word }
    static func lastErrorMessage() -> String { "refused" }
    /// The frames of the pictures written, and of those inserted.
    nonisolated(unsafe) static var written: [String: Int] = [:], frames: [Int] = []
    static func writeJPEG(_ image: NSImage, to path: String) -> Bool {
        written[path] = Int(image.size.width) - 100
        return true
    }
    static func insert(reportPath: String, sources: [String]) -> Bool {
        frames = sources.map { written[$0] ?? -1 }
        if works { try! "text and \(sources.count) images".write(toFile: reportPath, atomically: true, encoding: .utf8) }
        return works
    }
}
enum HorosObjCException {
    static func synchronized<T>(_ object: AnyObject?, _ body: () -> T) -> T { body() }
}
/// The picture of a frame: its width is 100 and the frame.
final class DCMPix {
    let frame: Int, path: String
    init?(path: String?, _ position: Int, _ total: Int, _ pointer: UnsafeMutablePointer<Float>?, _ frame: Int, _ series: Int, isBonjour: Bool, imageObj: AnyObject?) {
        guard let path else { return nil }
        (self.frame, self.path) = (frame, path)
    }
    var lacksPixels: Bool { path == "damaged" }
    /// In the proportions of the viewer: tests/test-delivered-image.py.
    func deliveredImage() -> NSImage? { image() }
    func image() -> NSImage? {
        guard path != "missing" else { return nil }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100 + frame, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false,
                                   isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: 0, bitsPerPixel: 0)!
        let image = NSImage(size: NSSize(width: 100 + frame, height: 1))
        image.addRepresentation(rep)
        return image
    }
    func generateThumbnailImage(withWW ww: Float, wl: Float) -> NSImage? { image() }
}
func dicomImageIntValue(_ value: Any?) -> Int32 { (value as? NSNumber)?.int32Value ?? 0 }
final class DicomImage: NSObject {
    let file: String, frameID: NSNumber?
    var _thumbnail: NSImage?
    init(_ file: String, _ frame: Int?) { (self.file, frameID) = (file, frame.map { NSNumber(value: $0) }) }
    func completePath() -> String! { file }
    override func value(forKeyPath key: String) -> Any? { 1 }
@@PICTURES@@
}
enum HorosAlertPanel {
    static let defaultResponse = 1, alternateResponse = 0
    nonisolated(unsafe) static var answer = defaultResponse, asked: [String] = []
    static func runInformational(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        asked.append(message)
        return answer
    }
}
enum BrowserObjC { static func literallyEqual(_ a: String, _ b: String) -> Bool { a == b } }
final class DCMView { func nsimage(_ original: Bool) -> NSImage? { nil } }
final class ViewerController {
    static func frontMostDisplayed2DViewer() -> ViewerController? { nil }
    func currentStudy() -> DicomStudy? { nil }
    func imageView() -> DCMView? { nil }
}
struct FrontImageWindow { var viewer: ViewerController? }
final class Browser {
    var selected = [DicomImage("still", nil), DicomImage("other", 0)]
    func files(forDatabaseMatrixSelection objects: NSMutableArray, onlyImages: Bool) -> NSMutableArray? { objects.addObjects(from: selected); return nil }
}
final class StudyReports {
    let openReports = OpenReports(), browser = Browser()
    var study: DicomStudy?, alerts: [String] = []
    func unlockedLocalStudy(for sender: Any?) -> DicomStudy? { study }
    func frontImageWindow(for sender: Any?) -> FrontImageWindow? { nil }
    func imageInsertionAlert(_ message: String) { alerts.append(message) }
@@INSERTION@@
}

/// The action on a report archived in an earlier session, and not opened in this one.
func inserted(_ images: [DicomImage]? = nil, archives: Bool = true, works: Bool = true, sr: String? = "text") -> (DicomStudy, StudyReports) {
    let study = DicomStudy(), reports = StudyReports()
    if let images { reports.browser.selected = images }
    ReportImageInsertion.frames = []
    let file = CommandLine.arguments[1] + "/" + UUID().uuidString + ".docx"
    try! "text".write(toFile: file, atomically: true, encoding: .utf8)
    (study.reportURL, study.sr, reports.study) = (file, sr, study)
    (DicomStudy.archives, ReportImageInsertion.works) = (archives, works)
    reports.insertSelectedImages(sender: nil)
    return (study, reports)
}

var (study, reports) = inserted()
check(study.sr == "text and 2 images" && study.written == 1, "the SR has \(study.sr ?? "nothing") after the insertion")
check(reports.openReports.watched == [study.reportURL!] && reports.alerts.isEmpty, "the next activations check \(reports.openReports.watched)")
(study, reports) = inserted(works: false)
check(study.sr == "text" && study.written == 0 && reports.alerts == ["refused"], "an insertion that failed wrote the SR \(study.written) times")
(study, reports) = inserted(archives: false, sr: nil)
check(study.sr == nil, "an SR was made with the archive turned off")
check(HorosAlertPanel.asked.isEmpty, "a small selection asked: \(HorosAlertPanel.asked)")

// The frames of a clip, and not its first.
(study, reports) = inserted([5, 10, 15].map { DicomImage("clip", $0) })
check(ReportImageInsertion.frames == [5, 10, 15] && reports.alerts.isEmpty, "the frames inserted: \(ReportImageInsertion.frames)")
for (frame, shown) in [(5, 5), (0, 0), (nil, 0)] as [(Int?, Int)] {
    let image = DicomImage("clip", frame)
    check(image.image()?.size.width == CGFloat(100 + shown) && image.thumbnail()?.size.width == CGFloat(100 + shown), "the picture of frame \(frame ?? -1)")
}

// Sixteen without a question, twenty after one.
(study, reports) = inserted((0..<16).map { DicomImage("clip", $0) })
check(ReportImageInsertion.frames == Array(0..<16) && HorosAlertPanel.asked.isEmpty && reports.alerts.isEmpty, "sixteen images")
(study, reports) = inserted((0..<20).map { DicomImage("clip", $0) })
check(ReportImageInsertion.frames == Array(0..<16) && study.written == 1, "twenty images: \(ReportImageInsertion.frames)")
check(HorosAlertPanel.asked.count == 1 && HorosAlertPanel.asked[0].hasPrefix("Only 16 of the 20 "), "what is asked: \(HorosAlertPanel.asked)")
HorosAlertPanel.answer = HorosAlertPanel.alternateResponse
(study, reports) = inserted((0..<20).map { DicomImage("clip", $0) })
check((try? String(contentsOfFile: study.reportURL!, encoding: .utf8)) == "text" && study.sr == "text" && study.written == 0
      && ReportImageInsertion.frames.isEmpty && reports.alerts.isEmpty, "cancelled, and the report changed")

// The files that cannot be read.
(study, reports) = inserted([DicomImage("clip", 1), DicomImage("missing", nil), DicomImage("damaged", nil), DicomImage("clip", 2)])
check(ReportImageInsertion.frames == [1, 2] && reports.alerts.count == 1 && reports.alerts[0].hasSuffix(": 2."), "two of four images: \(reports.alerts)")
(study, reports) = inserted([DicomImage("damaged", nil)])
check(study.written == 0 && reports.alerts.count == 1 && reports.alerts[0].hasPrefix("The selected images could not be read"), "no image can be read: \(reports.alerts)")
(study, reports) = inserted([])
check(reports.alerts.count == 1 && reports.alerts[0].hasPrefix("Select one or more"), "none selected: \(reports.alerts)")
print("ok")
'''


def member(source, signature):
    """A method of StudyReports.swift, from its first line through its closing brace."""
    at = source.index(signature)
    return source[at:source.index('\n    }\n', at)] + '\n    }\n'


with tempfile.TemporaryDirectory(prefix='horos-report-volumes-') as folder:
    work = Path(folder)
    sources = root / 'Horos/Sources'
    (work / 'main.swift').write_text(PROGRAM)
    (work / 'here').mkdir()
    (work / 'action').mkdir()
    image = (sources / 'DicomImage.swift').read_text()
    pictures = ''.join(member(image, signature) for signature in (
        '    private func framePix()', '    @objc public func image() -> NSImage!', '    func imageWithPixels()', '    @objc public func thumbnail() -> NSImage!'))
    (work / 'action/main.swift').write_text(
        ACTION.replace('@@INSERTION@@', member(reports, '    func insertSelectedImages(sender: Any?)') + member(reports, '    private func renderedJPEGPaths('))
        .replace('@@PICTURES@@', pictures))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(work / 'action/main.swift'), '-o', str(work / 'insert')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        failures.append('the action did not compile with its doubles:\n' + built.stderr[-3000:])
    else:
        ran = subprocess.run([str(work / 'insert'), str(work / 'here')], capture_output=True, text=True, timeout=60)
        if ran.returncode or ran.stdout.strip() != 'ok':
            failures.append('the report archived with the exam: ' + (ran.stdout + ran.stderr)[-2000:])
    built = subprocess.run(['xcrun', 'swiftc', '-import-objc-header', str(sources / 'HorosReportFileReplacement.h'),
                            *(str(sources / name) for name in ('ReportImagePlacement.swift', 'PagesApplication.swift',
                                                               'PagesDocumentFill.swift', 'MainActorCallbacks.swift')),
                            str(work / 'main.swift'), '-o', str(work / 'check')], capture_output=True, text=True, timeout=600)
    if built.returncode:
        failures.append('the production sources did not compile:\n' + built.stderr[-3000:])
    else:
        disk = work / 'reports.dmg'
        subprocess.run(['hdiutil', 'create', '-quiet', '-size', '20m', '-fs', 'APFS', '-volname', 'ISIXREPORTS', str(disk)],
                       capture_output=True, timeout=120)
        attached = subprocess.run(['hdiutil', 'attach', '-nobrowse', '-plist', str(disk)], capture_output=True, timeout=120)
        if attached.returncode:
            failures.append('hdiutil attached no disk image: ' + attached.stderr.decode())
        else:
            entities = plistlib.loads(attached.stdout)['system-entities']
            volume = next(entity['mount-point'] for entity in entities if entity.get('mount-point'))
            try:
                ran = subprocess.run([str(work / 'check'), str(work / 'here'), volume], capture_output=True, text=True, timeout=120)
            finally:
                subprocess.run(['hdiutil', 'detach', '-force', volume], capture_output=True, timeout=120)
            if ran.returncode or ran.stdout.strip() != 'ok':
                failures.append('the insertion on two volumes: ' + (ran.stdout + ran.stderr)[-2000:])

if failures:
    raise SystemExit('FAIL:\n- ' + '\n- '.join(failures))
print('PASS: File > Report inserts selected images into Pages/Word without touching the PDF path, on the volume of the temporary folder and on another, '
      'and the SR of the study has them at once')
