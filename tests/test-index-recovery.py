#!/usr/bin/env python3
"""An index that will not open is kept, diagnosed, and only then replaced.

The index is a SQLite file; the images are files beside it. It holds the studies,
the albums, the comments and the ROIs, and none of those are in a file. On the
first failed attempt to open it the code used to run

    if (self.deleteSQLFileIfOpeningFailed)
        [NSFileManager.defaultManager removeItemAtPath:sqlFilePath error:nil];

outside the branch that asked, so the file was deleted whether or not the person
at the keyboard agreed — and off the main thread, where no alert is shown at all,
without a word. It also ran for every cause alike: a file the process cannot
read, or one on a volume that is not mounted, or a cloud file that has not been
downloaded, is intact and opens once the cause is gone. Replacing it there
destroys a database that was never damaged.

A file cut short, or damaged past its header, is damaged too. Core Data gives
SQLite's own error for it, which was taken for an unknown cause: the index stayed
where it was, failed the same way at every launch, and the alert promised that it
would open. Real stores are cut here and opened as the application opens them.
An index set aside takes its journal and log with it: SQLite applies what it
finds beside a database to whichever database is there.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import isix_modules

root = Path(__file__).resolve().parents[1]
failures = []
recovery = root / 'Horos/Sources/IndexRecovery.swift'
# The store of N2ManagedDatabase, which opens the index, is Swift.
managed = (root / 'Nitrogen/Sources/N2ManagedDatabase+Store.swift').read_text(encoding='utf-8')

DRIVER = '''
import CoreData
import Foundation
import IsiXDatabase
import SQLite3

func emit(_ key: String, _ value: String) { print("\\(key)\\t\\(value)") }

func cocoa(_ code: Int) -> NSError { NSError(domain: NSCocoaErrorDomain, code: code) }
func posix(_ code: Int32) -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }

let corrupt = cocoa(NSFileReadCorruptFileError)
let denied = cocoa(NSFileReadNoPermissionError)
let missing = cocoa(NSFileReadNoSuchFileError)
let migration = cocoa(NSMigrationMissingMappingModelError)
// Core Data reports the real cause underneath a generic one often enough to matter.
let wrapped = NSError(domain: NSCocoaErrorDomain, code: 134060,
                      userInfo: [NSUnderlyingErrorKey: posix(EACCES)])

// Or among several.
let several = NSError(domain: NSCocoaErrorDomain, code: NSValidationMultipleErrorsError, userInfo: ["NSDetailedErrors": [cocoa(1), denied]])

for (name, error) in [("several", several), ("corrupt", corrupt), ("denied", denied), ("missing", missing),
                      ("migration", migration), ("wrapped", wrapped)] {
    emit("cause." + name, IndexRecovery.cause(forError: error))
    emit("aside." + name, IndexRecovery.indexCanBeSetAside(forError: error) ? "yes" : "no")
}
emit("cause.none", IndexRecovery.cause(forError: nil))
emit("aside.none", IndexRecovery.indexCanBeSetAside(forError: nil) ? "yes" : "no")

emit("says.corrupt", IndexRecovery.diagnosis(forError: corrupt, path: "/db/Database.sql"))
emit("says.denied", IndexRecovery.diagnosis(forError: denied, path: "/db/Database.sql"))

// The preserved name is beside the file and is not the file.
let preserved = IndexRecovery.preservedPath(forIndexAtPath: "/db/Database.sql")
emit("preserved.beside", preserved.hasPrefix("/db/Database.sql.unreadable-") ? "yes" : "no")
emit("preserved.differs", preserved == "/db/Database.sql" ? "no" : "yes")

// And the count of what a rebuild would have to work from.
let manager = FileManager.default
let base = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("horos-recovery-" + UUID().uuidString)
let images = base.appendingPathComponent("DATABASE.noindex").appendingPathComponent("10000")
try? manager.createDirectory(at: images, withIntermediateDirectories: true)
for n in 1...4 {
    manager.createFile(atPath: images.appendingPathComponent("\\(n).dcm").path, contents: Data("x".utf8))
}
emit("recoverable", "\\(IndexRecovery.recoverableFileCount(besideIndexAtPath: base.appendingPathComponent("Database.sql").path))")
emit("recoverable.none", "\\(IndexRecovery.recoverableFileCount(besideIndexAtPath: "/nowhere/Database.sql"))")

// Stores of the size of a small index, cut and opened with the options of the application.
func model() -> NSManagedObjectModel {
    let name = NSAttributeDescription(); name.name = "name"; name.attributeType = .stringAttributeType
    let study = NSEntityDescription(); study.name = "Study"; study.properties = [name]
    let model = NSManagedObjectModel(); model.entities = [study]
    return model
}
func openError(_ path: String) -> NSError? {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model())
    do {
        try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: path),
                                           options: ManagedStoreRules.storeOptions(migratingAutomatically: true))
        return nil
    } catch { return error as NSError }
}
let whole = base.appendingPathComponent("Whole.sql")
do {
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.performAndWait {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model())
        let store = try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: whole,
                                                        options: ManagedStoreRules.storeOptions(migratingAutomatically: true))
        context.persistentStoreCoordinator = coordinator
        for n in 0..<3000 {
            NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
                .setValue(String(repeating: "study \\(n) ", count: 60), forKey: "name")
        }
        try! context.save()
        context.reset()
        try! coordinator.remove(store)
    }
}
let bytes = try! Data(contentsOf: whole)
emit("whole", openError(whole.path) == nil ? "opens" : "does not open")
for (name, data) in [("half", bytes.prefix(bytes.count / 2)), ("lastpage", bytes.dropLast(4096)),
                     ("header", Data(count: 100) + bytes.dropFirst(100))] {
    let cut = base.appendingPathComponent("\\(name).sql")
    try! Data(data).write(to: cut)
    let error = openError(cut.path)
    emit("cause.\\(name)", IndexRecovery.cause(forError: error))
    emit("aside.\\(name)", IndexRecovery.indexCanBeSetAside(forError: error) ? "yes" : "no")
}
let locked = base.appendingPathComponent("locked.sql")
try! bytes.write(to: locked)
try! manager.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
emit("aside.locked", IndexRecovery.indexCanBeSetAside(forError: openError(locked.path)) ? "yes" : "no")
for (name, code) in [("cantopen", SQLITE_CANTOPEN), ("ioerr", SQLITE_IOERR), ("full", SQLITE_FULL), ("busy", SQLITE_BUSY)] {
    let error = NSError(domain: NSSQLiteErrorDomain, code: Int(code))
    emit("aside." + name, IndexRecovery.indexCanBeSetAside(forError: error) ? "yes" : "no")
}
emit("aside.unmounted", IndexRecovery.indexCanBeSetAside(forError: posix(ENXIO)) ? "yes" : "no")
emit("aside.keyed", IndexRecovery.indexCanBeSetAside(forError: NSError(domain: NSCocoaErrorDomain, code: 256,
     userInfo: [NSSQLiteErrorDomain: NSNumber(value: 267)])) ? "yes" : "no")

// What is beside the index goes with it, and all of it or nothing.
func names(_ folder: URL) -> [String] { (try! manager.contentsOfDirectory(atPath: folder.path)).sorted() }
let folder = base.appendingPathComponent("aside")
try! manager.createDirectory(at: folder, withIntermediateDirectories: true)
let index = folder.appendingPathComponent("Database.sql").path
for suffix in ["", "-journal", "-wal", "-shm"] { try! Data(("index" + suffix).utf8).write(to: URL(fileURLWithPath: index + suffix)) }
let kept = try! IndexRecovery.setAside(indexAtPath: index)
emit("companions", names(folder) == ["", "-journal", "-shm", "-wal"].map { (kept as NSString).lastPathComponent + $0 }
     && ["", "-journal", "-wal", "-shm"].allSatisfy { manager.contents(atPath: kept + $0) == Data(("index" + $0).utf8) } ? "moved" : "\\(names(folder))")
for name in names(folder) { try! manager.removeItem(at: folder.appendingPathComponent(name)) }
for suffix in ["", "-journal"] { try! Data("index".utf8).write(to: URL(fileURLWithPath: index + suffix)) }
try! manager.setAttributes([.immutable: true], ofItemAtPath: index + "-journal")
emit("halfway", (try? IndexRecovery.setAside(indexAtPath: index)) == nil && names(folder) == ["Database.sql", "Database.sql-journal"]
     ? "as it was" : "\\(names(folder))")
try! manager.setAttributes([.immutable: false], ofItemAtPath: index + "-journal")

emit("told.unknown", IndexRecovery.outcome(forError: nil, keptAs: nil, replaceable: true, recoverableFiles: 4))
emit("told.denied", IndexRecovery.outcome(forError: denied, keptAs: nil, replaceable: true, recoverableFiles: 4))
emit("told.waiting", IndexRecovery.outcome(forError: corrupt, keptAs: nil, replaceable: false, recoverableFiles: 4))
emit("told.kept", IndexRecovery.outcome(forError: corrupt, keptAs: "/db/Database.sql.unreadable-x", replaceable: true, recoverableFiles: 4))
try? manager.removeItem(at: base)
'''

results = {}
if not recovery.exists():
    failures.append('there is no index recovery policy')
else:
    swiftc = subprocess.run(['xcrun', '--sdk', 'macosx', '-f', 'swiftc'], capture_output=True, text=True)
    if swiftc.returncode != 0:
        failures.append('no swiftc here: %s' % (swiftc.stderr or '').strip())
    else:
        with tempfile.TemporaryDirectory(prefix='horos-recovery-') as directory:
            # Top-level statements are only allowed in a file called main.swift.
            (Path(directory) / 'main.swift').write_text(DRIVER)
            binary = Path(directory) / 'recovery'
            built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary),
                                    *isix_modules.module_flags('IsiXDatabase', Path(directory) / 'modules'),
                                    str(recovery), str(Path(directory) / 'main.swift')],
                                   capture_output=True, text=True)
            if built.returncode != 0:
                failures.append('the recovery policy does not compile:\n%s' % built.stderr[-1500:])
            else:
                run = subprocess.run([str(binary)], capture_output=True, text=True)
                if run.returncode != 0:
                    failures.append('the driver failed: %s' % run.stderr[-800:])
                for line in run.stdout.splitlines():
                    key, _, value = line.partition('\t')
                    results[key] = value

if results:
    expected = {
        'cause.corrupt': 'corrupt', 'aside.corrupt': 'yes',
        'cause.migration': 'migration', 'aside.migration': 'yes',
        # Intact files. Replacing either of these destroys a database that works.
        'cause.denied': 'permissions', 'aside.denied': 'no',
        'cause.missing': 'unavailable', 'aside.missing': 'no',
        'cause.several': 'permissions', 'aside.several': 'no',
        'cause.wrapped': 'permissions', 'aside.wrapped': 'no',
        'cause.none': 'unknown', 'aside.none': 'no',
        'preserved.beside': 'yes', 'preserved.differs': 'yes',
        'recoverable': '4', 'recoverable.none': '-1',
        # Damaged past the header, as Core Data itself reports it.
        'whole': 'opens',
        'cause.half': 'corrupt', 'aside.half': 'yes',
        'cause.lastpage': 'corrupt', 'aside.lastpage': 'yes',
        'cause.header': 'corrupt', 'aside.header': 'yes', 'aside.keyed': 'yes',
        'aside.locked': 'no', 'aside.unmounted': 'no', 'aside.cantopen': 'no', 'aside.ioerr': 'no', 'aside.full': 'no', 'aside.busy': 'no',
        'companions': 'moved', 'halfway': 'as it was',
    }
    for key, want in expected.items():
        got = results.get(key)
        if got != want:
            failures.append('%s: %r, expected %r' % (key, got, want))
    for key in ('says.corrupt', 'says.denied'):
        if 'Database.sql' not in results.get(key, ''):
            failures.append('%s does not name the file' % key)
    if results.get('says.corrupt') == results.get('says.denied'):
        failures.append('a corrupted index and one that cannot be read are reported identically')
    unknown = results.get('told.unknown', '')
    if 'Rebuild Database' not in unknown or 'will open' in unknown:
        failures.append('an index that will not open for an unknown reason is told as %r' % unknown)
    for key in ('told.denied', 'told.waiting'):
        if 'Once the cause is gone it will open' not in results.get(key, ''):
            failures.append('%s, an intact index, is told as %r' % (key, results.get(key)))
    if 'Database.sql.unreadable-x' not in results.get('told.kept', ''):
        failures.append('an index set aside is told as %r' % results.get('told.kept'))

# --- and the database has to act on it ---------------------------------------
if 'IndexRecovery.' not in managed:
    failures.append('the store failure path does not consult the recovery policy')
at = managed.find('if pStore == nil && i == 1 {')
window = managed[at:at + 3000] if at >= 0 else ''
if not window:
    failures.append('the branch that handles a store that will not open is gone')
else:
    if 'removeItem(atPath: sqlFilePath' in window:
        failures.append('the index is still deleted when it will not open')
    if 'IndexRecovery.setAside(indexAtPath: sqlFilePath)' not in window:
        failures.append('the index that will not open is not kept anywhere')
    if 'indexCanBeSetAside(forError:' not in window:
        failures.append('every cause is treated as a damaged file, so an intact index behind a '
                        'permission or availability problem is replaced')
    if 'recoverableFileCount(besideIndexAtPath:' not in window:
        failures.append('nothing counts what a rebuild would have to work from, and that count '
                        'can only be taken before the index is replaced')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: an index that will not open is diagnosed by cause, kept beside itself when it is the '
      'damaged one, and left untouched when it is not')
