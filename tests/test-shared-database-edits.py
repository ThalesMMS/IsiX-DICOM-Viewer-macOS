#!/usr/bin/env python3
"""What is edited in a shared database reaches the row of the server it is of.

A client edits in a copy of the server's index, and tells the server the value
by the identifier of the row. A row the client added since (a capture, a derived
series) has the identifier the server gives to the next image it receives, of
another patient. The real members of RemoteDicomDatabase.swift that tell the
server are compiled here over two real SQLite indexes, the client's a copy of
the server's file, and a double of the connection that reads each request with
the server's own parser and sets the value as the server does. It is checked
that:

- the comment, the status and the key image of a row added since the last copy
  send no request with its identifier, nor when a series or a study is the row,
  and the row of the server with the same identifier keeps its values;
- what is said of the study of an image added here, when the server has the
  study, goes at once, as what is said of any row of the server;
- the edits reach their rows after the update that brings them, the last value
  of each, by frame; an update without them sends nothing, one that gets no
  answer sends them again at the next, and none goes twice;
- a value the server does not take (SETVA), or a study it does not put in an
  album or take out of one (ADDAL, REMAL), goes back here to what it was, or to
  what the server took last, with the annotations SR that carries it; the person
  is told once until the server takes a change again, and the list and each
  viewer are shown what went back every time, once for the images marked
  together; the date of the index is not asked; an empty answer is a change taken, also when the date does not
  come after it;
- one typed in an editor (`refused:`) is told to it alone, with the reason,
  once the value is back here, also when the person knows already that the
  server fails; of two typed one after the other, only the last;
- a study added here, whose identifier is that of another patient's study on the
  server, goes in or out of an album only after the update that brings it, and
  that other study and its annotations SR stay as they are; an album made here,
  whose identifier is that of another album, goes by its name, and the server
  makes it (the real ALBUM of BonjourPublisher.swift over the server's index);
- the main thread asks the server for nothing and waits for nothing, and a
  server that fails is not asked for each of the changes made before; once the
  application quits, a change is sent before its caller goes on.

No app, no network and no DICOM file are needed.
"""
from pathlib import Path
import importlib.util
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import isix_modules  # noqa: E402

spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def member(source, signature):
    """A declaration of Swift, from `signature` through its closing brace."""
    at = source.index(signature)
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index]


STAGE = r'''
import AppKit
import CoreData
import Synchronization
import IsiXDatabase
import IsiXDICOMNetwork

let DicomDatabaseImageEntityName = "Image"

func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) {
    if let context { context.performAndWait(body) } else { body() }
}

@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var name: String?
    @NSManaged var comment: String?
    @NSManaged var stateText: NSNumber?
    @NSManaged var lockedStudy: NSNumber?
    @NSManaged var series: Set<AnyHashable>!
    /// The annotations SRs written, with the values the study had then.
    nonisolated(unsafe) static var archived: [String] = []
    @objc func archiveAnnotationsAsDICOMSR() { DicomStudy.archived.append("\(name ?? "?") \(stateText ?? -1)") }
}

@objc(DicomAlbum) final class DicomAlbum: NSManagedObject {
    @NSManaged var name: String?
    @NSManaged var smartAlbum: NSNumber?
    @NSManaged var studies: Set<AnyHashable>!
    @objc(addStudiesObject:) @NSManaged func addStudiesObject(_ study: DicomStudy)
    @objc(removeStudiesObject:) @NSManaged func removeStudiesObject(_ study: DicomStudy)
}

@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var name: String?
    @NSManaged var comment: String?
    @NSManaged var stateText: NSNumber?
    @NSManaged var study: DicomStudy!
    @NSManaged var images: Set<AnyHashable>!
}

@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var compressedSopInstanceUID: Data!
    @NSManaged var frameID: NSNumber!
    @NSManaged var storedIsKeyImage: NSNumber?
    @NSManaged var series: DicomSeries!
    /// As the application's setter: the key the server is told.
    @objc(setIsKeyImage:) func setIsKey(_ flag: NSNumber?) { storedIsKeyImage = flag }
    func takeKeyImageAnnotation(_ isKeyImage: NSNumber) { storedIsKeyImage = isKeyImage }
}

struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated(body) }
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

@MainActor enum HorosAlertPanel {
    static var messages: [String] = []
    static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        messages.append(message)
        return 1
    }
}

/// What the list and the viewer were shown: the values each time.
@MainActor enum Screen {
    static var values: () -> String = { "" }
    static var list: [String] = [], viewer: [String] = []
}
@MainActor final class BrowserController { func refreshDatabase(_ sender: Any?) { Screen.list.append(Screen.values()) } }
final class ProcessGraph: Sendable { @MainActor var currentBrowser: BrowserController? { BrowserController() } }
struct BrowserDatabaseSource {
    static let process = BrowserDatabaseSource()
    let processGraph = ProcessGraph()
}
@MainActor final class ViewerController: NSObject {
    static func getDisplayed2DViewers() -> NSMutableArray? { [ViewerController()] }
    struct Annotations { @MainActor func showStored() { Screen.viewer.append(Screen.values()) } }
    let studyAnnotations = Annotations()
}

/// The envelope of a protected database: none here.
enum SharedDatabaseAuthorization { static func requestInsideEnvelope(_ request: Data) -> Data { request } }

@COMMAND@

final class N2ManagedObjectContext: NSManagedObjectContext, @unchecked Sendable {
    weak var database: DicomDatabase?
}

class DicomDatabase: NSObject {
    var managedObjectContext: NSManagedObjectContext!
    var mainDatabase: Any?
    var name: String! { "shared database" }
    func isMainDatabase() -> Bool { mainDatabase == nil }
    func save(_ error: NSErrorPointer) -> Bool { (try? managedObjectContext.save()) != nil }
    func addStudies(_ dicomStudies: [Any]!, to dicomAlbum: DicomAlbum!) {
        for case let study as DicomStudy in dicomStudies ?? [] { dicomAlbum?.addStudiesObject(study) }
    }
    func object(withID oid: Any!) -> Any! {
        guard let uri = (oid as? String).flatMap(URL.init(string:)),
              let id = managedObjectContext.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: uri) else { return nil }
        return try? managedObjectContext.existingObject(with: id)
    }
    func albumEntity() -> String { "Album" }
    func objects(forEntity entity: String, predicate: NSPredicate) -> [Any]? {
        let request = NSFetchRequest<NSManagedObject>(entityName: entity)
        request.predicate = predicate
        return try? managedObjectContext.fetch(request)
    }
}

extension Notification.Name { static let O2DatabaseInvalidateAlbumsCache = Notification.Name("O2DatabaseInvalidateAlbumsCache") }

struct CoreDataAlbumStore {
    let database: DicomDatabase
@ALBUM_STORE@
}

enum HorosObjCException {
    static func logged(_ function: String, stack: Bool, _ body: () -> Void) { body() }
}

enum O2Interrupt: Error { case exception(NSException), invalidRequest(String) }
@objc protocol O2SharedDatabaseStudy { func archiveAnnotationsAsDICOMSR() }

/// A connection of the server, over its index on a queue of its own.
final class O2DatabaseConnection {
    let index: DicomDatabase
    init(index: DicomDatabase) { self.index = index }
    func _requestIndexDatabase() throws -> DicomDatabase { index }
    func _refreshBrowser() {}
    func _rejectRequest(_ reason: String) -> O2Interrupt { .invalidRequest(reason) }
@SERVER_MEMBERS@
}

let work = CommandLine.arguments[1]

/// An index: the model of the database as far as an edit goes, in a SQLite file.
enum Index {
    nonisolated(unsafe) static let model: NSManagedObjectModel = {
        func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
            let made = NSAttributeDescription()
            (made.name, made.attributeType, made.isOptional) = (name, type, true)
            return made
        }
        func relationship(_ name: String, to destination: NSEntityDescription, many: Bool) -> NSRelationshipDescription {
            let made = NSRelationshipDescription()
            (made.name, made.destinationEntity, made.maxCount, made.isOptional) = (name, destination, many ? 0 : 1, true)
            return made
        }
        let study = NSEntityDescription(), series = NSEntityDescription(), image = NSEntityDescription(), album = NSEntityDescription()
        for (entity, name) in [(study, "Study"), (series, "Series"), (image, "Image"), (album, "Album")] {
            (entity.name, entity.managedObjectClassName) = (name, "Dicom" + name)
        }
        let studySeries = relationship("series", to: series, many: true), seriesStudy = relationship("study", to: study, many: false)
        let seriesImages = relationship("images", to: image, many: true), imageSeries = relationship("series", to: series, many: false)
        (studySeries.inverseRelationship, seriesStudy.inverseRelationship) = (seriesStudy, studySeries)
        (seriesImages.inverseRelationship, imageSeries.inverseRelationship) = (imageSeries, seriesImages)
        let albumStudies = relationship("studies", to: study, many: true), studyAlbums = relationship("albums", to: album, many: true)
        (albumStudies.inverseRelationship, studyAlbums.inverseRelationship) = (studyAlbums, albumStudies)
        album.properties = [attribute("name", .stringAttributeType), attribute("smartAlbum", .booleanAttributeType), albumStudies]
        study.properties = [studyAlbums, attribute("name", .stringAttributeType), attribute("comment", .stringAttributeType), attribute("stateText", .integer32AttributeType),
                            attribute("lockedStudy", .booleanAttributeType), studySeries]
        series.properties = [attribute("name", .stringAttributeType), attribute("comment", .stringAttributeType), attribute("stateText", .integer32AttributeType),
                             seriesStudy, seriesImages]
        image.properties = [attribute("compressedSopInstanceUID", .binaryDataAttributeType), attribute("frameID", .integer32AttributeType),
                            attribute("storedIsKeyImage", .booleanAttributeType), imageSeries]
        let model = NSManagedObjectModel()
        model.entities = [study, series, image, album]
        return model
    }()

    static func open(_ path: String) -> N2ManagedObjectContext {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        // One file, so that a copy of it is the whole index.
        try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: path),
                                            options: [NSSQLitePragmasOption: ["journal_mode": "DELETE"]])
        let context = N2ManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return context
    }

    /// Files a series of `frames` images of one object, in the study called `study`, a new one when there is none.
    @discardableResult
    static func file(_ uid: String, frames: Int = 1, study name: String, in context: NSManagedObjectContext) -> DicomSeries {
        let request = NSFetchRequest<DicomStudy>(entityName: "Study")
        request.predicate = NSPredicate(format: "name == %@", name)
        let study = try! context.fetch(request).first ?? DicomStudy(entity: model.entitiesByName["Study"]!, insertInto: context)
        study.name = name
        let series = DicomSeries(entity: model.entitiesByName["Series"]!, insertInto: context)
        (series.name, series.study) = (uid, study)
        for frame in 0..<frames {
            let image = DicomImage(entity: model.entitiesByName["Image"]!, insertInto: context)
            (image.compressedSopInstanceUID, image.frameID, image.series) = (Data(uid.utf8), NSNumber(value: frame), series)
            // One at a time: the identifiers follow the frames.
            try! context.save()
        }
        return series
    }

    static func image(_ uid: String, _ frame: Int = 0, in context: NSManagedObjectContext) -> DicomImage! {
        let request = NSFetchRequest<DicomImage>(entityName: "Image")
        request.predicate = NSPredicate(format: "compressedSopInstanceUID == %@ AND frameID == %d", Data(uid.utf8) as NSData, frame)
        return try! context.fetch(request).first
    }
}

/// The server: its index, and what it was asked.
enum Server {
    nonisolated(unsafe) static let context = Index.open(work + "/server.sql")
    /// The SETVA requests that arrived: the row, the key and the value.
    nonisolated(unsafe) static var setva: [String] = []
    /// Whether each next request is answered; answered once this is empty.
    nonisolated(unsafe) static var outcomes: [Bool] = []
    /// The commands asked, answered or not, and whether any was on the main thread.
    nonisolated(unsafe) static var asked: [String] = []
    nonisolated(unsafe) static var askedOnMain = false
    /// The commands that get no answer, and how long the server takes for each.
    nonisolated(unsafe) static var fails: Set<String> = []
    nonisolated(unsafe) static var delay = 0.0
    static let lock = NSLock()

    static func answer(_ request: Data) -> NSData? {
        lock.lock()
        defer { lock.unlock() }
        asked.append(String(decoding: request.prefix(5), as: UTF8.self))
        askedOnMain = askedOnMain || Thread.isMainThread
        Thread.sleep(forTimeInterval: delay)
        if fails.contains(asked.last!) { return nil }
        if !outcomes.isEmpty && !outcomes.removeFirst() { return nil }
        var parser = SharedDatabaseRequestParser()
        let (event, _) = request.withUnsafeBytes { parser.next($0) { .init(isPasswordProtected: false, password: nil) } }
        switch event {
        case .complete(.modificationTime): return SharedDatabaseReply.modificationTime(1) as NSData
        case .complete(.setAttribute(let uri, let value, let key)):
            // The server's index is of the main thread here: it is written with the client's requests done.
            set(uri, value, key)
            return NSData()
        case .complete(.album(let adding, let parameters)):
            let index = DicomDatabase(), context = N2ManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            context.persistentStoreCoordinator = Self.context.persistentStoreCoordinator
            index.managedObjectContext = context
            var taken = false
            context.performAndWait { taken = (try? O2DatabaseConnection(index: index).ALBUM(adding: adding, parameters: parameters)) != nil }
            return taken ? NSData() : nil
        default: return NSData()
        }
    }

    private static func set(_ uri: String, _ value: String?, _ key: String) {
        let index = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        index.persistentStoreCoordinator = context.persistentStoreCoordinator
        index.performAndWait {
            guard let id = context.persistentStoreCoordinator!.managedObjectID(forURIRepresentation: URL(string: uri)!),
                  let row = try? index.existingObject(with: id) else { return setva.append("no row \(key)") }
            let number = key.hasSuffix("stateText") || key == "lockedStudy" || key == "isKeyImage"
            row.setValue(number ? NSNumber(value: Int(value ?? "") ?? 0) : value, forKeyPath: key)
            try! index.save()
            setva.append("\(row.entity.name!) \(name(of: row)) \(key) = \(value ?? "nil")")
        }
    }

    static func name(of row: NSManagedObject) -> String {
        switch row {
        case let study as DicomStudy: study.name!
        case let series as DicomSeries: series.name!
        case let image as DicomImage: String(decoding: image.compressedSopInstanceUID, as: UTF8.self) + ":\(image.frameID!)"
        default: "?"
        }
    }

    /// What was asked since the last time.
    static func takeSetva() -> [String] {
        lock.lock()
        defer { setva = []; asked = []; askedOnMain = false; lock.unlock() }
        return setva
    }
}

final class RemoteDicomDatabase: DicomDatabase {
    var _timestamp: TimeInterval = 0
    var updates = 0

@PROPERTIES@

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(contextDidSave(_:)), name: .NSManagedObjectContextDidSave, object: nil)
    }

    func sendRequest(_ request: NSData?, urgent: Bool) throws -> NSData? { Server.answer((request ?? NSData()) as Data) }

    /// An update: the server's file copied and opened, handed to what waits as -updateOnMainThread: does.
    func update() {
        updates += 1
        let path = work + "/client-\(updates).sql"
        try! FileManager.default.copyItem(atPath: work + "/server.sql", toPath: path)
        let context = Index.open(path)
        context.database = self
        managedObjectContext = context
        sendWaitingEdits(in: context)
    }

    /// The changes made so far have ended, and what they do on the main thread.
    func settle() {
        changes.wait()
        for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    }

@MEMBERS@
}

@FUNCTIONS@
'''

DRIVER = r'''
import CoreData
import Foundation
import IsiXDatabase

func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); exit(1) } }

/// What an editor was told of the texts the server did not take.
@MainActor final class Refusals { var told: [String] = [] }

@MainActor func run() {
    Index.file("uid-a", study: "A", in: Server.context)
    let database = RemoteDicomDatabase()
    /// The requests that arrived, once every edit made so far was sent or failed.
    func arrived() -> [String] {
        database.settle()
        return Server.takeSetva()
    }
    database.update()
    var client: NSManagedObjectContext { database.managedObjectContext }
    func server(_ uid: String, _ frame: Int = 0) -> DicomImage {
        Server.context.refreshAllObjects()
        return Index.image(uid, frame, in: Server.context)
    }

    // --- rows added here, which the server numbers as the rows of others --------------------
    // The listener of the server receives the exams of B and of D; the client makes a capture of two frames in the
    // study of A, and adds an exam of C.
    Index.file("uid-b", frames: 2, study: "B", in: Server.context)
    Index.file("uid-d", study: "D", in: Server.context)
    let capture = Index.file("uid-capture", frames: 2, study: "A", in: client), added = Index.file("uid-c", study: "C", in: client)
    let shown = Index.image("uid-capture", in: client)!, second = Index.image("uid-capture", 1, in: client)!
    func uri(_ row: NSManagedObject) -> URL { row.objectID.uriRepresentation() }
    check(uri(shown) == uri(server("uid-b")) && uri(capture) == uri(server("uid-b").series) && uri(added.study) == uri(server("uid-b").series.study),
          "the rows added in the copy do not have the identifiers of other rows of the server")
    capture.comment = "for the surgeon"
    database.object(shown, setValue: "first", forKey: "series.comment")
    database.object(second, setValue: "for the surgeon", forKey: "series.comment")
    database.object(capture, setValue: NSNumber(value: 2), forKey: "stateText")
    database.object(shown, setValue: NSNumber(value: true), forKey: "isKeyImage")
    database.object(second, setValue: NSNumber(value: true), forKey: "isKeyImage")
    database.object(shown, setValue: NSNumber(value: false), forKey: "isKeyImage")
    database.object(added.study, setValue: NSNumber(value: true), forKey: "lockedStudy")
    database.object(Index.image("uid-c", in: client), setValue: NSNumber(value: 4), forKey: "series.study.stateText")
    check(arrived() == [], "edits of rows added here were sent by their identifiers")
    // The study of the capture is one of the server's.
    database.object(shown, setValue: NSNumber(value: 3), forKey: "series.study.stateText")
    database.object(Index.image("uid-a", in: client), setValue: "seen", forKey: "series.comment")
    check(arrived() == ["Study A stateText = 3", "Image uid-a:0 series.comment = seen"], "edits of rows of the server did not go at once")
    func untouched() -> Bool {
        for image in [server("uid-b"), server("uid-b", 1), server("uid-d")] {
            guard image.storedIsKeyImage == nil, let series = image.series, series.comment == nil, series.stateText == nil else { return false }
            guard let study = series.study, study.comment == nil, study.stateText == nil, study.lockedStudy == nil else { return false }
        }
        return true
    }
    check(untouched(), "another patient's exam has an edit of the capture")

    // --- the update that brings them ------------------------------------------------------------
    database.update()
    check(arrived() == [], "an update without the rows sent their edits")
    Index.file("uid-capture", frames: 2, study: "A", in: Server.context)
    Index.file("uid-c", study: "C", in: Server.context)
    Server.outcomes = [false]
    database.update()
    database.settle()
    let answered = Server.takeSetva().count
    Server.outcomes = []
    database.update()
    database.settle()
    let requests = answered + Server.takeSetva().count
    check(requests == 6, "six edits arrived in \(requests) requests")
    check(HorosAlertPanel.messages.isEmpty, "the person was told of edits that wait")
    let (first, last) = (server("uid-capture"), server("uid-capture", 1))
    check(first.series.comment == "for the surgeon" && first.series.stateText == 2, "the series has \(first.series.comment ?? "no comment"), \(first.series.stateText ?? -1)")
    check(first.storedIsKeyImage?.boolValue != true && last.storedIsKeyImage?.boolValue == true, "the key image is not the frame marked last")
    check(server("uid-c").series.study.lockedStudy == true && server("uid-c").series.study.stateText == 4, "the study added here has not its lock and status")
    check(first.series.study.stateText == 3 && untouched(), "another exam has an edit of the capture")
    let copy = Index.image("uid-capture", 1, in: client)!
    check(copy.storedIsKeyImage?.boolValue == true && copy.series.comment == "for the surgeon" && copy.series.stateText == 2, "the new copy does not show the edits")
    database.update()
    check(arrived() == [], "edits were sent again")
    // The rows are the server's now.
    database.object(Index.image("uid-capture", in: client), setValue: "later", forKey: "series.comment")
    check(arrived() == ["Image uid-capture:0 series.comment = later"], "an edit of a row an update brought did not go at once")
@MORE@
    print("ok")
}

MainActor.assumeIsolated { run() }
'''

MORE = r'''
    // --- a server that does not take a change -------------------------------------------------
    var shownRow = Index.image("uid-a", in: client)!, series = shownRow.series!, study = series.study!
    let notApplied = "The change was not applied to the shared database. Check the other computer and make it again."
    /// As the viewer and the list make a change: here, and then on the server.
    func change(_ keyPath: String, _ value: Any?, _ write: () -> Void) {
        write()
        database.object(shownRow, setValue: value, forKey: keyPath)
    }
    /// What the server was asked, answered or not.
    func asked() -> [String] {
        database.settle()
        defer { _ = Server.takeSetva() }
        check(!Server.askedOnMain, "the main thread asked the server")
        return Server.asked
    }
    func told() -> [String] {
        defer { HorosAlertPanel.messages = [] }
        return HorosAlertPanel.messages
    }
    /// What the list was shown since the last time, and the viewer with it.
    func onScreen() -> [String] {
        defer { (Screen.list, Screen.viewer) = ([], []) }
        check(Screen.list == Screen.viewer, "the list shows \(Screen.list), and the viewer \(Screen.viewer)")
        return Screen.list
    }
    Screen.values = { "\(series.comment ?? "none") \(study.stateText ?? -1) \(shownRow.storedIsKeyImage?.boolValue == true)" }
    _ = asked()
    DicomStudy.archived = []
    Server.fails = ["SETVA"]
    change("series.comment", "lost") { series.comment = "lost" }
    check(asked() == ["SETVA"], "the date of the index was asked after a change that failed")
    check(series.comment == "seen" && told() == [notApplied], "a comment the server did not take shows as \(series.comment ?? "none")")
    check(DicomStudy.archived == ["A 3"], "the annotations still have the comment the server did not take: \(DicomStudy.archived)")
    check(onScreen() == ["seen 3 false"], "after a comment the server did not take")
    // Again, now with nothing answered: the person knows already.
    Server.fails = ["SETVA", "VERSI"]
    change("series.study.stateText", NSNumber(value: 1)) { study.stateText = 1 }
    database.object(study, setValue: NSNumber(value: true), forKey: "lockedStudy")
    study.lockedStudy = true
    check(asked().allSatisfy { $0 == "SETVA" } && study.stateText == 3 && study.lockedStudy?.boolValue != true && told().isEmpty,
          "a status or a lock the server did not take stayed, or was told again")
    check(Set(onScreen()) == ["seen 3 false"], "a status the server did not take, of which the person was not told again, stays on the screen")
    // Taken with an empty answer, although the date does not come after it: the value stays, and is the one to go back to.
    Server.fails = ["VERSI"]
    change("series.comment", "kept") { series.comment = "kept" }
    check(asked().first == "SETVA" && series.comment == "kept" && server("uid-a").series.comment == "kept" && told().isEmpty, "a change the server took was undone")
    check(onScreen().isEmpty, "a change the server took was shown as one that went back")
    Server.fails = ["SETVA"]
    change("series.comment", "lost") { series.comment = "lost" }
    check(asked() == ["SETVA"] && series.comment == "kept" && told() == [notApplied], "after a change it took, the comment went back to \(series.comment ?? "none")")
    _ = onScreen()
    change("isKeyImage", NSNumber(value: true)) { shownRow.setIsKey(true) }
    check(asked() == ["SETVA"] && shownRow.storedIsKeyImage?.boolValue != true, "a key image the server did not take stayed")
    check(told().isEmpty && onScreen() == ["kept 3 false"], "the box of a key image the server did not take stays as it was left")

    // Typed in an editor, which alone tells the person: also of a failure known already.
    let refused = Refusals()
    func type(_ text: String) {
        series.comment = text
        database.object(shownRow, setValue: text, forKey: "series.comment") { refused.told.append(Screen.values() + ": " + $0) }
    }
    // Both typed before the server fails the first: the second is not sent to it.
    Server.delay = 0.2
    type("typed")
    type("typed on")
    check(refused.told.isEmpty && asked() == ["SETVA"], "the editor was told before the server answered")
    Server.delay = 0
    check(refused.told == ["kept 3 false: " + notApplied] && told().isEmpty, "of a text the server did not take, the editor was told \(refused.told)")
    Server.fails = []
    type("typed")
    check(asked().first == "SETVA" && refused.told.count == 1 && server("uid-a").series.comment == "typed", "a text the server took was told as refused")
    change("series.comment", "kept") { series.comment = "kept" }
    _ = (asked(), onScreen())

    // --- albums --------------------------------------------------------------------------------
    let album = DicomAlbum(entity: Index.model.entitiesByName["Album"]!, insertInto: client), other = Index.image("uid-b", in: client)!.series.study!
    album.name = "Rounds"
    album.addStudiesObject(study)
    try! client.save()
    Server.fails = []
    database.addStudies([study], to: album)
    check(asked() == ["ADDAL", "VERSI"] && album.studies == [study] && told().isEmpty, "an album the server has was undone")
    Server.fails = ["ADDAL", "REMAL"]
    database.addStudies([study, other], to: album)
    check(asked() == ["ADDAL"] && album.studies == [study] && told() == [notApplied], "the album has \(album.studies.count) studies after an addition the server did not take")
    check(onScreen().count == 1, "an addition the server did not take stays in the list")
    album.removeStudiesObject(study)
    database.removeStudies([study], fromAlbum: album)
    check(asked() == ["REMAL"] && album.studies == [study] && told().isEmpty, "a study the server did not take out of the album is not back")

    // --- a study or an album added here, with the identifier of another there --------------------
    /// The studies of an album; nil without it, and with two.
    func studies(of name: String, in context: NSManagedObjectContext) -> [String]? {
        let request = NSFetchRequest<DicomAlbum>(entityName: "Album")
        request.predicate = NSPredicate(format: "name == %@", name)
        let found = try! context.fetch(request)
        return found.count == 1 ? found[0].studies.compactMap { ($0 as? DicomStudy)?.name }.sorted() : nil
    }
    func onServer(_ name: String) -> [String]? {
        Server.context.refreshAllObjects()
        return studies(of: name, in: Server.context)
    }
    @discardableResult func makeAlbum(_ name: String, in context: NSManagedObjectContext) -> DicomAlbum {
        let album = DicomAlbum(entity: Index.model.entitiesByName["Album"]!, insertInto: context)
        album.name = name
        try! context.save()
        return album
    }
    func shownAlbum(_ name: String) -> DicomAlbum {
        let request = NSFetchRequest<DicomAlbum>(entityName: "Album")
        request.predicate = NSPredicate(format: "name == %@", name)
        return try! client.fetch(request).first!
    }
    Server.fails = []
    check(onServer("Rounds") == ["A"], "the server did not make the album, or not with its study: \(onServer("Rounds") ?? [])")
    makeAlbum("Teaching", in: Server.context)
    database.update()
    _ = asked()
    // The server receives E, H and an album; F, G and three albums are made here.
    for name in ["e", "h"] { Index.file("uid-" + name, study: name.uppercased(), in: Server.context) }
    makeAlbum("Tumor board", in: Server.context)
    let fresh = Index.file("uid-f", study: "F", in: client).study!, passing = Index.file("uid-g", study: "G", in: client).study!
    let rare = makeAlbum("Raros", in: client), alone = makeAlbum("Só aqui", in: client), teaching = shownAlbum("Teaching"), known = Index.image("uid-a", in: client)!.series.study!
    check(uri(fresh) == uri(server("uid-e").series.study) && uri(passing) == uri(server("uid-h").series.study), "the studies added in the copy do not have the identifiers of others of the server")
    DicomStudy.archived = []
    database.addStudies([fresh, known], to: teaching)
    database.addStudies([known], to: rare)
    database.addStudies([fresh], to: alone)
    database.addStudies([passing], to: teaching)
    teaching.removeStudiesObject(passing)
    database.removeStudies([passing], fromAlbum: teaching)
    try! client.save()
    check(asked().filter { $0 != "VERSI" } == ["ADDAL", "ADDAL"], "studies added here were sent by their identifiers")
    check(onServer("Teaching") == ["A"] && onServer("Raros") == ["A"] && onServer("Tumor board") == [] && onServer("Só aqui") == nil,
          "before the update the server has \(onServer("Teaching") ?? []) and \(onServer("Tumor board") ?? [])")
    check(DicomStudy.archived.allSatisfy { $0.hasPrefix("A") }, "the annotations of another study were written: \(DicomStudy.archived)")
    // The update that brings them, to a server that does not answer; then the next.
    for name in ["f", "g"] { Index.file("uid-" + name, study: name.uppercased(), in: Server.context) }
    Server.fails = ["ADDAL", "REMAL"]
    database.update()
    _ = asked()
    check(onServer("Teaching") == ["A"] && told().isEmpty, "the person was told of a study that waits")
    Server.fails = []
    database.update()
    _ = asked()
    for (name, expected) in [("Teaching", ["A", "F"]), ("Raros", ["A"]), ("Só aqui", ["F"]), ("Tumor board", [])] {
        check(onServer(name) == expected && studies(of: name, in: client) == expected,
              "after the update \(name) has \(onServer(name) ?? ["no album"]) on the server and \(studies(of: name, in: client) ?? ["no album"]) here")
    }
    // They are the server's now, and the study goes out of the album at once.
    database.update()
    check(asked().isEmpty, "the albums were sent again")
    let brought = Index.image("uid-f", in: client)!.series.study!, lastAlbum = shownAlbum("Só aqui")
    lastAlbum.removeStudiesObject(brought)
    database.removeStudies([brought], fromAlbum: lastAlbum)
    check(asked().first == "REMAL" && onServer("Só aqui") == [], "a study an update brought stayed in the album")
    // Taken out here before the update brings it, of an album it was in on the server already.
    Index.file("uid-i", study: "I", in: client)
    let early = Index.image("uid-i", in: client)!.series.study!
    database.removeStudies([early], fromAlbum: shownAlbum("Teaching"))
    check(asked().isEmpty, "a study added here was taken out by its identifier")
    let there = Index.file("uid-i", study: "I", in: Server.context).study!, request = NSFetchRequest<DicomAlbum>(entityName: "Album")
    request.predicate = NSPredicate(format: "name == 'Teaching'")
    try! Server.context.fetch(request).first!.addStudiesObject(there)
    try! Server.context.save()
    database.update()
    check(asked().first == "REMAL" && onServer("Teaching") == ["A", "F"], "the study stayed in the album: \(onServer("Teaching") ?? [])")
    shownRow = Index.image("uid-a", in: client)!
    (series, study) = (shownRow.series!, shownRow.series!.study!)

    // --- the main thread, and a server that fails with many changes behind ------------------------
    Server.fails = ["SETVA"]
    Server.delay = 0.4
    let begun = Date()
    _ = onScreen()
    for number in 0..<200 { change("series.comment", "\(number)") { series.comment = "\(number)" } }
    check(Date().timeIntervalSince(begun) < 0.3, "the main thread waited for the server")
    check(asked().count == 1 && series.comment == "kept", "a server that fails was asked again for the changes made before: \(series.comment ?? "none")")
    let times = onScreen()
    check(!times.isEmpty && times.count < 20 && times.last?.hasPrefix("kept") == true, "of 200 changes that went back the screen was shown \(times.count) times, last \(times.last ?? "nothing")")

    // --- quitting ---------------------------------------------------------------------------------
    (Server.fails, Server.delay) = ([], 0)
    _ = told()
    SharedEditQueue.finish()
    change("series.comment", "at the end") { series.comment = "at the end" }
    check(Server.takeSetva() == ["Image uid-a:0 series.comment = at the end"], "a change made as the application quits was not sent")
'''


def main():
    remote = (ROOT / 'Horos/Sources/RemoteDicomDatabase.swift').read_text(encoding='utf-8')
    members = [member(remote, signature) for signature in (
        '@objc(object:setValue:forKey:)',
        'func object(_ object: NSManagedObject?, setValue value: Any?, forKey key: String?, refused:',
        'private func setRemoteValue(',
        'func isAddedHere(',
        '@objc private func contextDidSave(',
        'private static func row(of object',
        'private static func row(_ kind',
        'func wait(toSet',
        'func keepWaiting(',
        'private func sendWaitingEdits(',
        'private static func write(',
        'private static func stored(',
        'func send(change request',
        'private func isTaken(',
        'func showWhatWentBack(',
        'private func answer(to request',
        'public override func addStudies(',
        'var server: RemoteDicomDatabase {',
        'private func requestDatabaseTimestamp()',
        'private func requestInteger<',
        '@objc(_data:appendInt:)',
        '@objc(_data:appendStringUTF8:)')]
    functions = [member(remote, signature) for signature in ('private enum SharedDatabaseClientFailure', 'private func raisingForObjectiveC<')]
    albums = (ROOT / 'Horos/Sources/RemoteDicomDatabase+Albums.swift').read_text(encoding='utf-8')
    functions.append(member(albums, 'extension RemoteDicomDatabase {'))
    publisher = (ROOT / 'Horos/Sources/BonjourPublisher.swift').read_text(encoding='utf-8')
    serving = [member(publisher, 'private func _albumParameters('), member(publisher, 'private func ALBUM(').replace('private func', 'func', 1)]
    store = member((ROOT / 'Horos/Sources/CoreDataAlbumStore.swift').read_text(encoding='utf-8'), 'func sharedAlbum(')
    properties = [line for line in remote.splitlines() if line.strip().startswith(('private let addedRows', 'let waitingEdits', 'private let changes', 'let journal', 'private let showsWhatWentBack'))]
    transport = (ROOT / 'Horos/Sources/DatabaseTransport.swift').read_text(encoding='utf-8')
    if '#selector(contextDidSave(_:)), name: .NSManagedObjectContextDidSave' not in member(remote, '@objc(initWithHost:port:update:)'):
        print('FAIL: a shared database does not learn which rows are added to its index')
        return 1
    with tempfile.TemporaryDirectory(prefix='horos-shared-edits-') as directory:
        work = Path(directory)
        (work / 'stage.swift').write_text(STAGE.replace('@COMMAND@', member(transport, 'public final class SharedDatabaseCommand: NSObject'))
                                          .replace('@PROPERTIES@', '\n'.join(properties)).replace('@MEMBERS@', '\n\n'.join(members))
                                          .replace('@FUNCTIONS@', '\n\n'.join(functions))
                                          .replace('@SERVER_MEMBERS@', '\n\n'.join(serving)).replace('@ALBUM_STORE@', store))
        (work / 'main.swift').write_text(DRIVER.replace('@MORE@', MORE))
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6',
                                *isix_modules.module_flags('IsiXDatabase', work / 'internal'),
                                *isix_modules.module_flags('IsiXDICOMNetwork', work / 'internal'),
                                str(work / 'stage.swift'), *isix_modules.log_text_sources(), str(work / 'main.swift'), '-o', str(work / 'check')],
                               capture_output=True, text=True, timeout=300)
        if built.returncode:
            print('FAIL: the sources do not compile with their doubles\n' + built.stderr[-4000:])
            return 1
        (work / 'data').mkdir()
        run = subprocess.run([str(work / 'check'), str(work / 'data')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stderr[-1500:] + '\n' + run.stdout).strip() or 'FAIL: the check ended with %d' % run.returncode)
            return 1
    print('shared database: an edit of a row added here waits for the update that brings the row, and then reaches that row and no other; '
          'one of a row of the server goes at once, off the main thread, and is undone here and told when the server does not take it')
    return 0


if __name__ == '__main__':
    sys.exit(main())
