#!/usr/bin/env python3
"""The ROIs of an image in a shared database: the server's report, never at the cost of the one made here.

A client of a shared database reads the ROIs of an image from a copy of the
report the server has, which another client may have written again, so it
brings it each time. The copy here can also be the only one there is: a report
made here is being sent, or waits for the server to be back.

The real -roiForImage:inArray: and -roiPathForImage: of DicomStudy.swift, the
real DicomStudy+ROIReports.swift they reach and the real queue of what waits
for a server (SharedUploadQueue of IsiXDatabase) are compiled here over an
in-memory Core Data store, doubles of the reports' files, of the shared
database and of its server. It is checked that:

- a report being sent, or waiting, is answered as it is here, its file stays,
  and the next sending finds it and delivers it;
- so is one the server already has in an earlier version, written again here;
- one the server has is brought in the version it has now, and stays as it was
  here when the server is away, or gives an incomplete file;
- whether an image has ROIs, asked of each image selected in the list, is told
  by the index without a download;
- the reports two people made of one image are read as one, with the ROIs of
  both, whether or not the server can be sent the merged one, and once it has it
  what is deleted then stays deleted; nothing is emptied when the merged report
  cannot be written;
- a local database reads its own files and asks nobody;
- two reports of one image that are only linked, in a folder of somebody else,
  are read as one without a byte, the mode or the date of either changing: the
  copies of the data folder are written, or nothing is when they cannot be made;
  the ROIs of a linked report on a volume that is out go in a new file.

No app, no network and no DICOM file are needed.
"""
from pathlib import Path
import importlib.util
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402
import objc_exception_guards  # noqa: E402

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', root / 'tools/swift-idiom-indicator.py')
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
import CoreData
import Foundation
import IsiXDatabase

@HELPERS@

func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ place: String) { print("exception in \(place): \(exception)") }

func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) {
    if let context { context.performAndWait(body) } else { body() }
}

@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var series: Set<AnyHashable>!
    func roiSRSeries() -> DicomSeries! { series?.first as? DicomSeries }

    @METHODS@
}

@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var images: Set<AnyHashable>!
    @NSManaged var study: DicomStudy!
}

@objc(DicomImage) final class DicomImage: NSManagedObject {
    @NSManaged var uid: String!
    @NSManaged var comment: String!
    @NSManaged var date: Date!
    @NSManaged var frameID: NSNumber!
    /// How many ROIs the index says it has.
    @NSManaged var scale: NSNumber!
    /// Its name in the data folder: of the server's when the database is shared.
    @NSManaged var name: String!
    /// False for a file written again here, until the server names it.
    @NSManaged var isInFolder: Bool
    @NSManaged var series: DicomSeries!

    func sopInstanceUID() -> String! { uid }
    func setSopInstanceUID(_ s: String!) { uid = s }
    func inDatabaseFolder() -> NSNumber! { NSNumber(value: isInFolder) }
    @objc func SRPath() -> String! { nil }
    @objc func completePath() -> String! {
        let database = DicomDatabase(for: managedObjectContext)
        guard let shared = database as? RemoteDicomDatabase else { return isInFolder ? database!.folder + "/" + name : name }
        return shared.localPath(for: self)
    }
    func takeDatabaseFile(named name: String, in series: NSManagedObject?) { (self.name, isInFolder) = (name, true) }
    @objc func completePathResolved() -> String! {
        guard let shared = DicomDatabase(for: managedObjectContext) as? RemoteDicomDatabase else { return completePath() }
        return shared.cacheData(for: self)
    }
}

/// A local database.
class Database: NSObject {
    nonisolated(unsafe) static var shown: Database!
    nonisolated(unsafe) static var context: NSManagedObjectContext!
    let folder: String
    init(folder: String) { self.folder = folder }
    func isLocal() -> Bool { true }
    private var files = 100
    func uniquePathForNewDataFile(withExtension fileExtension: String) -> String? { files += 1; return "\(folder)/\(files).\(fileExtension)" }
}
func DicomDatabase(for context: NSManagedObjectContext?) -> Database? { Database.shown }

/// A shared database: its files here are in `folder`, those of the server in its own.
final class RemoteDicomDatabase: Database {
    let serverFolder: String
    let waitingUploads = SharedUploadQueue.opened(address: nil, port: 0)
    /// The images added here which the server has not named.
    var unnamed: Set<String> = []
    var isAway = false, givesHalf = false
    private(set) var downloads = 0
    /// The images of each sending, which the server gets unless it is away.
    private(set) var sent: [[String]] = []
    func send(_ uploads: [SharedUpload], images: [[NSManagedObjectID]]) {
        let rows = images.map { Database.context.object(with: $0[0]) as! DicomImage }
        sent.append(rows.map(\.name))
        guard !isAway else { _ = waitingUploads.keep(unanswered: uploads, refused: []); return }
        for (upload, row) in zip(uploads, rows) { try! FileManager.default.contents(atPath: upload.path)!.write(to: URL(filePath: serverFolder + "/" + row.name)) }
    }
    var server: RemoteDicomDatabase { self }
    init(folder: String, server: String) { serverFolder = server; super.init(folder: folder) }
    override func isLocal() -> Bool { false }
    func localPath(for image: DicomImage?) -> String? { image.map { folder + "/" + $0.uid + ".dcm" } }
    /// As the client does: whole files take the place of what is here, and a connection that fails raises.
    func refreshCacheData(for image: DicomImage?) -> String? {
        guard let image, !unnamed.contains(image.uid) else { return nil }
        downloads += 1
        if isAway { NSException(name: .objectInaccessibleException, reason: "away", userInfo: nil).raise() }
        guard !givesHalf, let data = FileManager.default.contents(atPath: serverFolder + "/" + image.name) else { return nil }
        try! data.write(to: URL(filePath: localPath(for: image)!), options: .atomic)
        return localPath(for: image)
    }
    func cacheData(for image: DicomImage) -> String? {
        FileManager.default.fileExists(atPath: localPath(for: image)!) ? localPath(for: image) : refreshCacheData(for: image)
    }
}

/// A report's file: the UID of its instance, those it replaces, and its ROIs, by line.
enum SRAnnotation {
    nonisolated(unsafe) static var isDiskFull = false
    static func write(_ uid: String, replacing: [String] = [], _ rois: [String], to path: String) {
        try! ([uid, replacing.joined(separator: ","), rois.joined(separator: ",")].joined(separator: "\n")).write(toFile: path, atomically: true, encoding: .utf8)
    }
    static func lines(_ path: String?) -> [String]? { path.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?.components(separatedBy: "\n") }
    static func rois(_ path: String?) -> [String]? { lines(path).map { $0[2].isEmpty ? [] : $0[2].components(separatedBy: ",") } }
    static func roi(fromDICOM path: String?) -> Data? { rois(path).map { Data($0.joined(separator: ",").utf8) } }
    static func archiveROIs(asDICOM rois: [Any]!, toPath path: String!, forImage image: Any!) -> String! {
        guard !isDiskFull, let former = lines(path) else { return nil }
        write(former[0] + "'", replacing: [former[0]], rois as! [String], to: path)
        return nil
    }
    static func lineage(ofFileAtPath path: String) -> OwnReportLineage? {
        lines(path).map { OwnReportLineage(instance: $0[0], replaced: $0[1].components(separatedBy: ",")) }
    }
}
enum RestrictedUnarchiver {
    static func unarchiveROIs(with data: Data?) -> NSArray? {
        data.map { $0.isEmpty ? [] : String(decoding: $0, as: UTF8.self).components(separatedBy: ",") as NSArray }
    }
}
'''

DRIVER = r'''
import CoreData
import Foundation
import IsiXDatabase

var failures = 0
func check(_ condition: Bool, _ message: @autoclosure () -> String) { if !condition { failures += 1; print("FAIL:", message()) } }

func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
    let a = NSAttributeDescription()
    (a.name, a.attributeType, a.isOptional) = (name, type, true)
    return a
}
let model: NSManagedObjectModel = {
    let entities = ["DicomStudy", "DicomSeries", "DicomImage"].map { name -> NSEntityDescription in
        let e = NSEntityDescription()
        (e.name, e.managedObjectClassName) = (name, name)
        return e
    }
    entities[2].properties = [attribute("uid", .stringAttributeType), attribute("comment", .stringAttributeType), attribute("date", .dateAttributeType),
                              attribute("frameID", .integer32AttributeType), attribute("scale", .integer32AttributeType), attribute("name", .stringAttributeType), attribute("isInFolder", .booleanAttributeType)]
    for (parent, child, many, one) in [(entities[0], entities[1], "series", "study"), (entities[1], entities[2], "images", "series")] {
        let down = NSRelationshipDescription(), up = NSRelationshipDescription()
        (down.name, down.destinationEntity, down.maxCount) = (many, child, 0)
        (up.name, up.destinationEntity, up.maxCount) = (one, parent, 1)
        (down.inverseRelationship, up.inverseRelationship) = (up, down)
        parent.properties.append(down)
        child.properties.append(up)
    }
    let model = NSManagedObjectModel()
    model.entities = entities
    return model
}()

/// A study with one image, its ROI reports, and the folders of the client and of the server.
final class Exam {
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    let here: String, there: String
    let study: DicomStudy, image: DicomImage, reports: DicomSeries
    let database: Database
    var shared: RemoteDicomDatabase { database as! RemoteDicomDatabase }

    init(shared: Bool = true) {
        let folder = NSTemporaryDirectory() + "roi-reports-" + UUID().uuidString
        (here, there) = (folder + "/here", folder + "/there")
        for each in [here, there] { try! FileManager.default.createDirectory(atPath: each, withIntermediateDirectories: true) }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        context.persistentStoreCoordinator = coordinator
        let new = { [context] (name: String) in NSEntityDescription.insertNewObject(forEntityName: name, into: context) }
        study = new("DicomStudy") as! DicomStudy
        reports = new("DicomSeries") as! DicomSeries
        reports.study = study
        let series = new("DicomSeries") as! DicomSeries
        image = new("DicomImage") as! DicomImage
        (image.uid, image.frameID, image.series) = ("1.2.3", 0, series)
        database = shared ? RemoteDicomDatabase(folder: here, server: there) : Database(folder: here)
        (Database.shown, Database.context) = (database, context)
    }

    /// A report of the image, which the index has as `uid`.
    @discardableResult func report(_ uid: String, seconds: Double = 0) -> DicomImage {
        let row = NSEntityDescription.insertNewObject(forEntityName: "DicomImage", into: context) as! DicomImage
        (row.uid, row.comment, row.name, row.isInFolder, row.series) = (uid, "1.2.3-0", uid + "-there.dcm", true, reports)
        row.date = Date(timeIntervalSinceReferenceDate: seconds)
        return row
    }
    func write(_ uid: String, _ rois: [String], here isHere: Bool, instance: String? = nil, replacing: [String] = []) {
        SRAnnotation.write(instance ?? uid, replacing: replacing, rois, to: isHere ? here + "/" + uid + ".dcm" : there + "/" + uid + "-there.dcm")
    }
    /// The ROIs the viewer reads, sorted.
    var read: [String]? { SRAnnotation.rois(study.roiPath(forImage: image))?.sorted() }
}

// A report made here, while it is sent, while it waits, and once the server is back.
do {
    let exam = Exam(), made = exam.report("new")
    exam.write("new", ["length"], here: true)
    exam.shared.unnamed = ["new"]
    let upload = SharedUpload(path: made.completePath(), generatedByViewer: true)
    exam.shared.waitingUploads.began([upload])
    check(exam.study.roiForImage(exam.image, inArray: nil) === made && exam.read == ["length"], "a report being sent: \(exam.read ?? ["none"])")
    exam.shared.isAway = true
    _ = exam.shared.waitingUploads.keep(unanswered: [upload], refused: [])
    exam.shared.waitingUploads.ended([upload])
    for _ in 0..<2 { check(exam.read == ["length"], "a report that waits for the server: \(exam.read ?? ["none"])") }
    exam.shared.isAway = false
    let waiting = exam.shared.waitingUploads.takeAll()
    check(waiting == [upload] && waiting.allSatisfy(\.isStillThere) && SRAnnotation.rois(waiting.first?.path) == ["length"], "the next sending does not find the report")
}

// One the server has, written again here and not delivered: what is here is the later one.
do {
    let exam = Exam(), row = exam.report("known")
    exam.write("known", ["first"], here: false)
    exam.write("known", ["first", "second"], here: true)
    let upload = SharedUpload(path: row.completePath(), generatedByViewer: true)
    _ = exam.shared.waitingUploads.keep(unanswered: [upload], refused: [])
    check(exam.read == ["first", "second"] && exam.shared.downloads == 0, "a report written again here: \(exam.read ?? ["none"])")
}

// One the server has, in an earlier version here.
do {
    let exam = Exam()
    exam.report("known")
    exam.write("known", ["earlier"], here: true)
    exam.write("known", ["earlier", "of a colleague"], here: false)
    check(exam.read == ["earlier", "of a colleague"], "the version the server has: \(exam.read ?? ["none"])")
    check(exam.shared.downloads == 1, "one download: \(exam.shared.downloads)")
    exam.write("known", ["later"], here: false)
    exam.shared.isAway = true
    check(exam.read == ["earlier", "of a colleague"], "with the server away: \(exam.read ?? ["none"])")
    exam.shared.isAway = false
    exam.shared.givesHalf = true
    check(exam.read == ["earlier", "of a colleague"], "with a download cut short: \(exam.read ?? ["none"])")
    exam.shared.givesHalf = false
    check(exam.read == ["later"], "with the server back: \(exam.read ?? ["none"])")
    let downloads = exam.shared.downloads, empty = exam.report("empty", seconds: 9)
    empty.scale = 0
    check(exam.study.roiReport(of: exam.image, among: nil, readsFile: false)?.uid == "known" && exam.shared.downloads == downloads,
          "whether an image has ROIs is asked of the server")
}

@MORE@

// A local database.
do {
    let exam = Exam(shared: false)
    exam.report("a.dcm").name = "a.dcm"
    SRAnnotation.write("a.dcm", ["own"], to: exam.here + "/a.dcm")
    check(exam.read == ["own"], "a local report: \(exam.read ?? ["none"])")
    let other = exam.report("b.dcm", seconds: 5)
    other.name = "b.dcm"
    SRAnnotation.write("b.dcm", ["another"], to: exam.here + "/b.dcm")
    check(exam.read == ["another", "own"], "two local reports of one image: \(exam.read ?? ["none"])")
    check(SRAnnotation.rois(exam.here + "/a.dcm") == [] && exam.read == ["another", "own"], "the earlier one is emptied, and nothing comes twice")
    check(other.uid == "b.dcm'", "the row has the instance of its file: \(other.uid ?? "none")")
}

// Linked reports: those of a folder of somebody else.
do {
    let exam = Exam(shared: false), files = FileManager.default
    func state(_ path: String) -> [String] {
        let attributes = try! files.attributesOfItem(atPath: path)
        return [try! String(contentsOfFile: path, encoding: .utf8)] + [FileAttributeKey.posixPermissions, .modificationDate, .systemFileNumber].map { "\(attributes[$0]!)" }
    }
    let rows = ["a", "b"].enumerated().map { place, uid -> DicomImage in
        let row = exam.report(uid, seconds: Double(place)), file = exam.there + "/\(uid).dcm"
        SRAnnotation.write(uid, ["of " + uid], to: file)
        try! files.setAttributes([.posixPermissions: 0o444, .modificationDate: Date(timeIntervalSinceReferenceDate: 1000)], ofItemAtPath: file)
        (row.name, row.isInFolder) = (file, false)
        return row
    }
    let theirs = rows.map(\.name!), before = theirs.map(state)
    try! files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: exam.here)
    check(exam.read == ["of b"] && rows.allSatisfy { !$0.isInFolder }, "with no room for the copies: \(exam.read ?? ["none"])")
    try! files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exam.here)
    for _ in 0..<2 { check(exam.read == ["of a", "of b"], "two linked reports of one image: \(exam.read ?? ["none"])") }
    check(theirs.map(state) == before, "a linked report was written: \(theirs.map(state))")
    check(rows.allSatisfy { $0.isInFolder && $0.completePath().hasPrefix(exam.here) } && rows.allSatisfy { $0.changedValues()["name"] == nil },
          "the rows do not have the copies, or were not saved with them")
    let away = exam.there + "/away.dcm", row = exam.report("away")
    (row.name, row.isInFolder) = (away, false)
    let new = try! exam.study.roiFile(toWriteOver: away)
    check(new.hasPrefix(exam.here) && !files.fileExists(atPath: new) && row.name == away, "the ROIs of a report that is out go to \(new)")
}

if failures == 0 { print("ok") }
exit(failures == 0 ? 0 : 1)
'''

MORE = r'''
// Two people measured the same image: each made a report.
do {
    let exam = Exam(), a = exam.report("a", seconds: 1), b = exam.report("b", seconds: 2)
    exam.write("a", ["of A"], here: false)
    exam.write("b", ["of B"], here: false)
    check(exam.read == ["of A", "of B"], "the ROIs of two reports: \(exam.read ?? ["none"])")
    check(exam.shared.sent == [["b-there.dcm", "a-there.dcm"]], "sent: \(exam.shared.sent)")
    check(exam.read == ["of A", "of B"] && exam.shared.sent.count == 1, "read again: \(exam.read ?? ["none"]), sent \(exam.shared.sent.count) times")
    check(SRAnnotation.rois(exam.there + "/a-there.dcm") == [] && exam.study.roiForImage(exam.image, inArray: nil) === b && a.uid != "a", "the server has them apart")
    // Indexed again, the emptied one, written after it, is the later: the merged one stays the report, and nobody writes.
    (a.date, b.date) = (Date(timeIntervalSinceReferenceDate: 9), Date(timeIntervalSinceReferenceDate: 8))
    check(exam.study.roiForImage(exam.image, inArray: nil) === b && exam.read == ["of A", "of B"] && exam.shared.sent.count == 1,
          "the merged report, earlier than the emptied one: \(exam.read ?? ["none"]), sent \(exam.shared.sent.count) times")
    // One of A is deleted here, and the report saved and sent as a viewer does.
    SRAnnotation.write("b2", replacing: [b.uid], ["of B"], to: exam.there + "/b-there.dcm")
    check(exam.read == ["of B"], "a ROI deleted since came back: \(exam.read ?? ["none"])")
}
do {
    let exam = Exam()
    exam.report("a", seconds: 1)
    exam.report("b", seconds: 2)
    exam.write("a", ["of A"], here: true)
    exam.write("b", ["of B"], here: true)
    exam.shared.isAway = true
    for _ in 0..<2 { check(exam.read == ["of A", "of B"], "two reports with the server away: \(exam.read ?? ["none"])") }
    exam.shared.isAway = false
    check(exam.read == ["of A", "of B"], "and not sent yet: \(exam.read ?? ["none"])")
}
do {
    let exam = Exam()
    exam.report("a", seconds: 1)
    exam.report("b", seconds: 2)
    exam.write("a", ["of A"], here: false)
    exam.write("b", ["of B"], here: false)
    SRAnnotation.isDiskFull = true
    _ = exam.read
    SRAnnotation.isDiskFull = false
    check(SRAnnotation.rois(exam.here + "/a.dcm") == ["of A"] && exam.shared.sent.isEmpty, "a report was emptied for one that was not written")
    check(exam.read == ["of A", "of B"], "once it can be: \(exam.read ?? ["none"])")
}
'''


def main():
    study = (root / 'Horos/Sources/DicomStudy.swift').read_text(encoding='utf-8')
    report = (root / 'Horos/Sources/DicomStudy+Report.swift').read_text(encoding='utf-8')
    helpers = [member(study, f'fileprivate func {name}') for name in (
        'dicomStudyOnQueue<', 'dicomStudyValue(', 'dicomStudyGet(_ object: Any?, _ selector: String)')]
    methods = [member(study, signature) for signature in ('@objc(roiForImage:inArray:)', '@objc(roiPathForImage:)', '@objc(roiPathForImage:inArray:)')]
    methods += [member(report, signature) for signature in (
        '@nonobjc internal func withoutReplacedReports(', '@nonobjc internal func takeInstance(ofReport')]
    with tempfile.TemporaryDirectory(prefix='horos-roi-reports-') as directory:
        work = Path(directory)
        (work / 'stage.swift').write_text(STAGE.replace('@HELPERS@', '\n\n'.join(helpers)).replace('@METHODS@', '\n\n'.join(methods)))
        (work / 'main.swift').write_text(DRIVER.replace('@MORE@', MORE))
        (work / 'guards.swift').write_text(objc_exception_guards.source())
        subprocess.run(['xcrun', 'clang', '-c', '-fobjc-exceptions', str(root / 'Horos/Sources/HorosObjCException.m'),
                        '-o', str(work / 'exceptions.o')], check=True, timeout=120)
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-module-cache-path', str(work / 'cache'),
                                '-import-objc-header', str(root / 'Horos/Sources/HorosObjCException.h'),
                                *isix_modules.module_flags('IsiXDatabase', work / 'internal'),
                                str(root / 'Horos/Sources/DicomStudy+ROIReports.swift'), str(work / 'stage.swift'), str(work / 'main.swift'),
                                str(work / 'guards.swift'), str(work / 'exceptions.o'),
                                '-o', str(work / 'check')],
                               capture_output=True, text=True, timeout=600)
        if built.returncode:
            print('FAIL: the sources do not compile with their doubles\n' + built.stderr[-3000:])
            return 1
        run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout + run.stderr).strip()[-3000:])
            return 1
    print('ROI reports of a shared database: what is not on the server yet stays and is read, the rest is the version the server has, '
          'and a download that fails leaves the copy there was')
    return 0


if __name__ == '__main__':
    sys.exit(main())
