#!/usr/bin/env python3
"""What a database drag writes when it is dropped in the Finder, with the real writer.

`Horos/Sources/DatabaseFilePromiseWriter.swift` and `DatabaseDragExport.swift`
are compiled as they are, with doubles of the databases (Core Data in memory),
of the browser, of the image decoder and of the DICOM export core, and their
promises are written to a temporary folder:

* a study of a shared database none of whose files is here is written whole, as
  DICOM and as JPEG: the files are asked of the main database, the only one that
  knows the server, never of the independent one that reads the rows;
* a study of a local database is written from its own files, and no server is
  asked;
* with the protection of the export sheet on and no password, two studies
  dragged together ask once: the password typed protects both, no protection is
  written only when it is chosen, and a cancelled drag writes and shows nothing;
* a study of another local database than the one shown, which a search listed,
  is written from its own; one promise never reads two databases;
* the reports of a study or of a series dragged as DICOM are archived first, on
  the main thread, and the file of the SR goes as it is then; an SR made for a
  study that had none goes along; a JPEG drag and one of a single image ask for
  no report (what is archived, and what is left alone, is StudyReports' own rule);
* what an open viewer changed in the ROIs of a study dragged as DICOM, or of one
  of its series, is saved first, on the main thread, and the file of the ROIs
  goes along, the first ones of the study included; a JPEG drag saves nothing;
* an image that cannot be read makes one alert, with its reason.

No app, no network and no DICOM file are needed. Exit 2 (skipped) without swiftc.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from isix_modules import module_flags

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'

DOUBLES = r'''
import AppKit
import CoreData
import Synchronization
import enum IsiXDatabase.DICOMExportPackage

/// What the doubles were asked, from any thread.
final class Log: Sendable {
    private let lines = Mutex<[String]>([])
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    func take() -> [String] { lines.withLock { lines in defer { lines = [] }; return lines } }
}
let log = Log()

// MARK: Databases

class DicomDatabase: NSObject, @unchecked Sendable {
    let name: String
    var managedObjectContext: NSManagedObjectContext!
    var mainDatabase: Any?
    required init(_ name: String) { self.name = name }
    func isMainDatabase() -> Bool { mainDatabase == nil }
    func isLocal() -> Bool { true }
    func objects(withIDs ids: [Any]?) -> [Any]? {
        (ids ?? []).compactMap { ($0 as? NSManagedObjectID).flatMap { try? managedObjectContext.existingObject(with: $0) } }
    }
    func privateQueueIndependentDatabase() -> Any? {
        let independent = type(of: self).init(name + " independent")
        independent.managedObjectContext = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        independent.managedObjectContext.persistentStoreCoordinator = managedObjectContext.persistentStoreCoordinator
        independent.mainDatabase = self
        return independent
    }
}

final class RemoteDicomDatabase: DicomDatabase, @unchecked Sendable {
    override func isLocal() -> Bool { false }
    /// The server's file, fetched to the cache: only the main database knows the server.
    func cacheData(for image: DicomImage?, maxFiles: Int) -> String? {
        log.add("\(name) cacheData")
        guard isMainDatabase(), let path = image?.path else { return nil }
        try! Data("file".utf8).write(to: URL(fileURLWithPath: path))
        return path
    }
}

nonisolated(unsafe) var open: [DicomDatabase] = []
enum FederatedStudySearch {
    static func database(of item: Any?, shown: DicomDatabase?) -> DicomDatabase? {
        open.first { $0.managedObjectContext === (item as? NSManagedObject)?.managedObjectContext } ?? shown
    }
}

func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ block: () -> Void) {
    if let context { context.performAndWait(block) } else { block() }
}

class Row: NSManagedObject {
    @NSManaged var name: String?
    @objc func xid() -> String? { objectID.uriRepresentation().absoluteString }
    @objc func isDistant() -> Bool { false }
}
@objc(DicomStudy) final class DicomStudy: Row {
    @NSManaged var series: NSSet?
}
@objc(DicomSeries) final class DicomSeries: Row {
    @NSManaged var study: DicomStudy?
    @NSManaged var images: Set<AnyHashable>!
    var id: NSNumber? { 1 }
    var seriesSOPClassUID: String? { "1.2.840.10008.5.1.4.1.1.2" }
    func sortedImages() -> [Any]? { images?.compactMap { $0 as? DicomImage }.sorted { ($0.name ?? "") < ($1.name ?? "") } }
}
@objc(DicomImage) final class DicomImage: Row {
    @NSManaged var series: DicomSeries?
    @NSManaged var path: String?
    var numberOfFrames: NSNumber? { 1 }
    var frameID: NSNumber? { 0 }
    func isImageStorage() -> NSNumber? { true }
    func completePath() -> String? { path }
}

// MARK: The browser and its settings

enum ApplicationPreferences { case addDICOMDIRForExport, encryptsExport, strongZIPEncryption }
protocol PreferenceStore: Sendable { subscript(_ key: ApplicationPreferences) -> Bool { get } }
struct Preferences: PreferenceStore {
    var encrypts = false
    subscript(_ key: ApplicationPreferences) -> Bool { key == .encryptsExport && encrypts }
}
/// The ROIs drawn in the open viewers and not saved yet: saving makes the file of the ROIs of the study.
@MainActor enum ViewerROIAutosave {
    static var drawn: Set<String> = []
    static func saveNow(studiesOf rows: [Any]) {
        let studies = Set(rows.compactMap { ($0 as? DicomStudy) ?? ($0 as? DicomSeries)?.study ?? ($0 as? DicomImage)?.series?.study })
        for study in studies where drawn.remove(study.name ?? "") != nil {
            log.add("ROIs of \(study.name ?? "") saved \(Thread.isMainThread ? "on the main thread" : "elsewhere")")
            let context = study.managedObjectContext!
            let series = DicomSeries(entity: NSEntityDescription.entity(forEntityName: "Series", in: context)!, insertInto: context)
            series.name = "ROIs"; series.study = study
            let saved = DicomImage(entity: NSEntityDescription.entity(forEntityName: "Image", in: context)!, insertInto: context)
            saved.name = "ROI"; saved.series = series
            let images = (study.series?.allObjects as? [DicomSeries] ?? []).flatMap { $0.sortedImages() ?? [] }.compactMap { ($0 as? DicomImage)?.path }
            saved.path = ((images[0] as NSString).deletingLastPathComponent as NSString).appendingPathComponent((study.name ?? "") + "-ROI.dcm")
            try! Data("roi".utf8).write(to: URL(fileURLWithPath: saved.path!))
            try! context.save()
        }
    }
}
/// Archives a report by writing the file of its SR, or by making the SR a study had none of.
final class StudyReports: @unchecked Sendable {
    /// The studies whose report the editor saved after the last check, by name.
    var edited: Set<String> = []
    func archivingReports(of images: [DicomImage]) -> [DicomImage] {
        var made: [DicomImage] = []
        for study in Set(images.compactMap { $0.series?.study }) where edited.remove(study.name ?? "") != nil {
            log.add("archived \(study.name ?? "") \(Thread.isMainThread ? "on the main thread" : "elsewhere")")
            let context = study.managedObjectContext!
            if let report = (study.series?.allObjects as? [DicomSeries])?.first(where: { $0.name == "Report" })?.sortedImages()?.first as? DicomImage {
                try! Data("edited".utf8).write(to: URL(fileURLWithPath: report.path!))
                continue
            }
            let series = DicomSeries(entity: NSEntityDescription.entity(forEntityName: "Series", in: context)!, insertInto: context)
            series.name = "Report"; series.study = study
            let report = DicomImage(entity: NSEntityDescription.entity(forEntityName: "Image", in: context)!, insertInto: context)
            report.name = "SR"; report.series = series
            report.path = ((images[0].path! as NSString).deletingLastPathComponent as NSString).appendingPathComponent((study.name ?? "") + "-SR.dcm")
            try! Data("edited".utf8).write(to: URL(fileURLWithPath: report.path!))
            try! context.save()
            made.append(report)
        }
        return images + made
    }
}
final class BrowserController: @unchecked Sendable {
    let reports = StudyReports()
    var database: DicomDatabase?
    var horos_folderTree: NSMatrix?
    var horos_compressionMatrix: NSMatrix?
    var passwordForExportEncryption: String?
    func childrenArray(_ item: Any?, onlyImages: Bool) -> [Any]? { (item as? DicomStudy)?.series?.allObjects }
    static func databaseObjectXIDsPasteboardTypes() -> [String]? { ["xids"] }
    static func isReportSeries(forFileExport series: DicomSeries?) -> Bool { false }
}

/// What a password protects from: test-zip-encryption-choice.py asks the question of the drop.
final class ZIPEncryptionChoice: NSView { init(width: CGFloat) { super.init(frame: .zero) }; required init?(coder: NSCoder) { nil } }

// MARK: Threads and exceptions

extension Thread {
    var supportsCancel: Bool { get { true } set {} }
    var progress: CGFloat { get { 0 } set {} }
    var status: String? { get { nil } set {} }
}
final class ThreadsManager: Sendable {
    static func `default`() -> ThreadsManager { ThreadsManager() }
    func addThreadAndStart(_ thread: Thread) { thread.start() }
}
enum HorosObjCException {
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}

// MARK: Files

final class DCMPix {
    let path: String?
    var notAbleToLoadImage: Bool { path.flatMap { FileManager.default.contents(atPath: $0) } != Data("file".utf8) }
    init?(path: String?, _ pos: Int, _ tot: Int, _ ptr: UnsafeMutablePointer<Float>?, _ f: Int, _ ss: Int, isBonjour: Bool, imageObj: DicomImage?) {
        self.path = path
    }
    /// In the proportions of the viewer: tests/test-delivered-image.py.
    func deliveredImage() -> NSImage? {
        let image = NSImage(size: NSSize(width: 2, height: 2))
        image.addRepresentation(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false,
                                                 isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: 0, bitsPerPixel: 0)!)
        return image
    }
}
/// The window an image leaves with is that of Export to JPEG, by the same function.
enum SelectionMovieExport {
    static func applyKeptWindow(_ dcmPix: DCMPix, of image: DicomImage) {}
}
final class DCMObject {
    static func object(contentsOfFile path: String?) -> DCMObject? { nil }
    func attributeValue(withName name: String) -> Any? { nil }
}
final class DicomFile {
    init?(_ path: String?) { return nil }
    func pdfImageRep() -> NSPDFImageRep? { nil }
}

// MARK: The DICOM export core

struct DICOMFolderExportRequest: Sendable {
    var location: String
    var files: [String]
    var objects: [NSManagedObjectID]
    var addDICOMDIR: Bool?
    var packaging: DICOMExportPackage
    var folderNaming: [String: Int]?
    var folderTreeTag: Int
    var compressionTag: Int
    var quietErrors = false
}
struct DICOMFolderExportResult { var error: NSError? }
/// Copies the files, or says it was asked for a protected archive.
struct DICOMFolderExport {
    init(preferences: any PreferenceStore) {}
    static func presentError(_ error: NSError) { log.add("alert " + error.localizedDescription) }
    func run(_ request: DICOMFolderExportRequest, in database: DicomDatabase) -> DICOMFolderExportResult {
        guard database.objects(withIDs: request.objects)?.count == request.objects.count else {
            return DICOMFolderExportResult(error: NSError(domain: "export", code: 1, userInfo: [NSLocalizedDescriptionKey: "images of another database"]))
        }
        return write(request)
    }
    private func write(_ request: DICOMFolderExportRequest) -> DICOMFolderExportResult {
        let folder = URL(fileURLWithPath: request.location)
        switch request.packaging {
        case .protectedZIP(let password, _):
            log.add("export quiet \(request.quietErrors) encrypt true password \(password)")
            try! Data(password.utf8).write(to: folder.appendingPathComponent("protected.zip"))
        case .zip:
            fatalError("a drag must never silently create an unprotected ZIP")
        case .folders:
            log.add("export quiet \(request.quietErrors) encrypt false password ")
            for file in request.files {
                try! FileManager.default.copyItem(at: URL(fileURLWithPath: file), to: folder.appendingPathComponent((file as NSString).lastPathComponent))
            }
        }
        return DICOMFolderExportResult(error: nil)
    }
}
'''

DRIVER = r'''
import AppKit
import CoreData

nonisolated(unsafe) var failed = false
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failed = true } }

let base = URL(fileURLWithPath: CommandLine.arguments[1])
let model: NSManagedObjectModel = {
    func attribute(_ name: String) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name; attribute.attributeType = .stringAttributeType; attribute.isOptional = true
        return attribute
    }
    func entity(_ name: String, _ type: AnyClass) -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = name; entity.managedObjectClassName = NSStringFromClass(type)
        return entity
    }
    func relate(_ one: NSEntityDescription, _ many: String, _ other: NSEntityDescription, _ single: String) -> (NSRelationshipDescription, NSRelationshipDescription) {
        let toMany = NSRelationshipDescription(), toOne = NSRelationshipDescription()
        toMany.name = many; toMany.destinationEntity = other; toMany.maxCount = 0; toMany.isOptional = true
        toOne.name = single; toOne.destinationEntity = one; toOne.maxCount = 1; toOne.isOptional = true
        toMany.inverseRelationship = toOne; toOne.inverseRelationship = toMany
        return (toMany, toOne)
    }
    let study = entity("Study", DicomStudy.self), series = entity("Series", DicomSeries.self), image = entity("Image", DicomImage.self)
    let (seriesOfStudy, studyOfSeries) = relate(study, "series", series, "study")
    let (imagesOfSeries, seriesOfImage) = relate(series, "images", image, "series")
    study.properties = [attribute("name"), seriesOfStudy]
    series.properties = [attribute("name"), studyOfSeries, imagesOfSeries]
    image.properties = [attribute("name"), attribute("path"), seriesOfImage]
    let model = NSManagedObjectModel()
    model.entities = [study, series, image]
    return model
}()

/// A main database over a store of its own.
func database<D: DicomDatabase>(_ made: D) -> D {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
    made.managedObjectContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    made.managedObjectContext.persistentStoreCoordinator = coordinator
    open.append(made)
    return made
}

/// A study of one series of three images, whose files are written unless they are only on a server.
func study(_ name: String, of database: DicomDatabase) -> DicomStudy {
    let context = database.managedObjectContext!
    let study = DicomStudy(entity: model.entitiesByName["Study"]!, insertInto: context)
    let series = DicomSeries(entity: model.entitiesByName["Series"]!, insertInto: context)
    study.name = name; series.name = "Series"; series.study = study
    for number in 1...3 {
        let image = DicomImage(entity: model.entitiesByName["Image"]!, insertInto: context)
        image.name = "\(number)"; image.series = series
        image.path = base.appendingPathComponent("\(name)-\(number).dcm").path
        if database.isLocal() { try! Data("file".utf8).write(to: URL(fileURLWithPath: image.path!)) }
    }
    try! context.save()
    return study
}

/// The answers of the user, and how many times he was asked.
final class User: Sendable {
    let asked = Mutex(0)
    let answer: DatabaseDragDecisions.Protection
    init(_ answer: DatabaseDragDecisions.Protection) { self.answer = answer }
}

/// Turns the run loop until `done`, 20 s at most.
@MainActor func wait(until done: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: 20)
    while !done() && Date() < deadline { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
}

/// What the drop of `promise` answered, and the files it left at its destination.
@MainActor func drop(_ promise: (any NSPasteboardWriting)?, at name: String) -> (error: NSError?, files: [String]) {
    guard let promise = promise as? DatabaseFilePromise else { return (NSError(domain: "no promise", code: 0), []) }
    let destination = base.appendingPathComponent(name)
    let answer = Mutex<(done: Bool, error: NSError?)>((false, nil))
    promise.filePromiseProvider(promise, writePromiseTo: destination) { error in answer.withLock { $0 = (true, error as NSError?) } }
    wait { answer.withLock { $0.done } }
    let files = (FileManager.default.enumerator(atPath: destination.path)?.allObjects as? [String] ?? [])
        .filter { !($0 as NSString).pathExtension.isEmpty }.sorted()
    return answer.withLock { $0.done ? ($0.error, files) : (NSError(domain: "no answer", code: 0), files) }
}

@MainActor func run() {
    let browser = BrowserController()
    let shared = database(RemoteDicomDatabase("shared")), local = database(DicomDatabase("local"))

    // A shared study none of whose files is here.
    browser.database = shared
    let asked = Array(repeating: "shared cacheData", count: 3)
    var writer = DatabaseFilePromiseWriter(browser: browser, preferences: Preferences())
    var dropped = drop(writer.promise(forDatabaseObjects: [study("remote", of: shared)], asJPEG: false), at: "shared DICOM")
    var told = log.take()
    check(dropped.error == nil && dropped.files == ["remote-1.dcm", "remote-2.dcm", "remote-3.dcm"],
          "a shared study not here is not written as DICOM: \(dropped)")
    check(told == asked + ["export quiet true encrypt false password "], "the files were not asked of the main database: \(told)")
    dropped = drop(writer.promise(forDatabaseObjects: [study("other", of: shared)], asJPEG: true), at: "shared JPEG")
    told = log.take()
    check(dropped.error == nil && dropped.files.count == 3 && dropped.files.allSatisfy { $0.hasSuffix(".jpg") },
          "a shared study not here is not written as JPEG: \(dropped)")
    check(told == asked, "the files were not asked of the main database for the JPEG: \(told)")

    // A local study: its own files, no server.
    browser.database = local
    let mine = study("mine", of: local)
    writer = DatabaseFilePromiseWriter(browser: browser, preferences: Preferences())
    dropped = drop(writer.promise(forDatabaseObjects: [mine], asJPEG: false), at: "local DICOM")
    told = log.take()
    check(dropped.error == nil && dropped.files == ["mine-1.dcm", "mine-2.dcm", "mine-3.dcm"] && told.count == 1,
          "a local study is not written from its own files: \(dropped) \(told)")

    // Reports saved in the editor and not archived yet.
    let writtenSR = { (folder: String, name: String) in try? String(contentsOf: base.appendingPathComponent(folder).appendingPathComponent(name), encoding: .utf8) }
    let reported = study("reported", of: local)
    let chest = reported.series!.anyObject() as! DicomSeries
    browser.reports.edited = ["reported"]
    dropped = drop(writer.promise(forDatabaseObjects: [reported], asJPEG: true), at: "reported JPEG")
    let one = chest.sortedImages()![0]
    let alone = drop(writer.promise(forDatabaseObjects: [one], asJPEG: false), at: "reported image")
    told = log.take()
    check(dropped.files.count == 3 && alone.files == ["reported-1.dcm"] && browser.reports.edited == ["reported"],
          "a JPEG drag, or one of an image, archives a report: \(dropped) \(alone) \(told)")
    dropped = drop(writer.promise(forDatabaseObjects: [chest], asJPEG: false), at: "reported series")
    told = log.take()
    check(dropped.error == nil && dropped.files == ["reported-1.dcm", "reported-2.dcm", "reported-3.dcm", "reported-SR.dcm"]
          && told.first == "archived reported on the main thread", "the SR made for the study of a series does not go along: \(dropped) \(told)")
    for (dragged, name) in [(reported, "whole"), (reported.series!.first { ($0 as? DicomSeries)?.name == "Report" } as! Row, "report series")] {
        let sr = base.appendingPathComponent("reported-SR.dcm")
        try! Data("former".utf8).write(to: sr)
        browser.reports.edited = ["reported"]
        dropped = drop(writer.promise(forDatabaseObjects: [dragged], asJPEG: false), at: name)
        told = log.take()
        check(dropped.error == nil && writtenSR(name, "reported-SR.dcm") == "edited" && dropped.files.filter { $0 == "reported-SR.dcm" }.count == 1
              && told.first == "archived reported on the main thread", "a report not archived yet leaves as it was, \(name): \(dropped) \(told)")
    }

    // ROIs drawn in an open viewer and not saved yet.
    let measured = study("measured", of: local)
    ViewerROIAutosave.drawn = ["measured"]
    dropped = drop(writer.promise(forDatabaseObjects: [measured], asJPEG: true), at: "measured JPEG")
    check(dropped.files.count == 3 && ViewerROIAutosave.drawn == ["measured"], "a JPEG drag saves the ROIs: \(dropped)")
    _ = log.take()
    dropped = drop(writer.promise(forDatabaseObjects: [measured], asJPEG: false), at: "measured")
    told = log.take()
    check(dropped.error == nil && dropped.files == ["measured-1.dcm", "measured-2.dcm", "measured-3.dcm", "measured-ROI.dcm"]
          && told.first == "ROIs of measured saved on the main thread", "the ROIs of an open viewer do not go along: \(dropped) \(told)")
    ViewerROIAutosave.drawn = ["measured"]
    dropped = drop(writer.promise(forDatabaseObjects: [measured.series!.first { ($0 as? DicomSeries)?.name == "Series" } as! Row], asJPEG: false), at: "measured series")
    check(dropped.error == nil && ViewerROIAutosave.drawn.isEmpty, "a series dragged alone leaves the ROIs of its study unsaved: \(dropped)")
    _ = log.take()

    // Protection without a password, for two studies of one drag.
    let another = study("another", of: local)
    var drags = 0.0
    func protected(_ answer: DatabaseDragDecisions.Protection, _ name: String) -> (dropped: [(error: NSError?, files: [String])], asked: Int, told: [String]) {
        // The mouse event the drag begins with.
        drags += 1
        NSApp.postEvent(NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: drags, windowNumber: 0, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: true)
        _ = NSApp.nextEvent(matching: .leftMouseDragged, until: nil, inMode: .default, dequeue: true)
        let user = User(answer)
        var writer = DatabaseFilePromiseWriter(browser: browser, preferences: Preferences(encrypts: true))
        writer.askProtection = { user.asked.withLock { $0 += 1 }; return user.answer }
        let promises = [mine, another].map { writer.promise(forDatabaseObjects: [$0], asJPEG: false) }
        let dropped = promises.enumerated().map { drop($1, at: "\(name) \($0)") }
        return (dropped, user.asked.withLock { $0 }, log.take())
    }
    var both = protected(.password("typed"), "protected")
    check(both.dropped.allSatisfy { $0.error == nil && $0.files == ["protected.zip"] } && both.asked == 1
          && both.told == Array(repeating: "export quiet true encrypt true password typed", count: 2), "a password typed does not protect the drag: \(both)")
    both = protected(.unprotected, "clear")
    check(both.dropped.map(\.files.count) == [3, 3] && both.asked == 1 && both.told.allSatisfy { $0.contains("encrypt false") },
          "a drag without protection, as chosen, is not written: \(both)")
    both = protected(.cancelled, "cancelled")
    check(both.dropped.allSatisfy { $0.error?.code == NSUserCancelledError && $0.files.isEmpty } && both.asked == 1 && both.told.isEmpty,
          "a cancelled drag writes or shows something: \(both)")

    // A study of another database, which a search listed.
    let archive = database(DicomDatabase("archive")), found = study("found", of: archive)
    dropped = drop(writer.promise(forDatabaseObjects: [found], asJPEG: false), at: "found")
    check(dropped.error == nil && dropped.files.count == 3 && log.take().count == 1, "a study of another database is not written: \(dropped)")
    let series = found.series!.anyObject() as! DicomSeries
    dropped = drop(writer.promise(forDatabaseObjects: [series], asJPEG: true), at: "found series")
    check(dropped.error == nil && dropped.files.count == 3, "a series of another database is not written: \(dropped)")
    check(writer.promise(forDatabaseObjects: [mine, found], asJPEG: false) == nil, "one promise reads two databases")

    // An image that cannot be read.
    try! FileManager.default.removeItem(at: base.appendingPathComponent("mine-2.dcm"))
    dropped = drop(writer.promise(forDatabaseObjects: [mine], asJPEG: false), at: "unreadable")
    told = []
    wait { told += log.take(); return !told.isEmpty }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    told += log.take()
    check(dropped.error != nil && dropped.files.isEmpty && told == ["alert A dragged image could not be read."], "an unreadable image is not told once: \(dropped) \(told)")

    print(failed ? "failed" : "ok")
}

_ = NSApplication.shared
MainActor.assumeIsolated { run() }
'''


def main():
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return 2
    with tempfile.TemporaryDirectory(prefix='horos-drag-writer-') as directory:
        work = Path(directory)
        writer = (SOURCES / 'DatabaseFilePromiseWriter.swift').read_text(encoding='utf-8')
        # Keep the production packaging decision alongside the test doubles.
        writer = '\n'.join(line for line in writer.split('\n') if not line.startswith('import IsiX'))
        writer = 'import enum IsiXDatabase.DICOMExportPackage\n' + writer
        files = {'doubles.swift': DOUBLES, 'writer.swift': writer, 'main.swift': 'import Synchronization\n' + DRIVER}
        for name, text in files.items():
            (work / name).write_text(text, encoding='utf-8')
        (work / 'data').mkdir()
        target = ('-target', 'arm64-apple-macos15.0')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', *target,
                                '-module-cache-path', str(work / 'cache'), *(str(work / name) for name in files),
                                str(SOURCES / 'DatabaseDragExport.swift'), str(SOURCES / 'MainActorCallbacks.swift'),
                                *module_flags('IsiXDatabase', work / 'modules', extra=target),
                                '-o', str(work / 'check')], capture_output=True, text=True, timeout=400)
        if built.returncode:
            print('FAIL: the writer does not compile with its doubles\n' + built.stderr[-4000:])
            return 1
        ran = subprocess.run([str(work / 'check'), str(work / 'data')], capture_output=True, text=True, timeout=120)
        if ran.returncode or ran.stdout.strip() != 'ok':
            print((ran.stdout + ran.stderr).strip()[-3000:] or f'FAIL: exit {ran.returncode}')
            return 1
    print("ok: a drag of a shared study fetches its files through the main database, as DICOM and as JPEG, and one of "
          'a local study is written from its own files, whichever database is shown, with its ROIs and its report as they are now; a protected drag without a password asks once, and an unreadable '
          'image makes one alert')
    return 0


if __name__ == '__main__':
    sys.exit(main())
