#!/usr/bin/env python3
"""Each study has a report file of its own, and is given back only that one.

Studies of one patient can have the same accession number, when one order asked
for several procedures. The report's name was made of the patient and that
number, so they had one file: creating the report of the second replaced the
first one's, importing the second gave it the report of the first, and deleting
one deleted both.

What runs here is the code of the checkout, compiled with swiftc over a real
Core Data store and real files: the names (Reports), the creation of a rich text
report (Reports.createNewReport with the real HorosCreateReportFromTemplate),
the search for a report file (DatabaseReportConsistency, behind
-checkForExistingReportForStudy:) and IsiXDatabase. The preparation of the text,
the alerts and the editor are stand-ins.

- two studies of one patient and accession number get two files, and creating
  the second leaves the first as it was; a file already at the destination,
  which no study may have any more, is left too;
- the second study, imported after the first has its report, gets none, under
  the current name or a former one;
- a report that a picture made an RTFD package is found by its name too;
- a report with a former name stays attached, and one the index lost is found
  again while a single study can claim it, by the accession number or by the
  Study ID; not when another study has the file, or could have had the name,
  written in another case or as its Study ID; not when the search is told that
  other studies are still to come;
- a report SR imported again gets the document it was made from, by its
  contents, when that is still there, under a former name, the one it has in
  the SR or the one an import gave it, and no study has it;
- the document an import attaches over the one of an SR is the only one of the
  study: the other goes when an SR has it, and is kept apart when none does;
- once an SR brought another document, or a rebuild all of them, a study has one
  document in the reports folder: those replaced go when a report SR the
  study still has holds them, and to the recovered reports when none does, as
  when the SR that did was replaced by the newer version. A document
  that may be of another study, or that nothing says the study of, stays;
- a report edited after its SR was made stays when that SR comes back, as from a
  client that corrected the study, and is archived again, and a complete rebuild
  leaves it to the study, with or without the former index; a newer SR brings its
  document, and so does one that replaces a document an SR holds;
- of a report edited here and another version a client sends before that edit is
  archived, the study has the later and the recovered reports the other, and the
  user is told where once the import is saved; without an edit here nothing is
  said, and without a copy the SR of the client is not archived over;
- a complete rebuild while reports are not archived links again the document
  the former index had for each study, whatever its name says of a patient that
  was corrected or unified, and gives no other study what was the report of one;
- a report whose file is lost is brought back from the SR of its study by the
  check of the reports, which a rebuild ends with; one whose SR is empty, since
  the user deleted it, or on a volume that is out is left to the archive;
- an explicit local, remote or relative report, and one on a volume that is
  out, stay as they are.

- a file two studies have goes only with the last of them, whether the study is
  deleted (the real -validateForDelete:, after the save) or a client of the
  shared database clears its report (the real SETVA of BonjourPublisher). The
  browser's Delete Report is in test-viewer-report-own-study.py.

The order of an import and of a rebuild is read from their sources.

`<git revision>` as an optional argument takes the sources of that revision,
the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
root=Path(__file__).resolve().parent.parent
sys.path.insert(0,str(root/'tests'))
from isix_modules import module_flags
from importlib import util
spec=util.spec_from_file_location('swift_idiom_indicator',root/'tools/swift-idiom-indicator.py')
indicator=util.module_from_spec(spec); spec.loader.exec_module(indicator)
revision=sys.argv[1] if len(sys.argv)>1 else None

def read(name):
    path=f'Horos/Sources/{name}'
    if revision is None: return (root/path).read_text()
    return subprocess.run(['git','-C',str(root),'show',f'{revision}:{path}'],check=True,capture_output=True).stdout.decode()

def member(source,signature):
    """A declaration of Swift, from the line of `signature` through its closing brace."""
    at=source.rindex('\n',0,source.index(signature))+1
    code=indicator.swift_code(source)
    depth,index=0,code.index('{',at)
    while True:
        depth+={'{':1,'}':-1}.get(code[index],0)
        index+=1
        if depth==0: return source[at:index]+'\n'

consistency=read('DatabaseReportConsistency.swift')
consistency=consistency[consistency.index('struct DatabaseReportConsistency {'):]
helpers=member(read('DicomDatabase+Instance.swift'),'enum DicomDatabaseObjC {')
reports=read('Reports.swift')
filescope=''.join(member(reports,each) for each in ('private func formatArgument(','private func preparation('))
names=''.join(member(reports,each) for each in (
    'class func getUniqueFilename(','class func patientAndAccession(','class func formerFilenames(','class func getOldUniqueFilename(',
    'func createNewReport(','private func tellPartsLeftOut(') if each in reports)
deletion=member(read('DicomStudy.swift'),'public override func validateForDelete() throws')
clearing=member(read('BonjourPublisher.swift'),'private func SETVA(')
requests=read('SharedDatabaseRequests.swift')
requests=requests[requests.index('@objc(HorosSharedDatabaseRequests)'):requests.index('/// How a requested path relates to the database.')]
# The editor and the alerts: nothing opens.
names=names.replace('NSWorkspace.shared.','Workspace.').replace('BrowserDatabaseSource.process.browserDatabase?','Database.shown?')
program=r'''
import AppKit
import CoreData
import IsiXDatabase
import IsiXDICOMFile
import IsiXDICOMNetwork
import Synchronization
// Stand-ins for what the helpers reach: an exception ends the test, as
// N2LogExceptionWithStackTrace did.
enum HorosObjCException {
    static func perform(_ block: () -> Void) throws { block() }
    @discardableResult static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    static func logged(_ function: String, stack: Bool, _ body: () -> Void) { body() }
}
let HorosObjCExceptionKey = "HorosObjCException"
func _N2LogExceptionImpl(_ e: NSException, _ stack: Bool, _ function: UnsafePointer<CChar>) { abort() }
func DicomDatabaseLogStackTrace(_ message: String) { abort() }
func DicomDatabaseLogError(_ function: UnsafePointer<CChar>, _ file: UnsafePointer<CChar>, _ line: Int32, _ message: String) { abort() }
final class N2Debug { static func isActive() -> Bool { return false } }
func unifiedLogv(_ format: StaticString, _ arguments: [CVarArg]) {}
typealias N2DirectoryEnumerator = NSEnumerator
extension FileManager { func enumerator(atPath path: String, filesOnly: Bool, recursive: Bool) -> NSEnumerator { return NSArray().objectEnumerator() } }
HELPERS
enum DicomFile {
    static func nSreplaceBadCharacter(_ string: String?) -> String! { ImportedText.cleaned(string as NSString?).map { $0 as String } }
}
enum HorosAlertPanel {
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        print("failed: \(message)"); exit(1)
    }
    nonisolated(unsafe) static var told: [String] = []
    static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) { told.append(message) }
}
enum Workspace { static func openDocument(atPath path: String, applicationIdentifiers: [String]) {} }
func HorosFillAttributedReport(_ text: NSMutableAttributedString, _ values: [AnyHashable: Any]?, _ dicomValue: (String?) -> String?) {}
FILESCOPE
final class Reports: NSObject {
    static let templatesTold = Mutex<Set<String>>([])
    func reportFieldValues(forStudy study: NSManagedObject!) -> NSDictionary! { NSDictionary() }
    func firstSeriesImagePaths(_ study: NSManagedObject!) -> [String?]? { nil }
    func dicomValue(from paths: [String?]?) -> (String?) -> String? { { _ in nil } }
    func wordReportDestination(inDirectory path: String!, uniqueFilename: String!) -> String { "" }
    func createNewWordReport(forStudy study: NSManagedObject!, toDestinationPath path: String!) -> Bool { false }
    func createNewPagesReport(forStudy study: NSManagedObject!, toDestinationPath path: String!) -> Bool { made(path) }
    func createNewOpenDocumentReport(forStudy study: NSManagedObject!, toDestinationPath path: String!) -> Bool { made(path) }
    /// Where the generators that need another application were told to write.
    var destinations: [String] = []
    func made(_ path: String) -> Bool { destinations.append(path); return true }
NAMES
}
final class Database: NSObject {
    nonisolated(unsafe) static var shown: Database?
    var reportsDir: String = ""
    var baseDirPath: String! = "/a-database-elsewhere"
    func reportsDirPath() -> String! { return reportsDir }
    var managedObjectContext: NSManagedObjectContext?
    var managedObjectModel: NSManagedObjectModel! { NSManagedObjectModel() }
    func object(withID id: String) -> Any? { managedObjectContext?.registeredObjects.first { $0.objectID.uriRepresentation().absoluteString == id } }
    func save(_ error: NSErrorPointer) -> Bool { (try? managedObjectContext?.save()) != nil }
}
typealias DicomDatabase = Database
/// The actions the real context keeps for the save under way, and runs once it succeeded.
final class SavingContext: NSManagedObjectContext, @unchecked Sendable {
    private var actions: [() -> Void] = [], next: [() -> Void] = []
    @objc(performAfterSuccessfulSave:) func perform(afterSuccessfulSave action: (() -> Void)!) { actions.append(action) }
    func perform(afterNextSuccessfulSave action: (() -> Void)!) { next.append(action) }
    private var discarding: [() -> Void] = []
    func perform(afterDiscardingChanges action: (() -> Void)!) { discarding.append(action) }
    override func rollback() {
        super.rollback()
        let undone = discarding
        (actions, next, discarding) = ([], [], [])
        undone.forEach { $0() }
    }
    override func save() throws {
        actions = []
        try super.save()
        let done = actions + next
        (actions, next, discarding) = ([], [], [])
        done.forEach { $0() }
    }
}
typealias N2ManagedObjectContext = SavingContext
/// The series and the images of the report SRs of a study. An SR is here a text file: the name of its document, then its text.
final class DicomSeries: NSObject { let name: String?, images: NSSet?; init(_ name: String, _ files: [String]) { self.name = name; images = NSSet(array: files.map(DicomImage.init)) } }
final class DicomImage: NSObject {
    private let file: String
    init(_ file: String) { self.file = file }
    func path() -> String! { file }
    static func completePath(forLocalPath path: String?, directory: String?) -> String! { path }
    func completePathResolved() -> String! { file }
    let date: Date! = Date()
}
/// Moves the document extracted to the reports folder, as the import does.
func DicomDatabasePrepareImportedReport(_ context: NSManagedObjectContext?, _ extracted: String, _ folder: String, _ name: String, _ error: NSErrorPointer) -> String? {
    guard (try? FileManager.default.moveItem(atPath: extracted, toPath: folder + "/" + name)) != nil else { return nil }
    DicomDatabaseCleanReportExtractionParent(extracted)
    return "REPORTS/" + name
}
nonisolated(unsafe) var extractions: [String] = []
func DicomDatabaseCleanReportExtractionParent(_ report: String?) { try? FileManager.default.removeItem(atPath: (report! as NSString).deletingLastPathComponent) }
extension Database {
    static func extractReportSR(_ archive: String!, contentDate: Date!, error: NSErrorPointer) -> String! {
        guard let lines = text(archive)?.components(separatedBy: "\n"), lines.count == 2 else { return nil }
        let folder = NSTemporaryDirectory() + "/.horos-report-" + UUID().uuidString, path = folder + "/" + lines[0]
        extractions.append(folder)
        try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try! lines[1].write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }
    var dataBaseDirPath: String! { baseDirPath }
    func isLocal() -> Bool { true }
    func studyEntity() -> NSEntityDescription! { entity }
    func objects(forEntity entity: NSEntityDescription!) -> [Any]! { try! managedObjectContext!.fetch(NSFetchRequest<DicomStudy>(entityName: "Study")) }
}
/// An SR was written when its file was.
enum SRAnnotation {
    static func version(ofFileAtPath path: String) -> OwnReportVersion? {
        guard let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd HHmmss.SSS"
        let parts = formatter.string(from: date).components(separatedBy: " ")
        return OwnReportVersion(creationDate: parts[0], creationTime: parts[1], contentDate: nil, contentTime: nil, timezoneOffset: nil)
    }
}
REQUESTS
/// The connection of a client of the shared database, for the request that clears a report.
final class Connection {
    let database: Database, address = "client"
    init(_ database: Database) { self.database = database }
    func _requestIndexDatabase() throws -> Database { database }
    func _rejectRequest(_ reason: String) -> NSError { NSError(domain: reason, code: 1) }
    func _refreshBrowser() {}
    func clearReport(of study: DicomStudy) { try! SETVA(objectID: study.objectID.uriRepresentation().absoluteString, value: nil, key: "reportURL") }
CLEARING
}
@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var patientUID: String?
    @NSManaged var reportURL: String?
    var studyInstanceUID: String? { value(forKey: "studyInstanceUID") as? String }
    nonisolated(unsafe) static var archives: [NSManagedObjectID: [String]] = [:]
    var series: NSSet? { NSSet(array: [DicomSeries("OsiriX Report SR", Self.archives[objectID] ?? []), DicomSeries("Chest", [base.appendingPathComponent("not an SR")])]) }
    nonisolated(unsafe) static var archived: [DicomStudy] = []
    func archiveReportAsDICOMSR() { Self.archived.append(self) }
    func reportImage() -> DicomImage! { Self.archives[objectID]?.last.map(DicomImage.init) }
    /// The SR of a report that was deleted has no document.
    var hasArchivedReport: Bool { !(text(reportImage()?.path()) ?? "").isEmpty }
DELETION
}
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ block: () -> Void) { block() }
func DicomDatabaseReportsHaveSameContents(_ existing: String?, _ incoming: String?) -> Bool { HorosReportsHaveSameContents(existing, incoming) }
CONSISTENCY
extension Database {
    func checkForExistingReport(forStudy study: NSManagedObject!) { DatabaseReportConsistency(database: self).attachExistingReport(to: study) }
}
func check(_ value: Bool, _ what: String) { if !value { print("failed: \(what)"); exit(1) } }

let entity = NSEntityDescription()
entity.name = "Study"
entity.managedObjectClassName = "DicomStudy"
entity.properties = ["patientUID", "accessionNumber", "studyInstanceUID", "id", "reportURL"].map {
    let attribute = NSAttributeDescription()
    attribute.name = $0
    attribute.attributeType = .stringAttributeType
    attribute.isOptional = true
    return attribute
}
let model = NSManagedObjectModel()
model.entities = [entity]
let base = CommandLine.arguments[1] as NSString
/// A database with no study and an empty reports folder.
func emptyDatabase(_ name: String) -> Database {
    let db = Database()
    db.baseDirPath = base.appendingPathComponent(name)
    db.reportsDir = (db.baseDirPath as NSString).appendingPathComponent("REPORTS")
    check((try? FileManager.default.createDirectory(atPath: db.reportsDir, withIntermediateDirectories: true)) != nil, "reports folder")
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    check((try? coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                               at: URL(fileURLWithPath: db.baseDirPath + "/Database.sql"))) != nil, "store")
    let context = SavingContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    db.managedObjectContext = context
    Database.shown = db
    DicomStudy.archived = []
    return db
}
extension Database {
    func file(_ name: String) -> String { (reportsDir as NSString).appendingPathComponent(name) }
    func write(_ name: String, _ text: String = "report") { check(FileManager.default.createFile(atPath: file(name), contents: Data(text.utf8)), "\(name) written") }
    func study(_ uid: String, accession: String? = "A/77", id: String? = nil, patient: String = "DOE JANE-42-19700101") -> DicomStudy {
        let study = DicomStudy(entity: entity, insertInto: managedObjectContext)
        for (key, value) in ["patientUID": patient, "accessionNumber": accession, "studyInstanceUID": uid, "id": id] { study.setValue(value, forKey: key) }
        check((try? managedObjectContext?.save()) != nil, "study saved")
        return study
    }
    /// What the index keeps for the study's report once it looked for one.
    func found(_ study: DicomStudy) -> String? {
        checkForExistingReport(forStudy: study)
        return study.reportURL
    }
}
func text(_ path: String?) -> String? { path.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } }

// --- creating ---
do {
    let db = emptyDatabase("creating")
    let template = NSAttributedString(string: "TEMPLATE").rtf(from: NSRange(location: 0, length: 8), documentAttributes: [:])!
    check(FileManager.default.createFile(atPath: db.baseDirPath + "/ReportTemplate.rtf", contents: template), "template")
    let chest = db.study("1.2.1"), abdomen = db.study("1.2.2")
    let reports = Reports()
    check(reports.createNewReport(chest, destination: db.reportsDir + "/", type: 1), "the first report was not created")
    let first = chest.reportURL
    check(text(first)?.contains("TEMPLATE") ?? false, "the first report is not made from the template")
    check((try? "THE CHEST REPORT".write(toFile: first!, atomically: true, encoding: .utf8)) != nil, "report edited")
    check(reports.createNewReport(abdomen, destination: db.reportsDir + "/", type: 1), "the second report was not created")
    check(text(first) == "THE CHEST REPORT", "creating the second report replaced the first")
    check(abdomen.reportURL != first && text(abdomen.reportURL)?.contains("TEMPLATE") ?? false, "the two studies have one report file")
    // A report of its own that the study no longer has: kept on the disk when another was attached.
    chest.reportURL = nil
    check(reports.createNewReport(chest, destination: db.reportsDir + "/", type: 1), "the third report was not created")
    check(text(first) == "THE CHEST REPORT" && chest.reportURL != first, "a new report replaced a file that was there")
    check(HorosAlertPanel.told.isEmpty, "a template that is kept whole is said not to be: \(HorosAlertPanel.told)")
    // A template with a letterhead: the report is made without it, and the user is told, once.
    let letterhead = "{\\rtf1\\ansi{\\fonttbl{\\f0 Helvetica;}}{\\header\\pard HOSPITAL\\par}{\\footer\\pard Dr. A\\par}\\pard\\f0 TEMPLATE\\par}"
    check(FileManager.default.createFile(atPath: db.baseDirPath + "/ReportTemplate.rtf", contents: Data(letterhead.utf8)), "letterhead")
    for study in [chest, abdomen] {
        study.reportURL = nil
        check(reports.createNewReport(study, destination: db.reportsDir + "/", type: 1) && text(study.reportURL)?.contains("TEMPLATE") ?? false, "no report from a letterhead")
        try? FileManager.default.removeItem(atPath: study.reportURL!)
    }
    check(HorosAlertPanel.told.count == 1 && HorosAlertPanel.told[0].contains("ReportTemplate.rtf"), "the user was told \(HorosAlertPanel.told.count) times of a template that is not kept")
    chest.reportURL = first
    // The other editors get a free name too.
    for (type, pathExtension) in [(Int32(2), "pages"), (5, "odt")] {
        for study in [chest, abdomen] { _ = reports.createNewReport(study, destination: db.reportsDir + "/", type: type) }
        let last = reports.destinations.suffix(2)
        check(Set(last).count == 2 && last.allSatisfy { $0.hasSuffix("." + pathExtension) }, "\(pathExtension): one destination for two studies")
        db.write((last.first! as NSString).lastPathComponent)
        _ = reports.createNewReport(chest, destination: db.reportsDir + "/", type: type)
        check(reports.destinations.last != last.first, "\(pathExtension): the destination is a file that is there")
        try? FileManager.default.removeItem(atPath: last.first!)
    }
    // The name says the study, so the index can be made again from the files.
    check(chest.reportURL != nil && (first! as NSString).lastPathComponent.hasPrefix("DOE JANE-42-19700101-A-77-"), "the name does not say the patient and the accession number")
    chest.reportURL = nil; abdomen.reportURL = nil
    check(db.found(abdomen) != nil && db.found(chest) != nil && chest.reportURL != abdomen.reportURL, "the two studies were given one file")
    check(text(db.baseDirPath + "/" + (chest.reportURL ?? "")) == "THE CHEST REPORT", "a study did not find its own report by its name")
}

// --- importing the second study once the first has its report ---
do {
    let db = emptyDatabase("importing")
    let chest = db.study("1.2.1", id: "1")
    db.write(Reports.getUniqueFilename(chest) + ".rtf")
    check(db.found(chest) == "REPORTS/" + Reports.getUniqueFilename(chest) + ".rtf", "the report of the study is not found by its name")
    check(DicomStudy.archived == [chest], "the report found was not archived")
    check(db.found(db.study("1.2.2", id: "1")) == nil, "the second study was given the report of the first")
    check(DicomStudy.archived == [chest], "the second study archived the report of the first")
}

// --- a rich text report that took a picture is a package ---
do {
    let db = emptyDatabase("a package")
    let chest = db.study("1.2.1"), name = Reports.getUniqueFilename(chest) + ".rtfd"
    check((try? FileManager.default.createDirectory(atPath: db.file(name), withIntermediateDirectories: true)) != nil, "package made")
    db.write(name + "/TXT.rtf")
    check(db.found(chest) == "REPORTS/" + name && DicomStudy.archived == [chest], "the package with the name of the study is not its report: \(chest.reportURL ?? "none")")
}

// --- reports with a former name ---
for (name, former) in [("accession number", "DOE JANE-42-19700101-A-77"), ("Study ID", "DOE JANE-42-19700101-1")] {
    let db = emptyDatabase("former " + name)
    db.write(former + ".rtf")
    let stored = "REPORTS/" + former + ".rtf"
    let chest = db.study("1.2.1", id: "1")
    DatabaseReportConsistency(database: db).attachExistingReport(to: chest, WITHOUTFORMER)
    check(chest.reportURL == nil, "\(name): a former name was taken before the other studies were there")
    check(db.found(chest) == stored, "\(name): a report only one study can claim is not found again")
    check(db.found(chest) == stored, "\(name): the report did not stay attached")
    let abdomen = db.study("1.2.2", id: "1", patient: "Doe Jane-42-19700101")
    check(db.found(abdomen) == nil, "\(name): the second study was given the report of the first")
    chest.reportURL = nil
    check(db.found(chest) == nil && db.found(abdomen) == nil, "\(name): a report two studies can claim was given to one")
    // Another accession number and another Study ID: nobody else can claim it.
    abdomen.setValue("B12", forKey: "accessionNumber"); abdomen.setValue("2", forKey: "id")
    check(db.found(abdomen) == nil && db.found(chest) == stored, "\(name): a study with other numbers hid the report")
    // A study with the number as its Study ID had the same name.
    chest.reportURL = nil
    abdomen.setValue(name == "Study ID" ? "1" : "A-77", forKey: name == "Study ID" ? "accessionNumber" : "id")
    check(db.found(chest) == nil, "\(name): the name of a report was not compared with every former name of the other study")
}
do {
    // The file is the report of a study whose numbers give another name.
    let db = emptyDatabase("used")
    db.write("DOE JANE-42-19700101-A-77.rtf")
    let other = db.study("1.2.9", accession: "Z1", patient: "ROE JOHN-7-19600101")
    other.reportURL = "REPORTS/DOE JANE-42-19700101-A-77.rtf"
    check(db.found(db.study("1.2.1")) == nil, "the file another study has as its report was given to a second one")
}

// --- the SR of a report with a former name, imported again ---
SAMEDOCUMENT

// --- what is attached already ---
do {
    let db = emptyDatabase("attached")
    db.write("DOE JANE-42-19700101-A-77.rtf", "former name"); db.write("Attached-QA.rtf", "imported report")
    let former = "REPORTS/DOE JANE-42-19700101-A-77.rtf"
    let study = db.study("1.2.1")
    func after(_ report: String?) -> String? { study.reportURL = report; return db.found(study) }
    check(after(db.file("Attached-QA.rtf")) == db.file("Attached-QA.rtf"), "attached kept")
    check(after("https://example.invalid/report") == "https://example.invalid/report", "remote kept")
    check(after("/missing/report") == former, "missing replaced")
    check(after("/Volumes/a-volume-that-is-out/report.rtf") == "/Volumes/a-volume-that-is-out/report.rtf", "report on a volume that is out kept")
    check(after("REPORTS/Attached-QA.rtf") == "REPORTS/Attached-QA.rtf", "stored relative is reachable")
    let folder = db.baseDirPath
    db.baseDirPath = "/a-database-elsewhere"
    check(after(nil) == db.file("DOE JANE-42-19700101-A-77.rtf"), "stored whole when the reports folder is outside the database")
    db.baseDirPath = folder
}

// --- deleting a study, and a client clearing a report ---
for (name, drop) in [("study deleted", { (db: Database, study: DicomStudy) in
                         db.managedObjectContext!.delete(study); check(db.save(nil), "deletion saved") }),
                     ("report cleared by a client", { db, study in Connection(db).clearReport(of: study) })] {
    let db = emptyDatabase(name)
    db.write("former.rtf"); db.write("own.rtf")
    // The real getter answers the whole path.
    let (first, second, third) = (db.study("1.2.1"), db.study("1.2.2"), db.study("1.2.3", accession: "B"))
    first.reportURL = db.file("former.rtf"); second.reportURL = db.file("former.rtf"); third.reportURL = db.file("own.rtf")
    check(db.save(nil), "reports saved")
    drop(db, third)
    check(!FileManager.default.fileExists(atPath: db.file("own.rtf")), "\(name): the report of one study stayed")
    drop(db, first)
    check(FileManager.default.fileExists(atPath: db.file("former.rtf")), "\(name): the file another study has as its report was removed")
    drop(db, second)
    check(!FileManager.default.fileExists(atPath: db.file("former.rtf")), "\(name): the file stayed after its last study")
}
do {
    let db = emptyDatabase("both deleted at once")
    db.write("former.rtf")
    let studies = ["1.2.1", "1.2.2"].map { db.study($0) }
    studies.forEach { $0.reportURL = db.file("former.rtf") }
    check(db.save(nil), "reports saved")
    studies.forEach { db.managedObjectContext!.delete($0) }
    check(db.save(nil), "deletions saved")
    check(!FileManager.default.fileExists(atPath: db.file("former.rtf")), "the file of two studies deleted together stayed")
}
print("ok")
'''
same_document=r'''
do {
    let db = emptyDatabase("archived")
    let former = "DOE JANE-42-19700101-A-77", stored = "REPORTS/" + former + ".rtf"
    db.write(former + ".rtf", "THE CHEST REPORT")
    let chest = db.study("1.2.1"), abdomen = db.study("1.2.2")
    let consistency = DatabaseReportConsistency(database: db)
    func extracted(_ text: String) -> String {
        let path = db.baseDirPath + "/extracted.rtf"
        check((try? text.write(toFile: path, atomically: true, encoding: .utf8)) != nil, "report extracted")
        return path
    }
    check(consistency.formerReport(of: abdomen, withContentsOf: extracted("THE ABDOMEN REPORT")) == nil, "the SR of one study was given the document of another")
    check(consistency.formerReport(of: chest, withContentsOf: extracted("THE CHEST REPORT")) == stored, "the document an SR was made from was left beside a copy")
    chest.reportURL = stored
    check(consistency.formerReport(of: abdomen, withContentsOf: extracted("THE CHEST REPORT")) == nil, "the document of another study was shared")
}


// --- documents an SR replaced ---
extension Database {
    /// The report SR of `study` with this document, beside those it has.
    @discardableResult func archive(_ study: DicomStudy, _ name: String, _ text: String, instead: Bool = false, later seconds: Double = 0) -> String {
        let path = (baseDirPath as NSString).appendingPathComponent(UUID().uuidString + ".dcm")
        check((try? (name + "\n" + text).write(toFile: path, atomically: true, encoding: .utf8)) != nil, "SR written")
        date(path, later: seconds)
        DicomStudy.archives[study.objectID] = (instead ? [] : DicomStudy.archives[study.objectID] ?? []) + [path]
        return path
    }
    /// An SR of `study` comes, as the importer files it: over the one it has with `instead`.
    /// It leaves a report edited since, which `rebuild` or the import archives again.
    func receive(_ study: DicomStudy, _ name: String, _ text: String, instead: Bool = true, rebuilding: Bool = false, later seconds: Double = 0) {
        let consistency = DatabaseReportConsistency(database: self), former = study.reportURL, archives = consistency.reportArchives(of: study)
        // The file of the version replaced goes with the save.
        if instead { (managedObjectContext as! N2ManagedObjectContext).perform(afterNextSuccessfulSave: { for file in archives { try? FileManager.default.removeItem(atPath: file) } }) }
        let received = archive(study, name, text, instead: instead, later: seconds)
        if consistency.hasEditedReport(study, archivedIn: archives + [received]) {
            let document = Database.extractReportSR(received, contentDate: nil, error: nil)!
            defer { DicomDatabaseCleanReportExtractionParent(document) }
            if !rebuilding, consistency.keepReceived(document, archivedIn: archives, telling: { Database.told.append($0) }) { consistency.archiveEdited([study]) }
            return
        }
        let extracted = Database.extractReportSR(received, contentDate: nil, error: nil)!
        if HorosReportsHaveSameContents(former.map { baseDirPath + "/" + $0 }, extracted) && !rebuilding { return }
        study.reportURL = consistency.formerReport(of: study, withContentsOf: extracted) ?? {
            let name = UUID().uuidString + "-" + name
            try! FileManager.default.moveItem(atPath: extracted, toPath: file(name))
            return "REPORTS/" + name
        }()
        DicomDatabaseCleanReportExtractionParent(extracted)
        if !rebuilding, former != study.reportURL { consistency.retireReport(former, archivedIn: archives, telling: { Database.told.append($0) }) }
    }
    /// The copies the user was told of, and what those since the last question hold.
    nonisolated(unsafe) static var told: [String] = []
    static func toldOf() -> [String] { defer { told = [] }; return told.map { text($0) ?? "?" } }
    var reportFiles: [String] { try! FileManager.default.contentsOfDirectory(atPath: reportsDir).sorted() }
    var recovered: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: baseDirPath + "/RECOVERED REPORTS")) ?? []).sorted().map { text(baseDirPath + "/RECOVERED REPORTS/" + $0) ?? "?" } }
    /// The document of `study`, or this file, saved again by its editor so many seconds from now.
    func edit(_ path: String, _ text: String, later seconds: Double) {
        try! text.write(toFile: path, atomically: true, encoding: .utf8)
        date(path, later: seconds)
    }
    func date(_ path: String, later seconds: Double) {
        if seconds != 0 { try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: seconds)], ofItemAtPath: path) }
    }
    func document(of study: DicomStudy) -> String? { study.reportURL.flatMap { text(baseDirPath + "/" + $0) } }
    /// As a complete rebuild: a new index over the files that are there, in any order.
    func rebuild(_ studies: [(uid: String, accession: String?, archives: [(name: String, text: String)])], marks: [StudyMarks] = [], later seconds: Double = 0) -> [DicomStudy] {
        for study in objects(forEntity: entity) as! [DicomStudy] { study.reportURL = nil; managedObjectContext!.delete(study) }
        check(save(nil), "index emptied")
        let consistency = DatabaseReportConsistency(database: self)
        let made = studies.map { each in
            let study = self.study(each.uid, accession: each.accession)
            consistency.attachExistingReport(to: study, formerNames: false, archives: false)
            for archive in each.archives { receive(study, archive.name, archive.text, instead: false, rebuilding: true, later: seconds) }
            return study
        }
        consistency.attachReports(of: marks)
        for study in made { consistency.attachExistingReport(to: study, archives: false) }
        check(save(nil), "index saved")
        managedObjectContext!.refreshAllObjects()
        consistency.retireLooseReports()
        return made
    }
}
do {
    let db = emptyDatabase("a newer SR")
    let chest = db.study("1.2.1"), own = Reports.getUniqueFilename(chest) + ".rtf"
    db.write(own, "FIRST"); chest.reportURL = "REPORTS/" + own
    db.archive(chest, own, "FIRST")
    db.receive(chest, own, "SECOND", instead: false)
    check(db.reportFiles.count == 2, "the document was retired before the index was saved")
    check(db.save(nil), "import saved")
    check(db.reportFiles.count == 1 && db.document(of: chest) == "SECOND" && db.recovered.isEmpty, "an SR beside the former one: \(db.reportFiles), \(db.recovered)")
    // Edited since its last archive.
    check((try? "SECOND, EDITED".write(toFile: db.baseDirPath + "/" + chest.reportURL!, atomically: true, encoding: .utf8)) != nil, "edited")
    db.receive(chest, own, "THIRD"); check(db.save(nil), "import saved")
    check(db.reportFiles.count == 1 && db.document(of: chest) == "THIRD" && db.recovered == ["SECOND, EDITED"], "an edit no SR has: \(db.reportFiles), \(db.recovered)")
    let told = Database.toldOf()
    check(told == ["SECOND, EDITED"], "of the edit an SR replaced the user is told \(told)")
    // Edited between the import and its save.
    let third = db.baseDirPath + "/" + chest.reportURL!
    db.receive(chest, own, "FOURTH")
    try! "THIRD, EDITED".write(toFile: third, atomically: true, encoding: .utf8)
    check(db.save(nil), "import saved")
    check(db.reportFiles.count == 1 && db.recovered.sorted() == ["SECOND, EDITED", "THIRD, EDITED"], "an edit during the import: \(db.reportFiles), \(db.recovered)")
    // The newer version of the SR takes away the one that held the document, which no SR has then.
    db.receive(chest, own, "FIFTH"); check(db.save(nil), "import saved")
    check(db.reportFiles.count == 1 && db.document(of: chest) == "FIFTH" && db.recovered.sorted() == ["FOURTH", "SECOND, EDITED", "THIRD, EDITED"], "a version replaced: \(db.reportFiles), \(db.recovered)")
    let later = Database.toldOf()
    check(later == ["THIRD, EDITED"], "without an edit here the user is told \(later)")
    // An editor made a package of the document as it took a picture.
    let fifth = db.baseDirPath + "/" + chest.reportURL!
    try! FileManager.default.moveItem(atPath: fifth, toPath: fifth + "d")
    db.receive(chest, own, "SIXTH"); check(db.save(nil), "import saved")
    check(db.reportFiles.count == 1 && db.document(of: chest) == "SIXTH" && db.recovered.contains("FIFTH"), "a document made a package: \(db.reportFiles), \(db.recovered)")
    // The user's own file, outside the reports folder, and a document another study has.
    let outside = db.baseDirPath + "/mine.rtf"
    try! "SIXTH".write(toFile: outside, atomically: true, encoding: .utf8)
    DatabaseReportConsistency(database: db).retireReport(outside, archivedIn: [], telling: { Database.told.append($0) })
    DatabaseReportConsistency(database: db).retireReport("https://example.invalid/report", archivedIn: [], telling: { Database.told.append($0) })
    db.study("1.2.2").reportURL = chest.reportURL
    db.receive(chest, own, "SEVENTH"); check(db.save(nil), "import saved")
    check(FileManager.default.fileExists(atPath: outside) && db.reportFiles.count == 2, "a file elsewhere, or of another study, was retired")
}
do {
    let db = emptyDatabase("a complete rebuild")
    let names = ["1.2.1", "1.2.2", "1.2.3"].map { Reports.getUniqueFilename(db.study($0))! + ".rtf" }
    let first = UUID().uuidString, second = UUID().uuidString, attached = "Attached-\(first).pdf", patient = "DOE JANE-42-19700101-"
    // The first study: its first document, the one two SRs brought, and the last edited after it was replaced.
    db.write(names[0], "ONE"); db.write("\(first)-\(names[0])", "TWO"); db.write("\(second)-\(names[0])", "THREE"); db.write("ROE-7-\(names[0].dropFirst(patient.count))", "TYPED")
    // The second has two SRs, the older of a document the user attached.
    db.write(attached, "ATTACHED"); db.write("\(first)-\(attached)", "ATTACHED"); db.write(names[1], "LAST")
    // The third has no SR; and files that nobody or more than one study can claim.
    db.write(names[2], "ALONE"); db.write("notes.txt", "notes"); db.write("~$\(names[0])", "lock"); db.write(".hidden", "hidden"); db.write(patient + "SHARED.rtf", "WHOSE?")
    let archives = [("1.2.1", "A/77", [("\(first)-\(names[0])", "THREE")]), ("1.2.2", "A/77", [(names[1], "LAST"), (attached, "ATTACHED"), (names[1], "LAST")]), ("1.2.3", "A/77", []),
                    ("1.2.4", "SHARED", [(patient + "SHARED.rtf", "MINE")]), ("1.2.5", "SHARED", [])] as [(uid: String, accession: String?, archives: [(name: String, text: String)])]
    for again in [false, true] {
        let studies = db.rebuild(archives)
        check(studies.map { db.document(of: $0) } == ["THREE", "LAST", "ALONE", "MINE", nil], "rebuilt (\(again)): \(studies.map { db.document(of: $0) ?? "-" })")
        let linked = studies.compactMap { $0.reportURL.map { ($0 as NSString).lastPathComponent } }
        check(Set(linked).count == 4 && Set(db.reportFiles) == Set(linked + ["notes.txt", "~$\(names[0])", ".hidden", patient + "SHARED.rtf"]), "rebuilt (\(again)): \(db.reportFiles)")
        check(db.recovered.sorted() == ["ONE", "TWO", "TYPED"], "rebuilt (\(again)): recovered \(db.recovered)")
    }
}
// --- documents edited after their SR ---
do {
    let db = emptyDatabase("a correction by a client")
    let chest = db.study("1.2.1"), own = Reports.getUniqueFilename(chest) + ".rtf", file = db.baseDirPath + "/REPORTS/" + own
    db.write(own, "FIRST"); chest.reportURL = "REPORTS/" + own
    db.archive(chest, own, "FIRST")
    // The SR comes back with the corrected patient, and the document was edited here since it was made.
    db.edit(file, "FIRST, EDITED", later: 60)
    DicomStudy.archived = []
    db.receive(chest, own, "FIRST"); check(db.save(nil), "import saved")
    check(db.document(of: chest) == "FIRST, EDITED" && db.reportFiles == [own] && db.recovered.isEmpty && DicomStudy.archived == [chest], "a report edited here: \(db.reportFiles), \(db.recovered)")
    // A newer one of another computer.
    db.receive(chest, own, "SECOND", later: 120); check(db.save(nil), "import saved")
    check(db.document(of: chest) == "SECOND" && db.recovered == ["FIRST, EDITED"], "a newer SR: \(db.document(of: chest) ?? "-"), \(db.recovered)")
    // Archived, so not edited since, though the clock of the other computer is late.
    db.edit(db.baseDirPath + "/" + chest.reportURL!, "SECOND", later: 180)
    db.receive(chest, own, "THIRD"); check(db.save(nil), "import saved")
    check(db.document(of: chest) == "THIRD", "an edit of a computer whose clock is late was not taken")
    DicomStudy.archived = []
}
// --- a report edited here, and one a client sends before that is archived ---
do {
    let db = emptyDatabase("two versions at once")
    let chest = db.study("1.2.1"), own = Reports.getUniqueFilename(chest) + ".rtf", file = db.baseDirPath + "/REPORTS/" + own
    db.write(own, "FIRST"); chest.reportURL = "REPORTS/" + own
    db.archive(chest, own, "FIRST")
    _ = Database.toldOf()
    // The one edited here is the later: it is archived over the SR of the client.
    db.edit(file, "SERVER", later: 60)
    db.receive(chest, own, "CLIENT")
    check(Database.told.isEmpty, "the user is told before the import is saved")
    check(db.save(nil), "import saved")
    var told = Database.toldOf()
    check(db.document(of: chest) == "SERVER" && db.recovered == ["CLIENT"] && DicomStudy.archived == [chest] && told == ["CLIENT"],
          "the one here is later: \(db.document(of: chest) ?? "-"), \(db.recovered), told \(told)")
    // An import that is not saved leaves no copy, and tells nothing.
    db.receive(chest, own, "CLIENT AGAIN")
    db.managedObjectContext!.rollback()
    told = Database.toldOf()
    check(db.recovered == ["CLIENT"] && told.isEmpty, "an import that was not saved: \(db.recovered), told \(told)")
    // The one of the client is the later: it is the report of the study.
    db.archive(chest, own, "SERVER", instead: true)
    db.edit(file, "SERVER, EDITED", later: 60)
    db.receive(chest, own, "CLIENT, LATER", later: 120); check(db.save(nil), "import saved")
    told = Database.toldOf()
    check(db.document(of: chest) == "CLIENT, LATER" && db.recovered.sorted() == ["CLIENT", "SERVER, EDITED"] && told == ["SERVER, EDITED"],
          "the client's is later: \(db.document(of: chest) ?? "-"), \(db.recovered), told \(told)")
    // Not edited here since: the client's comes in, and nothing is said.
    db.receive(chest, own, "NEXT", instead: false, later: 180); check(db.save(nil), "import saved")
    told = Database.toldOf()
    check(db.document(of: chest) == "NEXT" && db.recovered.count == 2 && told.isEmpty, "without an edit here: \(db.recovered), told \(told)")
    // No copy can be made: the SR of the client is not archived over.
    let folder = db.baseDirPath + "/RECOVERED REPORTS"
    try! FileManager.default.moveItem(atPath: folder, toPath: folder + ".away")
    try! "".write(toFile: folder, atomically: true, encoding: .utf8)
    DicomStudy.archived = []
    db.edit(db.baseDirPath + "/" + chest.reportURL!, "SERVER, LAST", later: 600)
    db.receive(chest, own, "CLIENT, LAST"); check(db.save(nil), "import saved")
    told = Database.toldOf()
    check(db.document(of: chest) == "SERVER, LAST" && DicomStudy.archived.isEmpty && told.isEmpty, "the SR of the client was archived over without a copy")
}
// --- the document an import attaches over the one of an SR ---
do {
    let db = emptyDatabase("a document newer than its SR")
    let chest = db.study("1.2.1"), consistency = DatabaseReportConsistency(database: db)
    /// The document of the study, `former`, is replaced by a newer one.
    func attach(_ name: String, _ text: String) {
        let former = chest.reportURL
        db.write(name, text); chest.reportURL = "REPORTS/" + name
        check(db.save(nil), "index saved")
        consistency.retireReport(former, replacedIn: chest)
    }
    db.write("sr.rtf", "OLDER"); chest.reportURL = "REPORTS/sr.rtf"
    // Archived over the SR the older one came in, which no SR has then.
    db.archive(chest, "new.rtf", "NEWER", instead: true)
    attach("new.rtf", "NEWER")
    check(db.reportFiles == ["new.rtf"] && db.document(of: chest) == "NEWER" && db.recovered == ["OLDER"], "a text in no SR: \(db.reportFiles), \(db.recovered)")
    // Another SR of the study has the one replaced.
    db.archive(chest, "last.rtf", "LAST")
    attach("last.rtf", "LAST")
    check(db.reportFiles == ["last.rtf"] && db.recovered == ["OLDER"], "a text an SR has: \(db.reportFiles), \(db.recovered)")
    // Not archived yet: it will be written over the SR that has the one replaced.
    attach("next.rtf", "NEXT")
    check(db.reportFiles == ["next.rtf"] && db.recovered.sorted() == ["LAST", "OLDER"], "a report not archived yet: \(db.reportFiles), \(db.recovered)")
    // The user's own file, and a document another study has.
    let outside = db.baseDirPath + "/mine.rtf"
    try! "MINE".write(toFile: outside, atomically: true, encoding: .utf8)
    consistency.retireReport(outside, replacedIn: chest)
    db.study("1.2.2").reportURL = chest.reportURL
    attach("shared.rtf", "SHARED")
    check(FileManager.default.fileExists(atPath: outside) && db.reportFiles == ["next.rtf", "shared.rtf"], "a file elsewhere, or of another study, was retired: \(db.reportFiles)")
}
do {
    let db = emptyDatabase("a complete rebuild after an edit")
    let own = Reports.getUniqueFilename(db.study("1.2.1"))! + ".rtf", other = Reports.getUniqueFilename(db.study("1.2.3"))! + ".rtf", reports = db.baseDirPath + "/REPORTS/"
    let archives = [("1.2.1", "A/77", [(own, "ONE")]), ("1.2.2", "A/77", [("Attached.rtf", "TWO")]), ("1.2.3", "A/77", [("Chosen.rtf", "THREE")])] as [(uid: String, accession: String?, archives: [(name: String, text: String)])]
    let marks = [("1.2.1", own), ("1.2.2", "Attached.rtf"), ("1.2.3", "Chosen.rtf")].map {
        StudyMarks(studyInstanceUID: $0.0, patientUID: "DOE JANE-42-19700101", note: nil, isLocked: false, report: .init(stored: "REPORTS/" + $0.1, isOfTheOnlyStudy: true))!
    }
    func edit() {
        db.edit(reports + own, "ONE, EDITED", later: 60); db.edit(reports + "Attached.rtf", "TWO, EDITED", later: 60)
        // The third was not: a document it had before was, and only its name is of the study.
        db.edit(reports + "Chosen.rtf", "THREE", later: 0); db.edit(reports + other, "FORMER", later: 60)
    }
    edit()
    var studies = db.rebuild(archives, marks: marks)
    check(studies.map { db.document(of: $0) } == ["ONE, EDITED", "TWO, EDITED", "THREE"], "rebuilt after an edit: \(studies.map { db.document(of: $0) ?? "-" })")
    check(Set(db.reportFiles) == [own, "Attached.rtf", "Chosen.rtf"] && db.recovered == ["FORMER"], "rebuilt after an edit: \(db.reportFiles), \(db.recovered)")
    // Without the former index, by the name.
    studies = db.rebuild([archives[0]])
    check(db.document(of: studies[0]) == "ONE, EDITED", "rebuilt after an edit without the former index: \(db.document(of: studies[0]) ?? "-")")
    // SRs newer than the edits.
    studies = db.rebuild(archives, marks: marks, later: 120)
    check(studies.map { db.document(of: $0) } == ["ONE", "TWO", "THREE"], "rebuilt with newer SRs: \(studies.map { db.document(of: $0) ?? "-" })")
}
// --- a complete rebuild while reports are not archived ---
do {
    let db = emptyDatabase("a complete rebuild without archives")
    let jane = "DOE JANE-42-19700101", mary = "DOE MARY-43-19700101", elsewhere = db.baseDirPath + "/mine.pages"
    db.write(jane + "-A-77.rtf", "FORMER NAME"); db.write(jane + "-A-78-0123456789abcdef.rtf", "OWN NAME"); db.write("Attached.rtf", "ATTACHED")
    db.write("picture.rtfd", "WITH A PICTURE"); db.write("poe.rtf", "OF POE"); db.write("unified.rtf", "UNIFIED")
    try! "ELSEWHERE".write(toFile: elsewhere, atomically: true, encoding: .utf8)
    // The former index: these patients were corrected, so no document says the one its study has.
    let former = [("1.1", mary, "REPORTS/" + jane + "-A-77.rtf", true), ("1.2", mary, "REPORTS/" + jane + "-A-78-0123456789abcdef.rtf", true), ("1.3", mary, "REPORTS/Attached.rtf", true),
                  ("1.4", mary, "REPORTS/picture.rtf", true), ("1.5", mary, elsewhere, true), ("1.6", mary, "https://example.invalid/report", true), ("1.7", mary, "REPORTS/gone.rtf", true),
                  ("1.8", "POE ANN-3-19700101", "REPORTS/poe.rtf", false), ("1.9", mary, "REPORTS/unified.rtf", true)]
    let marks = former.map { StudyMarks(studyInstanceUID: $0.0, patientUID: $0.1, note: nil, isLocked: false, report: .init(stored: $0.2, isOfTheOnlyStudy: $0.3))! }
    let studies = former.map { each in db.study(each.0, accession: each.0 == "1.1" ? "A/77" : "B", patient: each.0 == "1.8" || each.0 == "1.9" ? jane : each.1) }
    // Of the former patient, with the accession number of the first study: the document has its former name.
    let another = db.study("1.10", accession: "A/77", patient: jane)
    let consistency = DatabaseReportConsistency(database: db)
    consistency.attachReports(of: marks)
    for study in studies + [another] { consistency.attachExistingReport(to: study, archives: false) }
    check(db.save(nil), "index saved")
    consistency.retireLooseReports()
    let expected = former.map { $0.2 }
    for (index, study) in studies.enumerated() {
        let wanted = [3: "REPORTS/picture.rtfd", 6: nil, 7: nil][index] ?? expected[index]
        check(study.reportURL == wanted, "study \(former[index].0) has \(study.reportURL ?? "no report"), not \(wanted ?? "none")")
    }
    check(another.reportURL == nil, "a study was given by its name the report of a corrected patient")
    check(db.reportFiles.count == 6 && db.recovered.isEmpty && DicomStudy.archived.isEmpty, "documents moved: \(db.reportFiles), \(db.recovered)")
    // One that an SR brought stays.
    studies[0].reportURL = "REPORTS/Attached.rtf"
    consistency.attachReports(of: marks)
    check(studies[0].reportURL == "REPORTS/Attached.rtf", "the report of an SR was replaced by the one of the former index")
}
// --- the file of a report is lost ---
do {
    let db = emptyDatabase("lost")
    func study(_ uid: String, _ report: String, archive: String?) -> DicomStudy {
        let study = db.study(uid)
        study.reportURL = report
        if let archive {
            let path = db.baseDirPath + "/" + uid + ".dcm"
            try! archive.write(toFile: path, atomically: true, encoding: .utf8)
            DicomStudy.archives[study.objectID] = [path]
        }
        return study
    }
    db.write("here.rtf", "HERE")
    let lost = study("1.1", "REPORTS/lost.rtf", archive: "lost.rtf\nLOST"), elsewhere = study("1.2", "/tmp/elsewhere.rtf", archive: "elsewhere.rtf\nMOVED")
    let emptied = study("1.3", "REPORTS/deleted.rtf", archive: ""), never = study("1.4", "REPORTS/never.rtf", archive: nil)
    let damaged = study("1.5", "REPORTS/damaged.rtf", archive: "damaged"), here = study("1.6", "REPORTS/here.rtf", archive: "here.rtf\nBEFORE")
    let out = study("1.7", "/Volumes/not mounted here/out.rtf", archive: "out.rtf\nOUT")
    check(db.save(nil), "index saved")
    DatabaseReportConsistency(database: db).archiveReportsAsDICOMSR()
    check(db.document(of: lost) == "LOST" && db.document(of: elsewhere) == "MOVED", "the reports lost are \(lost.reportURL ?? "none") and \(elsewhere.reportURL ?? "none")")
    check(!lost.hasChanges && !elsewhere.hasChanges, "the link of a report recovered is not saved")
    check(damaged.reportURL == "REPORTS/damaged.rtf" && out.reportURL == "/Volumes/not mounted here/out.rtf", "a report that cannot be brought back lost its link")
    check(Set(DicomStudy.archived) == [emptied, never, damaged, here, out], "archived again: \(DicomStudy.archived.map { $0.studyInstanceUID ?? "" }.sorted())")
    check(db.document(of: here) == "HERE", "a report that is there was replaced by the one of its SR")
}
check(!extractions.contains { FileManager.default.fileExists(atPath: $0) }, "documents extracted to compare them were left")
'''
former=', formerNames: Bool' in consistency
program=(program.replace('HELPERS',helpers).replace('FILESCOPE',filescope).replace('NAMES',names).replace('CONSISTENCY',consistency)
         .replace('REQUESTS',requests).replace('CLEARING',clearing).replace('DELETION',deletion)
         .replace(', WITHOUTFORMER',', formerNames: false' if former else '')
         .replace('SAMEDOCUMENT',same_document if 'func formerReport(' in consistency else ''))
with tempfile.TemporaryDirectory(prefix='horos-report-discovery-') as directory:
 p=Path(directory);(p/'main.swift').write_text(program)
 (p/'Bridge.h').write_text('#import "HorosReportFileReplacement.h"\n')
 subprocess.run(['xcrun','swiftc','-suppress-warnings','-swift-version','5','-sanitize=address','-framework','AppKit','-framework','CoreData',
                 '-import-objc-header',str(p/'Bridge.h'),'-Xcc','-I'+str(root/'Horos/Sources'),
                 *module_flags('IsiXDatabase',p/'modules'),*module_flags('IsiXDICOMFile',p/'modules'),
                 *module_flags('IsiXDICOMNetwork',p/'modules'),str(p/'main.swift'),'-o',str(p/'test')],check=True)
 (p/'data').mkdir()
 done=subprocess.run([str(p/'test'),str(p/'data')],capture_output=True,text=True,timeout=120)
 if done.returncode or done.stdout.strip()!='ok': sys.exit((done.stdout+done.stderr).strip()[-2000:] or f'exit {done.returncode}')

# An import asks for the former names once it has gone through its files, and a
# complete rebuild, whose files come in several imports, once all of them ended.
indexer=read('DicomFileIndexer.swift')
filled=member(indexer,'private func findStudy(')
assert 'attachExistingReport(to: study, formerNames: false)' in filled and 'checkForExistingReport' not in filled,'an import looks for a former name before the other studies are there'
body=member(indexer,'private func indexDescribedFiles(')
assert body.index('self.indexFile(')<body.index('attachReportsOfFormerNames(to: added)')<body.index('try context?.save()'),'an import does not look for the former names after its files'
assert member(indexer,'private func attachReportsOfFormerNames(').index('if rebuilding { return }')>0,'a rebuild looks for the former names in the middle'
assert indexer.index('.formerReport(of: study, withContentsOf: reportPath)')<indexer.index('?? DicomDatabasePrepareImportedReport('),'the report of an SR is copied beside the document it was made from'
rebuild=member(read('DatabaseRebuildService.swift'),'func rebuild(complete: Bool)')
assert rebuild.index('preset: .rebuild')<rebuild.index('attachReports(of: marks)')<rebuild.index('attachExistingReport(to: study, archives: false)')<rebuild.index('database.save(&saveError)')<rebuild.index('if complete { DatabaseReportConsistency(database: database).retireLooseReports() }')<rebuild.index('checkReportsConsistencyWithDICOMSR()'),'a complete rebuild does not link the reports the index had, look for the former names, and then for the replaced documents, at its end'
print('PASS: two studies of one patient and accession number have two report files, whether created, imported, found again or rebuilt; a file two studies have goes with the last of them; '
      'a former name is taken only when one study can claim it; a document an SR replaced goes, or is recovered when no SR has it; one edited after its SR stays; attached, remote and offline reports stay')
