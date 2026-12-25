#!/usr/bin/env python3
"""Upgrading an index of an older model neither replaces it with an incomplete copy nor loses studies in silence.

-upgradeSqlFileFromModelVersion: (DatabaseModelUpgrade) copies Database.sql,
opened with the former model, into Database3.sql, and renames Database3.sql to
Database.sql.

1. When the former index did not open, the error was only logged: the fetches
   returned nothing, and an empty index replaced Database.sql without a word.
   A store that does not open, a fetch of the former index that fails and a
   save of the albums that fails now stop the upgrade before the rename, and
   its error path warns the user.
2. The studies were saved a hundred at a time with try?: a study that did not
   validate made the save of its batch fail, and the reset that followed threw
   the whole batch away. A batch that does not save is now copied again one
   study at a time, each saved on its own, and only the studies that still do
   not save are listed, once each. A study whose copy raised no longer stays
   half copied in the context.
3. A Database3.sql-wal or -shm left by an upgrade that did not finish is removed
   with Database3.sql and its journal before the upgrade starts.
4. The studies were fetched again after each hundred and cut into the next
   hundred only when there were more than 100 of them: with exactly 100, the
   same 100 were copied again without end. They are now walked once, by
   object identifier, a hundred at a time.
5. The final renames used try?: when Database.sql became
   Database-Old-PreviousVersion.sql and Database3.sql then did not become
   Database.sql, no index was left. The former index is now put back and
   the upgrade stops on its error path.
6. The albums of the new index were fetched with try?: a fetch that failed left
   the studies out of their albums without a word. It now stops the
   upgrade on its error path. An album of a study whose name was not found in
   the new index raised, and the study's other albums were skipped: it is now
   logged, and the study is added to the others.
7. The album of the new index was found by name, and the first of two albums of
   the same name took the studies of both while the second stayed empty.
   Each copy is now found by the identity of the former album, through object
   identifiers that stay valid when the contexts are reset between hundreds.
8. The activity history is copied in batches, and a batch that does not save stops
   neither the others nor the upgrade: the failure is logged, with how many entries
   stayed behind in the former index, and the new index has nothing pending.
9. A disk that filled during the copy made every study after that point one of the
   "corrupted" ones, and the incomplete index took the place of the good one. A
   save that fails for the disk, of the studies or of the history, now stops the
   upgrade, and its error path says so and rebuilds nothing. Disposable images of
   HFS+ and APFS, which give different errors, are filled for real;
   tests/test-database-upgrade-stores.py runs the whole upgrade on them.

The helpers run compiled from the source with xcrun swiftc, against a real
SQLite store; the upgrade method itself needs the application around it, so
where it calls them is read from the source. `<git revision>` as an optional
argument reads the sources of that revision, the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from disk_images import small_volume  # noqa: E402

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
failures = []
SOURCE = 'Horos/Sources/DatabaseModelUpgrade.swift'
# Where the upgrade was until it became a type of its own.
FORMER_SOURCE = 'Horos/Sources/DicomDatabase+Other.swift'
# What of the module the helpers ask, compiled beside them.
STORAGE_FAILURE = root / 'Modules/IsiXDatabase/Sources/IndexStorageFailure.swift'


def read():
    if revision:
        for path in (SOURCE, FORMER_SOURCE):
            shown = subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True)
            if shown.returncode == 0:
                return shown.stdout.decode('utf-8')
        raise SystemExit('FAIL: %s has neither %s nor %s' % (revision, SOURCE, FORMER_SOURCE))
    return (root / SOURCE).read_text()


def private_function(text, name):
    match = re.search(r'^private func %s\(.*?^}\n' % re.escape(name), text, re.S | re.M)
    return match.group(0) if match else None


def catch_after(text, marker):
    """The body of the catch that follows `marker`, or None."""
    at = text.find(marker)
    if at < 0:
        return None
    match = re.search(r'\} catch \{\n(.*?)\n( *)\}\n', text[at:], re.S)
    return match.group(1) if match else None


text = read()
start = text.find('func run(fromModelVersion')
if start >= 0:
    upgrade = text[start:]
else:
    start = text.find('@objc(upgradeSqlFileFromModelVersion:)')
    end = text.find('@objc(', start + 1)
    upgrade = text[start:end] if start >= 0 and end > start else ''
if not upgrade:
    failures.append('-upgradeSqlFileFromModelVersion: is not in %s' % SOURCE)

# --- 1. what cannot be read or written stops the upgrade ----------------------
if upgrade:
    rename = upgrade.find('moveUpgradedIndex(')
    if rename < 0:
        failures.append('the upgrade no longer renames the index; this test needs a new look')
    for store, marker in (('the former index', 'try oldPersistentStoreCoordinator.addPersistentStore('),
                          ('Database3.sql', 'try newPersistentStoreCoordinator.addPersistentStore(')):
        handler = catch_after(upgrade, marker)
        if handler is None:
            failures.append('%s is no longer opened in a do/catch; this test needs a new look' % store)
        elif '.raise()' not in handler:
            failures.append('when %s does not open, the upgrade goes on and replaces the index' % store)
    if re.search(r'try\? oldContext\.fetch\(', upgrade):
        failures.append('a fetch of the former index that fails still reads as no albums or no studies')
    if 'try? newContext.save()' in upgrade:
        failures.append('a save of the new index still fails in silence')
    albums = upgrade.find('// STUDIES')
    album_save = catch_after(upgrade[:albums], 'try newContext.save()') if albums >= 0 else None
    if album_save is None or '.raise()' not in album_save:
        failures.append('albums that do not save do not stop the upgrade')
    handler = upgrade.find('if let e = exception')
    tail = upgrade[handler:]
    if handler < 0 or 'HorosAlertPanel.run(' not in tail or '.rebuild(true)' not in tail:
        failures.append('the error path of the upgrade no longer warns and rebuilds; this test needs a new look')
    for call in ('try saveUpgradeBatch(', 'try copyUpgradeLogEntries('):
        stopped = catch_after(upgrade, call)
        if stopped is None or '.raise()' not in stopped:
            failures.append('a disk that fills during the copy does not stop the upgrade: %s' % call)

failure = private_function(text, 'upgradeFailure')
if failure is None or 'raise' in failure:
    failures.append('there is no exception for a failed upgrade to stop with')

# --- 2. a batch that does not save --------------------------------------------
batch = private_function(text, 'saveUpgradeBatch')
name = private_function(text, 'upgradeProblemName')
if batch is None:
    failures.append('a batch of studies that does not save is not handled')
if upgrade:
    saves = upgrade.count('saveBatch()')
    if saves < 2 or 'saveUpgradeBatch(newContext, batch' not in upgrade:
        failures.append('the upgrade does not save its batches, and the last one, through saveUpgradeBatch')
    study_handler = upgrade.find('NSLog("STUDY LEVEL: Problems during updating')
    if study_handler < 0 or 'for object in inserted { newContext.delete(object) }' not in upgrade[study_handler:study_handler + 800]:
        failures.append('a study whose copy raised stays half copied in the context')

# --- 3. leftovers of an upgrade that did not finish ---------------------------
leftovers = private_function(text, 'removeLeftoverUpgradeIndex')
if leftovers is None:
    failures.append('nothing removes what an earlier upgrade left of Database3.sql')
elif upgrade:
    remove = upgrade.find('removeLeftoverUpgradeIndex(')
    opened = upgrade.find('try newPersistentStoreCoordinator.addPersistentStore(')
    if remove < 0 or opened < 0 or remove > opened:
        failures.append('the leftovers of Database3.sql are not removed before it is opened')

# --- 4. each study once, a hundred at a time ---------------------------------
identifiers = private_function(text, 'upgradeStudyIdentifiers')
walk = private_function(text, 'forEachUpgradeStudy')
if identifiers is None or walk is None:
    failures.append('the studies are not walked once each, a hundred at a time')
if upgrade:
    if 'sortedChunk(' in upgrade or 'studies.count > 100' in upgrade:
        failures.append('the upgrade still fetches the studies again and cuts them only past 100')
    walked = upgrade.find('forEachUpgradeStudy(studyIdentifiers, in: oldContext')
    if 'upgradeStudyIdentifiers(fetchOld(dbRequest))' not in upgrade or walked < 0:
        failures.append('the upgrade does not copy the studies through forEachUpgradeStudy')
    else:
        between = upgrade.find('betweenChunks: {', walked)
        body = upgrade[between:upgrade.find('\n            })\n', between)] if between >= 0 else ''
        for step in ('saveBatch()', 'newContext.reset()', 'oldContext.reset()', 'newAlbums = nil'):
            if step not in body:
                failures.append('a hundred studies are not saved and forgotten before the next: %s' % step)

# --- 5. the final renames -----------------------------------------------------
move = private_function(text, 'moveUpgradedIndex')
if move is None:
    failures.append('nothing puts the former index back when the upgraded one cannot take its place')
if upgrade:
    if re.search(r'try\? FileManager\.default\.moveItem\(', upgrade):
        failures.append('a rename of the index still fails in silence')
    moved = catch_after(upgrade, 'try moveUpgradedIndex(')
    if moved is None or '.raise()' not in moved:
        failures.append('a rename that fails does not stop the upgrade on its error path')

# --- 6. and 7. the albums of the new index -----------------------------------
add_to_albums = private_function(text, 'addUpgradedStudy')
copy_albums = private_function(text, 'copyUpgradeAlbums')
if add_to_albums is None:
    failures.append('a study is not added to its albums by a helper that skips an album it cannot find')
elif 'index(of:' in add_to_albums or 'names' in add_to_albums:
    failures.append('the album of a study is still found by its name, which two albums may share')
if copy_albums is None:
    failures.append('the albums are not copied by a helper that keeps the copy of each former album')
if upgrade:
    if re.search(r'try\? newContext\.fetch\(', upgrade):
        failures.append('a fetch of the albums of the new index that fails still reads as no albums')
    fetched = catch_after(upgrade, 'try newContext.fetch(')
    if fetched is None or '.raise()' not in fetched:
        failures.append('a fetch of the albums of the new index that fails does not stop the upgrade')
    copy_start = upgrade.find('func copyStudy(')
    study_try = upgrade.find('newStudyTable = insert("Study")', copy_start)
    fetch_call = upgrade.find('fetchNewAlbums()', copy_start)
    if copy_start < 0 or study_try < 0 or fetch_call < 0 or fetch_call > study_try:
        failures.append('the albums of the new index are fetched inside the study\'s @try, whose handler only lists the study')
    if 'addUpgradedStudy(newStudyTable, toCopiesOf: storedInAlbums, copies: albumCopies' not in upgrade:
        failures.append('the upgrade does not add the studies to the copies of their albums through addUpgradedStudy')
    albums_saved = upgrade.find('// STUDIES')
    copied = upgrade.find('albumCopies = try copyUpgradeAlbums(')
    if copied < 0 or albums_saved < 0 or copied > albums_saved:
        failures.append('the upgrade does not copy the albums through copyUpgradeAlbums before the studies')
    elif '.raise()' not in (catch_after(upgrade[copied:albums_saved], 'try newContext.save()') or ''):
        failures.append('albums that cannot be copied do not stop the upgrade')
    if 'var albumCopies: [NSManagedObjectID: NSManagedObjectID]' not in upgrade:
        failures.append('the copies of the albums are not kept by object identifier, which outlives the reset of the contexts')

DOUBLES = '''
import CoreData
import Foundation

// The guards of HorosObjCException+Guards.swift, running each body.
enum HorosObjCException {
    @discardableResult
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    static func caught(_ body: () -> Void, catch handler: (NSException) -> Void) { body() }
    @discardableResult
    static func logged(_ function: String, stack: Bool = false, _ body: () -> Void) -> Bool { body(); return false }
    @discardableResult
    static func synchronized<T>(_ object: AnyObject?, _ body: () -> T) -> T { body() }
    @discardableResult
    static func raisingToCaller<T>(_ body: () -> T) -> T { body() }
    static func throwing<T, Failure: Error>(_ failure: (NSException) -> Failure, _ body: () throws -> T) throws -> T { try body() }
}

enum DicomDatabaseObjC {
    static func attempt(_ body: () -> Void) -> NSException? { body(); return nil }
    static func log(_ exception: NSException, stack: Bool, _ function: String) { print("logged\\t\\(exception)") }
    static func logError(_ message: String?, _ function: String) { print("logged\\t\\(message ?? "")") }
}
'''

DRIVER = '''
import CoreData
import Foundation

func emit(_ key: String, _ value: String) { print("\\(key)\\t\\(value)") }

func studyModel(uidRequired: Bool) -> NSManagedObjectModel {
    let study = NSEntityDescription()
    study.name = "Study"
    let name = NSAttributeDescription()
    name.name = "name"
    name.attributeType = .stringAttributeType
    name.isOptional = true
    let uid = NSAttributeDescription()
    uid.name = "studyInstanceUID"
    uid.attributeType = .stringAttributeType
    uid.isOptional = !uidRequired
    study.properties = [name, uid]
    let model = NSManagedObjectModel()
    model.entities = [study]
    return model
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])

// The former index: the identifier was optional there.
let oldCoordinator = NSPersistentStoreCoordinator(managedObjectModel: studyModel(uidRequired: false))
try! oldCoordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
let oldContext = NSManagedObjectContext()
oldContext.persistentStoreCoordinator = oldCoordinator
var oldStudies: [NSManagedObject] = []
for (n, uid) in [("A", "1.1"), ("B", "1.2"), ("BAD", nil), ("C", "1.3"), ("RAISES", "1.4"), ("D", "1.5")] as [(String, String?)] {
    let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: oldContext)
    study.setValue(n, forKey: "name")
    study.setValue(uid, forKey: "studyInstanceUID")
    oldStudies.append(study)
}
try! oldContext.save()

func run(_ label: String, _ studies: [NSManagedObject], raisingOnRetry: Set<String>) {
    let url = folder.appendingPathComponent("\\(label).sql")
    let model = studyModel(uidRequired: true)
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url,
                                        options: [NSSQLitePragmasOption: ["journal_mode": "delete"]])
    let context = NSManagedObjectContext()
    context.persistentStoreCoordinator = coordinator
    context.undoManager = nil

    let problems = NSMutableArray()
    var pass = 0
    func copy(_ old: NSManagedObject) -> Bool {
        let name = old.value(forKey: "name") as! String
        if pass > 0 && raisingOnRetry.contains(name) {
            problems.add(upgradeProblemName(name)) // what the upgrade does when a copy raises
            return false
        }
        let new = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        new.setValue(name, forKey: "name")
        new.setValue(old.value(forKey: "studyInstanceUID"), forKey: "studyInstanceUID")
        return true
    }
    for study in studies { _ = copy(study) }
    pass = 1
    try! saveUpgradeBatch(context, studies, problems: problems, copy: copy,
                     name: { upgradeProblemName($0.value(forKey: "name")) })
    emit("\\(label).problems", (problems as! [String]).joined(separator: ","))
    emit("\\(label).pending", "\\(context.insertedObjects.count)")

    let check = NSManagedObjectContext()
    check.persistentStoreCoordinator = coordinator
    let request = NSFetchRequest<NSManagedObject>(entityName: "Study")
    request.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
    let saved = ((try? check.fetch(request)) ?? []).map { $0.value(forKey: "name") as! String }
    emit("\\(label).saved", saved.joined(separator: ","))
}

let valid = oldStudies.filter { ($0.value(forKey: "name") as! String) != "BAD" }
run("valid", valid, raisingOnRetry: ["RAISES"])
run("invalid", oldStudies, raisingOnRetry: ["RAISES"])

// Leftovers of an upgrade that did not finish, next to the index.
let base = folder.appendingPathComponent("base")
try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
for file in ["Database.sql", "Database3.sql", "Database3.sql-journal", "Database3.sql-wal", "Database3.sql-shm"] {
    try! Data("x".utf8).write(to: base.appendingPathComponent(file))
}
removeLeftoverUpgradeIndex(base.path)
emit("leftovers", (try! FileManager.default.contentsOfDirectory(atPath: base.path)).sorted().joined(separator: ","))
'''

results = {}
logged = []
if batch is not None and name is not None and leftovers is not None:
    with tempfile.TemporaryDirectory(prefix='horos-upgrade-failures-') as directory:
        directory = Path(directory)
        (directory / 'doubles.swift').write_text(DOUBLES)
        # File-private in the app; the driver is another file.
        helpers = (batch + '\n' + name + '\n' + leftovers).replace('private func ', 'func ')
        (directory / 'helpers.swift').write_text('import CoreData\nimport Foundation\n\n' + helpers)
        (directory / 'main.swift').write_text(DRIVER)
        binary = directory / 'upgrade-failures'
        built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary),
                                str(directory / 'doubles.swift'), str(directory / 'helpers.swift'),
                                str(directory / 'main.swift'), str(STORAGE_FAILURE)], capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the upgrade helpers do not compile:\n%s' % built.stderr[-1500:])
        else:
            store = directory / 'store'
            store.mkdir()
            run = subprocess.run([str(binary), str(store)], capture_output=True, text=True)
            if run.returncode != 0:
                failures.append('the driver failed: %s' % run.stderr[-800:])
            for line in run.stdout.splitlines():
                key, _, value = line.partition('\t')
                if key == 'logged':
                    logged.append(value)
                else:
                    results[key] = value

PAGING_DRIVER = '''
import CoreData
import Foundation

func emit(_ key: String, _ value: String) { print("\\(key)\\t\\(value)") }

let folder = URL(fileURLWithPath: CommandLine.arguments[1])

let study = NSEntityDescription()
study.name = "Study"
var properties: [NSAttributeDescription] = []
for key in ["name", "patientUID"] {
    let attribute = NSAttributeDescription()
    attribute.name = key
    attribute.attributeType = .stringAttributeType
    attribute.isOptional = true
    properties.append(attribute)
}
study.properties = properties
let model = NSManagedObjectModel()
model.entities = [study]

// A former index of n studies, several of them per patient, walked as the upgrade
// walks it: the context is reset between hundreds, as the upgrade resets it.
for n in [1, 99, 100, 101, 200, 250] {
    let url = folder.appendingPathComponent("former-\\(n).sql")
    let writer = NSPersistentStoreCoordinator(managedObjectModel: model)
    try! writer.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url, options: nil)
    let written = NSManagedObjectContext()
    written.persistentStoreCoordinator = writer
    for i in 0..<n {
        let row = NSEntityDescription.insertNewObject(forEntityName: "Study", into: written)
        row.setValue("study \\(i)", forKey: "name")
        row.setValue("P\\(i % 7)", forKey: "patientUID")
    }
    try! written.save()
    for store in writer.persistentStores { try! writer.remove(store) }

    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url, options: nil)
    let context = NSManagedObjectContext()
    context.persistentStoreCoordinator = coordinator

    let request = NSFetchRequest<NSFetchRequestResult>()
    request.entity = model.entitiesByName["Study"]
    request.predicate = NSPredicate(value: true)
    let ids = upgradeStudyIdentifiers(try! context.fetch(request))

    var copied: [String] = []
    var chunks: [[String]] = [[]]
    forEachUpgradeStudy(ids, in: context, copy: { old in
        copied.append(old.value(forKey: "name") as! String)
        chunks[chunks.count - 1].append(old.value(forKey: "patientUID") as! String)
        if copied.count > 3 * n {
            emit("\\(n).endless", "yes")
            exit(3)
        }
    }, betweenChunks: {
        chunks.append([])
        context.reset()
    })

    let expected = Set((0..<n).map { "study \\($0)" })
    emit("\\(n).copies", "\\(copied.count)")
    emit("\\(n).each-once", Set(copied) == expected && copied.count == n ? "yes" : "no")
    emit("\\(n).chunks", chunks.map { "\\($0.count)" }.joined(separator: ","))
    var sorted = true
    for (a, b) in zip(chunks, chunks.dropFirst()) where (a.max() ?? "") > (b.min() ?? "~") { sorted = false }
    emit("\\(n).sorted", sorted ? "yes" : "no")
}

// The final renames.
func files(_ base: URL) -> String {
    let names = (try! FileManager.default.contentsOfDirectory(atPath: base.path)).sorted()
    return names.map { "\\($0)=" + (try! String(contentsOf: base.appendingPathComponent($0), encoding: .utf8)) }.joined(separator: ",")
}
for (label, upgraded) in [("moved", true), ("missing", false)] {
    let base = folder.appendingPathComponent(label)
    try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    try! "former".write(to: base.appendingPathComponent("Database.sql"), atomically: false, encoding: .utf8)
    try! "stale".write(to: base.appendingPathComponent("Database-Old-PreviousVersion.sql"), atomically: false, encoding: .utf8)
    if upgraded {
        try! "upgraded".write(to: base.appendingPathComponent("Database3.sql"), atomically: false, encoding: .utf8)
    }
    var thrown = "no"
    do {
        try moveUpgradedIndex(base.appendingPathComponent("Database.sql").path,
                              upgraded: base.appendingPathComponent("Database3.sql").path,
                              previous: base.appendingPathComponent("Database-Old-PreviousVersion.sql").path)
    } catch {
        thrown = "yes"
    }
    emit("\\(label).thrown", thrown)
    emit("\\(label).files", files(base))
}
'''

paging = {}
if identifiers is not None and walk is not None and move is not None:
    with tempfile.TemporaryDirectory(prefix='horos-upgrade-paging-') as directory:
        directory = Path(directory)
        (directory / 'doubles.swift').write_text(DOUBLES)
        # File-private in the app; the driver is another file.
        helpers = (identifiers + '\n' + walk + '\n' + move).replace('private func ', 'func ')
        (directory / 'helpers.swift').write_text('import CoreData\nimport Foundation\n\n' + helpers)
        (directory / 'main.swift').write_text(PAGING_DRIVER)
        binary = directory / 'upgrade-paging'
        built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary),
                                str(directory / 'doubles.swift'), str(directory / 'helpers.swift'),
                                str(directory / 'main.swift')], capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the paging and rename helpers do not compile:\n%s' % built.stderr[-1500:])
        else:
            store = directory / 'store'
            store.mkdir()
            try:
                run = subprocess.run([str(binary), str(store)], capture_output=True, text=True, timeout=120)
            except subprocess.TimeoutExpired:
                run = None
                failures.append('walking the studies did not end')
            if run is not None:
                for line in run.stdout.splitlines():
                    key, _, value = line.partition('\t')
                    if key != 'logged':
                        paging[key] = value
                if run.returncode != 0:
                    failures.append('the paging driver failed (%d): %s' % (run.returncode, run.stderr[-800:]))

if paging:
    for n, sizes in {1: '1', 99: '99', 100: '100', 101: '100,1', 200: '100,100', 250: '100,100,50'}.items():
        if paging.get('%d.endless' % n):
            failures.append('%d studies are copied again without end' % n)
        for key, want in (('copies', str(n)), ('each-once', 'yes'), ('chunks', sizes), ('sorted', 'yes')):
            got = paging.get('%d.%s' % (n, key))
            if got != want:
                failures.append('%d studies, %s: %r, expected %r' % (n, key, got, want))
    expected = {
        # Database3.sql takes the place of Database.sql, which is kept aside.
        'moved.thrown': 'no',
        'moved.files': 'Database-Old-PreviousVersion.sql=former,Database.sql=upgraded',
        # Database3.sql cannot move: Database.sql comes back as it was.
        'missing.thrown': 'yes',
        'missing.files': 'Database.sql=former',
    }
    for key, want in expected.items():
        if paging.get(key) != want:
            failures.append('%s: %r, expected %r' % (key, paging.get(key), want))

if results:
    expected = {
        # A batch that saves is saved whole, and nothing is copied twice.
        'valid.problems': '', 'valid.pending': '0', 'valid.saved': 'A,B,C,D,RAISES',
        # One study that does not validate: the others are kept, it alone is
        # listed, and a study whose copy raises on the retry is listed once.
        'invalid.problems': 'BAD,RAISES', 'invalid.pending': '0', 'invalid.saved': 'A,B,C,D',
        'leftovers': 'Database.sql',
    }
    for key, want in expected.items():
        if results.get(key) != want:
            failures.append('%s: %r, expected %r' % (key, results.get(key), want))
    if not logged:
        failures.append('the save that failed was not logged')

ALBUM_DRIVER = '''
import CoreData
import Foundation

func emit(_ key: String, _ value: String) { print("\\(key)\\t\\(value)") }

func attribute(_ name: String) -> NSAttributeDescription {
    let attribute = NSAttributeDescription()
    attribute.name = name
    attribute.attributeType = .stringAttributeType
    attribute.isOptional = true
    return attribute
}

let album = NSEntityDescription()
album.name = "Album"
let study = NSEntityDescription()
study.name = "Study"
let studies = NSRelationshipDescription()
studies.name = "studies"
studies.destinationEntity = study
studies.minCount = 0
studies.maxCount = 0
studies.isOptional = true
let albums = NSRelationshipDescription()
albums.name = "albums"
albums.destinationEntity = album
albums.minCount = 0
albums.maxCount = 0
albums.isOptional = true
studies.inverseRelationship = albums
albums.inverseRelationship = studies
album.properties = [attribute("name"), studies]
study.properties = [attribute("name"), albums]
let model = NSManagedObjectModel()
model.entities = [album, study]

func context(_ url: URL) -> NSManagedObjectContext {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url, options: nil)
    let context = NSManagedObjectContext()
    context.persistentStoreCoordinator = coordinator
    context.undoManager = nil
    return context
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])

// The former index: S is in three albums, the second of which does not reach
// the new index; T and U are each in one of two albums named Same, and U also
// in Third; Empty has no study.
let old = context(folder.appendingPathComponent("former.sql"))
var formerStudies: [String: NSManagedObject] = [:]
for name in ["S", "T", "U"] {
    let row = NSEntityDescription.insertNewObject(forEntityName: "Study", into: old)
    row.setValue(name, forKey: "name")
    formerStudies[name] = row
}
for (name, members) in [("First", ["S"]), ("Lost", ["S"]), ("Third", ["S", "U"]), ("Same", ["T"]), ("Same", ["U"]), ("Empty", [])] {
    let row = NSEntityDescription.insertNewObject(forEntityName: "Album", into: old)
    row.setValue(name, forKey: "name")
    for member in members { row.mutableSetValue(forKey: "studies").add(formerStudies[member]!) }
}
try! old.save()
let studyIDs = ["S", "T", "U"].map { formerStudies[$0]!.objectID }
old.reset()

// The albums copied as the upgrade copies them, then saved.
let new = context(folder.appendingPathComponent("upgraded.sql"))
let formerAlbums = try! old.fetch(NSFetchRequest<NSFetchRequestResult>(entityName: "Album"))
let copies = try! copyUpgradeAlbums(formerAlbums, attributes: ["name"], into: new)
emit("copies", "\\(copies.count)")
emit("temporary", copies.values.contains { $0.isTemporaryID } ? "yes" : "no")
try! new.save()
// The copy of Lost is not in the new index.
for case let row as NSManagedObject in try! new.fetch(NSFetchRequest<NSFetchRequestResult>(entityName: "Album"))
    where row.value(forKey: "name") as? String == "Lost" {
    new.delete(row)
}
try! new.save()

// Each study in its own batch: the contexts are reset between them, as the
// upgrade resets them between hundreds, and the albums fetched again.
for identifier in studyIDs {
    new.reset()
    old.reset()
    let fetched = try! new.fetch(NSFetchRequest<NSFetchRequestResult>(entityName: "Album")).compactMap { $0 as? NSManagedObject }
    let albums = Dictionary(fetched.map { ($0.objectID, $0) }, uniquingKeysWith: { first, _ in first })
    let formerStudy = old.object(with: identifier)
    let newStudy = NSEntityDescription.insertNewObject(forEntityName: "Study", into: new)
    newStudy.setValue(formerStudy.value(forKey: "name"), forKey: "name")
    addUpgradedStudy(newStudy, toCopiesOf: (formerStudy.value(forKey: "albums") as! NSSet).allObjects,
                     copies: copies, albums: albums)
    try! new.save()
}

let check = context(folder.appendingPathComponent("upgraded.sql"))
let saved = try! check.fetch(NSFetchRequest<NSManagedObject>(entityName: "Album"))
emit("albums", saved.map { album in
    let members = (album.value(forKey: "studies") as! Set<NSManagedObject>).map { $0.value(forKey: "name") as! String }.sorted()
    return "\\(album.value(forKey: "name")!)=" + members.joined(separator: "+")
}.sorted().joined(separator: ","))
'''

albums_results = {}
albums_logged = []
if add_to_albums is not None and copy_albums is not None:
    with tempfile.TemporaryDirectory(prefix='horos-upgrade-albums-') as directory:
        directory = Path(directory)
        (directory / 'doubles.swift').write_text(DOUBLES + '''
extension DicomDatabaseObjC {
    static func arg(_ object: Any?) -> CVarArg {
        if let object = object as? NSObject { return object }
        return "(null)" as NSString
    }
}
''')
        # File-private in the app; the driver is another file.
        helpers = (copy_albums + '\n' + add_to_albums).replace('private func ', 'func ')
        (directory / 'helpers.swift').write_text('import CoreData\nimport Foundation\n\n' + helpers)
        (directory / 'main.swift').write_text(ALBUM_DRIVER)
        binary = directory / 'upgrade-albums'
        built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary),
                                str(directory / 'doubles.swift'), str(directory / 'helpers.swift'),
                                str(directory / 'main.swift')], capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the album helpers do not compile:\n%s' % built.stderr[-1500:])
        else:
            store = directory / 'store'
            store.mkdir()
            run = subprocess.run([str(binary), str(store)], capture_output=True, text=True)
            if run.returncode != 0:
                failures.append('the album driver failed: %s' % run.stderr[-800:])
            for line in run.stdout.splitlines():
                key, _, value = line.partition('\t')
                if key == 'logged':
                    albums_logged.append(value)
                else:
                    albums_results[key] = value

if albums_results or (add_to_albums is not None and copy_albums is not None):
    expected = {
        'copies': '6',
        # Kept across the reset of the contexts, the copies are identified for good.
        'temporary': 'no',
        # Lost is not found and skipped: S stays in the other two. Each album
        # named Same keeps its own study, and Third both of its own.
        'albums': 'Empty=,First=S,Same=T,Same=U,Third=S+U',
    }
    for key, want in expected.items():
        if albums_results.get(key) != want:
            failures.append('albums, %s: %r, expected %r' % (key, albums_results.get(key), want))
    if not any('Lost' in line for line in albums_logged):
        failures.append('the album that was not found in the new index was not logged')

HISTORY_DRIVER = '''
import CoreData
import Foundation

func emit(_ key: String, _ value: String) { print("\\(key)\\t\\(value)") }

func logEntryModel(messageRequired: Bool) -> NSManagedObjectModel {
    let entry = NSEntityDescription()
    entry.name = "LogEntry"
    let message = NSAttributeDescription()
    message.name = "message"
    message.attributeType = .stringAttributeType
    message.isOptional = !messageRequired
    let number = NSAttributeDescription()
    number.name = "numberImages"
    number.attributeType = .integer32AttributeType
    number.isOptional = true
    entry.properties = [message, number]
    let model = NSManagedObjectModel()
    model.entities = [entry]
    return model
}

func context(_ model: NSManagedObjectModel, _ url: URL) -> NSManagedObjectContext {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url, options: nil)
    let context = NSManagedObjectContext()
    context.persistentStoreCoordinator = coordinator
    context.undoManager = nil
    return context
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])

// Three batches of two, and the second does not save: in the new index the
// message is required, and one entry has none.
let old = context(logEntryModel(messageRequired: false), folder.appendingPathComponent("former.sql"))
for n in 0..<6 {
    let row = NSEntityDescription.insertNewObject(forEntityName: "LogEntry", into: old)
    row.setValue(n == 2 ? nil : "entry \\(n)", forKey: "message")
    row.setValue(n, forKey: "numberImages")
}
try! old.save()
old.reset()

let new = context(logEntryModel(messageRequired: true), folder.appendingPathComponent("upgraded.sql"))
try! copyUpgradeLogEntries(from: old, to: new, batchSize: 2)
emit("pending", "\\(new.hasChanges)")

let check = NSManagedObjectContext()
check.persistentStoreCoordinator = new.persistentStoreCoordinator
let request = NSFetchRequest<NSManagedObject>(entityName: "LogEntry")
emit("saved", "\\(((try? check.fetch(request)) ?? []).count)")

// A former model without the entity has nothing to copy.
let none = NSManagedObjectModel()
let bare = NSPersistentStoreCoordinator(managedObjectModel: none)
let bareContext = NSManagedObjectContext()
bareContext.persistentStoreCoordinator = bare
try! copyUpgradeLogEntries(from: bareContext, to: new)
emit("end", "reached")
'''

history_helper = private_function(text, 'copyUpgradeLogEntries')
attribute_names = private_function(text, 'attributeNames')
history = {}
history_logged = []
if history_helper is None or attribute_names is None:
    failures.append('the activity history is not copied by a helper of its own')
else:
    if upgrade:
        copied = upgrade.find('copyUpgradeLogEntries(from: oldContext, to: newContext)')
        closed = upgrade.find('closeUpgradeStores(openedContexts', copied)
        last_batch = upgrade.rfind('saveBatch()', 0, copied)
        renamed = upgrade.find('moveUpgradedIndex(')
        if copied < 0 or last_batch < 0 or closed < 0 or not last_batch < copied < closed < renamed:
            failures.append('the activity history is not copied after the studies and before the stores close')
    with tempfile.TemporaryDirectory(prefix='horos-upgrade-history-') as directory:
        directory = Path(directory)
        (directory / 'doubles.swift').write_text(DOUBLES)
        helpers = (attribute_names + '\n' + history_helper).replace('private func ', 'func ')
        (directory / 'helpers.swift').write_text('import CoreData\nimport Foundation\n\n' + helpers)
        (directory / 'main.swift').write_text(HISTORY_DRIVER)
        binary = directory / 'upgrade-history'
        built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary),
                                str(directory / 'doubles.swift'), str(directory / 'helpers.swift'),
                                str(directory / 'main.swift'), str(STORAGE_FAILURE)], capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the history helper does not compile:\n%s' % built.stderr[-1500:])
        else:
            store = directory / 'store'
            store.mkdir()
            run = subprocess.run([str(binary), str(store)], capture_output=True, text=True, timeout=60)
            if run.returncode != 0:
                failures.append('the history driver failed: %s' % run.stderr[-800:])
            for line in run.stdout.splitlines():
                key, _, value = line.partition('\t')
                if key == 'logged':
                    history_logged.append(value)
                else:
                    history[key] = value
    if history or not failures:
        # The batches of 0 and 1, and of 4 and 5; the batch of 2 and 3 stays behind.
        for key, want in {'saved': '4', 'pending': 'false', 'end': 'reached'}.items():
            if history.get(key) != want:
                failures.append('history, %s: %r, expected %r' % (key, history.get(key), want))
        if not any('lacks 2 activity entries' in line for line in history_logged):
            failures.append('the entries that stayed behind were not logged: %r' % history_logged[-3:])

# --- 9. a disk that fills during the copy --------------------------------------
STORAGE_DRIVER = '''
import CoreData
import Foundation

func emit(_ key: String, _ value: String) { print("\\(key)\\t\\(value)") }

func entity(_ name: String, _ text: String, _ data: String) -> NSEntityDescription {
    let entity = NSEntityDescription()
    entity.name = name
    entity.properties = [(text, NSAttributeType.stringAttributeType), (data, .binaryDataAttributeType)].map { name, type in
        let attribute = NSAttributeDescription()
        attribute.name = name
        attribute.attributeType = type
        attribute.isOptional = true
        return attribute
    }
    return entity
}
let model = NSManagedObjectModel()
model.entities = [entity("Study", "name", "windowsState"), entity("LogEntry", "message", "detail")]

func context(_ url: URL?) -> NSManagedObjectContext {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    try! coordinator.addPersistentStore(ofType: url == nil ? NSInMemoryStoreType : NSSQLiteStoreType, configurationName: nil, at: url,
                                        options: url == nil ? nil : [NSSQLitePragmasOption: ["journal_mode": "delete"]])
    let context = NSManagedObjectContext()
    context.persistentStoreCoordinator = coordinator
    context.undoManager = nil
    return context
}

let volume = URL(fileURLWithPath: CommandLine.arguments[1])

// Ten batches of 6 MB for a volume of 32 MB.
let old = context(nil)
for n in 0..<600 {
    let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: old)
    study.setValue("study \\(n)", forKey: "name")
}
for n in 0..<20 {
    let entry = NSEntityDescription.insertNewObject(forEntityName: "LogEntry", into: old)
    entry.setValue("entry \\(n)", forKey: "message")
    entry.setValue(Data(repeating: 7, count: 100_000), forKey: "detail")
}
try! old.save()
let studies = try! old.fetch(NSFetchRequest<NSManagedObject>(entityName: "Study"))

let history = context(volume.appendingPathComponent("history.sql"))
let new = context(volume.appendingPathComponent("Database3.sql"))
let problems = NSMutableArray()
func copy(_ study: NSManagedObject) -> Bool {
    let row = NSEntityDescription.insertNewObject(forEntityName: "Study", into: new)
    row.setValue(study.value(forKey: "name"), forKey: "name")
    row.setValue(Data(repeating: 7, count: 60_000), forKey: "windowsState")
    return true
}

func cause(_ error: Error) -> String { return IndexStorageFailure(error).map { "\\($0)" } ?? "\\(error)" }
var stopped = "no"
for start in stride(from: 0, to: studies.count, by: 100) where stopped == "no" {
    let batch = Array(studies[start..<start + 100])
    for study in batch { _ = copy(study) }
    do {
        try saveUpgradeBatch(new, batch, problems: problems, copy: copy, name: { $0.value(forKey: "name") as! String })
    } catch {
        stopped = cause(error)
    }
}
emit("studies.stopped", stopped)
emit("studies.listed", "\\(problems.count)")

// What is left of the disk goes, and the history finds it full.
let filler = open(volume.appendingPathComponent("filler").path, O_WRONLY | O_CREAT, 0o600)
for size in [65536, 4096, 512] {
    let block = [UInt8](repeating: 7, count: size)
    while write(filler, block, size) == size {}
}
close(filler)
stopped = "no"
do {
    try copyUpgradeLogEntries(from: old, to: history, batchSize: 5)
} catch {
    stopped = cause(error)
}
emit("history.stopped", stopped)
'''

if batch is not None and history_helper is not None and attribute_names is not None:
    with tempfile.TemporaryDirectory(prefix='horos-upgrade-storage-') as directory:
        directory = Path(directory)
        (directory / 'doubles.swift').write_text(DOUBLES)
        helpers = '\n'.join((attribute_names, batch, history_helper)).replace('private func ', 'func ')
        (directory / 'helpers.swift').write_text('import CoreData\nimport Foundation\n\n' + helpers)
        (directory / 'main.swift').write_text(STORAGE_DRIVER)
        binary = directory / 'upgrade-storage'
        built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-suppress-warnings', '-o', str(binary),
                                str(directory / 'doubles.swift'), str(directory / 'helpers.swift'),
                                str(directory / 'main.swift'), str(STORAGE_FAILURE)], capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the storage driver does not compile:\n%s' % built.stderr[-1500:])
        else:
            for format in ('HFS+', 'APFS'):
                with small_volume(directory, format) as volume:
                    run = subprocess.run([str(binary), str(volume)], capture_output=True, text=True, timeout=120)
                found = dict(line.split('\t', 1) for line in run.stdout.splitlines() if '\t' in line)
                if run.returncode != 0:
                    failures.append('%s, the storage driver failed: %s' % (format, run.stderr[-800:]))
                # No study is listed as corrupted, and the disk is the cause given. With not a
                # byte left, SQLite cannot open its journal, and says only that.
                for key, want in {'studies.stopped': ('noSpace',), 'studies.listed': ('0',), 'history.stopped': ('noSpace', 'noAccess')}.items():
                    if found.get(key) not in want:
                        failures.append('full disk, %s, %s: %r, expected %r' % (format, key, found.get(key), want))

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: an index that cannot be read or written stops the upgrade before the rename, a batch that '
      'does not save is saved study by study with the others kept, the leftovers of Database3.sql go, '
      'each study is copied once a hundred at a time, a rename that fails puts Database.sql back, '
      'a study keeps the copies of its own albums, found by identity even when two share a name, '
      'while an album not found is logged, and a batch of the activity history that does not save is logged and stops nothing, '
      'and a disk that fills, of HFS+ or APFS, stops the upgrade with no study listed as corrupted')
