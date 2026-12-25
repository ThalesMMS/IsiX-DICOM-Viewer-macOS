#!/usr/bin/env python3
"""An index that cannot be written opens read-only, and lost saves are told.

Core Data opens such an index without an error and fails each save. The
database was taken for a writable one: states, comments, albums and key images
were changed in the window, the saves failed in the log alone, and everything
was gone at the next opening. The store says it is read-only for a file without
the permission, but not for a folder without it, where SQLite makes its journal.

Real files with real permissions are opened by the real N2ManagedDatabase
(tests/n2_database_harness.py), with -save: of DicomDatabase compiled as it is,
over the real DatabaseWriteNotice.swift and IndexWriteAccess. A run of saves that fail has to be told once, whatever saves
without changes come in between, and a save that writes has to end the run.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import importlib.util
from pathlib import Path
import shutil
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import n2_database_harness as harness  # noqa: E402

spec = importlib.util.spec_from_file_location('indicator', ROOT / 'tools/swift-idiom-indicator.py')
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


failures = []
database = (ROOT / 'Horos/Sources/DicomDatabase.swift').read_text(encoding='utf-8')
instance = (ROOT / 'Horos/Sources/DicomDatabase+Instance.swift').read_text(encoding='utf-8')
opening = member(database, 'override init?(path p: String!, context c: NSManagedObjectContext!, mainDatabase mainDbReference')
order = [opening.find(step) for step in ('super.init(path: sqlFilePath', 'let access = DatabaseNotice.noteWriteAccess(of: self)', 'self.finishOpening(',
                                         'hasFinishedOpening = true', 'DatabaseNotice.openedReadOnly(access')]
if -1 in order or order != sorted(order):
    failures.append('the opening does not note whether the index is written before it works on it, and say so after: %s' % order)

DRIVER = r'''
import AppKit
import IsiXDatabase
import IsiXPreferences

nonisolated(unsafe) var said: [String] = []
enum HorosAlertPanel {
    @discardableResult
    static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        said.append((Thread.isMainThread ? "" : "OFF THE MAIN THREAD ") + (title ?? "") + ": " + message)
        return 1
    }
    @discardableResult
    static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        run(title: title, message: message, defaultButton: defaultButton, alternateButton: alternateButton, otherButton: otherButton)
    }
}
enum NetworkNotices { static func post(title: String, message: String) { said.append("NOTICE " + message) } }
struct Preferences { nonisolated(unsafe) static var hidden = false
    subscript(_ key: PreferenceKey<Bool>) -> Bool { Self.hidden } }
struct PreferencesSource { static let process = PreferencesSource(); let preferences = Preferences() }
enum DicomDatabaseObjC { static func log(_ exception: NSException, stack: Bool, _ function: String) {} }
enum DatabaseVersionRecord { static func record(in context: NSManagedObjectContext, versionFile: String?) {} }

final class DicomDatabase: N2ManagedDatabase {
    let databaseWriterGate = DatabaseWriterGate()
    var isReadOnly = false
    var hasFinishedOpening = false
    override var managedObjectModel: NSManagedObjectModel! { sharedModel }
    override func saveModel() -> Bool { false }
    func modelVersionFilePath() -> String? { nil }

    /// As the initializer of the real one, which the test reads.
    static func open(_ path: String) -> DicomDatabase {
        let database = DicomDatabase(path: path)!
        let access = DatabaseNotice.noteWriteAccess(of: database)
        hold = database.save(nil)
        database.hasFinishedOpening = true
        DatabaseNotice.openedReadOnly(access, path: (path as NSString).deletingLastPathComponent)
        return database
    }
    nonisolated(unsafe) static var hold = false

    SAVE
}

func turn() -> [String] {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    defer { said = [] }
    return said
}
func edit(_ database: DicomDatabase, _ text: String) {
    let context = database.managedObjectContext!
    NSEntityDescription.insertNewObject(forEntityName: "Study", into: context).setValue(text, forKey: "comment")
}
let manager = FileManager.default
let base = CommandLine.arguments[1]
func mode(_ path: String, _ mode: Int) { try! manager.setAttributes([.posixPermissions: mode], ofItemAtPath: path) }

for (name, file, folder) in [("writable", 0o644, 0o755), ("file", 0o444, 0o755), ("both", 0o444, 0o555), ("folder", 0o644, 0o555)] {
    let place = base + "/" + name
    let index = place + "/Database.sql"
    try! manager.createDirectory(atPath: place, withIntermediateDirectories: true)
    autoreleasepool { let made = DicomDatabase.open(index); edit(made, "first"); _ = made.save(nil) }
    let alone = turn()
    mode(index, file); mode(place, folder)
    autoreleasepool {
        let database = DicomDatabase.open(index)
        let told = turn()
        emit(name, (database.isReadOnly ? "read-only" : "writable") + (alone.isEmpty ? "" : " \(alone)")
             + (told.isEmpty ? "" : told.count == 1 && told[0].hasPrefix("Read-Only Database: ") && told[0].contains(place) ? ", said once" : " \(told)"))
        edit(database, "second")
        let saved = database.save(nil)
        emit(name + ".save", "\(saved)")
        _ = turn()
        database.managedObjectContext.rollback()
    }
    mode(place, 0o755); mode(index, 0o644)
}

// A run of failures on a database that opened writable, as when its folder is lost later.
let place = base + "/later"
try! manager.createDirectory(atPath: place, withIntermediateDirectories: true)
let database = DicomDatabase.open(place + "/Database.sql")
edit(database, "one"); _ = database.save(nil)
emit("later", turn().isEmpty ? "nothing said" : "\(said)")
mode(place, 0o555)
edit(database, "two")
_ = database.save(nil); _ = database.save(nil)
let first = turn()
emit("run", first.count == 1 && first[0].hasPrefix("Changes Not Saved: ") && first[0].contains(place) ? "said once" : "\(first)")
_ = database.save(nil)
emit("run.goes on", turn().isEmpty ? "nothing said" : "said again")
let changes = database.managedObjectContext.insertedObjects
database.managedObjectContext.rollback()
_ = database.save(nil)      // succeeds, with nothing to write
edit(database, "three")
_ = database.save(nil)
emit("run.no changes", turn().isEmpty ? "nothing said" : "said again")
mode(place, 0o755)
emit("run.ends", "\(database.save(nil)) \(turn().count)")
mode(place, 0o555)
edit(database, "four")
_ = database.save(nil)
emit("next run", turn().count == 1 ? "said once" : "not said once")
mode(place, 0o755)
_ = database.save(nil)

// With listener errors hidden, a failure in the background is not said, and does not silence the user's own.
Preferences.hidden = true
let done = DispatchSemaphore(value: 0)
nonisolated(unsafe) let shared = database
Thread.detachNewThread { DatabaseNotice.saved(false, by: shared, hadChanges: true, reason: "full"); done.signal() }
done.wait()
emit("hidden", turn().isEmpty ? "nothing said" : "said")
mode(place, 0o555)
edit(database, "five")
_ = database.save(nil)
emit("after hidden", turn().count == 1 ? "said once" : "not said once")
mode(place, 0o755)
exit(0)
'''.replace(
    'SAVE\n', member(instance, 'override func save(_ err: NSErrorPointer) -> Bool {') + '\n')

binary, work, error = harness.build(DRIVER, swift_sources=('Horos/Sources/DatabaseNotice.swift', 'Horos/Sources/DatabaseWriteNotice.swift',
                                                           'Horos/Sources/MainActorCallbacks.swift'), swift_flags=('-suppress-warnings',))
try:
    if error:
        sys.exit(error)
    folder = work / 'databases'
    folder.mkdir()
    status, results, output, errors = harness.run(binary, [str(folder)])
finally:
    shutil.rmtree(work, ignore_errors=True)
expected = {
    'writable': 'writable', 'writable.save': 'true',
    'file': 'read-only, said once', 'file.save': 'false',
    'both': 'read-only, said once', 'both.save': 'false',
    'folder': 'read-only, said once', 'folder.save': 'false',
    'later': 'nothing said', 'run': 'said once', 'run.goes on': 'nothing said', 'run.no changes': 'nothing said',
    'run.ends': 'true 0', 'next run': 'said once',
    'hidden': 'nothing said', 'after hidden': 'said once',
}
failures += ['%s: %s, expected %s' % (key, results.get(key), want) for key, want in expected.items() if results.get(key) != want]
for failure in failures:
    print('FAIL:', failure)
if failures or status:
    print(errors[-1500:])
    sys.exit(1)
print('ok: an index that cannot be written opens read-only and says so, and a run of saves that fail is told once')
