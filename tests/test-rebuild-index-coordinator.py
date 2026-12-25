#!/usr/bin/env python3
"""What a complete rebuild writes goes to the index it makes, never through the former one.

A complete rebuild works on an independent database: it moves the index away and
opens a new one in its place, while the main database keeps the former open until
the rebuild ends. The archive of a report, which the rebuild makes at its end off
the main thread, is indexed through a context of its own. Over the coordinator of
the main database, SQLite says once that the file was renamed, Core Data opens
again whatever is at the path, and the rows and the numbers of the former index
are written in the new one.

This compiles the real N2ManagedDatabase (tests/n2_database_harness.py) and does,
with a store on disk, what the rebuild does: a study with the series IMAGES and
REPORT in the former index, which the main database has read; the index moved away
and made anew with one more series, so that REPORT has another number and OTHER has
the one it had; then an image added to REPORT, found from its study as the indexing
of an archive finds it, through an independent database made from the one of the
rebuild, and another through one made from that. The rows are read with SQLite.

- with the database marked as having an index of its own, both images are in REPORT;
- without the mark, the control: the coordinator is that of the former index. Where
  the image then goes depends on what that coordinator still has in memory: most
  times to the series that has the former number of REPORT, which is printed;
- outside a rebuild an independent database shares the main one's coordinator, also
  one made before the main database opened the new index, and from it.

The source check confirms that the rebuild sets the mark once the new index is open.

What reaches the main database meanwhile names the studies by their numbers in the
former index: a client of the shared database, a page of the web portal. With the
overrides of DicomDatabase (DicomDatabase+Instance.swift) as they are, over a
database of five studies whose rebuild makes three others:

- requests: once the rebuild has named the former coordinator retired, there is no
  independent database for a request, a database made before the rebuild saves
  nothing, and the new index has none of the notes. Once the main database opened
  the new index, or the former one is back in its place, requests are served
  again, and an identifier of the former index names nothing in the new one;
- requests-unguarded, the control: with the coordinator not retired, the notes are
  written in the studies of the same numbers.
"""
from pathlib import Path
import re
import shutil
import sqlite3
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import n2_database_harness as harness  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []

rebuild = (root / 'Horos/Sources/DatabaseRebuildService.swift').read_text()
if not re.search(r'database\.managedObjectContext = database\.context\(atPath: database\.sqlFilePath\)\n\s*'
                 r'if database\.managedObjectContext == nil \{.*?\n\s*\}\n(\s*//[^\n]*\n)*\s*database\.hasIndexOfItsOwn = true\n',
                 rebuild, re.S):
    failures.append('the complete rebuild does not say that its database has an index of its own')

instance = (root / 'Horos/Sources/DicomDatabase+Instance.swift').read_text()
overrides = [re.search(r'    @objc\(%s\)\n    override func .*?^    }\n' % selector, instance, re.S | re.M)
             for selector in ('privateQueueIndependentContext', 'save:')]
if None in overrides:
    failures.append('DicomDatabase no longer decides what context a request gets, or what is saved')
move = rebuild[rebuild.find('database.databaseWriterGate.withExclusiveWrite {'):rebuild.find('database.hasIndexOfItsOwn = true')]
if not 0 < move.find('FileManager.default.moveItem(atPath: sqlFilePath') < move.find('databaseWriterGate.retire(') < move.find('database.context(atPath:'):
    failures.append('the complete rebuild does not retire the coordinator of the index it moves away, in the writer gate')

DRIVER = r'''
enum DatabaseVersionRecord { static func record(in context: NSManagedObjectContext, versionFile: String?) {} }
enum DicomDatabaseObjC { static func log(_ exception: NSException, stack: Bool, _ function: String) { emit("raised", exception.reason ?? "") } }
class GuardedDatabase: N2ManagedDatabase {
    let databaseWriterGate: DatabaseWriterGate
    override var managedObjectModel: NSManagedObjectModel! { sharedModel }
    override func saveModel() -> Bool { false }
    func modelVersionFilePath() -> String! { nil }
    override init!(path p: String!, context c: NSManagedObjectContext!, mainDatabase m: N2ManagedDatabase!) {
        databaseWriterGate = (m as? GuardedDatabase)?.databaseWriterGate ?? DatabaseWriterGate()
        super.init(path: p, context: c, mainDatabase: m)
    }
OVERRIDES
}

func requests(retires: Bool) {
    let path = CommandLine.arguments[1]
    let database = GuardedDatabase(path: path, context: nil, mainDatabase: nil)!
    func add(_ names: [String], to database: N2ManagedDatabase) {
        database.performBlockAndWait {
            for name in names {
                insert("Study", ["studyInstanceUID": name], in: database.managedObjectContext)
                _ = database.save()
            }
        }
    }
    /// The identifiers of the studies, as a client or a page has them.
    func identifiers(_ database: N2ManagedDatabase) -> [String] {
        ((try? database.managedObjectContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "Study"))) ?? [])
            .map { $0.objectID.uriRepresentation().absoluteString }.sorted()
    }
    /// What a request does: a note in the study it names, through `given` or a database of its own.
    func request(_ identifier: String, _ note: String, through given: GuardedDatabase? = nil) -> String {
        guard let own = given ?? database.privateQueueIndependentDatabase() as? GuardedDatabase else { return "refused" }
        var answer = "no such study"
        own.performBlockAndWait {
            guard let study = own.object(withID: identifier) as? NSManagedObject else { return }
            study.setValue(note, forKey: "comment")
            answer = own.save(nil) ? "written" : "not saved"
        }
        return answer
    }
    func off(_ work: @escaping () -> Void) {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) let body = work
        Thread { autoreleasepool { body() }; done.signal() }.start()
        while done.wait(timeout: .now()) == .timedOut { _ = CFRunLoopRunInMode(.defaultMode, 0.01, false) }
    }

    add((1...5).map { "FORMER\($0)" }, to: database)
    let former = identifiers(database), coordinator = database.managedObjectContext.persistentStoreCoordinator!
    let held = database.privateQueueIndependentDatabase() as! GuardedDatabase
    off {
        emit("before", request(former[0], "note"))

        // The former index away and back, as a rebuild whose new index does not open leaves it.
        let gate = database.databaseWriterGate
        try! FileManager.default.moveItem(atPath: path, toPath: path + ".retired")
        if retires { gate.retire(coordinator) }
        emit("away", request(former[0], "note"))
        try! FileManager.default.moveItem(atPath: path + ".retired", toPath: path)
        gate.reinstate(coordinator)
        // The first request over a file that moved fails; the next one opens it again.
        _ = request(former[0], "note")
        emit("back", request(former[0], "note"))

        let worker = database.privateQueueIndependentDatabase() as! GuardedDatabase
        gate.withExclusiveWrite {
            worker.managedObjectContext = nil
            try! FileManager.default.moveItem(atPath: path, toPath: path + ".retired")
            if retires { gate.retire(coordinator) }
        }
        worker.managedObjectContext = worker.context(atPath: worker.sqlFilePath)
        worker.hasIndexOfItsOwn = true
        add(["NEW1", "NEW2", "NEW3"], to: worker)
        for round in 0..<2 {
            emit("during\(round)", former.map { request($0, "note of a former study") }.joined(separator: ","))
        }
        // One that had its database before the rebuild.
        for _ in 0..<2 { _ = request(former[1], "note of a former study", through: held) }
        emit("held", request(former[1], "note of a former study", through: held))
        emit("rebuild", worker.privateQueueIndependentDatabase() == nil ? "refused" : "served")
    }

    // As openRebuiltIndex.
    database.managedObjectContext = nil
    database.managedObjectContext = database.context(atPath: database.sqlFilePath)
    let new = identifiers(database)
    off {
        emit("after.former", request(former[1], "note of a former study"))
        emit("after.new", request(new[1], "note of the study"))
    }
}

let path = CommandLine.arguments[1], marks = CommandLine.arguments[2] == "marked"
if CommandLine.arguments[2].hasPrefix("requests") {
    requests(retires: CommandLine.arguments[2] == "requests")
    exit(0)
}
let database = TestDatabase(path: path)!

func insert(_ entity: String, _ values: [String: Any], in context: NSManagedObjectContext) {
    let row = NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
    for (key, value) in values { row.setValue(value, forKey: key) }
}
func study(in context: NSManagedObjectContext) -> NSManagedObject? {
    let request = NSFetchRequest<NSManagedObject>(entityName: "Study")
    // The first request over a store whose file was renamed fails; the next one opens the file again.
    return ((try? context.fetch(request)) ?? (try? context.fetch(request)) ?? []).first
}
func series(_ uid: String, of study: NSManagedObject?) -> NSManagedObject? {
    (study?.value(forKey: "series") as? Set<NSManagedObject>)?.first { $0.value(forKey: "seriesDICOMUID") as? String == uid }
}
/// A study with these series, numbered in this order.
func fill(_ database: N2ManagedDatabase, _ names: [String]) {
    let context = database.managedObjectContext!
    insert("Study", ["studyInstanceUID": "STUDY"], in: context)
    _ = database.save()
    for name in names {
        insert("Series", ["seriesDICOMUID": name, "study": study(in: context) as Any], in: context)
        _ = database.save()
    }
}
func coordinator(_ database: N2ManagedDatabase?) -> NSPersistentStoreCoordinator? { database?.managedObjectContext?.persistentStoreCoordinator }

fill(database, ["IMAGES", "REPORT"])
// What the window has read stays in the memory of the coordinator.
let shown = [study(in: database.managedObjectContext), series("REPORT", of: study(in: database.managedObjectContext))]
let before = database.privateQueueIndependentDatabase() as! TestDatabase
let former = coordinator(database)
emit("before.coordinator", coordinator(before) === former ? "main" : "other")

let done = DispatchSemaphore(value: 0)
Thread {
    autoreleasepool {
        // As DatabaseRebuildService.rebuild(complete:).
        let worker = database.privateQueueIndependentDatabase() as! TestDatabase
        worker.managedObjectContext = nil
        try! FileManager.default.moveItem(atPath: path, toPath: path + ".retired")
        worker.managedObjectContext = worker.context(atPath: worker.sqlFilePath)
        if marks { worker.hasIndexOfItsOwn = true }
        worker.performBlockAndWait { fill(worker, ["IMAGES", "OTHER", "REPORT"]) }
        emit("rebuild.coordinator", coordinator(worker) === former ? "former" : "new")

        // As the archive of a report and what its indexing asks for in turn.
        let archive = worker.privateQueueIndependentDatabase() as! TestDatabase
        let nested = archive.privateQueueIndependentDatabase() as! TestDatabase
        for (index, writer) in [archive, nested].enumerated() {
            emit("archive\(index).coordinator", coordinator(writer) === coordinator(worker) ? "rebuild" : coordinator(writer) === former ? "former" : "other")
            emit("archive\(index).main", writer.mainDatabase as AnyObject === database ? "yes" : "no")
            emit("archive\(index).owner", (writer.managedObjectContext as! N2ManagedObjectContext).database === (marks ? worker : database)
                 || index == 1 && (writer.managedObjectContext as! N2ManagedObjectContext).database === archive ? "yes" : "no")
            writer.performBlockAndWait {
                let context = writer.managedObjectContext!
                let report = series("REPORT", of: study(in: context))
                emit("archive\(index).series", report == nil ? "missing" : "found")
                if let report {
                    insert("Image", ["sopInstanceUID": "SR\(index)", "series": report], in: context)
                    _ = writer.save()
                }
            }
        }
    }
    done.signal()
}.start()
done.wait()

withExtendedLifetime(shown) {}

// As openRebuiltIndex.
database.managedObjectContext = nil
database.managedObjectContext = database.context(atPath: database.sqlFilePath)
emit("after.coordinator", coordinator(database) === former ? "former" : "new")
emit("after.independent", coordinator(database.privateQueueIndependentDatabase() as? TestDatabase) === coordinator(database) ? "main" : "other")
emit("after.fromAnOlderOne", coordinator(before.privateQueueIndependentDatabase() as? TestDatabase) === coordinator(database) ? "main" : "other")
'''

binary, work, error = harness.build('import IsiXDatabase\n' + DRIVER.replace('OVERRIDES', '\n'.join(found.group(0) for found in overrides if found)))
if error:
    print('FAIL:', error)
    shutil.rmtree(work, ignore_errors=True)
    raise SystemExit(1)

EXPECTED = {'before.coordinator': 'main', 'rebuild.coordinator': 'new', 'after.coordinator': 'new', 'after.independent': 'main',
            'after.fromAnOlderOne': 'main'}
OF_THE_ARCHIVE = {'coordinator': 'rebuild', 'main': 'yes', 'owner': 'yes', 'series': 'found'}


def images(folder):
    """The images of the new index, each with the name of its series."""
    with sqlite3.connect('file:%s?mode=ro' % (folder / 'Database.sql'), uri=True) as index:
        return index.execute('select i.ZSOPINSTANCEUID, s.ZSERIESDICOMUID from ZIMAGE i left join ZSERIES s on i.ZSERIES = s.Z_PK '
                             'order by i.ZSOPINSTANCEUID').fetchall()


def notes(folder):
    """The notes of the studies of the new index."""
    with sqlite3.connect('file:%s?mode=ro' % (folder / 'Database.sql'), uri=True) as index:
        return index.execute('select ZSTUDYINSTANCEUID, ZCOMMENT from ZSTUDY where ZCOMMENT is not null order by 1').fetchall()


REFUSED = {'before': 'written', 'away': 'refused', 'back': 'written', 'during0': ','.join(['refused'] * 5), 'during1': ','.join(['refused'] * 5),
           'held': 'not saved', 'rebuild': 'served', 'after.former': 'no such study', 'after.new': 'written'}

try:
    for mode in ('requests', 'requests-unguarded'):
        folder = work / mode
        folder.mkdir()
        status, results, _, stderr = harness.run(binary, [str(folder / 'Database.sql'), mode])
        if status != 0:
            failures.append('%s: the driver ended with status %s: %s' % (mode, status, stderr[-600:]))
            continue
        written = notes(folder)
        if mode == 'requests':
            for key, value in REFUSED.items():
                if results.get(key) != value:
                    failures.append('%s: %s is %s, expected %s' % (mode, key, results.get(key), value))
            if written != [('NEW2', 'note of the study')]:
                failures.append('the new index has the notes %s' % written)
        else:
            print('control: with the former coordinator in use, the notes of the former studies are in', ', '.join(name for name, note in written if 'former' in note))
            if not any('former' in note for _, note in written):
                failures.append('control: no note of a former study reached the new index; the scenario tests nothing')
    for mode in ('marked', 'unmarked'):
        folder = work / mode
        folder.mkdir()
        status, results, _, stderr = harness.run(binary, [str(folder / 'Database.sql'), mode])
        if status != 0:
            failures.append('%s: the driver ended with status %s: %s' % (mode, status, stderr[-600:]))
            continue
        for key, value in EXPECTED.items():
            if results.get(key) != value:
                failures.append('%s: %s is %s, expected %s' % (mode, key, results.get(key), value))
        written = images(folder)
        whole = [('SR0', 'REPORT'), ('SR1', 'REPORT')]
        if mode == 'marked':
            for index in '01':
                for key, value in OF_THE_ARCHIVE.items():
                    if results.get('archive%s.%s' % (index, key)) != value:
                        failures.append('archive %s: %s is %s, expected %s' % (index, key, results.get('archive%s.%s' % (index, key)), value))
            if written != whole:
                failures.append('the new index holds %s, expected %s' % (written, whole))
        else:
            if results.get('archive0.coordinator') != 'former':
                failures.append('control: without the mark the archive is not over the former index')
            print('control: through the former index the images are in', ', '.join('%s: %s' % row for row in written))
finally:
    shutil.rmtree(work, ignore_errors=True)

for failure in failures:
    print('FAIL:', failure)
if failures:
    raise SystemExit(1)
print('ok: a request with an identifier of the former index reads and writes nothing in the new one, '
      'what a rebuild indexes at its end goes to the index it made, and outside a rebuild an independent database shares the coordinator of its main one')
