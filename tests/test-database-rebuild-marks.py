#!/usr/bin/env python3
"""A complete rebuild brings back the note and the lock of each study.

Both are in the index alone, neither in the files of the study nor in its
annotations SR, and the index a complete rebuild makes had none: the notes went,
and the studies locked against the automatic cleanup were no longer. The rebuild
now writes them beside the copy of the former index and gives them to the studies
of the new one.

StudyMarksStore.swift and the reader of an index the database has not opened
(DicomDatabase+Albums.swift) are compiled as they are, and run on real SQLite
stores of the current model, compiled with momc, and of the former model 2.5 the
application carries, which has no note:

- two studies of one Study Instance UID and two patients get back their own;
- a study without marks gets none, one that has a note already keeps it, and the
  marks of a study the new index does not have are answered, for the rebuild to
  keep their file and say so;
- an index of the former model gives its locks;
- the report of a study is read with them, and whether another study has the same
  UID; the marks of a study with a report alone are not missed when it is gone, as
  the document is given back by DatabaseReportConsistency, which
  tests/test-report-attachment-discovery.py runs;
- a damaged index, with a page of its studies overwritten, gives what comes before
  that page and says that it is not all; a file that is not an index gives nothing
  and says so.

Where the rebuild reads, keeps and removes the file is run by
tests/test-database-rebuild-failure.py.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from isix_modules import module_flags  # noqa: E402

MODEL = root / 'Horos/Models/OsiriXDB_DataModel.xcdatamodeld'
FORMER = root / 'Horos/Models/OsiriXDB_Previous_DataModel2.5.xcdatamodel'
TARGET = ['-target', 'arm64-apple-macos15.0']
albums = (root / 'Horos/Sources/DicomDatabase+Albums.swift').read_text()
start = albums.index('func readIndex<Value>(')
reader = albums[start:albums.index('\n}\n', start) + 3]

DOUBLES = """
import CoreData
import Foundation
import IsiXDatabase

enum HorosObjCException {
    @discardableResult static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}
enum DicomDatabaseObjC {
    static func log(_ exception: NSException, stack: Bool, _ function: String) { print("logged\\t\\(exception)") }
}
@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var studyInstanceUID: String!
    @NSManaged var patientUID: String!
    @NSManaged var note: String!
    @NSManaged var lockedStudy: NSNumber!
}
final class DicomDatabase {
    let context: NSManagedObjectContext
    init(_ context: NSManagedObjectContext) { self.context = context }
    func studyEntity() -> String { "Study" }
    func objects(forEntity entity: String, predicate: NSPredicate) -> [Any]! {
        let request = NSFetchRequest<NSManagedObject>(entityName: entity)
        request.predicate = predicate
        return try? context.fetch(request)
    }
}
"""

DRIVER = r"""
import CoreData
import Foundation
import IsiXDatabase

func emit(_ key: String, _ value: String) { print("\(key)\t\(value)") }
let arguments = CommandLine.arguments
let current = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: arguments[1]))!
let former = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: arguments[2]))!
let folder = URL(fileURLWithPath: arguments[3])

struct Study { let uid: String, patient: String; var note: String? = nil; var isLocked = false; var report: String? = nil }

/// A context over the index `name`, with these studies when it is new.
func index(_ name: String, _ model: NSManagedObjectModel, _ studies: [Study]) -> NSManagedObjectContext {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: folder.appendingPathComponent(name),
                                        options: [NSSQLitePragmasOption: ["journal_mode": "delete"]])
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    context.performAndWait {
        for study in studies {
            let row = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
            row.setValue(study.uid, forKey: "studyInstanceUID")
            row.setValue(study.patient, forKey: "patientUID")
            if row.entity.attributesByName["note"] != nil { row.setValue(study.note, forKey: "note") }
            row.setValue(study.isLocked, forKey: "lockedStudy")
            row.setValue(study.report, forKey: "reportURL")
        }
        try! context.save()
    }
    return context
}
func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
func describe(_ reading: StudyMarksStore.Reading) -> String {
    reading.marks.map { "\($0.studyInstanceUID)/\($0.patientUID ?? "?")=\($0.note ?? "-")\($0.isLocked ? "+locked" : "")\($0.report.map { "+\($0.stored)\($0.isOfTheOnlyStudy ? " alone" : "")" } ?? "")" }.sorted().joined(separator: " ")
        + (reading.isWhole ? "" : " and not all")
}

if arguments[4] == "damaged" {
    let reading = StudyMarksStore.marks(ofIndexAtPath: path("Many.sql"), models: [current, former])
    emit("damaged.whole", "\(reading.isWhole)")
    emit("damaged.marks", "\(reading.marks.count)")
    emit("damaged.right", "\(reading.marks.allSatisfy { $0.note?.hasPrefix("NOTE-") == true })")
    exit(0)
}

let studies = [Study(uid: "1.9", patient: "DOE^JANE-1", note: "Jane's note"), Study(uid: "1.9", patient: "ROE^RICHARD-2", note: "Richard's note", isLocked: true),
               Study(uid: "1.1", patient: "DOE^JANE-1", isLocked: true), Study(uid: "1.2", patient: "DOE^JANE-1"),
               Study(uid: "1.9", patient: "POE^ANN-3", report: "REPORTS/poe.rtf"), Study(uid: "1.5", patient: "DOE^JANE-1", report: "REPORTS/doe.rtf"),
               Study(uid: "1.3", patient: "DOE^JANE-1", note: "the former"), Study(uid: "1.4", patient: "DOE^JANE-1", note: "of a study that is gone")]
let context = index("Former.sql", current, studies)
let open = context.performAndWait { StudyMarksStore.marks(in: context) }
emit("open", describe(open))
emit("closed", describe(StudyMarksStore.marks(ofIndexAtPath: path("Former.sql"), models: [current, former])))
try! StudyMarks.write(open.marks, toFile: path("StudyMarks.plist"))

let new = index("New.sql", current, [Study(uid: "1.9", patient: "DOE^JANE-1"), Study(uid: "1.9", patient: "ROE^RICHARD-2"), Study(uid: "1.1", patient: "DOE^JANE-1"),
                                     Study(uid: "1.2", patient: "DOE^JANE-1"), Study(uid: "1.3", patient: "DOE^JANE-1", note: "written since")])
new.performAndWait {
    let left = StudyMarksStore.restore(try! StudyMarks.read(fromFile: path("StudyMarks.plist")), in: DicomDatabase(new))
    try! new.save()
    emit("left", left.map(\.studyInstanceUID).joined(separator: " "))
    emit("restored", describe(StudyMarksStore.marks(in: new)))
}

_ = index("Model2.5.sql", former, studies)
emit("former", describe(StudyMarksStore.marks(ofIndexAtPath: path("Model2.5.sql"), models: [current, former])))
try! "not a SQLite database".write(toFile: path("corrupt.sql"), atomically: true, encoding: .utf8)
emit("corrupt", describe(StudyMarksStore.marks(ofIndexAtPath: path("corrupt.sql"), models: [current, former])))
_ = index("Many.sql", current, (1...1700).map { Study(uid: "2.\($0)", patient: "P", note: "NOTE-\($0) " + String(repeating: "x", count: 200)) })
emit("many", "\(StudyMarksStore.marks(ofIndexAtPath: path("Many.sql"), models: [current]).marks.count)")
"""

EXPECTED = {
    'open': "1.1/DOE^JANE-1=-+locked 1.3/DOE^JANE-1=the former 1.4/DOE^JANE-1=of a study that is gone 1.5/DOE^JANE-1=-+REPORTS/doe.rtf alone "
            "1.9/DOE^JANE-1=Jane's note 1.9/POE^ANN-3=-+REPORTS/poe.rtf 1.9/ROE^RICHARD-2=Richard's note+locked",
    'left': '1.4',
    'restored': "1.1/DOE^JANE-1=-+locked 1.3/DOE^JANE-1=written since 1.9/DOE^JANE-1=Jane's note 1.9/ROE^RICHARD-2=Richard's note+locked",
    'former': '1.1/DOE^JANE-1=-+locked 1.5/DOE^JANE-1=-+REPORTS/doe.rtf alone 1.9/POE^ANN-3=-+REPORTS/poe.rtf 1.9/ROE^RICHARD-2=-+locked',
    'corrupt': ' and not all', 'many': '1700', 'damaged.whole': 'false', 'damaged.right': 'true',
}
EXPECTED['closed'] = EXPECTED['open']



def first_row(data, page):
    """The number of the first row of a leaf: the second varint of its first cell."""
    at = page + int.from_bytes(data[page + 8:page + 10], 'big')
    for _ in range(2):
        value = 0
        while True:
            byte = data[at]
            at += 1
            value = value << 7 | byte & 0x7f
            if byte < 0x80:
                break
    return value


failures = []
with tempfile.TemporaryDirectory(prefix='isix-rebuild-marks-') as directory:
    directory = Path(directory)
    subprocess.run(['xcrun', 'momc', str(MODEL), str(directory)], check=True, capture_output=True)
    (directory / 'reader.swift').write_text('import CoreData\nimport Foundation\n\n' + reader)
    (directory / 'doubles.swift').write_text(DOUBLES)
    (directory / 'main.swift').write_text(DRIVER)
    binary, stores = directory / 'marks', directory / 'stores'
    stores.mkdir()
    built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', *TARGET, *module_flags('IsiXDatabase', directory / 'modules', TARGET), '-o', str(binary),
                            *(str(directory / name) for name in ('reader.swift', 'doubles.swift', 'main.swift')),
                            str(root / 'Horos/Sources/StudyMarksStore.swift')], capture_output=True, text=True)
    if built.returncode != 0:
        raise SystemExit('FAIL: the store of the marks does not compile:\n' + built.stderr[-3000:])
    results = {}
    former = directory / 'Former.mom'
    subprocess.run(['xcrun', 'momc', str(FORMER), str(former)], check=True, capture_output=True)

    def run(mode):
        done = subprocess.run([str(binary), str(directory / 'OsiriXDB_DataModel.momd'), str(former), str(stores), mode], capture_output=True, text=True, timeout=120)
        if done.returncode != 0:
            raise SystemExit('FAIL: %s: the driver failed: %s' % (mode, done.stderr[-1500:]))
        results.update(line.split('\t', 1) for line in done.stdout.splitlines() if '\t' in line)

    run('stores')
    # The last leaf of the table of the studies, in the order of its rows, no longer reads.
    many = stores / 'Many.sql'
    data = bytearray(many.read_bytes())
    size = int.from_bytes(data[16:18], 'big')
    pages = [start for start in range(size, len(data), size) if data[start] == 0x0d and b'NOTE-' in data[start:start + size]]
    last = max(pages, key=lambda start: first_row(data, start))
    data[last:last + size] = b'\xff' * size
    many.write_bytes(data)
    run('damaged')

for key, wanted in EXPECTED.items():
    if results.get(key) != wanted:
        failures.append('%s: %r, expected %r' % (key, results.get(key), wanted))
if not 0 < int(results.get('damaged.marks', 0)) < 1700:
    failures.append('a damaged index gives %s of its 1700 notes' % results.get('damaged.marks'))
if 'logged' in results:
    failures.append('an exception was logged: %s' % results['logged'])
for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: the notes and the locks of an index are read, also of the former model and of a damaged one, and go back to the same studies, '
      'each patient\'s to its own; %s of 1700 came out of the damaged index' % results['damaged.marks'])
