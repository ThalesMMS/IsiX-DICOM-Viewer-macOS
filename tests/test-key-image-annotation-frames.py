#!/usr/bin/env python3
"""The key images of a study come back from its annotations SR on the frames the user chose.

Every frame of a multiframe object is an image of its own in the database, all
of one SOP Instance UID. DicomStudy.annotationsAsDictionary writes the frame of
such an image in its entry and applyAnnotationsFromDictionary: marks that frame
alone (KeyImageAnnotation of IsiXDatabase, which its Swift tests check).

The two real methods of DicomStudy.swift with the helpers they call, the real
isKeyImage, takeKeyImageAnnotation, numberOfFrames and SOP Instance UID of
DicomImage.swift and the real C encoding of the UID (DicomImage+CAPI.m) are
compiled here over Core Data classes with the attributes they use, in throwaway
SQLite stores. The dictionary goes through the XML property list the SR holds.
It is checked that:

- frames 2 and 5 of an object of 8, marked, are the only ones marked after the
  annotations are applied, in the same database and in one without marks, with
  single images and a second multiframe object of the same date beside them;
- a frame no longer marked leaves no other marked, and the last one leaves none;
- annotations without frames, as earlier versions wrote them, mark no frame of
  a multiframe object, keep the marks there are and still mark single images;
- isKeyImage answers the mark applied where it had answered another before;
- the entry of a single image is what it was, and the annotations of a study
  that did not change are equal each time, so that no new SR is written;
- a frame whose series was split from the entry's is found, and of two copies
  of an object the one in the entry's series is marked.

And, with the real setIsKeyImage:, the writing of the key frames in the DICOM
file (0028,6022) that it asks, over doubles of the threads, held back until the
test runs them, and of the file:

- frames marked and unmarked one after another before any of the threads runs
  leave in the file the frames of the database, whichever thread runs first;
- so do marks made between two writes, frames of one file in two series, and a
  single image, listed as frame 0; without a key frame the attribute leaves;
- no file is written with the preference off, or for a frame marked already;
- with the lock of the files held by another thread, as an export holds it for
  the file it copies, the mark is made at once and the file written once it is free;
- the images of a series marked or unmarked together (DicomImage.setIsKey(_:of:))
  archive the annotations once for each study, with every mark in them, and
  write each file once, on one thread, a multiframe file with all its frames.

The import reads that list back (DICOMImportRules.keyFrames of IsiXDICOMFile,
which its Swift tests check, for the indexer, whose marking
test-indexer-equivalence.py checks). Here, the text of the reader: it hands the
frames over as "keyFrames", with the comments of the files read alone, once the
frames of the file are known.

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
    var hasDICOM: NSNumber? { true }
    static let lock = NSRecursiveLock()
    static func dbModifyLock() -> NSRecursiveLock! { lock }
    /// The annotations SRs archived, which the index applies again.
    static var archived: [NSDictionary] = []
    func archiveAnnotationsAsDICOMSR() {
        let annotations: NSDictionary = annotationsAsDictionary()
        DicomStudy.archived.append(annotations)
        applyAnnotations(fromDictionary: annotations)
    }

    @METHODS@
}
'''

IMAGE = r'''
import CoreData
import Foundation
import IsiXDatabase

// What the writing of the key frames asks of the application.
struct PreferencesSource {
    static let process = PreferencesSource()
    static var writesFiles = true
    var preferences: PreferencesSource { self }
    subscript(_ key: Int) -> Bool { PreferencesSource.writesFiles }
}
enum DatabasePreferences { static let savedCommentsAndStatusInDICOMFiles = 0 }
final class DicomDatabase {
    init?(for context: NSManagedObjectContext?) {}
    func isLocal() -> Bool { true }
}
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ place: String) { print("exception in \(place): \(exception)") }
/// The threads asked, which wait for the test to run them.
final class ThreadsManager {
    static let one = ThreadsManager()
    var threads: [Thread] = []
    static func `default`() -> ThreadsManager? { one }
    func addThreadAndStart(_ thread: Thread) { threads.append(thread) }
}
extension Thread { var progress: CGFloat { get { -1 } set {} } }
struct DICOMAttributeTag {
    let name: String
    init?(tagString: String?) { guard let tagString else { return nil }; name = tagString }
}
/// The key frames each file lists, and how many times one was written.
enum XMLController {
    static var files: [String: String] = [:], writes = 0
    static func annotateDicom(_ tagAndValues: [Any]?, dicomFiles: [Any]) {
        for case let entry as [Any] in tagAndValues ?? [] {
            guard (entry.first as? DICOMAttributeTag)?.name == "(0028,6022)" else { continue }
            for file in dicomFiles as! [String] { files[file] = entry.count > 1 ? entry[1] as? String : nil; writes += 1 }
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

@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var seriesInstanceUID: String!
    @NSManaged var seriesDICOMUID: String!
    @NSManaged var date: Date!
    @NSManaged var study: DicomStudy!
    @NSManaged var images: NSSet!
}

@objc(DicomImage) final class DicomImage: NSManagedObject {
    var _sopInstanceUID: String?
    var _numberOfFrames: NSNumber?
    var _isKeyImage: NSNumber?
    @NSManaged var compressedSopInstanceUID: Data!
    @NSManaged var date: Date!
    @NSManaged var frameID: NSNumber!
    @NSManaged var storedIsKeyImage: NSNumber!
    @NSManaged var storedNumberOfFrames: NSNumber!
    @NSManaged var series: DicomSeries!
    /// The file of the object: one for all its frames.
    func completePath() -> String! { "/" + sopInstanceUID() }
    func inDatabaseFolder() -> NSNumber! { true }

    @METHODS@
}
'''

DRIVER = r'''
import CoreData
import Foundation

let folder = CommandLine.arguments[1]
var failures = 0
func check(_ condition: Bool, _ what: String) {
    if !condition { print("FAIL: \(what)"); failures += 1 }
}

func attributes(_ names: [String], _ type: NSAttributeType) -> [NSPropertyDescription] {
    names.map { let a = NSAttributeDescription(); a.name = $0; a.attributeType = type; a.isOptional = true; return a }
}
func relations(_ one: NSEntityDescription, _ name: String, toMany: Bool, _ other: NSEntityDescription, _ inverse: String) {
    let there = NSRelationshipDescription(), back = NSRelationshipDescription()
    there.name = name; there.destinationEntity = other; there.maxCount = 0
    back.name = inverse; back.destinationEntity = one; back.maxCount = toMany ? 0 : 1
    for r in [there, back] { r.isOptional = true; r.minCount = 0; r.deleteRule = .nullifyDeleteRule }
    there.inverseRelationship = back; back.inverseRelationship = there
    one.properties.append(there); other.properties.append(back)
}
let model: NSManagedObjectModel = {
    let entities = ["Study", "Series", "Image", "Album"].map { name -> NSEntityDescription in
        let e = NSEntityDescription(); e.name = name; return e
    }
    let study = entities[0], series = entities[1], image = entities[2], album = entities[3]
    study.managedObjectClassName = NSStringFromClass(DicomStudy.self)
    series.managedObjectClassName = NSStringFromClass(DicomSeries.self)
    image.managedObjectClassName = NSStringFromClass(DicomImage.self)
    let comments = ["comment", "comment2", "comment3", "comment4"]
    study.properties = attributes(["studyInstanceUID", "name", "patientID", "patientUID"] + comments, .stringAttributeType)
        + attributes(["stateText"], .integer32AttributeType)
    series.properties = attributes(["seriesInstanceUID", "seriesDICOMUID"] + comments, .stringAttributeType)
        + attributes(["stateText"], .integer32AttributeType) + attributes(["date"], .dateAttributeType)
    image.properties = attributes(["compressedSopInstanceUID"], .binaryDataAttributeType) + attributes(["date"], .dateAttributeType)
        + attributes(["frameID", "storedNumberOfFrames"], .integer32AttributeType) + attributes(["storedIsKeyImage"], .booleanAttributeType)
    album.properties = attributes(["name"], .stringAttributeType) + attributes(["smartAlbum"], .booleanAttributeType)
    relations(study, "series", toMany: false, series, "study")
    relations(series, "images", toMany: false, image, "series")
    relations(album, "studies", toMany: true, study, "albums")
    let m = NSManagedObjectModel(); m.entities = entities; return m
}()

let uid = "1.2.826.0.1.3680043.8.498.2982"
let cine = uid + ".1.1", other = uid + ".1.22", stillA = uid + ".2.1", stillB = uid + ".2.2"
let day = Date(timeIntervalSinceReferenceDate: 0)

/// A database of its own with one study.
final class Database {
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    init(_ name: String) {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                                at: URL(fileURLWithPath: folder).appendingPathComponent(name + ".sqlite"), options: nil)
        context.persistentStoreCoordinator = coordinator
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
        study.studyInstanceUID = uid
        study.name = "FRAMES^SYNTHETIC"
    }
    var study: DicomStudy { try! context.fetch(NSFetchRequest<DicomStudy>(entityName: "Study"))[0] }

    func series(_ number: Int) -> DicomSeries {
        let name = uid + ".\(number)"
        if let found = (study.series.allObjects as! [DicomSeries]).first(where: { $0.seriesInstanceUID == name }) { return found }
        let made = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context) as! DicomSeries
        made.seriesInstanceUID = name; made.seriesDICOMUID = name; made.study = study
        made.date = day.addingTimeInterval(Double(number))
        return made
    }

    /// The rows the indexer writes for a file: one per frame, with its frame and the number of them.
    func add(_ sop: String, frames: Int, series number: (Int) -> Int) {
        for frame in 0..<frames {
            let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context) as! DicomImage
            image.compressedSopInstanceUID = DicomImage.sopInstanceUIDEncode(sop)
            image.date = day
            if frames > 1 { image.frameID = NSNumber(value: frame) }
            image.numberOfFrames = NSNumber(value: frames)
            image.series = series(number(frame))
        }
        save()
    }
    func addExam() {
        add(cine, frames: 8) { _ in 1 }
        add(other, frames: 8) { _ in 1 }
        add(stillA, frames: 1) { _ in 2 }
        add(stillB, frames: 1) { _ in 2 }
    }
    func save() { do { try context.save() } catch { check(false, "saved: \(error)") } }

    var images: [DicomImage] { try! context.fetch(NSFetchRequest<DicomImage>(entityName: "Image")) }
    func image(_ sop: String, _ frame: Int, series number: Int? = nil) -> DicomImage {
        images.first { $0.sopInstanceUID() == sop && ($0.frameID?.intValue ?? 0) == frame
            && (number == nil || $0.series.seriesInstanceUID == uid + ".\(number!)") }!
    }
    func mark(_ sop: String, _ frame: Int, _ key: Bool = true, series: Int? = nil) {
        let image = image(sop, frame, series: series)
        image.storedIsKeyImage = key ? NSNumber(value: true) : nil
        image._isKeyImage = nil
        save()
    }
    /// The key images as the store has them, "<end of the UID>#<frame, from 1>".
    var keys: [String] {
        save()
        context.reset()
        return images.filter { $0.isKeyImage()?.boolValue == true }
            .map { "\($0.sopInstanceUID()!.dropFirst(uid.count))#\(($0.frameID?.intValue ?? 0) + 1)" }.sorted()
    }
    /// The annotations as the SR gives them back.
    func annotations() -> NSDictionary {
        let written = try! PropertyListSerialization.data(fromPropertyList: study.annotationsAsDictionary()!, format: .xml, options: 0)
        return try! PropertyListSerialization.propertyList(from: written, options: [], format: nil) as! NSDictionary
    }
}

/// `annotations` as an earlier version wrote them.
func withoutFrames(_ annotations: NSDictionary) -> NSDictionary {
    let copy = NSMutableDictionary(dictionary: annotations)
    copy["series"] = (annotations["series"] as! [[String: Any]]).map { series -> [String: Any] in
        var series = series
        series["images"] = (series["images"] as? [[String: Any]])?.map { $0.filter { $0.key != "frameID" } }
        return series
    }
    return copy
}
func entries(_ annotations: NSDictionary) -> [NSDictionary] {
    ((annotations["series"] as? [[String: Any]]) ?? []).flatMap { ($0["images"] as? [NSDictionary]) ?? [] }
}

let station = Database("station"), receiver = Database("receiver"), former = Database("former")
for database in [station, receiver, former] { database.addExam() }

// Frames 2 and 5 of the cine, frame 3 of the other object and a single image.
station.mark(cine, 1); station.mark(cine, 4); station.mark(other, 2); station.mark(stillA, 0)
let chosen = [".1.1#2", ".1.1#5", ".1.22#3", ".2.1#1"]
check(station.keys == chosen, "the marks made: \(station.keys)")
let annotations = station.annotations()
check(entries(annotations).contains(["isKeyImage": true, "sopInstanceUID": stillA] as NSDictionary),
      "the entry of a single image is as it was: \(entries(annotations))")
check(Set(entries(annotations).filter { $0["sopInstanceUID"] as? String == cine }.compactMap { $0["frameID"] as? Int }) == [1, 4],
      "the entries of the frames name them: \(entries(annotations))")
for _ in 0..<5 {
    station.context.reset()
    check(station.annotations() == annotations, "the annotations of an unchanged study are equal")
}

station.study.applyAnnotations(fromDictionary: annotations)
check(station.keys == chosen, "applied in the same database: \(station.keys)")

// A browser that showed the frame has its former answer cached.
let shown = receiver.image(cine, 4), untouched = receiver.image(cine, 5)
check(shown.isKeyImage()?.boolValue == false && untouched.isKeyImage()?.boolValue == false, "no mark in the receiver yet")
receiver.study.applyAnnotations(fromDictionary: annotations)
check(shown.isKeyImage()?.boolValue == true, "isKeyImage answers the mark applied")
check(untouched.isKeyImage()?.boolValue == false, "and none for the next frame")
check(receiver.keys == chosen, "applied in a database without marks: \(receiver.keys)")

// Frame 2 no longer marked, then none of the object.
station.mark(cine, 1, false)
station.study.applyAnnotations(fromDictionary: station.annotations())
check(station.keys == [".1.1#5", ".1.22#3", ".2.1#1"], "a frame no longer marked: \(station.keys)")
station.mark(cine, 4, false); station.mark(other, 2, false)
station.study.applyAnnotations(fromDictionary: station.annotations())
check(station.keys == [".2.1#1"], "no frame marked any more: \(station.keys)")

// Annotations of an earlier version.
let old = withoutFrames(annotations)
former.study.applyAnnotations(fromDictionary: old)
check(former.keys == [".2.1#1"], "annotations without frames mark the single image alone: \(former.keys)")
former.mark(cine, 6)
former.study.applyAnnotations(fromDictionary: old)
check(former.keys == [".1.1#7", ".2.1#1"], "and keep the marks there are: \(former.keys)")

// An entry that says the image is no key image.
let single = former.image(stillA, 0)
check(single.isKeyImage()?.boolValue == true, "the single image is a key image")
let denied = NSMutableDictionary(dictionary: old)
denied["series"] = [["seriesInstanceUID": uid + ".2", "seriesDICOMUID": uid + ".2",
                     "images": [["isKeyImage": false, "sopInstanceUID": stillA] as [String: Any]]] as [String: Any]]
former.study.applyAnnotations(fromDictionary: denied)
check(single.isKeyImage()?.boolValue == false, "isKeyImage answers the mark taken out")

// The frames in two series here, and a copy of the whole object in a third.
let split = Database("split")
split.add(cine, frames: 8) { $0 < 4 ? 1 : 2 }
split.study.applyAnnotations(fromDictionary: annotations)
check(split.keys == [".1.1#2", ".1.1#5"], "the frames are found in the series they are in: \(split.keys)")
let copies = Database("copies")
copies.add(cine, frames: 8) { _ in 3 }
copies.add(cine, frames: 8) { _ in 1 }
copies.study.applyAnnotations(fromDictionary: annotations)
check(copies.keys == [".1.1#2", ".1.1#5"], "one copy is marked: \(copies.keys)")
check(copies.image(cine, 1, series: 1).isKeyImage()?.boolValue == true, "the one of the entry's series")

// The key frames in the file.
let written = Database("written")
written.addExam()
written.add(uid + ".3.1", frames: 6) { $0 < 3 ? 3 : 4 }
/// The marks, each asked of the row as the viewer does.
func choose(_ sop: String, _ marks: [(frame: Int, key: Bool)]) {
    for mark in marks { written.image(sop, mark.frame).setIsKey(NSNumber(value: mark.key)) }
}
/// Runs the threads that wait, in `order` of their indexes when given.
func run(_ order: [Int]? = nil) {
    let threads = ThreadsManager.one.threads
    ThreadsManager.one.threads = []
    for i in order ?? Array(threads.indices) { threads[i].main() }
}
func listed(_ sop: String) -> String? { XMLController.files["/" + sop] }

choose(cine, [(2, true), (5, true)])
run()
check(listed(cine) == "2\\5", "two frames marked before the first is written: \(listed(cine) ?? "none")")
choose(cine, [(6, true), (2, false), (0, true)])
run([2, 0, 1])
check(listed(cine) == "0\\5\\6", "marked and unmarked, the last thread first: \(listed(cine) ?? "none")")
choose(cine, [(1, true)])
let first = ThreadsManager.one.threads
choose(cine, [(1, false), (7, true)])
first[0].main()
choose(cine, [(0, false)])
run([3, 2, 1, 0])
check(listed(cine) == "5\\6\\7", "marks between two writes: \(listed(cine) ?? "none")")
check(written.keys == [".1.1#6", ".1.1#7", ".1.1#8"], "the database has the same frames: \(written.keys)")
choose(cine, [(5, false), (6, false), (7, false)])
run([1, 2, 0])
check(listed(cine) == nil && listed(other) == nil, "no key frame any more: \(listed(cine) ?? "none")")
choose(uid + ".3.1", [(1, true), (4, true)])
choose(stillA, [(0, true)])
run()
check(listed(uid + ".3.1") == "1\\4", "the frames of one file in two series: \(listed(uid + ".3.1") ?? "none")")
check(listed(stillA) == "0" && listed(stillB) == nil, "a single image: \(listed(stillA) ?? "none")")
choose(stillA, [(0, false), (0, true), (0, false)])
run([2, 1, 0])
check(listed(stillA) == nil, "a single image no longer marked: \(listed(stillA) ?? "none")")
let writes = XMLController.writes
choose(uid + ".3.1", [(1, true)])
PreferencesSource.writesFiles = false
choose(cine, [(3, true)])
check(ThreadsManager.one.threads.isEmpty && XMLController.writes == writes, "a file is written for nothing")

// Marked while another thread holds the lock of the files, for 3 s at most.
PreferencesSource.writesFiles = true
let held = DispatchSemaphore(value: 0), leave = DispatchSemaphore(value: 0)
Thread.detachNewThread {
    DicomStudy.lock.lock()
    held.signal()
    _ = leave.wait(timeout: .now() + 3)
    DicomStudy.lock.unlock()
}
held.wait()
let asked = Date(), earlier = listed(cine)
choose(cine, [(6, true)])
check(Date().timeIntervalSince(asked) < 1.5, "a mark waits for the lock of the files")
let writer = ThreadsManager.one.threads.removeFirst()
writer.start()
Thread.sleep(forTimeInterval: 0.2)
check(listed(cine) == earlier, "the file is written with the lock taken")
leave.signal()
let deadline = Date(timeIntervalSinceNow: 10)
while !writer.isFinished && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
check(writer.isFinished && listed(cine) == "3\\6", "the file once the lock is free: \(listed(cine) ?? "none")")

// A series marked together: 200 files of an image, a file of 60 frames, and a second study.
let whole = Database("whole"), second = Database("second")
for i in 1...200 { whole.add(uid + ".5.\(i)", frames: 1) { _ in 5 } }
whole.add(uid + ".6.1", frames: 60) { _ in 6 }
second.addExam()
let still = whole.images.filter { $0.series.seriesInstanceUID == uid + ".5" }, frames = whole.images.filter { $0.series.seriesInstanceUID == uid + ".6" }
/// Marks `images` together: the SRs archived, the threads, and the writes of files.
func together(_ images: [DicomImage], _ key: Bool) -> [Int] {
    (DicomStudy.archived, XMLController.writes) = ([], 0)
    DicomImage.setIsKey(NSNumber(value: key), of: images)
    let threads = ThreadsManager.one.threads.count
    run()
    return [DicomStudy.archived.count, threads, XMLController.writes]
}
func marks() -> Int { DicomStudy.archived.last.map { entries($0).filter { $0["isKeyImage"] as? Bool == true }.count } ?? -1 }

var made = together(still, true)
check(made == [1, 1, 200] && marks() == 200, "200 images marked: SRs, threads, files \(made), \(marks()) marks in the SR")
check(still.allSatisfy { $0.isKeyImage().boolValue && listed($0.sopInstanceUID()) == "0" }, "each image and its file have the mark")
made = together(still, true)
check(made == [0, 0, 0], "marked already: \(made)")
made = together(frames, true)
check(made == [1, 1, 1] && marks() == 260, "60 frames marked: \(made), \(marks()) marks in the SR")
check(listed(uid + ".6.1") == (0..<60).map(String.init).joined(separator: "\\"), "the file has the 60 frames: \(listed(uid + ".6.1") ?? "none")")
second.mark(stillA, 0)
made = together(still + frames + second.images, false)
check(made == [2, 1, 202] && second.keys.isEmpty && whole.keys.isEmpty, "all unmarked, in two studies: \(made), \(whole.keys.count) left")
check(listed(uid + ".6.1") == nil && listed(still[0].sopInstanceUID()) == nil, "the files have no mark left")

if failures == 0 { print("ok") }
exit(failures == 0 ? 0 : 1)
'''


def main():
    study = (root / 'Horos/Sources/DicomStudy.swift').read_text(encoding='utf-8')
    image = (root / 'Horos/Sources/DicomImage.swift').read_text(encoding='utf-8')
    capi = (root / 'Horos/Sources/DicomImage+CAPI.m').read_text(encoding='utf-8')
    study_helpers = [member(study, f'fileprivate func {name}') for name in (
        'dicomStudyEqual(', 'dicomStudyValue(', 'dicomStudySavedValue(', 'dicomStudyEnumerate(', 'dicomStudyAdd(', 'dicomStudySet(', 'dicomStudyArg(',
        'dicomStudyPerform(_ object: Any, _ selector: String, _ argument: Any?)')]
    study_methods = [member(study, signature) for signature in (
        '@objc(applyAnnotationsFromDictionary:)', '@objc public dynamic func annotationsAsDictionary()', '@nonobjc func annotationsAsDictionary(saved')]
    study_methods.append(member((root / 'Horos/Sources/DicomStudy+Annotations.swift').read_text(encoding='utf-8'), '@nonobjc func imagesByAnnotation('))
    image_helpers = [member(image, signature) for signature in (
        'fileprivate func dicomImageEncode(', 'extension NSData {', 'fileprivate func dicomImageArray(', 'fileprivate func dicomImageDictionary(')]
    image_methods = [member(image, signature) for signature in (
        '@objc(sopInstanceUIDEncodeString:)', '@objc public func sopInstanceUID() -> String!',
        '@objc public dynamic var numberOfFrames: NSNumber!', '@objc public func isKeyImage() -> NSNumber!',
        'func takeKeyImageAnnotation(', '@objc(setIsKeyImage:)', '@nonobjc static func setIsKey(', 'private func storeIsKey(',
        '@objc(dcmodifyThread:)', 'private static func askKeyFrames(', '@objc private func writeKeyFramesThread(', 'private func writeKeyFrames(')]
    image_methods.append(member((root / 'Horos/Sources/DicomImage+DatabaseFile.swift').read_text(encoding='utf-8'), '@nonobjc static func databaseFiles('))
    encoding = capi[capi.index('#import "DicomImage.h"') + len('#import "DicomImage.h"'):capi.index('NSString* sopInstanceUIDDecode(')]
    decoding = capi[capi.index('NSString* sopInstanceUIDDecode('):]
    decoding = decoding[:decoding.index('\n}\n') + 3]

    reader = (root / 'Horos/Sources/DicomFile+DICOMReading.swift').read_text(encoding='utf-8')
    reading = member(reader, 'private final func readAttributes(')
    at = reading.find('DICOMImportRules.keyFrames(in: ascii(DicomFileTag.frameOfInterestDescription) as String?, frames: horos_numberOfFrames)')
    if ('static let frameOfInterestDescription: UInt32 = 0x0028_6022' not in reader or at < 0
            or '"keyFrames")' not in member(reading[reading.rfind('if commentsFromDICOMFiles() {', 0, at):], 'if commentsFromDICOMFiles() {')
            or at < reading.index('limitFrames(of:') or at < reading.index('readStructuredReport(')):
        print('FAIL: the import does not read the key frames the application writes in the files')
        return 1

    with tempfile.TemporaryDirectory(prefix='horos-key-frames-') as directory:
        work = Path(directory)
        (work / 'Encoding.h').write_text('#import <Foundation/Foundation.h>\nNSString* sopInstanceUIDDecode( unsigned char *r, int length);\n'
                                         'void* sopInstanceUIDEncode( NSString *sopuid);\n')
        (work / 'Encoding.m').write_text('#import "Encoding.h"\n' + encoding + decoding)
        (work / 'study.swift').write_text(STUDY.replace('@HELPERS@', '\n\n'.join(study_helpers)).replace('@METHODS@', '\n\n'.join(study_methods)))
        (work / 'image.swift').write_text(IMAGE.replace('@HELPERS@', '\n\n'.join(image_helpers)).replace('@METHODS@', '\n\n'.join(image_methods)))
        (work / 'main.swift').write_text(DRIVER)
        target = ['-target', 'arm64-apple-macos15.0']
        subprocess.run(['xcrun', 'clang', '-c', '-w', '-fobjc-arc', *target, '-I', str(work), str(work / 'Encoding.m'),
                        '-o', str(work / 'Encoding.o')], check=True, timeout=120)
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', *target,
                                '-module-cache-path', str(work / 'cache'), '-import-objc-header', str(work / 'Encoding.h'),
                                *isix_modules.module_flags('IsiXDatabase', work / 'internal', target),
                                str(work / 'study.swift'), str(work / 'image.swift'), str(work / 'main.swift'),
                                str(work / 'Encoding.o'), '-o', str(work / 'check')],
                               capture_output=True, text=True, timeout=600)
        if built.returncode:
            print('FAIL: the sources do not compile with their doubles\n' + built.stderr[-4000:])
            return 1
        (work / 'stores').mkdir()
        run = subprocess.run([str(work / 'check'), str(work / 'stores')], capture_output=True, text=True, timeout=120)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout + run.stderr).strip()[-4000:] or f'FAIL: the check exited with {run.returncode}')
            return 1
    print('PASS: the annotations SR of a study brings its key images back on the frames that were marked, in its database '
          'and in another, one without frames marks no frame of a multiframe object, and isKeyImage answers at once; the file lists the frames of the database, '
          'whichever writing thread runs first; a series marked together archives one SR a study and writes each file once')
    return 0


if __name__ == '__main__':
    sys.exit(main())
