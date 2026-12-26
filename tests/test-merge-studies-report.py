#!/usr/bin/env python3
"""Merging studies keeps the report, the ROIs, the lock and the annotations of the ones that go.

The merge moved the series and deleted the other studies, and their report,
lock, albums, state, note and comments with them. The archived copy of the
report came with the series, and the next report of the study was written over it.

Runs, compiled from the sources over the real data model in a SQLite store and
files on the disk, the merge (StudyMergeJob with its StudyMergeContents), the
report of a study and its archive (reportURL, archiveReportAsDICOMSR and what
they use of DicomStudy, with the removal of the document of a deleted study).
The DICOM files, SR and PDF included, are synthetic property lists: their
reader, the tag editor, the SR writer, the conversion to PDF and the indexer
are stand-ins, the last filing by Study Instance UID, as the application's does.

- studies of different patients cannot be merged before unification. A direct
  action leaves viewers open and the database and files untouched, including
  when a selected series belongs to the other patient;
- a selection with a single patient identity skips the unification dialog
  and leaves viewers open, including after unification in the index alone;
- one study has a report, whichever stays: the merged study opens it, its
  archive is the only one and holds it, and archiving it again after an edit
  writes that same file, in the same study, also when the merge changed the
  database only and the file named the study that is gone;
- two have one: the question says so and names the one that stays, the other
  is a PDF series, and editing the report leaves that PDF as it was; one
  document that two studies have, three studies, a web report, a report the
  study only has archived, a second archive in its series, and the empty
  archive of a deleted report;
- the ROIs of an image, those of a study that goes too, are changed, deleted
  and drawn again after the merge, by the store of the viewer
  (ViewerROIArchiveStore), as a length across slices (ViewerVolumeLengths) and
  by +[SRAnnotation archiveROIsAsDICOM:toPath:forImage:]: they stay in the one
  report of the image, in the merged study, and no study comes back; a report
  that cannot be given the UID of the study is not written, and is said to be;
- a report of ROIs that is only linked, in a folder of somebody else, keeps its
  bytes, mode and date when the ROIs or a length are changed or deleted, also
  after a merge in the index alone: they are written in a copy of it in the data
  folder, which is the one report the study has from then on; when no copy can
  be made nothing is written, and it is said;
- the merged study is locked when any was, in either order, and its images are
  those Delete refuses; it takes the albums, and the state, the note and the
  comments it does not have; its annotations are archived, also when its files
  keep two patients;
- a report of ROIs or a merge of files that follows a unification or a merge of
  another patient in the index alone is of the patient the study is filed under,
  which its files do not say, and no study comes back;
- the DICOM PDF of a report made after a unification or a merge of the index
  alone is of the patient the study is filed under, joins the study, and lets
  the next merge make a PDF series of the report; in a study nothing changed
  it has the patient as the file writes it (the encapsulation is the
  application's, over a writer that is a stand-in);
- that PDF, in a study that took others in the index alone, says the date, the
  accession number, the description and the referring physician of the study that
  stayed, whichever file comes first, also beside a PDF that says those of
  another, with only its report left, whose SR has no study date, and from the
  index when no file is of the study; in a study nothing changed it repeats its
  file;
- that PDF joins its study when the patient has no ID, which it leaves empty,
  with the image or without any file here, when it is of the patient and of the
  day the index has; the image is brought from the server of a shared database,
  and preferred to the reports that are here; a study without a day has a PDF
  without one, while its series and its content are of the conversion; it never
  says that the document does not name the patient;
- with "Database & DICOM", a study that took another in the index alone is
  read from one of its own files, whichever comes first among its files; with
  none, nothing is merged and the alert says why;
- with "Database & DICOM" after a unification in the index alone, whichever study
  stays, every file gets the patient of the merged study, its own files and the
  reports of ROIs included, and keeps the one it said as a former one; the Study
  ID is that of the study that stays, also beside or with only a report PDF;
- the merged study has the modalities of all its series, a CT with a PET and a
  dose report that takes images included, and the earliest date of the studies,
  whichever stays; a merge that is not saved leaves both as they were;
- series selected in the list or through thumbnails must have one patient
  before the question and when the user confirms the merge;
- merging a series of a study with one of another takes the ROIs of its images
  along, and no others; a study left without images goes, and the one that
  stays takes its report, lock, albums, note and ROIs, with the question about
  two reports; one that has images left stays, and both count theirs again. So
  do ROIs drawn later. Series of one study merge as before;
- with "Database & DICOM", the files of studies that only the date of birth
  tells apart, one without or two others, get the patient of the study that
  stays, whichever it is: a report of ROIs written later on one of them is of
  that study. Those of one patient are not written again, and keep no former
  name;
- a unification gives the studies the date of birth of the identity chosen too,
  or none, in the index and, when asked, in the files; one that an earlier
  unification left with its own date is changed when it is done again;
- a unification and a merge leave the name of the study chosen as it is stored,
  with its components and in its capitals, whether or not the list shows names in
  capitals: the reports written later say it, and the files keep the former one so;
- Cancel, at either question, a report that cannot be converted, a PDF not
  indexed or filed in another study, files that cannot be changed and a save that fails leave the
  studies, the locks, the reports and the files as they were; the alert says why files could not be changed.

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
    """A declaration of Swift, from the line of `signature` through its closing brace."""
    at = source.rindex('\n', 0, source.index(signature)) + 1
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


study = read('DicomStudy.swift')
helpers = ''.join(member(study, f'func {name}(') for name in (
    'dicomStudyGeneratedFilesDatabase', 'dicomStudyAddGeneratedFiles', 'dicomStudyOnQueue<T>', 'dicomStudyEqual', 'dicomStudyHasPrefix',
    'dicomStudyElementEqual', 'dicomStudyLength', 'dicomStudyFileExists', 'dicomStudyRemoveItem', 'dicomStudyValue', 'dicomStudyEnumerate', 'dicomStudyArg')) \
    + ''.join(member(study, f'func dicomStudyPerform({rest}') for rest in ('_ object: Any, _ selector: String, _ argument: Any?)',)) \
    + member(study, 'func dicomStudyDataEqual(')
members = ''.join(member(study, signature) for signature in (
    'public dynamic var name: String!', 'public dynamic var modality: String!', 'public dynamic var numberOfImages: NSNumber!',
    'public dynamic class func displayedModalities(', 'public dynamic func modalities()', 'public override func didTurnIntoFault()',
    'public dynamic var reportURL: String!', 'public dynamic var series: NSSet!', 'private func ownSRSeries(', 'public dynamic func reportImage()',
    'public dynamic func reportSRSeries()', 'public dynamic func roiSRSeries()', 'public dynamic func archiveReportAsDICOMSR()', 'public override func validateForDelete() throws'))
choice = read('PatientIdentityChoice.swift')
identity = member(choice, 'extension StudyMerge.PatientIdentity {') if 'extension StudyMerge.PatientIdentity {' in choice else ''
failures = 'import Foundation\n' + member(read('DicomStudy+Report.swift'), 'enum StudyDocumentError:')
report = read('DicomStudy+Report.swift')
members += ''.join(member(read('DicomStudy+ROIReports.swift'), signature) for signature in (
    '@nonobjc func roiFile(toWriteOver', 'private func takeLinkedFiles(of'))
members += ''.join(member(report, signature) for signature in (
    'var hasArchivedReport: Bool', 'func isReportArchived(at path: String?)',
    'func _ifAvailableCopyAttribute(withName name: String!, from: DCMObject!, to: HorosDICOMWriter!, alternatively',
    'func _ifAvailableCopyAttribute(withName name: String!, from: DCMObject!, to: HorosDICOMWriter!) -> Bool',
    'func transformPdf(atPath pdfPath: String!, toDicomAtPath outDicomPath: String!, usingSourceDicomAtPath sourcePath: String!, fallbackAttributes',
    'private class func encapsulatePDF(atPath', 'func encapsulateReportPDF(atPath') if signature in report)
# An SR written after a merge of the index alone names the study it is in, not the one the file of the image says.
if read('StudyMergeContents.swift'):
    writer = member(read('SRAnnotation.swift'), 'func writeToFile(atPath path: String!)')
    if 'isOfStudy = StudyMerge.isFile(ofStudy: dataset.string(forTag: 0x0020_000D)' not in writer \
            or 'isOfStudy ? copied(forTag: 0x0008_1030) : own(ofStudy("studyName"))' not in writer:
        sys.exit('FAIL: an SR takes the description of the study from the file of an image of another study')


def without_imports(text, *names):
    for name in names:
        text = text.replace(f'import {name}\n', '')
    return text


# What writes the ROIs of an image over their report.
store = read('ViewerROIArchiveStore.swift')
lengths = read('ViewerVolumeLengths.swift')
lengths = ('import Foundation\n@MainActor enum ViewerVolumeLengths {\n    typealias Anchor = (identifier: String, image: DicomImage)\n'
           + member(lengths, 'static func save(_ current: [HorosVolumeLengthROI], anchors: [Anchor]') + r'''
    typealias Edits = [String: String]
    static func edits(of roi: HorosVolumeLengthROI) -> Edits { ["name": roi.name] }
    static func isUntouched(_ roi: HorosVolumeLengthROI, since read: Edits) -> Bool { edits(of: roi) == read }
    static func name(_ anchor: DicomImage, in length: HorosVolumeLengthROI) {}
}
''')
archiver = 'import Foundation\nextension SRAnnotation {\n' + member(read('SRAnnotation.swift'), 'class func archiveROIs(asDICOM') + '}\n'
contents = without_imports(read('StudyMergeContents.swift'), 'IsiXDICOMDataset')
job = without_imports(read('StudyMergeJob.swift'), 'IsiXDICOMDataset')

doubles = r'''
import AppKit
import CoreData
import IsiXDICOMFile
import IsiXDatabase

// MARK: The files

/// A synthetic DICOM file, a property list: "study", "sop", "series" (its number
/// and name), "class", "patient", "id", "birth", "otherNames", "otherIDs", "date", those of `examination`, "modality", and "document" with "name", or
/// "url", in a report SR, "document" and "ref", the image, in a ROI SR, "pdf" in a DICOM PDF.
enum File {
    static func read(_ path: String?) -> [String: Any]? { path.flatMap { NSDictionary(contentsOfFile: $0) as? [String: Any] } }
    static func write(_ values: [String: Any], _ path: String) -> Bool { (values as NSDictionary).write(toFile: path, atomically: true) }
    static func modality(_ values: [String: Any]) -> String {
        values["modality"] as? String ?? [srClass: "SR", pdfClass: "OT"][values["class"] as? String ?? ""] ?? "CT"
    }
    /// The patient identifier the import files a file by.
    static func patientUID(_ values: [String: Any]) -> String {
        PatientUIDRule.uid(name: values["patient"] as? NSString, patientID: values["id"], birthDate: values["birth"] as? String, settings: ImportSettings())
    }
}
/// The date of a study without one: 1 January 1901.
func DicomDatabaseUndefinedStudyDate() -> Date { Date(timeIntervalSince1970: -2_177_452_800) }
/// What a file says of the examination, by the name of the attribute.
let examination = ["StudyDate": "studyDate", "AccessionNumber": "accession", "StudyDescription": "description", "ReferringPhysiciansName": "referring", "StudyID": "studyID"]
let srClass = "1.2.840.10008.5.1.4.1.1.88.11", pdfClass = "1.2.840.10008.5.1.4.1.1.104.1", ctClass = "1.2.840.10008.5.1.4.1.1.2"
nonisolated(unsafe) var uids = 0
func newUID() -> String { uids += 1; return "1.2.9.\(uids)" }

final class DCMObject {
    let values: [String: Any]
    init(_ values: [String: Any]) { self.values = values }
    static func object(contentsOfFile path: String?, decodingPixelData: Bool = true, lastGroup: UInt16 = .max) -> DCMObject? { File.read(path).map(DCMObject.init) }
    func attributeValue(withName name: String) -> Any? {
        ["StudyInstanceUID": "study", "PatientsName": "patient", "PatientID": "id", "PatientsBirthDate": "birth",
         "OtherPatientNames": "otherNames", "OtherPatientIDs": "otherIDs", "SOPClassUID": "class"].merging(examination) { $1 }[name].flatMap { values[$0] }
    }
}
/// The writer of the DICOM PDF, over the same property lists.
final class HorosDICOMWriter {
    private var named: [String: [Any]] = [:], pdf: Data?
    static func newStudyInstanceUID() -> String { newUID() }
    static func newSeriesInstanceUID() -> String { newUID() }
    static func newSOPInstanceUID() -> String { newUID() }
    func setValues(_ values: [Any], forName name: String) -> Bool { named[name] = values; return true }
    func values(forName name: String) -> [Any]? { named[name] }
    func setData(_ data: Data, forName name: String, vr: String) -> Bool { pdf = data; return true }
    func setEmptySequenceForName(_ name: String) -> Bool { true }
    func write(toFile path: String, transferSyntax: String) -> Bool {
        var file: [String: Any] = ["class": pdfClass, "date": Date(), "pdf": String(decoding: pdf ?? Data(), as: UTF8.self)]
        for (name, key) in ["StudyInstanceUID": "study", "SOPInstanceUID": "sop", "PatientsName": "patient", "PatientID": "id", "PatientsBirthDate": "birth",
                            "StudyTime": "studyTime", "SeriesDate": "seriesDate", "ContentDate": "contentDate", "PatientsSex": "sex",
                            "BurnedInAnnotation": "burnedIn"].merging(examination, uniquingKeysWith: { $1 }) {
            // An element without a value reads as an absent one.
            let first = named[name]?.first
            if let value = (first as? DICOMCalendarDate)?.dateString() ?? first as? String, !value.isEmpty { file[key] = value }
        }
        file["series"] = "\(named["SeriesNumber"]![0]) \(named["SeriesDescription"]![0])"
        if DicomStudy.filesApart { file["study"] = "1.2.99" }
        return File.write(file, path)
    }
}
enum PagesPDFConversion {
    static func isUsablePDF(at path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    static func associationAttributes(studyInstanceUID: String?, patientName: String?, patientID: String?, accessionNumber: String?,
                                      studyDescription: String?) -> [String: String] {
        ["StudyInstanceUID": studyInstanceUID, "PatientsName": patientName, "PatientID": patientID, "AccessionNumber": accessionNumber,
         "StudyDescription": studyDescription].compactMapValues { $0 }
    }
}
enum DicomFile { static func currentImportSettings() -> ImportSettings { ImportSettings() } }
nonisolated(unsafe) var refusesEdits = false
/// The character set of files that do not take the new text.
nonisolated(unsafe) var refusingCharacterSet: String?
enum XMLController {
    static func characterSetToDeclare(forValues values: [Any], inDicomFile path: String, refused: inout ObjCBool, reason: inout String?) -> String? {
        refused = ObjCBool(refusingCharacterSet != nil)
        reason = refusingCharacterSet.map { "not in " + $0 }
        return nil
    }
    /// Every file here takes an edit.
    static func filesTakingAnotherPatient(among files: [String], title: String) -> [String]? { files }
    static func refusals(writing edits: [Any]?, inDicomFiles files: [Any]) -> [String]? {
        modifyDicom(edits, dicomFiles: files) ? nil : ["Saved 0 edits", "the disk is full"]
    }
    static func modifyDicom(_ edits: [Any]!, dicomFiles: [Any]!) -> Bool {
        if refusesEdits { return false }
        let keys = ["0020,000d": "study", "0010,0010": "patient", "0010,0020": "id", "0010,0030": "birth",
                    "0010,1000": "otherIDs", "0010,1001": "otherNames", "0020,0010": "studyID", "0008,1030": "description"]
        for case let path as String in dicomFiles {
            guard var values = File.read(path) else { return false }
            for case let edit as [Any] in edits {
                let tag = edit[0] as! DICOMAttributeTag
                // An element without a value reads as an absent one.
                if let key = keys[String(format: "%04x,%04x", tag.group, tag.element)] { values[key] = edit[1] as? String == "" ? nil : edit[1] }
            }
            guard File.write(values, path) else { return false }
        }
        return true
    }
}

/// The report SR: one written over keeps its UIDs, as SRAnnotation's does.
final class SRAnnotation {
    private var values: [String: Any] = [:]
    private var study: DicomStudy?
    /// The image of the ROIs, which can be given after the report is made.
    var horos_image: NSObject? { didSet { study = (horos_image as? DicomImage)?.series.study } }
    var horos_dataEncapsulated: NSData? { didSet { values["document"] = horos_dataEncapsulated } }
    static func roi(fromDICOM path: String!) -> Data! { File.read(path)?["document"] as? Data }
    init!(rois: [Any]!, path: String!, forImage image: NSManagedObject!) {
        start(path, "5002 OsiriX ROI SR")
        values["document"] = ROI.archive(rois)
        belongs(to: image)
    }
    private func belongs(to image: NSObject?) { horos_image = image }
    func setSeriesInstanceUID(_ uid: String!) {}
    init!(contentsOfFile path: String!) { study = nil; values = File.read(path) ?? [:] }
    init!(urlReport url: String!, path: String!, for image: DicomImage!) {
        study = image.series.study
        start(path); values["url"] = url; values["date"] = Date()
    }
    init!(fileReport file: String!, path: String!, for image: DicomImage!, contentDate: Date!) {
        study = image.series.study
        start(path)
        if let file { values["document"] = NSData(contentsOfFile: file); values["date"] = contentDate }
    }
    private func start(_ path: String, _ series: String = "5003 OsiriX Report SR") {
        values = File.read(path)?.filter { ["study", "sop", "date"].contains($0.key) } ?? ["sop": newUID(), "date": Date()]
        values["series"] = series; values["class"] = srClass
    }
    func reportURL() -> String! { values["url"] as? String }
    func dataEncapsulated() -> Data! { values["document"] as? Data }
    func writeToFile(atPath path: String!) -> Bool {
        if values["study"] == nil { values["study"] = study!.studyInstanceUID }
        // As the application's, which has no study date.
        values["accession"] = study!.accessionNumber; values["description"] = study!.studyName; values["referring"] = study!.referringPhysician
        // As the application's: the patient of the file of the image, when it is the study's.
        let file = File.read((horos_image as? DicomImage)?.completePath()), uid = study!.patientUID, id = study!.patientID, name = FiledStudy(study!).patientName
        var patient = PatientUIDRule.Patient(name: file?["patient"] as? String ?? name, patientID: id,
                                             birthDate: PatientUIDRule.documentBirthDate(inFile: file?["birth"] as? String, studyUID: uid) { nil })
        patient = PatientUIDRule.documentPatient(inFile: patient, ofStudy: .init(name: name, patientID: id, birthDate: nil), studyUID: uid,
                                                 settings: ImportSettings()) ?? patient
        values["patient"] = patient.name; values["id"] = id; values["birth"] = patient.birthDate
        if let image = horos_image as? DicomImage { values["ref"] = image.sopInstanceUID() }
        return File.write(values, path)
    }
}

// MARK: The ROIs

class ROI: NSObject {
    let name: String
    init(_ name: String) { self.name = name }
    static func archive(_ rois: [Any]) -> Data { Data(rois.map { ($0 is HorosVolumeLengthROI ? "length " : "") + ($0 as! ROI).name }.joined(separator: "\n").utf8) }
    static func unarchive(_ data: Data?) -> [ROI] {
        String(decoding: data ?? Data(), as: UTF8.self).split(separator: "\n").map {
            $0.hasPrefix("length ") ? HorosVolumeLengthROI(String($0.dropFirst(7))) : ROI(String($0))
        }
    }
}
/// The lengths of a test are told apart by the first word of their name.
final class HorosVolumeLengthROI: ROI { var volumeIdentifier: String? { name.split(separator: " ").first.map(String.init) } }

// MARK: The index

struct BrowserDatabaseSource {
    static let process = BrowserDatabaseSource()
    func database(of object: NSManagedObject?) -> DicomDatabase? { (object?.managedObjectContext as? SavingContext)?.database }
}
enum PreferenceName { case archiveReportsAndAnnotationsAsDICOMSR, capitalizedString }
/// The list shows the names with their first letters in capitals.
nonisolated(unsafe) var capitalizesNames = false
struct ReportNamePreference { let object: String }
extension PreferenceName { static let reportName = ReportNamePreference(object: "Report PDF") }
struct PreferencesSource {
    static let process = PreferencesSource()
    struct Values {
        subscript(_ name: PreferenceName) -> Bool { name != .capitalizedString || capitalizesNames }
        subscript(_ name: ReportNamePreference) -> ReportNamePreference? { name }
    }
    let preferences = Values()
}
typealias DatabasePreferences = PreferenceName

/// The actions the real context keeps for the save under way, and runs once it succeeded.
final class SavingContext: NSManagedObjectContext, @unchecked Sendable {
    weak var database: DicomDatabase?
    private var actions: [() -> Void] = []
    /// Fails the next save that deletes a study.
    var refusesMerge = false
    @objc(performAfterSuccessfulSave:) func perform(afterSuccessfulSave action: (() -> Void)!) { actions.append(action) }
    override func save() throws {
        if refusesMerge, deletedObjects.contains(where: { $0 is DicomStudy }) { throw CocoaError(.fileWriteOutOfSpace) }
        actions = []
        try super.save()
        actions.forEach { $0() }
        actions = []
    }
}
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ block: () -> Void) { block() }

final class DicomDatabase: NSObject, @unchecked Sendable {
    let baseDirPath: String!
    let managedObjectContext: NSManagedObjectContext!
    init(_ folder: String, _ context: SavingContext) {
        baseDirPath = folder; managedObjectContext = context
        super.init()
        context.database = self
    }
    init?(for context: NSManagedObjectContext!) {
        guard let database = (context as? SavingContext)?.database else { return nil }
        baseDirPath = database.baseDirPath; managedObjectContext = context
        super.init()
    }
    func dataDirPath() -> String! { baseDirPath + "/DATABASE" }
    func isLocal() -> Bool { true }
    func privateQueueIndependentDatabase() -> Any! { self }
    func uniquePathForNewDataFile(withExtension ext: String!) -> String! {
        uids += 1
        return "\(baseDirPath!)/DATABASE/\(uids + 1000).\(ext!)"
    }
    func save(_ error: NSErrorPointer) -> Bool { (try? managedObjectContext.save()) != nil }
    func objects(withIDs ids: [Any]!) -> [Any]! { ids.compactMap { try? managedObjectContext.existingObject(with: $0 as! NSManagedObjectID) } }
    static func extractReportSR(_ path: String!, contentDate: Date!, error: NSErrorPointer) -> String! {
        let report = SRAnnotation(contentsOfFile: path)
        if let url = report?.reportURL() { return url }
        guard let document = report?.dataEncapsulated(), !document.isEmpty else { return nil }
        let folder = NSTemporaryDirectory() + ".horos-report-\(newUID())"
        try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try! document.write(to: URL(fileURLWithPath: folder + "/extracted.rtf"))
        return folder + "/extracted.rtf"
    }
}
func HorosReportsHaveSameContents(_ one: String?, _ other: String?) -> Bool { FileManager.default.contentsEqual(atPath: one ?? "", andPath: other ?? "") }
/// No file here is linked.
enum StudyReports { static func takeLinkedArchive(of study: DicomStudy, into database: DicomDatabase) throws -> Bool { false } }
enum IsiXDCMTKStructuredReportReader { static func canReadReport(atPath path: String) throws {} }
func HorosCleanReportExtractionParent(_ report: String) { rmdir((report as NSString).deletingLastPathComponent) }
extension FileManager {
    func tmpDirectoryPathInTmp() -> String {
        let folder = NSTemporaryDirectory() + "directory-\(newUID())"
        try! createDirectory(atPath: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// Asked for the ROIs of an image that is not DICOM alone.
enum RestrictedUnarchiver { static func unarchiveROIs(with data: Data?) -> NSArray? { nil } }

@objc(DicomAlbum) final class DicomAlbum: NSManagedObject {
    @NSManaged var name: String!
    @NSManaged var smartAlbum: NSNumber!
    @objc(addStudiesObject:) @NSManaged func addStudiesObject(_ study: DicomStudy!)
}
@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var pathString: String!
    @NSManaged var comment: String!
    @NSManaged var date: Date!
    @NSManaged var series: DicomSeries!
    @NSManaged var frameID: NSNumber!
    @NSManaged var compressedSopInstanceUID: Data!
    @objc func sopInstanceUID() -> String! { compressedSopInstanceUID.map { String(decoding: $0, as: UTF8.self) } }
    @objc(extension) var fileExtension: String { "dcm" }
    func srPath() -> String! { nil }
    /// The files here are DICOM.
    var roiFileName: String? { nil }
    var roiFilePath: String? { nil }
    /// The mark the application merges two series of its own with.
    @objc func setInDatabaseFolder(_ isIn: NSNumber!) {}
    /// A linked file is named by its whole path.
    @objc func inDatabaseFolder() -> NSNumber! { NSNumber(value: !pathString.hasPrefix("/")) }
    func takeDatabaseFile(named name: String, in series: NSManagedObject?) { pathString = name }
    @objc func completePath() -> String! { pathString.hasPrefix("/") ? pathString : (managedObjectContext as! SavingContext).database!.baseDirPath + "/DATABASE/" + pathString }
    /// The files only the server of a shared database has, by the path of their copy here.
    nonisolated(unsafe) static var onServer: [String: [String: Any]] = [:]
    @objc func completePathResolved() -> String! {
        let path = completePath()!
        if let file = Self.onServer.removeValue(forKey: path) { _ = File.write(file, path) }
        return path
    }
    override func validateForDelete() throws {
        try super.validateForDelete()
        let path = completePath()!
        (managedObjectContext as! SavingContext).perform(afterSuccessfulSave: { try? FileManager.default.removeItem(atPath: path) })
    }
}
@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var id: NSNumber!
    @NSManaged var name: String!
    @NSManaged var seriesSOPClassUID: String!
    @NSManaged var seriesDICOMUID: String!
    @NSManaged var modality: String!
    @NSManaged var date: Date!
    @NSManaged var study: DicomStudy!
    @NSManaged var images: Set<AnyHashable>!
    func sortedImages() -> [Any]! { Array(images) }
}
/// The most recent last; the application's also looks at the number of the file.
enum ArchivedSRImages {
    static func sortedOldestFirst(_ images: [Any]?) -> [Any] { (images as! [DicomImage]).sorted { $0.date < $1.date } }
}
final class FilesInOrder: NSSet, @unchecked Sendable {
    private var paths: [String] = []
    convenience init(_ paths: [String]) { self.init(); self.paths = paths }
    override var count: Int { paths.count }
    override func member(_ object: Any) -> Any? { paths.first { $0 == object as? String } }
    override func objectEnumerator() -> NSEnumerator { (paths as NSArray).objectEnumerator() }
    override var allObjects: [Any] { paths }
}
enum ReportArchiveIndexing { static func indexing(_ path: String?, _ body: () -> Void) { body() } }
/// The identities the accounts of the web portal are told of, whose links are in test-web-portal-links-follow-studies.py.
enum PortalLinkFollowing {
    nonisolated(unsafe) static var followed: [String] = []
    static func follow(_ changes: [StudyIdentityChange], savedIn context: NSManagedObjectContext?) {
        followed += changes.map { "\($0.former.studyUID) \($0.former.patientUID) -> \($0.current.studyUID) \($0.current.patientUID)" + (context?.hasChanges == false ? "" : ", not saved") }
    }
}
extension StudyIdentity { init?(of study: DicomStudy) { self.init(studyUID: study.studyInstanceUID, patientUID: study.patientUID) } }
@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    private static let reportArchive = StudyArchiveGate()
    func tellReportArchive(failed: Bool) {}
    @NSManaged var studyInstanceUID: String!
    @NSManaged var patientID: String!
    @NSManaged var patientUID: String!
    @NSManaged var dateOfBirth: Date!
    @NSManaged var studyName: String!
    @NSManaged var id: String!
    @NSManaged var accessionNumber: String!
    @NSManaged var referringPhysician: String!
    @NSManaged var patientSex: String!
    @NSManaged var date: Date!
    @NSManaged var hasDICOM: NSNumber!
    private var dicomTimeCache: NSNumber?, cachedModalites: NSString?, numberOfImagesWhenCachedModalities = 0
    static func displaySeries(withSOPClassUID uid: String?, andSeriesDescription name: String?) -> Bool { uid == ctClass || uid == pdfClass }
    @NSManaged var lockedStudy: NSNumber!
    @NSManaged var stateText: NSNumber!
    @NSManaged var note: String!
    @NSManaged var comment: String!
    @NSManaged var comment2: String!
    @NSManaged var comment3: String!
    @NSManaged var comment4: String!
    @NSManaged var albums: NSSet!
    /// What each annotations SR written says.
    nonisolated(unsafe) static var annotationsArchived: [String] = []
    nonisolated(unsafe) static var hasAnnotationsSR = false
    func annotationsSRImage() -> DicomImage! { Self.hasAnnotationsSR ? allImages.first : nil }
    func archiveAnnotationsAsDICOMSR() {
        Self.annotationsArchived.append("\(studyInstanceUID!) \(stateText?.intValue ?? 0) \(comment ?? "-") \(albumNames)\(managedObjectContext!.hasChanges ? " unsaved" : "")")
    }
    /// The report of the ROIs of `image`, among those of the study.
    func roiPath(forImage image: DicomImage!, inArray reports: NSArray? = nil) -> String! {
        ((reports as? [DicomImage]) ?? Array(roiSRSeries()?.images as? Set<DicomImage> ?? [])).map { $0.completePath()! }
            .first { File.read($0)?["ref"] as? String == image.sopInstanceUID() }
    }
    var allImages: [DicomImage] { (series.allObjects as! [DicomSeries]).flatMap { $0.images as! Set<DicomImage> } }
    var albumNames: [String] { (albums.allObjects as! [DicomAlbum]).map(\.name).sorted() }
    /// The files are in no order: a test asks for one, and for its reverse.
    nonisolated(unsafe) static var listsLatestFileFirst = false
    func paths() -> NSSet! {
        let paths = allImages.map { $0.completePath()! }.sorted()
        return FilesInOrder(Self.listsLatestFileFirst ? paths.reversed() : paths)
    }
    func archivedSRReferenceImage() -> DicomImage! { allImages.first { $0.series.seriesSOPClassUID == ctClass } }

    static func convertReport(atPath report: String?, toPdfAtPath pdf: String?) throws {
        guard let report, let text = try? String(contentsOfFile: report, encoding: .utf8), !text.contains("UNCONVERTIBLE") else {
            throw StudyDocumentError.failed("no PDF")
        }
        try ("PDF of " + text).write(toFile: pdf!, atomically: true, encoding: .utf8)
    }
    /// A file whose patient is another is filed apart from the study.
    nonisolated(unsafe) static var filesApart = false
MEMBERS
}
HELPERS

/// The indexer: a file goes to the study with its Study Instance UID and its
/// patient, made when there is none, and to the image with its SOP Instance UID.
/// All the reports of the study, among which it finds that of the image: test-selection-marked-images.py has the index.
struct StudyROIReports {
    mutating func reports(of image: DicomImage) -> [DicomImage]? { image.series?.study?.roiSRSeries()?.images?.compactMap { $0 as? DicomImage } }
}
enum Ingest { case generated, generatedQuiet }
struct DatabaseIngest {
    static let process = DatabaseIngest()
    nonisolated(unsafe) static var refusesPDF = false
    @discardableResult func index(_ paths: [Any]?, preset: Ingest, in database: DicomDatabase) -> [Any]? {
        if Self.refusesPDF, File.read(paths!.first as? String)?["pdf"] != nil { return [] }
        let context = database.managedObjectContext!
        let images = (paths as! [String]).map { path -> DicomImage in
            let file = File.read(path)!
            let request = NSFetchRequest<DicomStudy>(entityName: "Study")
            request.predicate = NSPredicate(format: "studyInstanceUID == %@", file["study"] as! String)
            let patientUID = File.patientUID(file)
            let study = try! context.fetch(request).first { ImportMatching.isSamePatient(file: patientUID, study: $0.patientUID) } ?? {
                let made = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
                made.studyInstanceUID = file["study"] as? String; made.name = file["patient"] as? String; made.patientID = file["id"] as? String
                made.patientUID = patientUID
                made.dateOfBirth = (file["birth"] as? String).flatMap { StoredBirthDate.midnight(of: $0, in: .current) }
                made.hasDICOM = true; made.modality = File.modality(file); made.numberOfImages = 0
                return made
            }()
            let series = file["series"] as! String, number = Int(series.prefix { $0 != " " })!, name = String(series.drop { $0 != " " }.dropFirst())
            let row = (study.series?.allObjects as? [DicomSeries])?.first { $0.id.intValue == number && $0.name == name } ?? {
                let made = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context) as! DicomSeries
                made.id = NSNumber(value: number); made.name = name; made.seriesSOPClassUID = file["class"] as? String; made.study = study
                made.modality = File.modality(file); made.date = file["date"] as? Date
                return made
            }()
            let image = (row.images as! Set<DicomImage>).first { $0.sopInstanceUID() == file["sop"] as? String }
                ?? NSEntityDescription.insertNewObject(forEntityName: "Image", into: context) as! DicomImage
            image.compressedSopInstanceUID = Data((file["sop"] as! String).utf8)
            // The report of the ROIs of an image names it by its instance and its frame.
            image.comment = (file["ref"] as? String).map { $0 + "-0" }
            image.pathString = (path as NSString).lastPathComponent; image.date = file["date"] as? Date
            image.series = row
            return image
        }
        try! context.save()
        return images.map(\.objectID)
    }
}
struct GeneratedSeriesImport {
    static let process = GeneratedSeriesImport()
    func add<Indexed>(into database: DicomDatabase, at path: String? = nil, writing write: (String) -> String?,
                      indexing index: (String, DicomDatabase) -> Indexed) -> Indexed? {
        write(path ?? database.uniquePathForNewDataFile(withExtension: "dcm")).map { index($0, database) }
    }
}

func NSLog(_ format: StaticString, _ arguments: (any CVarArg)?...) {}

// MARK: Exceptions, which nothing here raises

enum HorosObjCException {
    @discardableResult static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    static func synchronized(_ object: Any, _ body: () -> Void) { body() }
    static func logged(_ function: String, stack: Bool, _ body: () -> Void) { body() }
    static func throwing<T, Failure: Error>(_ failure: (NSException) -> Failure, _ body: () throws -> T) throws -> T { try body() }
}
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) { print("raised: \(exception)") }

// MARK: The window

let HorosAlertDefaultResponse = 1, HorosAlertAlternateResponse = 0, HorosAlertOtherResponse = -1
@MainActor enum HorosAlertPanel {
    static var answers: [Int] = []
    static var questions: [String] = []
    static var errors: [String] = []
    static var whileAsking: (() -> Void)?
    @discardableResult static func runInformational(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        questions.append(message)
        whileAsking?()
        return answers.removeFirst()
    }
    @discardableResult static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        errors.append(message)
        return 1
    }
}
extension UserDefaults {
    static func dateFormatter() -> DateFormatter? { let made = DateFormatter(); made.dateFormat = "yyyy"; made.timeZone = TimeZone(identifier: "UTC"); return made }
}
enum ViewerController {
    @MainActor static var closes = 0
    @MainActor static func closeAllWindows() { closes += 1 }
    static func volumeLengthArchiveROIs(atPath path: String?) -> [Any] { ROI.unarchive(SRAnnotation.roi(fromDICOM: path)) }
    static func areROIsArraysIdentical(_ one: NSArray, with other: NSArray) -> Bool { ROI.archive(one as! [Any]) == ROI.archive(other as! [Any]) }
}
@MainActor final class WaitRendering { init?(_ text: String) {}; func showWindow(_ sender: Any?) {}; func close() {} }
IDENTITY
enum PatientIdentityChoice {
    @MainActor static func runUnifyAlert(for studies: [NSObject], preferred: NSObject, chosen: inout NSObject?) -> Int { HorosAlertPanel.answers.removeFirst() }
    static func study(_ study: NSObject, hasIdentityOf other: NSObject) -> Bool { StudyMerge.PatientIdentity(of: study) == .init(of: other) }
}
class DCMTKQueryNode: NSObject { var nameValue: String? }
func rowValue(_ item: Any?, _ key: String) -> Any? { (item as? NSObject)?.value(forKey: key) }
func isRowType(_ item: Any?, _ type: String) -> Bool { type == "Series" ? item is DicomSeries : item is DicomStudy }
@MainActor final class MyOutlineView: NSOutlineView {
    /// The selected rows: studies, or series.
    var studies: [NSObject] = []
    var destination = 0
    override var selectedRowIndexes: IndexSet { IndexSet(studies.indices) }
    override var selectedRow: Int { destination }
    override func item(atRow row: Int) -> Any? { studies[row] }
    override func scrollRowToVisible(_ row: Int) {}
}
enum OutlineSelectionRestore { static func select(_ item: Any?, in outline: MyOutlineView, extending: Bool) {} }
/// The reports the browser checks at each activation.
@MainActor final class OpenReports {
    var watched: Set<NSManagedObjectID> = []
    func watch(_ study: DicomStudy) { watched.insert(study.objectID) }
    func forget(_ study: DicomStudy) { watched.remove(study.objectID) }
}
@MainActor final class BrowserController {
    let horos_databaseOutline: MyOutlineView? = MyOutlineView()
    var horos_databaseIvar: DicomDatabase?
    var database: DicomDatabase? { horos_databaseIvar }
    var horos_matrixViewArray: [Any]?
    var horos_oMatrix: NSMatrix?
    let horos_reportFilesToCheck: OpenReports? = OpenReports()
    func studyOfRow(_ item: Any?) -> Any? { (item as? DicomSeries)?.study ?? item }
    func outlineViewRefresh() {}
    func refreshMatrix(_ sender: Any?) {}
    func refreshPACSOnDemandResults(_ sender: Any?) {}
    func refreshAlbums() {}
    func updateReportToolbarIcon(_ note: Notification!) {}
    nonisolated static func encryptFileOrFolder(_ path: String!, inZIPFile zip: String!, password: String!, deleteSource: Bool, showGUI: Bool) {
        try? FileManager.default.copyItem(atPath: path, toPath: zip)
    }
}
'''

main = r'''
import AppKit
import CoreData
import IsiXDICOMFile
import IsiXDatabase

var failed = false
var scenario = ""
@MainActor func check(_ value: Bool, _ what: @autoclosure () -> String) {
    if !value { print("failed: \(scenario): \(what())"); failed = true }
}
let model = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))!
let files = FileManager.default

@MainActor final class World {
    let database: DicomDatabase, context: SavingContext, browser = BrowserController()
    let base: String
    init(_ name: String) {
        scenario = name
        base = CommandLine.arguments[1] + "/" + name.replacingOccurrences(of: "/", with: "-")
        for folder in ["REPORTS", "DATABASE"] { try! files.createDirectory(atPath: base + "/" + folder, withIntermediateDirectories: true) }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: base + "/Database.sql"))
        context = SavingContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        database = DicomDatabase(base, context)
        browser.horos_databaseIvar = database
        HorosAlertPanel.answers = []; HorosAlertPanel.questions = []; HorosAlertPanel.errors = []
        DicomStudy.annotationsArchived = []; DicomStudy.hasAnnotationsSR = false; DicomStudy.filesApart = false; DicomStudy.listsLatestFileFirst = false; capitalizesNames = false; DatabaseIngest.refusesPDF = false; refusesEdits = false; refusingCharacterSet = nil
    }
    func album(_ name: String, _ studies: DicomStudy...) {
        let album = NSEntityDescription.insertNewObject(forEntityName: "Album", into: context) as! DicomAlbum
        album.name = name; album.smartAlbum = false
        studies.forEach { album.addStudiesObject($0) }
        try! context.save()
    }
    /// A study with one CT image and, with `report`, its document, attached and archived as the application does.
    func study(_ uid: String, report: String? = nil, patient: String = "DOE JANE", id: String? = "42", birth: String? = nil) -> DicomStudy {
        let path = database.uniquePathForNewDataFile(withExtension: "dcm")!
        _ = File.write((["study": uid, "sop": newUID(), "series": "1 CT", "class": ctClass, "patient": patient, "id": id, "birth": birth, "date": Date(timeIntervalSince1970: 1000)] as [String: Any?]).compactMapValues { $0 }, path)
        let ids = DatabaseIngest.process.index([path], preset: .generated, in: database)!
        let study = (database.objects(withIDs: ids)[0] as! DicomImage).series.study!
        study.studyName = "Chest " + uid; study.date = Date(timeIntervalSince1970: 0)
        if let report { attach(report, to: study) }
        try! context.save()
        return study
    }
    /// A study with one series of `modality`, of `day`; its images are not counted yet.
    func study(_ uid: String, modality: String, day: Date) -> DicomStudy {
        let path = database.uniquePathForNewDataFile(withExtension: "dcm")!
        _ = File.write(["study": uid, "sop": newUID(), "series": "7 " + modality, "class": modality == "SR" ? srClass : ctClass, "modality": modality,
                        "patient": "DOE JANE", "id": "42", "studyID": "1", "description": "Exam", "date": day], path)
        let study = (database.objects(withIDs: DatabaseIngest.process.index([path], preset: .generated, in: database)!)[0] as! DicomImage).series.study!
        study.studyName = "Exam " + uid; study.date = day
        study.setPrimitiveValue(modality, forKey: "modality")
        try! context.save()
        return study
    }
    /// Another CT series of one image in a study.
    func series(_ number: Int, of study: DicomStudy) -> DicomSeries {
        let path = database.uniquePathForNewDataFile(withExtension: "dcm")!
        _ = File.write((["study": study.studyInstanceUID!, "sop": newUID(), "series": "\(number) CT", "class": ctClass, "patient": FiledStudy(study).patientName!, "id": study.patientID!,
                         "birth": PatientUIDRule.birthDate(inUID: study.patientUID), "date": Date(timeIntervalSince1970: 1000)] as [String: Any?]).compactMapValues { $0 }, path)
        return (database.objects(withIDs: DatabaseIngest.process.index([path], preset: .generated, in: database)!)[0] as! DicomImage).series
    }
    func attach(_ report: String, to study: DicomStudy) {
        if report.hasPrefix("http") { study.reportURL = report; return }
        let path = base + "/REPORTS/" + study.studyInstanceUID + ".rtf"
        edit(path, report)
        study.reportURL = path
    }
    /// Each edit is later than what was written before it.
    private var edits = 0.0
    func edit(_ path: String, _ text: String) {
        edits += 10
        try! text.write(toFile: path, atomically: true, encoding: .utf8)
        try! files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10_000 + edits)], ofItemAtPath: path)
    }
    var studies: [DicomStudy] { try! context.fetch(NSFetchRequest<DicomStudy>(entityName: "Study")) }
    func expectMergeRefused(_ selection: [NSObject]) {
        browser.horos_databaseOutline!.studies = selection
        let closes = ViewerController.closes
        HorosAlertPanel.answers = [cancel]
        StudyMergeJob(browser: browser).mergeSelectedStudies()
        check(HorosAlertPanel.questions.isEmpty && ViewerController.closes == closes, "a refused merge asked or closed a viewer")
    }
    func expectNoUnification(_ selection: [NSObject]) {
        browser.horos_databaseOutline!.studies = selection
        browser.horos_databaseOutline!.destination = 0
        let closes = ViewerController.closes
        HorosAlertPanel.answers = [cancel]
        StudyMergeJob(browser: browser).unifySelectedStudies()
        check(HorosAlertPanel.answers == [cancel] && ViewerController.closes == closes,
              "a single identity prompted for unification or closed a viewer")
    }
    /// Unify the index first, leaving the original files for a later merge.
    func unify(_ studies: [DicomStudy], keeping destination: Int) {
        browser.horos_databaseOutline!.studies = studies
        browser.horos_databaseOutline!.destination = destination
        HorosAlertPanel.answers = [only]
        StudyMergeJob(browser: browser).unifySelectedStudies()
        check(HorosAlertPanel.answers.isEmpty && studies.allSatisfy {
            PatientIdentityChoice.study($0, hasIdentityOf: studies[destination])
        }, "unification did not give the studies one identity")
    }
    /// Merges the studies into the one at `destination`, with the answers given.
    func merge(_ studies: [DicomStudy], into destination: Int, _ answers: Int...) {
        browser.horos_databaseOutline!.studies = studies
        browser.horos_databaseOutline!.destination = destination
        HorosAlertPanel.answers = answers
        func identity(_ study: DicomStudy) -> String { "\(study.studyInstanceUID!) \(study.patientUID!)" }
        let kept = studies[destination], others = studies.filter { $0 !== kept }.map(\.objectID)
        let former = studies.filter { $0 !== kept }.map { "\(identity($0)) -> \(identity(kept))" }
        PortalLinkFollowing.followed = []
        StudyMergeJob(browser: browser).mergeSelectedStudies()
        check(HorosAlertPanel.answers.isEmpty, "a question was not asked")
        let followed = self.studies.contains { others.contains($0.objectID) } ? [] : Set(former)
        check(Set(PortalLinkFollowing.followed) == followed, "the accounts of the web portal are told of \(PortalLinkFollowing.followed), not \(followed)")
    }
    /// Merges the series as the list does, into the last one, with the answers given.
    func mergeSeries(_ series: [DicomSeries], _ answers: Int...) {
        browser.horos_databaseOutline!.studies = series
        browser.horos_databaseOutline!.destination = 0
        HorosAlertPanel.answers = answers
        StudyMergeJob(browser: browser).mergeSelectedStudies()
        check(HorosAlertPanel.answers.isEmpty, "a question was not asked")
    }
    /// The index and every file, for what must not change.
    var state: [String] {
        context.reset()
        let rows = studies.flatMap { study -> [String] in
            let values = ["studyInstanceUID", "reportURL", "lockedStudy", "stateText", "note", "comment", "comment2", "comment3", "comment4"].map { key in
                study.willAccessValue(forKey: key); defer { study.didAccessValue(forKey: key) }
                return "\(study.primitiveValue(forKey: key) ?? "-")"
            }
            return ["\(values) \(study.albumNames)"] + study.allImages.map { "\(study.studyInstanceUID!) \($0.series.name!) \($0.sopInstanceUID()!) \($0.pathString!)" }
        }
        let kept = ["REPORTS", "DATABASE"].flatMap { folder in
            try! files.contentsOfDirectory(atPath: base + "/" + folder).map { "\(folder)/\($0) \(files.contents(atPath: base + "/\(folder)/\($0)")!.hashValue)" }
        }
        return (rows + kept).sorted()
    }
}
func text(_ path: String?) -> String? { path.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } }
extension DicomStudy {
    var reports: [DicomImage] { allImages.filter { $0.series.name == "OsiriX Report SR" } }
    var archived: [String] { reports.map { (File.read($0.completePath())?["document"] as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "empty" }.sorted() }
    var pdfs: [String] { allImages.compactMap { File.read($0.completePath())?["pdf"] as? String }.sorted() }
}
let both = HorosAlertDefaultResponse, only = HorosAlertAlternateResponse, cancel = HorosAlertOtherResponse
/// The answers of the two ways to merge one study into another.
let ways: [(name: String, answers: [Int])] = [("Database only", [only]), ("Database & DICOM", [both, HorosAlertDefaultResponse])]
extension World {
    func merge(_ studies: [DicomStudy], into destination: Int, way: [Int]) {
        way.count == 1 ? merge(studies, into: destination, way[0]) : studies.count == 2 ? merge(studies, into: destination, way[0], way[1])
            : merge(studies, into: destination, way[0], way[1], way[1])
    }
}

// --- the ROIs of the images after a merge ---
extension World {
    /// What the ROI reports of the merged studies hold, by image.
    func rois(_ study: DicomStudy) -> [String: [String]] {
        Dictionary(grouping: study.allImages.filter { $0.series.name == "OsiriX ROI SR" }.compactMap { File.read($0.completePath()) }) { $0["ref"] as! String }
            .mapValues { $0.map { String(decoding: $0["document"] as! Data, as: UTF8.self) }.sorted() }
    }
    /// Saves the ROIs of `image` as a viewer does; false when they are said not to be.
    func draw(_ rois: [String], on image: DicomImage) -> Bool {
        let store = ViewerROIArchiveStore(images: [image], database: database, ingest: .process), reference = ViewerROIArchiveStore.reference(of: image)
        guard let destination = store.destination(of: reference) else { return false }
        do { store.index([try store.write(ROI.archive(rois.map(ROI.init)), to: destination, of: reference)]) } catch { return false }
        return true
    }
    /// Saves the length across slices drawn from `image`, or its removal; false when it is said not to be.
    func measure(_ length: String?, on image: DicomImage) -> Bool {
        let saved = ViewerVolumeLengths.save([length.map(HorosVolumeLengthROI.init)].compactMap { $0 }, anchors: [("L", image)], stored: [:], anchorPaths: nil)
        DatabaseIngest.process.index(saved.written, preset: .generated, in: database)
        return saved.failed.isEmpty
    }
}
for (way, answers) in ways {
    for destination in [0, 1] {
        for owners in [[0], [0, 1]] {
            let w = World("\(way), ROIs of \(owners.count) studies, into \(destination)")
            let studies = [w.study("1.2.1"), w.study("1.2.2")], images = studies.map { $0.allImages[0] }, uids = images.map { $0.sopInstanceUID()! }
            for owner in owners { check(w.draw(["drawn before"], on: images[owner]), "the ROIs were not saved before the merge") }
            w.merge(studies, into: destination, way: answers)
            let merged = studies[destination]
            var expected = Dictionary(uniqueKeysWithValues: owners.map { (uids[$0], ["drawn before"]) })
            func holds(_ what: String) {
                check(w.studies.count == 1, "\(what): \(w.studies.count) studies in the list")
                check(w.rois(merged) == expected, "\(what): the merged study holds \(w.rois(merged)), not \(expected)")
            }
            holds("merged")
            for (index, image) in images.enumerated() {
                for (what, rois) in [("changed", ["changed", "added"]), ("deleted", []), ("drawn again", ["drawn again"])] {
                    check(w.draw(rois, on: image), "\(what): not saved")
                    expected[uids[index]] = [rois.joined(separator: "\n")]
                    holds("\(what), image \(index)")
                }
            }
        }
        // The first save after the merge is that of a length, or of contours converted to ROIs.
        for (name, save) in [("a length across slices", { w, image in w.measure("L 12 mm", on: image) }),
                             ("the ROIs of contours", { w, image in
                                 let path = image.series.study.roiPath(forImage: image)!
                                 _ = SRAnnotation.archiveROIs(asDICOM: [ROI("drawn before"), HorosVolumeLengthROI("L 12 mm")], toPath: path, forImage: image)
                                 DatabaseIngest.process.index([path], preset: .generated, in: w.database)
                                 return true
                             })] as [(String, (World, DicomImage) -> Bool)] {
            let w = World("\(way), \(name), into \(destination)")
            let studies = [w.study("1.2.1"), w.study("1.2.2")], images = studies.map { $0.allImages[0] }
            for image in images { _ = w.draw(["drawn before"], on: image) }
            w.merge(studies, into: destination, way: answers)
            for image in images {
                check(save(w, image), "not saved")
                check(w.rois(studies[destination])[image.sopInstanceUID()] == ["drawn before\nlength L 12 mm"], "the merged study holds \(w.rois(studies[destination]))")
                check(w.measure(nil, on: image) && w.rois(studies[destination])[image.sopInstanceUID()] == ["drawn before"], "the length was not deleted")
            }
            check(w.studies.count == 1, "\(w.studies.count) studies in the list")
        }
    }
}
extension World {
    /// Has the ROI report of `study` be a link to a file in a folder of somebody else, which it answers.
    func link(_ study: DicomStudy) -> String {
        let report = study.allImages.first { $0.series.name == "OsiriX ROI SR" }!
        let theirs = base + "/THEIRS", file = theirs + "/roi.dcm"
        try! files.createDirectory(atPath: theirs, withIntermediateDirectories: true)
        try! files.moveItem(atPath: report.completePath(), toPath: file)
        try! files.setAttributes([.posixPermissions: 0o444, .modificationDate: Date(timeIntervalSince1970: 5000)], ofItemAtPath: file)
        report.pathString = file
        try! context.save()
        return file
    }
}
/// What a file is: its bytes, its mode, its date and its inode.
@MainActor func state(of file: String) -> [String] {
    let attributes = try! files.attributesOfItem(atPath: file)
    return [files.contents(atPath: file)!.base64EncodedString()] + [FileAttributeKey.posixPermissions, .modificationDate, .systemFileNumber].map { "\(attributes[$0]!)" }
}
for (name, isMerged) in [("a linked ROI report", false), ("a linked ROI report, after a merge", true)] {
    let edits: [(String, (World, DicomImage) -> Bool, [String])] = [("changed", { $0.draw(["changed", "added"], on: $1) }, ["changed\nadded"]),
                 ("deleted", { $0.draw([], on: $1) }, [""]), ("a length", { $0.measure("L 12 mm", on: $1) }, ["drawn there\nlength L 12 mm"])]
    for (what, edit, expected) in edits {
        let w = World("\(name), \(what)")
        var study = w.study("1.2.1")
        let image = study.allImages[0], uid = image.sopInstanceUID()!
        check(w.draw(["drawn there"], on: image), "the ROIs were not saved")
        let file = w.link(study), before = state(of: file)
        if isMerged {
            let other = w.study("1.2.2")
            w.merge([study, other], into: 1, only)
            study = other
        }
        check(edit(w, image), "not saved")
        check(state(of: file) == before, "the linked file was written")
        w.context.reset()
        study = w.studies[0]
        check(w.studies.count == 1 && w.rois(study) == [uid: expected], "\(w.studies.count) studies, ROIs \(w.rois(study))")
        let own = study.allImages.first { $0.series.name == "OsiriX ROI SR" }!.completePath()!
        check(own.hasPrefix(w.base + "/DATABASE/"), "the report is \(own)")
        // The next edit goes over the copy.
        check(w.draw(["again"], on: study.allImages.first { $0.sopInstanceUID() == uid }!), "not saved again")
        check(w.rois(study) == [uid: ["again"]] && study.allImages.first { $0.series.name == "OsiriX ROI SR" }!.completePath() == own && state(of: file) == before,
              "saved again: \(w.rois(study))")
    }
}
do {
    let w = World("a linked ROI report that cannot be copied")
    let study = w.study("1.2.1"), image = study.allImages[0]
    _ = w.draw(["drawn there"], on: image)
    let file = w.link(study), before = state(of: file), folder = w.database.dataDirPath()!
    try! files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
    check(!w.draw(["changed"], on: image) && !w.measure("L 12 mm", on: image), "a report that was not written was said to be")
    try! files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
    check(state(of: file) == before && w.rois(study) == [image.sopInstanceUID(): ["drawn there"]], "the linked report changed: \(w.rois(study))")
    check(w.draw(["changed"], on: image) && w.rois(study) == [image.sopInstanceUID(): ["changed"]] && state(of: file) == before, "the next attempt did not save: \(w.rois(study))")
}
do {
    let w = World("a ROI report that cannot be changed")
    let studies = [w.study("1.2.1"), w.study("1.2.2")], image = studies[0].allImages[0]
    _ = w.draw(["drawn before"], on: image)
    w.merge(studies, into: 1, only)
    let before = w.rois(studies[1])
    refusesEdits = true
    check(!w.draw(["changed"], on: image) && !w.measure("L 12 mm", on: image), "a report that was not written was said to be")
    check(w.studies.count == 1 && w.rois(studies[1]) == before, "\(w.studies.count) studies, ROIs \(w.rois(studies[1]))")
    refusesEdits = false
    check(w.draw(["changed"], on: image) && w.studies.count == 1 && w.rois(studies[1]) == [image.sopInstanceUID(): ["changed"]], "the next attempt did not save: \(w.rois(studies[1]))")
}

for (way, answers) in ways {
    // --- one report, whichever study stays ---
    for reported in [0, 1] {
        let w = World("\(way), report of the \(reported == 0 ? "study that goes" : "study that stays")")
        let a = w.study("1.2.1", report: reported == 0 ? "THE REPORT" : nil), b = w.study("1.2.2", report: reported == 1 ? "THE REPORT" : nil)
        w.browser.horos_reportFilesToCheck!.watch(a)
        w.merge([a, b], into: 1, way: answers)
        check(w.studies.count == 1 && b.allImages.count == 3, "the studies were not merged: \(b.allImages.count) images")
        check(text(b.reportURL) == "THE REPORT", "the merged study does not open the report: \(b.reportURL ?? "none")")
        check(b.archived == ["THE REPORT"], "the archive of the report does not hold it: \(b.archived)")
        check(b.pdfs.isEmpty && !HorosAlertPanel.questions[0].contains("PDF series"), "a single report was announced as two, or made a PDF")
        check(w.browser.horos_reportFilesToCheck!.watched == (reported == 0 ? [b.objectID] : []), "the wrong reports are checked at the activation")
        // The report is edited, and archived at the next activation.
        guard let report = b.reportURL else { continue }
        w.edit(report, "THE EDITED REPORT")
        b.archiveReportAsDICOMSR()
        check(b.archived == ["THE EDITED REPORT"] && b.reportImage()?.series?.study === b, "the edited report was not archived: \(b.archived)")
        check(w.studies.count == 1, "archiving the report brought back the study that was merged")
    }

    // --- two reports ---
    do {
        let w = World("\(way), two reports")
        let a = w.study("1.2.1", report: "THE FIRST"), b = w.study("1.2.2", report: "THE SECOND")
        let document = a.reportURL!
        w.merge([a, b], into: 1, way: answers)
        let question = HorosAlertPanel.questions[0]
        check(question.contains("DOE JANE / Chest 1.2.2 / 1970") && question.contains("PDF series"), "the question does not say which report stays: \(question)")
        check(text(b.reportURL) == "THE SECOND" && b.archived == ["THE SECOND"], "the report that stays is not its own: \(b.archived)")
        check(b.pdfs == ["PDF of THE FIRST"], "the other report is not a series of the study: \(b.pdfs)")
        check(!files.fileExists(atPath: document), "the document nothing opens any more stayed")
        w.edit(b.reportURL!, "THE SECOND, EDITED")
        b.archiveReportAsDICOMSR()
        check(b.archived == ["THE SECOND, EDITED"] && b.pdfs == ["PDF of THE FIRST"], "editing the report changed the other: \(b.archived) \(b.pdfs)")
        check(w.studies.count == 1, "a study came back")
    }

    // --- one document for two studies, as those of one order were given ---
    do {
        let w = World("\(way), one document for two studies")
        let a = w.study("1.2.1", report: "THE REPORT"), b = w.study("1.2.2")
        b.reportURL = a.reportURL
        try! w.context.save()
        w.merge([a, b], into: 1, way: answers)
        check(!HorosAlertPanel.questions[0].contains("PDF series") && b.pdfs.isEmpty, "one document was taken for two reports: \(b.pdfs)")
        check(text(b.reportURL) == "THE REPORT" && b.archived == ["THE REPORT"], "the document of the two went with one: \(b.archived)")
    }

    // --- three studies, the one that stays without a report ---
    do {
        let w = World("\(way), three studies")
        let a = w.study("1.2.1"), b = w.study("1.2.2", report: "THE SECOND"), c = w.study("1.2.3", report: "https://example.invalid/3")
        w.merge([a, b, c], into: 0, way: answers)
        check(HorosAlertPanel.questions[0].contains("Chest 1.2.2"), "the question does not name the report that stays")
        check(text(a.reportURL) == "THE SECOND" && a.archived == ["THE SECOND"], "the first report found is not the one that stays: \(a.archived)")
        check(a.pdfs == ["PDF of https://example.invalid/3"], "the address of the web report was lost: \(a.pdfs)")
    }

    // --- a report the study only has archived, as an earlier merge left it ---
    do {
        let w = World("\(way), a report only archived")
        let a = w.study("1.2.1", report: "THE FIRST"), b = w.study("1.2.2", report: "THE FORGOTTEN")
        b.setPrimitiveValue(nil, forKey: "reportURL")
        try! w.context.save()
        w.merge([a, b], into: 1, way: answers)
        check(text(b.reportURL) == "THE FIRST" && b.archived == ["THE FIRST"], "the report that can be opened is not the one that stays: \(b.archived)")
        check(b.pdfs == ["PDF of THE FORGOTTEN"], "the archived report was lost: \(b.pdfs)")
    }

    // --- two archives in one study, as a merge of two reported studies used to leave them ---
    for deleted in [false, true] {
        let w = World("\(way), an older archive\(deleted ? " beside that of a deleted report" : "")")
        let a = w.study("1.2.1", report: "THE FIRST"), b = w.study("1.2.2", report: "THE SECOND"), c = w.study("1.2.3", report: "THE FORGOTTEN")
        let forgotten = c.reports[0]
        forgotten.date = Date(timeIntervalSince1970: 1)
        forgotten.series.study = a
        c.setPrimitiveValue(nil, forKey: "reportURL")
        w.context.delete(c)
        if deleted {
            try! files.removeItem(atPath: a.reportURL)
            a.reportURL = nil
        }
        try! w.context.save()
        check(a.archived == [deleted ? "empty" : "THE FIRST", "THE FORGOTTEN"].sorted(), "the scenario has not two archives: \(a.archived)")
        w.merge([a, b], into: 1, way: answers)
        check(b.archived == ["THE SECOND"], "the archive of the report that stays is not alone: \(b.archived)")
        check(b.pdfs == (deleted ? [] : ["PDF of THE FIRST"]) + ["PDF of THE FORGOTTEN"], "the older report was lost: \(b.pdfs)")
    }

    // --- the empty archive of a deleted report, newer than the report ---
    do {
        let w = World("\(way), a deleted report")
        let a = w.study("1.2.1", report: "THE FIRST"), b = w.study("1.2.2", report: "DELETED")
        try! files.removeItem(atPath: b.reportURL)
        b.reportURL = nil
        b.reports.first?.date = Date()
        try! w.context.save()
        check(b.archived == ["empty"], "the scenario has no empty archive: \(b.archived)")
        w.merge([a, b], into: 1, way: answers)
        check(text(b.reportURL) == "THE FIRST" && b.archived == ["THE FIRST"] && b.pdfs.isEmpty, "an empty archive stayed: \(b.archived)")
        check(!HorosAlertPanel.questions[0].contains("PDF series"), "a deleted report was announced")
    }
}

// --- the lock ---
for (locked, destination) in [(0, 1), (0, 0), (nil, 0), (nil, 1)] as [(Int?, Int)] {
    let w = World("lock of \(locked.map(String.init) ?? "none"), into \(destination)")
    let studies = [w.study("1.2.1"), w.study("1.2.2")]
    if let locked { studies[locked].lockedStudy = true }
    try! w.context.save()
    w.merge(studies, into: destination, only)
    // The images Delete leaves out.
    let refused = (studies[destination].allImages as NSArray).filtered(using: NSPredicate(format: "series.study.lockedStudy == YES"))
    check(refused.count == (locked == nil ? 0 : 2), "\(refused.count) of 2 images are locked")
}

// --- albums, state, note and comments ---
do {
    let w = World("annotations")
    let a = w.study("1.2.1"), b = w.study("1.2.2")
    w.album("Teaching", a); w.album("Both", a, b); w.album("Own", b)
    a.stateText = 3; a.note = "call back"; a.comment = "left"; a.comment3 = "contrast"; b.comment = "right"
    try! w.context.save()
    w.merge([a, b], into: 1, only)
    check(b.albumNames == ["Both", "Own", "Teaching"], "albums: \(b.albumNames)")
    check(b.stateText == 3 && b.note == "call back" && b.comment == "right - left" && b.comment2 == nil && b.comment3 == "contrast",
          "state \(b.stateText ?? -1), note \(b.note ?? "-"), comments \(b.comment ?? "-"), \(b.comment3 ?? "-")")
    check(DicomStudy.annotationsArchived == ["1.2.2 3 right - left [\"Both\", \"Own\", \"Teaching\"]"], "archived \(DicomStudy.annotationsArchived)")
}
do {
    let w = World("nothing annotated")
    w.merge([w.study("1.2.1"), w.study("1.2.2")], into: 0, only)
    check(DicomStudy.annotationsArchived.isEmpty, "annotations nobody made were archived")
    DicomStudy.hasAnnotationsSR = true
    w.merge([w.studies[0], w.study("1.2.3")], into: 0, only)
    check(DicomStudy.annotationsArchived.count == 1, "the annotations SR of another study can be read for those of this one")
}
do {
    let w = World("Unification of studies and series with one identity")
    let a = w.study("1.2.1"), b = w.study("1.2.2"), c = w.study("1.2.3", id: "43")
    let first = a.allImages[0].series!, second = w.series(2, of: a), third = b.allImages[0].series!
    try! w.context.save()
    w.expectNoUnification([a])
    w.expectNoUnification([a, b])
    w.expectNoUnification([a, first])
    w.expectNoUnification([first, second])
    w.expectNoUnification([first, third])
    w.expectNoUnification([first, b, second])
    check(!w.context.hasChanges && w.studies.count == 3, "an unnecessary unification changed the database")
    let different = c.allImages[0].series!
    w.browser.horos_databaseOutline!.studies = [a, third, different]
    HorosAlertPanel.answers = [only]
    StudyMergeJob(browser: w.browser).unifySelectedStudies()
    check(HorosAlertPanel.answers.isEmpty && c.patientID == a.patientID, "the last series needed unification")
    w.expectNoUnification([a, third, different])
    w.expectNoUnification([first, different])
}
do {
    let w = World("Mixed patients in the study list")
    let a = w.study("1.2.1"), b = w.study("1.2.2"), c = w.study("1.2.3", id: "43")
    let series = c.allImages[0].series!
    let paths = [a, b, c].map { $0.allImages[0].completePath()! }
    let original = paths.map { files.contents(atPath: $0) }
    w.expectMergeRefused([a, c])
    w.expectMergeRefused([a, b, c])
    w.expectMergeRefused([series, b])
    w.expectMergeRefused([a, b, series])
    w.expectMergeRefused([a, a.allImages[0].series!])
    w.expectMergeRefused([a, NSNull(), b])
    check(!w.context.hasChanges && w.studies.count == 3 && c.patientID == "43", "a refused merge changed the index")
    check(paths.map { files.contents(atPath: $0) } == original, "a refused merge changed the files")
    w.unify([a, b, c], keeping: 1)
    w.browser.horos_databaseOutline!.studies = [a, b, series]
    HorosAlertPanel.answers = [only]
    StudyMergeJob(browser: w.browser).mergeSelectedStudies()
    check(w.studies == [b] && b.allImages.count == 3, "the unified series did not bring its study")
}
do {
    let w = World("The identity changes during confirmation")
    let a = w.study("1.2.1"), b = w.study("1.2.2")
    HorosAlertPanel.whileAsking = { b.patientID = "43" }
    w.merge([a, b], into: 0, only)
    HorosAlertPanel.whileAsking = nil
    check(w.studies.count == 2, "confirmation allowed a merge across patients")
}
for (way, answers) in ways {
    let w = World("\(way), two patients unified before merging")
    let a = w.study("1.2.1", patient: "ROE JOHN"), b = w.study("1.2.2")
    a.comment = "left"
    try! w.context.save()
    w.expectMergeRefused([a, b])
    w.unify([a, b], keeping: 1)
    w.merge([a, b], into: 1, way: answers)
    check(b.comment == "left" && DicomStudy.annotationsArchived.count == 1, "archived \(DicomStudy.annotationsArchived)")
}

// --- studies that only the date of birth tells apart, and studies of one patient ---
for births in [["19600101", nil], [nil, "19600101"], ["19600101", "19700101"], ["19600101", "19600101"]] {
    let w = World("Database & DICOM, born \(births.map { $0 ?? "-" })")
    let moving = w.study("1.2.1", birth: births[0]), kept = w.study("1.2.2", birth: births[1]), image = moving.allImages[0]
    let uid = kept.patientUID!
    if births[0] != births[1] {
        w.expectMergeRefused([moving, kept])
        w.unify([moving, kept], keeping: 1)
    }
    w.merge([moving, kept], into: 1, both, HorosAlertDefaultResponse)
    func filed(_ what: String) {
        let files = kept.allImages.map { File.read($0.completePath())! }
        check(files.allSatisfy { File.patientUID($0) == uid }, "\(what), files of \(files.map(File.patientUID)), not \(uid)")
        check(files.allSatisfy { $0["otherNames"] == nil && $0["otherIDs"] == nil }, "\(what), a file keeps a former name or ID that is its own")
        check(w.studies.count == 1, "\(what), \(w.studies.count) studies in the list")
    }
    filed("merged")
    check(w.draw(["drawn after"], on: image) && w.rois(kept) == [image.sopInstanceUID(): ["drawn after"]], "the study holds the ROIs \(w.rois(kept))")
    filed("drawn on")
}

// --- a unification gives the date of birth too ---
for (way, answer) in [("Database only", only), ("Database & DICOM", both)] {
    for births in [["19500101", "19800101"], ["19500101", nil], [nil, "19800101"]] {
        let w = World("Unify, \(way), born \(births.map { $0 ?? "-" })")
        let study = w.study("1.2.1", patient: "DOE J", birth: births[0]), chosen = w.study("1.2.2", birth: births[1])
        func unify(_ what: String) {
            w.browser.horos_databaseOutline!.studies = [study, chosen]
            w.browser.horos_databaseOutline!.destination = 1
            HorosAlertPanel.answers = [answer]
            let former = study.patientUID!
            PortalLinkFollowing.followed = []
            StudyMergeJob(browser: w.browser).unifySelectedStudies()
            check(PortalLinkFollowing.followed == (former == chosen.patientUID ? [] : ["1.2.1 \(former) -> 1.2.1 \(chosen.patientUID!)"]),
                  "\(what), the accounts of the web portal are told of \(PortalLinkFollowing.followed)")
            w.context.refreshAllObjects()
            check(study.dateOfBirth.map { StoredBirthDate.text(of: $0, in: .current) } == births[1], "\(what), the index says born \(study.dateOfBirth?.description ?? "-")")
            check(study.patientUID == chosen.patientUID && study.name == "DOE JANE", "\(what), the index says \(study.patientUID!)")
            let file = File.read(study.allImages[0].completePath())!
            check(file["birth"] as? String == births[answer == both ? 1 : 0], "\(what), the file says born \(file["birth"] ?? "-")")
        }
        unify("unified")
        // As a unification used to leave it.
        study.dateOfBirth = births[0].flatMap { StoredBirthDate.midnight(of: $0, in: .current) }
        try! w.context.save()
        unify("unified again")
    }
}

// --- what is written after a study took another patient in the index alone ---
for merges in [false, true] {
    let w = World("\(merges ? "Merge" : "Unify") in the index alone, then ROIs and a merge of the files")
    let study = w.study("1.2.1", patient: "DOE J", birth: "19500101"), chosen = w.study("1.2.2", birth: "19800101"), image = study.allImages[0]
    let filed = merges ? chosen : study, before = files.contents(atPath: image.completePath())
    w.unify([study, chosen], keeping: 1)
    if merges { w.merge([study, chosen], into: 1, only) }
    let count = w.studies.count
    for rois in ["drawn after", "changed"] {
        check(w.draw([rois], on: image) && w.rois(filed) == [image.sopInstanceUID(): [rois]] && w.studies.count == count,
              "\(w.studies.count) studies, the image's holds the ROIs \(w.rois(filed))")
    }
    check(files.contents(atPath: image.completePath()) == before, "the file of the image changed")
    guard !merges else { continue }
    let other = w.study("1.2.3", patient: "ROE", birth: nil), moved = other.allImages[0]
    w.unify([other, study], keeping: 1)
    w.merge([other, study], into: 1, both, HorosAlertDefaultResponse)
    check(File.patientUID(File.read(moved.completePath())!) == study.patientUID, "the merged file is of \(File.patientUID(File.read(moved.completePath())!))")
}

// --- the name a study takes is the one stored, not the one shown ---
for capitalizes in [false, true] {
    for merges in [false, true] {
        for (way, answers) in merges ? ways : ways.map({ ($0.name, [$0.answers[0]]) }) {
            let w = World("\(merges ? "Merge" : "Unify"), \(way), names \(capitalizes ? "shown in capitals" : "shown as they are")")
            let study = w.study("1.2.1", patient: "SOUZA^ANA"), chosen = w.study("1.2.2", patient: "SILVA^Joao CARLOS"), image = study.allImages[0]
            let filed = merges ? chosen : study
            capitalizesNames = capitalizes
            if merges {
                w.unify([study, chosen], keeping: 1)
                w.merge([study, chosen], into: 1, way: answers)
            } else {
                w.browser.horos_databaseOutline!.studies = [study, chosen]
                w.browser.horos_databaseOutline!.destination = 1
                HorosAlertPanel.answers = answers
                StudyMergeJob(browser: w.browser).unifySelectedStudies()
            }
            for study in w.studies { check(FiledStudy(study).patientName == "SILVA^Joao CARLOS", "the name stored is \(FiledStudy(study).patientName ?? "-")") }
            check(w.draw(["drawn after"], on: image), "not saved")
            let report = filed.allImages.first { $0.series.name == "OsiriX ROI SR" }.flatMap { File.read($0.completePath()) }
            check(report?["patient"] as? String == "SILVA^Joao CARLOS", "the report of ROIs is of \(report?["patient"] ?? "-")")
            if way == ways[1].name {
                let file = File.read(image.completePath())!
                check(file["patient"] as? String == "SILVA^Joao CARLOS" && file["otherNames"] as? String == "SOUZA^ANA", "the file says \(file)")
            }
        }
    }
}

// --- the DICOM PDF of the report, which copies a file that may say another patient ---
extension World {
    /// As the validation of a report, and "Convert to DICOM PDF", make it.
    func reportPDF(of study: DicomStudy) -> [String: Any]? {
        let pdf = base + "/report.pdf"
        try! DicomStudy.convertReport(atPath: study.reportURL, toPdfAtPath: pdf)
        var written: String?
        _ = GeneratedSeriesImport.process.add(into: database, writing: { path in
            try! study.encapsulateReportPDF(atPath: pdf, toDicomAtPath: path)
            written = path
            return path
        }, indexing: { path, database in DatabaseIngest.process.index([path], preset: .generated, in: database) })
        return File.read(written)
    }
}
for merges in [false, true] {
    for births in [["19500101", "19800101"], ["19500101", nil], [nil, "19800101"]] {
        let w = World("DICOM PDF after \(merges ? "a merge" : "a unification") in the index alone, born \(births.map { $0 ?? "-" })")
        let study = w.study("1.2.1", report: "THE FIRST", patient: "DOE^J", birth: births[0]), chosen = w.study("1.2.2", patient: "DOE^JANE", birth: births[1])
        let filed = merges ? chosen : study
        w.unify([study, chosen], keeping: 1)
        if merges {
            // The file copied is the one of the study that is gone.
            w.merge([study, chosen], into: 1, only)
            for image in chosen.allImages where File.read(image.completePath())!["patient"] as? String == "DOE^JANE" { w.context.delete(image.series) }
            try! w.context.save()
        }
        let count = w.studies.count, file = w.reportPDF(of: filed)!
        check(filed.pdfs == ["PDF of THE FIRST"] && w.studies.count == count, "the study holds the PDFs \(filed.pdfs), \(w.studies.count) studies in the list, not \(count)")
        check(file["patient"] as? String == "DOE^JANE" && file["birth"] as? String == births[1] && file["study"] as? String == filed.studyInstanceUID, "the PDF says \(file)")

        let other = w.study("1.2.3", report: "THE SECOND", patient: "DOE^JANE", birth: births[1])
        w.merge([filed, other], into: 1, only)
        check(HorosAlertPanel.errors.isEmpty && other.pdfs == ["PDF of THE FIRST", "PDF of THE FIRST"], "the next merge: \(HorosAlertPanel.errors), PDFs \(other.pdfs)")
    }
}
do {
    let w = World("DICOM PDF of a study nothing changed")
    let study = w.study("1.2.1", report: "THE REPORT", patient: "DOE^JANE", birth: "19500101")
    study.name = "Doe Jane"
    try! w.context.save()
    let file = w.reportPDF(of: study)!
    check(file["patient"] as? String == "DOE^JANE" && file["id"] as? String == "42" && file["birth"] as? String == "19500101", "the PDF says \(file)")
    check(w.studies == [study] && study.pdfs == ["PDF of THE REPORT"], "\(w.studies.count) studies in the list")
}

extension World {
    /// Gives a study, and the file of its image, the examination `name` of the day `day`.
    func examine(_ study: DicomStudy, _ name: String, _ day: String) -> [String: String] {
        let said = ["studyDate": day, "accession": "A-" + name, "description": "CT " + name, "referring": "DR^" + name]
        let path = study.allImages.first { $0.series.name == "CT" }!.completePath()!
        _ = File.write(File.read(path)!.merging(said) { $1 }, path)
        study.date = StoredBirthDate.midnight(of: day, in: .current)
        study.accessionNumber = said["accession"]; study.studyName = said["description"]; study.referringPhysician = said["referring"]
        try! context.save()
        return said
    }
}
func examined(_ file: [String: Any]) -> [String: String] { file.filter { ["studyDate", "accession", "description", "referring"].contains($0.key) } as! [String: String] }
for own in ["image", "report", "nothing"] {
    let w = World("DICOM PDF of a study with \(own) of its own, after a merge in the index alone")
    let kept = w.study("1.2.2"), others = (3...7).map { w.study("1.2.\($0)") }
    var said = w.examine(kept, "KEPT", "20200102")
    // Without a file of the examination, the PDF says the date of the merged study, the earliest.
    if own != "image" { said["studyDate"] = "20190101" }
    w.attach("THE REPORT", to: kept)
    for (index, other) in others.enumerated() { _ = w.examine(other, "OTHER", "2019010\(index + 1)") }
    w.merge([kept] + others, into: 0, only)
    // A PDF of the study made from a file of another.
    let made = w.database.uniquePathForNewDataFile(withExtension: "dcm")!
    _ = File.write(["study": own == "image" ? "1.2.2" : "1.2.3", "sop": newUID(), "series": "0 Report PDF", "class": pdfClass, "patient": "DOE JANE", "id": "42", "pdf": "OLDER", "date": Date(),
                    "studyDate": "20190101", "accession": "A-OTHER", "description": "CT OTHER", "referring": "DR^OTHER"], made)
    let row = w.database.objects(withIDs: DatabaseIngest.process.index([made], preset: .generated, in: w.database)!)[0] as! DicomImage
    if own != "image" {
        let apart = row.series.study!
        row.series.study = kept
        w.context.delete(apart)
        for image in kept.allImages where File.read(image.completePath())!["study"] as? String == "1.2.2" && (own == "nothing" || image.series.name == "CT") { w.context.delete(image.series) }
        try! w.context.save()
    }
    let file = w.reportPDF(of: kept)!
    check(examined(file) == said, "the PDF says \(examined(file)), not \(said)")
    check(file["study"] as? String == "1.2.2" && file["id"] as? String == "42" && w.studies == [kept], "\(w.studies.count) studies in the list, the PDF says \(file)")
}
do {
    let w = World("DICOM PDF of a study corrected in the index alone")
    let study = w.study("1.2.1", report: "THE REPORT"), said = w.examine(study, "FILE", "20200102")
    study.date = Date(timeIntervalSince1970: 0); study.accessionNumber = "A-INDEX"; study.studyName = "CT INDEX"; study.referringPhysician = "DR^INDEX"
    try! w.context.save()
    check(examined(w.reportPDF(of: study)!) == said, "the PDF does not repeat the file")
}

// --- the DICOM PDF of a study whose patient has no ID, or whose image is not here ---
for id in ["42", nil] {
    for image in ["here", "gone with every other file", "on the server"] {
        let w = World("DICOM PDF of a patient \(id == nil ? "without" : "with") an ID, the image \(image)")
        let study = w.study("1.2.1", report: "THE REPORT", patient: "DOE^JANE", id: id, birth: "19500101"), said = w.examine(study, "FILE", "20200102")
        study.patientSex = "F"
        let path = study.allImages.first { $0.series.name == "CT" }!.completePath()!
        // What the index has when the file does not say it.
        study.referringPhysician = "DR^INDEX"
        try! w.context.save()
        check(study.allImages.count == 2, "\(study.allImages.count) files, not the image and the SR of the report")
        if image == "on the server" {
            // The SR of the report, which says no date and no referring physician, is here.
            DicomImage.onServer[path] = File.read(path)!
            try! files.removeItem(atPath: path)
        } else if image != "here" {
            for image in study.allImages { try! files.removeItem(atPath: image.completePath()) }
        }
        let file = w.reportPDF(of: study)!
        check(file["patient"] as? String == "DOE^JANE" && file["id"] as? String == id && file["birth"] as? String == "19500101" && file["sex"] as? String == "F", "the PDF says \(file)")
        check(file["burnedIn"] as? String == "YES", "the PDF says that it does not name the patient: \(file["burnedIn"] ?? "-")")
        check(File.patientUID(file) == study.patientUID && w.studies == [study] && study.pdfs == ["PDF of THE REPORT"], "\(w.studies.count) studies in the list, the PDF is of \(File.patientUID(file))")
        check(examined(file) == (image.hasPrefix("gone") ? said.merging(["referring": "DR^INDEX"]) { $1 } : said), "the PDF says \(examined(file)), not \(said)")
    }
}
for (name, patient) in [("a patient without a name", nil), ("a patient with a name", "DOE^JANE")] {
    let w = World("DICOM PDF of a study without a day, of " + name)
    let study = w.study("1.2.1", report: "THE REPORT", patient: "No name")
    if let patient { study.name = patient; study.patientUID = File.patientUID(["patient": patient, "id": "42"]) }
    study.date = nil
    try! w.context.save()
    for image in study.allImages { try! files.removeItem(atPath: image.completePath()) }
    let file = w.reportPDF(of: study)!, today = DICOMCalendarDate.string(from: Date(), calendarFormat: "%Y%m%d")!
    check(file["studyDate"] == nil && file["studyTime"] == nil && file["patient"] as? String == patient, "the PDF says \(file)")
    check(["seriesDate", "contentDate"].allSatisfy { file[$0] as? String == today }, "the series and the content are not of today: \(file)")
}

// --- a study that took others in the index alone, whose files are of them too ---
for latestFirst in [false, true] {
    for own in [true, false] {
        let w = World("Database & DICOM into a study \(own ? "with" : "without") its own file, the \(latestFirst ? "latest" : "earliest") file first")
        // The own file is neither the first nor the last.
        let before = w.study("1.2.1"), kept = w.study("1.2.2", patient: "ROE^ANN"), after = w.study("1.2.3"), moving = w.study("1.2.4", patient: "POE^SAM")
        let file = moving.allImages[0].completePath()!
        w.unify([before, kept, after, moving], keeping: 1)
        w.merge([before, kept, after], into: 1, only)
        if !own {
            for image in kept.allImages where File.read(image.completePath())!["study"] as? String == "1.2.2" { w.context.delete(image.series) }
            try! w.context.save()
        }
        DicomStudy.listsLatestFileFirst = latestFirst
        if own {
            w.merge([kept, moving], into: 0, both, HorosAlertDefaultResponse)
            let written = File.read(file)!
            check(HorosAlertPanel.errors.isEmpty && w.studies.count == 1 && kept.allImages.count == 4, "\(HorosAlertPanel.errors), \(w.studies.count) studies")
            check(written["study"] as? String == "1.2.2" && written["patient"] as? String == "ROE^ANN", "the merged file says \(written)")
            let said = Set(kept.allImages.map { image in File.read(image.completePath()).map { "\($0["study"]!) \($0["patient"]!)" }! })
            check(said == ["1.2.2 ROE^ANN"], "the files of the merged study say \(said)")
        } else {
            let state = w.state
            w.merge(["1.2.2", "1.2.4"].map { uid in w.studies.first { $0.studyInstanceUID == uid }! }, into: 0, both, HorosAlertDefaultResponse)
            check(HorosAlertPanel.errors.count == 1 && HorosAlertPanel.errors[0].contains("no DICOM file of the study that stays"), "the alert says \(HorosAlertPanel.errors)")
            check(w.state == state, "a merge that was refused changed something")
        }
    }
}

// --- files that kept their patient when the index alone took another, merged by the files later ---
for destination in [0, 1] {
    let w = World("Unify in the index alone, then Database & DICOM into \(destination == 0 ? "that study" : "the other")")
    let unified = w.study("1.2.1", patient: "SOUZA^ANA", id: "7", birth: "19500101"), chosen = w.study("1.2.2", patient: "SILVA^JOAO", id: "9", birth: "19800101")
    let second = w.series(2, of: unified), own = unified.allImages.map { $0.completePath()! }
    // One of them had another patient before.
    let earlier = (second.images as! Set<DicomImage>).first!.completePath()!
    _ = File.write(File.read(earlier)!.merging(["otherNames": "SOUZA^A", "otherIDs": "6"]) { $1 }, earlier)
    for image in unified.allImages { _ = w.draw(["drawn before"], on: image) }
    w.browser.horos_databaseOutline!.studies = [unified, chosen]
    w.browser.horos_databaseOutline!.destination = 1
    HorosAlertPanel.answers = [only]
    StudyMergeJob(browser: w.browser).unifySelectedStudies()
    check(own.allSatisfy { File.read($0)?["patient"] as? String == "SOUZA^ANA" }, "a file changed with the database only")
    w.merge([unified, chosen], into: destination, both, HorosAlertDefaultResponse)
    let merged = [unified, chosen][destination], all = merged.allImages.map { File.read($0.completePath())! }
    check(HorosAlertPanel.errors.isEmpty && w.studies.count == 1 && all.count == 5, "\(HorosAlertPanel.errors), \(all.count) files")
    for file in all {
        check(["study", "patient", "id", "birth"].map { file[$0] as? String } == [merged.studyInstanceUID, "SILVA^JOAO", "9", "19800101"], "a file says \(file)")
    }
    for path in own {
        let file = File.read(path)!, former = path == earlier ? ["SOUZA^A - SOUZA^ANA", "6 - 7"] : ["SOUZA^ANA", "7"]
        check(["otherNames", "otherIDs"].map { file[$0] as? String } == former, "the former patient of a file is \(file["otherNames"] ?? "-"), \(file["otherIDs"] ?? "-")")
    }
    check(all.filter { $0["class"] as? String == ctClass && $0["otherNames"] == nil }.count == 1, "a file of the patient kept has a former one")
}

// --- the Study ID of the study that stays, which the PDF of a report does not have ---
for latestFirst in [false, true] {
    for hasImage in [true, false] {
        let w = World("Database & DICOM into a study with a report PDF \(hasImage ? "and an image" : "alone"), the \(latestFirst ? "latest" : "earliest") file first")
        let kept = w.study("1.2.2", report: "THE REPORT"), moving = w.study("1.2.4")
        for (study, id) in [(kept, "S-KEPT"), (moving, "S-OTHER")] {
            let path = study.allImages.first { $0.series.name == "CT" }!.completePath()!
            _ = File.write(File.read(path)!.merging(["studyID": id]) { $1 }, path)
            study.id = id
        }
        check(w.reportPDF(of: kept)?["studyID"] as? String == "1", "the scenario has no PDF with a Study ID of its own")
        if !hasImage { kept.allImages.filter { $0.series.name == "CT" }.forEach { w.context.delete($0.series) } }
        try! w.context.save()
        DicomStudy.listsLatestFileFirst = latestFirst
        let file = moving.allImages[0].completePath()!
        w.merge([kept, moving], into: 0, both, HorosAlertDefaultResponse)
        check(HorosAlertPanel.errors.isEmpty && File.read(file)?["study"] as? String == "1.2.2" && File.read(file)?["studyID"] as? String == "S-KEPT",
              "\(HorosAlertPanel.errors), the merged file says \(File.read(file)!)")
    }
}

// --- the modalities and the date ---
let early = Date(timeIntervalSince1970: 1000), late = Date(timeIntervalSince1970: 5000), undefined = DicomDatabaseUndefinedStudyDate()
for (first, second, expected) in [("CT", "PT", "CT\\PT"), ("SR", "CT", "CT")] {
    for (days, date) in [([early, late], early), ([late, early], early), ([undefined, late], late), ([late, undefined], late)] {
        for (destination, way) in [(0, [HorosAlertAlternateResponse]), (1, [HorosAlertAlternateResponse]), (0, [HorosAlertDefaultResponse, 1])] {
            let w = World("\(first) of \(days[0].timeIntervalSince1970) and \(second) of \(days[1].timeIntervalSince1970), into \(destination), \(way.count) answers")
            let studies = [w.study("1.2.1", modality: first, day: days[0]), w.study("1.2.2", modality: second, day: days[1])]
            _ = studies.map { $0.modalities() }
            w.merge(studies, into: destination, way: way)
            let kept = studies[destination]
            check(w.studies == [kept] && HorosAlertPanel.errors.isEmpty, "\(w.studies.count) studies, \(HorosAlertPanel.errors)")
            w.context.reset()
            let shown = w.studies[0].modality.components(separatedBy: "\\").sorted().joined(separator: "\\")
            check(shown == expected && w.studies[0].date == date, "the study is \(w.studies[0].modality!) of \(w.studies[0].date!)")
        }
    }
}
for destination in [0, 1] {
    let w = World("a CT and a PT whose merge is not saved, into \(destination)")
    let studies = [w.study("1.2.1", modality: "CT", day: early), w.study("1.2.2", modality: "PT", day: late)]
    w.context.refusesMerge = true
    w.merge(studies, into: destination, way: [HorosAlertAlternateResponse])
    for (study, modality, day) in [(studies[0], "CT", early), (studies[1], "PT", late)] {
        check(study.modality == modality && study.modalities() == modality && study.date == day,
              "the \(modality) is \(study.modality!), \(study.modalities()!) of \(study.date!)")
    }
    check(!w.context.hasChanges && w.studies.count == 2 && HorosAlertPanel.errors.count == 1, "the merge is not undone, or not said to be")
}

// --- series of two studies ---
let ok = HorosAlertDefaultResponse
do {
    let w = World("Series from different patients in the list")
    let a = w.study("1.2.1"), b = w.study("1.2.2", id: "43")
    let first = a.allImages[0], second = b.allImages[0], other = w.series(2, of: a)
    try! w.context.save()
    w.expectMergeRefused([first.series!, second.series!])
    w.expectMergeRefused([first.series!, second.series!, other])
    check(!w.context.hasChanges && w.studies.count == 2 && first.series.study === a && second.series.study === b,
          "a refused series merge moved images or changed the index")
    w.browser.horos_databaseOutline!.studies = [first.series!, second.series!]
    w.browser.horos_databaseOutline!.destination = 1
    HorosAlertPanel.answers = [only]
    StudyMergeJob(browser: w.browser).unifySelectedStudies()
    check(a.patientID == "43" && w.studies.count == 2, "unification did not act on both parent studies")
    w.mergeSeries([first.series, second.series], ok)
    check(first.series === second.series && other.study === a && w.studies.count == 2, "the unified series could not merge")
}
do {
    let w = World("Thumbnails and placeholders from different patients")
    let a = w.study("1.2.1"), b = w.study("1.2.2", patient: "ROE JOHN")
    let first = a.allImages[0], second = b.allImages[0]
    let matrix = NSMatrix(frame: .zero, mode: .listModeMatrix, prototype: NSButtonCell(), numberOfRows: 1, numberOfColumns: 3)
    for (cell, tag) in zip(matrix.cells, [0, -1000, 1]) { cell.tag = tag }
    matrix.selectAll(nil)
    w.browser.horos_oMatrix = matrix
    let job = StudyMergeJob(browser: w.browser), closes = ViewerController.closes
    for rows: [Any] in [[], [first], [first, first.series!], [first, second.series!]] {
        w.browser.horos_matrixViewArray = rows
        HorosAlertPanel.answers = [cancel]
        job.mergeSelectedThumbnails()
        check(HorosAlertPanel.questions.isEmpty && ViewerController.closes == closes, "a refused thumbnail merge asked or closed a viewer")
    }
    check(!w.context.hasChanges && first.series.study === a && second.series.study === b, "a refused thumbnail merge moved images")
    w.unify([a, b], keeping: 1)
    HorosAlertPanel.answers = [ok]
    job.mergeSelectedThumbnails()
    check(HorosAlertPanel.answers.isEmpty && first.series === second.series && w.studies.count == 1,
          "the unified thumbnails did not merge across a placeholder")
}
do {
    let w = World("Patient changed while confirming a series merge")
    let a = w.study("1.2.1"), b = w.study("1.2.2")
    let first = a.allImages[0], second = b.allImages[0]
    HorosAlertPanel.whileAsking = { b.patientID = "43" }
    w.mergeSeries([first.series, second.series], ok)
    HorosAlertPanel.whileAsking = nil
    check(w.studies.count == 2 && first.series !== second.series, "confirmation allowed a series merge across patients")
}
do {
    let w = World("the only series of a study, into one of another")
    let a = w.study("1.2.1", report: "THE REPORT"), b = w.study("1.2.2"), moved = a.allImages.first { $0.series.name == "CT" }!, own = b.allImages[0]
    let other = w.series(2, of: b), untouched = (other.images as! Set<DicomImage>).first!
    for (image, name) in [(moved, "of A"), (own, "of B"), (untouched, "of B 2")] { _ = w.draw([name], on: image) }
    a.note = "call back"; a.lockedStudy = true; a.numberOfImages = 1; b.numberOfImages = 2
    w.album("Teaching", a)
    var expected = [moved.sopInstanceUID()!: ["of A"], own.sopInstanceUID()!: ["of B"], untouched.sopInstanceUID()!: ["of B 2"]]
    w.mergeSeries([moved.series, own.series], ok)
    check(w.studies == [b], "\(w.studies.count) studies in the list")
    check(moved.series === own.series && own.series.images.count == 2 && other.images.count == 1, "the images are not in one series")
    check(w.rois(b) == expected, "the study holds the ROIs \(w.rois(b))")
    check(text(b.reportURL) == "THE REPORT" && b.archived == ["THE REPORT"], "the report went with the study: \(b.archived)")
    check(b.note == "call back" && b.lockedStudy == true && b.albumNames == ["Teaching"], "the note, the lock or the albums went with the study")
    check(b.numberOfImages == 0, "the study does not count its images again")
    check(w.draw(["changed"], on: moved), "not saved")
    expected[moved.sopInstanceUID()] = ["changed"]
    check(w.studies == [b] && w.rois(b) == expected, "\(w.studies.count) studies, the study holds the ROIs \(w.rois(b)) once changed")
}
do {
    let w = World("one of two series of a study, into one of another")
    let a = w.study("1.2.1", report: "THE REPORT"), b = w.study("1.2.2"), moved = a.allImages.first { $0.series.name == "CT" }!, own = b.allImages[0]
    let staying = (w.series(2, of: a).images as! Set<DicomImage>).first!
    for (image, name) in [(moved, "moved"), (staying, "staying")] { _ = w.draw([name], on: image) }
    a.numberOfImages = 2; b.numberOfImages = 1; a.modality = "-"; b.modality = "-"
    try! w.context.save()
    w.mergeSeries([moved.series, own.series], ok)
    check(Set(w.studies) == [a, b] && w.rois(a) == [staying.sopInstanceUID(): ["staying"]] && w.rois(b) == [moved.sopInstanceUID(): ["moved"]],
          "\(w.studies.count) studies, with the ROIs \(w.rois(a)) and \(w.rois(b))")
    check(a.numberOfImages == 0 && b.numberOfImages == 0 && a.modality == a.modalities() && b.modality == b.modalities(), "a study does not count its images again")
    check(text(a.reportURL) == "THE REPORT" && b.reportURL == nil, "the report left the study that stays")
    check(w.draw(["changed"], on: moved) && w.rois(b) == [moved.sopInstanceUID(): ["changed"]] && w.rois(a).count == 1 && w.studies.count == 2,
          "\(w.studies.count) studies, with the ROIs \(w.rois(a)) and \(w.rois(b)) once changed")
}
do {
    let w = World("series of two studies with a report")
    let a = w.study("1.2.1", report: "THE FIRST"), b = w.study("1.2.2", report: "THE SECOND")
    let series = [a, b].map { study in study.allImages.first { $0.series.name == "CT" }!.series! }
    w.mergeSeries(series, ok)
    check(HorosAlertPanel.questions[0].contains("DOE JANE / Chest 1.2.2 / 1970") && HorosAlertPanel.questions[0].contains("PDF series"), "the question does not say which report stays")
    check(w.studies == [b] && b.archived == ["THE SECOND"] && b.pdfs == ["PDF of THE FIRST"], "the study holds \(b.archived) and \(b.pdfs)")
}
do {
    let w = World("series of one study")
    let a = w.study("1.2.1", report: "THE REPORT"), first = a.allImages.first { $0.series.name == "CT" }!, second = w.series(2, of: a)
    _ = w.draw(["drawn"], on: first)
    a.numberOfImages = 2
    w.mergeSeries([first.series, second], ok)
    check(w.studies == [a] && first.series === second && second.images.count == 2 && w.rois(a) == [first.sopInstanceUID(): ["drawn"]], "the series were not merged as before")
    check(a.numberOfImages == 2 && a.archived == ["THE REPORT"] && !HorosAlertPanel.questions[0].contains("PDF series"), "the study changed")
}
for (name, report, answer, prepare) in [("Cancel", "THE FIRST", cancel, { _ in }), ("a save that fails", "THE FIRST", ok, { $0.context.refusesMerge = true }),
                                        ("a report that cannot be converted", "UNCONVERTIBLE", ok, { _ in })] as [(String, String, Int, (World) -> Void)] {
    let w = World("series of two studies, " + name)
    for (uid, report) in [("1.2.1", report), ("1.2.2", "THE SECOND")] { _ = w.draw(["drawn"], on: w.study(uid, report: report).allImages.first { $0.series.name == "CT" }!) }
    let before = w.state
    prepare(w)
    w.mergeSeries(["1.2.1", "1.2.2"].map { uid in w.studies.first { $0.studyInstanceUID == uid }!.allImages.first { $0.series.name == "CT" }!.series }, answer)
    let after = w.state
    check(after == before, "changed:\n  " + Set(after).symmetricDifference(before).sorted().joined(separator: "\n  "))
    check(HorosAlertPanel.errors.count == (answer == cancel ? 0 : 1), "\(HorosAlertPanel.errors.count) errors told")
}

// --- what leaves everything as it was ---
let nothing: [(String, String, [Int], (World) -> Void)] = [
    ("Cancel", "THE FIRST", [cancel], { _ in }),
    ("Cancel of the second question", "THE FIRST", [both, 0], { _ in }),
    ("a report that cannot be converted", "UNCONVERTIBLE", [only], { _ in }),
    ("a PDF filed in another study", "THE FIRST", [only], { _ in DicomStudy.filesApart = true }),
    ("a PDF that is not indexed", "THE FIRST", [only], { _ in DatabaseIngest.refusesPDF = true }),
    ("files that cannot be changed", "THE FIRST", [both, 1], { _ in refusesEdits = true }),
    ("files of another character set", "THE FIRST", [both, 1], { _ in refusingCharacterSet = "ISO 2022 IR 87" }),
    ("a save that fails", "THE FIRST", [only], { $0.context.refusesMerge = true }),
    ("a save that fails after the files", "THE FIRST", [both, 1], { $0.context.refusesMerge = true }),
]
for (name, report, answers, prepare) in nothing {
    for destination in [0, 1] where !(report == "UNCONVERTIBLE" && destination == 0) {
        let w = World("\(name), into \(destination)")
        let a = w.study("1.2.1", report: report)
        _ = w.study("1.2.2", report: "THE SECOND")
        a.lockedStudy = true; a.note = "call back"
        w.album("Teaching", a)
        let before = w.state
        prepare(w)
        w.merge(["1.2.1", "1.2.2"].map { uid in w.studies.first { $0.studyInstanceUID == uid }! }, into: destination, way: answers)
        let after = w.state
        check(after == before, "changed:\n  " + Set(after).symmetricDifference(before).sorted().joined(separator: "\n  "))
        check(HorosAlertPanel.errors.count == (name.hasPrefix("Cancel") ? 0 : 1), "\(HorosAlertPanel.errors.count) errors told")
        if let reason = ["files that cannot be changed": "the disk is full", "files of another character set": "not in ISO 2022 IR 87"][name] {
            check(HorosAlertPanel.errors == ["Failed to change the DICOM files\n\n" + reason], "the alert does not say why: \(HorosAlertPanel.errors)")
        }
    }
}
let left = (try! files.contentsOfDirectory(atPath: NSTemporaryDirectory())).filter { $0.hasPrefix("directory-1.2.9.") || $0.hasPrefix(".horos-report-1.2.9.") }
scenario = "temporary folder"
check(left.isEmpty, "left behind: \(left)")
print(failed ? "FAILED" : "ok")
exit(failed ? 1 : 0)
'''

doubles = doubles.replace('IDENTITY', identity).replace('MEMBERS', members).replace('HELPERS', helpers)
with tempfile.TemporaryDirectory(prefix='horos-merge-report-') as directory:
    work = Path(directory)
    sources = {'Doubles.swift': doubles, 'Failures.swift': failures, 'StudyMergeJob.swift': job, 'main.swift': main,
               'ViewerROIArchiveStore.swift': store, 'ViewerVolumeLengths.swift': lengths, 'SRAnnotation+ROIs.swift': archiver}
    if contents:
        sources['StudyMergeContents.swift'] = contents
    for name, source in sources.items():
        (work / name).write_text(source, encoding='utf-8')
    compiled = subprocess.run(['xcrun', 'momc', str(root / 'Horos/Models/OsiriXDB_DataModel.xcdatamodeld'), str(work / 'Model.momd')],
                              capture_output=True, text=True)
    if compiled.returncode:
        sys.exit('FAIL: the data model does not compile: ' + compiled.stderr[-1000:])
    target = ['-target', 'arm64-apple-macos15.0']
    flags = [*module_flags('IsiXDatabase', work / 'modules', target), *module_flags('IsiXDICOMFile', work / 'modules', target),
             *module_flags('IsiXContracts', work / 'modules', target)]
    built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', *target, *flags, *(str(work / name) for name in sources),
                            '-framework', 'AppKit', '-framework', 'CoreData', '-o', str(work / 'test')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the harness does not compile\n' + built.stderr[-5000:])
    (work / 'data').mkdir()
    run = subprocess.run([str(work / 'test'), str(work / 'data'), str(work / 'Model.momd')], capture_output=True, text=True, timeout=120)
    if run.returncode or not run.stdout.strip().endswith('ok'):
        told = [line for line in run.stderr.splitlines() if ' --- Report -> ' not in line]
        sys.exit('FAIL\n' + (run.stdout[-6000:] + '\n'.join(told)[-1500:]).strip())
print('PASS: the merged study keeps the report of one study, each other report as a PDF series, the ROIs drawn before and after, the lock, the albums and what was written; '
      'the archive follows the report that stays, and a merge that is cancelled or fails changes nothing')
