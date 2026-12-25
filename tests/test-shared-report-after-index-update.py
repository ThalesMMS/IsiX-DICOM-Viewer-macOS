#!/usr/bin/env python3
"""A report of a shared database goes on being sent after an update of its index.

The client of a shared database reads a copy of the server's index, and each
update opens another copy. The reports watched in the session kept the objects of
the index they were opened from, which answer nothing once it is replaced: what
the editor saved from then on was neither archived nor sent, nobody was told, and
opening the report again wrote the old text over it.

Two computers are played over the real data model, each with its SQLite index and
its files: the server's index is copied for each update, the context of the
former is let go, and the server files each report SR it receives as the
application does, giving the report a new name. Compiled from the sources: the
reports of StudyReports.swift (the watched ones, their synchronization, opening
and creating), ReportFileSignature.swift, and of DicomStudy.swift the report of a
study and its archive. The DICOM files are synthetic property lists; their
reader, the SR writer, the indexer, the alerts and the workspace are stand-ins.

- after an update, what is saved in the document is archived in the study's own
  SR and sent, also when the new index has another name for the report, and when
  the patient was corrected on the server;
- the report opened again keeps a document with changes that could not be
  archived, and one whose archive the index does not have yet, a report just
  created included; otherwise it takes the server's text, in the same document;
- a document nobody edited is not archived over a newer version of the server,
  also when an attribute of its file changed, as opening it does;
- when the new index does not have the study, not even as another patient's study
  with the same UID, the changes are copied out of the temporary folder and the
  user is told, once for each version, and also when the copy fails; without
  changes nothing is said;
- when the browser leaves the shared database, a change that could not be
  archived is copied out too, once, and the user is told, at once when the copy
  fails, for the document goes with the database; one that was archived is not;
- when the application quits, the copies are told once, at the next launch; what
  could not be copied is told at once, before the document goes;
- a report somebody else changed after it was opened here is not written over:
  the user is asked, and with both kept the server has two SRs, or the other
  version opens, from the server's index of now, and a copy of the one from here is
  kept; the next change of either is sent without a question. Without anybody
  else it is sent as before, and with a server that does not answer it waits, and
  nobody is asked. When the database is left meanwhile the version from here is
  copied out;
- a report open on the computer that has the database, and saved after a version
  of a client took its place, is asked of too;
- a report nobody opened here is converted to PDF from its SR, and so is one
  opened that the other computer changed since; one whose changes could not be
  archived is converted from its document; one that cannot be brought is told;
- a local report an editor made a package of is converted from the package, which
  the study then has; a shared one that is not here comes from its SR, not from
  a former package left beside its name;
- a report of a local database is archived as before, also once its context was
  made again.

`<git revision>` as an optional argument takes the sources of that revision,
the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from importlib import util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from isix_modules import module_flags  # noqa: E402

spec = util.spec_from_file_location('swift_idiom_indicator', root / 'tools/swift-idiom-indicator.py')
indicator = util.module_from_spec(spec)
spec.loader.exec_module(indicator)
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(name):
    path = f'Horos/Sources/{name}'
    if revision is None:
        return (root / path).read_text(encoding='utf-8')
    return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8')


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


study = read('DicomStudy.swift')
helpers = members(study, [f'func {name}(' for name in (
    'dicomStudyGeneratedFilesDatabase', 'dicomStudyAddGeneratedFiles', 'dicomStudyOnQueue<T>', 'dicomStudyEqual', 'dicomStudyHasPrefix',
    'dicomStudyFileExists', 'dicomStudyRemoveItem', 'dicomStudyValue', 'dicomStudyEnumerate', 'dicomStudyArg',
    'dicomStudyPerform', 'dicomStudyDataEqual')])
of_study = members(study, [
    'public dynamic var reportURL: String!', 'public dynamic var series: NSSet!', 'private func ownSRSeries(', 'public dynamic func reportImage()',
    'public dynamic func reportSRSeries()', 'public dynamic func archiveReportAsDICOMSR()'])
report = read('DicomStudy+Report.swift')
of_study += members(report, ['var hasArchivedReport: Bool', 'func isReportArchived(at path: String?)', 'func archiveAsAnotherReport(', 'func writeReportPDF(', 'private func sharedReportFromItsSR('])
reports = read('StudyReports.swift')
watched = members(reports, ['enum ReportCheck {', 'final class ServerReportAnswer', 'struct OpenReport:', 'struct OpenedSharedReports', 'extension OpenReportIdentity', 'final class OpenReports'])
# The workspace is a double: nothing opens.
of_reports = members(reports, [
    'private func reportError(', 'private func reportDatabase(of study:', 'func synchronizeOpenReports()', 'private func synchronize(',
    'private static func document(', 'private static func archive(of study:', 'private func recover(', 'private func tellRecovery(',
    'private static func showRecovery(', 'private static func recoveryMessage(', 'func tellCopiesKeptWhileQuitting(',
    'private static func report(_ file: String?, matchesTheSROf study: DicomStudy) -> Bool',
    'private static func report(_ file: String?, matchesTheSROf study: DicomStudy, contents:', 'private func checkOpenReports(',
    'private func archiving(_ open: OpenReport', 'private func ask(_ shared:', 'private func isLeftBehind(', 'private func askOfConflict(',
    'private func keepBoth(', 'private func openOtherVersion(', 'private func openBrought(', 'private func keepCopy(', 'private static func naming(',
    'private func reportModeChanged()', 'func generateReport(of study:',
    'private func handler(ofReportOf study:', 'private func isPluginReport(of study:', 'private func hasDocument(_ study:', 'private func createWithPlugin(',
    'private func openOrCreateReport(', 'private func documentOpened(', 'private static func associate(', 'private func refreshSharedReport(',
    'private func createWordReport(', 'private func askAboutLostReport(', 'private func openRecoveredReport(', 'func applicationBecameActive(', 'func archivingReports(', 'private func archiveReportNotOpened(',
    'private static func modificationDate(', 'func leaveDatabase(toShow', 'func leaveVolume(', 'var isQuitting', 'func keepReportsNotArchived(', 'private func keepChanges(', 'func convertsItsSR(', 'private func sharedDocument(', 'func openedSharedReports(', 'func rowsConvertingTheirSR(']).replace(
        'NSWorkspace.shared.', 'Workspace.')
filescope = members(reports, ['private func objcSendBool(', 'private func objcSendObject(', 'private func objcClassOf('])
shared = members(read('RemoteDicomDatabase.swift'), ['static func database(of object: NSManagedObject?)'])
failures = 'import Foundation\n' + member(report, 'enum StudyDocumentError:')
# What a revision before them did: nothing.
for missing, nothing in (('func applicationBecameActive(', ') { synchronizeOpenReports() }'), (
        'func archivingReports(', 'of images: [DicomImage]) -> [DicomImage] { images }'), ('func keepReportsNotArchived(', '() {}'), (
        'func leaveDatabase(toShow next: DicomDatabase?)', ' { keepReportsNotArchived(); openReports.removeAllObjects() }'),
                         ('func leaveVolume(atPath path: String)', ' {}'), ('func convertsItsSR(of study: DicomStudy?)', ' -> Bool { false }'),
                         ('func rowsConvertingTheirSR()', ' -> Set<NSManagedObjectID> { [] }'),
                         ('func openedSharedReports(', 'for images: [DicomImage] = []) -> OpenedSharedReports { OpenedSharedReports(rowsConvertingTheirSR: rowsConvertingTheirSR()) }')):
    if missing not in reports:
        of_reports += f'    {missing}{nothing}\n'
if 'struct OpenedSharedReports' not in reports:
    watched += 'struct OpenedSharedReports { var rowsConvertingTheirSR: Set<NSManagedObjectID>; func associateEditedDocuments(in database: DicomDatabase?) {} }\n'
if 'func forget(rows:' not in reports:
    # The deletion of any study forgot them all.
    filescope += 'extension OpenReports { func forget(rows: Set<NSManagedObjectID>) { removeAllObjects() } }\n'

# The browser keeps them after the last synchronization and before it lets the
# database go, whose folder may go with it.
switch = indicator.swift_code(member(read('DatabaseOpener.swift'), 'func switchTo('))
steps = ['browser.waitForRunningProcesses()', 'browser.reports.leaveDatabase(toShow: db)', 'browser.horos_databaseIvar = nil']
places = [switch.find(step) for step in steps]
if revision is None and (-1 in places or places != sorted(places)):
    sys.exit('FAIL: leaving a database does not keep the reports that are not archived before the database goes')

doubles = r'''
import AppKit
import CoreData
import IsiXDICOMFile
import IsiXDatabase
import Synchronization

// MARK: The files

/// A synthetic DICOM file, a property list: "study", "patient", "sop", "series"
/// (its number and name), "class", "date" and, in a report SR, "document".
enum File {
    static func read(_ path: String?) -> [String: Any]? { path.flatMap { NSDictionary(contentsOfFile: $0) as? [String: Any] } }
    static func write(_ values: [String: Any], _ path: String) -> Bool { (values as NSDictionary).write(toFile: path, atomically: true) }
}
let srClass = "1.2.840.10008.5.1.4.1.1.88.11", ctClass = "1.2.840.10008.5.1.4.1.1.2"
nonisolated(unsafe) let files = FileManager.default
/// Of this run alone: the system's folder keeps what another run left, under the same names.
let temporaryFolder = CommandLine.arguments[1] + "/temporary/"

/// What the SR holds of a document: a file as it is, and a package (RTFD) told by its first bytes.
enum Document {
    static let package = Data("PACKAGE".utf8)
    static func data(_ path: String) -> Data? {
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: path, isDirectory: &isFolder) else { return nil }
        guard isFolder.boolValue else { return files.contents(atPath: path) }
        return (try? FileWrapper(url: URL(fileURLWithPath: path)))?.serializedRepresentation.map { package + $0 }
    }
    /// Writes it at `path`, which gets its extension, and answers where.
    static func write(_ data: Data, _ path: String) -> String {
        let isPackage = data.starts(with: package), url = URL(fileURLWithPath: path + (isPackage ? ".rtfd" : ".rtf"))
        if isPackage {
            try! FileWrapper(serializedRepresentation: Data(data.dropFirst(package.count)))!.write(to: url, originalContentsURL: nil)
        } else { try! data.write(to: url) }
        return url.path
    }
}
nonisolated(unsafe) var numbers = 0
func newNumber() -> Int { numbers += 1; return numbers }

/// The report SR: one written over keeps its UIDs, as SRAnnotation's does.
final class SRAnnotation {
    private var values: [String: Any] = [:]
    private let study: DicomStudy?
    init!(contentsOfFile path: String!) { study = nil; values = File.read(path) ?? [:] }
    init!(urlReport url: String!, path: String!, for image: DicomImage!) { return nil }
    init!(fileReport file: String!, path: String!, for image: DicomImage!, contentDate: Date!) {
        study = image.series.study
        values = File.read(path)?.filter { ["study", "sop", "patient"].contains($0.key) }
            ?? ["study": study!.studyInstanceUID!, "sop": "1.2.9.\(newNumber())", "patient": study!.patientUID!]
        values["series"] = "5003 OsiriX Report SR"; values["class"] = srClass; values["date"] = contentDate ?? Date()
        if let file { values["document"] = NSData(contentsOfFile: file) }
    }
    func reportURL() -> String! { nil }
    func dataEncapsulated() -> Data! { values["document"] as? Data }
    func writeToFile(atPath path: String!) -> Bool { File.write(values, path) }
}

/// A file that is not one of these reports does not read.
enum IsiXDCMTKStructuredReportReader {
    static func canReadReport(atPath path: String) throws { if File.read(path) == nil { throw CocoaError(.fileReadCorruptFile) } }
}

// MARK: The databases

struct BrowserDatabaseSource {
    static let process = BrowserDatabaseSource()
    func database(of object: NSManagedObject?) -> DicomDatabase? { (object?.managedObjectContext as? N2ManagedObjectContext)?.database }
}
enum PreferenceName {
    case archiveReportsAndAnnotationsAsDICOMSR
    static let recoveredReportsToTell = PathsPreference()
}
/// The copies of reports to tell of, which stay from one launch to the next.
struct PathsPreference {}
final class StoredPaths: @unchecked Sendable {
    var paths: [String]?
    subscript(_ key: PathsPreference) -> [String]? { paths }
    subscript(_ name: PreferenceName) -> Bool { archives }
    func set(_ value: [String]?, for key: PathsPreference) { paths = value }
}
nonisolated(unsafe) var archives = true
/// The text of a document, that of an RTFD package included.
func text(_ path: String?) -> String {
    path.flatMap { try? String(contentsOfFile: $0.hasSuffix(".rtfd") ? $0 + "/TXT.rtf" : $0, encoding: .utf8) } ?? "none"
}
struct PreferencesSource {
    static let process = PreferencesSource()
    struct Values { subscript(_ name: PreferenceName) -> Bool { archives } }
    let preferences = Values()
}
typealias DatabasePreferences = PreferenceName

final class N2ManagedObjectContext: NSManagedObjectContext, @unchecked Sendable {
    weak var database: DicomDatabase?
}
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ block: () -> Void) { block() }

nonisolated(unsafe) var model: NSManagedObjectModel!

class DicomDatabase: NSObject, @unchecked Sendable {
    let folder: String
    var managedObjectContext: NSManagedObjectContext!
    var baseDirPath: String! { folder }
    var mainDatabase: Any? { nil }
    init(_ folder: String) {
        self.folder = folder
        for name in ["REPORTS", "DATABASE", "TEMP.noindex"] { try! files.createDirectory(atPath: folder + "/" + name, withIntermediateDirectories: true) }
    }
    /// Opens the index at `path`, as a file of its own that can be copied.
    func open(_ path: String) {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: path),
                                            options: [NSSQLitePragmasOption: ["journal_mode": "DELETE"]])
        let context = N2ManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        context.database = self
        managedObjectContext = context
    }
    let isReadOnly = false
    @discardableResult func save(_ error: NSErrorPointer) -> Bool { (try? managedObjectContext.save()) != nil }
    func objects(withIDs rows: [Any]?) -> [Any]? { rows?.compactMap { try? managedObjectContext.existingObject(with: $0 as! NSManagedObjectID) } }
    func isLocal() -> Bool { true }
    func isMainDatabase() -> Bool { true }
    func reportsDirPath() -> String? { folder + "/REPORTS" }
    func privateQueueIndependentDatabase() -> Any! { self }
    func uniquePathForNewDataFile(withExtension ext: String!) -> String! { "\(folder)/DATABASE/\(newNumber()).\(ext!)" }
    /// What this database does with a file it has indexed.
    func indexed(_ image: DicomImage, _ path: String) {}
    nonisolated(unsafe) static var mine = ""
    static func defaultBaseDirPath() -> String! { mine }

    static func extractReportSR(_ path: String?, contentDate: Date?, error: NSErrorPointer = nil) -> String? {
        guard let document = SRAnnotation(contentsOfFile: path).dataEncapsulated(), !document.isEmpty else { return nil }
        return Document.write(document, temporaryFolder + "extracted-\(newNumber())")
    }
    func studies(_ uid: String) -> [DicomStudy] {
        let request = NSFetchRequest<DicomStudy>(entityName: "Study")
        request.predicate = NSPredicate(format: "studyInstanceUID == %@", uid)
        return try! managedObjectContext.fetch(request)
    }
}

/// The other computer: it files a report SR it receives under a new name.
final class Server: DicomDatabase, @unchecked Sendable {
    func receive(_ sent: String) -> String {
        let path = uniquePathForNewDataFile(withExtension: "dcm")!
        try! files.copyItem(atPath: sent, toPath: path)
        let ids = DatabaseIngest.process.index([path], preset: .generated, in: self)!
        let image = try! managedObjectContext.existingObject(with: ids[0] as! NSManagedObjectID) as! DicomImage
        let study = image.series.study!
        if let document = File.read(path)?["document"] as? Data {
            let written = Document.write(document, folder + "/REPORTS/" + UUID().uuidString)
            study.setPrimitiveValue("REPORTS/" + (written as NSString).lastPathComponent, forKey: "reportURL")
        }
        study.stateText = 1 // as the setter of the report would, the row is changed
        try! managedObjectContext.save()
        return (path as NSString).lastPathComponent
    }
    /// Another client sends a version made of the one that is here.
    func receiveFromAnother(_ text: String, of uid: String) {
        let folder = temporaryFolder + "another-\(newNumber())", image = studies(uid)[0].reportImage()!
        try! files.copyItem(atPath: image.completePath(), toPath: folder + ".dcm")
        try! text.write(toFile: folder + ".rtf", atomically: true, encoding: .utf8)
        _ = SRAnnotation(fileReport: folder + ".rtf", path: folder + ".dcm", for: image, contentDate: Date()).writeToFile(atPath: folder + ".dcm")
        _ = receive(folder + ".dcm")
    }
    /// The texts of the SRs of the study's report.
    func archived(_ uid: String) -> [String] {
        (studies(uid).first?.reportSRSeries()?.images as? Set<DicomImage> ?? []).map {
            String(decoding: SRAnnotation(contentsOfFile: $0.completePath()).dataEncapsulated() ?? Data(), as: UTF8.self)
        }.sorted()
    }
    /// The text of the report the study has here.
    func report(_ uid: String) -> String { text(studies(uid).first?.reportURL) }
    func addAnotherSeries(to uid: String) {
        let path = uniquePathForNewDataFile(withExtension: "dcm")!
        _ = File.write(["study": uid, "sop": "1.2.9.\(newNumber())", "series": "2 CT", "class": ctClass, "patient": "DOE JANE-42", "date": Date()], path)
        DatabaseIngest.process.index([path], preset: .generated, in: self)
    }
    func archives(_ uid: String) -> Int { studies(uid).first?.reportSRSeries()?.images.count ?? 0 }
}

final class RemoteDicomDatabase: DicomDatabase, @unchecked Sendable {
    let server: Server
    /// The files on their way to the server.
    var sending: [(path: String, image: NSManagedObjectID)] = []
    /// The names the server gave.
    var names: [NSManagedObjectID: String] = [:]
    var isOff = false
    /// The index is copied from the server without what is on its way there.
    init(_ folder: String, of server: Server) { self.server = server; super.init(folder) }
    override func isLocal() -> Bool { false }

    func cached(_ image: DicomImage) -> String { folder + "/TEMP.noindex/\(image.comment!).dcm" }
    /// A file added is kept as the copy of its image, and sent.
    override func indexed(_ image: DicomImage, _ path: String) {
        let copy = cached(image)
        if path != copy {
            try? files.removeItem(atPath: copy)
            try! files.moveItem(atPath: path, toPath: copy)
        }
        sending.append((copy, image.objectID))
    }
    /// The server takes what is on its way, and names it.
    func deliver() {
        for sent in sending {
            let name = server.receive(sent.path)
            if sent.image.persistentStore?.persistentStoreCoordinator === managedObjectContext.persistentStoreCoordinator {
                (managedObjectContext.object(with: sent.image) as! DicomImage).pathString = name
                names[sent.image] = name
            }
        }
        sending = []
    }
    func refreshCacheData(for image: DicomImage) -> String? {
        let there = server.folder + "/DATABASE/" + image.pathString, copy = cached(image)
        guard files.fileExists(atPath: there) else { return nil }
        try? files.removeItem(atPath: copy)
        try! files.copyItem(atPath: there, toPath: copy)
        return copy
    }
    func object(_ object: NSManagedObject?, setValue value: Any?, forKey key: String?) {}

    // What RemoteDicomDatabase+Reports.swift asks of the server.
    struct ServerReportFile: Sendable { let path: String, file: String }
    func pathOnServer(ofReport image: DicomImage, unless isReplaced: Bool) -> String? {
        if sending.contains(where: { $0.image == image.objectID }) || (isReplaced && names[image.objectID] == nil) { return nil }
        return image.pathString
    }
    func report(onServerAt path: String) -> ServerReport {
        precondition(!Thread.isMainThread)
        if isOff { return .unknown }
        let there = server.folder + "/DATABASE/" + path
        guard files.fileExists(atPath: there) else { return .missing }
        return .holds(DicomDatabase.extractReportSR(there, contentDate: nil).flatMap { ReportContents.digest(ofPath: $0) })
    }
    func currentReport(of identity: OpenReportIdentity) -> ServerReportFile? {
        precondition(!Thread.isMainThread)
        if isOff { return nil }
        let database = UncheckedSendableBox(self)
        return DispatchQueue.main.sync {
            guard let path = database.value.server.studies(identity.studyInstanceUID!).first?.reportImage()?.pathString else { return nil }
            let copy = temporaryFolder + "brought-\(newNumber())"
            try! files.copyItem(atPath: database.value.server.folder + "/DATABASE/" + path, toPath: copy)
            return ServerReportFile(path: path, file: copy)
        }
    }
    func take(_ report: ServerReportFile, for image: DicomImage) -> String? {
        try? files.removeItem(atPath: cached(image))
        try! files.moveItem(atPath: report.file, toPath: cached(image))
        (image.pathString, names[image.objectID]) = (report.path, report.path)
        return cached(image)
    }
SHARED
}

@objc(DicomAlbum) final class DicomAlbum: NSManagedObject {}
@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var pathString: String!
    @NSManaged var comment: String!
    @NSManaged var date: Date!
    @NSManaged var series: DicomSeries!
    func path() -> String! { pathString }
    @objc func inDatabaseFolder() -> NSNumber! { NSNumber(value: !pathString.hasPrefix("/")) }
    var database: DicomDatabase? { (managedObjectContext as? N2ManagedObjectContext)?.database }
    @objc func completePath() -> String! {
        guard let database else { return nil }
        return (database as? RemoteDicomDatabase)?.cached(self) ?? database.folder + "/DATABASE/" + pathString
    }
    @objc func completePathResolved() -> String! {
        guard let remote = database as? RemoteDicomDatabase, !files.fileExists(atPath: remote.cached(self)) else { return completePath() }
        return remote.refreshCacheData(for: self)
    }
}
@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var id: NSNumber!
    @NSManaged var name: String!
    @NSManaged var seriesSOPClassUID: String!
    @NSManaged var study: DicomStudy!
    @NSManaged var images: Set<AnyHashable>!
}
/// The most recent last: the dates have whole seconds, and of two that tie the file with the later number.
enum ArchivedSRImages {
    static func sortedOldestFirst(_ images: [Any]?) -> [Any] {
        func number(_ image: DicomImage) -> Int { Int((image.pathString as NSString).deletingPathExtension) ?? .max }
        return (images as! [DicomImage]).sorted { ($0.date, number($0)) < ($1.date, number($1)) }
    }
}
enum ReportArchiveIndexing { static func indexing(_ path: String?, _ body: () -> Void) { body() } }
// No exam here is linked.
extension StudyReports { nonisolated static func takeLinkedArchive(of study: DicomStudy, into database: DicomDatabase) throws -> Bool { false } }
enum StudyMergeContents { static func archiveFile(_ path: String?, ofStudyWithUID uid: String?) -> String? { path } }
extension FileManager {
    func tmpDirectoryPathInTmp() -> String {
        let folder = temporaryFolder + "directory-\(newNumber())"
        try! createDirectory(atPath: folder, withIntermediateDirectories: true)
        return folder
    }
}

@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    private static let reportArchive = StudyArchiveGate()
    func tellReportArchive(failed: Bool) {}
    @NSManaged var studyInstanceUID: String!
    @NSManaged var name: String!
    @NSManaged var patientUID: String!
    @NSManaged var date: Date!
    @NSManaged var hasDICOM: NSNumber!
    @NSManaged var numberOfImages: NSNumber!
    @NSManaged var stateText: NSNumber!
    /// The conversion, which takes a file that is there.
    static func convertReport(atPath report: String?, toPdfAtPath pdf: String?) throws {
        guard files.fileExists(atPath: report ?? "") else { throw CocoaError(.fileReadNoSuchFile) }
        try "PDF of \(text(report))".write(toFile: pdf!, atomically: true, encoding: .utf8)
    }
    func archivedSRReferenceImage() -> DicomImage! {
        (series.allObjects as! [DicomSeries]).first { $0.seriesSOPClassUID == ctClass }?.images.first as? DicomImage
    }
OF_STUDY
}
HELPERS

/// The indexer: a file goes to the study with its Study Instance UID, made when
/// there is none, and to the image with its SOP Instance UID.
enum Ingest { case generated, generatedQuiet }
struct DatabaseIngest {
    static let process = DatabaseIngest()
    @discardableResult func index(_ paths: [Any]?, preset: Ingest, in database: DicomDatabase) -> [Any]? {
        let context = database.managedObjectContext!
        let images = (paths as! [String]).map { path -> DicomImage in
            let file = File.read(path)!
            let study = database.studies(file["study"] as! String).first { $0.patientUID == file["patient"] as? String }
                ?? database.studies(file["study"] as! String).first ?? {
                let made = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
                made.studyInstanceUID = file["study"] as? String; made.name = "DOE"; made.patientUID = file["patient"] as? String; made.hasDICOM = true
                return made
            }()
            let series = file["series"] as! String, number = Int(series.prefix { $0 != " " })!, name = String(series.drop { $0 != " " }.dropFirst())
            let row = (study.series?.allObjects as? [DicomSeries])?.first { $0.id.intValue == number && $0.name == name } ?? {
                let made = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context) as! DicomSeries
                made.id = NSNumber(value: number); made.name = name; made.seriesSOPClassUID = file["class"] as? String; made.study = study
                return made
            }()
            let image = (row.images as! Set<DicomImage>).first { $0.comment == file["sop"] as? String }
                ?? NSEntityDescription.insertNewObject(forEntityName: "Image", into: context) as! DicomImage
            if let earlier = image.pathString, database.isLocal(), earlier != (path as NSString).lastPathComponent {
                try? files.removeItem(atPath: database.folder + "/DATABASE/" + earlier)
            }
            image.comment = file["sop"] as? String; image.date = file["date"] as? Date; image.series = row
            image.pathString = path.hasPrefix(database.folder + "/DATABASE/") ? (path as NSString).lastPathComponent : path
            return image
        }
        try! context.save()
        for (image, path) in zip(images, paths as! [String]) { database.indexed(image, path) }
        return images.map(\.objectID)
    }
}
struct GeneratedSeriesImport {
    static let process = GeneratedSeriesImport()
    /// The SR cannot be written, as on a full disk.
    nonisolated(unsafe) static var refuses = false
    /// The SRs written.
    nonisolated(unsafe) static var written = 0
    func add<Indexed>(into database: DicomDatabase, at path: String? = nil, writing write: (String) -> String?,
                      indexing index: (String, DicomDatabase) -> Indexed) -> Indexed? {
        if Self.refuses { return nil }
        Self.written += 1
        return write(path ?? database.uniquePathForNewDataFile(withExtension: "dcm")).map { index($0, database) }
    }
}

struct UncheckedSendableBox<Value>: @unchecked Sendable { let value: Value; init(_ value: Value) { self.value = value } }
enum ActivityThread {
    static func startUnlisted(name: String, _ body: @escaping @Sendable (_ listInActivity: @Sendable () -> Void) -> Void) -> Thread {
        let thread = Thread { body {} }
        thread.start()
        return thread
    }
}

func NSLog(_ format: StaticString, _ arguments: (any CVarArg)?...) {}

// MARK: Exceptions, which nothing here raises

enum HorosObjCException {
    @discardableResult static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    static func logged(_ function: String, stack: Bool, _ body: () -> Void) { body() }
    static func throwing<T, Failure: Error>(_ failure: (NSException) -> Failure, _ body: () throws -> T) throws -> T { try body() }
}
nonisolated(unsafe) var raised: [String] = []
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) { raised.append(exception.reason ?? "") }

// MARK: The reports

func HorosReportsHaveSameContents(_ existing: String?, _ incoming: String?) -> Bool {
    guard let existing, let incoming else { return false }
    return files.contentsEqual(atPath: existing, andPath: incoming)
}
func HorosReplaceReportFile(_ source: String?, _ destination: String?, _ error: inout NSError?) -> Bool {
    guard let source, let destination else { return false }
    try? files.removeItem(atPath: destination)
    return (try? files.copyItem(atPath: source, toPath: destination)) != nil
}
func HorosCleanReportExtractionParent(_ path: String?) {}
enum PluginManager {
    static func startProtectForCrash(withFilter filter: AnyObject?) {}
    static func endProtectForCrash() {}
}
enum ReportTemplateMenu { static func templateName(for sender: Any?) -> String? { nil } }
enum WordReportAutomation { static func requestConsent(_ completion: @escaping @MainActor (Error?) -> Void) { MainActor.assumeIsolated { completion(nil) } } }

/// The report generator: the template, under a name that is free.
@MainActor final class Reports: NSObject {
    func setTemplateName(_ name: String?) {}
    @discardableResult
    func createNewReport(_ study: DicomStudy?, destination: String, type: Int32) -> Bool {
        let file = ReportFileName.unused(destination + "\(study!.name!).rtf", fileExists: files.fileExists(atPath:))
        try! "TEMPLATE".write(toFile: file, atomically: true, encoding: .utf8)
        study!.reportURL = file
        Workspace.opened.append(file)
        return true
    }
}
@MainActor enum Workspace {
    static var opened: [String] = []
    @discardableResult static func open(_ url: URL) -> Bool { opened.append(url.path); return true }
    @discardableResult static func openReport(atPath path: String) -> Bool { opened.append(path); return true }
    static func urlForApplication(withBundleIdentifier identifier: String) -> URL? { nil }
    static func activateFileViewerSelecting(_ urls: [URL]) {}
}
/// Of the report whose file is lost, which test-report-attachment-discovery.py recovers.
struct DatabaseReportConsistency {
    let database: DicomDatabase
    func recoverReport(of study: DicomStudy) -> Bool { false }
}
@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1, alternateResponse = 0
    static var answer = defaultResponse
    static var alerts: [String] = []
    static var whenShown: () -> Void = {}
    @discardableResult static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        alerts.append(message)
        whenShown()
        return answer
    }
    @discardableResult static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        run(title: title, message: message, defaultButton: defaultButton, alternateButton: alternateButton, otherButton: otherButton)
    }
    @discardableResult static func runInformational(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        run(title: title, message: message, defaultButton: defaultButton, alternateButton: alternateButton, otherButton: otherButton)
    }
}
final class IncomingImportGate: Sendable {
    static let shared = IncomingImportGate()
    nonisolated(unsafe) var isStopped = false
}
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread { return MainActor.assumeIsolated(body) }
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated(body) }
    CFRunLoopWakeUp(CFRunLoopGetMain())
}
extension UserDefaults { static func dateTimeFormatter() -> DateFormatter! { DateFormatter() } }
extension Notification.Name {
    static let OsirixReportModeChanged = Notification.Name("OsirixReportModeChanged")
}
@MainActor final class BrowserController: NSObject {
    var database: DicomDatabase?
    var horos_reportTemplatesListPopUpButton: NSPopUpButton?
    lazy var reports = StudyReports(browser: self)
    nonisolated(unsafe) static var compressed = 0
    nonisolated static func encryptFileOrFolder(_ path: String!, inZIPFile zip: String!, password: String!, deleteSource: Bool, showGUI: Bool) {
        compressed += 1
        try? Document.data(path)?.write(to: URL(fileURLWithPath: zip))
    }
}

FILESCOPE
WATCHED

@MainActor final class StudyReports {
    unowned let browser: BrowserController
    let openReports = OpenReports()
    let preferences = StoredPaths()
    var isLeavingToQuit = false
    let laterCheck = DeferredCalls()
    var asked: Set<OpenReport.ID> = [], conflicts: Set<OpenReport.ID> = []
    static let askingActivity = ""
    init(browser: BrowserController) { self.browser = browser }
    var reportsMode: Int { 1 }
    var selectedReportPlugin: Bundle? { nil }
    static func filter(of plugin: Bundle) -> AnyObject? { nil }
    func updateToolbarIconSoon() {}
    func updateToolbarIcon() {}
OF_REPORTS
}
'''

main = r'''
import AppKit
import CoreData
import IsiXDatabase

model = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))!
var failed = false
var scenario = ""
@MainActor func check(_ value: Bool, _ what: @autoclosure () -> String) {
    if !value { print("failed: \(scenario): \(what())"); failed = true }
}
let uid = "1.2.1"

/// The two computers, the study of a CT image on the server, with a report or
/// without, and this computer's browser on the shared database.
@MainActor final class World {
    let server: Server
    var shared: RemoteDicomDatabase!
    let browser = BrowserController()
    let base: String
    var reports: StudyReports { browser.reports }
    var study: DicomStudy { shared.studies(uid)[0] }

    init(_ name: String, report: String? = "V1") {
        scenario = name
        GeneratedSeriesImport.refuses = false; archives = true
        base = CommandLine.arguments[1] + "/\(newNumber())"
        server = Server(base + "/server")
        server.open(server.folder + "/Database.sql")
        addStudy(ofPatient: "DOE JANE-42")
        if let report {
            let file = server.folder + "/REPORTS/DOE.rtf"
            try! report.write(toFile: file, atomically: true, encoding: .utf8)
            server.studies(uid)[0].reportURL = file
            try! server.managedObjectContext.save()
        }
        shared = RemoteDicomDatabase(base + "/shared", of: server)
        browser.database = shared
        DicomDatabase.mine = base + "/mine"
        try! files.createDirectory(atPath: base + "/mine", withIntermediateDirectories: true)
        HorosAlertPanel.alerts = []; Workspace.opened = []; raised = []; HorosAlertPanel.answer = HorosAlertPanel.defaultResponse
        update()
    }
    func addStudy(ofPatient patient: String) {
        let path = server.uniquePathForNewDataFile(withExtension: "dcm")!
        _ = File.write(["study": uid, "sop": "1.2.9.\(newNumber())", "series": "1 CT", "class": ctClass, "patient": patient, "date": Date()], path)
        DatabaseIngest.process.index([path], preset: .generated, in: server)
    }
    /// The server's index as it is now.
    func copyOfTheIndex() -> String {
        try! server.managedObjectContext.save()
        let copy = shared.folder + "/\(newNumber()).sql"
        try! files.copyItem(atPath: server.folder + "/Database.sql", toPath: copy)
        return copy
    }
    /// An update of the shared index: the reports are synchronized, and the context goes.
    func update(with copy: String? = nil) {
        let copy = copy ?? copyOfTheIndex()
        weak var former = shared.managedObjectContext
        autoreleasepool {
            if shared.managedObjectContext != nil { reports.synchronizeOpenReports() }
            shared.open(copy)
        }
        // A context on the main queue goes once its event is over.
        for _ in 0..<20 where former != nil { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) } }
        check(former == nil, "the context of the former index is still there")
    }
    /// An update while a burn window is open, which keeps the context it answers.
    func updateUnderAWindow() -> NSManagedObjectContext {
        let window = shared.managedObjectContext!
        autoreleasepool { reports.synchronizeOpenReports(); shared.open(copyOfTheIndex()) }
        return window
    }
    /// The browser shows another database, or quits: the folder of this one goes.
    func leave() {
        autoreleasepool {
            reports.synchronizeOpenReports()
            reports.leaveDatabase(toShow: nil)
            shared.deliver()
        }
        browser.database = nil
        try? files.removeItem(atPath: shared.folder)
    }
    /// The browser shows another database, or none, as DatabaseOpener.switchTo does.
    func show(_ database: DicomDatabase?) {
        autoreleasepool { reports.synchronizeOpenReports(); reports.leaveDatabase(toShow: database) }
        browser.database = database
    }
    /// The PDF of the study's report, as the menu's conversions make it, or
    /// why there is none.
    func pdf() -> String {
        let path = base + "/\(newNumber()).pdf"
        var refused: String?
        autoreleasepool {
            do {
                try study.writeReportPDF(atPath: path, fromItsSR: reports.convertsItsSR(of: study))
            } catch {
                refused = StudyDocumentError.exception(of: error).reason
            }
        }
        return refused ?? text(path)
    }
    /// The PDF of the study's report on a medium, as the burn makes it: the
    /// study is in another context of the index, which nobody saves. None for a
    /// study without a report, which the burn passes over. `window` is the
    /// context of the burn window, when an update replaced its index since.
    func burned(from window: NSManagedObjectContext? = nil) -> String {
        autoreleasepool {
            let images = window.map { try! $0.fetch(NSFetchRequest<DicomImage>(entityName: "Image")) } ?? []
            let opened = reports.openedSharedReports(for: images), browsers = shared.managedObjectContext
            let context = N2ManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
            context.persistentStoreCoordinator = (window ?? browsers)?.persistentStoreCoordinator
            context.database = shared
            shared.managedObjectContext = context
            defer { shared.managedObjectContext = browsers }
            opened.associateEditedDocuments(in: shared)
            let study = shared.studies(uid)[0]
            guard let report = study.reportURL else { return "none" }
            let path = base + "/\(newNumber()).pdf"
            do {
                try study.writeReportPDF(atPath: path, fromItsSR: opened.rowsConvertingTheirSR.contains(study.objectID))
            } catch { return "no PDF of \(report)" }
            return text(path)
        }
    }
    /// The user comes back to the application, and the server takes what is sent.
    func activate() { autoreleasepool { reports.synchronizeOpenReports(); shared.deliver() } }
    /// The same as the application does it: the server is asked from another thread.
    func becomeActive(until done: () -> Bool) {
        autoreleasepool { reports.applicationBecameActive() }
        let limit = Date(timeIntervalSinceNow: 5)
        repeat { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) } } while !done() && Date() < limit
    }
    /// The report of the study opened: the document that opens.
    func open() -> String { autoreleasepool { reports.generateReport(of: study, sender: nil); return Workspace.opened.last ?? "none" } }
    var recovered: [String] {
        let folder = base + "/mine/RECOVERED REPORTS"
        return ((try? files.contentsOfDirectory(atPath: folder)) ?? []).sorted().map { text(folder + "/" + $0) }
    }
}
/// The date of use that opening a document leaves on its file, and no change of the text.
@MainActor func touch(_ path: String) { check(setxattr(path, "com.apple.lastuseddate#PS", "used", 4, 0, 0) == 0, "no attribute on \(path)") }
/// The editor takes a picture into the document: the RTF goes, and a package with its name is there.
func addPicture(_ text: String, _ path: String) -> String {
    let package = path + "d"
    try! files.createDirectory(atPath: package, withIntermediateDirectories: false)
    save(text, package + "/TXT.rtf"); save("a picture", package + "/picture.png")
    try! files.removeItem(atPath: path)
    return package
}
func save(_ text: String, _ path: String) { try! text.write(toFile: path, atomically: true, encoding: .utf8) }

@MainActor func run() {
    do {
        let w = World("the index is updated")
        let document = w.open()
        check(text(document) == "V1", "the report opened says \(text(document))")
        w.activate()
        w.update()
        save("V2", document)
        autoreleasepool { w.reports.synchronizeOpenReports() }
        check(w.shared.sending.count == 1, "\(w.shared.sending.count) files are sent after the change")
        w.shared.deliver()
        check(w.server.report(uid) == "V2", "the server has \(w.server.report(uid))")
        // From here on the server has another name for the report.
        w.update()
        check(autoreleasepool { w.study.reportURL } != document, "the new index has the same name")
        save("V3", document)
        w.activate()
        check(w.server.report(uid) == "V3", "with another name, the server has \(w.server.report(uid))")
        w.activate()
        w.update()
        w.activate()
        check(w.shared.sending.isEmpty && w.server.report(uid) == "V3", "a report nobody changed is sent")
        check(w.server.archives(uid) == 1, "the server has \(w.server.archives(uid)) SRs of the report")
        // Opened again, it goes on in the same document.
        check(w.open() == document && text(document) == "V3", "opened again it is \(Workspace.opened.last!), \(text(document))")
        save("V4", document)
        w.activate()
        check(w.server.report(uid) == "V4", "after it was opened again, the server has \(w.server.report(uid))")
        check(HorosAlertPanel.alerts.isEmpty && w.recovered.isEmpty && raised.isEmpty, "told \(HorosAlertPanel.alerts) \(raised)")
    }
    do {
        let w = World("the patient is corrected on the server")
        let document = w.open()
        w.activate()
        w.server.studies(uid)[0].patientUID = "ROE JANE-42"
        w.update()
        save("V2", document)
        w.activate()
        check(w.server.report(uid) == "V2" && w.recovered.isEmpty, "the server has \(w.server.report(uid))")
    }
    do {
        let w = World("opened again with changes that cannot be archived")
        let document = w.open()
        w.activate()
        w.update()
        save("V2", document)
        GeneratedSeriesImport.refuses = true
        check(w.open() == document && text(document) == "V2", "\(Workspace.opened.last!) opens, with \(text(document))")
        w.update()
        check(w.open() == document && text(document) == "V2", "after an update \(Workspace.opened.last!) opens, with \(text(document))")
        GeneratedSeriesImport.refuses = false
        w.activate()
        check(w.server.report(uid) == "V2", "once it can be archived, the server has \(w.server.report(uid))")
    }
    do {
        let w = World("opened again with changes nobody archived yet")
        let document = w.open()
        w.activate()
        w.update()
        save("V2", document)
        check(w.open() == document && text(document) == "V2", "\(Workspace.opened.last!) opens, with \(text(document))")
        w.shared.deliver()
        check(w.server.report(uid) == "V2", "the server has \(w.server.report(uid))")
    }
    do {
        let w = World("an index copied before the server took the change")
        let document = w.open()
        w.activate()
        let copy = w.copyOfTheIndex()
        save("V2", document)
        w.update(with: copy)
        check(w.open() == document && text(document) == "V2", "\(Workspace.opened.last!) opens, with \(text(document))")
        w.shared.deliver()
        check(w.open() == document && text(document) == "V2", "once sent \(Workspace.opened.last!) opens, with \(text(document))")
        check(HorosAlertPanel.alerts.isEmpty, "told \(HorosAlertPanel.alerts)")
        w.update()
        check(w.open() == document && text(document) == "V2" && w.server.report(uid) == "V2", "after the next update, \(text(document))")
    }
    do {
        let w = World("a report created here that the index does not have yet", report: nil)
        let copy = w.copyOfTheIndex()
        let document = w.open()
        check(text(document) == "TEMPLATE", "the new report says \(text(document))")
        w.update(with: copy)
        check(w.open() == document, "another report is created: \(Workspace.opened)")
        w.shared.deliver()
        save("V1", document)
        w.activate()
        check(w.server.report(uid) == "V1", "the server has \(w.server.report(uid))")
        w.update()
        save("V2", document)
        w.activate()
        check(w.server.report(uid) == "V2", "after the update, the server has \(w.server.report(uid))")
    }
    for keeping in [true, false] {
        let w = World("two people change one report, and " + (keeping ? "both versions stay" : "the other one is opened"))
        let document = w.open()
        w.activate()
        w.server.receiveFromAnother("THEIRS", of: uid)
        save("MINE", document)
        // Whatever goes on at once with what is archived asks nobody.
        w.activate()
        check(HorosAlertPanel.alerts.isEmpty && w.server.report(uid) == "THEIRS", "told \(HorosAlertPanel.alerts), the server has \(w.server.report(uid))")
        HorosAlertPanel.answer = keeping ? HorosAlertPanel.defaultResponse : HorosAlertPanel.alternateResponse
        w.becomeActive { keeping ? w.shared.sending.count == 1 : Workspace.opened.count == 2 }
        check(HorosAlertPanel.alerts.first?.contains("Somebody else changed this report") ?? false, "the user is asked \(HorosAlertPanel.alerts)")
        w.shared.deliver()
        let asked = HorosAlertPanel.alerts.count, now = keeping ? document : Workspace.opened.last!
        if keeping {
            check(w.server.archived(uid) == ["MINE", "THEIRS"] && w.server.report(uid) == "MINE", "the server has \(w.server.archived(uid)), and as the report \(w.server.report(uid))")
        } else {
            check(w.server.archived(uid) == ["THEIRS"] && w.recovered == ["MINE"], "the server has \(w.server.archived(uid)), copies \(w.recovered)")
            check(now != document && text(now) == "THEIRS" && text(document) == "MINE", "\(now) opens, with \(text(now)); the editor has \(text(document))")
            check(asked == 2 && HorosAlertPanel.alerts.last!.contains("/mine/RECOVERED REPORTS/DOE.rtf"), "where the copy is, is not told: \(HorosAlertPanel.alerts)")
        }
        // It goes on from there, before this computer has another index and after.
        for change in ["MORE", "AND MORE"] {
            save(change, now)
            w.becomeActive { !w.shared.sending.isEmpty }
            w.shared.deliver()
            check(w.server.report(uid) == change, "the server has \(w.server.report(uid)) after \(change)")
            w.update()
        }
        check(w.server.archives(uid) == (keeping ? 2 : 1) && HorosAlertPanel.alerts.count == asked, "\(w.server.archives(uid)) SRs, told \(HorosAlertPanel.alerts)")
    }
    do {
        let w = World("nobody else changes the report, and the server does not always answer")
        let document = w.open()
        w.becomeActive { true }
        save("V2", document)
        w.becomeActive { !w.shared.sending.isEmpty }
        w.shared.deliver()
        check(w.server.report(uid) == "V2", "the server has \(w.server.report(uid))")
        w.shared.isOff = true
        save("V3", document)
        w.becomeActive { false }
        w.activate()
        check(w.server.report(uid) == "V2" && w.shared.sending.isEmpty && HorosAlertPanel.alerts.isEmpty, "without an answer, told \(HorosAlertPanel.alerts)")
        check(w.open() == document && text(document) == "V3", "without an answer \(text(document)) opens")
        w.shared.isOff = false
        w.becomeActive { !w.shared.sending.isEmpty }
        w.shared.deliver()
        check(w.server.report(uid) == "V3" && w.server.archives(uid) == 1 && HorosAlertPanel.alerts.isEmpty, "once it answers, the server has \(w.server.report(uid))")
        // The next index says that the report changed, under a name of its own.
        w.server.receiveFromAnother("THEIRS", of: uid)
        w.update()
        save("V4", document)
        w.leave()
        check(w.server.report(uid) == "THEIRS" && w.recovered == ["V4"], "left in a conflict, the server has \(w.server.report(uid)), copies \(w.recovered)")
    }
    do {
        let w = World("changed before any check, while others leave two versions there")
        let document = w.open(), other = w.base + "/other.rtf"
        save("MINE", document)
        w.server.receiveFromAnother("THEIRS", of: uid)
        save("OTHER", other)
        check(w.server.studies(uid)[0].archiveAsAnotherReport(other), "the server has no second version")
        // The index names an SR of an instance never seen here, which the document does not go on from.
        w.update()
        w.activate()
        check(w.server.archived(uid) == ["OTHER", "THEIRS"], "the server has \(w.server.archived(uid))")
        w.becomeActive { !w.shared.sending.isEmpty }
        w.shared.deliver()
        check(HorosAlertPanel.alerts.count == 1 && w.server.archived(uid) == ["MINE", "OTHER", "THEIRS"], "the server has \(w.server.archived(uid)), told \(HorosAlertPanel.alerts)")
    }
    for keeping in [true, false] {
        let w = World("a client changes the report open on the server, and " + (keeping ? "both versions stay" : "the client's is opened"))
        w.browser.database = w.server
        let study = w.server.studies(uid)[0], document = study.reportURL!
        study.archiveReportAsDICOMSR()
        w.reports.openReports.watch(study)
        w.reports.synchronizeOpenReports()
        w.server.receiveFromAnother("CLIENT", of: uid)
        w.reports.applicationBecameActive()
        check(HorosAlertPanel.alerts.isEmpty, "a document nobody saved since is asked of: \(HorosAlertPanel.alerts)")
        save("SERVER", document)
        HorosAlertPanel.answer = keeping ? HorosAlertPanel.defaultResponse : HorosAlertPanel.alternateResponse
        w.reports.applicationBecameActive()
        check(HorosAlertPanel.alerts.first?.contains("Somebody else changed this report") ?? false, "the user is asked \(HorosAlertPanel.alerts)")
        let asked = HorosAlertPanel.alerts.count
        if keeping {
            check(w.server.archived(uid) == ["CLIENT", "SERVER"] && study.reportURL == document, "the SRs have \(w.server.archived(uid)), the report is \(study.reportURL ?? "none")")
        } else {
            let copies = ((try? files.contentsOfDirectory(atPath: w.server.folder + "/RECOVERED REPORTS")) ?? []).map { text(w.server.folder + "/RECOVERED REPORTS/" + $0) }
            check(Workspace.opened == [study.reportURL!] && text(study.reportURL) == "CLIENT" && copies == ["SERVER"], "\(Workspace.opened) opens, copies \(copies)")
        }
        save("NEXT", study.reportURL!)
        w.reports.applicationBecameActive()
        check(w.server.archived(uid) == (keeping ? ["CLIENT", "NEXT"] : ["NEXT"]) && HorosAlertPanel.alerts.count == asked, "then the SRs have \(w.server.archived(uid))")
    }
    do {
        let w = World("someone else changes the report")
        let document = w.open()
        w.activate()
        let elsewhere = w.server.studies(uid)[0].reportURL!
        save("THEIRS", elsewhere)
        w.server.studies(uid)[0].archiveReportAsDICOMSR()
        w.update()
        // The copy of the former SR is gone too.
        autoreleasepool { try? files.removeItem(atPath: w.shared.cached(w.study.reportImage())) }
        touch(document)
        w.activate()
        check(w.server.report(uid) == "THEIRS", "the document nobody edited is archived over it: \(w.server.report(uid))")
        check(w.open() == document && text(document) == "THEIRS", "opened again, \(text(document))")
    }
    for other in [false, true] {
        let w = World(other ? "the study is gone, another patient has one with its UID" : "the study is gone")
        let document = w.open()
        w.activate()
        w.server.managedObjectContext.delete(w.server.studies(uid)[0])
        if other {
            try! w.server.managedObjectContext.save()
            w.addStudy(ofPatient: "ROE RICHARD-43")
        }
        w.update()
        touch(document)
        w.activate()
        check(HorosAlertPanel.alerts.isEmpty && w.recovered.isEmpty, "a report without changes is told: \(HorosAlertPanel.alerts)")
        save("V2", document)
        // The folder of the copies cannot be made.
        save("", w.base + "/mine/RECOVERED REPORTS")
        w.activate()
        check(HorosAlertPanel.alerts.count == 1, "the copy that failed is told \(HorosAlertPanel.alerts.count) times")
        try? files.removeItem(atPath: w.base + "/mine/RECOVERED REPORTS")
        w.activate()
        touch(document)
        w.activate()
        check(HorosAlertPanel.alerts.count == 2 && w.recovered == ["V2"], "\(HorosAlertPanel.alerts.count) alerts, copies \(w.recovered)")
        check(HorosAlertPanel.alerts.last?.contains(w.base + "/mine/RECOVERED REPORTS/DOE.rtf") ?? false, "the alert does not say where: \(HorosAlertPanel.alerts)")
        save("V3", document)
        w.activate()
        check(w.recovered.sorted() == ["V2", "V3"], "after another change, copies \(w.recovered)")
        check(w.server.report(uid) == "none" && w.server.archives(uid) == 0, "the server's study has \(w.server.report(uid))")
    }
    for reason in ["the SR cannot be written", "archiving is off", "the study has no DICOM files"] {
        let w = World("left when " + reason)
        let document = w.open()
        w.activate()
        switch reason {
        case "the SR cannot be written": GeneratedSeriesImport.refuses = true
        case "archiving is off": archives = false
        default: w.study.hasDICOM = false
        }
        save("V2", document)
        w.activate()
        check(HorosAlertPanel.alerts.isEmpty, "told before the database is left: \(HorosAlertPanel.alerts)")
        w.leave()
        check(w.recovered == ["V2"] && !files.fileExists(atPath: document), "copies \(w.recovered)")
        check(HorosAlertPanel.alerts.count == 1 && HorosAlertPanel.alerts.last!.contains(w.base + "/mine/RECOVERED REPORTS/DOE.rtf"), "told \(HorosAlertPanel.alerts)")
        check(w.server.report(uid) == "V1", "the server has \(w.server.report(uid))")
    }
    do {
        let w = World("left when neither the SR nor the copy can be written")
        let document = w.open()
        w.activate()
        GeneratedSeriesImport.refuses = true
        save("V2", document)
        save("", w.base + "/mine/RECOVERED REPORTS")
        HorosAlertPanel.whenShown = { check(text(document) == "V2", "the document is gone before the user is told") }
        w.leave()
        HorosAlertPanel.whenShown = {}
        check(HorosAlertPanel.alerts.count == 1 && HorosAlertPanel.alerts.last!.contains(document), "told \(HorosAlertPanel.alerts)")
    }
    for reason in ["cannot be archived", "has no study there any more", "cannot be archived, before the gate closes, to move the database"] {
        let w = World("quitting with a report that " + reason)
        let document = w.open()
        w.activate()
        let moves = reason.hasSuffix("move the database")
        if reason.hasPrefix("cannot be archived") {
            GeneratedSeriesImport.refuses = true
        } else {
            w.server.managedObjectContext.delete(w.server.studies(uid)[0])
            w.update()
        }
        save("V2", document)
        IncomingImportGate.shared.isStopped = !moves
        w.reports.isLeavingToQuit = moves
        w.leave()
        IncomingImportGate.shared.isStopped = false
        w.reports.isLeavingToQuit = false
        check(HorosAlertPanel.alerts.isEmpty && w.recovered == ["V2"], "the quit waits for an answer to \(HorosAlertPanel.alerts), copies \(w.recovered)")
        // The next launch, and the one after it.
        if moves {
            try! files.moveItem(atPath: w.base + "/mine", toPath: w.base + "/moved")
            DicomDatabase.mine = w.base + "/moved"
        }
        w.reports.tellCopiesKeptWhileQuitting()
        check(HorosAlertPanel.alerts.count == 1 && HorosAlertPanel.alerts.last!.contains(w.base + (moves ? "/moved" : "/mine") + "/RECOVERED REPORTS/DOE.rtf"), "the next launch tells \(HorosAlertPanel.alerts)")
        w.reports.tellCopiesKeptWhileQuitting()
        check(HorosAlertPanel.alerts.count == 1, "the copy is told again: \(HorosAlertPanel.alerts)")
    }
    for gone in [false, true] {
        let w = World("quitting when the copy cannot be written" + (gone ? " and the study is gone" : ""))
        let document = w.open()
        w.activate()
        if gone {
            w.server.managedObjectContext.delete(w.server.studies(uid)[0])
            w.update()
        }
        GeneratedSeriesImport.refuses = true
        save("V2", document)
        save("", w.base + "/mine/RECOVERED REPORTS")
        IncomingImportGate.shared.isStopped = true
        HorosAlertPanel.whenShown = { check(text(document) == "V2", "the document is gone before the user is told") }
        w.leave()
        HorosAlertPanel.whenShown = {}
        IncomingImportGate.shared.isStopped = false
        let told = HorosAlertPanel.alerts.count
        check(told > 0, "changes that could not be kept are not told")
        w.reports.tellCopiesKeptWhileQuitting()
        check(HorosAlertPanel.alerts.count == told, "the next launch tells of a copy there is not: \(HorosAlertPanel.alerts)")
    }
    do {
        let w = World("left with everything archived")
        let document = w.open()
        w.activate()
        save("V2", document)
        w.leave()
        check(w.server.report(uid) == "V2" && w.recovered.isEmpty && HorosAlertPanel.alerts.isEmpty, "the server has \(w.server.report(uid)), copies \(w.recovered)")
    }
    do {
        let w = World("converted to PDF without being opened")
        let extracted = { ((try? files.contentsOfDirectory(atPath: temporaryFolder)) ?? []).filter { $0.hasPrefix("extracted-") }.sorted() }
        let before = extracted()
        check(w.pdf() == "PDF of V1", "the PDF is \(w.pdf())")
        check(w.burned() == "PDF of V1", "a medium has \(w.burned())")
        check(extracted() == before, "the document extracted is left behind")
        let named = autoreleasepool { w.study.reportURL ?? "none" }
        check(named.hasSuffix("DOE.rtf") && !files.fileExists(atPath: named), "the report of the study is \(named)")
        // Another version of the server, with the copy of the former SR still here.
        save("V2", w.server.studies(uid)[0].reportURL)
        w.server.studies(uid)[0].archiveReportAsDICOMSR()
        w.update()
        check(w.pdf() == "PDF of V2", "after another version the PDF is \(w.pdf())")
        // The other computer cannot be reached.
        let sr = w.server.folder + "/DATABASE/" + w.server.studies(uid)[0].reportImage().pathString
        try! files.moveItem(atPath: sr, toPath: sr + ".away")
        check(w.pdf().hasPrefix("The report could not be refreshed from the remote database."), "the report that cannot be brought gives \(w.pdf())")
        try! files.moveItem(atPath: sr + ".away", toPath: sr)
        // Opened here, changed on the other computer since, under the same name.
        check(text(w.open()) == "V2", "the report opened says \(text(Workspace.opened.last))")
        w.activate()
        save("V2 THEIRS", w.server.studies(uid)[0].reportURL)
        w.server.studies(uid)[0].archiveReportAsDICOMSR()
        w.update()
        let here = Workspace.opened.last!
        check(autoreleasepool { w.study.reportURL } == here && text(here) == "V2", "the document here is not the earlier one")
        check(w.pdf() == "PDF of V2 THEIRS", "after a change on the other computer the PDF is \(w.pdf())")
        check(w.burned() == "PDF of V2 THEIRS", "after a change on the other computer a medium has \(w.burned())")
        check(text(here) == "V2", "the conversion wrote in the document an editor may have open: \(text(here))")
        // Opened here, and changed when it cannot be archived.
        let document = w.open()
        w.activate()
        w.server.studies(uid)[0].setPrimitiveValue("REPORTS/OTHER.rtf", forKey: "reportURL")
        w.server.studies(uid)[0].stateText = 2
        w.update()
        GeneratedSeriesImport.refuses = true
        save("V3", document)
        check(w.burned() == "PDF of V3", "with changes not archived a medium has \(w.burned())")
        check(w.pdf() == "PDF of V3", "with changes not archived the PDF is \(w.pdf())")
    }
    do {
        let w = World("a report created here that cannot be archived is burned", report: nil)
        check(w.burned() == "none", "without a report a medium has \(w.burned())")
        GeneratedSeriesImport.refuses = true
        save("NEW", w.open())
        w.update()
        check(w.burned() == "PDF of NEW", "a medium has \(w.burned())")
    }
    do {
        let w = World("the index is updated while the burn window is open", report: nil)
        GeneratedSeriesImport.refuses = true
        save("NEW", w.open())
        let window = w.updateUnderAWindow()
        check(w.burned(from: window) == "PDF of NEW", "a medium has \(w.burned(from: window))")
        // The browser's index and the window's are burned alike.
        check(w.burned() == "PDF of NEW", "from the new index a medium has \(w.burned())")
    }
    do {
        let w = World("a local database is burned")
        w.browser.database = w.server
        let study = w.server.studies(uid)[0], document = study.reportURL!
        w.reports.openReports.watch(study)
        GeneratedSeriesImport.refuses = true
        save("V2", document)
        let opened = w.reports.openedSharedReports()
        check(opened.rowsConvertingTheirSR.isEmpty, "the report is taken from its SR")
        opened.associateEditedDocuments(in: w.server)
        check(study.reportURL == document && !w.server.managedObjectContext.hasChanges, "the report of the study is \(study.reportURL ?? "none")")
    }
    do {
        let w = World("a local database")
        let study = w.server.studies(uid)[0], document = study.reportURL!
        w.browser.database = w.server
        w.reports.openReports.watch(study)
        save("V2", document)
        w.reports.synchronizeOpenReports()
        let archived = { String(decoding: SRAnnotation(contentsOfFile: w.server.studies(uid)[0].reportImage()?.completePathResolved()).dataEncapsulated() ?? Data(), as: UTF8.self) }
        check(archived() == "V2", "the SR has \(archived())")
        // Its context is made again.
        try! w.server.managedObjectContext.save()
        w.server.open(w.server.folder + "/Database.sql")
        save("V3", document)
        w.reports.synchronizeOpenReports()
        check(archived() == "V3", "in a new context the SR has \(archived())")
        w.reports.openReports.forget(w.server.studies(uid)[0])
        check(w.reports.openReports.reports.isEmpty, "a report forgotten from the new context is still watched")
    }
    do {
        let w = World("the browser shows a local database, and another shared one")
        let document = w.open()
        w.activate()
        w.show(w.server)
        check(w.reports.openReports.reports.count == 1, "the open report is not checked any more")
        save("V2", document)
        w.activate()
        check(w.server.report(uid) == "V2", "saved after the switch, the server has \(w.server.report(uid))")
        // Changes that cannot be archived are not lost, nor told, while the application runs.
        GeneratedSeriesImport.refuses = true
        save("V3", document)
        w.show(RemoteDicomDatabase(w.base + "/another", of: w.server))
        w.activate()
        check(HorosAlertPanel.alerts.isEmpty && w.recovered.isEmpty, "told \(HorosAlertPanel.alerts), copies \(w.recovered)")
        GeneratedSeriesImport.refuses = false
        w.activate()
        check(w.server.report(uid) == "V3", "once it can be archived, the server has \(w.server.report(uid))")
        // Nothing but the report keeps the database, until the application quits.
        weak var database = w.shared
        autoreleasepool { w.shared = nil }
        check(database != nil, "the database of the open report was closed")
        GeneratedSeriesImport.refuses = true
        save("V4", document)
        w.reports.isLeavingToQuit = true
        w.show(nil)
        w.reports.isLeavingToQuit = false
        check(w.recovered == ["V4"], "quitting with another database shown keeps \(w.recovered)")
        for _ in 0..<20 where database != nil { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) } }
        check(database == nil && w.reports.openReports.reports.isEmpty, "the quit leaves the database open")
    }
    do {
        let w = World("studies are deleted beside an open report")
        let study = w.server.studies(uid)[0], document = study.reportURL!
        let archived = { String(decoding: SRAnnotation(contentsOfFile: w.server.studies(uid)[0].reportImage()?.completePathResolved()).dataEncapsulated() ?? Data(), as: UTF8.self) }
        let other = NSEntityDescription.insertNewObject(forEntityName: "Study", into: w.server.managedObjectContext) as! DicomStudy
        other.studyInstanceUID = "1.2.2"; other.name = "ROE"; other.patientUID = "ROE-7"
        try! w.server.managedObjectContext.save()
        w.browser.database = w.server
        w.reports.openReports.watch(study)
        w.reports.openReports.watch(other)
        let row = other.objectID
        w.server.managedObjectContext.delete(other)
        try! w.server.managedObjectContext.save()
        w.reports.openReports.forget(rows: [row])
        check(w.reports.openReports.reports.map(\.study) == [study], "\(w.reports.openReports.reports.count) reports are checked after the deletion")
        save("V2", document)
        w.reports.synchronizeOpenReports()
        check(archived() == "V2", "after the deletion of another study the SR has \(archived())")
        // The application shows a database elsewhere: this one is checked still.
        w.show(DicomDatabase(w.base + "/elsewhere"))
        save("V3", document)
        w.reports.synchronizeOpenReports()
        check(archived() == "V3", "with another database shown the SR has \(archived())")
        // Its volume goes: the last changes are archived, and the database is let go.
        save("V4", document)
        w.reports.leaveVolume(atPath: w.base + "/serv")
        check(w.reports.openReports.reports.count == 1, "the reports of another volume are forgotten")
        w.reports.leaveVolume(atPath: w.base)
        check(archived() == "V4" && w.reports.openReports.reports.isEmpty, "the volume goes with \(archived()) in the SR, \(w.reports.openReports.reports.count) reports")
        // Deleted by somebody else: from another context of the same index.
        w.reports.openReports.watch(study)
        let elsewhere = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        elsewhere.persistentStoreCoordinator = w.server.managedObjectContext.persistentStoreCoordinator
        elsewhere.delete(elsewhere.object(with: study.objectID))
        try! elsewhere.save()
        w.reports.synchronizeOpenReports()
        check(w.reports.openReports.reports.isEmpty, "the report of a study that is gone is still checked")
        check(HorosAlertPanel.alerts.isEmpty && raised.isEmpty, "told \(HorosAlertPanel.alerts) \(raised)")
    }
    for opened in [false, true] {
        // Changed while the application was closed, or after its last check; and nothing changed.
        let w = World("a report leaves the database, " + (opened ? "opened in the session" : "not opened"))
        w.browser.database = w.server
        let study = w.server.studies(uid)[0], document = study.reportURL!
        let archived = { String(decoding: SRAnnotation(contentsOfFile: w.server.studies(uid)[0].reportImage()?.completePathResolved()).dataEncapsulated() ?? Data(), as: UTF8.self) }
        let leaving = (study.series.allObjects as! [DicomSeries]).flatMap { $0.images as! Set<DicomImage> }
        if opened { w.reports.openReports.watch(study); w.reports.synchronizeOpenReports() }
        save("V2", document)
        check(w.reports.archivingReports(of: leaving) == leaving, "the images of the selection are not those that leave")
        check(archived() == "V2" && w.server.archives(uid) == 1, "the SR that leaves has \(archived()), of \(w.server.archives(uid))")
        let done = (GeneratedSeriesImport.written, BrowserController.compressed)
        check(w.reports.archivingReports(of: leaving) == leaving && done == (GeneratedSeriesImport.written, BrowserController.compressed),
              "a report nobody changed is compressed or written again")
        // The document is gone: that is no reason to empty its SR.
        try! files.removeItem(atPath: document)
        _ = w.reports.archivingReports(of: leaving)
        check(archived() == "V2", "without the document the SR has \(archived())")
    }
    do {
        let w = World("a report without an SR leaves the database", report: nil)
        w.browser.database = w.server
        let study = w.server.studies(uid)[0], file = w.server.folder + "/REPORTS/NEW.rtf"
        w.server.addAnotherSeries(to: uid)
        save("V1", file)
        study.setPrimitiveValue(file, forKey: "reportURL")
        let all = (study.series.allObjects as! [DicomSeries]).flatMap { $0.images as! Set<DicomImage> }
        check(all.count == 2, "the study has \(all.count) images")
        archives = false
        check(w.reports.archivingReports(of: all) == all, "an SR leaves with archiving off")
        archives = true
        let whole = w.reports.archivingReports(of: all)
        check(whole.count == 3 && whole.last === study.reportImage(), "the SR made does not go with its study: \(whole.count) images")
        if let made = study.reportSRSeries() { w.server.managedObjectContext.delete(made) }
        try! w.server.managedObjectContext.save()
        check(w.reports.archivingReports(of: [all[0]]) == [all[0]] && study.reportImage() != nil, "a series chosen alone takes the report with it")
    }
    do {
        let w = World("a report of the other computer, not opened here, leaves its database")
        let copy = autoreleasepool { w.study.reportURL! }
        save("OLDER COPY", copy)
        autoreleasepool {
            let image = w.study.reportImage()!
            check(w.reports.archivingReports(of: [image]) == [image], "the images of the selection are not those that leave")
        }
        check(w.shared.sending.isEmpty, "an older copy is sent over the report of the other computer")
    }
    do {
        let w = World("the editor saves right after the activation")
        w.browser.database = w.server
        let study = w.server.studies(uid)[0], document = study.reportURL!
        let archived = { String(decoding: SRAnnotation(contentsOfFile: w.server.studies(uid)[0].reportImage()?.completePathResolved()).dataEncapsulated() ?? Data(), as: UTF8.self) }
        w.reports.openReports.watch(study)
        w.reports.applicationBecameActive()
        save("V2", document)
        let limit = Date(timeIntervalSinceNow: 10)
        while archived() != "V2", Date() < limit { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1)) } }
        check(archived() == "V2", "seconds after the activation the SR has \(archived())")
    }
    for opened in [true, false] {
        let w = World("a picture makes the report a package, " + (opened ? "opened in the session" : "not opened"))
        w.browser.database = w.server
        let study = w.server.studies(uid)[0], document = study.reportURL!
        let image = (study.series.allObjects as! [DicomSeries]).first { $0.seriesSOPClassUID == ctClass }!.images.first as! DicomImage
        if opened { w.reports.openReports.watch(study); w.reports.synchronizeOpenReports() }
        let package = addPicture("V2", document)
        if opened { w.reports.synchronizeOpenReports() } else { _ = w.reports.archivingReports(of: [image]) }
        check(study.reportURL == package, "the report of the study is \(study.reportURL ?? "none")")
        var extracted = DicomDatabase.extractReportSR(study.reportImage()?.completePathResolved(), contentDate: nil)
        check(extracted.map { files.contentsEqual(atPath: $0, andPath: package) } ?? false && w.server.archives(uid) == 1, "the SR has \(text(extracted))")
        // The picture is taken out: the document is an RTF again.
        try! files.removeItem(atPath: package)
        save("V3", document)
        if opened { w.reports.synchronizeOpenReports() } else { _ = w.reports.archivingReports(of: [image]) }
        extracted = DicomDatabase.extractReportSR(study.reportImage()?.completePathResolved(), contentDate: nil)
        check(study.reportURL == document && text(extracted) == "V3", "without the picture the report is \(study.reportURL ?? "none"), and the SR has \(text(extracted))")
    }
    do {
        let w = World("a local report that became a package is opened before any check")
        w.browser.database = w.server
        let study = w.server.studies(uid)[0], package = addPicture("V2", study.reportURL!)
        w.reports.generateReport(of: study, sender: nil)
        check(Workspace.opened == [package] && study.reportURL == package && HorosAlertPanel.alerts.isEmpty, "\(Workspace.opened) opens, told \(HorosAlertPanel.alerts)")
        // The archive alone, which a rebuild asks for: the document moved, it was not deleted.
        study.setPrimitiveValue("REPORTS/DOE.rtf", forKey: "reportURL")
        study.archiveReportAsDICOMSR()
        let extracted = DicomDatabase.extractReportSR(study.reportImage()?.completePathResolved(), contentDate: nil)
        check(study.reportURL == package && text(extracted) == "V2", "the archive leaves \(study.reportURL ?? "none"), and \(text(extracted)) in the SR")
    }
    do {
        let w = World("a report that became a package is converted before any check")
        w.browser.database = w.server
        let study = w.server.studies(uid)[0], document = study.reportURL!, path = w.base + "/converted.pdf"
        func converted() -> String {
            do { try study.writeReportPDF(atPath: path, fromItsSR: w.reports.convertsItsSR(of: study)) } catch { return "none, \(error)" }
            return text(path)
        }
        check(converted() == "PDF of V1" && study.reportURL == document && !study.hasChanges, "a rich text report is converted to \(converted()), and the study has \(study.reportURL ?? "none")")
        let package = addPicture("V2", document)
        check(converted() == "PDF of V2" && study.reportURL == package, "a package is converted to \(converted()), and the study has \(study.reportURL ?? "none")")
        // On the client, the index says which one the other computer has: the package a former one left here is not it.
        w.browser.database = w.shared
        let copy = w.shared.folder + "/TEMP.noindex/DOE.rtf"
        save("FORMER", copy)
        _ = addPicture("FORMER", copy)
        check(w.pdf() == "PDF of V1", "a shared report that is not here is converted to \(w.pdf())")
    }
    do {
        let w = World("the file of a report is lost, and then the report is deleted")
        w.browser.database = w.server
        let study = w.server.studies(uid)[0], document = study.reportURL!
        let archived = { text(DicomDatabase.extractReportSR(study.reportImage()?.completePathResolved(), contentDate: nil)) }
        try! files.removeItem(atPath: document)
        study.archiveReportAsDICOMSR()
        check(study.reportURL == document && archived() == "V1", "the study has \(study.reportURL ?? "no report"), and its SR \(archived())")
        w.reports.openReports.watch(study)
        w.activate()
        check(study.reportURL == document && archived() == "V1", "opened, the study has \(study.reportURL ?? "no report"), and its SR \(archived())")
        let sr = study.reportImage()!.completePathResolved()!, whole = try! Data(contentsOf: URL(fileURLWithPath: sr))
        try! Data("damaged".utf8).write(to: URL(fileURLWithPath: sr))
        study.archiveReportAsDICOMSR()
        check(study.reportURL == document && text(sr) == "damaged", "with an SR that does not read, the study has \(study.reportURL ?? "no report"), and its SR \(text(sr))")
        try! whole.write(to: URL(fileURLWithPath: sr))
        study.reportURL = "/Volumes/not mounted here/DOE.rtf"
        check(study.reportURL != nil && archived() == "V1", "on a volume that is out, the study has \(study.reportURL ?? "no report"), and its SR \(archived())")
        study.reportURL = nil
        check(study.reportURL == nil && archived() == "none" && w.server.archives(uid) == 1, "deleted, the SR has \(archived())")
    }
    for checked in [false, true] {
        let w = World("a shared report becomes a package, " + (checked ? "and is sent" : "and is opened again before any check"))
        let document = w.open()
        w.activate()
        let package = addPicture("V2", document)
        if checked { w.activate() }
        check(w.open() == package && text(package) == "V2", "\(Workspace.opened.last!) opens, with \(text(Workspace.opened.last))")
        check(!files.fileExists(atPath: document), "the copy of the SR is beside the document")
        w.shared.deliver()
        check(w.server.report(uid) == "V2", "the server has \(w.server.report(uid))")
        w.update()
        check(w.open() == package && text(package) == "V2", "after an update \(Workspace.opened.last!) opens, with \(text(Workspace.opened.last))")
        GeneratedSeriesImport.refuses = true
        save("V3", package + "/TXT.rtf")
        w.leave()
        check(w.recovered == ["V3"], "left without an archive, copies \(w.recovered)")
        check(HorosAlertPanel.alerts.count == 1, "told \(HorosAlertPanel.alerts)")
    }
    do {
        let w = World("the folder of the database is gone")
        w.browser.database = w.server
        w.reports.openReports.watch(w.server.studies(uid)[0])
        try! files.moveItem(atPath: w.server.folder, toPath: w.server.folder + ".away")
        w.reports.synchronizeOpenReports()
        check(w.reports.openReports.reports.isEmpty && HorosAlertPanel.alerts.isEmpty && raised.isEmpty, "told \(HorosAlertPanel.alerts) \(raised)")
    }
}
run()
print(failed ? "FAILED" : "ok")
exit(failed ? 1 : 0)
'''

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)
for mark, code in (('SHARED', shared), ('OF_STUDY', of_study), ('HELPERS', helpers), ('FILESCOPE', filescope), ('WATCHED', watched), ('OF_REPORTS', of_reports)):
    doubles = doubles.replace('\n' + mark + '\n', '\n' + code + '\n')
with tempfile.TemporaryDirectory(prefix='horos-shared-report-') as directory:
    work = Path(directory)
    sources = {'Doubles.swift': doubles, 'Failures.swift': failures, 'ReportFileSignature.swift': read('ReportFileSignature.swift'),
               'DeferredCalls.swift': read('DeferredCalls.swift'), 'main.swift': main}
    for name, source in sources.items():
        (work / name).write_text(source, encoding='utf-8')
    compiled = subprocess.run(['xcrun', 'momc', str(root / 'Horos/Models/OsiriXDB_DataModel.xcdatamodeld'), str(work / 'Model.momd')],
                              capture_output=True, text=True, timeout=120)
    if compiled.returncode:
        sys.exit('FAIL: the data model does not compile: ' + compiled.stderr[-1000:])
    target = ['-target', 'arm64-apple-macos15.0']
    flags = [*module_flags('IsiXDatabase', work / 'modules', target), *module_flags('IsiXDICOMFile', work / 'modules', target)]
    built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', *target, *flags, *(str(work / name) for name in sources),
                            '-framework', 'AppKit', '-framework', 'CoreData', '-o', str(work / 'test')], capture_output=True, text=True, timeout=600)
    if built.returncode:
        sys.exit('FAIL: the harness does not compile\n' + '\n'.join(line for line in built.stderr.splitlines() if 'error:' in line)[:5000])
    (work / 'data/temporary').mkdir(parents=True)
    run = subprocess.run([str(work / 'test'), str(work / 'data'), str(work / 'Model.momd')], capture_output=True, text=True, timeout=120)
    if run.returncode or not run.stdout.strip().endswith('ok'):
        told = [line for line in run.stderr.splitlines() if ' Report -> ' not in line and ' New report for: ' not in line]
        sys.exit('FAIL\n' + (run.stdout[-6000:] + '\n'.join(told)[-1500:]).strip())
print('PASS: a report two people changed is not written over, and is asked of; after an update of a shared index the report open in the editor is still archived and sent, under any name the server gives it; '
      'one of a database the browser no longer shows is checked still, and only the reports of the studies deleted are forgotten; '
      'a report that leaves the database is archived first, and once more seconds after an activation; '
      'one an editor moved to a package, or back, is followed there, and converted from there; '
      'opening it again keeps what the server does not have, and the changes of a study that is gone, or that could not be archived when the database is left, are copied and told; '
      'a report not opened here is converted from its SR, and one edited here is what a medium gets')
