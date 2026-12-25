#!/usr/bin/env python3
"""The database window follows one database, and leaves it with its changes saved.

DatabaseOpener.switchTo is compiled as it is, with the registrations it makes and
FederatedStudySearch.saveOpenDatabases, over doubles of the browser and of the
databases. These have real Core Data stores in memory.

* The notices of a database reach the browser once, whatever the number of
  switches, and only while it is shown. A registration made for each switch and
  never undone answered each import once for each, those of the databases left
  too; and one made without a database, as during a rebuild, answered every
  database for the rest of the session.
* Closing the viewers writes the arrangement of their windows in the studies.
  Coming back to a database renews its context, and what was not saved was lost.
* The parsed files are purged after the viewers are closed: the purge waits for
  the loads in progress, and closing cancels them.

Exit 2 (skipped) without swiftc.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)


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


def read(name):
    return (ROOT / 'Horos/Sources' / name).read_text(encoding='utf-8')


opener = read('DatabaseOpener.swift')
switching = opener[opener.index('    // MARK: Switching'):opener.index('    /// Forgets everything the browser holds of the database it is leaving.')]

PROBE = r'''
import AppKit
import CoreData

extension Notification.Name {
    static let _O2AddToDBAnyway = Notification.Name("add"), OsirixDicomDatabaseDidChangeContext = Notification.Name("context")
    static let O2DatabaseInvalidateAlbumsCache = Notification.Name("albums"), OsirixAddNewStudiesDB = Notification.Name("studies")
}
let notices: [Notification.Name] = [._O2AddToDBAnyway, .OsirixDicomDatabaseDidChangeContext, .O2DatabaseInvalidateAlbumsCache, .OsirixAddNewStudiesDB]

let model: NSManagedObjectModel = {
    let state = NSAttributeDescription()
    state.name = "windowsState"; state.attributeType = .stringAttributeType; state.isOptional = true
    let study = NSEntityDescription()
    study.name = "Study"; study.properties = [state]
    let model = NSManagedObjectModel()
    model.entities = [study]
    return model
}()

@MainActor final class DicomDatabase: NSObject {
    static var all: [DicomDatabase] = []
    static func allDatabases() -> [Any]! { all }
    static func setActiveLocal(_ database: DicomDatabase) {}
    let local: Bool
    var isReadOnly: Bool { false }
    var saves = 0
    private(set) var managedObjectContext: NSManagedObjectContext!
    init(local: Bool = true) {
        self.local = local
        super.init()
        let store = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try! store.addPersistentStore(type: .inMemory, at: URL(fileURLWithPath: "/dev/null"))
        managedObjectContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        managedObjectContext.persistentStoreCoordinator = store
        _ = NSEntityDescription.insertNewObject(forEntityName: "Study", into: managedObjectContext)
        try! managedObjectContext.save()
        Self.all.append(self)
    }
    func isLocal() -> Bool { local }
    func save(_ error: NSErrorPointer) -> Bool { saves += 1; return (try? managedObjectContext.save()) != nil }
    func renewManagedObjectContext() {
        let store = managedObjectContext.persistentStoreCoordinator
        managedObjectContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        managedObjectContext.persistentStoreCoordinator = store
    }
    var study: NSManagedObject { try! managedObjectContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "Study"))[0] }
}

@MainActor final class Reports { func leaveDatabase(toShow database: DicomDatabase?) {}
    func archiveReportsLeftOut(in database: DicomDatabase?) {} }
@MainActor final class SourceList { func selectShownDatabase() {} }
@MainActor final class BrowserController: NSObject {
    var horos_databaseIvar: DicomDatabase?
    let reports = Reports(), sourceList = SourceList()
    var window: NSWindow?, horos_albumTable: NSTableView?
    var horos_albumNoOfStudiesCache: NSMutableArray?, horos_distantAlbumNoOfStudiesCache: NSMutableArray?
    func saveLoadAlbumsSortDescriptors() {}
    func waitForRunningProcesses() {}
    func willChangeContext() {}
    func resetLogWindowController() {}
    func showEntireDatabase() {}

    var heard: [Notification.Name] = []
    @objc func _observeDatabaseAddNotification(_ notice: NSNotification!) { heard.append(notice.name) }
    @objc func _observeDatabaseDidChangeContextNotification(_ notice: NSNotification!) { heard.append(notice.name) }
    @objc func _observeDatabaseInvalidateAlbumsCacheNotification(_ notice: NSNotification!) { heard.append(notice.name) }
    @objc func _newStudiesRefreshComparativeStudies(_ notice: Notification!) { heard.append(notice.name) }
}
enum BrowserObjC { static func logStackTrace(_ message: String) {}
    static func log(_ exception: NSException, stack: Bool, _ function: String) {} }
final class LogManager { static func currentLogManager() -> Any? { nil }
    func resetLogs() {} }
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
@MainActor enum Steps { static var taken: [String] = [] }
@MainActor enum DCMPix { static func purgeCachedDictionaries() { Steps.taken.append("purge") } }
@MainActor enum DCMView { static func purgeStringTextureCache() {} }
enum DatabasePreferences { static let clearsSearchWhenSelectingAlbum = 0 }
struct Preferences { subscript(_ key: Int) -> Bool { false } }
extension UserDefaults { static func canActivateAnyLocalDatabase() -> Bool { true } }
enum Monochrome1Thumbnails { static func rebuildOnce(in database: DicomDatabase?) {} }
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) { body() }
enum FederatedStudySearch {
    SAVE_OPEN
}
@MainActor final class DatabaseOpener {
    let browser: BrowserController
    let preferences = Preferences()
    init(browser: BrowserController) { self.browser = browser }
    func showDatabaseInEveryList() {}
SWITCHING
}

var failed = false
@MainActor func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failed = true } }

let browser = BrowserController()
let opener = DatabaseOpener(browser: browser)
/// The notices of `database` the browser hears.
@MainActor func heard(from database: DicomDatabase) -> [Notification.Name] {
    browser.heard = []
    for name in notices { NotificationCenter.default.post(name: name, object: database) }
    return browser.heard
}
let a = DicomDatabase(), b = DicomDatabase(), importer = DicomDatabase()
for database in [a, b, a] { opener.switchTo(database) {} }
check(heard(from: a) == notices, "after A, B and A, the notices of A are heard \(heard(from: a).count) times, for \(notices.count)")
check(heard(from: b).isEmpty, "a database that was left is still heard")
// A rebuild shows no database, then the same one.
opener.switchTo(nil) {}
check(heard(from: a).isEmpty && heard(from: importer).isEmpty, "without a database the browser hears others")
opener.switchTo(a) {}
check(heard(from: importer).isEmpty, "after a rebuild the browser hears the databases of the imports")
check(heard(from: a) == notices, "after a rebuild the browser no longer hears the database shown")

// The arrangement of the windows, written in the studies as the viewers close.
let shared = DicomDatabase(local: false), disc = DicomDatabase()
for next in [b, shared] {
    a.study.setValue("before", forKey: "windowsState")
    opener.switchTo(next) {
        a.study.setValue("as closed", forKey: "windowsState")
        disc.study.setValue("as closed", forKey: "windowsState")
    }
    check(!a.managedObjectContext.hasChanges, "the database left keeps changes that are not saved")
    opener.switchTo(a) {}
    check(a.study.value(forKey: "windowsState") as? String == "as closed", "the arrangement of the windows is lost on the way back")
    check(!disc.managedObjectContext.hasChanges, "a viewer of another open database closed, and that database is not saved")
    disc.study.setValue(nil, forKey: "windowsState")
}
_ = disc.save(nil)
let saves = (a.saves, disc.saves)
opener.switchTo(b) {}
check(a.saves == saves.0 + 1 && disc.saves == saves.1, "a switch with no viewer open saves more than once")

// A load stops when its viewer closes; the purge waits for those that go on.
Steps.taken = []
opener.switchTo(a) { Steps.taken.append("viewers closed") }
check(Steps.taken == ["viewers closed", "purge"], "the purge does not wait for the viewers to be closed: \(Steps.taken)")
print(failed ? "failed" : "ok")
'''.replace('SAVE_OPEN\n', member(read('FederatedStudySearch.swift'), '@MainActor static func saveOpenDatabases(') + '\n').replace('SWITCHING\n', switching)

with tempfile.TemporaryDirectory(prefix='isix-database-switch-') as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(PROBE, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', '-target', 'arm64-apple-macos15.0',
                            str(work / 'main.swift'), '-o', str(work / 'probe')], capture_output=True, text=True, timeout=300)
    if built.returncode:
        sys.exit('FAIL: the switch does not compile with its doubles\n' + built.stderr[-4000:])
    ran = subprocess.run([str(work / 'probe')], capture_output=True, text=True, timeout=60)
if ran.returncode or ran.stdout.strip() != 'ok':
    sys.exit((ran.stdout + ran.stderr).strip()[-3000:] or 'FAIL: exit %d' % ran.returncode)
print('PASS: the database window follows the one it shows, and leaves it with its changes saved and its loads stopped')
