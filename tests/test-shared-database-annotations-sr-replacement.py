#!/usr/bin/env python3
"""A shared database's server keeps one annotations SR per study, whoever wrote it.

A client writes a study's annotations SR when the study's comments, status or
key images change, and sends it to the server (SENDG) whichever database its
browser shows. It removes the earlier SRs only from its own copy of the index,
which the next update replaces, and the protocol has no request that removes an
image: the server is the one that has to. When the client also tells the server
the change (SETVA), the server writes an SR of its own; the two arrive in either
order.

The real AnnotationsSRPruning.swift, the real SEND of the server
(O2DatabaseConnection in BonjourPublisher.swift) and the real annotations of
DicomStudy.swift and DicomStudy+Annotations.swift (what an SR says, its writing
and its reading back) are compiled here against Core Data stores of studies,
series and images, doubles of the indexer and of the SR's file and the real
IsiXDatabase (AnnotationsSRContents, AnnotationsSRSuccession, DatabaseWriterGate)
and IsiXDICOMNetwork (the upload's reply). It is checked that:

- each annotations SR a client sends replaces the study's earlier ones;
- an SR the server writes itself replaces the ones clients sent, and one a
  client sends after it, older, goes in its place, so the study keeps the SR it
  reads back, the most recent one;
- an upload's images of other series and the other SRs (ROI) stay, as do the
  other studies' SRs;
- what a client received elsewhere and forwards (SENDD) is filed as it came;
- a key image marked by a client whose copy of the index is behind reaches the
  server, and takes back neither the state, the comments nor the albums that
  changed there since;
- the server then has one SR of the study, with all the study has now;
- so do a comment taken out and an album joined, and an edit saved before its SR;
- a whole SR of an earlier version is taken whole, as it was;
- between two computers that annotated one exam, the SR of the other that is
  earlier than the one here adds its key images and the comments there were none
  of, and changes nothing else; the SR here then has the marks of both, before and
  after the next edit, which leaves one SR; what was taken out here stays out;
- a key image or a comment taken out on one computer is taken out on the other;
- the versions of a study that arrive together, and those a rebuild reads, are one.

No app, no network and no DICOM file are needed.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402

root = Path(__file__).resolve().parents[1]

STAGE = r'''
import CoreData
import Foundation
import IsiXContracts
import IsiXDatabase
import IsiXDICOMNetwork

@HELPERS@

@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var studyInstanceUID: String!
    @NSManaged var name: String!
    @NSManaged var patientID: String!
    @NSManaged var patientUID: String!
    @NSManaged var comment: String!
    @NSManaged var comment2: String!
    @NSManaged var comment3: String!
    @NSManaged var comment4: String!
    @NSManaged var stateText: NSNumber!
    @NSManaged var albums: NSSet!
    @NSManaged var series: NSSet!
    var hasDICOM: NSNumber! { true }
    static let annotationArchive = StudyArchiveGate(), annotationReapply = StudyArchiveGate()
    func archivedSRReferenceImage() -> DicomImage! { nil }
    func annotationsSRImage() -> DicomImage! {
        ((series?.allObjects as? [DicomSeries]) ?? []).filter { $0.id == 5004 }.flatMap { ($0.images?.allObjects as? [DicomImage]) ?? [] }
            .max { ($0.date!, $0.pathNumber!.intValue) < ($1.date!, $1.pathNumber!.intValue) }
    }

    @METHODS@
}

@objc(DicomAlbum) final class DicomAlbum: NSManagedObject {}

@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var id: NSNumber?
    @NSManaged var name: String?
    @NSManaged var seriesSOPClassUID: String?
    @NSManaged var seriesInstanceUID: String?
    @NSManaged var seriesDICOMUID: String?
    @NSManaged var images: NSSet?
    @NSManaged var study: DicomStudy?
}

@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var pathString: String?
    @NSManaged var date: Date?
    @NSManaged var pathNumber: NSNumber?
    @NSManaged var series: DicomSeries?
    @NSManaged var compressedSopInstanceUID: Data?
    @NSManaged var frameID: NSNumber!
    @NSManaged var numberOfFrames: NSNumber!
    @NSManaged var storedIsKeyImage: NSNumber?
    @objc func completePath() -> String? { pathString }
    @objc var sopInstanceUID: String? { compressedSopInstanceUID.map { String(decoding: $0, as: UTF8.self) } }
    @objc var isKeyImage: NSNumber { storedIsKeyImage ?? false }
    func takeKeyImageAnnotation(_ mark: NSNumber) { storedIsKeyImage = mark }
    static func sopInstanceUIDEncode(_ uid: String?) -> Data? { uid.map { Data($0.utf8) } }
}
extension NSData {
    @objc(isEqualToSopInstanceUID:) func isEqualToSopInstanceUID(_ other: NSData?) -> Bool { other.map { isEqual(to: $0 as Data) } ?? false }
}

/// An annotations SR: the line the indexer reads, and its property list after it.
final class SRAnnotation {
    nonisolated(unsafe) static var written: [String] = []
    var contents: [AnyHashable: Any]?
    var horos_contentDate: NSDate?
    init!(dictionary: [AnyHashable: Any]!, path: String!, for image: DicomImage!) { contents = dictionary }
    init!(contentsOfFile path: String!) {
        let fields = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").components(separatedBy: "|")
        contents = fields.count < 6 ? nil : Data(base64Encoded: fields[5])
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) as? [AnyHashable: Any] }
    }
    func annotations() -> [AnyHashable: Any]! { contents }
    func writeToFile(atPath path: String!) -> Bool {
        let list = try! PropertyListSerialization.data(fromPropertyList: contents!, format: .xml, options: 0).base64EncodedString()
        let seconds = horos_contentDate!.timeIntervalSinceReferenceDate - 800_000_000
        try! "\(contents!["studyInstanceUID"]!)|5004|OsiriX Annotations SR|1.2.840.10008.5.1.4.1.1.88.33|\(seconds)|\(list)".write(toFile: path, atomically: true, encoding: .utf8)
        Self.written.append(path)
        return true
    }
}

struct BrowserDatabaseSource {
    static let process = BrowserDatabaseSource()
    func database(of object: NSManagedObject) -> DicomDatabase? { DicomDatabase.all.first { $0.managedObjectContext === object.managedObjectContext } }
}
/// What an import put in the database (DicomFileIndexer).
final class DicomDatabaseImportBatch {
    var indexedImages: [DicomImage] = [], unitedAnnotations: [DicomStudy] = []
}
struct GeneratedSeriesImport {
    static let process = GeneratedSeriesImport()
    func add(into database: DicomDatabase, writing write: (String) -> String?, indexing index: (String, DicomDatabase) -> Void) -> Void? {
        write(newFilePath()).map { index($0, database) }
    }
}
nonisolated(unsafe) var fileNumber = 0
let folder = (NSTemporaryDirectory() as NSString).appendingPathComponent("sdb-annotations-\(UUID().uuidString)")
/// A new file of a data folder, which the databases here share: each numbers its files.
func newFilePath() -> String {
    fileNumber += 1
    return (folder as NSString).appendingPathComponent("\(fileNumber).dcm")
}

func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
    let a = NSAttributeDescription()
    a.name = name
    a.attributeType = type
    a.isOptional = true
    return a
}

func relate(_ from: NSEntityDescription, _ name: String, _ to: NSEntityDescription, many: Bool) -> NSRelationshipDescription {
    let r = NSRelationshipDescription()
    r.name = name
    r.destinationEntity = to
    r.minCount = 0
    r.maxCount = many ? 0 : 1
    r.deleteRule = many ? .cascadeDeleteRule : .nullifyDeleteRule
    r.isOptional = true
    from.properties.append(r)
    return r
}

func makeModel() -> NSManagedObjectModel {
    let study = NSEntityDescription(), series = NSEntityDescription(), image = NSEntityDescription(), album = NSEntityDescription()
    study.name = "Study"; study.managedObjectClassName = "DicomStudy"
    series.name = "Series"; series.managedObjectClassName = "DicomSeries"
    image.name = "Image"; image.managedObjectClassName = "DicomImage"
    album.name = "Album"; album.managedObjectClassName = "DicomAlbum"
    let comments = ["comment", "comment2", "comment3", "comment4"].map { ($0, NSAttributeType.stringAttributeType) } + [("stateText", .integer32AttributeType)]
    study.properties = (comments + ["studyInstanceUID", "name", "patientID", "patientUID"].map { ($0, .stringAttributeType) }).map(attribute)
    // As the model has it: a study always has a state.
    study.attributesByName["stateText"]!.defaultValue = 0
    series.properties = (comments + ["name", "seriesSOPClassUID", "seriesInstanceUID", "seriesDICOMUID"].map { ($0, .stringAttributeType) }).map(attribute)
        + [attribute("id", .integer32AttributeType), attribute("date", .dateAttributeType)]
    image.properties = [attribute("pathString", .stringAttributeType), attribute("date", .dateAttributeType),
                        attribute("pathNumber", .integer64AttributeType), attribute("compressedSopInstanceUID", .binaryDataAttributeType),
                        attribute("frameID", .integer32AttributeType), attribute("numberOfFrames", .integer32AttributeType),
                        attribute("storedIsKeyImage", .booleanAttributeType)]
    album.properties = [attribute("name", .stringAttributeType), attribute("smartAlbum", .booleanAttributeType)]
    let albumStudies = relate(album, "studies", study, many: true), studyAlbums = relate(study, "albums", album, many: true)
    for r in [albumStudies, studyAlbums] { r.deleteRule = .nullifyDeleteRule }
    albumStudies.inverseRelationship = studyAlbums; studyAlbums.inverseRelationship = albumStudies
    let studySeries = relate(study, "series", series, many: true), seriesStudy = relate(series, "study", study, many: false)
    studySeries.inverseRelationship = seriesStudy; seriesStudy.inverseRelationship = studySeries
    let seriesImages = relate(series, "images", image, many: true), imageSeries = relate(image, "series", series, many: false)
    seriesImages.inverseRelationship = imageSeries; imageSeries.inverseRelationship = seriesImages
    let model = NSManagedObjectModel()
    model.entities = [study, series, image, album]
    return model
}

/// The database of the server: a private-queue context over the one store, and
/// the databases of its own that work over that store, which the driver drains.
final class DicomDatabase: NSObject {
    nonisolated(unsafe) static var workers: [DicomDatabase] = []
    /// Every database made, by which a study finds its own.
    nonisolated(unsafe) static var all: [DicomDatabase] = []
    let isShared: Bool
    func isLocal() -> Bool { !isShared }
    let managedObjectContext: NSManagedObjectContext!
    let databaseWriterGate: DatabaseWriterGate

    init(coordinator: NSPersistentStoreCoordinator, gate: DatabaseWriterGate, isShared: Bool = false) {
        self.isShared = isShared
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        managedObjectContext = context
        databaseWriterGate = gate
        super.init()
        DicomDatabase.all.append(self)
    }

    func privateQueueIndependentDatabase() -> Any! {
        let database = DicomDatabase(coordinator: managedObjectContext.persistentStoreCoordinator!, gate: databaseWriterGate, isShared: isShared)
        DicomDatabase.workers.append(database)
        return database
    }

    func objects(withIDs ids: [Any]?) -> [Any]! {
        var found: [Any] = []
        managedObjectContext.performAndWait {
            for case let id as NSManagedObjectID in ids ?? [] {
                if let object = try? managedObjectContext.existingObject(with: id) { found.append(object) }
            }
        }
        return found
    }
}

func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ block: () -> Void) {
    if let context { context.performAndWait(block) } else { block() }
}

enum HorosObjCException {
    @discardableResult static func logged(_ function: String, stack: Bool = false, _ body: () -> Void) -> Bool { body(); return false }
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    static func throwing<T, Failure: Error>(_ failure: (NSException) -> Failure, _ body: () throws -> T) throws -> T { try body() }
}

enum DicomDatabaseObjC {
    static func log(_ exception: NSException, stack: Bool, _ where: String) {}
}

struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

enum DICOMSOPClass {
    static func isStructuredReport(_ uid: String?) -> Bool { uid?.hasPrefix("1.2.840.10008.5.1.4.1.1.88.") ?? false }
}

/// The indexer: each file is a line "study|series id|series name|SOP class|seconds", filed in its study and
/// series as the real indexer files an image, numbered by its file's name. The studies then take the annotations
/// of their latest SR, and what the earlier ones that arrive add.
final class DatabaseIngest {
    static let process = DatabaseIngest()
    nonisolated(unsafe) var presets: [String] = []

    func index(_ paths: [Any]?, preset: IngestPreset, in database: DicomDatabase) -> [Any]? {
        presets.append(preset.name)
        var added: [NSManagedObject] = []
        let batch = DicomDatabaseImportBatch()
        let context = database.managedObjectContext!
        context.performAndWait {
            for case let path as String in paths ?? [] {
                let fields = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").components(separatedBy: "|")
                guard fields.count >= 5 else { continue }
                let studies = (try? context.fetch(NSFetchRequest<DicomStudy>(entityName: "Study"))) ?? []
                let study = studies.first { $0.studyInstanceUID == fields[0] } ?? {
                    let s = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
                    s.studyInstanceUID = fields[0]
                    return s
                }()
                let id = NSNumber(value: Int32(fields[1])!)
                let series = (study.series as? Set<DicomSeries>)?.first { $0.id == id && $0.name == fields[2] } ?? {
                    let s = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context) as! DicomSeries
                    s.id = id; s.name = fields[2]; s.seriesSOPClassUID = fields[3]; s.study = study
                    if fields[1] != "5004" { s.seriesInstanceUID = fields[0] + "." + fields[1]; s.seriesDICOMUID = s.seriesInstanceUID }
                    return s
                }()
                let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context) as! DicomImage
                image.pathString = path
                image.date = Date(timeIntervalSinceReferenceDate: 800_000_000 + Double(fields[4])!)
                image.pathNumber = NSNumber(value: Int64(((path as NSString).lastPathComponent as NSString).deletingPathExtension)!)
                image.series = series
                if fields[1] != "5004" { image.compressedSopInstanceUID = Data("\(series.seriesInstanceUID!).\(series.images!.count)".utf8) }
                added.append(image)
            }
            for study in Set(added.compactMap { ($0 as? DicomImage)?.series?.study }) { study.reapplyAnnotationsFromDICOMSR() }
            batch.indexedImages = added.compactMap { $0 as? DicomImage }
            if preset != .rebuild { AnnotationsSRArrivals.take(from: batch, in: database) }
            try! context.save()
            AnnotationsSRArrivals.archive(batch.unitedAnnotations)
        }
        return added.map(\.objectID)
    }
}

private enum O2Interrupt: Error {
    case invalidRequest(String)
    case exception(NSException)
}

@objc private protocol O2SharedDatabaseImage {
    var pathNumber: NSNumber? { get }
    func path() -> String?
}

/// One request of a client, as the server runs it: the files of the upload saved, then SEND.
final class O2DatabaseConnection {
    private let database: DicomDatabase
    private var _savedFiles: [String]
    private(set) var written: [Data] = []

    init(database: DicomDatabase, savedFiles: [String]) {
        self.database = database
        self._savedFiles = savedFiles
    }

    private func _requestIndexDatabase() throws -> DicomDatabase { database }
    private func writeData(_ data: Data?) { if let data { written.append(data) } }

    func upload(generatedByViewer: Bool) throws { try SEND(generatedByViewer: generatedByViewer) }

@SEND@
}
'''

DRIVER = r'''
import CoreData
import Foundation
import IsiXDatabase
import IsiXDICOMNetwork

var failures: [String] = []
func check(_ condition: Bool, _ message: @autoclosure () -> String) { if !condition { failures.append(message()) } }

let coordinator = NSPersistentStoreCoordinator(managedObjectModel: makeModel())
try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
let server = DicomDatabase(coordinator: coordinator, gate: DatabaseWriterGate())
try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(atPath: folder) }

/// A file of the server's data folder, as the upload saves one.
func file(_ study: String, _ seriesID: Int, _ name: String, _ sop: String, seconds: Int) -> String {
    let path = newFilePath()
    try! "\(study)|\(seriesID)|\(name)|\(sop)|\(seconds)".write(toFile: path, atomically: true, encoding: .utf8)
    return path
}
let srClass = "1.2.840.10008.5.1.4.1.1.88.33", ctClass = "1.2.840.10008.5.1.4.1.1.2"
func annotationsSR(_ study: String = "1.2.3", seconds: Int) -> String { file(study, 5004, "OsiriX Annotations SR", srClass, seconds: seconds) }

/// Every pruning queued so far has run.
func drain() {
    var drained = 0
    while drained < DicomDatabase.workers.count {
        DicomDatabase.workers[drained].managedObjectContext.performAndWait {}
        drained += 1
    }
}

/// The paths of a study's images in `seriesID`, sorted.
func paths(_ study: String = "1.2.3", series seriesID: Int) -> [String] {
    drain()
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    var found: [String] = []
    context.performAndWait {
        let request = NSFetchRequest<DicomImage>(entityName: "Image")
        request.predicate = NSPredicate(format: "series.id == %d AND series.study.studyInstanceUID == %@", seriesID, study)
        found = ((try? context.fetch(request)) ?? []).compactMap(\.pathString).sorted()
    }
    return found
}

func send(_ files: [String], generated: Bool = true) {
    let connection = O2DatabaseConnection(database: server, savedFiles: files)
    do { try connection.upload(generatedByViewer: generated) } catch { failures.append("SEND failed: \(error)") }
    check(connection.written.count == 1, "SEND did not answer once: \(connection.written.count)")
}

// The study on the server: one image series.
_ = DatabaseIngest.process.index((0..<3).map { _ in file("1.2.3", 1, "SER1", ctClass, seconds: 0) }, preset: .listener, in: server)
// Another study with an annotations SR of its own, which nothing here replaces.
let otherStudySR = annotationsSR("9.9.9", seconds: 50)
send([otherStudySR])

// A client's SRs, each after the other: the study keeps the last one.
let first = annotationsSR(seconds: 100)
send([first])
check(paths(series: 5004) == [first], "the first SR a client sent is not the study's one: \(paths(series: 5004))")
let second = annotationsSR(seconds: 200)
send([second])
check(paths(series: 5004) == [second], "a client's second SR did not replace the first one: \(paths(series: 5004))")
let third = annotationsSR(seconds: 210)
send([third])
check(paths(series: 5004) == [third], "a client's third SR did not replace the second one: \(paths(series: 5004))")

// The server writes its own, later (the client told it the change): it replaces the client's.
let own = annotationsSR(seconds: 300)
AnnotationsSRPruning.index(own, written: true, in: server)
check(paths(series: 5004) == [own], "the server's own SR did not replace the client's: \(paths(series: 5004))")

// The client's SR of that change, written before the server's but arriving after it: it goes.
let late = annotationsSR(seconds: 250)
send([late])
check(paths(series: 5004) == [own], "a client's SR older than the server's stayed beside it: \(paths(series: 5004))")

// An upload of a viewer's images with an SR: the images and a ROI SR stay, the SR replaces.
let image = file("1.2.3", 2, "SER2", ctClass, seconds: 400)
let roi = file("1.2.3", 5002, "OsiriX ROI SR", srClass, seconds: 400)
let withImages = annotationsSR(seconds: 400)
send([image, roi, withImages])
check(paths(series: 5004) == [withImages], "the SR of a mixed upload did not replace the earlier one: \(paths(series: 5004))")
check(paths(series: 2) == [image] && paths(series: 5002) == [roi] && paths(series: 1).count == 3,
      "an upload's other images went: \(paths(series: 2)) \(paths(series: 5002)) \(paths(series: 1))")
// Images of other series alone remove nothing.
let alone = file("1.2.3", 2, "SER2", ctClass, seconds: 900)
send([alone])
check(paths(series: 5004) == [withImages] && paths(series: 2) == [image, alone].sorted(),
      "an upload without SR changed the study's SRs: \(paths(series: 5004)) \(paths(series: 2))")

// What a client received elsewhere and forwards is filed as it came.
let forwarded = annotationsSR(seconds: 500)
send([forwarded], generated: false)
check(paths(series: 5004) == [withImages, forwarded].sorted(), "a forwarded SR replaced the study's: \(paths(series: 5004))")

check(paths("9.9.9", series: 5004) == [otherStudySR], "another study's SR went: \(paths("9.9.9", series: 5004))")
check(DatabaseIngest.process.presets.contains("sharedDatabaseGenerated") && DatabaseIngest.process.presets.contains("sharedDatabaseReceived"),
      "the uploads were not indexed with their presets: \(DatabaseIngest.process.presets)")

// --- What a client changed, on a server whose study changed since the client copied its index ------------------
/// An index of its own over the study `uid`, of two series of two images, in the album "Before"; three albums.
func index(_ uid: String, isShared: Bool) -> DicomDatabase {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: makeModel())
    try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
    let database = DicomDatabase(coordinator: coordinator, gate: DatabaseWriterGate(), isShared: isShared)
    _ = DatabaseIngest.process.index([1, 1, 2, 2].map { file(uid, $0, "SER\($0)", ctClass, seconds: 0) }, preset: .listener, in: database)
    edit(database, archives: false) { study in
        for name in ["Before", "Later", "Joined"] {
            let album = NSEntityDescription.insertNewObject(forEntityName: "Album", into: study.managedObjectContext!)
            album.setValue(name, forKey: "name")
            if name == "Before" { album.mutableSetValue(forKey: "studies").add(study) }
        }
        (study.comment, study.comment2, study.comment3) = ("copied", "to correct", "to take out")
    }
    return database
}
/// Changes the study as its setters do: the values, then its SR, then the save. Answers the SR written.
@discardableResult func edit(_ database: DicomDatabase, archives: Bool = true, savesFirst: Bool = false, _ change: (DicomStudy) -> Void) -> String? {
    let written = SRAnnotation.written.count
    database.managedObjectContext.performAndWait {
        database.managedObjectContext.refreshAllObjects()
        let study = try! database.managedObjectContext.fetch(NSFetchRequest<DicomStudy>(entityName: "Study"))[0]
        change(study)
        if savesFirst { try! database.managedObjectContext.save() }
        if archives { study.archiveAnnotationsAsDICOMSR() }
        try! database.managedObjectContext.save()
    }
    drain()
    return SRAnnotation.written.count > written ? SRAnnotation.written.last : nil
}
func album(_ name: String, _ study: DicomStudy) -> NSMutableSet {
    let albums = try! study.managedObjectContext!.fetch(NSFetchRequest<DicomAlbum>(entityName: "Album"))
    return albums.first { $0.value(forKey: "name") as? String == name }!.mutableSetValue(forKey: "studies")
}
func mark(_ study: DicomStudy, _ uid: String, _ isKey: Bool = true) {
    let image = (study.series.allObjects as! [DicomSeries]).flatMap { $0.images!.allObjects as! [DicomImage] }.first { $0.sopInstanceUID == uid }!
    image.storedIsKeyImage = isKey ? true : nil
}
/// What the index has of the study, and what its SRs say.
func state(_ database: DicomDatabase) -> (study: String, srs: [String]) {
    drain()
    var answer = ("", [String]())
    func said(_ list: NSDictionary) -> String {
        let marks = ((list["series"] as? [[String: Any]]) ?? []).flatMap { ($0["images"] as? [[String: Any]]) ?? [] }
            .filter { ($0["isKeyImage"] as? NSNumber)?.boolValue == true }.map { String(($0["sopInstanceUID"] as! String).suffix(3)) }.sorted()
        return (["comment", "comment2", "comment3"].map { list[$0] as? String ?? "" } + ["\(list["stateText"] ?? "-")"]
            + [(list["albums"] as! [String]).joined(separator: ","), marks.joined(separator: ",")] + (list["changes"] == nil ? [] : ["partial"])).joined(separator: "/")
    }
    database.managedObjectContext.performAndWait {
        database.managedObjectContext.refreshAllObjects()
        let study = try! database.managedObjectContext.fetch(NSFetchRequest<DicomStudy>(entityName: "Study"))[0]
        let srs = (study.series.allObjects as! [DicomSeries]).filter { $0.id == 5004 }.flatMap { $0.images!.allObjects as! [DicomImage] }
        answer = (said(study.annotationsAsDictionary()), srs.map { said(SRAnnotation(contentsOfFile: $0.completePath()).annotations()! as NSDictionary) })
    }
    return answer
}
/// The file a client wrote, as the server saves what it is sent, dated `seconds` from now when given.
func sent(_ path: String?, seconds: Double? = nil) -> String {
    var fields = try! String(contentsOfFile: path!, encoding: .utf8).components(separatedBy: "|")
    if let seconds { fields[4] = "\(Date().timeIntervalSinceReferenceDate - 800_000_000 + seconds)" }
    let copy = newFilePath()
    try! fields.joined(separator: "|").write(toFile: copy, atomically: true, encoding: .utf8)
    return copy
}
func upload(_ files: [String], to database: DicomDatabase, images: Int = 1) {
    let connection = O2DatabaseConnection(database: database, savedFiles: files)
    try! connection.upload(generatedByViewer: true)
    check(connection.written == [SharedDatabaseReply.upload(pathNumbers: files.map { Int32((($0 as NSString).lastPathComponent as NSString).deletingPathExtension)! })],
          "the answer to the client does not name its files")
}

do {
    let server = index("2.1", isShared: false), client = index("2.1", isShared: true)
    // On the server, since: the state, two comments and the albums.
    edit(server) { study in
        study.stateText = 4
        (study.comment, study.comment2) = ("dictated", "corrected")
        album("Before", study).remove(study)
        album("Later", study).add(study)
    }
    let marking = edit(client) { mark($0, "2.1.1.1") }
    check(state(client).study == "copied/to correct/to take out/0/Before/1.1", "the client's own copy: \(state(client))")
    upload([sent(marking, seconds: 60)], to: server)
    let after = "dictated/corrected/to take out/4/Later/1.1"
    check(state(server).study == after, "a key image marked by a client took back what changed on the server: \(state(server).study)")
    check(state(server).srs == [after], "the server does not have one whole SR of the study: \(state(server).srs)")
    // The next edits of the same client: a comment taken out and an album joined.
    let more = edit(client) { study in
        study.comment3 = nil
        album("Joined", study).add(study)
        mark(study, "2.1.2.2")
    }
    upload([sent(more, seconds: 120)], to: server)
    let last = "dictated/corrected//4/Joined,Later/1.1,2.2"
    check(state(server).study == last && state(server).srs == [last], "a comment taken out, an album joined and a second mark: \(state(server))")
    // The mark is taken out again, on the client.
    upload([sent(edit(client) { mark($0, "2.1.1.1", false) }, seconds: 180)], to: server)
    check(state(server).study == "dictated/corrected//4/Joined,Later/2.2", "a mark taken out on the client: \(state(server))")
    // Saved before it asks for the SR, as comments filled again are.
    upload([sent(edit(client, savesFirst: true) { $0.comment2 = "filled" }, seconds: 240)], to: server)
    check(state(server).study == "dictated/filled//4/Joined,Later/2.2" && state(server).srs.count == 1, "an edit saved before its SR: \(state(server))")
}

// An SR of an earlier version says all it knows, and no more.
do {
    let server = index("2.2", isShared: false), client = index("2.2", isShared: true)
    edit(server) { $0.comment = "dictated" }
    var list = SRAnnotation(contentsOfFile: edit(client) { mark($0, "2.2.1.1") }).annotations()!
    list["changes"] = nil
    let former = SRAnnotation(dictionary: list, path: nil, for: nil)!, path = newFilePath()
    former.horos_contentDate = Date().addingTimeInterval(60) as NSDate
    _ = former.writeToFile(atPath: path)
    upload([path], to: server)
    let whole = "copied/to correct/to take out/0/Before/1.1"
    check(state(server).study == whole && state(server).srs == [whole], "the whole SR of an earlier version: \(state(server))")
}

// --- Two computers that annotate one exam, and send it to each other --------------------------------------------
/// The study's latest SR, as an export has it: a copy of the file, `seconds` from now.
func export(_ database: DicomDatabase, seconds: Double) -> String {
    drain()
    var path: String?
    database.managedObjectContext.performAndWait {
        database.managedObjectContext.refreshAllObjects()
        path = try! database.managedObjectContext.fetch(NSFetchRequest<DicomStudy>(entityName: "Study"))[0].annotationsSRImage().completePath()
    }
    return sent(path, seconds: seconds)
}
do {
    let a = index("3.1", isShared: false), b = index("3.1", isShared: false)
    edit(a) { study in
        ["3.1.1.1", "3.1.1.2", "3.1.2.1"].forEach { mark(study, $0) }
        (study.comment, study.comment2, study.comment3, study.stateText) = ("of A", nil, nil, 1)
    }
    edit(b) { study in
        mark(study, "3.1.2.2")
        mark(study, "3.1.1.2")
        (study.comment, study.comment2, study.stateText) = ("of B", nil, 4)
    }
    // Taken out here: neither the mark nor the comment is to come back.
    edit(b) { study in
        mark(study, "3.1.1.2", false)
        study.comment3 = nil
    }
    let arriving = export(a, seconds: -600)
    var list = SRAnnotation(contentsOfFile: arriving).annotations()!
    (list["comment2"], list["comment3"]) = ("added by A", "to take out")
    let received = SRAnnotation(dictionary: list, path: nil, for: nil)!
    received.horos_contentDate = Date().addingTimeInterval(-600) as NSDate
    _ = received.writeToFile(atPath: arriving)
    let added = DatabaseIngest.process.index([arriving], preset: .listener, in: b)
    let both = "of B/added by A//4/Before/1.1,2.1,2.2"
    check(state(b).study == both, "the key images of another computer, in an SR earlier than the one here: \(state(b).study)")
    check(state(b).srs.contains(both), "and the SR an index made again would read: \(state(b).srs)")
    check(b.objects(withIDs: added)?.count == 1, "the SR that arrived went before whoever asked for the import read it")
    let count = state(b).srs.count
    _ = DatabaseIngest.process.index([sent(arriving)], preset: .listener, in: b)
    check(state(b).study == both && state(b).srs.count == count + 1, "the same SR again: \(state(b))")
    edit(b) { $0.stateText = 5 }
    let edited = "of B/added by A//5/Before/1.1,2.1,2.2"
    check(state(b).study == edited && state(b).srs == [edited], "the next edit leaves one SR with the marks of both: \(state(b))")

    // Back on A, and then a mark and a comment taken out on B.
    _ = DatabaseIngest.process.index([export(b, seconds: 60)], preset: .listener, in: a)
    check(state(a).study == edited, "the later SR on the first computer: \(state(a).study)")
    edit(b) { study in
        mark(study, "3.1.2.1", false)
        study.comment2 = nil
    }
    _ = DatabaseIngest.process.index([export(b, seconds: 120)], preset: .listener, in: a)
    check(state(a).study == "of B///5/Before/1.1,2.2", "a mark and a comment taken out on the other computer: \(state(a).study)")

    // An exam from a computer with several versions, whole, and an index made again from its files.
    let versions = [("3.1.1.1", -300.0), ("3.1.2.2", -200.0)].map { uid, seconds -> String in
        let one = index("3.2", isShared: false)
        edit(one) { mark($0, "3.2" + uid.dropFirst(3)) }
        return export(one, seconds: seconds)
    }
    let whole = index("3.2", isShared: false)
    _ = DatabaseIngest.process.index(versions, preset: .listener, in: whole)
    check(state(whole).study.hasSuffix("/2.2"), "versions that came together were put together: \(state(whole).study)")
    let rebuilt = index("3.2", isShared: false)
    for version in versions.reversed() { _ = DatabaseIngest.process.index([sent(version)], preset: .rebuild, in: rebuilt) }
    check(state(rebuilt).study.hasSuffix("/2.2"), "a rebuild put the versions together: \(state(rebuilt).study)")
}

print(failures.isEmpty ? "ok" : failures.joined(separator: "\n"))
'''


def method(source, signature):
    """The text of the method that starts with `signature`, to its closing brace."""
    start = source.find(signature)
    if start < 0:
        return None
    depth = 0
    for index in range(source.index('{', start), len(source)):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[source.rfind('\n', 0, start) + 1:index + 1]
    return None


def main():
    publisher = (root / 'Horos/Sources/BonjourPublisher.swift').read_text(encoding='utf-8')
    send = method(publisher, 'private func SEND(generatedByViewer: Bool) throws {')
    if send is None:
        print('FAIL: BonjourPublisher.swift has no SEND(generatedByViewer:)')
        return 1
    pruning = (root / 'Horos/Sources/AnnotationsSRPruning.swift').read_text(encoding='utf-8')
    if 'import IsiXDICOMFile\n' not in pruning:
        print('FAIL: AnnotationsSRPruning.swift no longer imports IsiXDICOMFile, which the double replaces')
        return 1
    pruning = pruning.replace('import IsiXDICOMFile\n', '')
    study = (root / 'Horos/Sources/DicomStudy.swift').read_text(encoding='utf-8')
    helpers = [method(study, f'fileprivate func {name}') for name in (
        'dicomStudyEqual(', 'dicomStudyValue(', 'dicomStudySavedValue(', 'dicomStudyEnumerate(', 'dicomStudyAdd(', 'dicomStudySet(', 'dicomStudyArg(',
        'dicomStudyPerform(_ object: Any, _ selector: String, _ argument: Any?)')] + [method(study, 'func dicomStudyGeneratedFilesDatabase(')]
    methods = [method(study, signature) for signature in (
        'public dynamic func reapplyAnnotationsFromDICOMSR()', 'public dynamic func applyAnnotations(fromDictionary',
        'public dynamic func annotationsAsDictionary()', 'func annotationsAsDictionary(saved: Bool)', 'public dynamic func archiveAnnotationsAsDICOMSR()',
        'func archiveAnnotations(replacingEarlier: Bool)')]
    if None in helpers + methods:
        print('FAIL: DicomStudy.swift no longer has the annotations this test compiles')
        return 1

    with tempfile.TemporaryDirectory(prefix='horos-sdb-annotations-') as directory:
        work = Path(directory)
        (work / 'stage.swift').write_text(STAGE.replace('@SEND@', send).replace('@HELPERS@', '\n\n'.join(helpers)).replace('@METHODS@', '\n\n'.join(methods)))
        (work / 'pruning.swift').write_text(pruning)
        (work / 'main.swift').write_text(DRIVER)
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-module-cache-path', str(work / 'cache'),
                                *isix_modules.module_flags('IsiXContracts', work / 'internal'),
                                *isix_modules.module_flags('IsiXPreferences', work / 'internal'),
                                *isix_modules.module_flags('IsiXDatabase', work / 'internal'),
                                *isix_modules.module_flags('IsiXDICOMNetwork', work / 'internal'),
                                *(str(work / name) for name in ('stage.swift', 'pruning.swift', 'main.swift')),
                                str(root / 'Horos/Sources/DicomStudy+Annotations.swift'),
                                '-o', str(work / 'check')],
                               capture_output=True, text=True, timeout=600)
        if built.returncode:
            print('FAIL: the sources do not compile with their doubles\n' + built.stderr[-3000:])
            return 1
        run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print('FAIL:', (run.stdout + run.stderr).strip()[-2000:])
            return 1
    print("shared database: each annotations SR a client sends replaces the study's earlier ones on the server, the "
          "server's own replaces the clients' and a client's older one arriving after it goes, so the study keeps the SR "
          "it reads back; an upload's other images, ROI SRs, other studies' SRs and forwarded files stay; what a client did "
          "not change stays as it is on the server; two computers that annotated one exam both have the marks of both")
    return 0


if __name__ == '__main__':
    sys.exit(main())
