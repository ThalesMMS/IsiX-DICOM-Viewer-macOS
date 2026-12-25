#!/usr/bin/env python3
"""Run the production media exporter and templates on synthetic series.

An image, a PDF or a structured report that cannot be read is left out of the
movies and pages, which are made with the others: no black frame stands for it,
a study of which nothing can be read gets no folder, and one notice lists them.
When the pages of a medium cannot be made, the burn asks whether to go on without
them, and the main queue is served while an export off the main thread shows its
alert.
Names that ASCII cannot write are kept in the folders, the files and the links.
A disc on an image whose rows and columns are not equally far apart is round in
the JPEG and in the movie, and the page of the movie has its size.
"""
from html.parser import HTMLParser
from pathlib import Path
import shutil
import subprocess
import tempfile
import unicodedata
from urllib.parse import unquote

from isix_modules import module_flags

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
movie = (sources / 'SelectionMovieExport.swift').read_text()
movie = movie[movie.index('private func formatted('):movie.index('    // MARK: The browser')] + '}\n'
summary = (sources / 'QTExportHTMLSummary.swift').read_text().replace('import IsiXDICOMFile', '')
burner = (sources / 'BurnerWindowController.swift').read_text()
pages = ''
for start in ('    nonisolated private func imagesOfPages(', '    nonisolated private func addHTMLPages('):
    at = burner.index(start)
    pages += burner[at:burner.index('\n    }\n', at) + 7].replace('nonisolated private ', '')
assert "if !self.addHTMLPages(to: burnFolder, of: originalDbObjects) {\n                    self.cancelled = true\n                    return\n" in burner, (
    'a burn whose pages could not be made goes on without asking')
delivery = (sources / 'DCMPix+Delivery.swift').read_text().replace('import IsiXImaging', '')
compatibility = (sources / 'BrowserController+Compatibility.swift').read_text()
quicktime = (sources / 'QuicktimeExport.swift').read_text()
a = quicktime.index('private func quicktimeExportInteger')
b = quicktime.index('    nonisolated public class func CVPixelBufferFromNSImage')
program = r'''
import Cocoa
import AVFoundation
import IsiXDatabase
import PDFKit
protocol PreferenceStore: Sendable { subscript(_ key: Int) -> Int { get } }
extension PreferencesSourceStub: PreferenceStore {
 subscript(_ key: Int) -> Int { 10 }
}
extension NSDictionary { func key(forObject value: Any) -> Any? { nil } }
enum PreferencesSource { static let process = PreferencesSourceStub() }
struct PreferencesSourceStub { var preferences: Self { self } }
enum ApplicationPreferences { static let quicktimeExportRateValue = 0 }
extension NSString { func ASCIIString() -> NSString? { self } }
final class BrowserController: NSObject, @unchecked Sendable {
 static func replaceNotAdmitted(_ name: NSString) -> NSMutableString! {
   NSMutableString(string: ExportNaming.replacingNotAdmitted(name as String, preserveHyphens: false))
 }
}
struct BrowserDatabaseSource {
 static let process = BrowserDatabaseSource()
 var browserDatabase: BrowserDatabaseSource? { self }
 func htmlTemplatesDirPath() -> String { CommandLine.arguments[1] }
}
struct DatabaseTemplateInstaller { let database: BrowserDatabaseSource?; func install() {} }
enum HorosObjCException {
 static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}
struct Wait {
 init?(string: String, _ flag: Bool) {}
 func setCancel(_ flag: Bool) {}
 func showWindow(_ owner: AnyObject?) {}
 func progress() -> NSProgressIndicator? { nil }
 func increment(by: Double) {}
 func aborted() -> Bool { false }
 func close() {}
}
enum DCMViewSettings { static func windowIsOfEachImage(modality: String?) -> Bool { false } }
enum DICOMSOPClass {
 static func isPDF(_ uid: String?) -> Bool { uid == "pdf" }
 static func isStructuredReport(_ uid: String?) -> Bool { uid == "sr" }
}
struct DCMObject {
 let path: String
 static func object(contentsOfFile: String) -> DCMObject? { DCMObject(path: contentsOfFile) }
 func attributeValue(withName: String) -> Any? { try? Data(contentsOf: URL(fileURLWithPath: path)) }
}
enum StructuredReportRenderer { static func pdf(for path: String?) -> String? { path } }
enum RemoteDicomDatabase { static func database(of: DicomImage) -> String? { nil } }
func raster() -> NSImage {
 let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 400, bitsPerSample: 8,
                            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                            bytesPerRow: 1200, bitsPerPixel: 24)!
 memset(rep.bitmapData!, 92, 480000)
 let image = NSImage(size: NSSize(width: 400, height: 400))
 image.addRepresentation(rep)
 return image
}
extension NSImage { func imageByScalingProportionally(toSize: NSSize) -> NSImage? { self } }
@objcMembers final class DicomStudy: NSObject {
 var name: String? = "Sá <A> & \"T\" %study_i_end%"
 var studyName: String? = "<study>", id: String? = "3", patientUID: String?, patientID: String? = "P-7", studyInstanceUID = "77"
 var dateOfBirth = Date(), date = Date()
 init(_ uid: String) { patientUID = uid }
 static func displaySeries(withSOPClassUID uid: String?, andSeriesDescription name: String?) -> Bool { true }
}
@objcMembers final class DicomSeries: NSObject {
 var name: String? = "M <1> & 'x'", id: NSNumber? = 1, study: DicomStudy?
 var seriesSOPClassUID: String?, windowWidth: NSNumber?, windowLevel: NSNumber?, modality: String?
 var images = NSSet()
 var thumbnail: Data? { raster().tiffRepresentation }
 init(_ study: DicomStudy, _ type: String) { self.study = study; seriesSOPClassUID = type }
}
@objcMembers final class DicomImage: NSObject {
 var frameID: NSNumber? = 0, instanceNumber: NSNumber? = 1, windowWidth: NSNumber?, windowLevel: NSNumber?, width = 400, height = 400, series: DicomSeries?, path: String
 init(_ s: DicomSeries, _ p: String) { series = s; path = p }
 func completePath() -> String? { path }
 func completePathResolved() -> String? { path }
}
/// The picture of 400 mm squared with a disc of 200 mm, its rows `spacing.row` mm apart and its columns `spacing.column`.
func disc(_ spacing: (row: Double, column: Double)) -> NSImage {
 let width = Int(200 / spacing.column), height = Int(200 / spacing.row)
 let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false,
                            isPlanar: false, colorSpaceName: .calibratedWhite, bytesPerRow: width, bitsPerPixel: 8)!
 for y in 0..<height { for x in 0..<width {
   rep.bitmapData![y * width + x] = hypot((Double(x) + 0.5) * spacing.column - 100, (Double(y) + 0.5) * spacing.row - 100) <= 50 ? 255 : 0
 } }
 let image = NSImage()
 image.addRepresentation(rep)
 return image
}
/// The columns and the rows of an exported picture that the disc takes.
func extent(_ rep: NSBitmapImageRep) -> (across: Int, down: Int) {
 func isDisc(_ x: Int, _ y: Int) -> Bool { var value = [Int](repeating: 0, count: 5); rep.getPixel(&value, atX: x, y: y); return value[0] > 127 }
 return ((0..<rep.pixelsWide).filter { x in (0..<rep.pixelsHigh).contains { isDisc(x, $0) } }.count,
         (0..<rep.pixelsHigh).filter { y in (0..<rep.pixelsWide).contains { isDisc($0, y) } }.count)
}
final class DCMPix: NSObject {
 let input: String
 /// The spacings of a picture of the disc, "row/column".
 var spacing: (row: Double, column: Double)? {
   let numbers = input.split(separator: "/").compactMap { Double($0) }
   return numbers.count == 2 ? (numbers[0], numbers[1]) : nil
 }
 var pixelRatio: Double { spacing.map { $0.row / $0.column } ?? 1 }
 init?(path: String?, _ a: Int, _ b: Int, _ c: Int?, _ d: Int, _ e: Int, isBonjour: Bool, imageObj: DicomImage) {
   if path!.hasSuffix("gone") { return nil }
   input = path!
 }
 var notAbleToLoadImage: Bool { input == "corrupt" }
 var frameIsShort: Bool { false }
 var missingPixelsReason: String? { input == "corrupt" ? "could not be read" : nil }
 func cineRate() -> Int { Int(input) ?? 0 }
 func image() -> NSImage? { input.hasSuffix(".pdf") ? NSImage(contentsOfFile: input) : spacing.map(disc) ?? raster() }
 func calibratedWindowLevel(forStoredLevel: Float) -> Float { forStoredLevel }
 func checkImageAvailble(_ a: Float, _ b: Float) {}
 var savedWW: Float { 1 }
 var savedWL: Float { 1 }
}
''' + compatibility[compatibility.index('extension NSString {'):] + quicktime[a:quicktime.index('\n}', a)+2] + '''
final class QuicktimeExport {
''' + quicktime[b:quicktime.index('\n    }', b)+6] + '\n}\n' + delivery + summary + movie + r'''
struct BrowserWindow { let browser: BrowserController? }
final class Burner: @unchecked Sendable {
 let browserWindow: BrowserWindow? = nil
PAGES
}
/// Whether the main queue and the main actor are served while a loop runs from here, as an alert's does.
@MainActor func mainQueueIsServed() -> Bool {
    var block = false, task = false
    DispatchQueue.main.async { block = true }
    Task { @MainActor in task = true }
    let end = Date(timeIntervalSinceNow: 1)
    while !(block && task) && Date() < end { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    return block && task
}
@MainActor func offMain<Value: Sendable>(_ body: @escaping @Sendable () -> Value) -> Value {
    var value: Value?
    Thread.detachNewThread { let made = body(); onMainRunLoop { value = made } }
    let end = Date(timeIntervalSinceNow: 20)
    while value == nil && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return value!
}
@main struct Run {
 @MainActor static func main() throws {
    let target = CommandLine.arguments[2]
    let a = DicomStudy("A"), b = DicomStudy("B")
    let pdf = DicomSeries(a, "pdf"), first = DicomSeries(b, "movie"), second = DicomSeries(a, "movie")
    let sr = DicomSeries(b, "sr")
    let inputs = (1...3).map { index -> String in
        let file = CommandLine.arguments[1] + "/\(index).pdf"
        let doc = PDFDocument()
        for page in 0..<index { doc.insert(PDFPage(image: raster())!, at: page) }
        precondition(doc.write(to: URL(fileURLWithPath: file)))
        return file
    }
    first.images = NSSet(array: [DicomImage(first, "7"), DicomImage(first, "7")])
    second.images = NSSet(array: [DicomImage(second, "13"), DicomImage(second, "13")])
    let selected = [DicomImage(first, "7"), DicomImage(second, "13"), DicomImage(first, "7"),
                    DicomImage(second, inputs[0]), DicomImage(second, "13"), DicomImage(sr, inputs[1]), DicomImage(sr, inputs[2])]
                      + inputs.map { DicomImage(pdf, $0) }
    var alerts = 0, notices: [String] = []
    let method = class_getInstanceMethod(NSAlert.self, #selector(NSAlert.runModal))!
    var response = NSApplication.ModalResponse.alertFirstButtonReturn, served: Bool?, buttons: [String] = []
    let answer: @convention(block) (NSAlert) -> NSApplication.ModalResponse = { alert in
        if let list = (alert.accessoryView as? NSScrollView)?.documentView as? NSTextView { notices.append(list.string) } else {
            alerts += 1
            buttons = alert.buttons.map(\.title)
            served = MainActor.assumeIsolated { mainQueueIsServed() }
        }
        return response
    }
    method_setImplementation(method, imp_implementationWithBlock(answer))
    let done = SelectionMovieExport().exportSeries(of: selected, to: target, html: true, browser: nil, seriesPaths: NSMutableDictionary())
    precondition(done)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    precondition(alerts == 0 && notices.isEmpty)

    let broken = CommandLine.arguments[1] + "/broken"
    try Data("not a document".utf8).write(to: URL(fileURLWithPath: broken))
    a.name = "Иванов Иван"
    a.studyName = "КТ грудной клетки"
    let c = DicomStudy("C")
    let holed = DicomSeries(a, "movie")
    holed.name = "Лёгкие"
    let lost = DicomSeries(c, "movie"), badPDF = DicomSeries(a, "pdf"), badSR = DicomSeries(a, "sr")
    let unreadable = [DicomImage(lost, "corrupt"), DicomImage(lost, "/gone"), DicomImage(badPDF, broken), DicomImage(badSR, broken)]
    precondition(SelectionMovieExport().exportSeries(of: [DicomImage(holed, "7"), DicomImage(holed, "corrupt"), DicomImage(holed, "7")] + unreadable,
                                                     to: CommandLine.arguments[3], html: true, browser: nil, seriesPaths: nil))
    precondition(notices.isEmpty)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    precondition(alerts == 0 && notices.count == 1 && notices[0].components(separatedBy: "\n").count == 5, "\(notices)")
    precondition(notices[0].contains("(corrupt): could not be read") && notices[0].contains("(gone): ") && notices[0].contains("(broken): "), notices[0])
    precondition(SelectionMovieExport().exportSeries(of: unreadable, to: CommandLine.arguments[4], html: true, browser: nil, seriesPaths: nil))
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    precondition(alerts == 0 && notices.count == 2)

    // Rows and columns that are not equally far apart, in a movie and in an image.
    for (index, input) in ["1.0/0.5", "0.5/1.0"].enumerated() {
        let study = DicomStudy("disc \(index)"), run = DicomSeries(study, "movie"), one = DicomSeries(study, "movie")
        (run.name, one.name) = ("run", "one")
        let folder = CommandLine.arguments[5] + "/\(index)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        run.images = NSSet(array: [DicomImage(run, input), DicomImage(run, input)])
        one.images = NSSet(array: [DicomImage(one, input)])
        precondition(SelectionMovieExport().exportSeries(of: [DicomImage(run, input), DicomImage(run, input), DicomImage(one, input)],
                                                         to: folder, html: true, browser: nil, seriesPaths: nil))
        let written = FileManager.default.enumerator(atPath: folder)!.compactMap { $0 as? String }
        let jpeg = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: folder + "/" + written.first { $0.hasSuffix("one_1_2.jpg") || $0.hasSuffix("one_1_1.jpg") }!)))!
        let size = extent(jpeg)
        precondition(jpeg.pixelsWide == 400 && jpeg.pixelsHigh == 400 && abs(size.across - 200) <= 1 && abs(size.down - 200) <= 1,
                     "\(input): a disc is \(size) in a JPEG of \(jpeg.pixelsWide) × \(jpeg.pixelsHigh)")
    }
    let previous = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("previous.mp4")
    try Data("previous".utf8).write(to: previous)

    // A folder that cannot be made: the pages of a medium fail, off the main thread.
    let nowhere = previous.path + "/medium", files = NSMutableArray(array: [DicomImage(first, "7"), DicomImage(first, "7")])
    nonisolated(unsafe) let objects = files, burner = Burner()
    alerts = 0
    precondition(!offMain { SelectionMovieExport().exportSeries(of: objects.map { $0 as! DicomImage }, to: nowhere, html: true, browser: nil, seriesPaths: nil) })
    precondition(alerts == 1 && served == true, "the alert of an export off the main thread holds the main queue")
    (alerts, served) = (0, nil)
    precondition(!offMain { burner.addHTMLPages(to: nowhere, of: objects) }, "a burn goes on without the pages, and the user said stop")
    precondition(alerts == 1 && served == true && buttons == ["Stop", "Continue Without HTML Pages"], "\(buttons)")
    response = .alertSecondButtonReturn
    precondition(offMain { burner.addHTMLPages(to: nowhere, of: objects) } && alerts == 2)
    // Nothing of it can be read: no page, and the same question.
    nonisolated(unsafe) let corrupt = NSMutableArray(array: [DicomImage(lost, "corrupt")])
    let medium = CommandLine.arguments[4]
    precondition(offMain { burner.addHTMLPages(to: medium, of: corrupt) } && alerts == 3 && notices.count == 2)
    precondition(offMain { burner.addHTMLPages(to: medium, of: NSMutableArray()) } && alerts == 3)
    (response, alerts) = (.alertFirstButtonReturn, 0)
    signal(SIGXFSZ, SIG_IGN)
    var limit = rlimit(rlim_cur: 32, rlim_max: 32)
    precondition(setrlimit(RLIMIT_FSIZE, &limit) == 0)
    SelectionMovieExport().writeMovie(to: previous.path, images: [raster(), raster()], framesPerSecond: 7)
    let bytes = try Data(contentsOf: previous)
    precondition(bytes == Data("previous".utf8) && alerts == 1)
 }
}
'''
program = program.replace('PAGES', pages)


class Links(HTMLParser):
    def __init__(self, page):
        super().__init__()
        self.page = page

    def handle_starttag(self, tag, attrs):
        for key, value in attrs:
            if key in ('href', 'src'):
                linked = self.page.parent / unquote(value)
                assert linked.is_file(), (self.page, value, linked)
                assert ' ' not in value and '&' not in value, value


with tempfile.TemporaryDirectory(prefix='media-selection-') as directory:
    tmp = Path(directory)
    templates, output, holed, nothing, discs = tmp / 'templates', tmp / 'export', tmp / 'holed', tmp / 'nothing', tmp / 'discs'
    (templates / 'html-extra').mkdir(parents=True)
    (templates / 'html-extra/style.css').touch()
    for folder in (output, holed, nothing, discs):
        folder.mkdir()
    for item in (root / 'Horos/Resources').glob('QTExport*Template.html'):
        shutil.copy(item, templates)
    (tmp / 'main.swift').write_text(program)
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', *module_flags('IsiXDatabase', tmp / 'modules'),
                    str(tmp / 'main.swift'), str(sources / 'MainActorCallbacks.swift'), str(sources / 'MissingPixelsReason.swift'),
                    str(root / 'Modules/IsiXImaging/Sources/KeptWindow.swift'),
                    str(root / 'Modules/IsiXImaging/Sources/Display/SquarePixels.swift'), '-o', str(tmp / 'run')], check=True)
    subprocess.run([str(tmp / 'run'), str(templates), str(output), str(holed), str(nothing), str(discs)], check=True, timeout=45)
    pages = list(output.rglob('*.html'))
    assert len(pages) == 5, pages
    for page in pages:
        text = page.read_text()
        assert 'Sá &lt;A&gt; &amp; &quot;T&quot;' in text
        if page.parent != output:
            assert 'M &lt;1&gt; &amp; &#39;x&#39;' in text
        Links(page).feed(text)
    docs = list(output.rglob('*.pdf'))
    assert len(docs) == 6, docs
    assert len([p for p in docs if p.read_bytes() in [(templates / f'{n}.pdf').read_bytes() for n in range(1, 4)]]) >= 3
    rates = []
    for path in output.rglob('*.mp4'):
        assert path.read_bytes()[4:12].startswith(b'ftyp') and path.read_bytes()[8:12] != b'qt  '
        rates.append(subprocess.check_output(['ffprobe', '-loglevel', 'error', '-select_streams', 'v',
                                              '-show_entries', 'stream=r_frame_rate', '-of', 'csv=p=0', str(path)], text=True).strip())
    assert sorted(rates) == ['13/1', '7/1'], rates
    movies = list(holed.rglob('*.mp4'))
    frames = [subprocess.check_output(['ffprobe', '-loglevel', 'error', '-select_streams', 'v', '-count_frames', '-show_entries',
                                       'stream=nb_read_frames', '-of', 'csv=p=0', str(path)], text=True).strip() for path in movies]
    assert frames == ['2'], frames
    # The one patient something was read of, named as written.
    assert [unicodedata.normalize('NFC', p.name) for p in holed.iterdir() if p.is_dir() and p.name != 'html-extra'] == ['Иванов_Иван'], list(holed.iterdir())
    assert unicodedata.normalize('NFC', str(movies[0].relative_to(holed))) == 'Иванов_Иван/КТ_грудной_клетки__3/Лёгкие_1_1.mp4', movies
    assert not list(holed.rglob('*.pdf')) and not list(nothing.iterdir())
    for page in holed.rglob('*.html'):
        Links(page).feed(page.read_text())
    for path in discs.rglob('*.mp4'):
        size = subprocess.check_output(['ffprobe', '-loglevel', 'error', '-select_streams', 'v', '-show_entries', 'stream=width,height',
                                        '-of', 'csv=p=0', str(path)], text=True).strip()
        assert size == '400,400', size
        shown = next(page.read_text() for page in path.parent.rglob('*.html') if '<video' in page.read_text())
        assert 'width="400"' in shown and 'height="415"' in shown, shown
    assert len(list(discs.rglob('*.mp4'))) == 2
    print('PASS: six documents, two patients, mixed series, escaped links, H.264 MP4 at 7 and 13 fps, writer limit kept the previous movie, '
          'what cannot be read is left out and listed, and a burn without its pages is asked about; a disc is round with any spacing')
