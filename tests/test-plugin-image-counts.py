#!/usr/bin/env python3
"""A plugin reads how many images a study and a series have, never less than none.

The database stores the count of a study and of a series below zero when their
images are frames, and at 0 when an edit asks for it to be counted again. The
database window reads it through -noFiles, which gives the images either way;
the records of the plugin API took the stored number, so an exam of clips came
with -60 images: the chat's searches by number of images missed it, and the
chat opened the still images of a mixed exam and left its clips out.

The clips of one DICOM series are series of the database with one UID: the chat
opens each by its key, up to four viewers, and none of them twice.

The albums come with their number of studies. Those of a smart album were read
from the database one by one to be counted, at each question to the chat; the
store counts them, and the numbers are the same.

The records of IsiXDatabaseAdapter.swift, the -noFiles of DicomStudy and
DicomSeries and the chat's choice of the series it opens are compiled as they
are, over a Core Data store with the attributes they read.

    python3 tests/test-plugin-image-counts.py
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402

root = Path(__file__).resolve().parents[1]
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)


def read(path):
    return (root / path).read_text(encoding='utf-8')


def member(source, signature):
    """The declaration that starts with `signature`, up to its closing brace."""
    at = source.index(signature)
    depth, index = 0, source.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(source[index], 0)
        index += 1
        if depth == 0:
            return source[at:index]


study, series, adapter = (read(f'Horos/Sources/{name}.swift') for name in ('DicomStudy', 'DicomSeries', 'IsiXDatabaseAdapter'))
chat = read('Plugins/BuiltIn/IsiXAIChat/Sources/IsiX/IsiXDatabaseSource.swift')
records = adapter[adapter.index('    private static func comments('):adapter.index('    static func image(')].replace('private static', 'static')

HARNESS = r'''
import CoreData
import Foundation

func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ block: () -> Void) {
    if let context { context.performAndWait(block) } else { block() }
}
func _N2LogExceptionImpl(_ e: NSException, _ stack: Bool, _ function: String) { print("exception:", e) }
enum DICOMSOPClass {
    static func isStructuredReport(_ uid: String?) -> Bool { uid == "SR" }
    static func isPresentationState(_ uid: String?) -> Bool { uid == "PR" }
    static func isSupportedPrivateClasses(_ uid: String?) -> Bool { uid == "PRIVATE" }
}
enum HorosObjCException {
    @discardableResult
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    @discardableResult
    static func logged(_ function: String, stack: Bool = false, _ body: () -> Void) -> Bool { body(); return false }
}
func dicomStudyOnQueue<T>(_ context: NSManagedObjectContext?, _ body: () -> T) -> T {
    var result: T?
    N2ManagedObjectContextPerformAndWait(context) { result = body() }
    return result!
}
func dicomStudyValue(_ object: Any?, _ key: String) -> Any? { (object as AnyObject?)?.value(forKey: key) }
func dicomSeriesIntValue(_ object: Any?) -> Int32 { (object as? NSNumber)?.int32Value ?? 0 }
enum PluginDatabaseEdits { static let commentKeys = ["comment"] }

@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var numberOfFrames: NSNumber?
}
@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var seriesDICOMUID: String?, seriesInstanceUID: String?, seriesDescription: String?, name: String?
    @NSManaged var modality: String?, seriesSOPClassUID: String?, comment: String?, date: Date?
    @NSManaged var id: NSNumber?, numberOfImages: NSNumber!, stateText: NSNumber?
    @NSManaged var study: DicomStudy?
    SERIES
}
@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var studyInstanceUID: String?, patientID: String?, name: String?, studyName: String?, modality: String?
    @NSManaged var accessionNumber: String?, id: String?, patientSex: String?, referringPhysician: String?
    @NSManaged var performingPhysician: String?, institutionName: String?, reportURL: String?, comment: String?
    @NSManaged var date: Date?, dateOfBirth: Date?, dateAdded: Date?
    @NSManaged var numberOfImages: NSNumber!, stateText: NSNumber?, lockedStudy: NSNumber?
    @NSManaged var series: NSSet?
    STUDY
}

// The records of the plugin API: what the adapter sets.
struct IsiXDatabaseRecordID { var study: String, series: String? }
struct IsiXStudy {
    var studyInstanceUID: String, patientID: String?, patientName: String?, studyDescription: String?, studyDate: Date?
    var modalities: [String], seriesCount: Int
    var accessionNumber: String?, studyID: String?, patientBirthDate: Date?, patientSex: String?, referringPhysician: String?
    var performingPhysician: String?, institutionName: String?, dateAdded: Date?, report: String?, databaseID: IsiXDatabaseRecordID?
    var imageCount = 0, comments: [String] = [], state = 0, isLocked = false
}
struct IsiXSeries {
    var seriesInstanceUID: String, studyInstanceUID: String, seriesDescription: String?, modality: String?, seriesNumber: Int?
    var imageCount: Int
    var seriesDate: Date?, sopClassUID: String?, databaseID: IsiXDatabaseRecordID?, databaseKey: String?
    var comments: [String] = [], state = 0
}
enum Adapter {
RECORDS
}
struct IsiXAlbum { var name: String, isSmart: Bool, studyCount: Int }
@objc(DicomAlbum) final class DicomAlbum: NSManagedObject {
    @NSManaged var name: String?, predicateString: String?, smartAlbum: NSNumber?, studies: NSSet?
}
let DicomDatabaseStudyEntityName = "Study"
final class DicomDatabase {
    /// A rule Core Data refuses is counted as NSNotFound.
    static var refused: String?
    static func predicate(forSmartAlbumFilter filter: String?) -> NSPredicate? { filter.flatMap { $0.isEmpty ? nil : NSPredicate(format: $0) } }
    func countObjects(forEntity name: String, predicate: NSPredicate) -> UInt {
        if predicate.predicateFormat == Self.refused { return UInt(bitPattern: NSNotFound) }
        let request = NSFetchRequest<NSManagedObject>(entityName: name)
        request.predicate = predicate
        return UInt(try! context.count(for: request))
    }
}
/// The albums as the adapter gives them.
final class Albums {
    /// The searches that brought studies.
    var searches = 0
    func database() throws -> DicomDatabase { DicomDatabase() }
    func albumObjects() throws -> [DicomAlbum] {
        let request = NSFetchRequest<DicomAlbum>(entityName: "Album")
        request.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        return try context.fetch(request)
    }
    func fetch(_ name: String, _ predicate: NSPredicate) throws -> [NSManagedObject] {
        searches += 1
        let request = NSFetchRequest<NSManagedObject>(entityName: name)
        request.predicate = predicate
        return try context.fetch(request)
    }
ALBUMS
}

/// The database as the chat has it.
final class IsiXDatabase {
    var study: DicomStudy?
    var opened: [String] = []
    func series(inStudy uid: String) throws -> [IsiXSeries] {
        ((study?.series?.allObjects ?? []) as! [DicomSeries]).compactMap { Adapter.series($0, study: uid) }
            .sorted { $0.seriesInstanceUID < $1.seriesInstanceUID }
    }
    func openViewer(forSeries uid: String) throws { opened.append(uid) }
}
final class Chat {
    static let maximumViewers = 4
    static let documentModalities: Set<String> = ["SR", "PR"]
    let database = IsiXDatabase()
    CHAT
}

func entity(_ name: String, strings: [String] = [], dates: [String] = [], numbers: [String]) -> NSEntityDescription {
    let entity = NSEntityDescription()
    entity.name = name
    entity.managedObjectClassName = "Dicom" + name
    entity.properties = [(strings, NSAttributeType.stringAttributeType), (dates, .dateAttributeType), (numbers, .integer32AttributeType)].flatMap { names, type in
        names.map { let a = NSAttributeDescription(); a.name = $0; a.attributeType = type; a.isOptional = true; return a }
    }
    return entity
}
let studies = entity("Study", strings: ["studyInstanceUID", "patientID", "name", "studyName", "modality", "accessionNumber", "id", "patientSex",
    "referringPhysician", "performingPhysician", "institutionName", "reportURL", "comment"], dates: ["date", "dateOfBirth", "dateAdded"],
    numbers: ["numberOfImages", "stateText", "lockedStudy"])
let serieses = entity("Series", strings: ["seriesDICOMUID", "seriesInstanceUID", "seriesDescription", "name", "modality", "seriesSOPClassUID", "comment"],
    dates: ["date"], numbers: ["id", "numberOfImages", "stateText"])
let images = entity("Image", numbers: ["numberOfFrames"])
for (one, many, other, inverse) in [(studies, "series", serieses, "study"), (serieses, "images", images, "series")] {
    let to = NSRelationshipDescription(), back = NSRelationshipDescription()
    to.name = many; to.destinationEntity = other; to.maxCount = 0; to.inverseRelationship = back; to.isOptional = true
    back.name = inverse; back.destinationEntity = one; back.maxCount = 1; back.inverseRelationship = to; back.isOptional = true
    one.properties.append(to); other.properties.append(back)
}
let albums = entity("Album", strings: ["name", "predicateString"], numbers: ["smartAlbum"])
let holds = NSRelationshipDescription(), isIn = NSRelationshipDescription()
holds.name = "studies"; holds.destinationEntity = studies; holds.maxCount = 0; holds.inverseRelationship = isIn; holds.isOptional = true
isIn.name = "albums"; isIn.destinationEntity = albums; isIn.maxCount = 0; isIn.inverseRelationship = holds; isIn.isOptional = true
albums.properties.append(holds); studies.properties.append(isIn)
let model = NSManagedObjectModel()
model.entities = [studies, serieses, images, albums]
let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: CommandLine.arguments[1]), options: nil)
let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
context.persistentStoreCoordinator = coordinator

/// A study of (SOP class or modality, images, frames of their file), with the
/// counts the import stores, or at 0 for those to be counted again.
func add(_ uid: String, _ rows: [(String, Int, Int32)], counted: Bool) -> DicomStudy {
    let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
    study.studyInstanceUID = uid
    var sum: Int32 = 0, frames = false
    for (index, (kind, count, framesOfFile)) in rows.enumerated() {
        let series = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context) as! DicomSeries
        series.seriesDICOMUID = "\(uid).\(index + 1)"; series.modality = kind; series.seriesSOPClassUID = kind; series.study = study
        for _ in 0..<count {
            let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context) as! DicomImage
            image.numberOfFrames = NSNumber(value: framesOfFile)
            image.setValue(series, forKey: "series")
        }
        if kind == "SR" { continue }
        series.numberOfImages = NSNumber(value: !counted ? 0 : framesOfFile > 1 ? -Int32(count) : Int32(count))
        sum += Int32(count)
        frames = frames || framesOfFile > 1
    }
    study.numberOfImages = NSNumber(value: !counted ? 0 : frames ? -sum : sum)
    return study
}

var failed = false
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failed = true } }

let exams: [(name: String, rows: [(String, Int, Int32)], series: [Int], study: Int)] = [
    ("an echo of 60 frames", [("US", 60, 60)], [60], 60),
    ("an exam of still images, a clip and a report", [("US", 20, 1), ("US", 60, 60), ("SR", 1, 1)], [20, 60, 0], 80),
    ("a CT", [("CT", 12, 1), ("CT", 3, 1)], [12, 3], 15),
    ("a report", [("SR", 1, 1)], [0], 0),
]
for (index, exam) in exams.enumerated() {
    for counted in [true, false] {
        let uid = "1.\(index + 1).\(counted ? 1 : 0)", row = add(uid, exam.rows, counted: counted)
        let state = counted ? "" : ", to be counted again,"
        // The study first: a plugin asks for it before its series.
        let study = Adapter.study(row)?.imageCount
        check(study == exam.study, "\(exam.name)\(state) reaches a plugin with \(study ?? .min) images, not \(exam.study)")
        let database = IsiXDatabase()
        database.study = row
        let series = try! database.series(inStudy: uid).map(\.imageCount)
        check(series == exam.series, "the series of \(exam.name)\(state) reach a plugin with \(series) images, not \(exam.series)")
        check(study == row.noFiles()?.intValue, "the count of \(exam.name)\(state) is not the one of the database window")
    }
}
let chat = Chat()
chat.database.study = add("2.1", exams[1].rows, counted: true)
check(chat.openStudy(chat.database.study!) && chat.database.opened == ["2.1.1", "2.1.2"],
      "the chat opens \(chat.database.opened) of an exam of still images, a clip and a report")
// Clips of one DICOM series, saved: each has a key.
for clips in [3, 6] {
    let study = add("3.\(clips)", Array(repeating: ("US", 1, 60), count: clips), counted: true)
    for case let series as DicomSeries in study.series! { series.seriesDICOMUID = "3.\(clips).1" }
    try! context.save()
    let chat = Chat()
    chat.database.study = study
    let keys = Set(study.series!.map { ($0 as! DicomSeries).objectID.uriRepresentation().absoluteString })
    check(chat.openStudy(study) && chat.database.opened.count == min(clips, 4) && Set(chat.database.opened).count == min(clips, 4)
          && keys.isSuperset(of: chat.database.opened), "of \(clips) clips of one series the chat opens \(chat.database.opened)")
}
// The albums: a study with several series of the modality counts once, and one not saved yet counts.
let rules = ["Clips": "ANY series.modality == 'US'", "Everything": "TRUEPREDICATE", "No rule": "", "Refused": "name == 'x'"]
DicomDatabase.refused = NSPredicate(format: rules["Refused"]!).predicateFormat
for (name, rule) in rules {
    let album = NSEntityDescription.insertNewObject(forEntityName: "Album", into: context) as! DicomAlbum
    album.name = name; album.predicateString = rule; album.smartAlbum = true
}
let kept = NSEntityDescription.insertNewObject(forEntityName: "Album", into: context) as! DicomAlbum
kept.name = "Kept"; kept.studies = [chat.database.study!]
try! context.save()
_ = add("4.1", [("US", 2, 1), ("US", 1, 1)], counted: true)
let reader = Albums()
var wanted = ["Kept": 1, "No rule": 0, "Refused": 0]
for name in ["Clips", "Everything"] { wanted[name] = try! reader.fetch("Study", NSPredicate(format: rules[name]!)).count }
reader.searches = 0
let listed = try! reader.albums()
check(Dictionary(uniqueKeysWithValues: listed.map { ($0.name, $0.studyCount) }) == wanted, "the albums have \(listed.map { ($0.name, $0.studyCount) }) studies, not \(wanted)")
check(wanted["Clips"]! < wanted["Everything"]! && wanted["Clips"]! > 1, "the made-up studies tell nothing of the counts: \(wanted)")
check(listed.filter(\.isSmart).count == 4 && reader.searches == 0, "\(reader.searches) smart albums had their studies read to be counted")
if failed { exit(1) }
print("ok")
'''

source = (HARNESS.replace('    SERIES\n', member(series, 'public func horosImages()') + '\n' + member(series, '@objc public func noFiles()') + '\n')
          .replace('    STUDY\n', member(study, '@objc public dynamic func noFiles()') + '\n')
          .replace('RECORDS\n', records + '\n')
          .replace('ALBUMS\n', ''.join(member(adapter, signature) + '\n' for signature in (
              'private static func album(', 'private func studies(of album: DicomAlbum)', 'private func studyCount(', 'func albums()')))
          .replace('    CHAT\n', member(chat, 'func openStudy(') + '\n'))

with tempfile.TemporaryDirectory(prefix='isix-plugin-counts-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(source, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'), '-o', str(folder / 'test')],
                           capture_output=True, text=True, timeout=280)
    if built.returncode:
        sys.exit('FAIL: does not compile:\n' + built.stderr[-4000:])
    run = subprocess.run([str(folder / 'test'), str(folder / 'Database.sql')], capture_output=True, text=True, timeout=60)
if run.returncode or run.stdout.strip() != 'ok':
    print(run.stdout.strip() or 'FAIL: the harness stopped: ' + run.stderr[-1500:])
    sys.exit(1)
print('PASS: a plugin gets the images of a study and of each series as the database window counts them, frames and '
      'counts to be made again included, the chat opens the clips of a mixed exam, and the albums come with their number of studies')
