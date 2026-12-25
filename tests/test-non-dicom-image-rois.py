#!/usr/bin/env python3
"""The ROIs of an image that is not DICOM are kept in a file of its database.

A NIfTI file, a photograph, a PDF or a movie is of a study named after the file,
which no report can be filed in: the ROIs drawn on it went as the viewer closed.
They are now the archive itself, in the ROIs folder of the database.

ViewerROIArchiveStore.swift and DicomImage+ROIFile.swift are compiled as they
are, with -SRPath of DicomImage.swift and the modules they import, over a
database in a temporary folder and stand-ins for its rows and for the report. It
is checked that:

- the ROIs of each page, slice or picture come back to it from another store,
  which reads the disk again, and those of an image or a volume linked and then
  copied in;
- two files of one name in different folders share none, whether the import told
  them apart or, in an index of a former version, their identifiers are the same;
- an empty list takes the file away, and one of a former version, under the name
  of a report, is read, does not come back once its ROIs are deleted, and stays
  for the other images that have it;
- nothing of them is indexed, and a folder that takes no file is said so;
- the file goes after the image left the database, and not before the save;
- a shared database, whose server would not have the file, takes no ROIs;
- a DICOM image has its ROIs in a report, where those of a file of the ROIs
  folder still go.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from isix_modules import module_flags  # noqa: E402

SKIPPED = 2
SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)

image = (SOURCES / 'DicomImage.swift').read_text(encoding='utf-8')


def member(signature):
    start = image.index('    ' + signature)
    return image[start:image.index('\n    }\n', start) + 7]


deletion = member('public override func validateForDelete() throws')
assert deletion.index('if delete {') < deletion.index('removeROIFileAfterDeletion()') < deletion.index('inDatabaseFolder()'), \
    'an image that leaves the database, linked or not, leaves the file of its ROIs there'

copying = (SOURCES / 'BrowserController+DatabaseImport.swift').read_text(encoding='utf-8')
assert 'frame.keepROIFile { frame.takeDatabaseFile(' in copying, 'the command that copies linked files in leaves their ROIs behind'

DOUBLES = r'''
import Foundation
import IsiXContracts

class ManagedObjectContext { weak var database: DicomDatabase? }
final class N2ManagedObjectContext: ManagedObjectContext {
    var saved: [() -> Void] = []
    func perform(afterSuccessfulSave body: @escaping () -> Void) { saved.append(body) }
}
final class DicomDatabase {
    let base: String, local: Bool, context = N2ManagedObjectContext()
    var reports = 0, indexed: [String] = []
    init(_ base: String, local: Bool = true) {
        (self.base, self.local) = (base, local)
        try! FileManager.default.createDirectory(atPath: dataDirPath()!, withIntermediateDirectories: true)
        context.database = self
    }
    var dataBaseDirPath: String? { base }
    func isLocal() -> Bool { local }
    func dataDirPath() -> String! { base + "/DATABASE.noindex" }
    func roisDirPath() -> String! { base + "/ROIs" }
    func uniquePathForNewDataFile(withExtension fileExtension: String) -> String? {
        reports += 1
        return dataDirPath()! + "/\(reports).\(fileExtension)"
    }
}
/// The database of a context, which is an initializer of the application's.
func databaseOf(context: ManagedObjectContext?) -> DicomDatabase? { context?.database }

final class DicomSeries {
    var study: DicomStudy?
    var seriesDICOMUID: String?
    var images: [DicomImage]? = []
    init(_ study: DicomStudy) { self.study = study }
}
final class DicomStudy {
    var studyInstanceUID: String?
    var reports: [String: String] = [:]
    init(_ uid: String) { studyInstanceUID = uid }
    func roiSRSeries() -> DicomSeries? { nil }
    /// No report here is linked: test-merge-studies-report.py has those that are.
    func roiFile(toWriteOver path: String) throws -> String { path }
    func roiPath(forImage image: DicomImage, inArray: NSArray?) -> String? {
        reports["\(image.sopInstanceUID()!)-\(image.frameID?.intValue ?? 0)"] ?? image.srPath()
    }
}
final class DicomImage {
    let managedObjectContext: ManagedObjectContext?
    var type: String, uid: String?, file: String
    var frameID: NSNumber?, instanceNumber: NSNumber?, seriesCount = 1
    var series: DicomSeries!
    init(_ type: String, _ uid: String?, _ file: String, frame: Int? = nil, of study: DicomStudy, in database: DicomDatabase) {
        (self.type, self.uid, self.file, managedObjectContext) = (type, uid, file, database.context)
        frameID = frame.map { NSNumber(value: $0) }
        series = DicomSeries(study)
    }
    func fileType() -> String! { type }
    func sopInstanceUID() -> String! { uid }
    func path() -> String! { file }
    func numberOfSeries() -> NSNumber! { NSNumber(value: seriesCount) }
    func uniqueFilename() -> String! { "\(uid ?? "(null)") \(instanceNumber?.intValue ?? 0)" }
SRPATH
}
let ROIDATABASE = "/ROIs/"
func dicomImageArg(_ value: String?) -> CVarArg { (value ?? "(null)") as NSString }
func dicomImageAppendingPathComponent(_ path: String?, _ component: String?) -> String? {
    guard let path, let component else { return nil }
    return (path as NSString).appendingPathComponent(component)
}

/// A report: the archive after a mark.
final class SRAnnotation {
    static let mark = Data("REPORT".utf8)
    var horos_dataEncapsulated: NSData?
    init?(rois: [Any], path: String, forImage image: DicomImage) {}
    func setSeriesInstanceUID(_ uid: String) {}
    func writeToFile(atPath path: String) -> Bool { FileManager.default.createFile(atPath: path, contents: Self.mark + (horos_dataEncapsulated! as Data)) }
    static func roi(fromDICOM path: String) -> Data? {
        FileManager.default.contents(atPath: path).flatMap { $0.starts(with: mark) ? $0.dropFirst(mark.count) : nil }
    }
}
enum StudyMergeContents { static func archiveFile(_ path: String?, ofStudyWithUID studyUID: String?) -> String? { path } }
enum RestrictedUnarchiver {
    static func unarchiveROIs(with data: Data?) -> NSArray? { data.flatMap { NSUnarchiver.unarchiveObject(with: $0) as? NSArray } }
}
/// The study finds the report by itself: test-selection-marked-images.py has the index.
struct StudyROIReports { mutating func reports(of image: DicomImage) -> [DicomImage]? { nil } }
enum IngestPreset { case generated, generatedQuiet }
struct DatabaseIngest {
    func index(_ paths: [String], preset: IngestPreset, in database: DicomDatabase) { database.indexed += paths }
}
'''

DRIVER = r'''
import Foundation
import IsiXContracts

nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); failures += 1 } }
func archive(_ rois: [String]) -> Data { NSArchiver.archivedData(withRootObject: rois as NSArray) }
func exists(_ path: String?) -> Bool { path.map { FileManager.default.fileExists(atPath: $0) } ?? false }

@MainActor func store(_ images: [DicomImage], _ database: DicomDatabase) -> ViewerROIArchiveStore {
    ViewerROIArchiveStore(images: images, database: database, ingest: DatabaseIngest())
}
/// The ROIs of `image`, as a viewer that opens now reads them.
@MainActor func read(_ image: DicomImage, _ database: DicomDatabase) -> [String]? {
    store([image], database).storedArchive(of: ViewerROIArchiveStore.reference(of: image)).flatMap { NSUnarchiver.unarchiveObject(with: $0.archive) as? [String] }
}
/// Writes the ROIs of `image` as the viewer does; false when they need no file or cannot be written.
@MainActor @discardableResult func write(_ rois: [String], _ image: DicomImage, _ database: DicomDatabase, among images: [DicomImage]? = nil) -> Bool {
    let store = store(images ?? [image], database), reference = ViewerROIArchiveStore.reference(of: image)
    guard let destination = store.destination(of: reference), destination.needsWriting(roiCount: rois.count, unchanged: { false }) else { return false }
    do { try store.write(archive(rois), to: destination, of: reference) } catch { return false }
    if destination.isIndexed { store.index([destination.path]); image.series.study!.reports[reference.reportComment] = destination.path }
    return true
}

@MainActor func run() {
    let folder = CommandLine.arguments[1]
    let database = DicomDatabase(folder + "/data")

    // A photograph, the slices of a NIfTI file and the pages of a PDF, whose files the data folder has.
    let photograph = DicomImage("IMAGE", "2.25.17", "12.jpg", of: DicomStudy("photo-ab12"), in: database)
    let slices = (0..<3).map { DicomImage("NIfTI", "0123", "13.nii", frame: $0, of: DicomStudy("brain.nii-cd34"), in: database) }
    let pages = (0..<3).map { DicomImage("IMAGE", "2.25.18", "14.pdf", frame: $0, of: DicomStudy("scan-ab12"), in: database) }
    check(write(["photograph"], photograph, database), "the ROIs of a photograph are written")
    check(write(["slice 1"], slices[1], database, among: slices) && write(["page 2"], pages[2], database, among: pages), "those of a slice and of a page too")
    check(read(photograph, database) == ["photograph"], "and come back")
    check(slices.map { read($0, database) } == [nil, ["slice 1"], nil], "on the slice they are of")
    check(pages.map { read($0, database) } == [nil, nil, ["page 2"]], "on the page they are of")
    check(photograph.srPath() == photograph.roiFilePath && database.indexed.isEmpty && database.reports == 0, "nothing is indexed")

    // Edited, then deleted.
    write(["photograph", "another"], photograph, database)
    check(read(photograph, database) == ["photograph", "another"], "the second edit replaces the first")
    check(write([], photograph, database) && read(photograph, database) == nil && !exists(photograph.roiFilePath), "without ROIs the file goes")
    check(!write([], photograph, database), "and nothing is written for an image that has none")

    // A linked image that the database then has a copy of.
    let linked = DicomImage("IMAGE", "2.25.19", "/scans/1.jpg", of: DicomStudy("scans-ef56"), in: database)
    write(["linked"], linked, database)
    linked.file = "15.jpg"
    check(read(linked, database) == ["linked"], "an image copied into the database keeps its ROIs")

    // A linked volume, known by its path: the command that copies it in takes the ROIs of each slice along.
    let volume = (0..<2).map { DicomImage("NIfTI", "0123", "/scans/brain.nii", frame: $0, of: DicomStudy("brain.nii-ef56"), in: database) }
    write(["linked slice"], volume[1], database, among: volume)
    let formerFile = volume[1].roiFilePath
    for slice in volume { slice.keepROIFile { slice.file = "18.nii" } }
    check(formerFile != volume[1].roiFilePath && volume.map { read($0, database) } == [nil, ["linked slice"]], "a volume copied into the database keeps the ROIs of its slices")
    check(exists(formerFile), "the former file stays until the new path is saved")
    database.context.saved.forEach { $0() }
    database.context.saved = []
    check(!exists(formerFile) && read(volume[1], database) == ["linked slice"], "and goes then")

    // Files of one name: of an index of a former version, with one identifier, and as they are imported now.
    let one = DicomImage("IMAGE", "45056", "/a/photo.jpg", of: DicomStudy("photo.jpg"), in: database)
    let two = DicomImage("IMAGE", "45056", "/b/photo.jpg", of: DicomStudy("photo.jpg"), in: database)
    let three = DicomImage("IMAGE", "2.25.20", "/c/photo.jpg", of: DicomStudy("photo-c"), in: database)
    write(["one"], one, database, among: [one, two, three])
    check(read(one, database) == ["one"] && read(two, database) == nil && read(three, database) == nil, "another file of the same name has none of its ROIs")
    write(["two"], two, database, among: [one, two, three])
    check(read(one, database) == ["one"] && read(two, database) == ["two"], "each has its own")
    let series = (0..<2).map { number in
        let image = DicomImage("FVTiff", "45056", "16.tif", frame: 0, of: DicomStudy("cells.tif"), in: database)
        (image.seriesCount, image.instanceNumber) = (2, NSNumber(value: number))
        return image
    }
    write(["series 0"], series[0], database, among: series)
    check(read(series[0], database) == ["series 0"] && read(series[1], database) == nil, "nor has another series of the file")

    // A file of a former version, under the name of a report, that two images have.
    let old = (0..<2).map { DicomImage("IMAGE", "7", "/old/\($0).png", of: DicomStudy("7"), in: database) }
    let former = old[0].srPath(forFrame: 0)!
    try! archive(["former"]).write(to: URL(fileURLWithPath: former))
    check(old.allSatisfy { read($0, database) == ["former"] }, "a file of a former version is read")
    check(write([], old[0], database) && read(old[0], database) == [], "its ROIs, once deleted, do not come back")
    check(read(old[1], database) == ["former"], "the other image still has them")
    write(["new"], old[0], database)
    check(read(old[0], database) == ["new"] && exists(former), "and the new ones are in the file of the image")

    // The image leaves the database.
    let leaving = slices[1], file = leaving.roiFilePath
    leaving.removeROIFileAfterDeletion()
    check(exists(file), "the file stays until the deletion is saved")
    database.context.saved.forEach { $0() }
    check(!exists(file) && read(pages[2], database) == ["page 2"], "and goes then, alone")

    // A folder that takes no file.
    let full = DicomDatabase(folder + "/full")
    try! FileManager.default.createDirectory(atPath: full.roisDirPath(), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o500])
    let refused = DicomImage("IMAGE", "2.25.21", "1.jpg", of: DicomStudy(""), in: full), refusedReference = ViewerROIArchiveStore.reference(of: refused)
    let refusing = store([refused], full)
    do throws(ROIArchiveFailure) {
        try refusing.write(archive(["lost"]), to: refusing.destination(of: refusedReference)!, of: refusedReference)
        check(false, "a file that was not written is told")
    } catch {
        check(error == .folderNotWritable(full.roisDirPath()), "the reason is the folder, not the study: \(error)")
    }
    chmod(full.roisDirPath(), 0o700)

    // A shared database.
    let shared = DicomDatabase(folder + "/shared", local: false)
    let remote = DicomImage("IMAGE", "2.25.17", "1.jpg", of: DicomStudy("photo"), in: shared)
    check(store([remote], shared).destination(of: ViewerROIArchiveStore.reference(of: remote)) == nil, "a client of a shared database says that it has no place for them")

    // DICOM images, one of them with a file of a former version.
    let study = DicomStudy("1.2.3"), scan = DicomImage("DICOM", "1.2.3.4", "17.dcm", of: study, in: database)
    check(scan.roiFileName == nil && ViewerROIArchiveStore.reference(of: scan).reportComment == "1.2.3.4-0", "a DICOM image is filed by its UID")
    write(["scan"], scan, database)
    check(database.indexed.count == 1 && read(scan, database) == ["scan"] && SRAnnotation.roi(fromDICOM: database.indexed[0]) != nil, "its ROIs are a report, indexed")
    let migrated = DicomImage("DICOMMPEG2", "1.2.3.5", "18.dcm", of: study, in: database), formerScan = migrated.srPath(forFrame: 0)!
    try! archive(["former scan"]).write(to: URL(fileURLWithPath: formerScan))
    check(read(migrated, database) == ["former scan"], "a file of the former ROIs folder is read")
    write(["former scan"], migrated, database)
    check(!exists(formerScan) && database.indexed.count == 2 && read(migrated, database) == ["former scan"], "and still goes to a report")

    print(failures == 0 ? "ok" : "\(failures) failures")
    exit(failures == 0 ? 0 : 1)
}
MainActor.assumeIsolated { run() }
'''

with tempfile.TemporaryDirectory(prefix='isix-non-dicom-rois-') as directory:
    work = Path(directory)
    names = member('@objc(SRPath)\n') + member('@objc(SRFilenameForFrame:)') + member('@objc(SRPathForFrame:)')
    names = '\n'.join(line for line in names.splitlines() if not line.strip().startswith('@objc('))
    # NSObject and Core Data are not behind the rows here.
    files = {'main.swift': DRIVER, 'doubles.swift': DOUBLES.replace('SRPATH', names)}
    for name in ('ViewerROIArchiveStore.swift', 'DicomImage+ROIFile.swift'):
        files[name] = (SOURCES / name).read_text(encoding='utf-8').replace('import CoreData\n', '').replace('@nonobjc ', '')
    for name, text in files.items():
        text = text.replace('DicomDatabase(for: ', 'databaseOf(context: ')
        (work / name).write_text(text, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-module-name', 'NonDICOMROIs',
                            '-module-cache-path', str(work / 'cache'), *module_flags('IsiXContracts', work / 'modules'),
                            *module_flags('IsiXDatabase', work / 'modules'), *(str(work / name) for name in files), '-o', str(work / 'check')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        print('FAIL: the store does not compile with its doubles\n' + built.stderr[-5000:])
        sys.exit(1)
    run = subprocess.run([str(work / 'check'), str(work)], capture_output=True, text=True, timeout=60)
    if run.returncode or run.stdout.strip().splitlines()[-1:] != ['ok']:
        print((run.stdout.strip() or run.stderr.strip()[-1500:]) + f'\nFAIL: exit {run.returncode}')
        sys.exit(1)
print('PASS: the ROIs of an image that is not DICOM are kept in a file of its database')
