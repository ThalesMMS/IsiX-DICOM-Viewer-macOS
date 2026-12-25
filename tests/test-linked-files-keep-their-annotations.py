#!/usr/bin/env python3
"""A comment, a state or a key image is not written in the files of an exam that is only linked.

With "Save comments and status in DICOM files", which is on unless turned off,
these edits are also written in the DICOM files. An exam imported as a link, or
of a disk opened as a source, has them in a folder of somebody else.

The four real setters that write (-setComment: and -setStateText: of
DicomStudy, -horos_setComment: of DicomSeries, -setIsKeyImage: of DicomImage),
their threads and the rule that picks the files (DicomImage+DatabaseFile.swift)
are compiled here over Core Data and files on disk, with a double of the
editor of the files, which appends to each what it is given and leaves it with
the mode the real one does. It is checked that:

- the files of a linked exam keep their bytes, mode and dates through the four
  edits, and "Updating DICOM files..." does not show up in Activity;
- the index has the four values and the annotations SR is asked for each;
- an exam copied into the database has them written in its files as before, the
  comment and the state in all, the comment of a series in those of the series,
  the mark in that of the image;
- of a study with both, the copied ones alone are written.

No app and no DICOM file are needed.
"""
from pathlib import Path
import importlib.util
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402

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


STUDY = r'''
import CoreData
import Foundation
import IsiXDatabase

@HELPERS@

@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var series: NSSet!
    var hasDICOM: NSNumber! { true }
    var reportURL: String! { nil }
    var archived = 0
    static let lock = NSRecursiveLock()
    static func dbModifyLock() -> NSRecursiveLock! { lock }
    func archiveAnnotationsAsDICOMSR() { archived += 1 }
    func archiveValidatedReportAsDICOMPDF() {}
    func paths() -> NSSet! { value(forKeyPath: "series.@distinctUnionOfSets.images.completePath") as? NSSet }
    func images() -> NSSet! {
        let all = NSMutableSet()
        for case let one as DicomSeries in series { all.addObjects(from: Array(one.images)) }
        return all
    }

    @METHODS@
}
'''

SERIES = r'''
import CoreData
import Foundation

@HELPERS@

@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var study: DicomStudy!
    @NSManaged var images: Set<AnyHashable>!
    @objc(paths) func pathsSet() -> NSSet! { value(forKeyPath: "images.completePath") as? NSSet }

    @METHODS@
}
'''

IMAGE = r'''
import CoreData
import Foundation
import IsiXDatabase

// What the four setters ask of the application.
struct PreferencesSource {
    static let process = PreferencesSource()
    var preferences: PreferencesSource { self }
    /// The files are written; no PDF of a validated report is asked for.
    subscript(_ key: Int) -> Bool { key == DatabasePreferences.savedCommentsAndStatusInDICOMFiles }
}
enum DatabasePreferences { static let savedCommentsAndStatusInDICOMFiles = 0, generatesDICOMPDFWhenValidated = 1 }
enum StudyStates { static func stateChanged(of study: DicomStudy, from former: Int32, to state: Int32) {} }
final class DicomDatabase {
    init?(for context: NSManagedObjectContext?) {}
    func isLocal() -> Bool { true }
}
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ place: String) { print("exception in \(place): \(exception)") }
/// The threads Activity shows, which the test runs.
final class ThreadsManager {
    static let one = ThreadsManager()
    var threads: [Thread] = []
    static func `default`() -> ThreadsManager! { one }
    func addThreadAndStart(_ thread: Thread) { threads.append(thread) }
}
extension Thread {
    var status: String? { get { nil } set {} }
    var progress: CGFloat { get { -1 } set {} }
}
struct DICOMAttributeTag {
    let name: String
    init?(tagString: String?) { guard let tagString else { return nil }; name = tagString }
}
/// The editor of the files: a new file, of mode 0600, in the place of each.
enum XMLController {
    static func annotateDicom(_ tagAndValues: [Any]?, dicomFiles: [Any]) {
        for case let entry as [Any] in tagAndValues ?? [] {
            for file in dicomFiles as! [String] {
                let line = "\((entry[0] as! DICOMAttributeTag).name)=\(entry.count > 1 ? entry[1] : "")\n"
                try! (try! Data(contentsOf: URL(filePath: file)) + Data(line.utf8)).write(to: URL(filePath: file), options: .atomic)
                try! FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
            }
        }
    }
}
// The guards of HorosObjCException+Guards.swift, running each body.
enum HorosObjCException {
    @discardableResult
    static func logged(_ function: String, stack: Bool = false, _ body: () -> Void) -> Bool { body(); return false }
    @discardableResult
    static func synchronized<T>(_ object: AnyObject?, _ body: () -> T) -> T { body() }
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}

@HELPERS@

@objc(DicomImage) final class DicomImage: NSManagedObject {
    var _isKeyImage: NSNumber?
    @NSManaged var file: String!
    @NSManaged var isLinked: Bool
    @NSManaged var frameID: NSNumber!
    @NSManaged var numberOfFrames: NSNumber!
    @NSManaged var storedIsKeyImage: NSNumber!
    @NSManaged var series: DicomSeries!
    @objc func completePath() -> String! { file }
    func inDatabaseFolder() -> NSNumber! { NSNumber(value: !isLinked) }

    @METHODS@
}
'''

DRIVER = r'''
import CoreData
import Foundation

let folder = CommandLine.arguments[1]
var failures = 0
func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL: \(what)"); failures += 1 } }

func attributes(_ names: [String], _ type: NSAttributeType) -> [NSPropertyDescription] {
    names.map { let a = NSAttributeDescription(); a.name = $0; a.attributeType = type; a.isOptional = true; return a }
}
func relation(_ one: NSEntityDescription, _ name: String, _ other: NSEntityDescription, _ inverse: String) {
    let there = NSRelationshipDescription(), back = NSRelationshipDescription()
    (there.name, there.destinationEntity, there.maxCount) = (name, other, 0)
    (back.name, back.destinationEntity, back.maxCount) = (inverse, one, 1)
    (there.inverseRelationship, back.inverseRelationship) = (back, there)
    one.properties.append(there); other.properties.append(back)
}
let model: NSManagedObjectModel = {
    let entities = ["DicomStudy", "DicomSeries", "DicomImage"].map { name -> NSEntityDescription in
        let e = NSEntityDescription(); e.name = name; e.managedObjectClassName = name; return e
    }
    for each in entities.prefix(2) { each.properties = attributes(["comment"], .stringAttributeType) + attributes(["stateText"], .integer32AttributeType) }
    entities[2].properties = attributes(["file"], .stringAttributeType) + attributes(["isLinked", "storedIsKeyImage"], .booleanAttributeType)
        + attributes(["frameID", "numberOfFrames"], .integer32AttributeType)
    relation(entities[0], "series", entities[1], "study")
    relation(entities[1], "images", entities[2], "series")
    let m = NSManagedObjectModel(); m.entities = entities; return m
}()
let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
_ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
context.persistentStoreCoordinator = coordinator

/// What a file is: its bytes, its mode, its date and its inode.
func state(_ path: String) -> [String] {
    let attributes = try! FileManager.default.attributesOfItem(atPath: path)
    return [try! String(contentsOfFile: path, encoding: .utf8)] + [FileAttributeKey.posixPermissions, .modificationDate, .systemFileNumber].map { "\(attributes[$0]!)" }
}

/// Edits a study of two series of two images each, linked or not, and answers the files written and what each has.
func edit(_ name: String, linked: [Bool]) -> (written: [Int: [String]], threads: Int) {
    let new = { (name: String) in NSEntityDescription.insertNewObject(forEntityName: name, into: context) }
    let study = new("DicomStudy") as! DicomStudy
    let series = [new("DicomSeries") as! DicomSeries, new("DicomSeries") as! DicomSeries]
    let images = linked.enumerated().map { place, isLinked -> DicomImage in
        let image = new("DicomImage") as! DicomImage
        image.file = "\(folder)/\(name)-\(place).dcm"
        (image.isLinked, image.series, series[place / 2].study) = (isLinked, series[place / 2], study)
        try! "pixels\n".write(toFile: image.file, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o664, .modificationDate: Date(timeIntervalSinceReferenceDate: 1000)], ofItemAtPath: image.file)
        return image
    }
    try! context.save()
    let before = images.map { state($0.file) }
    study.comment = "of the study"
    study.stateText = 3
    series[0].horosSetComment("of the series")
    images[0].setIsKey(true)
    let threads = ThreadsManager.one.threads
    ThreadsManager.one.threads = []
    for thread in threads { thread.main() }

    try! context.save()
    context.refreshAllObjects()
    check(study.comment == "of the study" && study.stateText == 3 && series[0].value(forKey: "comment") as? String == "of the series"
          && images[0].storedIsKeyImage == true, "\(name): the index has the four edits")
    check(study.archived == 4, "\(name): an annotations SR for each edit: \(study.archived)")
    var written: [Int: [String]] = [:]
    for (place, image) in images.enumerated() {
        let now = state(image.file)
        if now != before[place] { written[place] = now[0].components(separatedBy: "\n").dropFirst().filter { !$0.isEmpty }.sorted() }
    }
    return (written, threads.count)
}

let ofStudy = ["(0032,4000)=of the study", "(4008,0212)=3"], ofSeries = ["(0020,4000)=of the series"] + ofStudy
let marked = (["(0028,6022)=0"] + ofSeries).sorted()
let linked = edit("linked", linked: [true, true, true, true])
check(linked.written.isEmpty, "the files of a linked exam were written: \(linked.written)")
check(linked.threads == 0, "Activity shows the writing of no file: \(linked.threads)")
let copied = edit("copied", linked: [false, false, false, false])
check(copied.written == [0: marked, 1: ofSeries, 2: ofStudy, 3: ofStudy] && copied.threads == 4, "the files of a copied exam: \(copied)")
let mixed = edit("mixed", linked: [true, false, true, false])
check(mixed.written == [1: ofSeries, 3: ofStudy] && mixed.threads == 3, "the files of an exam with both: \(mixed)")

if failures == 0 { print("ok") }
exit(failures == 0 ? 0 : 1)
'''


def main():
    def source(name):
        return (root / 'Horos/Sources' / name).read_text(encoding='utf-8')
    study, series, image = source('DicomStudy.swift'), source('DicomSeries.swift'), source('DicomImage.swift')
    parts = {
        'study.swift': STUDY.replace('@HELPERS@', '\n\n'.join(member(study, f'fileprivate func {name}(') for name in (
            'dicomStudyEqual', 'dicomStudyLength', 'dicomStudySingularPluralCount', 'dicomStudyModifyDictionary')))
        .replace('@METHODS@', '\n\n'.join(member(study, signature) for signature in (
            '@objc public dynamic var comment: String!', 'private func setComment(', '@objc public dynamic var stateText: NSNumber!',
            '@objc(dcmodifyThread:)'))),
        'series.swift': SERIES.replace('@HELPERS@', '\n\n'.join(member(series, f'fileprivate func {name}(') for name in (
            'dicomSeriesDictionary', 'dicomSeriesLength', 'dicomSeriesIsEqual', 'dicomSeriesSingularPluralCount')))
        .replace('@METHODS@', '\n\n'.join(member(series, signature) for signature in ('@objc(horos_setComment:)', '@objc(dcmodifyThread:)'))),
        'image.swift': IMAGE.replace('@HELPERS@', '\n\n'.join(member(image, f'fileprivate func {name}(') for name in (
            'dicomImageArray', 'dicomImageDictionary')))
        .replace('@METHODS@', '\n\n'.join(member(image, signature) for signature in (
            '@objc(setIsKeyImage:)', '@nonobjc static func setIsKey(', 'private func storeIsKey(', '@objc(dcmodifyThread:)',
            'private static func askKeyFrames(', '@objc private func writeKeyFramesThread(', 'private func writeKeyFrames('))
            + '\n\n' + member(source('DicomImage+DatabaseFile.swift'), '@nonobjc static func databaseFiles(')),
        'main.swift': DRIVER,
    }
    with tempfile.TemporaryDirectory(prefix='horos-linked-annotations-') as directory:
        work = Path(directory)
        for name, text in parts.items():
            (work / name).write_text(text)
        (work / 'files').mkdir()
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-module-cache-path', str(work / 'cache'),
                                *isix_modules.module_flags('IsiXDatabase', work / 'internal'),
                                *(str(work / name) for name in parts), '-o', str(work / 'check')],
                               capture_output=True, text=True, timeout=600)
        if built.returncode:
            print('FAIL: the sources do not compile with their doubles\n' + built.stderr[-3000:])
            return 1
        run = subprocess.run([str(work / 'check'), str(work / 'files')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout + run.stderr).strip()[-3000:])
            return 1
    print('comments, state and key images: in the index and the annotations SR of every exam, and in the DICOM files of the database alone')
    return 0


if __name__ == '__main__':
    sys.exit(main())
