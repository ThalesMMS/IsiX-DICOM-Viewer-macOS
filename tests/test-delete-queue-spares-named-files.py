#!/usr/bin/env python3
"""The delete queue leaves on the disk a file that a record of the index still names.

A record that leaves the index queues its file, and the queue unlinked whatever
it held. Several records can name one file: the frames of a multiframe file, the
series of a file that is not DICOM, and, in an index where an import was once
given the number of a file that was gone, a record of another image, of another
study. Deleting the old study there deleted the file of the new one, whose
images were lost without a word.

The queue now asks the index, once for each batch and after the save that took
the records out, which of its files records still name, and those stay.

- queue: DatabaseDeleteQueue.swift, compiled as it is with IsiXDatabase, over a
  SQLite store of the application's data model (compiled with momc) and files
  of its own. A batch deletes what no record names and leaves what one does: by
  number, by name in the data folder, by path outside it. The file goes once
  its last record has. A batch of three thousand files asks the store once for
  the numbers and once for the other names. With no database open for the
  folder the queue keeps the originals and retries when the store returns.
- linked originals: what the user deletes with the images, StudyDeletion's, asks the
  same index: the file of a linked multiframe stays until its last frame goes, and an
  ANALYZE pair and its empty folder go once no record names them.
- sends: a file that a DICOM send has yet to read stays, queued and in the saved
  queue, without a deletion thread for it at each turn of the timer, and goes
  once the send is over.
- waiting: the automatic cleanup counts the files that wait as space about to come
  back. It is told of them from the moment they are queued until their batch ends,
  whether they are in memory or in the saved queue, and of none while the saved
  queue cannot be read.
- rebuild: the queue that a cancelled batch left saved is ended before a rebuild
  lists the files of the database, with the former index still there to say which
  of them another study names. The rebuild finds those and none of a deleted study,
  which would be back in the list with its deletion forgotten. While they wait,
  all of them, those of a send included, are what Find Unindexed Files leaves alone.
- link: a data folder that is a link to another disk. The images name their files
  under the link and the folder is read where it leads: a file another image names
  stays there too.
- during a batch: a batch held after its first file, as one of thousands on a
  slow disk. Saving the queue, which every change of database does on the main
  thread, waited for its last file; it returns at once, and what was queued
  meanwhile, a file of the batch among it, is still in the saved queue when the
  batch ends, and goes with the next. Quitting stops the batch at the next file
  and the next launch deletes the rest.
- text: an image queues its file after the save of the deletion went well, so
  the index the queue asks no longer has its record.

`<git revision>` as an optional argument reads the queue from that revision,
the negative control.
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
root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
QUEUE = 'Horos/Sources/DatabaseDeleteQueue.swift'
IMAGE = 'Horos/Sources/DicomImage.swift'
MODEL = root / 'Horos/Models/OsiriXDB_DataModel.xcdatamodeld'


def source(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode()
    return (root / path).read_text(encoding='utf-8')


def fail(message):
    print('FAIL:', message)
    sys.exit(1)


if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc, momc)', file=sys.stderr)
    sys.exit(SKIPPED)

DOUBLES = r'''
import CoreData
import Foundation

// What DatabaseDeleteQueue.swift reaches in the application.
enum ActivityThread {
    static func startListed(name: String, keepsAwake: Bool, configure: (Thread) -> Void, _ body: @escaping @Sendable () -> Void) {
        started += 1
        Thread(block: body).start()
    }
    nonisolated(unsafe) static var started = 0
}
enum BrowserObjC {
    static func singularPlural(_ count: Int, _ singular: String, _ plural: String) -> String { return "\(count) \(count == 1 ? singular : plural)" }
}
/// Holds a batch where it says how far it is, after its first file.
enum Pace {
    nonisolated(unsafe) static var held = false
    static let reached = DispatchSemaphore(value: 0), goesOn = DispatchSemaphore(value: 0)
}
extension Thread {
    var status: String? { get { return nil } set { if Pace.held { Pace.held = false; Pace.reached.signal(); Pace.goesOn.wait() } } }
    var progress: CGFloat { get { return 0 } set {} }
}

/// The files that sends have yet to read.
final class Sends: @unchecked Sendable { var files: Set<String> = [] }

/// The databases that are open, by their folders.
final class DicomDatabase {
    nonisolated(unsafe) static var open: [String: DicomDatabase] = [:]
    /// Held by a test to make the deletion wait at the index.
    static let asking = NSLock()
    static func existingDatabase(atPath path: String!) -> DicomDatabase! { return asking.withLock { open[path] } }
    let folder: String
    var managedObjectContext: NSManagedObjectContext?
    init(folder: String) { self.folder = folder }
    var dataBaseDirPath: String! { return folder }
    func dataDirPath() -> String! { return ((folder as NSString).appendingPathComponent("DATABASE.noindex") as NSString).resolvingSymlinksInPath }
}
'''

DRIVER = r'''
import CoreData
import Foundation
import IsiXDatabase

var failures: [String] = []
@MainActor func check(_ condition: Bool, _ message: String) { if !condition { failures.append(message) } }

let files = FileManager.default
let base = CommandLine.arguments[1]
let model = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))!.copy() as! NSManagedObjectModel
// The classes of the application are not here: the records are plain managed objects.
for entity in model.entities { entity.managedObjectClassName = "NSManagedObject" }
let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
_ = try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                        at: URL(fileURLWithPath: (base as NSString).appendingPathComponent("Database.sql")), options: nil)
let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
context.persistentStoreCoordinator = coordinator
let database = DicomDatabase(folder: base)
database.managedObjectContext = context
DicomDatabase.open[base] = database
let data = database.dataDirPath()! as NSString
let outside = (base as NSString).appendingPathComponent("elsewhere") as NSString

@MainActor func numbered(_ number: Int) -> String { return data.appendingPathComponent("10000/\(number).dcm") }
@MainActor func write(_ path: String) {
    try! files.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    files.createFile(atPath: path, contents: Data("synthetic".utf8))
}

/// A record of an image, naming its file by a number or by a string.
@discardableResult
@MainActor func record(number: Int? = nil, string: String? = nil) -> NSManagedObject {
    return try! context.performAndWait { () throws -> NSManagedObject in
        let made = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context)
        if let number { made.setValue(NSNumber(value: number), forKey: "pathNumber") }
        if let string { made.setValue(string, forKey: "pathString") }
        try context.save()
        return made
    }
}

// A linked image and its companion must survive a refused deletion.
let folder = outside.appendingPathComponent("linked-pair")
let header = (folder as NSString).appendingPathComponent("test.hdr")
let pixels = (folder as NSString).appendingPathComponent("test.img")
write(header)
write(pixels)
record(string: header)
let readOnly = NSPersistentStoreCoordinator(managedObjectModel: model)
_ = try readOnly.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
    at: coordinator.persistentStores[0].url, options: [NSReadOnlyPersistentStoreOption: true])
@MainActor func removeLink(_ store: NSPersistentStoreCoordinator) throws -> Bool {
    let worker = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    worker.persistentStoreCoordinator = store
    let query = NSFetchRequest<NSManagedObject>(entityName: "Image")
    query.predicate = NSPredicate(format: "pathString == %@", header)
    let row = try worker.fetch(query).first!
    worker.delete(row)
    let saved: Bool
    do {
        try worker.save()
        saved = true
    } catch {
        worker.rollback()
        saved = false
    }
    StudyDeletion.removeLinkedFiles([header], deletionSaved: saved) { IndexedDataFiles.stillNamed(among: $0, inDatabaseAt: base) }
    return saved
}
check(try !removeLink(readOnly), "the read-only store accepted the deletion")
check(files.fileExists(atPath: header) && files.fileExists(atPath: pixels), "the refused save lost the linked files")
check(try removeLink(coordinator), "the retry on a writable store failed")
check(!files.fileExists(atPath: folder), "the saved deletion left the pair or its empty folder")

// A linked multiframe file is the file of all its frames: it goes with the last of them.
let multiframe = outside.appendingPathComponent("multiframe.dcm")
write(multiframe)
let linkedFrames = [record(string: multiframe), record(string: multiframe), record(string: multiframe)]
@MainActor func removeFrames(_ frames: [NSManagedObject]) -> StudyDeletion.OriginalsLeft {
    try! context.performAndWait { () throws -> Void in
        frames.forEach(context.delete)
        try context.save()
    }
    return StudyDeletion.removeLinkedFiles(frames.map { _ in multiframe }, deletionSaved: true) { IndexedDataFiles.stillNamed(among: $0, inDatabaseAt: base) }
}
let partly = removeFrames(Array(linkedFrames[..<2]))
check(files.fileExists(atPath: multiframe) && partly.inUse == [multiframe], "deleting two of three frames deleted the linked file, which the third shows")
let wholly = removeFrames([linkedFrames[2]])
check(!files.fileExists(atPath: multiframe) && wholly.inUse.isEmpty && wholly.failed.isEmpty, "a linked file stays without any of its frames")

/// As the application does: the record leaves the index, the save goes well, and then its file is queued.
@MainActor func delete(_ records: [NSManagedObject], queueing paths: [String], in queue: DatabaseDeleteQueue) {
    try! context.performAndWait { () throws -> Void in
        records.forEach(context.delete)
        try context.save()
    }
    paths.forEach { queue.add($0, in: base) }
}

let queue = DatabaseDeleteQueue()
nonisolated(unsafe) var reported: [String] = []
@MainActor func run(_ folder: String? = base) { queue.deleteQueued(in: folder) { failures in reported += failures.map(\.path) } }

// Number 5 is named by the record of an old image, whose own file is gone, and by
// the record of the image the file is of. 6 has one record. 7 is a multiframe
// file of three frames. 8.tif holds two series. Two files are linked from outside.
let old = record(number: 5), new = record(number: 5), alone = record(number: 6)
let frames = [record(number: 7), record(number: 7), record(number: 7)]
let seriesOne = record(string: "8.tif"), seriesTwo = record(string: "8.tif")
let linked = outside.appendingPathComponent("linked.dcm"), free = outside.appendingPathComponent("free.dcm")
let linkedOne = record(string: linked), linkedTwo = record(string: linked), freeOne = record(string: free)
let tif = data.appendingPathComponent("10000/8.tif")
([5, 6, 7].map(numbered) + [tif, linked, free]).forEach(write)

delete([old, alone, frames[0], seriesOne, linkedOne, freeOne], queueing: [numbered(5), numbered(6), numbered(7), tif, linked, free], in: queue)
run()
check(files.fileExists(atPath: numbered(5)), "the file of an image was deleted with the record of another image that named it")
check(!files.fileExists(atPath: numbered(6)), "a file no record names any more stayed on the disk")
check(files.fileExists(atPath: numbered(7)), "a multiframe file was deleted while records of its other frames stay")
check(files.fileExists(atPath: tif), "a file of two series, named by its name, was deleted while the record of the other series stays")
check(files.fileExists(atPath: linked), "a file outside the database was deleted while another record names it")
check(!files.fileExists(atPath: free), "a file outside the database that no record names any more stayed on the disk")
check(queue.count == 0, "the files that stay were left in the queue")

// Each file goes once its last record has.
delete([new, frames[1], frames[2], seriesTwo, linkedTwo], queueing: [numbered(5), numbered(7), numbered(7), tif, linked], in: queue)
run()
for path in [numbered(5), numbered(7), tif, linked] {
    check(!files.fileExists(atPath: path), "\((path as NSString).lastPathComponent) stayed on the disk once no record named it")
}

// A batch of three thousand files, a few of which records still name.
let many = (1000..<4000).map(numbered) + (0..<300).map { data.appendingPathComponent("10000/\($0).jpg") }
many.forEach(write)
let kept = [1000, 2500, 3999]
kept.forEach { record(number: $0) }
record(string: "150.jpg")
many.forEach { queue.add($0, in: base) }
FileHandle.standardError.write(Data("BATCH BEGINS\n".utf8))
run()
FileHandle.standardError.write(Data("BATCH ENDS\n".utf8))
let left = many.filter { files.fileExists(atPath: $0) }.map { ($0 as NSString).lastPathComponent }.sorted()
check(left == ["1000.dcm", "150.jpg", "2500.dcm", "3999.dcm"], "of a batch of 3300 files, those left on the disk are \(left.count): \(left.prefix(8))")

// Switching to another database must still consult the owning index.
write(numbered(12))
record(number: 12)
write(numbered(13))
queue.add(numbered(12), in: base)
queue.add(numbered(13), in: base)
run(outside as String)
check(files.fileExists(atPath: numbered(12)), "a database switch lost an indexed file")
check(!files.fileExists(atPath: numbered(13)), "a database switch skipped a valid deletion")

// No index can be consulted. Keep both the file and the pending request.
DicomDatabase.open = [:]
record(number: 9)
write(numbered(9))
queue.add(numbered(9), in: base)
run()
let pending = (base as NSString).appendingPathComponent(DatabaseDeleteQueue.savedQueueName)
check(files.fileExists(atPath: numbered(9)) && files.fileExists(atPath: pending), "unavailable index lost a file or its journal")
DicomDatabase.open[base] = database
run()
check(files.fileExists(atPath: numbered(9)) && !files.fileExists(atPath: pending), "pending queue did not retry against the original index")

// The files that wait, as the cleanup asks for them.
check(queue.waitingFiles(in: base).isEmpty, "files wait after the last batch: \(queue.waitingFiles(in: base).count)")
write(numbered(20))
queue.add(numbered(20), in: base)
check(queue.waitingFiles(in: base) == [numbered(20)], "a queued file does not wait")
check(queue.waitingFiles(in: outside as String).isEmpty, "a file waits in another database")
// The deletion under way, held at the index, and another file behind it.
DicomDatabase.asking.lock()
queue.startDeletion(in: { base }) { _ in }
while queue.count > 0 {
    check(queue.waitingFiles(in: base) == [numbered(20)], "a file stopped waiting while the queue was saved")
}
write(numbered(21))
queue.add(numbered(21), in: base)
check(queue.waitingFiles(in: base) == [numbered(20), numbered(21)], "the files of a batch in progress and behind it: \(queue.waitingFiles(in: base))")
DicomDatabase.asking.unlock()
queue.deleteNow(in: base) { failures in fatalError("\(failures)") }
check(queue.waitingFiles(in: base).isEmpty && !files.fileExists(atPath: numbered(20)) && !files.fileExists(atPath: numbered(21)), "files wait after they were deleted")

// Files of a send that is not over: they stay, queued and saved, and no thread starts for them alone.
let sends = Sends()
let sending = DatabaseDeleteQueue(filesBeingSent: { sends.files })
sends.files = [numbered(30), numbered(31)]
for number in 30...32 { write(numbered(number)); sending.add(numbered(number), in: base) }
sending.deleteQueued(in: base) { reported += $0.map(\.path) }
check(files.fileExists(atPath: numbered(30)) && files.fileExists(atPath: numbered(31)), "a file was deleted before it was sent")
check(!files.fileExists(atPath: numbered(32)), "a file no send has stayed on the disk")
check(sending.count == 2 && files.fileExists(atPath: pending), "the files of the send are not kept for later: \(sending.count)")
check(sending.waitingFiles(in: base).isEmpty, "the cleanup counts the files of the send as space about to come back")
let started = ActivityThread.started
for _ in 0..<3 {
    sending.takeBackSavedQueue(in: base)
    sending.startDeletion(in: { base }) { _ in }
}
check(sending.count == 2 && ActivityThread.started == started, "each turn of the timer queues the files of the send again, or starts a thread for them")
// One was sent, then the send ends; the next launch would find the last in the saved queue.
sends.files = [numbered(31)]
sending.deleteQueued(in: base) { reported += $0.map(\.path) }
check(!files.fileExists(atPath: numbered(30)) && files.fileExists(atPath: numbered(31)) && sending.count == 1, "the file that was sent does not go")
sends.files = []
let relaunched = DatabaseDeleteQueue()
relaunched.takeBackSavedQueue(in: base)
check(relaunched.count == 1, "the next launch does not find the file")
sending.deleteQueued(in: base) { reported += $0.map(\.path) }
check(!files.fileExists(atPath: numbered(31)) && sending.count == 0 && !files.fileExists(atPath: pending), "the files stay after the send is over")

// The user deletes two studies and rebuilds at once. The batch under way is cancelled as it
// begins and leaves its queue saved; one of the files is also the file of a study that stays.
@MainActor func scan() -> Set<String> {
    return Set(RebuildScan.files(dataFolder: data as String, roisFolder: nil) { try? files.contentsOfDirectory(atPath: $0) })
}
let before = scan()
let ofTheDeleted = record(number: 40), alsoOfTheDeleted = record(number: 41)
record(number: 41)
[40, 41].map(numbered).forEach(write)
let interrupted = DatabaseDeleteQueue(filesBeingSent: { sends.files })
delete([ofTheDeleted, alsoOfTheDeleted], queueing: [numbered(40), numbered(41)], in: interrupted)
let batchEnded = DispatchSemaphore(value: 0)
Thread {
    Thread.current.cancel()
    interrupted.deleteQueued(in: base) { failures in fatalError("\(failures)") }
    batchEnded.signal()
}.start()
batchEnded.wait()
check(interrupted.count == 0 && files.fileExists(atPath: pending), "the cancelled batch did not leave its queue saved")
check(scan() == before.union([numbered(40), numbered(41)]), "a rebuild that does not end the queue should find the files of the deleted study: the test no longer tests it")
sends.files = [numbered(40)]
check(interrupted.pendingFiles(in: base) == [numbered(40), numbered(41)], "Find Unindexed Files is not told of all the files to delete")
sends.files = []
let rebuilding = DispatchSemaphore(value: 0)
Thread {
    interrupted.deleteNow(in: base) { failures in fatalError("\(failures)") }
    rebuilding.signal()
}.start()
rebuilding.wait()
check(scan() == before.union([numbered(41)]), "a rebuild finds the files of a deleted study, or not the one another study names")
check(interrupted.pendingFiles(in: base).isEmpty && !files.fileExists(atPath: pending), "files wait after the rebuild ended the queue")

/// Starts a batch of `queue` that stops after its first file, until `Pace.goesOn`.
@MainActor func startHeldBatch(of queue: DatabaseDeleteQueue) -> DispatchSemaphore {
    let ended = DispatchSemaphore(value: 0)
    Pace.held = true
    Thread {
        queue.deleteQueued(in: base) { failures in fatalError("\(failures)") }
        ended.signal()
    }.start()
    Pace.reached.wait()
    return ended
}
/// Saves the queue as a change of database does; ends the test if it waits for the batch.
@MainActor func saveDuringBatch(_ queue: DatabaseDeleteQueue) {
    let saved = DispatchSemaphore(value: 0)
    Thread { queue.save(in: base); saved.signal() }.start()
    if saved.wait(timeout: .now() + 1) != .success {
        print("FAIL: saving the queue waits for the batch in progress")
        exit(1)
    }
}
@MainActor func savedQueue() -> [String] {
    return files.contents(atPath: pending).flatMap { try? PropertyListDecoder().decode([String].self, from: $0) } ?? []
}

// Another database is chosen during a batch. 63 is of the batch and stays, as a record names
// it; then that record goes and 63 is queued again, with 64.
(60...64).map(numbered).forEach(write)
let last63 = record(number: 63)
let switched = DatabaseDeleteQueue()
(60...63).forEach { switched.add(numbered($0), in: base) }
var ended = startHeldBatch(of: switched)
check(!files.fileExists(atPath: numbered(60)) && files.fileExists(atPath: numbered(61)), "the batch is not held after its first file")
delete([last63], queueing: [numbered(63), numbered(64)], in: switched)
saveDuringBatch(switched)
check(Set(savedQueue()) == Set((60...64).map(numbered)), "the files queued during a batch are not saved: \(savedQueue())")
Pace.goesOn.signal()
ended.wait()
check(!files.fileExists(atPath: numbered(61)) && !files.fileExists(atPath: numbered(62)), "the batch did not go on after the queue was saved")
check(files.fileExists(atPath: numbered(63)) && Set(savedQueue()) == [numbered(63), numbered(64)],
      "the end of the batch lost what was queued meanwhile: \(savedQueue())")
switched.deleteQueued(in: outside as String) { reported += $0.map(\.path) }
check(!files.fileExists(atPath: numbered(63)) && !files.fileExists(atPath: numbered(64)) && !files.fileExists(atPath: pending) && switched.count == 0,
      "the files queued during a batch were not deleted after it")

// The application quits during a batch, with another file queued.
(70...74).map(numbered).forEach(write)
let quitting = DatabaseDeleteQueue()
(70...73).forEach { quitting.add(numbered($0), in: base) }
ended = startHeldBatch(of: quitting)
quitting.add(numbered(74), in: base)
check(!quitting.stop(before: Date(timeIntervalSinceNow: 0.1)), "a batch that goes on is said to have stopped")
Pace.goesOn.signal()
check(quitting.stop(before: Date(timeIntervalSinceNow: 5)), "the batch did not stop")
ended.wait()
check((71...74).allSatisfy { files.fileExists(atPath: numbered($0)) }, "the batch went on after it was asked to stop")
quitting.save(in: base)
quitting.deleteQueued(in: base) { reported += $0.map(\.path) }
check((71...74).allSatisfy { files.fileExists(atPath: numbered($0)) }, "a batch started while the application quits")
let nextLaunch = DatabaseDeleteQueue()
nextLaunch.takeBackSavedQueue(in: base)
nextLaunch.deleteQueued(in: base) { reported += $0.map(\.path) }
check(!(71...74).contains { files.fileExists(atPath: numbered($0)) } && !files.fileExists(atPath: pending), "the next launch did not delete the rest")

// The data folder is a link to another disk: the images name their files under the link.
let linkedBase = outside.appendingPathComponent("linked-database") as NSString
let disk = outside.appendingPathComponent("disk")
for path in [linkedBase as String, disk] { try files.createDirectory(atPath: path, withIntermediateDirectories: true) }
try files.createSymbolicLink(atPath: linkedBase.appendingPathComponent("DATABASE.noindex"), withDestinationPath: disk)
let linkedDatabase = DicomDatabase(folder: linkedBase as String)
linkedDatabase.managedObjectContext = context
DicomDatabase.open[linkedBase as String] = linkedDatabase
let underTheLink = [50, 51].map { linkedBase.appendingPathComponent("DATABASE.noindex/10000/\($0).dcm") }
underTheLink.forEach(write)
record(number: 50)
let throughTheLink = DatabaseDeleteQueue()
underTheLink.forEach { throughTheLink.add($0, in: linkedBase as String) }
throughTheLink.deleteNow(in: linkedBase as String) { failures in fatalError("\(failures)") }
check(files.fileExists(atPath: underTheLink[0]), "a file another image names was deleted from a data folder that is a link")
check(!files.fileExists(atPath: underTheLink[1]), "a file nobody names stays in a data folder that is a link")

let corrupt = Data([0, 1, 2, 3])
try corrupt.write(to: URL(fileURLWithPath: pending))
write(numbered(14))
queue.add(numbered(14), in: base)
queue.takeBackSavedQueue(in: base)
queue.save(in: base)
run()
check(queue.waitingFiles(in: base).isEmpty, "files that an unreadable queue keeps on the disk count as space to come")
check(files.contents(atPath: pending) == corrupt && files.fileExists(atPath: numbered(14)) && queue.count == 1,
      "an unreadable queue was removed, overwritten, or consumed")
check(reported.isEmpty, "the queue reported files it could not delete: \(reported)")

for failure in failures { print("FAIL: \(failure)") }
exit(failures.isEmpty ? 0 : 1)
'''

with tempfile.TemporaryDirectory(prefix='horos-delete-queue-named-') as tmp:
    tmp = Path(tmp)
    compiled = subprocess.run(['xcrun', 'momc', str(MODEL), str(tmp)], capture_output=True, text=True)
    momd = tmp / 'OsiriXDB_DataModel.momd'
    if compiled.returncode != 0 or not momd.exists():
        fail('the data model does not compile with momc: ' + compiled.stderr[-1500:])
    (tmp / 'DatabaseDeleteQueue.swift').write_text(source(QUEUE))
    (tmp / 'doubles.swift').write_text(DOUBLES)
    (tmp / 'main.swift').write_text(DRIVER)
    flags = module_flags('IsiXDatabase', tmp / 'modules', ['-target', 'arm64-apple-macos15.0'])
    built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-swift-version', '6', '-target', 'arm64-apple-macos15.0', *flags,
                            str(tmp / 'DatabaseDeleteQueue.swift'), str(tmp / 'doubles.swift'), str(tmp / 'main.swift'), '-o', str(tmp / 'queue')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode != 0:
        fail('the queue does not build: ' + built.stderr[-3000:])
    folder = tmp / 'database'
    folder.mkdir()
    # Core Data writes each statement it sends to the store on stderr.
    ran = subprocess.run([str(tmp / 'queue'), str(folder), str(momd), '-com.apple.CoreData.SQLDebug', '1'], capture_output=True, text=True, timeout=300)
    if ran.returncode != 0:
        fail('; '.join(line[len('FAIL: '):] for line in ran.stdout.splitlines() if line.startswith('FAIL:'))
             or f'exit {ran.returncode}: {(ran.stdout + ran.stderr)[-1500:]}')
    if not revision:
        batch = ran.stderr[ran.stderr.index('BATCH BEGINS'):ran.stderr.index('BATCH ENDS')]
        asked = [line for line in batch.splitlines() if 'SELECT' in line and 'ZIMAGE' in line]
        if len(asked) != 2 or sum('ZPATHNUMBER' in line for line in asked) != 1 or sum('ZPATHSTRING' in line for line in asked) != 1:
            fail('a batch of 3300 files asked the store %d times, not once for the numbers and once for the other names: %s'
                 % (len(asked), [line[-160:] for line in asked[:4]]))
print('ok: queue - a batch deletes what no record of the index names and leaves what one still names, asking the store once for each kind of name')

# ---------------------------------------------------------------- text

image = '\n'.join(line for line in source(IMAGE).splitlines() if not line.strip().startswith('//'))
start = image.find('    public override func validateForDelete() throws {')
if start < 0:
    fail('validateForDelete not found in ' + IMAGE)
deleting = image[start:image.index('\n    }\n', start)]
queued = deleting.find('queueForDeletion(path, in: folder)')
after_save = deleting.find('context.perform(afterSuccessfulSave: {')
if queued < 0 or after_save < 0 or after_save > queued:
    fail('an image no longer queues its file after the save of its deletion went well: the index the queue asks could still have its record')
if deleting.count('queueForDeletion(') != 2:
    fail('an image queues its file somewhere else than after the save')
if not revision:
    # The rebuild of the browser: on its thread, before the index changes, with the folder read while the browser has its database.
    maintenance = (root / 'Horos/Sources/BrowserController+DatabaseMaintenance.swift').read_text()
    start = maintenance[maintenance.index('    func startRebuild(complete: Bool)'):]
    start = start[:start.index('\n    }\n')]
    places = [start.find(text) for text in ('let folder = self.database?.baseDirPath', 'browser.database = nil', 'ActivityThread.startUnlisted(',
                                            'StudyDeletionJob.finishDeletions(in: folder, for: browser)', 'rebuilding.rebuildIndex(complete: complete)')]
    if -1 in places or places != sorted(places):
        fail('the rebuild does not end the pending deletions before it reads the files: %s' % places)
    finish = (root / 'Horos/Sources/StudyDeletionJob.swift').read_text()
    finish = finish[finish.index('static func finishDeletions('):]
    # A move of the database, unlike a change of it, waits: the paths of the files are in the folder that moves.
    agreement = (root / 'Horos/Sources/BrowserQuitAgreement.swift').read_text()
    if not 0 <= agreement.find('deleteQueue.waitForBatch()') < agreement.find('        closeViewersAndDetachDatabase()'):
        fail('the database can move while its files are being deleted')
    if '.deleteQueue.deleteNow(in: folder,' not in finish[:finish.index('\n    }\n')]:
        fail('finishDeletions does not empty the queue of the folder')
print('ok: rebuild - the pending deletions end before a rebuild lists the files')
print('ok: sends - a file goes once it was sent')
print('ok: waiting - the cleanup is told of the queued files until they are gone')
print('ok: during a batch - saving the queue does not wait, nothing queued is lost, and quitting stops at the next file')
print('ok: text - an image queues its file once the save that took its record out went well')
if not revision:
    backlog = (root / 'Horos/Sources/StoredThumbnailBacklog.swift').read_text()
    if not 0 <= backlog.find('guard !preferences[NetworkPreferences.hidesListenerErrors]') < backlog.find('removeStudyThatEndedTheApplication(database, context)'):
        fail('a hidden recovery prompt could still delete a study')
    if not 0 <= backlog.find('let answer = HorosAlertPanel.run(') < backlog.find('guard answer == HorosAlertPanel.defaultResponse') < backlog.find('context.delete(doomed)'):
        fail('thumbnail recovery can delete a study without explicit confirmation')
    if 'ThumbnailPath' in (root / 'Horos/Sources/DicomSeries.swift').read_text() or 'id.write(toFile: marker' not in backlog:
        fail('thumbnail recovery markers must be confined to the backlog operation')
    if '@objc(searchDeadProcesses)' not in (root / 'Horos/Sources/BrowserController+StudyList.swift').read_text():
        fail('the legacy browser selector disappeared')
print('PASS: the delete queue leaves on the disk a file that a record of the index still names')
