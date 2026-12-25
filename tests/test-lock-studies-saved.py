#!/usr/bin/env python3
"""A lock given in the study list reaches the store, and the server of a shared database.

Automatic cleanup reads the lock of a study in the store, from a private
context. Lock Studies and Unlock Studies only changed the study in the context
of the window: until something else saved it, a study just locked could be
deleted by a cleanup. In a shared database neither command told the server,
and the padlock of the column told it of the row clicked alone: the next index
took the lock of the others away.

The two commands of BrowserController+Menus.swift, setDatabaseValue of
BrowserController+OutlineDataSource.swift, StudyListRowWriter.swift and what
FederatedStudySearch.swift answers of a row's database are compiled as the app
has them, over doubles of the databases with real SQLite stores and a server
that records what it is told. Checked for the commands and for the column:

* a new private context reads the lock, and its removal, with nothing else done;
* a row of another local database is saved in its own store and is not sent;
* each study selected of a shared database is sent once, a series never;
* when some requests fail, one warning gives their number, the computer that
  does not answer is not asked for every other row, and the rows that were not
  written keep the padlock they had;
* a lock that cannot be saved is taken off the row, with a warning.

As a control, a value that is only set in the window's context is not read by
a new private context.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import objc_exception_guards
from isix_modules import module_flags

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc and clang)', file=sys.stderr)
    sys.exit(2)


def member(name, start, end='\n    }\n'):
    text = (SOURCES / name).read_text(encoding='utf-8')
    at = text.index(start)
    return text[at:text.index(end, at) + len(end)]


SUPPORT_H = r'''
#import <Foundation/Foundation.h>
#import <CoreData/CoreData.h>
#import "HorosObjCException.h"
/// A database as the study list asks it; made once for a context, which finds it again.
@interface DicomDatabase : NSObject
@property (strong) NSManagedObjectContext *managedObjectContext;
@property (copy) NSString *baseDirPath;
@property BOOL refusesToSave;
+ (DicomDatabase *)databaseForContext:(NSManagedObjectContext *)context NS_SWIFT_NAME(init(for:));
- (void)register;
- (BOOL)isLocal;
- (BOOL)save:(NSError **)error NS_SWIFT_NOTHROW;
@end
'''

SUPPORT_M = r'''
#import "Support.h"
static NSMapTable *databases;
@implementation DicomDatabase
+ (DicomDatabase *)databaseForContext:(NSManagedObjectContext *)context { return [databases objectForKey:context]; }
- (void)register {
    if (!databases) databases = [NSMapTable strongToStrongObjectsMapTable];
    [databases setObject:self forKey:self.managedObjectContext];
}
- (BOOL)isLocal { return YES; }
- (BOOL)save:(NSError **)error { return self.refusesToSave ? NO : [self.managedObjectContext save:error]; }
@end
'''

DOUBLES = r'''
import AppKit
import CoreData
import IsiXDatabase

final class RemoteDicomDatabase: DicomDatabase {
    var told: [String] = []
    var asked = 0
    /// The request, counted from one, from which the server does not answer.
    var failsFrom = Int.max
    override func isLocal() -> Bool { false }
    func object(_ object: NSManagedObject?, setValue value: Any?, forKey key: String?) {
        asked += 1
        if asked >= failsFrom { NSException(name: .objectInaccessibleException, reason: "no answer", userInfo: nil).raise() }
        told.append("\(object!.value(forKey: "name")!) \(key!)=\((value as? NSNumber)?.stringValue ?? "\(value ?? "nil")")")
    }
}

enum FederatedSearch { static func pathsEqual(_ a: String?, _ b: String?) -> Bool { a == b } }

enum BrowserObjC {
    static func log(_ exception: NSException, stack: Bool = false, _ function: String) {}
    static func literallyEqual(_ a: String?, _ b: String?) -> Bool { a == b }
}

@MainActor enum HorosAlertPanel {
    static var messages: [String] = []
    @discardableResult
    static func run(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        messages.append(message ?? "")
        return 1
    }
}
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) { MainActor.assumeIsolated(body) }

@MainActor func isDistantRow(_ item: Any?) -> Bool { false }
@MainActor func rowValue(_ item: Any?, _ key: String) -> Any? { (item as? NSObject)?.value(forKey: key) }

@MainActor final class QueryController {
    static func current() -> QueryController? { nil }
    static func currentAuto() -> QueryController? { nil }
    func refresh(_ sender: Any?) {}
}

@MainActor final class Outline {
    var rows: [NSManagedObject] = []
    var selectedRowIndexes: IndexSet { IndexSet(rows.indices) }
    func item(atRow row: Int) -> Any? { rows[row] }
    func reloadData() {}
}

@MainActor final class BrowserController: NSObject {
    var horos_databaseOutline: Outline? = Outline()
    var horos_databaseIvar: DicomDatabase?
    var database: DicomDatabase? { horos_databaseIvar }
    var horos_DatabaseIsEdited = false
    var horos_refreshTimer: Timer?
    func databaseSelection() -> [Any]! { horos_databaseOutline?.rows }
    func refreshDatabase(_ sender: Any!) {}
    @objc func _refreshDatabaseDisplayIfDeferred() {}
}
'''

MAIN = r'''
@MainActor var failed = false
@MainActor func check(_ condition: Bool, _ message: String) {
    if !condition { failed = true; print("FAIL:", message) }
}

let model: NSManagedObjectModel = {
    func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
        let made = NSAttributeDescription()
        made.name = name; made.attributeType = type; made.isOptional = true
        return made
    }
    let model = NSManagedObjectModel()
    model.entities = ["Study", "Series"].map { name in
        let entity = NSEntityDescription()
        entity.name = name
        entity.properties = [attribute("name", .stringAttributeType), attribute("type", .stringAttributeType),
                             attribute("comment", .stringAttributeType), attribute("lockedStudy", .booleanAttributeType)]
        return entity
    }
    return model
}()

@MainActor func open<Database: DicomDatabase>(_ database: Database, _ name: String) -> Database {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString + name)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: folder.appendingPathComponent("Database.sql"))
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    database.managedObjectContext = context
    database.baseDirPath = folder.path
    database.register()
    return database
}

@MainActor func row(_ name: String, in database: DicomDatabase, type: String = "Study", locked: Bool = false) -> NSManagedObject {
    let object = NSEntityDescription.insertNewObject(forEntityName: type, into: database.managedObjectContext)
    object.setValue(name, forKey: "name"); object.setValue(type, forKey: "type")
    object.setValue(locked, forKey: "lockedStudy")
    try! database.managedObjectContext.save()
    return object
}

/// What automatic cleanup reads: the study in a new private context.
@MainActor func stored(_ object: NSManagedObject) -> Bool {
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = object.managedObjectContext!.persistentStoreCoordinator
    let id = object.objectID
    return context.performAndWait { (try! context.existingObject(with: id).value(forKey: "lockedStudy") as? Bool) ?? false }
}
@MainActor func shown(_ object: NSManagedObject) -> Bool { (object.value(forKey: "lockedStudy") as? Bool) ?? false }

@MainActor func browser(_ database: DicomDatabase, _ rows: [NSManagedObject]) -> BrowserController {
    let browser = BrowserController()
    browser.horos_databaseIvar = database
    browser.horos_databaseOutline?.rows = rows
    HorosAlertPanel.messages = []
    return browser
}

MainActor.assumeIsolated {
    let ways: [(String, (BrowserController, Bool) -> Void)] = [
        ("menu", { $1 ? $0.lockStudies(nil) : $0.unlockStudies(nil) }),
        ("column", { $0.setDatabaseValue(NSNumber(value: $1 ? 1 : 0), item: $0.horos_databaseOutline!.rows[0], forKey: "lockedStudy") }),
    ]

    let control = row("control", in: open(DicomDatabase(), "control"))
    control.setValue(true, forKey: "lockedStudy")
    check(!stored(control), "a value that was not saved is read by a new context: this test proves nothing")

    for (way, set) in ways {
        let local = open(DicomDatabase(), "local"), other = open(DicomDatabase(), "other")
        let a = row("a", in: local), b = row("b", in: other)
        let list = browser(local, [a, b])
        for lock in [true, false] {
            set(list, lock)
            check(stored(a) == lock, "\(way): the store does not have the lock set to \(lock)")
            check(stored(b) == lock, "\(way): a study of another database is not saved in its own store, \(lock)")
        }
        check(HorosAlertPanel.messages.isEmpty, "\(way): a warning without a failure")

        // A shared database, with a row of a local one a search added.
        let shared = open(RemoteDicomDatabase(), "shared")
        let studies = ["s1", "s2", "s3"].map { row($0, in: shared) }
        let series = row("series", in: shared, type: "Series")
        let remote = browser(shared, [studies[0], series, studies[1], b, studies[2]])
        for lock in [true, false] {
            shared.told = []
            set(remote, lock)
            check(shared.told == ["s1", "s2", "s3"].map { "\($0) lockedStudy=\(lock ? 1 : 0)" }, "\(way): the server was told \(shared.told)")
            check(studies.allSatisfy { shown($0) == lock } && !shown(series), "\(way): the rows do not show \(lock), or a series does")
            check(stored(b) == lock, "\(way): the row of a local database beside a shared one is not saved, \(lock)")
        }

        // The server stops answering at the second study.
        shared.told = []; shared.asked = 0; shared.failsFrom = 2
        set(remote, true)
        check(shared.told.count == 1 && shared.asked == 2, "\(way): a server that does not answer was asked \(shared.asked) times")
        check(studies.map(shown) == [true, false, false], "\(way): a study the server did not lock shows the padlock")
        check(stored(b), "\(way): a server that does not answer keeps the row of a local database from being locked")
        check(HorosAlertPanel.messages.count == 1 && HorosAlertPanel.messages[0].contains(" 2 "),
              "\(way): the failures are told as \(HorosAlertPanel.messages)")

        // The store refuses the change.
        let full = open(DicomDatabase(), "full")
        let c = row("c", in: full), d = row("d", in: other)
        full.refusesToSave = true
        let refused = browser(full, [c, d])
        set(refused, true)
        check(!shown(c) && !stored(c), "\(way): a lock that was not saved stays on the row")
        check(shown(d) && stored(d), "\(way): the failure of one database takes the lock of another's study")
        check(HorosAlertPanel.messages.count == 1 && HorosAlertPanel.messages[0].contains(" 1 "),
              "\(way): a refused save is told as \(HorosAlertPanel.messages)")
    }

    // Another value of the column goes with the same routine, to every row.
    let shared = open(RemoteDicomDatabase(), "shared")
    let rows = [row("s1", in: shared), row("q", in: shared, type: "Series")]
    browser(shared, rows).setDatabaseValue("seen", item: rows[0], forKey: "comment")
    check(shared.told == ["s1 comment=seen", "q comment=seen"], "a comment of two rows: the server was told \(shared.told)")

    if failed { exit(1) }
    print("PASS: the lock given by the menu and by the column is in the store at once, reaches the server for every study, and is taken back when it cannot be written")
}
'''

search = 'FederatedStudySearch.swift'
sources = {
    'Doubles.swift': DOUBLES,
    'Guards.swift': objc_exception_guards.source(log=False),
    'Search.swift': 'import CoreData\nimport IsiXDatabase\nstruct FederatedStudySearch {\n' + ''.join(member(search, f'    @MainActor static func {name}(') for name in (
        'origin', 'database', 'server', 'save', 'saveOrigins')) + '}\n',
    'Commands.swift': 'import AppKit\nimport IsiXDatabase\nextension BrowserController {\n'
                      + ''.join(member('BrowserController+Menus.swift', start) for start in
                                ('    @objc(unlockStudies:)', '    @objc(lockStudies:)', '    private func writeLock('))
                      + member('BrowserController+OutlineDataSource.swift', '    @objc(setDatabaseValue:item:forKey:)') + '}\n',
    'main.swift': 'import AppKit\nimport CoreData\n' + MAIN,
}

with tempfile.TemporaryDirectory(prefix='horos-lock-studies-') as tmp:
    work = Path(tmp)
    for name, text in {**sources, 'Support.h': SUPPORT_H, 'Support.m': SUPPORT_M}.items():
        (work / name).write_text(text, encoding='utf-8')
    objects = []
    for source in (work / 'Support.m', SOURCES / 'HorosObjCException.m'):
        objects.append(work / (source.stem + '.o'))
        subprocess.run(['xcrun', 'clang', '-fobjc-arc', '-I', str(SOURCES), '-I', str(work), '-c', str(source), '-o', str(objects[-1])], check=True)
    binary = work / 'driver'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-import-objc-header', str(work / 'Support.h'), '-I', str(SOURCES),
                    *[str(work / name) for name in sources], str(SOURCES / 'StudyListRowWriter.swift'), *map(str, objects),
                    *module_flags('IsiXDatabase', work / 'modules'), '-o', str(binary)], check=True)
    run = subprocess.run([str(binary), str(work)], capture_output=True, text=True, timeout=120)
    sys.stdout.write(run.stdout)
    if run.returncode:
        sys.stderr.write(run.stderr[-3000:])
        sys.exit(1)
