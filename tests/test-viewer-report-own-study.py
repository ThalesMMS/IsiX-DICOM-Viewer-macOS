#!/usr/bin/env python3
"""A viewer's report actions act on the viewer's study, in that study's own database.

The Delete Report and Report items of a 2D viewer, and its templates pop-up,
used to send the browser's -deleteReport: and -generateReport:, which act on the
study selected in the browser and decide between a local and a shared database
by the database the browser shows. With another study selected, the viewer
deleted or opened that study's report; with the viewer on a study of a shared
database beside a browser on a local database, the server was not told of a
deleted report, the local copy of an existing report was not refreshed from its
SR and a new report went into the local database's reports folder.

The real report actions of StudyReports.swift, the viewer's actions of
ViewerImageExporter.swift, the browser's actions of
BrowserController+ReportImport.swift and RemoteDicomDatabase.database(of:) are
compiled against doubles of the databases, their contexts, the studies, the
alerts and the report generator. With TextEdit reports (no Word, no Pages and no
document opened: the workspace is a double), it is checked that:

* a viewer of a local study, with another study selected in the browser,
  deletes and creates its own study's report, in its database's reports folder,
  and leaves the selected study's report alone;
* a viewer of a study of a shared database, beside a browser on a local
  database, tells the shared database the report it deleted, refreshes an
  existing report from its SR through the shared database before opening it,
  and creates a new one in the shared database's TEMP.noindex folder; a study
  of an independent database of the shared one goes through the main database;
* the browser's own actions keep acting on the selected study, in the database
  the browser shows, local or shared;
* the panel of Attach existing report names the patient and the date of the study
  that receives the file;
* the six items of File > Report in the main menu, whose target is the browser,
  act on the study of the image window in front (a 2D viewer, or an MPR or
  PET-CT window, which are not viewers) while the browser selects another
  study, also with the browser on another database, and are enabled for that
  study; without a study there, they do nothing;
* with the database window in front, and for the menu of the list, the toolbar
  and a plugin, which send no item of the main menu, they act on the selection;
* the images inserted into the report of the window's study are never those
  selected in the browser;
* the question before a deletion names the patient and the date of the study;
* a report the editor made a package, for a picture, opens and is deleted there;
* when the file of a report is lost and its SR has a copy, the copy is offered
  before a new report, recovered and opened; Cancel, or a copy that cannot be
  recovered, changes nothing; without a copy, or with the report on a volume that
  is out, a new report is what is offered;
* with an editor of new reports that is not installed, a PDF, an RTF, a Pages
  document and a web address open, and only a new report says that it is needed;
* with a report plugin, a document or a web address it gives no date for opens in
  its application and is deleted with the study's association, and a report it
  dates is opened and deleted by the plugin, also when the study has a document;
  the person is told of a report the plugin did not delete, and only then;
* a document two studies have as their report, as studies of one order had when
  its name did not say the study, stays until the second one drops it.

No app, no network and no DICOM file are needed.

    python3 tests/test-viewer-report-own-study.py [<git revision>]
"""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

sys.path.insert(0, str(Path(__file__).resolve().parent))
import objc_exception_guards  # noqa: E402
from isix_modules import module_flags  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SKIPPED = 2
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def read(path):
    if len(sys.argv) > 1:
        return subprocess.check_output(['git', '-C', str(ROOT), 'show', sys.argv[1] + ':' + path]).decode('utf-8')
    return (ROOT / path).read_text(encoding='utf-8')


def member(source, signature):
    """A declaration of Swift, from the line of `signature` through its closing brace."""
    at = source.rindex('\n', 0, source.index(signature)) + 1
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


def members(source, signatures):
    """The members of `signatures` that `source` has; a revision may lack some."""
    return ''.join(member(source, signature) for signature in signatures if signature in source)


# What the real sources ask of the parts of the application not brought here.
DOUBLES = r'''
import AppKit
import CoreData
import IsiXDatabase
import UniformTypeIdentifiers

/// What the user was asked before a report was deleted.
nonisolated(unsafe) var questions: [String] = []

/// What the panel that chooses the file of a report said.
nonisolated(unsafe) var panelMessages: [String] = []

/// What happened, in order: deletions told to servers, refreshes, reports made and opened.
nonisolated(unsafe) var events: [String] = []

class DicomDatabase: NSObject {
    let name: String
    let folder: String
    var managedObjectContext: NSManagedObjectContext?
    var mainDatabase: Any?
    init(_ name: String, _ folder: String) { self.name = name; self.folder = folder }
    func isMainDatabase() -> Bool { mainDatabase == nil }
    func isLocal() -> Bool { true }
    var isReadOnly = false
    func uniquePathForNewDataFile(withExtension ext: String) -> String? { (folder as NSString).appendingPathComponent("new." + ext) }
    var baseDirPath: String? { folder }
    func reportsDirPath() -> String? { (folder as NSString).appendingPathComponent("REPORTS") }

    /// The report the SR holds, extracted to a file of its own.
    static func extractReportSR(_ source: String?, contentDate: Date?) -> String? {
        guard let source else { return nil }
        let extracted = source + ".extracted"
        try? FileManager.default.removeItem(atPath: extracted)
        try? FileManager.default.copyItem(atPath: source, toPath: extracted)
        return extracted
    }
}

final class RemoteDicomDatabase: DicomDatabase {
    override func isLocal() -> Bool { false }
    func object(_ object: NSManagedObject?, setValue value: Any?, forKey key: String?) {
        events.append("\(name) told \((object as? DicomStudy)?.name ?? "nil") \(key ?? "nil") = \(value.map { "\($0)" } ?? "nil")")
    }
    func refreshCacheData(for image: DicomImage) -> String? {
        events.append("\(name) refreshed \(image.path)")
        return image.path
    }
}

/// The context of a database, which knows that database.
final class N2ManagedObjectContext: NSManagedObjectContext {
    weak var database: DicomDatabase?
}

final class DicomImage: NSObject {
    let path: String
    init(_ path: String) { self.path = path }
    var date: Date? { nil }
    func inDatabaseFolder() -> NSNumber? { true }
    func completePathResolved() -> String? { path }
    func image() -> NSImage? { let image = NSImage(size: NSSize(width: 1, height: 1)); image.accessibilityDescription = path; return image }
    func imageWithPixels() -> NSImage? { image() }
}

@objc(DicomStudy)
final class DicomStudy: NSManagedObject {
    var name: String?
    @NSManaged var reportURL: String?
    var sr: DicomImage?
    var date: Date?
    var lockedStudy: NSNumber?
    var studyInstanceUID: String? { name.map { "uid " + $0 } }
    func writeReportAsDicom(atPath path: String?, fromItsSR: Bool) throws {
        events.append("DICOM PDF of \(name ?? "nil")")
        path.map { _ = FileManager.default.createFile(atPath: $0, contents: Data()) }
    }
    func writeReportPDF(atPath path: String?, fromItsSR: Bool) throws { events.append("PDF of \(name ?? "nil")") }
    func reportImage() -> DicomImage? { sr }
    var hasArchivedReport: Bool { sr != nil }
    /// What test-report-image-insertion.py follows.
    func archiveReportAsDICOMSR() {}
}

/// The copy of the SR, in the reports folder.
struct DatabaseReportConsistency {
    nonisolated(unsafe) static var recovers = true
    let database: DicomDatabase
    func recoverReport(of study: DicomStudy) -> Bool {
        guard Self.recovers, let sr = study.sr else { return false }
        let file = database.reportsDirPath()! + "/recovered.rtf"
        try? FileManager.default.removeItem(atPath: file)
        try! FileManager.default.copyItem(atPath: sr.path, toPath: file)
        study.reportURL = file
        return true
    }
}

final class DicomSeries: NSObject {
    var study: DicomStudy?
}

enum HorosAlertPanel {
    static let defaultResponse = 1, alternateResponse = 0, otherResponse = -1
    nonisolated(unsafe) static var answer = defaultResponse
    @discardableResult
    static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        events.append("alert: " + message)
        return defaultResponse
    }
    static func runInformational(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        questions.append(message)
        return answer
    }
    @discardableResult
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        run(title: title, message: message, defaultButton: defaultButton, alternateButton: alternateButton, otherButton: otherButton)
    }
}

extension NSException { func printStackTrace() -> String { "" } }
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
func HorosReplaceReportFile(_ source: String?, _ destination: String?, _ error: inout NSError?) -> Bool {
    guard let source, let destination else { return false }
    try? FileManager.default.removeItem(atPath: destination)
    return (try? FileManager.default.copyItem(atPath: source, toPath: destination)) != nil
}
func HorosCleanReportExtractionParent(_ path: String?) {}

/// The filter of a report plugin, which knows the reports of the studies named.
final class PluginReports: NSObject {
    var known: Set<String> = [], deletes = true
    private func name(_ study: Any?) -> String { (study as? DicomStudy)?.name ?? "nil" }
    @objc(createReportForStudy:) func create(_ study: Any?) -> Bool { events.append("plugin opened " + name(study)); return true }
    @objc(deleteReportForStudy:) func delete(_ study: Any?) -> Bool {
        events.append("plugin asked to delete " + name(study))
        if deletes { known.remove(name(study)) }
        return deletes
    }
    @objc(reportDateForStudy:) func date(_ study: Any?) -> Any? { known.contains(name(study)) ? Date() : nil }
}

enum PluginManager {
    static func startProtectForCrash(withFilter filter: AnyObject?) {}
    static func endProtectForCrash() {}
}

enum ReportTemplateMenu {
    static func templateName(for sender: Any?) -> String? { nil }
}

enum WordReportAutomation {
    static func requestConsent(_ completion: @escaping (Error?) -> Void) { completion(nil) }
}

/// The report generator: a TextEdit report in the destination folder.
final class Reports: NSObject {
    func setTemplateName(_ name: String?) {}
    @discardableResult
    func createNewReport(_ study: DicomStudy?, destination: String, type: Int32) -> Bool {
        guard let study else { return false }
        try? FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
        let file = (destination as NSString).appendingPathComponent((study.name ?? "nil") + ".rtf")
        FileManager.default.createFile(atPath: file, contents: Data("{\\rtf1 new}".utf8))
        study.reportURL = file
        events.append("created \(study.name ?? "nil") in \(destination)")
        return true
    }
}

/// The workspace: what would open, without opening it.
enum Workspace {
    static func open(_ url: URL) -> Bool {
        events.append("opened " + url.lastPathComponent)
        return true
    }
    /// An existing report, which the real one opens in Pages when it is a
    /// Pages document and as the user opens it otherwise.
    static func openReport(atPath path: String) -> Bool { open(URL(fileURLWithPath: path)) }
    static func urlForApplication(withBundleIdentifier identifier: String) -> URL? { nil }
}

extension Notification.Name {
    static let OsirixReportModeChanged = Notification.Name("OsirixReportModeChanged")
    static let OsirixDeletedReport = Notification.Name("OsirixDeletedReport")
}

extension UserDefaults {
    static func dateTimeFormatter() -> DateFormatter! {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}

/// The application, with the window in front the check gives it.
final class App: NSApplication {
    var front: NSWindow?
    override var mainWindow: NSWindow? { front }
}

/// The open and the save panel, answered at once.
@MainActor final class FilePanel {
    var title = "", prompt = "", message = "", nameFieldStringValue = "", allowedContentTypes: [UTType] = []
    var canSelectHiddenExtension = false, canChooseFiles = false, canChooseDirectories = false, allowsMultipleSelection = false
    var treatsFilePackagesAsDirectories = false
    var url: URL? { URL(fileURLWithPath: "/chosen.rtf") }
    func runModal() -> NSApplication.ModalResponse {
        if !message.isEmpty { panelMessages.append(message) }
        return .OK
    }
}

enum StudyDocumentError {
    static func raisingForObjectiveC<T>(_ conversion: () throws -> T) -> T { try! conversion() }
}

enum IngestPreset { case generated }
struct DatabaseIngest {
    static let process = DatabaseIngest()
    func index(_ paths: [String], preset: IngestPreset, in database: DicomDatabase) { events.append("\(paths.count) indexed in \(database.name)") }
}

enum BrowserObjC {
    static func literallyEqual(_ a: String, _ b: String) -> Bool { a == b }
}

struct ExportWorkspace {
    static let figures = ExportWorkspace()
    func location() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("figures-" + UUID().uuidString) }
}

/// The insertion into Pages and Word: the names of the pictures it is given.
enum ReportImageInsertion {
    enum Kind { case document, unsupported }
    nonisolated(unsafe) static var pictures: [String] = []
    static func kind(ofReportPath path: String) -> Kind { path.hasSuffix(".rtf") ? .document : .unsupported }
    static func writeJPEG(_ image: NSImage, to path: String) -> Bool { pictures.append(image.accessibilityDescription ?? "nil"); return true }
    static func insert(reportPath: String, sources: [String]) -> Bool {
        events.append("inserted \(pictures.joined(separator: ", ")) into \((reportPath as NSString).lastPathComponent)")
        return true
    }
    static func lastErrorMessage() -> String { "" }
}

final class Outline {
    func reloadData() {}
}

@MainActor final class OpenReports {
    var watched: [String] = []
    func watch(_ study: DicomStudy, replacing archives: Set<String> = []) { watched.append(study.name ?? "nil") }
    func forget(_ study: DicomStudy) { watched.removeAll { $0 == study.name } }
}

@MainActor final class BrowserController: NSObject {
    var database: DicomDatabase?
    var selected: AnyObject?
    var horos_databaseOutline: Outline? = Outline()
    var horos_reportTemplatesListPopUpButton: NSPopUpButton?
    lazy var reports = StudyReports(browser: self)
    lazy var browserToolbar = BrowserToolbar(browser: self)
    func databaseSelection() -> [Any]? { [selected].compactMap { $0 } }
    /// The thumbnails of the selected study.
    func files(forDatabaseMatrixSelection objects: NSMutableArray, onlyImages: Bool) -> [Any]? {
        (selected as? DicomStudy).map { objects.add(DicomImage("thumbnail of " + ($0.name ?? "nil"))) }
        return nil
    }
}

/// The validation by the selection of the list, which has its own tests.
@MainActor final class BrowserToolbar {
    unowned let browser: BrowserController
    init(browser: BrowserController) { self.browser = browser }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { (browser.selected as? DicomStudy)?.reportURL != nil }
}

@objc extension BrowserController {
@@BROWSER@@
}

@MainActor final class ProcessGraph {
    var currentBrowser: BrowserController?
}

final class ImageView {
    let shown: String
    init(_ shown: String) { self.shown = shown }
    func nsimage(_ original: Bool) -> NSImage? { DicomImage(shown).image() }
}

@MainActor final class ViewerController: NSWindowController {
    static var frontmost: ViewerController?
    static func frontMostDisplayed2DViewer() -> ViewerController! { frontmost }
    var study: DicomStudy?
    func currentStudy() -> DicomStudy! { study }
    func imageView() -> ImageView! { study.map { ImageView("image of " + ($0.name ?? "nil")) } }
}

/// The MPR and the curved MPR, which do not say their study: their viewer does.
@MainActor class Window3DController: NSWindowController {
    var from: ViewerController?
    func viewer() -> ViewerController! { from }
    func currentStudy() -> DicomStudy! { nil }
}

/// The PET-CT, the volume and the orthogonal MPR windows, which say it.
@MainActor final class PETCTViewer: Window3DController {
    override func currentStudy() -> DicomStudy! { from?.currentStudy() }
}

@MainActor final class ViewerImageExporter {
    let viewer: ViewerController
    let processGraph: ProcessGraph
    init(viewer: ViewerController, processGraph: ProcessGraph) { self.viewer = viewer; self.processGraph = processGraph }
    static func refreshReportToolbarIcon(of viewer: ViewerController) {}
@@VIEWER@@
}

extension RemoteDicomDatabase {
@@SHARED@@
}

@@FILESCOPE@@

@MainActor final class StudyReports {
    unowned let browser: BrowserController
    let openReports = OpenReports()
    init(browser: BrowserController) { self.browser = browser }
    var reportsMode = 1
    static let plugin = PluginReports()
    var selectedReportPlugin: Bundle? { reportsMode == 3 ? .main : nil }
    static func filter(of plugin: Bundle) -> AnyObject? { Self.plugin }
    var firstSelectedItem: AnyObject? { browser.selected }
    func singleUnlockedLocalStudy() -> DicomStudy? { browser.selected as? DicomStudy }
    func convertsItsSR(of study: DicomStudy?) -> Bool { false }
    static func attach(_ path: String?, toStudyWithUID uid: String?, in database: DicomDatabase?) throws {
        events.append("attached to \(uid ?? "nil") in \(database?.name ?? "nil")")
    }
    func updateToolbarIconSoon() {}
    func updateToolbarIcon() {}
    // No report here is opened a second time from another index, which
    // test-shared-report-after-index-update.py does.
    func documentOpened(of study: DicomStudy) -> (file: String, keeps: Bool)? { nil }
    static func associate(_ file: String, with study: DicomStudy, in database: DicomDatabase?) {}
    static func archive(of study: DicomStudy?) -> String { "" }
@@REPORTS@@
}
'''

DRIVER = r'''
import AppKit
import CoreData

func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); exit(1) } }

let root = CommandLine.arguments[1]
let model: NSManagedObjectModel = {
    let entity = NSEntityDescription()
    entity.name = "Study"
    entity.managedObjectClassName = NSStringFromClass(DicomStudy.self)
    let report = NSAttributeDescription()
    report.name = "reportURL"
    report.attributeType = .stringAttributeType
    report.isOptional = true
    entity.properties = [report]
    let model = NSManagedObjectModel()
    model.entities = [entity]
    return model
}()

/// A database, with a context of its own over a store of the model.
func database<D: DicomDatabase>(_ made: D) -> D {
    let context = N2ManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
    context.persistentStoreCoordinator = coordinator
    context.database = made
    made.managedObjectContext = context
    try? FileManager.default.createDirectory(atPath: made.reportsDirPath()!, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(atPath: made.folder + "/TEMP.noindex", withIntermediateDirectories: true)
    return made
}

/// A study of `database`, with a report in `folder` (and its SR) when `folder` is given.
func study(_ name: String, of database: DicomDatabase, reportIn folder: String? = nil) -> DicomStudy {
    let study = DicomStudy(entity: model.entities[0], insertInto: database.managedObjectContext)
    study.name = name
    if let folder {
        let file = (folder as NSString).appendingPathComponent(name + ".rtf")
        FileManager.default.createFile(atPath: file, contents: Data("{\\rtf1 old}".utf8))
        study.reportURL = file
        let sr = (database.folder as NSString).appendingPathComponent(name + "-sr.rtf")
        FileManager.default.createFile(atPath: sr, contents: Data("{\\rtf1 from the SR}".utf8))
        study.sr = DicomImage(sr)
    }
    return study
}

func exists(_ path: String?) -> Bool { path.map { FileManager.default.fileExists(atPath: $0) } ?? false }
func contents(_ path: String?) -> String { path.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? "" }

@MainActor
func run() {
    let local = database(DicomDatabase("local", root + "/local"))
    let shared = database(RemoteDicomDatabase("shared", root + "/shared"))
    let graph = ProcessGraph()
    let browser = BrowserController()
    graph.currentBrowser = browser
    let viewer = ViewerController()
    let exporter = ViewerImageExporter(viewer: viewer, processGraph: graph)

    // A viewer of a local study while the browser selects another study of the same database.
    browser.database = local
    let a = study("A", of: local, reportIn: local.reportsDirPath())
    let b = study("B", of: local, reportIn: local.reportsDirPath())
    let fileA = a.reportURL, fileB = b.reportURL
    browser.selected = b
    viewer.study = a
    events = []
    exporter.deleteReport(nil)
    check(a.reportURL == nil && !exists(fileA), "the viewer did not delete its own study's report")
    check(b.reportURL == fileB && exists(fileB), "the viewer deleted the report of the study the browser selects")
    exporter.generateReport(nil)
    check(events == ["created A in \(local.reportsDirPath()!)/"],
          "the viewer did not create its own study's report in its database's reports folder: \(events)")
    check(b.reportURL == fileB, "the viewer touched the selected study's report")

    // A viewer of a study of a shared database beside a browser on the local database.
    let r = study("R", of: shared, reportIn: shared.folder + "/TEMP.noindex")
    let fileR = r.reportURL
    viewer.study = r
    events = []
    exporter.generateReport(nil)
    check(events == ["shared refreshed \(r.sr!.path)", "opened R.rtf"],
          "the viewer's shared report was not refreshed from its SR through the shared database, then opened: \(events)")
    check(contents(fileR).contains("from the SR"), "the local copy of the shared report was not replaced by the SR's")
    check(browser.reports.openReports.watched.contains("R"), "the shared report opened is not watched")
    events = []
    exporter.deleteReport(nil)
    check(events == ["shared told R reportURL = nil"], "the shared database was not told the report the viewer deleted: \(events)")
    check(r.reportURL == nil && !exists(fileR), "the viewer did not delete its shared study's report")
    check(b.reportURL == fileB && exists(fileB), "the viewer of a shared study deleted the selected local study's report")
    events = []
    exporter.generateReport(nil)
    check(events == ["created R in \(shared.folder)/TEMP.noindex/"],
          "the viewer's new shared report was not made in the shared database's TEMP.noindex folder: \(events)")

    // A study of an independent database of the shared one: through the main database.
    let independent = database(RemoteDicomDatabase("independent", root + "/independent"))
    independent.mainDatabase = shared
    let i = study("I", of: independent, reportIn: shared.folder + "/TEMP.noindex")
    viewer.study = i
    events = []
    exporter.deleteReport(nil)
    check(events == ["shared told I reportURL = nil"], "a study of an independent database was not told through the main database: \(events)")

    // The browser's own actions: the selected study, in the database the browser shows.
    events = []
    browser.deleteReport(nil)
    check(b.reportURL == nil && !exists(fileB), "the browser did not delete its selected study's report")
    browser.generateReport(nil)
    check(events == ["created B in \(local.reportsDirPath()!)/"], "the browser did not create its selected study's report: \(events)")
    browser.database = shared
    let s = study("S", of: shared)
    browser.selected = s
    events = []
    browser.generateReport(nil)
    check(events == ["created S in \(shared.folder)/TEMP.noindex/"], "the browser on the shared database did not create in TEMP.noindex: \(events)")
    events = []
    browser.deleteReport(nil)
    check(events == ["shared told S reportURL = nil"], "the browser on the shared database did not tell it the deleted report: \(events)")

    // A picture made the document a package beside the file the index has: it opens, and is what is deleted.
    browser.database = local
    let moved = study("M", of: local, reportIn: local.reportsDirPath()), package = moved.reportURL! + "d"
    try? FileManager.default.removeItem(atPath: moved.reportURL!)
    try? FileManager.default.createDirectory(atPath: package, withIntermediateDirectories: false)
    browser.selected = moved
    events = []
    browser.generateReport(nil)
    check(events == ["opened M.rtfd"], "the document that became a package was not opened: \(events)")
    moved.reportURL = local.reportsDirPath()! + "/M.rtf"
    browser.deleteReport(nil)
    check(moved.reportURL == nil && !exists(package), "the package stayed when the report was deleted")

    // The file of a report is lost, and its SR has a copy of it.
    let lost = study("L", of: local, reportIn: local.reportsDirPath()), copy = lost.sr, document = lost.reportURL!
    browser.selected = lost
    func button(_ answer: Int) -> [String] {
        try? FileManager.default.removeItem(atPath: lost.reportURL!)
        (events, questions, HorosAlertPanel.answer) = ([], [], answer)
        browser.generateReport(nil)
        HorosAlertPanel.answer = HorosAlertPanel.defaultResponse
        return events
    }
    check(button(HorosAlertPanel.alternateResponse) == [] && lost.reportURL == document && questions.count == 1 && questions[0].contains("archived copy"),
          "with Cancel the lost report is \(lost.reportURL ?? "none"), after \(events), asked \(questions)")
    DatabaseReportConsistency.recovers = false
    check(button(HorosAlertPanel.defaultResponse).allSatisfy { $0.hasPrefix("alert: ") } && events.count == 1 && lost.reportURL == document,
          "a copy that cannot be recovered: \(events), and the report is \(lost.reportURL ?? "none")")
    DatabaseReportConsistency.recovers = true
    browser.reports.openReports.watched = []
    check(button(HorosAlertPanel.defaultResponse) == ["opened recovered.rtf"] && contents(lost.reportURL).contains("from the SR"),
          "the copy of a lost report was not recovered and opened: \(events), \(contents(lost.reportURL))")
    check(browser.reports.openReports.watched == ["L"], "the report recovered is not watched")
    check(button(HorosAlertPanel.otherResponse) == ["created L in \(local.reportsDirPath()!)/"], "a new report was not made: \(events)")
    lost.sr = nil
    check(button(HorosAlertPanel.defaultResponse) == ["created L in \(local.reportsDirPath()!)/"] && !questions[0].contains("archived copy"),
          "without a copy: \(events), asked \(questions)")
    lost.sr = copy
    lost.reportURL = "/Volumes/not mounted here/L.rtf"
    check(button(HorosAlertPanel.alternateResponse) == [] && !questions[0].contains("archived copy"), "on a volume that is out: \(events), asked \(questions)")

    // Two studies of one order from before the report's name said the study: one file is the report of both.
    for database in [local, shared] {
        browser.database = database
        let folder = database.isLocal() ? database.reportsDirPath()! : database.folder + "/TEMP.noindex"
        let first = study("SAME", of: database, reportIn: folder), second = study("SAME", of: database, reportIn: folder)
        let file = first.reportURL
        browser.selected = first
        browser.deleteReport(nil)
        check(first.reportURL == nil && second.reportURL == file, "\(database.name): the deletion did not act on the selected study alone")
        check(exists(file), "\(database.name): deleting the report of one study removed the file another study has")
        browser.selected = second
        browser.deleteReport(nil)
        check(second.reportURL == nil && !exists(file), "\(database.name): the file stayed when its last study dropped it")
    }
    editors(browser, local, shared)
    reportMenu(browser, local, shared)
    print("ok")
}

/// The report of a study decides who opens and deletes it, and the editor of the preferences who makes one.
@MainActor
func editors(_ browser: BrowserController, _ local: DicomDatabase, _ shared: DicomDatabase) {
    let reports = browser.reports, plugin = StudyReports.plugin
    func open(_ study: DicomStudy) -> [String] { events = []; browser.selected = study; browser.generateReport(nil); return events }
    func delete(_ study: DicomStudy) -> [String] { events = []; browser.selected = study; browser.deleteReport(nil); return events }
    /// A study with a document of this format, or a web address.
    func with(_ report: String) -> DicomStudy {
        let made = study("X", of: local)
        made.reportURL = report.hasPrefix("http") ? report : local.reportsDirPath()! + "/" + report
        if !report.hasPrefix("http") { FileManager.default.createFile(atPath: made.reportURL!, contents: Data("report".utf8)) }
        return made
    }
    browser.database = local
    let formats = ["X.pdf", "X.rtf", "X.pages", "http://reports.test/X"]
    reports.reportsMode = 0 // its editor is not installed
    for format in formats {
        let study = with(format)
        check(open(study) == ["opened " + (format as NSString).lastPathComponent], "without the editor of new reports \(format): \(events)")
        study.reportURL = nil
    }
    check(open(study("N", of: local)).allSatisfy { $0.hasPrefix("alert: ") } && events.count == 1, "a new report without its editor: \(events)")

    reports.reportsMode = 3
    for format in formats {
        let study = with(format), file = study.reportURL
        check(open(study) == ["opened " + (format as NSString).lastPathComponent], "with a plugin that does not know it \(format): \(events)")
        check(delete(study) == [] && study.reportURL == nil && !exists(file), "with a plugin that does not know it, \(format) stayed: \(events)")
    }
    // One of a shared database that was not opened here yet comes from its SR.
    let there = study("T", of: shared, reportIn: shared.folder + "/TEMP.noindex")
    try? FileManager.default.removeItem(atPath: there.reportURL!)
    check(open(there) == ["shared refreshed \(there.sr!.path)", "opened T.rtf"], "a shared document with a plugin that does not know it: \(events)")

    for study in [study("P", of: local), study("Q", of: local, reportIn: local.reportsDirPath())] {
        let file = study.reportURL
        check(open(study) == [study.name == "P" ? "plugin opened P" : "opened Q.rtf"], "before the plugin has a report: \(events)")
        plugin.known = [study.name!]
        check(open(study) == ["plugin opened " + study.name!], "a report of the plugin: \(events)")
        plugin.deletes = false
        check(delete(study).count == 2 && events[0] == "plugin asked to delete " + study.name! && events[1].hasPrefix("alert: "),
              "a report the plugin does not delete: \(events)")
        plugin.deletes = true
        check(delete(study) == ["plugin asked to delete " + study.name!] && study.reportURL == file, "a report the plugin deletes: \(events)")
    }
    // Nothing is left for the plugin to refuse.
    plugin.deletes = false
    check(delete(study("P", of: local)) == ["plugin asked to delete P"], "the deletion of no report is told: \(events)")
    plugin.deletes = true
    reports.reportsMode = 1
}

/// File > Report of the main menu, whose items have the browser as their target.
@MainActor
func reportMenu(_ browser: BrowserController, _ local: DicomDatabase, _ shared: DicomDatabase) {
    let app = NSApp as! App
    let bar = NSMenu(), file = NSMenuItem(), report = NSMenuItem()
    app.mainMenu = bar
    bar.addItem(file)
    file.submenu = NSMenu()
    file.submenu!.addItem(report)
    report.submenu = NSMenu()
    let commands = [#selector(BrowserController.generateReport(_:)), #selector(BrowserController.deleteReport(_:)),
                    #selector(BrowserController.attachExistingReport(_:)), #selector(BrowserController.insertSelectedImagesIntoReport(_:)),
                    #selector(BrowserController.convertReportToPDF(_:)), #selector(BrowserController.convertReportToDICOMSR(_:))]
    let items = commands.map { command in
        let item = report.submenu!.addItem(withTitle: NSStringFromSelector(command), action: command, keyEquivalent: "")
        item.target = browser
        return item
    }
    let (open, delete, attach, insert, toPDF, toDICOM) = (items[0], items[1], items[2], items[3], items[4], items[5])
    func send(_ item: NSMenuItem, from sender: Any?) -> [String] {
        events = []
        questions = []
        panelMessages = []
        ReportImageInsertion.pictures = []
        _ = browser.perform(item.action!, with: sender)
        return events
    }
    func inFront(_ controller: NSWindowController) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        controller.window = window
        window.windowController = controller
        app.front = window
    }
    func enabled() -> [Bool] { items.map { browser.validateMenuItem($0) } }

    let other = database(DicomDatabase("other", root + "/other"))
    let v = study("V", of: local), s = study("S", of: local, reportIn: local.reportsDirPath())
    let elsewhere = study("E", of: other, reportIn: other.reportsDirPath())
    v.date = Date(timeIntervalSince1970: 86400 * 365.25 * 30 + 43200)
    s.date = Date(timeIntervalSince1970: 43200)
    let viewer = ViewerController(), mpr = Window3DController(), petct = PETCTViewer()
    viewer.study = v
    mpr.from = viewer
    petct.from = viewer
    ViewerController.frontmost = viewer

    // The windows on V, in the database the browser shows and beside another; the browser selects another study.
    for (name, front) in [("a 2D viewer", viewer), ("an MPR", mpr), ("a PET-CT", petct)] as [(String, NSWindowController)] {
        for (shown, selected) in [(local, s), (other, elsewhere)] {
            inFront(front)
            browser.database = shown
            browser.selected = selected
            let kept = selected.reportURL
            let new = local.reportsDirPath()! + "/V.rtf"
            v.reportURL = new
            FileManager.default.createFile(atPath: new, contents: Data("{\\rtf1 V}".utf8))
            let context = "with \(name) of V in front and the browser on \(selected.name!) of \(shown.name)"
            check(enabled() == [Bool](repeating: true, count: 6), "a command is disabled \(context): \(enabled())")
            check(send(open, from: open) == ["opened V.rtf"], "Open report \(context): \(events)")
            check(send(attach, from: attach) == ["attached to uid V in local"], "Attach \(context): \(events)")
            check(panelMessages == ["Choose a report to copy into this study. The original file will be kept.\n\nPatient: V\nStudy date: 2000-01-01"],
                  "the panel does not name the patient and the date of the study of the window \(context): \(panelMessages)")
            check(send(insert, from: insert) == ["inserted image of V into V.rtf"], "Insert \(context): \(events)")
            check(send(toPDF, from: toPDF) == ["PDF of V"], "Convert to PDF \(context): \(events)")
            check(send(toDICOM, from: toDICOM) == ["DICOM PDF of V", "1 indexed in local"], "Convert to DICOM PDF \(context): \(events)")
            _ = send(delete, from: delete)
            check(v.reportURL == nil && !exists(new), "Delete report left the report of V \(context)")
            check(selected.reportURL == kept && exists(kept), "Delete report took the report of the selected study \(context)")
            check(questions.count == 1 && questions[0].contains("V") && questions[0].contains("2000-01-01"),
                  "the question does not name the patient and the date of the study: \(questions)")
            // Without a report, whatever the selected study has, there is nothing to convert or to insert into.
            check(enabled() == [true, true, true, false, false, false], "the commands do not follow the study without a report \(context): \(enabled())")
            check(send(open, from: open) == ["created V in \(local.reportsDirPath()!)/"], "Open report made another report \(context): \(events)")
        }
    }

    // What the study of the window does not take, the menu does not offer.
    v.lockedStudy = true
    check(enabled() == [true, true, false, false, true, true], "a locked study takes a document: \(enabled())")
    _ = send(attach, from: attach)
    check(events == [], "a document was attached to a locked study: \(events)")
    v.lockedStudy = nil
    local.isReadOnly = true
    check(enabled() == [Bool](repeating: false, count: 6), "a command writes in a read-only database: \(enabled())")
    local.isReadOnly = false
    let r = study("Shown", of: shared, reportIn: shared.folder + "/TEMP.noindex")
    viewer.study = r
    check(enabled() == [true, true, false, false, true, true], "a study of a shared database takes a document: \(enabled())")
    viewer.study = nil
    check(enabled() == [Bool](repeating: false, count: 6), "a command is enabled for a window without a study: \(enabled())")
    for item in items { check(send(item, from: item) == [] && questions == [], "\(item.title) acted for a window without a study: \(events) \(questions)") }

    // The pictures come from the viewer of the window, not from the thumbnails of the selected study.
    mpr.from = nil
    petct.from = viewer
    viewer.study = v
    final class Opened: Window3DController { var own: DicomStudy?; override func currentStudy() -> DicomStudy! { own } }
    let alone = Opened()
    alone.own = v
    inFront(alone)
    _ = send(insert, from: insert)
    check(ReportImageInsertion.pictures == [] && events.count == 1 && events[0].hasPrefix("alert: "), "pictures of another study were inserted: \(events)")

    // The selection: the database window in front, or a sender that is not an item of the main menu.
    browser.database = local
    browser.selected = s
    let listMenu = NSMenu()
    let listItem = listMenu.addItem(withTitle: "Report", action: open.action, keyEquivalent: "")
    for (name, front, sender) in [("the database window in front", NSWindowController(), nil), ("the menu of the list", viewer, listItem),
                                  ("the toolbar", viewer, NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("Report.icns"))),
                                  ("a plugin", viewer, NSNull())] as [(String, NSWindowController, AnyObject?)] {
        inFront(front)
        let expected = [["opened S.rtf"], [], ["attached to uid S in local"], nil, ["PDF of S"], ["DICOM PDF of S", "1 indexed in local"]]
        for (item, wanted) in zip(items, expected) where item !== delete {
            let answer = send(item, from: name == "a plugin" ? nil : sender ?? item)
            check(wanted == nil ? answer == ["inserted thumbnail of S into S.rtf"] : answer == wanted, "\(item.title) from \(name): \(answer)")
            if item === attach {
                check(panelMessages.count == 1 && panelMessages[0].contains("Patient: S\n") && panelMessages[0].contains("Study date: 1970-01-01"),
                      "the panel from \(name) does not name the patient and the date of the selected study: \(panelMessages)")
            }
        }
        let file = s.reportURL!
        _ = send(delete, from: name == "a plugin" ? nil : sender ?? delete)
        check(s.reportURL == nil && !exists(file) && questions.count == 1 && questions[0].contains("1970-01-01"),
              "Delete report from \(name) did not act on the selected study: \(questions)")
        s.reportURL = file
        FileManager.default.createFile(atPath: file, contents: Data("{\\rtf1 S}".utf8))
    }
}

MainActor.assumeIsolated {
    _ = App.shared
    run()
}
'''


def main():
    reports = read('Horos/Sources/StudyReports.swift')
    exporter = read('Horos/Sources/ViewerImageExporter.swift')
    browser = read('Horos/Sources/BrowserController+ReportImport.swift')
    remote = read('Horos/Sources/RemoteDicomDatabase.swift')

    taken = members(reports, [
        'private static func study(of item: Any?)', 'private func reportError(', 'private func reportDatabase(of study:',
        'func deleteReport(of study:', 'func generateReport(sender: Any?)', 'private func frontImageWindow(', 'private func study(for sender:',
        'func appliesToFrontImageWindow(', 'func convertToDICOMPDF(', 'func exportReportAsPDF(', 'func deleteReport(sender: Any?)',
        'private static func deletionQuestion(', 'private static func naming(', 'private func isUnlockedAndLocal(', 'private func unlockedLocalStudy(',
        'func attachExistingReport(', 'private func imageInsertionAlert(', 'func insertSelectedImages(', 'private func renderedJPEGPaths(',
        # The actions of a revision that knew only the selection.
        'func deleteSelectedReport()', 'func convertSelectionToDICOMPDF()', 'func exportSelectedReportAsPDF()', 'func attachReport(atPath path:',
        'private func handler(ofReportOf study:', 'private func isPluginReport(of study:', 'private func hasDocument(_ study:', 'private func createWithPlugin(',
        'func generateReport(of study:', 'private func reportModeChanged()', 'private func openOrCreateReport(',
        'private func refreshSharedReport(', 'private func createWordReport(', 'private func askAboutLostReport(', 'private func openRecoveredReport(',
    ])
    # The double of the workspace stands for NSWorkspace.shared: nothing opens.
    taken = taken.replace('NSWorkspace.shared.', 'Workspace.').replace('NSOpenPanel()', 'FilePanel()').replace('NSSavePanel()', 'FilePanel()')
    filescope = members(reports, ['private func objcSendBool(', 'private func objcSendObject(', 'private func objcClassOf(', 'private struct FrontImageWindow'])
    viewer = members(exporter, ['func deleteReport(_ sender: Any?)', 'func generateReport(_ sender: Any?)'])
    forwards = members(browser, ['func deleteReport(_ sender: Any!)', 'func generateReport(_ sender: Any!)', 'func convertReportToDICOMSR(',
                                 'func convertReportToPDF(', 'func attachExistingReport(', 'func insertSelectedImagesIntoReport('])
    forwards += members(read('Horos/Sources/BrowserController+Menus.swift'), ['func validateMenuItem(_ menuItem: NSMenuItem) -> Bool'])
    shared = members(remote, ['static func database(of object: NSManagedObject?)'])
    if not viewer or not forwards:
        print('FAIL: the report actions of the viewer or of the browser are missing')
        return 1
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return SKIPPED

    doubles = (DOUBLES.replace('@@BROWSER@@', forwards).replace('@@VIEWER@@', viewer).replace('@@SHARED@@', shared)
               .replace('@@FILESCOPE@@', filescope).replace('@@REPORTS@@', taken))
    with tempfile.TemporaryDirectory(prefix='horos-viewer-report-') as directory:
        work = Path(directory)
        files = {'guards.swift': 'import Foundation\n' + objc_exception_guards.STAND_IN, 'doubles.swift': doubles, 'main.swift': DRIVER}
        for name, text in files.items():
            (work / name).write_text(text, encoding='utf-8')
        flags = module_flags('IsiXDatabase', work / 'modules')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-module-cache-path', str(work / 'cache'),
                                *flags, *(str(work / name) for name in files), '-o', str(work / 'check')],
                               capture_output=True, text=True, timeout=300)
        if built.returncode:
            print('FAIL: the report actions do not compile with their doubles\n' + built.stderr[-3000:])
            return 1
        data = work / 'data'
        data.mkdir()
        run = subprocess.run([str(work / 'check'), str(data)], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout + run.stderr).strip()[-1500:] or f'FAIL: exit {run.returncode}')
            return 1
    print("viewer reports: a viewer deletes, opens and creates its own study's report, whichever study the browser "
          "selects, in the study's own database (the shared one told of a deletion and refreshing an existing report, "
          "through the main database for an independent one; a new one in its TEMP.noindex), and the browser's own "
          'actions keep acting on the selected study in the database it shows; File > Report of the main menu acts on the '
          'study of the image window in front, and otherwise on the selection; a file two studies have as their report '
          'goes with the second deletion; the report of a study, not the editor of the preferences, decides who opens and deletes it')
    return 0


if __name__ == '__main__':
    sys.exit(main())
