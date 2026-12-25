#!/usr/bin/env python3
"""Correcting a patient in the metadata window keeps the study, with its report and ROIs.

The window writes the edited files and has the index read them again. The index
files by Study Instance UID and patient, so another name, ID or birth date made
another study of the images, and the study they left was deleted: with its
report, its ROIs, its annotations, the key objects and presentation states the
list does not show, its albums, its lock and its comments, files included.

Runs, compiled from the sources over the real data model in a SQLite store and
files on the disk, what the window does with the edits (applyModifications:,
arrayOfFiles and updateDB:objects: of XMLController, MetadataEditedStudies and
XMLController+EditedFiles), the deletion of rows (proceedDelete of
StudyDeletionJob), what the list shows of a study (displaySeries of DicomStudy)
and the removal of the document of a study that is deleted. The DICOM files are
synthetic property lists: their reader, the tag editor and the indexer are
stand-ins, the last filing by Study Instance UID and patient with IsiXDatabase's
rule, as the application's does; the patient identifier is IsiXDICOMFile's.

- a study with one CT series, corrected at the study, patient and series levels,
  in name, ID or birth date, or without the ID any more: the same row has the
  new patient, the report and its document, the ROIs, the annotations, the key
  object, the key image, the album, the lock, the note and the comments; no
  question is asked, no file leaves the disk, and an index made again from the
  files has one study with all of them;
- the same with the browser on another database, for a study of several series,
  for the frames of one file, and for a study unified in the index alone;
- the same for files without a Study Instance UID, which the index files by one
  made from the patient's name: they get it written before the name changes. When
  one refuses it, no file has the new name, the person is told and the edits stay;
- the same for files without a Series Instance UID, whose series the index names
  by the patient's name: the UID the index has for it is written in all its files
  before the name changes, or a valid one made from it, and it is the same series,
  with its key images and comments, on the server of a shared database too. A
  file with a UID keeps it, and an edit that leaves the name writes none;
- at the Patient level, the studies of the patient and not all those with the
  Patient ID: without an ID the study shown alone, and with an ID others have
  too, not the studies of another name or birth date. More than one study is
  asked about before anything is written, with the patient, the number of
  studies and of files and how many studies are left out; Cancel changes
  nothing. The Image, Series and Study levels take the files they took;
- one series of several: asked before anything is written. Cancel changes
  nothing and keeps the edits for another level; OK leaves the report, the ROIs
  and the other series in the study as it was;
- another Study Instance UID, a study the index already has, and files that
  refuse the edit: the images leave and the study stays with the rest, and goes
  only when nothing is left of it;
- before a name, an ID, a birth date or a Study Instance UID is written, the
  person is told of the files the tag editor cannot write, whichever their place,
  and asked. Cancel writes in no file and the edits stay in the window; else
  the other files are corrected, and it is the same study, with its report and
  ROIs and with the files left out as they were. When none can be written the
  person is only told. Other edits go to the files that take them, and a file
  that is gone from the disk stops nothing. A file whose character set cannot
  write the new name is one of those that cannot be written;
- the accounts of the web portal that were given the study are told of its new
  patient, once, when the index has it: on the server for a shared database;
- a file of the study that cannot take the patient is told of; a save that
  fails deletes nothing;
- in a shared database, whose server is a second index with files of its own and
  the real answer to the request (PATNT of O2DatabaseConnection,
  SharedPatientCorrection), a correction leaves one study on the server, the one
  it was, with its report and ROIs, when an answer is lost and the edits are
  applied again too, or when an image refuses the edit on this computer. The
  images that were not downloaded are edited with the others. A file that cannot
  be downloaded, a server that does not know the request and one that has the
  study already leave every file and the server as they were, and the edits in
  the window;
- there too, an update that replaces the index while the edits wait, or while the
  person is asked, does not lose them: the image is found again, the editing can
  be turned on and the edits reach the server. When the study is gone, or only a
  copy of another patient with its identifiers is left, nothing is written, the
  person is told and the edits stay;
- there too, one series given another patient or another Study Instance UID, or
  all the images another UID, are on the server in the other study alone: not in
  the study they left, which keeps its report, ROIs and other series, nor in an
  index made again from the files. They leave (RMIMG, SharedReplacedImages) once
  the server has the edited files: when these do not arrive, the originals stay
  until they do. An answer that is lost is asked for again, an image no other
  study has stays whatever the client says, as does one of another series with
  the SOP Instance UID of one that left, and with a server that does not know
  the request nothing is written and the person is told;
- there too, images given another Series or SOP Instance UID are on the server
  once, with the new one, under the same conditions; files that the edit gave one
  SOP Instance UID to all are one image there, and take the place of none;
- the viewers of the images that leave, on the computer that shares the database,
  close first and save their ROIs in the study, outside the queue of the index;
  the others stay, and while one of them asks about its ROIs the images do too;
- the accession number, the description, the Study ID, the sex and the referring
  physician of a whole study are corrected in the app's own reports too, which
  the list does not show, on this computer and on the server of a shared
  database; an edit of a series or of an image, or of one series of several,
  leaves them alone, and a report that cannot take the edits is told of. Those
  sent to the server have the patient of the images, and make no other study;
- an edit of anything else, or of the case or the accents of a name, asks
  nothing and moves nothing.

`<git revision>` as an optional argument takes the sources of that revision,
the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from importlib import util
from pathlib import Path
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
        return (root / path).read_text(encoding='utf-8') if (root / path).exists() else ''
    shown = subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True)
    return shown.stdout.decode('utf-8') if shown.returncode == 0 else ''


def member(source, signature):
    """A declaration of Swift, from the line of `signature` through its closing brace; '' without one."""
    if signature not in source:
        return ''
    at = source.rindex('\n', 0, source.index(signature)) + 1
    code = indicator.swift_code(source)
    # Past the parameters, whose default values may have braces of their own.
    depth, index = 0, code.index('(', at)
    while True:
        depth += {'(': 1, ')': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            break
    depth, index = 0, code.index('{', index)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


window, study, deletion = read('XMLController.swift'), read('DicomStudy.swift'), read('StudyDeletionJob.swift')
remote, publisher = read('RemoteDicomDatabase.swift'), read('BonjourPublisher.swift')
remote_members = ''.join(member(remote, signature) for signature in (
    'func hasFiles(of images', 'func downloadFiles(of images', 'func correctPatient(', 'func replace(_ image', 'func removeReplacedImages(_ replaced',
    'func removeReplacedImages(filed', 'private func answer(to request'))
connection_members = ''.join(member(publisher, f'private func {command}(').replace('private func', 'func', 1) for command in ('PATNT', 'RMIMG'))
window_members = ''.join(member(window, signature) for signature in (
    'func arrayOfFiles() -> NSArray?', 'private func editedDatabase(', 'private func findImage(', 'func updateDB(_ files: NSArray?',
    'private func isImageWritable() -> Bool {', 'func switchEditing(', 'func applyModifications('))
window_members += member(window, '@objc private func indexReplaced(').replace('private ', '')
if '#selector(indexReplaced(_:)), name: .OsirixDicomDatabaseDidChangeContext, object: nil)' not in window:
    sys.exit('FAIL: the metadata window no longer hears that a shared database opened a new index')
window_helpers = ''.join(member(window, f'private func {name}(') for name in ('arrayWithObject', 'arrayWithObjects', 'addObject'))
study_members = member(study, 'containingOnlyPixels pixels: Bool) -> Bool {') + member(study, 'public override func validateForDelete() throws')
study_helpers = member(study, 'func dicomStudyEqual(') + member(study, 'func dicomStudyHasPrefix(')
deletion_members = member(deletion, 'private func described(') + '@MainActor final class StudyDeletionJob {\n' \
    '    unowned let browser: BrowserController\n    let preferences = Preferences()\n' \
    '    init(browser: BrowserController) { self.browser = browser }\n' + member(deletion, 'func proceedDelete(') \
    + '\n' + member(deletion, 'nonisolated static func leftover(of study: DicomStudy)') + '}\n'

DOUBLES = r'''
import AppKit
import CoreData
import IsiXDICOMFile
import IsiXDICOMNetwork
import IsiXDatabase
import IsiXImaging
import IsiXPreferences
import Synchronization

// MARK: The files

/// A synthetic DICOM file, a property list: "study", "sop", "series" (its UID,
/// number and name; without the UID in a file that has none), "class", "frames", and "patient", "id" and "birth", absent
/// when the file does not have them.
enum File {
    static func read(_ path: String?) -> [String: Any]? { path.flatMap { NSDictionary(contentsOfFile: $0) as? [String: Any] } }
    static func write(_ values: [String: Any], _ path: String) -> Bool { (values as NSDictionary).write(toFile: path, atomically: true) }
}

final class DicomFile {
    private let elements: NSMutableDictionary
    init?(_ path: String!, dicomOnly: Bool) {
        guard let file = File.read(path) else { return nil }
        let name = file["patient"] as? String ?? "No name"
        // As the application derives one, for a file without a Study Instance UID.
        let derived = "1.2.276.0.7230010.3.1.2." + name.utf8.map(String.init).joined()
        elements = ["studyID": file["study"] ?? derived, "patientName": name, "description": file["description"] ?? "",
                    "SOPUID": file["sop"]!]
        // The series: grouped by number and UID, or name, and a UID derived from that when the file has none.
        let series = (file["series"] as! String).components(separatedBy: "|")
        let key = String(format: "%8.8d %@", Int32(series[1])!, series[0].isEmpty ? name : series[0])
        elements["seriesNumber"] = NSNumber(value: Int(series[1])!); elements["seriesID"] = key
        elements["seriesDICOMUID"] = series[0].isEmpty ? DerivedUID.seriesUID(forKey: "\(elements["studyID"]!)|\(key)") : series[0]
        if file["study"] == nil { elements["studyIDIsDerived"] = true }
        if let id = file["id"] { elements["patientID"] = id }
        if let birth = file["birth"] as? String, let date = DICOMCalendarDate.date(with: birth, calendarFormat: "%Y%m%d") { elements["patientBirthDate"] = date }
        elements["patientUID"] = DicomFile.patientUID(elements)
    }
    func dicomElements() -> NSMutableDictionary! { elements }
    static func patientUID(_ source: Any!) -> String! {
        let record = source as! NSObject
        let date = (record.value(forKey: "patientBirthDate") as? NSDate).flatMap { DICOMCalendarDate.string(from: $0, calendarFormat: "%Y%m%d") }
        return PatientUIDRule.uid(name: record.value(forKey: "patientName") as? NSString, patientID: record.value(forKey: "patientID"), birthDate: date,
                                  settings: ImportSettings())
    }
}
struct ParsedDICOMFiles {
    func holds(_ index: Int) -> Bool { true }
    mutating func parse(_ paths: NSArray?, from start: Int, to end: Int) {}
    mutating func take(_ index: Int) -> DicomFile? { nil }
}

/// The tag editor: writes each file it can and says whether it wrote them all.
extension XMLController {
    /// Files that refuse every edit, by name or by path, and those whose character set takes no text.
    nonisolated(unsafe) static var refusing: Set<String> = [], withoutText: Set<String> = []
    /// Files of a class the editor does not take, by path: it can say so before any is written.
    nonisolated(unsafe) static var unsupported: Set<String> = []
    nonisolated static func characterSetToDeclare(forValues values: [Any]!, inDicomFile path: String!, refused: UnsafeMutablePointer<ObjCBool>?) -> String? {
        if withoutText.contains((path as NSString).lastPathComponent), !values.isEmpty { refused?.pointee = true }
        return nil
    }
    nonisolated static func characterSetToDeclare(forValues values: [Any], inDicomFile path: String, refused: inout ObjCBool, reason: inout String?) -> String? {
        reason = "the character set does not take it"
        return characterSetToDeclare(forValues: values, inDicomFile: path, refused: &refused)
    }
    nonisolated static func modifyDicom(_ edits: [Any]?, dicomFiles: [Any]?, declaresCharacterSet: Bool, reasons: AutoreleasingUnsafeMutablePointer<NSArray?>?) -> Bool {
        modifyDicom(edits, dicomFiles: dicomFiles, reasons: reasons)
    }
    @discardableResult nonisolated static func modifyDicom(_ edits: [Any]!, dicomFiles: [Any]!) -> Bool { modifyDicom(edits, dicomFiles: dicomFiles, reasons: nil) }
    nonisolated static func modifyDicom(_ edits: [Any]!, dicomFiles: [Any]!, reasons: AutoreleasingUnsafeMutablePointer<NSArray?>?) -> Bool {
        let keys = ["0020,000d": "study", "0010,0010": "patient", "0010,0020": "id", "0010,0030": "birth", "0008,103e": "description",
                    "0008,0050": "accession", "0008,0090": "referring", "0008,1030": "study description", "0010,0040": "sex", "0020,0010": "study number",
                    "0020,000e": "series", "0008,0018": "sop"]
        var all = true
        for case let path as String in dicomFiles {
            guard var values = File.read(path), refusing.isDisjoint(with: [path, (path as NSString).lastPathComponent]), !unsupported.contains(path) else { all = false; continue }
            for case let edit as [Any] in edits {
                let key: String
                if let tag = edit[0] as? DICOMTagPath { key = String(format: "%04x,%04x", tag.group, tag.element) }
                else { let tag = edit[0] as! DICOMAttributeTag; key = String(format: "%04x,%04x", tag.group, tag.element) }
                values[keys[key]!] = edit.count > 1 ? edit[1] : nil
                // The UID alone: the number and the name are other elements.
                if key == "0020,000e", let former = File.read(path)?["series"] as? String {
                    values["series"] = ([edit.count > 1 ? edit[1] as! String : ""] + former.components(separatedBy: "|").dropFirst()).joined(separator: "|")
                }
            }
            all = File.write(values, path) && all
        }
        return all
    }
}

enum IsiXDCMTKTagEditor {
    static func refusals(ofFiles paths: [String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: paths.filter(XMLController.unsupported.contains).map { ($0, ($0 as NSString).lastPathComponent + ": cannot be written again") })
    }
}

// MARK: The index

struct Preferences {
    func set<Value>(_ value: Value, for key: PreferenceKey<Value>) {}
    subscript(_ key: PreferenceKey<Bool>) -> Bool { key.name == DatabasePreferences.allowsDICOMEditing.name }
}
@MainActor struct BrowserDatabaseSource {
    init(processGraph: ProcessGraph) {}
    static var process: BrowserDatabaseSource { BrowserDatabaseSource(processGraph: ProcessGraph()) }
    func database(of object: NSManagedObject?) -> DicomDatabase? { (object?.managedObjectContext as? SavingContext)?.database }
}

/// The actions the real context keeps for the save under way, and runs once it succeeded.
final class SavingContext: NSManagedObjectContext, @unchecked Sendable {
    weak var database: DicomDatabase?
    private var actions: [() -> Void] = []
    @objc(performAfterSuccessfulSave:) func perform(afterSuccessfulSave action: (() -> Void)!) { actions.append(action) }
    override func save() throws {
        actions = []
        try super.save()
        actions.forEach { $0() }
        actions = []
    }
}
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ block: () -> Void) { block() }

class DicomDatabase: NSObject, @unchecked Sendable {
    let baseDirPath: String!
    var managedObjectContext: NSManagedObjectContext!
    var mainDatabase: Any? { nil }
    required init(_ folder: String, _ context: SavingContext) {
        baseDirPath = folder; managedObjectContext = context
        super.init()
        context.database = self
    }
    var dataBaseDirPath: String! { baseDirPath + "/DATABASE" }
    func isMainDatabase() -> Bool { true }
    func dataDirPath() -> String! { dataBaseDirPath }
    func isLocal() -> Bool { true }
    let databaseWriterGate = DatabaseWriterGate()
    var timeOfLastModification: TimeInterval = 0
    func save(_ error: NSErrorPointer) -> Bool { (try? managedObjectContext.save()) != nil }
    func objects(withIDs ids: [Any]!) -> [Any]! { (ids ?? []).compactMap { try? managedObjectContext.existingObject(with: $0 as! NSManagedObjectID) } }
}

/// The copy of the index of `server`, and of its files those that were downloaded.
final class RemoteDicomDatabase: DicomDatabase, @unchecked Sendable {
    var server: DicomDatabase!
    /// A server that does not know the request, and one whose answer does not arrive.
    var isOld = false, losesAnswer = false
    /// Files that wait for the server to be there, when it is not.
    var isAway = false, waiting: [String] = []
    let replacedImages = SharedDatabaseReplacedImagesStore.opened(in: nil, waiting: [])
    override func isLocal() -> Bool { false }
    func localPath(for image: DicomImage?) -> String? { image?.completePath() }
    private func serverPath(of image: DicomImage) -> String? { image.path() }
    private func download(_ remotePaths: [Any]?, to localPaths: [Any]?) throws -> Bool {
        zip(remotePaths as! [String], localPaths as! [String]).allSatisfy { name, path in
            (try? FileManager.default.copyItem(atPath: server.dataBaseDirPath + "/" + name, toPath: path)) != nil
        }
    }
    private func sendRequest(_ request: NSData?, urgent: Bool) throws -> NSData? {
        var parser = SharedDatabaseRequestParser()
        let (event, _) = (request! as Data).withUnsafeBytes { parser.next($0) { .init(isPasswordProtected: false, password: nil) } }
        let connection = O2DatabaseConnection(server)
        switch event {
        case _ where isOld: return nil
        case .complete(.patientCorrection(let correction)): try connection.PATNT(correction)
        case .complete(.replacedImages(let replaced)):
            try connection.RMIMG(replaced)
            // Whether it can is answered; what is lost is the answer to the request.
            if replaced.images.isEmpty { return connection.answer as NSData }
        default: return nil
        }
        return losesAnswer || connection.answer.isEmpty ? nil : connection.answer as NSData
    }
REMOTE_MEMBERS
}
final class O2DatabaseConnection {
    private let database: DicomDatabase
    var answer = Data()
    init(_ database: DicomDatabase) { self.database = database }
    private func _requestIndexDatabase() throws -> DicomDatabase { database }
    /// Whether a request is in the queue of the index's context.
    nonisolated(unsafe) static var isInQueue = false
    private func _onRequestDatabaseQueue(_ body: () throws -> Void) rethrows {
        Self.isInQueue = true; defer { Self.isInQueue = false }
        try body()
    }
    private func writeData(_ data: Data?) { answer.append(data ?? Data()) }
    private func _refreshBrowser() {}
CONNECTION_MEMBERS
}
enum SharedDatabaseClientFailure { static func exception(for error: Error) -> NSException { NSException(name: .genericException, reason: "\(error)") } }
enum LogText { static func log(_ exception: NSException, stack: Bool, in function: String) { print("raised: \(exception)") } }

@objc(DicomAlbum) final class DicomAlbum: NSManagedObject {
    @NSManaged var name: String!
    @NSManaged var smartAlbum: NSNumber!
    @objc(addStudiesObject:) @NSManaged func addStudiesObject(_ study: DicomStudy!)
}
@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var pathString: String!
    /// The SOP Instance UID.
    @NSManaged var comment4: String!
    @NSManaged var compressedSopInstanceUID: Data!
    func sopInstanceUID() -> String! { comment4 }
    static func sopInstanceUIDEncode(_ uid: String!) -> Data! { Data(uid.utf8) }
    @NSManaged var frameID: NSNumber!
    @NSManaged var storedInDatabaseFolder: NSNumber!
    @NSManaged var storedIsKeyImage: NSNumber!
    @NSManaged var series: DicomSeries!
    @objc var inDatabaseFolder: NSNumber! { get { storedInDatabaseFolder } set { storedInDatabaseFolder = newValue } }
    @objc func completePath() -> String! { (managedObjectContext as! SavingContext).database!.dataBaseDirPath + "/" + pathString }
    @objc func completePathResolved() -> String! { completePath() }
    func path() -> String! { pathString }
    func width() -> NSNumber! { 512 }
    func height() -> NSNumber! { 512 }
    var numberOfFrames: NSNumber! { nil }
    /// The queue of files to delete, at once.
    override func validateForDelete() throws {
        try super.validateForDelete()
        guard inDatabaseFolder?.boolValue ?? false else { return }
        let path = completePath()!
        (managedObjectContext as! SavingContext).perform(afterSuccessfulSave: { try? FileManager.default.removeItem(atPath: path) })
    }
}
@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var id: NSNumber!
    @NSManaged var name: String!
    @NSManaged var seriesInstanceUID: String!
    @NSManaged var seriesDICOMUID: String!
    @NSManaged var seriesSOPClassUID: String!
    @NSManaged var numberOfImages: NSNumber!
    @NSManaged var thumbnail: Data!
    @NSManaged var study: DicomStudy!
    /// Without those deleted in the context, as the application's.
    @objc var images: Set<AnyHashable>! {
        willAccessValue(forKey: "images"); defer { didAccessValue(forKey: "images") }
        return ((primitiveValue(forKey: "images") as? NSSet)?.allObjects as? [DicomImage]).map { Set($0.filter { !$0.isDeleted }) }
    }
}
/// The identities the accounts of the web portal are told of, whose links are in test-web-portal-links-follow-studies.py.
enum PortalLinkFollowing {
    static let followed = Mutex<[String]>([])
    static func follow(_ changes: [StudyIdentityChange], savedIn context: NSManagedObjectContext?) {
        let lines = changes.map { "\($0.former.studyUID) \($0.former.patientUID) -> \($0.current.studyUID) \($0.current.patientUID)" + (context?.hasChanges == false ? "" : ", not saved") }
        followed.withLock { $0 += lines }
    }
}
extension StudyIdentity { init?(of study: DicomStudy) { self.init(studyUID: study.studyInstanceUID, patientUID: study.patientUID) } }
@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var studyInstanceUID: String!
    @NSManaged var name: String!
    @NSManaged var patientID: String!
    @NSManaged var patientUID: String!
    @NSManaged var dateOfBirth: Date!
    @NSManaged var hasDICOM: NSNumber!
    @NSManaged var modality: String!
    @NSManaged var numberOfImages: NSNumber!
    @NSManaged var lockedStudy: NSNumber!
    @NSManaged var stateText: NSNumber!
    @NSManaged var note: String!
    @NSManaged var comment: String!
    @NSManaged var comment2: String!
    @NSManaged var comment3: String!
    @NSManaged var comment4: String!
    @NSManaged var albums: NSSet!
    @objc var series: NSSet! {
        willAccessValue(forKey: "series"); defer { didAccessValue(forKey: "series") }
        return (primitiveValue(forKey: "series") as? NSSet)?.filtered(using: NSPredicate { series, _ in !(series as! NSManagedObject).isDeleted }) as NSSet?
    }
    var reportURL: String! {
        willAccessValue(forKey: "reportURL"); defer { didAccessValue(forKey: "reportURL") }
        return (primitiveValue(forKey: "reportURL") as? String).map { (managedObjectContext as! SavingContext).database!.baseDirPath + "/" + $0 }
    }
    func imageSeries() -> NSArray! {
        NSArray(array: allSeries.filter { DicomStudy.displaySeries(withSOPClassUID: $0.seriesSOPClassUID, andSeriesDescription: $0.name, containingOnlyPixels: false) })
    }
    func modalities() -> String! { "CT" }
    @discardableResult func noFiles() -> NSNumber! { numberOfImages }
    func reportImage() -> DicomImage! { allSeries.first { $0.name == "OsiriX Report SR" }?.images.first as? DicomImage }
    var allSeries: [DicomSeries] { (series?.allObjects as? [DicomSeries] ?? []).sorted { $0.id.intValue < $1.id.intValue } }
    var allImages: [DicomImage] { allSeries.flatMap { ($0.images as! Set<DicomImage>).sorted { ($0.pathString, $0.frameID.intValue) < ($1.pathString, $1.frameID.intValue) } } }
STUDY_MEMBERS
}
STUDY_HELPERS

enum ReportArchiveIndexing { static func indexing(_ path: String?, _ body: () -> Void) { body() } }
enum DCMPix { static func purgeCachedDictionaries() {} }

/// The indexer: a file goes to the study with its Study Instance UID and its
/// patient, made when there is none, to the series with its Series Instance UID
/// and to the rows with its SOP Instance UID, one for each frame. Reading a
/// known file again writes the patient of the study.
enum Ingest { case modify, rebuild }
@MainActor struct DatabaseIngest {
    static let process = DatabaseIngest()
    static var failsToSave = false
    /// The files each call was given, by name.
    static var asked: [[String]] = []
    @discardableResult func index(_ paths: [Any]?, preset: Ingest, in database: DicomDatabase) -> [Any]? {
        Self.asked.append((paths as! [String]).map { ($0 as NSString).lastPathComponent }.sorted())
        let context = database.managedObjectContext!
        var images: [DicomImage] = []
        for path in paths as! [String] {
            guard let file = File.read(path), let elements = DicomFile(path, dicomOnly: true)?.dicomElements() else { continue }
            let patientUID = elements["patientUID"] as! String
            let request = NSFetchRequest<DicomStudy>(entityName: "Study")
            request.predicate = NSPredicate(format: "studyInstanceUID == %@", elements["studyID"] as! String)
            let study = try! context.fetch(request).first { ImportMatching.isSamePatient(file: patientUID, study: $0.patientUID) }
                ?? NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
            if preset == .modify || study.objectID.isTemporaryID {
                study.studyInstanceUID = elements["studyID"] as? String; study.name = elements["patientName"] as? String
                study.patientID = elements["patientID"] as? String; study.dateOfBirth = elements["patientBirthDate"] as? Date
                study.patientUID = patientUID; study.hasDICOM = true
            }
            let key = (file["series"] as! String).components(separatedBy: "|")
            let seriesKey = elements["seriesID"] as! String
            let series = study.allSeries.first { $0.seriesInstanceUID == seriesKey } ?? {
                let made = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context) as! DicomSeries
                made.seriesInstanceUID = seriesKey; made.seriesDICOMUID = elements["seriesDICOMUID"] as? String; made.id = NSNumber(value: Int(key[1])!); made.name = key[2]
                made.seriesSOPClassUID = file["class"] as? String; made.study = study
                return made
            }()
            if preset == .modify { series.seriesDICOMUID = elements["seriesDICOMUID"] as? String }
            for frame in 0..<(file["frames"] as! Int) {
                let image = (series.images as! Set<DicomImage>).first { $0.comment4 == file["sop"] as? String && $0.frameID.intValue == frame }
                    ?? NSEntityDescription.insertNewObject(forEntityName: "Image", into: context) as! DicomImage
                // A new file for a row the index has takes the place of its file.
                if let former = image.pathString, former != (path as NSString).lastPathComponent, database.isLocal() {
                    try? FileManager.default.removeItem(atPath: database.dataBaseDirPath + "/" + former)
                }
                image.comment4 = file["sop"] as? String; image.compressedSopInstanceUID = DicomImage.sopInstanceUIDEncode(image.comment4); image.frameID = NSNumber(value: frame)
                image.pathString = (path as NSString).lastPathComponent; image.inDatabaseFolder = true; image.series = series
                images.append(image)
            }
        }
        if Self.failsToSave { context.rollback(); return nil }
        try! context.save()
        // What a shared database adds goes to its server, under names of its own there.
        if let remote = database as? RemoteDicomDatabase {
            remote.waiting = (paths as! [String]).filter(FileManager.default.fileExists(atPath:))
            if !remote.isAway { upload(from: remote) }
        }
        return images.map(\.objectID)
    }
    /// What the background upload does once the server filed the files.
    func upload(from remote: RemoteDicomDatabase) {
        let sent = remote.waiting.map { path in
            let name = remote.server.dataBaseDirPath + "/sent-\(UUID().uuidString).dcm"
            try! FileManager.default.copyItem(atPath: path, toPath: name)
            return name
        }
        index(sent, preset: .modify, in: remote.server)
        remote.removeReplacedImages(filed: remote.waiting)
        remote.waiting = []
    }
}

func NSLog(_ format: StaticString, _ arguments: (any CVarArg)?...) {}

// MARK: Exceptions, which nothing here raises

enum HorosObjCException {
    @discardableResult static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    @discardableResult static func logged(_ function: String, stack: Bool = false, _ body: () -> Void) -> Bool { body(); return false }
}
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) { print("raised: \(exception)") }
enum BrowserObjC {
    static func log(_ exception: NSException, stack: Bool, _ function: String) { print("raised: \(exception)") }
    static func logStackTrace(_ text: String) {}
}

// MARK: The windows

let HorosAlertDefaultResponse = 1, HorosAlertAlternateResponse = 0
@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1
    static var answers: [Int] = [], questions: [String] = [], errors: [String] = []
    /// What the disk held when each question was asked.
    static var whenAsked: () -> Void = {}
    static func runInformational(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        questions.append(message); whenAsked()
        return answers.isEmpty ? 1 : answers.removeFirst()
    }
    @discardableResult static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        errors.append(message)
        return 1
    }
}
@MainActor final class HarnessWindow {
    var isVisible = true, closes: () -> Void = {}
    func close() { isVisible = false; closes() }
}
@MainActor final class ViewerController {
    static var displayed: [ViewerController] = []
    var window: HarnessWindow? = HarnessWindow()
    /// The images of each point in time.
    var images: [[DicomImage]] = [], isClosing = false
    func fileList() -> NSMutableArray! { nil }
    func fileList(_ time: Int) -> NSMutableArray! { NSMutableArray(array: images[time]) }
    func maxMovieIndex() -> Int16 { Int16(images.count) }
    func windowWillClose() -> Bool { isClosing }
    func buildMatrixPreview() {}
    static func get2DViewers() -> NSMutableArray! { NSMutableArray(array: displayed) }
    /// As the application's: not one that is closing.
    static func getDisplayed2DViewers() -> NSMutableArray! { NSMutableArray(array: displayed.filter { !$0.isClosing }) }
}
func onMainRunLoopSync<Value: Sendable>(_ body: @escaping @MainActor @Sendable () -> Value) -> Value { MainActor.assumeIsolated(body) }
@MainActor final class WaitRendering { init?(_ text: String) {}; func showWindow(_ sender: Any?) {}; func close() {} }
func rowValue(_ item: Any?, _ key: String) -> Any? { (item as? NSObject)?.value(forKey: key) }
enum ExcludedSeries { static func forget(study: String, database: String) {} }
@MainActor final class OpenReports { func forget(rows: Set<NSManagedObjectID>) {} }
@MainActor final class PatientHistory { func search(_ study: Any?) {}; func studiesEdited() {} }
@MainActor final class BrowserController {
    var horos_databaseIvar: DicomDatabase?
    var database: DicomDatabase? { horos_databaseIvar }
    let horos_reportFilesToCheck: OpenReports? = OpenReports()
    var comparativePatientUID: String?
    var horos_previousItem: Any?
    let patientHistory = PatientHistory()
    lazy var deletion = StudyDeletionJob(browser: self)
    func proceedDelete(_ rows: [Any]!) { deletion.proceedDelete(rows, tree: nil) }
    func childrenArray(_ item: Any?) -> [Any]? {
        if let series = item as? DicomSeries { return (series.images as! Set<DicomImage>).sorted { $0.frameID.intValue < $1.frameID.intValue } }
        return (item as? DicomStudy)?.imageSeries() as? [Any]
    }
    func outlineViewRefresh() {}
    func refreshAlbums() {}
    func studyOfRow(_ item: Any?) -> Any? { item }
    func selectedOutlineItem() -> Any? { nil }
    func comparativeSearchObject(_ item: Any?) -> Any? { item }
}
@MainActor struct BrowserWindow { let browser: BrowserController }
@MainActor final class ProcessGraph { var browserWindow: BrowserWindow? }

extension NSMutableArray {
    func removeDuplicatedStrings() { let all = NSOrderedSet(array: self as! [Any]).array; removeAllObjects(); addObjects(from: all) }
}
DELETION
WINDOW_HELPERS
/// The person has seen the warning of the editing.
@MainActor var showWarning = false
@MainActor final class XMLController: NSObject {
    var _imObj: DicomImage?
    var shownImage: MetadataWindowImage?, indexesReplaced = 0, isImageGone = false, srcFile: String?
    let isDICOM = true
    var _editingActivated = false
    var editingActivated: Bool { _editingActivated }
    let processGraph: ProcessGraph? = ProcessGraph()
    let browser: BrowserController?
    let window: HarnessWindow? = HarnessWindow()
    let preferences = Preferences()
    var editingLevel: Int32
    var dontClose = false
    var modificationsToApplyArray: NSMutableArray?, modifiedFields: NSMutableArray?, modifiedValues: NSMutableArray?
    init(_ image: DicomImage, level: Int32, browser: BrowserController) {
        _imObj = image; editingLevel = level; self.browser = browser
        super.init()
        shownImage = MetadataWindowImage(image, in: editedDatabase(nil))
    }
    func multiValuedElementEdits() -> [String: (path: String, value: String)?] { [:] }
    func reload(_ sender: Any?) {}
WINDOW_MEMBERS
}
'''

DRIVER = r'''
import AppKit
import CoreData
import IsiXDICOMFile
import IsiXDICOMNetwork
import IsiXDatabase

var failed = false
var scenario = ""
func describe(_ file: [String: Any]) -> [String] { file.map { "\($0.key)=\($0.value)" }.sorted() }
@MainActor func check(_ value: Bool, _ what: @autoclosure () -> String) {
    if !value { print("failed: \(scenario): \(what())"); failed = true }
}
let model = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))!
let files = FileManager.default
let ct = "1.2.840.10008.5.1.4.1.1.2", sr = "1.2.840.10008.5.1.4.1.1.88.11", keyObject = "1.2.840.10008.5.1.4.1.1.88.59"
let presentation = "1.2.840.10008.5.1.4.1.1.11.1"
/// What a study keeps besides its images, none of which the list shows.
let documents = [("5002", "OsiriX ROI SR", sr), ("5003", "OsiriX Report SR", sr), ("5004", "OsiriX Annotations SR", sr), ("5006", "OsiriX WindowsState SR", sr),
                 ("90", "Key objects", keyObject), ("91", "Presentation", presentation)]
let nameTag = "(0010,0010)", idTag = "(0010,0020)", birthTag = "(0010,0030)", uidTag = "(0020,000D)", seriesTag = "(0020,000E)", instanceTag = "(0008,0018)", descriptionTag = "(0008,103E)"
let imageLevel: Int32 = 0, seriesLevel: Int32 = 1, studyLevel: Int32 = 2, patientLevel: Int32 = 3

@MainActor func open(_ base: String, _ name: String) -> DicomDatabase { open(base, name, as: DicomDatabase.self) }
@MainActor func open<Database: DicomDatabase>(_ base: String, _ name: String, as type: Database.Type) -> Database {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: base + "/" + name))
    let context = SavingContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    return type.init(base, context)
}

@MainActor final class World {
    let base: String, database: DicomDatabase, browser = BrowserController()
    var context: NSManagedObjectContext { database.managedObjectContext }
    private var number = 0
    /// The database a client has of the one `server` shares: its index, and no file.
    init(_ name: String, clientOf server: World) {
        scenario = name
        base = server.base + " - client"
        for folder in ["REPORTS", "DATABASE"] { try! files.createDirectory(atPath: base + "/" + folder, withIntermediateDirectories: true) }
        for suffix in ["", "-wal", "-shm"] { try? files.copyItem(atPath: server.base + "/Database.sql" + suffix, toPath: base + "/Database.sql" + suffix) }
        let copy = open(base, "Database.sql", as: RemoteDicomDatabase.self)
        copy.server = server.database
        database = copy
        browser.horos_databaseIvar = database
    }
    init(_ name: String) {
        scenario = name
        base = CommandLine.arguments[1] + "/" + name.replacingOccurrences(of: "/", with: "-")
        for folder in ["REPORTS", "DATABASE"] { try! files.createDirectory(atPath: base + "/" + folder, withIntermediateDirectories: true) }
        database = open(base, "Database.sql")
        browser.horos_databaseIvar = database
        HorosAlertPanel.answers = []; HorosAlertPanel.questions = []; HorosAlertPanel.errors = []; HorosAlertPanel.whenAsked = {}
        ViewerController.displayed = []; XMLController.refusing = []; XMLController.withoutText = []; XMLController.unsupported = []; DatabaseIngest.failsToSave = false; DatabaseIngest.asked = []
    }
    func file(_ uid: String, series: String, class sopClass: String, frames: Int = 1, patient: String, id: String?, birth: String) -> String {
        number += 1
        let path = database.dataBaseDirPath + "/\(number).dcm"
        var values: [String: Any] = ["study": uid, "sop": "\(uid).9.\(number)", "series": series, "class": sopClass, "frames": frames, "patient": patient, "birth": birth]
        values["id"] = id
        _ = File.write(values, path)
        return path
    }
    /// A study of CT series of so many files each, annotated, reported and in an album, with what it keeps besides.
    @discardableResult func study(_ uid: String = "1.2.1", series: [Int] = [2], frames: Int = 1, patient: String = "SILVA^MARIA", id: String? = "42", birth: String = "19700101",
                                  bare: Bool = false) -> DicomStudy {
        var paths = series.enumerated().flatMap { index, count in
            (0..<count).map { _ in file(uid, series: "\(uid).\(index + 1)|\(index + 1)|CT", class: ct, frames: frames, patient: patient, id: id, birth: birth) }
        }
        if !bare { paths += documents.map { file(uid, series: "\(uid).\($0.0)|\($0.0)|\($0.1)", class: $0.2, patient: patient, id: id, birth: birth) } }
        DatabaseIngest.process.index(paths, preset: .rebuild, in: database)
        let study = studies.first { $0.studyInstanceUID == uid }!
        guard !bare else { return study }
        try! "THE REPORT".write(toFile: base + "/REPORTS/\(uid).rtf", atomically: true, encoding: .utf8)
        study.setPrimitiveValue("REPORTS/\(uid).rtf", forKey: "reportURL")
        study.lockedStudy = true; study.stateText = 3; study.note = "call back"
        study.comment = "one"; study.comment2 = "two"; study.comment3 = "three"; study.comment4 = "four"
        study.allImages[0].storedIsKeyImage = true
        let album = NSEntityDescription.insertNewObject(forEntityName: "Album", into: context) as! DicomAlbum
        album.name = "Teaching"; album.smartAlbum = false
        album.addStudiesObject(study)
        try! context.save()
        return study
    }
    var studies: [DicomStudy] { try! context.fetch(NSFetchRequest<DicomStudy>(entityName: "Study")).sorted { $0.name < $1.name } }
    /// The window of an image, with edits that wait to be applied.
    func window(_ image: DicomImage, _ level: Int32, _ edits: [(String, String?)]) -> XMLController {
        let window = XMLController(image, level: level, browser: browser)
        window.modificationsToApplyArray = ["-i"]
        window.modifiedFields = NSMutableArray(array: edits.map(\.0))
        window.modifiedValues = NSMutableArray(array: edits.map { $0.1 ?? NSNull() as Any })
        return window
    }
    /// The edits applied in the window of an image; nil removes the element. The controller of the window.
    @discardableResult func edit(_ image: DicomImage, _ level: Int32, _ edits: [(String, String?)], answers: [Int] = []) -> XMLController {
        let window = window(image, level, edits)
        HorosAlertPanel.answers = answers
        DatabaseIngest.asked = []
        window.applyModifications(nil)
        // What the store has; the window of edits given up goes on with its image.
        if window.modifiedFields!.count == 0 { context.reset() }
        return window
    }
    var onDisk: [String] { try! ["REPORTS", "DATABASE"].flatMap { folder in try files.contentsOfDirectory(atPath: base + "/" + folder).map { folder + "/" + $0 } }.sorted() }
    /// The index and every file.
    var state: [String] {
        let rows = studies.flatMap { study in [describe(study)] + study.allImages.map { "\(study.studyInstanceUID!) \(study.name!) \($0.series.name!) \($0.pathString!) \($0.frameID!)" } }
        let contents = onDisk.map { path in "\(path) \(describe(File.read(base + "/" + path)))" }
        return (rows + contents).sorted()
    }
    private func describe(_ file: [String: Any]?) -> String { file.map { $0.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ") } ?? "document" }
    private func describe(_ study: DicomStudy) -> String {
        "\(study.studyInstanceUID!) \(study.name!) \(study.patientID ?? "-") \(study.patientUID!) \(kept(study))"
    }
    /// What is of the study and not of its images.
    func kept(_ study: DicomStudy) -> String {
        let report = study.reportURL.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? "no report"
        let albums = (study.albums.allObjects as! [DicomAlbum]).map(\.name!).sorted()
        return "\(report) \(study.lockedStudy?.boolValue ?? false) \(study.stateText ?? 0) \(study.note ?? "-") \(study.comment ?? "-") \(study.comment2 ?? "-") "
            + "\(study.comment3 ?? "-") \(study.comment4 ?? "-") \(albums) key \(study.allImages.filter { $0.storedIsKeyImage?.boolValue ?? false }.count) "
            + "documents \(study.allSeries.count - (study.imageSeries().count))"
    }
    /// The studies of an index made again from the files, each with how many images and documents it has.
    var rebuilt: [String] {
        let again = open(base, "Again-\(UUID().uuidString).sql")
        DatabaseIngest.failsToSave = false
        DatabaseIngest.process.index(try! files.contentsOfDirectory(atPath: database.dataBaseDirPath).sorted().map { database.dataBaseDirPath + "/" + $0 }, preset: .rebuild, in: again)
        return try! again.managedObjectContext.fetch(NSFetchRequest<DicomStudy>(entityName: "Study")).map {
            "\($0.name!): \($0.allImages.count) files, \($0.allSeries.count - $0.imageSeries().count) documents"
        }.sorted()
    }
}
let everything = "THE REPORT true 3 call back one two three four [\"Teaching\"] key 1 documents 6"

/// The study is the one it was, of `patient`, and nothing was asked, told or deleted.
@MainActor func checkKept(_ w: World, _ id: NSManagedObjectID, _ patient: (name: String, id: String?, birth: String?), images: Int, disk: [String]) {
    check(w.studies.count == 1 && w.studies.first?.objectID == id, "the study was not kept: \(w.studies.map(\.name!))")
    guard let study = w.studies.first(where: { $0.objectID == id }) else { return }
    let birth = study.dateOfBirth.flatMap { DICOMCalendarDate.string(from: $0, calendarFormat: "%Y%m%d") }
    check(study.name == patient.name && study.patientID == patient.id && birth == patient.birth, "its patient is \(study.name!), \(study.patientID ?? "-"), \(birth ?? "-")")
    check(w.kept(study) == everything, "it lost: \(w.kept(study))")
    check(study.imageSeries().count == study.allSeries.count - 6 && study.allImages.count == images + 6, "it has \(study.allImages.count) images")
    check(HorosAlertPanel.questions.isEmpty && HorosAlertPanel.errors.isEmpty, "asked \(HorosAlertPanel.questions), told \(HorosAlertPanel.errors)")
    check(w.onDisk == disk, "files left the disk: \(Set(disk).subtracting(w.onDisk).sorted())")
    let read = study.allImages.map { File.read($0.completePath())! }
    check(read.allSatisfy { $0["patient"] as? String == patient.name && $0["id"] as? String == patient.id && $0["birth"] as? String == patient.birth },
          "files of the study keep the former patient: \(read.filter { $0["patient"] as? String != patient.name }.count)")
}

/// What is asked before the edits of a patient are written, "" standing for no question.
func patientQuestion(_ names: String, studies: Int, files: Int, leftOut: Int = 0) -> String {
    "The changes will be written to the files of these studies. This cannot be undone.\n\nPatient: \(names)\nStudies: \(studies)\nFiles: \(files)"
        + (leftOut == 0 ? "" : "\n\nStudies with the same Patient ID but another name or birth date, which will not change: \(leftOut)")
}

// --- the whole study, at each level that takes all its images ---
let corrections: [(String, [(String, String?)], (name: String, id: String?, birth: String?))] = [
    ("name", [(nameTag, "SOUZA^MARIA")], ("SOUZA^MARIA", "42", "19700101")),
    ("ID", [(idTag, "43")], ("SILVA^MARIA", "43", "19700101")),
    ("birth date", [(birthTag, "19710102")], ("SILVA^MARIA", "42", "19710102")),
    ("all three", [(nameTag, "SOUZA^MARIA"), (idTag, "43"), (birthTag, "19710102")], ("SOUZA^MARIA", "43", "19710102")),
    ("no ID", [(idTag, nil)], ("SILVA^MARIA", nil, "19700101")),
]
for (level, levelName) in [(studyLevel, "study"), (patientLevel, "patient"), (seriesLevel, "series")] {
    for (what, edits, patient) in corrections {
        let w = World("\(what) at the \(levelName) level")
        let study = w.study(), id = study.objectID, disk = w.onDisk, former = study.patientUID!
        PortalLinkFollowing.followed.withLock { $0 = [] }
        let window = w.edit(study.allImages[0], level, edits)
        let followed = PortalLinkFollowing.followed.withLock { $0 }
        check(followed == ["1.2.1 \(former) -> 1.2.1 \(w.studies[0].patientUID!)"], "the accounts of the web portal are told of \(followed)")
        checkKept(w, id, patient, images: 2, disk: disk)
        check(window.window!.isVisible && window.modifiedFields!.count == 0, "the window did not go on with the study")
        check(w.rebuilt == ["\(patient.name): 8 files, 6 documents"], "an index made again parts the study: \(w.rebuilt)")
    }
}
do {
    let w = World("the browser on another database")
    let study = w.study(), id = study.objectID, disk = w.onDisk
    let other = World("the other database")
    scenario = "the browser on another database"
    w.browser.horos_databaseIvar = other.database
    w.edit(study.allImages[0], studyLevel, [(nameTag, "SOUZA^MARIA")])
    checkKept(w, id, ("SOUZA^MARIA", "42", "19700101"), images: 2, disk: disk)
}
do {
    let w = World("a study of three series")
    let study = w.study(series: [2, 1, 3]), id = study.objectID, disk = w.onDisk
    w.edit(study.allImages[0], studyLevel, [(nameTag, "SOUZA^MARIA")])
    checkKept(w, id, ("SOUZA^MARIA", "42", "19700101"), images: 6, disk: disk)
    check(w.rebuilt == ["SOUZA^MARIA: 12 files, 6 documents"], "an index made again parts the study: \(w.rebuilt)")
}
for (what, edits) in [("name", [(descriptionTag, "Chest"), (nameTag, "SOUZA^MARIA")]), ("ID", [("(0010,0020)", "7")]), ("birth date", [(birthTag, "19710102")]),
                      ("Study Instance UID", [("(0020,000d)", "1.2.77")])] {
    for last in [false, true] {
        let w = World("a new \(what), \(last ? "the last" : "the first") file cannot be written, given up")
        let study = w.study(series: [2, 1]), state = w.state
        let paths = study.allImages.filter { $0.series.name == "CT" }.map { $0.completePath()! }.sorted(), other = last ? paths.last! : paths[0]
        XMLController.unsupported = [other]
        let window = w.edit(study.allImages.first { $0.series.name == "CT" }!, studyLevel, edits, answers: [0])
        check(w.state == state, "files or index changed: \(w.state)")
        check(window.modifiedFields!.count == edits.count, "the edits did not stay in the window")
        check(HorosAlertPanel.errors.isEmpty && HorosAlertPanel.questions.count == 1 && HorosAlertPanel.questions[0].contains((other as NSString).lastPathComponent),
              "asked \(HorosAlertPanel.questions), told \(HorosAlertPanel.errors)")
    }
}
for last in [false, true] {
    let w = World("a new name, \(last ? "the last" : "the first") file cannot be written, the others changed")
    let study = w.study(series: [2, 1]), id = study.objectID, disk = w.onDisk, kept = w.kept(study)
    let paths = study.allImages.filter { $0.series.name == "CT" }.map { $0.completePath()! }.sorted(), other = last ? paths.last! : paths[0]
    let row = study.allImages.first { $0.completePath() == other }!.objectID, before = File.read(other)!
    XMLController.unsupported = [other]
    let window = w.edit(study.allImages.first { $0.series.name == "CT" }!, studyLevel, [(nameTag, "SOUZA^MARIA")])
    check(HorosAlertPanel.errors.isEmpty && HorosAlertPanel.questions.count == 1 && HorosAlertPanel.questions[0].contains((other as NSString).lastPathComponent),
          "asked \(HorosAlertPanel.questions), told \(HorosAlertPanel.errors)")
    check(window.modifiedFields!.count == 0 && w.onDisk == disk && describe(File.read(other)!) == describe(before), "the file left out changed")
    check(paths.allSatisfy { $0 == other || File.read($0)?["patient"] as? String == "SOUZA^MARIA" }, "the other files were not corrected")
    let after = w.studies
    check(after.count == 1 && after[0].objectID == id && after[0].name == "SOUZA^MARIA" && w.kept(after[0]) == kept, "the study: \(w.state)")
    check(after[0].allImages.contains { $0.objectID == row }, "the image of the file left out is no longer in the study")
}
do {
    let w = World("a new name, no file can be written")
    let study = w.study(series: [2]), state = w.state
    XMLController.unsupported = Set(study.allImages.map { $0.completePath()! })
    let window = w.edit(study.allImages.first { $0.series.name == "CT" }!, studyLevel, [(nameTag, "SOUZA^MARIA")])
    check(w.state == state && window.modifiedFields!.count == 1 && HorosAlertPanel.questions.isEmpty && HorosAlertPanel.errors.count == 1,
          "asked \(HorosAlertPanel.questions), told \(HorosAlertPanel.errors)")
}
do {
    // Its character set does not write the name: the exam would be parted as well.
    let w = World("a name one file has no letters for, given up")
    let study = w.study(series: [2]), state = w.state, other = study.allImages.first { $0.series.name == "CT" }!.pathString!
    XMLController.withoutText = [other]
    let window = w.edit(study.allImages.first { $0.series.name == "CT" }!, studyLevel, [(nameTag, "Иванов^Иван")], answers: [0])
    check(w.state == state && window.modifiedFields!.count == 1, "files or index changed: \(w.state)")
    check(HorosAlertPanel.errors.isEmpty && HorosAlertPanel.questions.count == 1 && HorosAlertPanel.questions[0].contains((other as NSString).lastPathComponent + ": the character set does not take it"),
          "asked \(HorosAlertPanel.questions), told \(HorosAlertPanel.errors)")
}
do {
    let w = World("a new description, a file of a class the editor does not take")
    let study = w.study(series: [2, 1]), paths = study.allImages.filter { $0.series.name == "CT" }.map { $0.completePath()! }
    XMLController.unsupported = [paths[0]]
    let window = w.edit(study.allImages.first { $0.series.name == "CT" }!, studyLevel, [(descriptionTag, "Chest")])
    let written = paths.filter { File.read($0)?["description"] as? String == "Chest" }
    check(Set(written) == Set(paths.dropFirst()) && window.modifiedFields!.count == 0 && HorosAlertPanel.errors.count == 1, "written \(written), told \(HorosAlertPanel.errors)")
}
do {
    let w = World("a new name, a file that is gone")
    let study = w.study(series: [2, 1]), paths = study.allImages.filter { $0.series.name == "CT" }.map { $0.completePath()! }
    try! files.removeItem(atPath: paths[0])
    XMLController.unsupported = [paths[0]]
    w.edit(study.allImages.first { $0.completePath() == paths[1] }!, studyLevel, [(nameTag, "SOUZA^MARIA")])
    check(paths.dropFirst().allSatisfy { File.read($0)?["patient"] as? String == "SOUZA^MARIA" }, "the files that are there were not corrected")
}
do {
    // One file, whose window is that of one of its frames.
    let w = World("one frame of the only file")
    let study = w.study(series: [1], frames: 4), id = study.objectID, disk = w.onDisk
    w.edit(study.allImages[0], imageLevel, [(nameTag, "SOUZA^MARIA")])
    checkKept(w, id, ("SOUZA^MARIA", "42", "19700101"), images: 4, disk: disk)
}
for (what, uid) in [("the report and the ROIs named as the index does", true), ("nor those of its key objects", false)] {
    // The index files the images by a UID made from the name; what the application writes says it.
    let w = World("images without a Study Instance UID, " + what)
    let study = w.study(), id = study.objectID, disk = w.onDisk
    let former = "1.2.276.0.7230010.3.1.2." + "SILVA^MARIA".utf8.map(String.init).joined()
    for image in study.allImages {
        var values = File.read(image.completePath())!
        let isImage = values["class"] as? String == ct
        values["study"] = isImage || (!uid && values["class"] as? String == keyObject) ? nil : former
        _ = File.write(values, image.completePath())
    }
    study.studyInstanceUID = former
    try! w.context.save()
    // A file that refuses it leaves every one as it was, but for the UID.
    if uid {
        XMLController.refusing = [study.allImages.first { $0.series.name == "CT" }!.pathString]
        let window = w.edit(study.allImages[0], studyLevel, [(nameTag, "SOUZA^MARIA")])
        check(window.modifiedFields!.count == 1 && HorosAlertPanel.errors.count == 1 && written(w, "SOUZA^MARIA").isEmpty, "told \(HorosAlertPanel.errors), written \(written(w, "SOUZA^MARIA"))")
        XMLController.refusing = []; HorosAlertPanel.errors = []
    }
    // An edit of anything else does not write the UID.
    w.edit(study.allImages[0], studyLevel, [(descriptionTag, "Chest")])
    check(w.onDisk.compactMap { File.read(w.base + "/" + $0) }.contains { $0["study"] == nil }, "the UID was written with an edit of the description")
    w.edit(w.studies[0].allImages[0], studyLevel, [(nameTag, "SOUZA^MARIA")])
    checkKept(w, id, ("SOUZA^MARIA", "42", "19700101"), images: 2, disk: disk)
    check(w.studies.map(\.studyInstanceUID) == [former] && w.rebuilt == ["SOUZA^MARIA: 8 files, 6 documents"], "an index made again parts the study: \(w.rebuilt)")
}
// --- series without a Series Instance UID ---
/// The images and the key object of the study get no UID in their files, and a comment on their series, which are as the
/// index has them: named by the patient. Its series, with their UIDs.
@MainActor func forgetSeriesUIDs(_ w: World) {
    for series in w.studies[0].allSeries where ["CT", "Key objects"].contains(series.name) {
        for image in series.images as! Set<DicomImage> {
            var values = File.read(image.completePath())!
            values["series"] = "|\(series.id!)|\(series.name!)"
            _ = File.write(values, image.completePath())
            let elements = DicomFile(image.completePath(), dicomOnly: true)!.dicomElements()!
            series.seriesInstanceUID = elements["seriesID"] as? String; series.seriesDICOMUID = elements["seriesDICOMUID"] as? String
        }
        series.setValue("see \(series.id!)", forKey: "comment")
    }
    try! w.context.save()
}
/// The rows of the series, each with its UID, its comment and how many images and key images it has.
@MainActor func seriesRows(_ w: World) -> [String] {
    w.studies.flatMap(\.allSeries).map { series in
        let images = series.images as! Set<DicomImage>
        return "\(series.objectID.uriRepresentation().lastPathComponent) \(series.seriesDICOMUID!) \(series.value(forKey: "comment") as? String ?? "-") "
            + "\(images.count) \(images.filter { $0.storedIsKeyImage?.boolValue ?? false }.count)"
    }.sorted()
}
/// The series are those of `rows`, and their files say so, but for `without`.
@MainActor func checkSeries(_ w: World, _ rows: [String], without: Set<String> = []) {
    check(seriesRows(w) == rows, "the series changed:\n  " + Set(seriesRows(w)).symmetricDifference(rows).sorted().joined(separator: "\n  "))
    let other = w.studies.flatMap(\.allImages).filter { image in
        guard let file = File.read(image.completePath()), let elements = DicomFile(image.completePath(), dicomOnly: true)?.dicomElements() else { return true }
        return (file["series"] as! String).hasPrefix("|") != without.contains(image.series.name) || image.series.seriesInstanceUID != elements["seriesID"] as? String
    }
    check(other.isEmpty, "files of another series, without a UID or gone: \(other.map { File.read($0.completePath())?["series"] as? String ?? $0.pathString! })")
}
let unnamed: Set<String> = ["CT", "Key objects"]
do {
    let w = World("series without a Series Instance UID")
    let study = w.study(series: [2, 1]), id = study.objectID, disk = w.onDisk
    forgetSeriesUIDs(w)
    let rows = seriesRows(w)
    // Nothing of the name, or the name it has: no UID is written.
    w.edit(w.studies[0].allImages[0], studyLevel, [(descriptionTag, "Chest")])
    w.edit(w.studies[0].allImages[0], studyLevel, [(nameTag, "SILVA^MARIA")])
    checkSeries(w, rows, without: unnamed)
    // One file refuses it: nothing is edited.
    let before = w.state
    XMLController.refusing = [w.studies[0].allImages.first { $0.series.id == 2 }!.pathString]
    let window = w.edit(w.studies[0].allImages[0], studyLevel, [(nameTag, "SOUZA^MARIA")])
    check(w.state == before && window.modifiedFields!.count == 1 && HorosAlertPanel.errors.count == 1 && HorosAlertPanel.errors[0].contains("nothing was changed"),
          "told \(HorosAlertPanel.errors), changed:\n  " + Set(w.state).symmetricDifference(before).sorted().joined(separator: "\n  "))
    checkSeries(w, rows, without: unnamed)
    XMLController.refusing = []; HorosAlertPanel.errors = []
    w.edit(w.studies[0].allImages[0], studyLevel, [(nameTag, "SOUZA^MARIA")])
    checkKept(w, id, ("SOUZA^MARIA", "42", "19700101"), images: 3, disk: disk)
    checkSeries(w, rows)
}
do {
    // The accents of the name in one image: the other of its series gets the UID too, and those of the other series do not.
    let w = World("one image of a series without a Series Instance UID")
    let study = w.study(series: [2, 1]), id = study.objectID
    forgetSeriesUIDs(w)
    let rows = seriesRows(w)
    w.edit(w.studies[0].allImages[0], imageLevel, [(nameTag, "Silva^Mária")])
    check(w.studies.map(\.objectID) == [id] && seriesRows(w) == rows, "the series are \(seriesRows(w))")
    let named = w.studies[0].allImages.filter { !(File.read($0.completePath())!["series"] as! String).hasPrefix("|") && $0.series.name == "CT" }
    check(named.count == 2 && named.allSatisfy { $0.series.id == 1 }, "\(named.count) images have the UID")
}
do {
    let w = World("a series the index has no valid UID for")
    let study = w.study(), id = study.objectID, disk = w.onDisk
    forgetSeriesUIDs(w)
    let derived = seriesRows(w)
    w.studies[0].allSeries[0].seriesDICOMUID = "SILVA^MARIA"
    try! w.context.save()
    w.edit(w.studies[0].allImages[0], studyLevel, [(nameTag, "SOUZA^MARIA")])
    checkKept(w, id, ("SOUZA^MARIA", "42", "19700101"), images: 2, disk: disk)
    checkSeries(w, derived)
}
do {
    let w = World("two studies of the patient")
    let first = w.study("1.2.1"), second = w.study("1.2.2", series: [1, 1])
    let ids = [first.objectID, second.objectID], disk = w.onDisk
    w.edit(first.allImages[0], patientLevel, [(idTag, "43")])
    check(Set(w.studies.map(\.objectID)) == Set(ids) && w.studies.allSatisfy { $0.patientID == "43" && w.kept($0) == everything }, "\(w.studies.map(w.kept))")
    check(HorosAlertPanel.questions == [patientQuestion("SILVA^MARIA", studies: 2, files: 4)] && w.onDisk == disk, "asked \(HorosAlertPanel.questions)")
    check(w.rebuilt == ["SILVA^MARIA: 8 files, 6 documents", "SILVA^MARIA: 8 files, 6 documents"], "\(w.rebuilt)")
}

do {
    // The images go to a study of their own, in new rows: a mask saved here is
    // still known as such, and one that came with the exam is not.
    let w = World("a mask made here in another study")
    w.study(series: [1, 1, 1], bare: true).allImages[1].setValue(true, forKey: "generatedByOsiriX")
    try! w.context.save()
    w.edit(w.studies[0].allImages[0], studyLevel, [(uidTag, "1.2.7")])
    let marks = w.studies.flatMap(\.allImages).map { ($0.value(forKey: "generatedByOsiriX") as? Bool) ?? false }
    check(w.studies.map(\.studyInstanceUID) == ["1.2.7"] && marks == [false, true, false], "\(w.studies.map(\.studyInstanceUID!)) made here: \(marks)")
}

// --- whose studies the Patient level takes ---
/// The files that say `text`, by the Study Instance UID they had, in how many of each.
@MainActor func written(_ w: World, _ text: String) -> [String: Int] {
    let said = w.onDisk.compactMap { File.read(w.base + "/" + $0) }.filter { $0.values.contains { $0 as? String == text } }
    return Dictionary(grouping: said) { ($0["sop"] as! String).components(separatedBy: ".9.")[0] }.mapValues(\.count)
}
for (what, none) in [("no Patient ID", nil), ("an empty Patient ID", "")] as [(String, String?)] {
    let w = World("three people with \(what)")
    let study = w.study("1.2.1", id: none), id = study.objectID
    w.study("1.2.2", patient: "ROE^JOHN", id: none); w.study("1.2.3", patient: "DOE^ANA", id: none)
    // Of the same name even: without an ID, nothing says it is the same person.
    w.study("1.2.4", id: none)
    let others = w.state.filter { !$0.contains("1.2.1") }
    w.edit(study.allImages[0], patientLevel, [(nameTag, "SOUZA^MARIA")])
    check(written(w, "SOUZA^MARIA") == ["1.2.1": 8], "the files written are \(written(w, "SOUZA^MARIA"))")
    check(w.state.filter { !$0.contains("1.2.1") } == others && w.studies.first { $0.objectID == id }?.name == "SOUZA^MARIA", "other people changed: \(w.studies.map(\.name!))")
    check(HorosAlertPanel.questions.isEmpty, "asked \(HorosAlertPanel.questions)")
}
for (what, patient, birth) in [("another name", "ROE^JOHN", "19700101"), ("another birth date", "SILVA^MARIA", "19710102")] {
    for browsing in [true, false] {
        let w = World("a Patient ID two people have, \(what), browser on \(browsing ? "its" : "another") database")
        let study = w.study("1.2.1", id: "0")
        w.study("1.2.2", patient: patient, id: "0", birth: birth)
        if !browsing {
            let named = scenario, other = World("the other database, \(what)")
            other.study("1.2.9", id: "0")
            scenario = named
            w.browser.horos_databaseIvar = other.database
        }
        let others = w.state.filter { !$0.contains("1.2.1") }
        w.edit(study.allImages[0], patientLevel, [(descriptionTag, "Chest")])
        check(written(w, "Chest") == ["1.2.1": 2] && w.state.filter { !$0.contains("1.2.1") } == others, "the files written are \(written(w, "Chest"))")
        check(HorosAlertPanel.questions == [patientQuestion("SILVA^MARIA", studies: 1, files: 2, leftOut: 1)], "asked \(HorosAlertPanel.questions)")
    }
}
for accepts in [false, true] {
    let w = World("two studies of the patient and one of another, \(accepts ? "accepted" : "cancelled")")
    let study = w.study("1.2.1", id: "0")
    w.study("1.2.2", series: [2, 1], patient: "Silva^Mária", id: "0"); w.study("1.2.3", patient: "ROE^JOHN", id: "0")
    let before = w.state, others = before.filter { !$0.contains("1.2.1") && !$0.contains("1.2.2") }
    var whenAsked: [String] = []
    HorosAlertPanel.whenAsked = { whenAsked = w.state }
    let window = w.edit(study.allImages[0], patientLevel, [(nameTag, "SOUZA^MARIA")], answers: [accepts ? 1 : 0])
    check(HorosAlertPanel.questions == [patientQuestion("SILVA^MARIA; Silva^Mária", studies: 2, files: 5, leftOut: 1)], "asked \(HorosAlertPanel.questions)")
    check(whenAsked == before, "something was written before the question")
    if accepts {
        check(written(w, "SOUZA^MARIA") == ["1.2.1": 8, "1.2.2": 9], "the files written are \(written(w, "SOUZA^MARIA"))")
        check(w.state.filter { !$0.contains("1.2.1") && !$0.contains("1.2.2") } == others && w.studies.count == 3, "the other patient changed")
    } else {
        check(w.state == before && DatabaseIngest.asked.isEmpty, "changed:\n  " + Set(w.state).symmetricDifference(before).sorted().joined(separator: "\n  "))
        check(window.window!.isVisible && window.modifiedFields!.count == 1 && window.modificationsToApplyArray!.count == 1, "the edits were lost")
    }
}
for (level, levelName, files) in [(imageLevel, "image", 1), (seriesLevel, "series", 2), (studyLevel, "study", 5)] {
    let w = World("the \(levelName) level of a patient with other studies")
    let study = w.study("1.2.1", series: [2, 3], id: "0")
    w.study("1.2.2", id: "0"); w.study("1.2.3", patient: "ROE^JOHN", id: "0")
    w.edit(study.allImages[0], level, [(descriptionTag, "Chest")])
    check(written(w, "Chest") == ["1.2.1": files] && HorosAlertPanel.questions.isEmpty, "\(written(w, "Chest")), asked \(HorosAlertPanel.questions)")
}
do {
    // Patients told apart by the ID alone, as the preferences allow.
    let w = World("a common Patient ID and many names")
    let names = (10...34).map { "PATIENT^\($0)" }
    for (index, name) in names.enumerated() { w.study("1.2.\(index + 1)", series: [1], patient: name, id: "0", bare: true) }
    for study in w.studies { study.patientUID = "-0-" }
    try! w.context.save()
    w.edit(w.studies[0].allImages[0], patientLevel, [(descriptionTag, "Chest")], answers: [0])
    check(HorosAlertPanel.questions == [patientQuestion(names.prefix(20).joined(separator: "; ") + "; … (+5)", studies: 25, files: 25)], "asked \(HorosAlertPanel.questions)")
}
// --- what the edits say of the study, in the app's own reports ---
let ofStudy: [(String, String?)] = [("(0008,0050)", "ACC9"), ("(0008,0090)", "HOUSE^G"), ("(0008,1030)", "Knee"), ("(0010,0040)", "F"), ("(0020,0010)", "S7")]
/// The names of the series whose files, all of them, say what `edits` do, and of those where one does.
@MainActor func saying(_ w: World, _ edits: [(String, String?)]) -> (all: Set<String>, any: Set<String>) {
    let said = w.studies.flatMap(\.allSeries).map { series in
        (series.name!, (series.images as! Set<DicomImage>).map { image in
            let file = File.read(image.completePath())!
            return edits.filter { edit in file.values.contains { $0 as? String == edit.1 } }.count
        })
    }
    return (Set(said.filter { $0.1.allSatisfy { $0 == edits.count } }.map(\.0)), Set(said.filter { $0.1.contains { $0 > 0 } }.map(\.0)))
}
let withOwnReports: Set<String> = ["CT", "OsiriX ROI SR", "OsiriX Report SR", "OsiriX Annotations SR", "OsiriX WindowsState SR"]
for (level, levelName) in [(studyLevel, "study"), (patientLevel, "patient")] {
    let w = World("the study corrected at the \(levelName) level")
    let study = w.study(series: [2, 1]), id = study.objectID, disk = w.onDisk
    w.edit(study.allImages[0], level, ofStudy)
    let (all, any) = saying(w, ofStudy)
    check(all == withOwnReports && any == withOwnReports, "corrected in \(any.sorted()), in full in \(all.sorted())")
    check(DatabaseIngest.asked == [["1.dcm", "2.dcm", "3.dcm"]], "read again: \(DatabaseIngest.asked)")
    checkKept(w, id, ("SILVA^MARIA", "42", "19700101"), images: 3, disk: disk)
}
for (what, level, edits, series) in [("a tag of the series", studyLevel, [(descriptionTag, "Chest")], ["CT"]), ("one series of two", seriesLevel, ofStudy, ["CT"]),
                                     ("one image", imageLevel, ofStudy, ["CT"])] as [(String, Int32, [(String, String?)], Set<String>)] {
    let w = World("the own reports, \(what)")
    w.edit(w.study(series: [2, 1]).allImages[0], level, edits)
    check(saying(w, edits).any == series, "edited in \(saying(w, edits).any.sorted())")
}
do {
    let w = World("an own report that takes no text")
    let study = w.study()
    XMLController.withoutText = [study.allImages.first { $0.series.name == "OsiriX ROI SR" }!.pathString]
    w.edit(study.allImages[0], studyLevel, ofStudy)
    check(saying(w, ofStudy).all == withOwnReports.subtracting(["OsiriX ROI SR"]), "corrected in \(saying(w, ofStudy).all.sorted())")
    check(HorosAlertPanel.errors.count == 1 && HorosAlertPanel.errors[0].contains("still have the former values"), "told \(HorosAlertPanel.errors)")
}
do {
    // The images take nothing: the reports go on saying what they do.
    let w = World("images that refuse the correction of the study")
    let study = w.study()
    XMLController.refusing = [study.allImages[0].pathString]
    w.edit(study.allImages[0], studyLevel, ofStudy)
    check(saying(w, ofStudy).any == ["CT"], "corrected in \(saying(w, ofStudy).any.sorted())")
}
do {
    // The files keep the patient they had; an edit of something else used to find no study.
    let w = World("a study unified in the index alone")
    let study = w.study(), id = study.objectID, disk = w.onDisk
    study.name = "SOUZA^ANA"; study.patientID = "7"; study.patientUID = "SOUZA ANA-7-19700101"
    try! w.context.save()
    w.edit(study.allImages[0], studyLevel, [(descriptionTag, "Chest")])
    checkKept(w, id, ("SILVA^MARIA", "42", "19700101"), images: 2, disk: disk)
}

// --- edits that leave the study where it is ---
for (what, edits) in [("the description", [(descriptionTag, "Chest")]), ("the case and the accents of the name", [(nameTag, "Silva^Mária")])] {
    let w = World("\(what), one series of two")
    let study = w.study(series: [2, 2]), id = study.objectID, disk = w.onDisk
    w.edit(study.allImages[0], seriesLevel, edits)
    check(w.studies.map(\.objectID) == [id] && w.kept(w.studies[0]) == everything && w.studies[0].allImages.count == 10, "the study changed: \(w.studies.map(w.kept))")
    check(HorosAlertPanel.questions.isEmpty && w.onDisk == disk, "asked \(HorosAlertPanel.questions)")
}
do {
    let w = World("the accents of the name in the whole study")
    let study = w.study(), id = study.objectID, disk = w.onDisk
    w.edit(study.allImages[0], studyLevel, [(nameTag, "Silva^Mária")])
    checkKept(w, id, ("Silva^Mária", "42", "19700101"), images: 2, disk: disk)
}

// --- part of a study ---
for (what, level, frames, leaving) in [("one series of two", seriesLevel, 1, 2), ("one image of a series", imageLevel, 1, 1), ("one frame of a file", imageLevel, 3, 3)] {
    let w = World("\(what), cancelled")
    let study = w.study(series: [2, 2], frames: frames), before = w.state
    let window = w.edit(study.allImages[0], level, [(nameTag, "SOUZA^MARIA")], answers: [0])
    check(HorosAlertPanel.questions.count == 1, "it was not asked: \(HorosAlertPanel.questions)")
    check(w.state == before, "changed:\n  " + Set(w.state).symmetricDifference(before).sorted().joined(separator: "\n  "))
    check(window.window!.isVisible && window.modifiedFields!.count == 1 && window.modificationsToApplyArray!.count == 1, "the edits were lost")
    // The same edits, at the study level.
    window.editingLevel = studyLevel
    HorosAlertPanel.questions = []
    window.applyModifications(nil)
    w.context.reset()
    check(w.studies.count == 1 && w.studies[0].name == "SOUZA^MARIA" && w.kept(w.studies[0]) == everything && HorosAlertPanel.questions.isEmpty,
          "the edits kept were not applied at the study level: \(w.studies.map(w.kept))")

    let a = World("\(what), accepted")
    let parted = a.study(series: [2, 2], frames: frames), id = parted.objectID, disk = a.onDisk
    var written = 0
    HorosAlertPanel.whenAsked = { written = a.onDisk.filter { File.read(a.base + "/" + $0)?["patient"] as? String == "SOUZA^MARIA" }.count }
    // Not the image marked as a key image, the first.
    let result = a.edit(parted.allImages.last { $0.series.name == "CT" }!, level, [(nameTag, "SOUZA^MARIA")], answers: [1])
    check(HorosAlertPanel.questions.count == 1 && written == 0, "it was not asked before the files were written: \(HorosAlertPanel.questions.count), \(written)")
    check(a.studies.map(\.name!) == ["SILVA^MARIA", "SOUZA^MARIA"] && a.studies[0].objectID == id, "the studies are \(a.studies.map(\.name!))")
    check(a.kept(a.studies[0]) == everything && a.studies[0].allImages.count == 4 * frames + 6 - leaving, "the study lost: \(a.kept(a.studies[0])), \(a.studies[0].allImages.count) images")
    check(a.studies.last!.allImages.count == leaving && a.onDisk == disk, "the images that left are \(a.studies.last!.allImages.count)")
    check(!result.window!.isVisible, "the window of an image that is no longer there stayed open")
}

// --- all the images leave, and the study has more than images ---
for (what, expected) in [("another Study Instance UID", "SILVA^MARIA"), ("a study the index already has", "SOUZA^MARIA")] {
    for shown in [true, false] {
        let w = World("\(what), browser on \(shown ? "its" : "another") database")
        let study = w.study(), id = study.objectID
        if expected == "SOUZA^MARIA" { w.study("1.2.1", series: [1], patient: expected, bare: true) }
        let disk = w.onDisk
        if !shown { w.browser.horos_databaseIvar = nil }
        w.edit(study.allImages[0], studyLevel, [expected == "SILVA^MARIA" ? (uidTag, "1.2.77") : (nameTag, "SOUZA^MARIA")], answers: [1])
        check(HorosAlertPanel.questions.count == 1, "it was not asked")
        let left = w.studies.first { $0.objectID == id }
        check(left.map(w.kept) == everything.replacingOccurrences(of: "key 1", with: "key 0") && left?.allImages.count == 6, "the study lost: \(left.map(w.kept) ?? "all")")
        let other = w.studies.first { $0.objectID != id }
        check(w.studies.count == 2 && other?.name == expected && other?.allImages.count == (expected == "SILVA^MARIA" ? 2 : 3), "the images are not in the other study")
        check(w.onDisk == disk, "files left the disk: \(Set(disk).subtracting(w.onDisk).sorted())")
    }
}
for (what, locked) in [("nothing left", false), ("nothing left but the lock", true)] {
    for shown in [true, false] {
        let w = World("\(what), browser on \(shown ? "its" : "another") database")
        let study = w.study(bare: true), disk = w.onDisk
        study.lockedStudy = NSNumber(value: locked)
        try! w.context.save()
        if !shown { w.browser.horos_databaseIvar = nil }
        w.edit(study.allImages[0], studyLevel, [(uidTag, "1.2.77")], answers: [1])
        check(w.studies.count == (locked ? 2 : 1) && w.onDisk == disk, "\(w.studies.count) studies, \(w.onDisk.count) files")
    }
}

// --- failures ---
do {
    let w = World("an image that refuses the edit")
    let study = w.study(), id = study.objectID, disk = w.onDisk
    XMLController.refusing = [study.allImages[0].pathString]
    w.edit(study.allImages[0], studyLevel, [(nameTag, "SOUZA^MARIA")])
    check(w.studies.map(\.name!) == ["SILVA^MARIA", "SOUZA^MARIA"] && w.studies[0].objectID == id, "the studies are \(w.studies.map(\.name!))")
    check(w.kept(w.studies[0]) == everything && w.studies[0].allImages.count == 7 && w.onDisk == disk, "the study lost: \(w.kept(w.studies[0]))")
    check(HorosAlertPanel.errors.count == 1, "told \(HorosAlertPanel.errors)")
}
for (what, edits, refuses) in [("the name", [(nameTag, "SOUZA^MARIA")], true), ("the birth date", [(birthTag, "19710102")], false)] {
    let w = World("a key object that takes no text, \(what)")
    let study = w.study(), id = study.objectID, disk = w.onDisk
    let refusing = study.allImages.first { $0.series.name == "Key objects" }!.pathString!
    XMLController.withoutText = [refusing]
    w.edit(study.allImages[0], studyLevel, edits)
    check(w.studies.map(\.objectID) == [id] && w.kept(w.studies[0]) == everything && w.onDisk == disk, "the study lost: \(w.studies.map(w.kept))")
    check(HorosAlertPanel.errors.count == (refuses ? 1 : 0), "told \(HorosAlertPanel.errors)")
    let former = w.studies[0].allImages.filter { File.read($0.completePath())!["patient"] as? String == "SILVA^MARIA" && File.read($0.completePath())!["birth"] as? String == "19700101" }
    check(former.map(\.pathString!) == (refuses ? [refusing] : []), "files of the former patient: \(former.map(\.pathString!))")
}
do {
    let w = World("an index that cannot be saved")
    let study = w.study(), id = study.objectID, disk = w.onDisk
    DatabaseIngest.failsToSave = true
    w.edit(study.allImages[0], studyLevel, [(nameTag, "SOUZA^MARIA")])
    check(w.studies.map(\.objectID) == [id] && w.kept(w.studies[0]) == everything && w.studies[0].allImages.count == 8 && w.onDisk == disk,
          "the study lost: \(w.studies.map(w.kept))")
    check(w.rebuilt == ["SOUZA^MARIA: 8 files, 6 documents"], "an index made again parts the study: \(w.rebuilt)")
}
// --- a shared database: `s` is the server, `c` the client that edits ---
@MainActor final class Shared {
    let s: World, c: World, id: NSManagedObjectID, before: [String]
    var remote: RemoteDicomDatabase { c.database as! RemoteDicomDatabase }
    init(_ name: String, prepare: (World) -> Void = { _ in }, series: [Int] = [2, 1]) {
        s = World(name)
        id = s.study(series: series).objectID
        prepare(s)
        before = s.state
        c = World(name, clientOf: s)
        // Of all the images, only that of the window was downloaded.
        fetch(image)
    }
    var image: DicomImage { c.studies.first { $0.studyInstanceUID == "1.2.1" && $0.allImages.count > 1 }!.allImages[0] }
    func fetch(_ image: DicomImage) { try! files.copyItem(atPath: s.database.dataBaseDirPath + "/" + image.pathString, toPath: image.completePath()) }
    @discardableResult func edit(_ level: Int32, _ edits: [(String, String?)], answers: [Int] = []) -> XMLController {
        let window = c.edit(image, level, edits, answers: answers)
        s.context.reset()
        return window
    }
    /// An update: this computer opens the index the server has now, in a context of its own, and the window hears of it.
    func update(_ window: XMLController) {
        let name = "/Database-\(UUID().uuidString).sql"
        for suffix in ["", "-wal", "-shm"] { try? files.copyItem(atPath: s.base + "/Database.sql" + suffix, toPath: c.base + name + suffix) }
        let context = open(c.base, String(name.dropFirst()), as: RemoteDicomDatabase.self).managedObjectContext as! SavingContext
        context.database = remote
        remote.managedObjectContext = context
        window.indexReplaced(NSNotification(name: .init("OsirixDicomDatabaseDidChangeContext"), object: remote))
    }
    /// The edits of a window whose images left the database: told, and still there.
    func checkGone(_ window: XMLController) {
        let state = s.state
        window.switchEditing(nil)
        window.applyModifications(nil)
        s.context.reset()
        check(s.state == state && HorosAlertPanel.errors.count == 2 && HorosAlertPanel.errors.allSatisfy { $0.contains("no longer in the database") }, "told \(HorosAlertPanel.errors)")
        check(!window.editingActivated && window.modifiedFields!.count == 1 && window.modificationsToApplyArray!.count == 1, "the edits were lost")
    }
    /// One study on the server, the one it was, in the index and in one made again.
    func checkOne(_ patient: (name: String, id: String?, birth: String?), images: Int = 3) {
        checkKept(s, id, patient, images: images, disk: s.onDisk)
        check(s.rebuilt == ["\(patient.name): \(images + 6) files, 6 documents"], "an index made again on the server parts the study: \(s.rebuilt)")
        check(c.studies.map(\.name!) == [patient.name], "the client has \(c.studies.map(\.name!))")
    }
    func checkUntouched(_ window: XMLController, _ what: String) {
        check(s.state == before, "the server changed:\n  " + Set(s.state).symmetricDifference(before).sorted().joined(separator: "\n  "))
        check(c.studies.allSatisfy { $0.name != "SOUZA^MARIA" || before.contains { $0.contains("SOUZA") } } && !c.onDisk.contains { File.read(c.base + "/" + $0)?["patient"] as? String == "SOUZA^MARIA" },
              "the client's copy changed")
        check(HorosAlertPanel.errors.count == 1 && HorosAlertPanel.errors[0].contains(what), "told \(HorosAlertPanel.errors)")
        check(window.window!.isVisible && window.modifiedFields!.count == 1 && window.modificationsToApplyArray!.count == 1, "the edits were lost")
    }
}
for (what, edits, patient) in corrections {
    let shared = Shared("a shared database, \(what)"), former = shared.s.studies[0].patientUID!
    PortalLinkFollowing.followed.withLock { $0 = [] }
    shared.edit(studyLevel, edits)
    shared.checkOne(patient)
    let followed = PortalLinkFollowing.followed.withLock { $0 }
    check(followed == ["1.2.1 \(former) -> 1.2.1 \(shared.s.studies[0].patientUID!)"], "the accounts of the server's web portal are told of \(followed)")
}
for (what, edits, name) in [("the study", ofStudy, "SILVA^MARIA"), ("the study and the name", ofStudy + [(nameTag, "SOUZA^MARIA")], "SOUZA^MARIA")] {
    let shared = Shared("a shared database, \(what)")
    shared.edit(studyLevel, edits)
    shared.checkOne((name, "42", "19700101"))
    check(saying(shared.s, edits).all.isSuperset(of: withOwnReports) && saying(shared.s, ofStudy).any == withOwnReports, "on the server, in \(saying(shared.s, edits).all.sorted())")
}
do {
    // Unified in the index alone, and annotated since: the images keep the patient they had, whom the server gives the
    // study back with the edits, and the reports have the other one, as they were when this computer downloaded them.
    let shared = Shared("a shared database, own reports of another patient than the images", prepare: { server in
        let study = server.studies[0]
        study.name = "SOUZA^ANA"; study.patientID = "7"; study.patientUID = "SOUZA ANA-7-19700101"
        try! server.context.save()
        for image in study.allImages where withOwnReports.contains(image.series.name) && image.series.name != "CT" {
            var values = File.read(image.completePath())!
            (values["patient"], values["id"]) = ("SOUZA^ANA", "7")
            _ = File.write(values, image.completePath())
        }
    })
    shared.edit(studyLevel, ofStudy)
    shared.checkOne(("SILVA^MARIA", "42", "19700101"))
    check(saying(shared.s, ofStudy).any == withOwnReports, "on the server, in \(saying(shared.s, ofStudy).any.sorted())")
}
do {
    let shared = Shared("a shared database, the accents of the name")
    shared.edit(studyLevel, [(nameTag, "Silva^Mária")])
    shared.checkOne(("Silva^Mária", "42", "19700101"))
}
do {
    let shared = Shared("a shared database, two studies of the patient", prepare: { $0.study("1.2.2") })
    shared.edit(patientLevel, [(nameTag, "SOUZA^MARIA")], answers: [1])
    check(shared.s.studies.map(\.name!) == ["SOUZA^MARIA", "SOUZA^MARIA"] && shared.s.studies.allSatisfy { shared.s.kept($0) == everything }, "the server has \(shared.s.studies.map(shared.s.kept))")
    check(HorosAlertPanel.questions == [patientQuestion("SILVA^MARIA", studies: 2, files: 5)] && HorosAlertPanel.errors.isEmpty, "asked \(HorosAlertPanel.questions), told \(HorosAlertPanel.errors)")
}
for (level, levelName, images) in [(seriesLevel, "series", 2), (studyLevel, "study", 3)] {
    let shared = Shared("a shared database, the description at the \(levelName) level")
    // Without the request: nothing of the patient changes.
    shared.remote.isOld = true
    shared.edit(level, [(descriptionTag, "Chest")])
    shared.checkOne(("SILVA^MARIA", "42", "19700101"))
    check(written(shared.s, "Chest") == ["1.2.1": images], "the images edited are \(written(shared.s, "Chest"))")
}
do {
    let shared = Shared("a shared database, a file that cannot be downloaded")
    let away = shared.s.database.dataBaseDirPath + "/" + shared.image.series.study.allImages[2].pathString
    try! files.moveItem(atPath: away, toPath: away + ".away")
    let window = shared.edit(studyLevel, [(nameTag, "SOUZA^MARIA")])
    try! files.moveItem(atPath: away + ".away", toPath: away)
    shared.checkUntouched(window, "could not be downloaded")
}
do {
    let shared = Shared("a shared database, a server that does not know the request")
    shared.remote.isOld = true
    shared.checkUntouched(shared.edit(studyLevel, [(nameTag, "SOUZA^MARIA")]), "did not correct the patient")
}
do {
    // Came to the server after the client's index.
    let shared = Shared("a shared database, a study the server already has")
    shared.s.study("1.2.1", series: [1], patient: "SOUZA^MARIA", bare: true)
    let before = shared.s.state
    let window = shared.edit(studyLevel, [(nameTag, "SOUZA^MARIA")])
    check(shared.s.state == before && HorosAlertPanel.errors.count == 1 && window.modifiedFields!.count == 1, "the server changed, or nothing was told: \(HorosAlertPanel.errors)")
}
do {
    let shared = Shared("a shared database, an answer that does not arrive")
    shared.remote.losesAnswer = true
    let window = shared.edit(studyLevel, [(nameTag, "SOUZA^MARIA")])
    check(HorosAlertPanel.errors.count == 1 && window.modifiedFields!.count == 1, "told \(HorosAlertPanel.errors)")
    shared.remote.losesAnswer = false
    HorosAlertPanel.errors = []
    window.applyModifications(nil)
    shared.c.context.reset(); shared.s.context.reset()
    shared.checkOne(("SOUZA^MARIA", "42", "19700101"))
}
do {
    let shared = Shared("a shared database, an image that refuses the edit on this computer")
    XMLController.refusing = [shared.image.series.study.allImages[1].completePath()]
    shared.edit(studyLevel, [(nameTag, "SOUZA^MARIA")])
    check(HorosAlertPanel.errors.count == 1, "told \(HorosAlertPanel.errors)")
    HorosAlertPanel.errors = []
    shared.checkOne(("SOUZA^MARIA", "42", "19700101"))
}
do {
    let shared = Shared("a shared database, a file of the server that takes no text")
    let refusing = shared.image.series.study.allImages.first { $0.series.name == "Key objects" }!.pathString!
    XMLController.withoutText = [refusing]
    shared.edit(studyLevel, [(nameTag, "SOUZA^MARIA")])
    check(shared.s.studies.map(\.objectID) == [shared.id] && shared.s.kept(shared.s.studies[0]) == everything && HorosAlertPanel.errors.count == 1,
          "the server has \(shared.s.studies.map(shared.s.kept)), told \(HorosAlertPanel.errors)")
}
do {
    let shared = Shared("a shared database that updates while an edit waits")
    let former = shared.image, window = shared.c.window(former, studyLevel, [(nameTag, "SOUZA^MARIA")])
    shared.update(window)
    check(window._imObj !== former && window.modifiedFields!.count == 1, "the window has the image of the former index")
    window.switchEditing(nil)
    check(window.editingActivated && HorosAlertPanel.errors.isEmpty, "the editing cannot be turned on: \(HorosAlertPanel.errors)")
    window.applyModifications(nil)
    shared.c.context.reset(); shared.s.context.reset()
    check(window.modifiedFields!.count == 0, "the edits were not applied")
    shared.checkOne(("SOUZA^MARIA", "42", "19700101"))
}
do {
    let shared = Shared("a shared database that updates while the person is asked", prepare: { $0.study("1.2.2") })
    let window = shared.c.window(shared.image, patientLevel, [(nameTag, "SOUZA^MARIA")])
    HorosAlertPanel.whenAsked = { if HorosAlertPanel.questions.count == 1 { shared.update(window) } }
    window.applyModifications(nil)
    HorosAlertPanel.whenAsked = {}
    shared.s.context.reset()
    check(shared.s.studies.map(\.name!) == ["SOUZA^MARIA", "SOUZA^MARIA"] && shared.s.studies.allSatisfy { shared.s.kept($0) == everything }, "the server has \(shared.s.studies.map(shared.s.kept))")
    check(HorosAlertPanel.questions == Array(repeating: patientQuestion("SILVA^MARIA", studies: 2, files: 5), count: 2) && window.modifiedFields!.count == 0, "asked \(HorosAlertPanel.questions)")
}
do {
    let shared = Shared("a shared database whose study was deleted while an edit waits")
    let window = shared.c.window(shared.image, studyLevel, [(nameTag, "SOUZA^MARIA")])
    shared.s.context.delete(shared.s.studies[0])
    try! shared.s.context.save()
    shared.update(window)
    shared.checkGone(window)
}
do {
    // The anonymized copy of the exam has its identifiers, and is not edited in its place.
    let shared = Shared("a shared database that has only a copy of the study") { server in
        let copies = server.studies[0].allImages.map { image -> String in
            var values = File.read(image.completePath())!
            values["patient"] = "ANON"; values["id"] = "0"
            let path = server.database.dataBaseDirPath + "/copy-" + image.pathString
            _ = File.write(values, path)
            return path
        }
        DatabaseIngest.process.index(copies, preset: .rebuild, in: server.database)
    }
    let original = shared.c.studies.first { $0.name == "SILVA^MARIA" }!.allImages[0]
    let window = shared.c.window(original, studyLevel, [(nameTag, "SOUZA^MARIA")])
    shared.s.context.delete(shared.s.studies.first { $0.name == "SILVA^MARIA" }!)
    try! shared.s.context.save()
    shared.update(window)
    check(shared.c.studies.map(\.name!) == ["ANON"], "the client has \(shared.c.studies.map(\.name!))")
    shared.checkGone(window)
}

for answers in [true, false] {
    let shared = Shared("a shared database, series without a Series Instance UID\(answers ? "" : ", an answer that does not arrive")", prepare: forgetSeriesUIDs)
    let rows = seriesRows(shared.s), ofClient = seriesRows(shared.c)
    shared.remote.losesAnswer = !answers
    let window = shared.edit(studyLevel, [(nameTag, "SOUZA^MARIA")])
    if !answers {
        check(HorosAlertPanel.errors.count == 1 && seriesRows(shared.c) == ofClient, "told \(HorosAlertPanel.errors), the client has \(seriesRows(shared.c))")
        shared.remote.losesAnswer = false
        HorosAlertPanel.errors = []
        window.applyModifications(nil)
        shared.c.context.reset(); shared.s.context.reset()
    }
    shared.checkOne(("SOUZA^MARIA", "42", "19700101"))
    checkSeries(shared.s, rows)
    check(seriesRows(shared.c) == ofClient, "the client has \(seriesRows(shared.c))")
}
do {
    let shared = Shared("a shared database, series without a Series Instance UID, a server that does not know the request", prepare: forgetSeriesUIDs)
    shared.remote.isOld = true
    shared.checkUntouched(shared.edit(studyLevel, [(nameTag, "SOUZA^MARIA")]), "did not correct the patient")
    check(shared.c.onDisk.compactMap { File.read(shared.c.base + "/" + $0)?["series"] as? String }.allSatisfy { $0.hasPrefix("|") }, "the client's copy has the UID")
}

// --- images of a shared database that go to another study ---
let partings: [(what: String, level: Int32, edit: (String, String), moved: Int, name: String)] = [
    ("another patient for one series", seriesLevel, (nameTag, "SOUZA^MARIA"), 2, "SOUZA^MARIA"),
    ("another Study Instance UID for one series", seriesLevel, (uidTag, "1.2.77"), 2, "SILVA^MARIA"),
    ("another Study Instance UID for all the images", studyLevel, (uidTag, "1.2.77"), 3, "SILVA^MARIA"),
]
/// The images are in the other study alone, on the server and in an index made again there.
@MainActor func checkParted(_ shared: Shared, _ moved: Int, _ name: String, disk: Int) {
    shared.s.context.reset()
    let studies = shared.s.studies, left = studies.first { $0.objectID == shared.id }, other = studies.first { $0.objectID != shared.id }
    // The key image was one of those that left.
    check(studies.count == 2 && left.map(shared.s.kept) == everything.replacingOccurrences(of: "key 1", with: "key 0") && left?.allImages.count == 9 - moved,
          "the study they left has \(left.map { "\($0.allImages.count) images, \(shared.s.kept($0))" } ?? "gone")")
    check(other?.name == name && other?.allImages.count == moved, "the other study has \(other?.allImages.count ?? 0) images")
    check(shared.s.rebuilt == ["SILVA^MARIA: \(9 - moved) files, 6 documents", "\(name): \(moved) files, 0 documents"].sorted() && shared.s.onDisk.count == disk,
          "an index made again on the server has \(shared.s.rebuilt)")
}
for (what, level, edit, moved, name) in partings {
    let shared = Shared("a shared database, \(what)")
    let disk = shared.s.onDisk.count
    shared.edit(level, [edit], answers: [1])
    checkParted(shared, moved, name, disk: disk)
    check(shared.c.studies.count == 2 && HorosAlertPanel.questions.count == 1 && HorosAlertPanel.errors.isEmpty, "asked \(HorosAlertPanel.questions), told \(HorosAlertPanel.errors)")
    check(shared.s.database.timeOfLastModification > 0, "other clients do not learn that the images left")

    let away = Shared("a shared database, \(what), not sent")
    away.remote.isAway = true
    away.edit(level, [edit], answers: [1])
    check(away.s.state == away.before, "the server changed:\n  " + Set(away.s.state).symmetricDifference(away.before).sorted().joined(separator: "\n  "))
    DatabaseIngest.process.upload(from: away.remote)
    checkParted(away, moved, name, disk: disk)

    let old = Shared("a shared database, \(what), a server that does not know the request")
    old.remote.isOld = true
    old.checkUntouched(old.edit(level, [edit], answers: [1]), "cannot take the edited images out")
    check(old.c.studies.count == 1 && !old.c.onDisk.contains { File.read(old.c.base + "/" + $0)?["study"] as? String == "1.2.77" }, "the client's copy changed")
}
do {
    let shared = Shared("a shared database, images that leave a study that keeps nothing")
    let study = shared.s.studies[0]
    for series in study.allSeries where series.name != "CT" { shared.s.context.delete(series) }
    study.setPrimitiveValue(nil, forKey: "reportURL"); study.lockedStudy = false
    try! shared.s.context.save()
    shared.edit(studyLevel, [(uidTag, "1.2.77")], answers: [1])
    check(shared.s.studies.map(\.studyInstanceUID!) == ["1.2.77"] && shared.s.studies[0].allImages.count == 3, "the server has \(shared.s.studies.map(\.studyInstanceUID!))")
}
do {
    let shared = Shared("a shared database, images that left without an answer")
    let disk = shared.s.onDisk.count
    shared.remote.losesAnswer = true
    shared.edit(seriesLevel, [(nameTag, "SOUZA^MARIA")], answers: [1])
    check(shared.remote.replacedImages.hasArrived, "the request is not made again")
    shared.remote.losesAnswer = false
    shared.remote.removeReplacedImages(filed: [])
    check(!shared.remote.replacedImages.hasArrived, "the request is made for ever")
    checkParted(shared, 2, "SOUZA^MARIA", disk: disk)
}
do {
    // The image of the series that stays has the identifier of one that leaves.
    let shared = Shared("a shared database, two series with one SOP Instance UID", prepare: { server in
        let images = server.studies[0].allImages, repeated = images[0].comment4!
        images[2].comment4 = repeated; images[2].compressedSopInstanceUID = DicomImage.sopInstanceUIDEncode(repeated)
        var file = File.read(images[2].completePath())!
        file["sop"] = repeated
        _ = File.write(file, images[2].completePath())
        try! server.context.save()
    })
    check(Set(shared.s.studies[0].allImages.prefix(3).map(\.comment4!)).count == 2, "the study is not what it should be")
    let disk = shared.s.onDisk.count
    shared.edit(seriesLevel, [(nameTag, "SOUZA^MARIA")], answers: [1])
    checkParted(shared, 2, "SOUZA^MARIA", disk: disk)
}
do {
    let shared = Shared("a shared database, images no other study has")
    let study = shared.s.studies[0], images = study.allImages.map { image in
        let known = SharedDatabaseReplacedImages.Image.Identifiers(series: image.series.seriesDICOMUID, instance: image.comment4)
        return SharedDatabaseReplacedImages.Image(former: known, new: known)
    }
    let answer = shared.remote.removeReplacedImages(.init(studyInstanceUID: "1.2.1", patientUID: study.patientUID, images: images))
    shared.s.context.reset()
    check(answer == .done && shared.s.state == shared.before, "the only images were removed: \(answer)")
    check(shared.remote.removeReplacedImages(.init(studyInstanceUID: "1.2.5", patientUID: nil, images: images)) == .unknownStudy, "a study it has not")
}

// --- images of a shared database that get other identifiers in their study ---
let renamings: [(what: String, level: Int32, edit: (String, String), moved: Int)] = [
    ("another Series Instance UID", seriesLevel, (seriesTag, "1.2.77"), 2), ("another SOP Instance UID", imageLevel, (instanceTag, "1.2.77"), 1),
]
/// The study has each image once, `moved` of them with the new identifier, on the server and in an index made again there.
@MainActor func checkRenamed(_ shared: Shared, _ moved: Int, documents: Int = 6) {
    shared.s.context.reset()
    guard let study = shared.s.studies.first, shared.s.studies.map(\.objectID) == [shared.id] else { return check(false, "the server has \(shared.s.studies.count) studies") }
    let images = study.allImages.filter { $0.series.name == "CT" }
    let renamed = images.filter { $0.comment4 == "1.2.77" || $0.series.seriesDICOMUID == "1.2.77" }
    check(images.count == 3 && Set(images.map(\.comment4!)).count == 3 && renamed.count == moved,
          "the study has \(images.map { "\($0.series.seriesDICOMUID!) \($0.comment4!)" })")
    // The key image was one of those that were replaced.
    check(shared.s.kept(study) == everything.replacingOccurrences(of: "key 1 documents 6", with: "key 0 documents \(documents)"), "it lost: \(shared.s.kept(study))")
    check(shared.s.rebuilt == ["SILVA^MARIA: \(3 + documents) files, \(documents) documents"], "an index made again on the server has \(shared.s.rebuilt)")
}
for (what, level, edit, moved) in renamings {
    let shared = Shared("a shared database, \(what)")
    shared.edit(level, [edit])
    checkRenamed(shared, moved)
    check(HorosAlertPanel.questions.isEmpty && HorosAlertPanel.errors.isEmpty, "asked \(HorosAlertPanel.questions), told \(HorosAlertPanel.errors)")
    check(shared.c.studies[0].allImages.count == 9, "the client has \(shared.c.studies[0].allImages.count) images")

    let away = Shared("a shared database, \(what), not sent")
    away.remote.isAway = true
    away.edit(level, [edit])
    check(away.s.state == away.before, "the server changed:\n  " + Set(away.s.state).symmetricDifference(away.before).sorted().joined(separator: "\n  "))
    DatabaseIngest.process.upload(from: away.remote)
    checkRenamed(away, moved)

    let lost = Shared("a shared database, \(what), without an answer")
    lost.remote.losesAnswer = true
    lost.edit(level, [edit])
    lost.remote.losesAnswer = false
    lost.remote.removeReplacedImages(filed: [])
    check(!lost.remote.replacedImages.hasArrived, "the request is made for ever")
    checkRenamed(lost, moved)

    let old = Shared("a shared database, \(what), a server that does not know the request")
    old.remote.isOld = true
    old.checkUntouched(old.edit(level, [edit]), "cannot replace the edited images")
    check(!old.c.onDisk.contains { File.read(old.c.base + "/" + $0)?.values.contains { ($0 as? String)?.hasPrefix("1.2.77") ?? false } ?? false }, "the client's copy changed")
}
do {
    let shared = Shared("a shared database, one SOP Instance UID for two images")
    let former = shared.s.studies[0].allImages.map(\.comment4!)
    shared.edit(seriesLevel, [(instanceTag, "1.2.77")])
    check(Set(former).isSubset(of: shared.s.studies[0].allImages.map(\.comment4!)), "images were lost: \(shared.s.studies[0].allImages.map(\.comment4!))")
}
for (what, level, edit, moved) in renamings + [("another Study Instance UID", seriesLevel, (uidTag, "1.2.77"), 2)] {
    let shared = Shared("a shared database whose computer shows the images, \(what)")
    let study = shared.s.studies[0], images = study.allImages, disk = shared.s.onDisk.count
    let viewer = ViewerController(), other = ViewerController(), movie = ViewerController()
    viewer.images = [[images[0], images[1]]]; other.images = [[images[2]]]; movie.images = [[images[2]], [images[1]]]
    var wasInQueue = false
    viewer.window!.closes = {
        wasInQueue = O2DatabaseConnection.isInQueue
        // The ROI not saved yet, in the study of the index.
        let path = shared.s.file("1.2.1", series: "1.2.1.6002|6002|OsiriX ROI SR", class: sr, patient: "SILVA^MARIA", id: "42", birth: "19700101")
        DatabaseIngest.process.index([path], preset: .rebuild, in: shared.s.database)
    }
    ViewerController.displayed = [viewer, other, movie]
    // It asks about ROIs that could not be saved: the images stay, and the client asks again.
    viewer.isClosing = true
    shared.edit(level, [edit], answers: [1])
    check(shared.s.studies.first { $0.objectID == shared.id }!.allImages.contains { $0.comment4 == "1.2.1.9.1" && $0.series.seriesDICOMUID == "1.2.1.1" }
            && viewer.window!.isVisible && movie.window!.isVisible, "the images left with a question about their ROIs on screen")
    viewer.isClosing = false
    // Their rows, once the harness emptied the context.
    let again = shared.s.studies.first { $0.objectID == shared.id }!.allImages.filter { $0.series.name == "CT" && $0.series.seriesDICOMUID.hasPrefix("1.2.1.") }
    viewer.images = [again.filter { $0.series.seriesDICOMUID == "1.2.1.1" }]; other.images = [again.filter { $0.series.seriesDICOMUID == "1.2.1.2" }]
    movie.images = other.images + viewer.images
    shared.remote.removeReplacedImages(filed: [])
    check(!viewer.window!.isVisible && !movie.window!.isVisible && other.window!.isVisible && !wasInQueue,
          "viewers closed: \(!viewer.window!.isVisible), \(!movie.window!.isVisible), of another series: \(!other.window!.isVisible), in the queue: \(wasInQueue)")
    if edit.0 != uidTag { checkRenamed(shared, moved, documents: 7) }
    check(shared.s.studies.first { $0.objectID == shared.id }.map(shared.s.kept)?.hasSuffix("documents 7") ?? false && shared.s.onDisk.count == disk + 1, "the ROI of the viewer was lost")
}
print(failed ? "FAILED" : "ok")
exit(failed ? 1 : 0)
'''

# The reader stands in here: the real one has to say which files have no Study Instance UID, or the window writes none.
if revision is None:
    reading = read('DicomFile+DICOMReading.swift')
    derived = reading.index('horos_studyID = DerivedUID.studyUID(forKey:')
    if not derived < reading.find('"studyIDIsDerived")') < reading.index('set(horos_studyID, "studyID")', derived):
        sys.exit('FAIL: the reader does not say that a file has no Study Instance UID')

doubles = DOUBLES.replace('STUDY_MEMBERS', study_members).replace('STUDY_HELPERS', study_helpers).replace('DELETION', deletion_members) \
    .replace('REMOTE_MEMBERS', remote_members).replace('CONNECTION_MEMBERS', connection_members) \
    .replace('WINDOW_HELPERS', window_helpers).replace('WINDOW_MEMBERS', window_members)
with tempfile.TemporaryDirectory(prefix='horos-patient-correction-') as directory:
    work = Path(directory)
    sources = {'Doubles.swift': doubles, 'DICOMTagPath.swift': read('DICOMTagPath.swift'), 'XMLController+EditedFiles.swift': read('XMLController+EditedFiles.swift'),
               'MetadataEditedStudies.swift': read('MetadataEditedStudies.swift'), 'MetadataWindowImage.swift': read('MetadataWindowImage.swift'), 'StudyPatient.swift': read('StudyPatient.swift'), 'main.swift': DRIVER}
    for name, source in sources.items():
        (work / name).write_text(source, encoding='utf-8')
    compiled = subprocess.run(['xcrun', 'momc', str(root / 'Horos/Models/OsiriXDB_DataModel.xcdatamodeld'), str(work / 'Model.momd')],
                              capture_output=True, text=True)
    if compiled.returncode:
        sys.exit('FAIL: the data model does not compile: ' + compiled.stderr[-1000:])
    target = ['-target', 'arm64-apple-macos15.0']
    flags = [*module_flags('IsiXDatabase', work / 'modules', target), *module_flags('IsiXDICOMFile', work / 'modules', target),
             *module_flags('IsiXDICOMNetwork', work / 'modules', target)]
    built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', *target, *flags, *(str(work / name) for name in sources),
                            '-framework', 'AppKit', '-framework', 'CoreData', '-o', str(work / 'test')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the harness does not compile\n' + built.stderr[-5000:])
    (work / 'data').mkdir()
    run = subprocess.run([str(work / 'test'), str(work / 'data'), str(work / 'Model.momd')], capture_output=True, text=True, timeout=120)
    if run.returncode or not run.stdout.strip().endswith('ok'):
        sys.exit('FAIL\n' + (run.stdout[-6000:] + run.stderr[-1500:]).strip())
print('PASS: a study whose patient is corrected stays the same study, with its report, ROIs, annotations, albums, lock and comments, in the index '
      'and in one made again, on the server of a shared database too; images that leave a study leave the rest of it as it was, and the '
      'edits of a patient reach the studies of that patient alone, once the person agrees')
