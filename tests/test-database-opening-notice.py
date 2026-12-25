#!/usr/bin/env python3
"""A database opened from the Sources list says why it does not open.

The list opens a database on a thread of its own, and what an opening met was
said on the main thread alone: an index set aside as damaged, one that cannot be
read or a folder that cannot be made left an empty list and no word. A database
that was nil took the place of the one shown.

The real N2ManagedDatabase (tests/n2_database_harness.py) opens real files on
another thread, with the real DatabaseNotice.swift and MainActorCallbacks.swift.
The main thread does not turn its run loop until the opening is over, so an
alert that waited for it would stop the test; the alert has to come from the run
loop afterwards, on the main thread and outside its queue. An opening nobody
asked for on screen goes to the notices panel, unless listener errors are hidden.

DatabaseOpener.open and DicomDatabase.reportOpeningFailure are compiled as they
are over doubles, for a database that is nil: one alert, the browser keeps its
database and its row is selected again.

A local or shared database whose opening the user cancelled is not shown either:
not when Cancel was clicked while it was read, nor when it was clicked before the
switch, which closes the viewers. The row of the database shown is selected
again, and nothing is said.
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


def read(name):
    return (ROOT / 'Horos/Sources' / name).read_text(encoding='utf-8')


opener = read('DatabaseOpener.swift')
DRIVER = r'''
import AppKit
import IsiXDatabase
import IsiXPreferences

nonisolated(unsafe) var said: [String] = []
nonisolated(unsafe) var noticed: [String] = []

/// The alerts, written down with where they opened.
enum HorosAlertPanel {
    @discardableResult
    static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        let queue = Thread.callStackSymbols.joined().contains("_dispatch_main_queue")
        said.append((Thread.isMainThread && !queue ? "" : "NOT FROM THE MAIN RUN LOOP ") + message)
        return 1
    }
    @discardableResult
    static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        run(title: title, message: message, defaultButton: defaultButton, alternateButton: alternateButton, otherButton: otherButton)
    }
}
enum NetworkNotices { static func post(title: String, message: String) { noticed.append(message) } }
struct Preferences { nonisolated(unsafe) static var hidden = false
    subscript(_ key: PreferenceKey<Bool>) -> Bool { Self.hidden } }
struct PreferencesSource { static let process = PreferencesSource(); let preferences = Preferences() }

/// A database whose damaged index is set aside, as DicomDatabase's is.
class IndexedDatabase: N2ManagedDatabase {
    override var managedObjectModel: NSManagedObjectModel! { sharedModel }
    override func saveModel() -> Bool { false }
    override func deleteSQLFileIfOpeningFailed() -> Bool { true }
}

/// Opens on another thread while this one, the main one, stands still; then turns the run loop.
func away(_ body: @escaping () -> Void) -> [String] {
    said = []; noticed = []
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) let body = body
    Thread.detachNewThread { body(); done.signal() }
    guard done.wait(timeout: .now() + 30) == .success else { return ["THE OPENING WAITS FOR THE MAIN THREAD"] }
    let before = said
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    return before.isEmpty ? said : ["SAID OFF THE MAIN RUN LOOP"] + before
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let manager = FileManager.default
func names() -> [String] { try! manager.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("Database.sql") }.sorted() }
let index = folder.appendingPathComponent("Database.sql")
autoreleasepool { _ = IndexedDatabase(path: index.path) }
let whole = try! Data(contentsOf: index)
func damage() {
    for name in names() { try! manager.removeItem(at: folder.appendingPathComponent(name)) }
    try! (Data(count: 100) + whole.dropFirst(100)).write(to: index)
}

damage()
let told = away { DatabaseNotice.$isAskedOnScreen.withValue(true) { _ = IndexedDatabase(path: index.path) } }
let kept = names().first { $0.contains("unreadable") } ?? "nothing kept"
emit("damaged", told.count == 1 && told[0].contains(kept) ? "said with the name of the file kept" : "\(told) \(names())")

try! manager.removeItem(at: folder.appendingPathComponent(kept))
try! whole.write(to: index)
try! manager.setAttributes([.posixPermissions: 0], ofItemAtPath: index.path)
let denied = away { DatabaseNotice.$isAskedOnScreen.withValue(true) { _ = IndexedDatabase(path: index.path) } }
try! manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: index.path)
emit("denied", denied.count == 1 && denied[0].contains("cannot be read with the permissions") && names() == ["Database.sql"]
     && (try! Data(contentsOf: index)) == whole ? "said, and the file is untouched" : "\(denied) \(names())")

damage()
let unasked = away { _ = IndexedDatabase(path: index.path) }
emit("unasked", unasked.isEmpty && noticed.count == 1 ? "in the notices" : "\(unasked) \(noticed)")
damage()
Preferences.hidden = true
let hidden = away { _ = IndexedDatabase(path: index.path) }
emit("hidden", hidden.isEmpty && noticed.isEmpty ? "logged alone" : "\(hidden) \(noticed)")
Preferences.hidden = false
damage()
said = []
autoreleasepool { _ = IndexedDatabase(path: index.path) }
emit("main", said.count == 1 ? "said at once" : "\(said)")

/// On a disk that damages the new index too.
final class DamagingDatabase: IndexedDatabase {
    nonisolated(unsafe) static var openings = 0
    override func migratePersistentStoresAutomatically() -> Bool {
        Self.openings += 1
        guard Self.openings < 10 else { return true }
        try! (Data(count: 100) + whole.dropFirst(100)).write(to: index)
        return true
    }
}
damage()
let again = away { DatabaseNotice.$isAskedOnScreen.withValue(true) { _ = DamagingDatabase(path: index.path) } }
let aside = names().filter { $0.contains("unreadable") }
emit("damaged again", again.count == 1 && aside.count == 1 && again[0].contains(aside[0]) ? "one file kept, said once" : "\(again) \(names())")

// MARK: a database that is nil

enum DicomDatabaseObjC { static func log(_ exception: NSException, stack: Bool, _ function: String) {} }
enum BrowserObjC { static func log(_ exception: NSException, stack: Bool, _ function: String) {} }
enum SourceListRules { static func missingDatabaseMayBeOnDrive(_ path: String?) -> Bool { false } }
enum RemoteDatabaseNodeIdentifier { static func addresses(of host: Host?, at location: String?) -> [String] { [] } }
enum SandboxFileAccess { static func restore(onVolume path: String) {} }
enum DatabaseVolume { static func dataVolume(dataFolderLocation: String?) -> String? { nil } }
struct RemoteDicomDatabase {
    let host: Host?
    static func database(forLocation: String?, port: UInt, name: String?, update: Bool) -> DicomDatabase? { DicomDatabase(atPath: nil, name: name) }
}
final class DicomDatabase {
    init?(atPath path: String?, name: String?) {
        // The Cancel button of the sheet, while the database is read.
        if name == "cancelled" { Thread.current.cancel(); return }
        guard name == "opens" else {
            DicomDatabase.reportOpeningFailure(NSException(name: .genericException, reason: "Cannot create directory", userInfo: nil))
            return nil
        }
    }
    REPORT
}
OPENED
enum OpenRequest: Sendable { case local(path: String?, name: String?), remote(address: String?, port: Int, name: String?) }
@MainActor final class SourceList { var selected = 0; func selectShownDatabase() { selected += 1 }
    func sharedDatabase(enteredAs location: String?, answersAt addresses: [String]) {} }
@MainActor final class Browser { let sourceList = SourceList()
    var shown: [String] = []
    var database: DicomDatabase? { didSet { shown.append(database == nil ? "NOTHING" : "the database") } } }
@MainActor final class DatabaseOpener {
    let browser = Browser()
    let deferred = DeferredCalls()
    SHOW
    func failed(reason: String, cancelled: Bool) {
        browser.sourceList.selectShownDatabase()
        if !cancelled { browser.shown.append("complaint: \(reason)") }
    }
    OPEN
    nonisolated static func ask(_ name: String, _ opener: DatabaseOpener, shared: Bool = false) {
        open(shared ? .remote(address: "host", port: 1, name: name) : .local(path: "/", name: name), for: opener)
    }
}
let window = MainActor.assumeIsolated { DatabaseOpener() }
// Until the launch has asked about the default database, a failure waits for its question: the first reason is the cause.
let early = away { DatabaseOpener.ask("fails", window); DatabaseNotice.notOpened(title: "", message: "what came of it") }
let reasons = [DatabaseNotice.takeLaunchReason(), DatabaseNotice.takeLaunchReason()]
emit("launch", early.isEmpty && reasons.compactMap { $0 } == ["Cannot create directory"] ? "kept for the question" : "\(early) \(reasons)")
DatabaseNotice.launchHasAsked()
MainActor.assumeIsolated { window.browser.sourceList.selected = 0 }
let failure = away { DatabaseOpener.ask("fails", window) }
MainActor.assumeIsolated {
    emit("nil", failure == ["Cannot create directory"] && window.browser.shown.isEmpty && window.browser.sourceList.selected == 1
         ? "said once, and the database shown stays" : "\(failure) \(window.browser.shown) \(window.browser.sourceList.selected)")
}
for shared in [false, true] {
    let kind = shared ? "shared" : "local"
    MainActor.assumeIsolated { window.browser.shown = [] }
    let success = away { DatabaseOpener.ask("opens", window, shared: shared) }
    MainActor.assumeIsolated {
        emit("opened \(kind)", success.isEmpty && window.browser.shown == ["the database"] ? "shown" : "\(success) \(window.browser.shown)")
    }
    // Cancel while the database is read, and once it is open but not yet shown.
    for (moment, name) in [("reading", "cancelled"), ("open", "opens")] {
        MainActor.assumeIsolated { window.browser.shown = []; window.browser.sourceList.selected = 0 }
        let cancelled = away {
            DatabaseOpener.ask(name, window, shared: shared)
            Thread.current.cancel()
        }
        MainActor.assumeIsolated {
            emit("cancelled \(moment) \(kind)", cancelled.isEmpty && window.browser.shown.isEmpty && window.browser.sourceList.selected == 1
                 ? "the database shown stays" : "\(cancelled) \(window.browser.shown) \(window.browser.sourceList.selected)")
        }
    }
}
exit(0)
'''.replace('REPORT', member(read('DicomDatabase.swift'), 'private static func reportOpeningFailure(')).replace(
    'OPENED\n', member(opener, 'private struct OpenedDatabase').removeprefix('private ') + '\n').replace(
    'SHOW\n', member(opener, 'private func showLater(_ opened: OpenedDatabase)') + '\n').replace(
    'OPEN\n', member(opener, 'private nonisolated static func open(') + '\n')

binary, work, error = harness.build(DRIVER, swift_sources=('Horos/Sources/DatabaseNotice.swift', 'Horos/Sources/MainActorCallbacks.swift',
                                                           'Horos/Sources/DeferredCalls.swift'),
                                    swift_flags=('-suppress-warnings',))
try:
    if error:
        sys.exit(error)
    folder = work / 'database'
    folder.mkdir()
    status, results, output, errors = harness.run(binary, [str(folder)])
finally:
    shutil.rmtree(work, ignore_errors=True)
expected = {
    'damaged': 'said with the name of the file kept', 'denied': 'said, and the file is untouched', 'unasked': 'in the notices',
    'hidden': 'logged alone', 'main': 'said at once', 'damaged again': 'one file kept, said once', 'launch': 'kept for the question', 'nil': 'said once, and the database shown stays',
}
for kind in ('local', 'shared'):
    expected['opened ' + kind] = 'shown'
    expected['cancelled reading ' + kind] = expected['cancelled open ' + kind] = 'the database shown stays'
failures = ['%s: %s, expected %s' % (key, results.get(key), want) for key, want in expected.items() if results.get(key) != want]
for failure in failures:
    print('FAIL:', failure)
if failures or status:
    print(errors[-2000:])
    sys.exit(1)
print('ok: what an opening on another thread met is said from the main run loop, once, and nothing replaces the database shown,\n'
      '    nor does a database whose opening was cancelled')
