#!/usr/bin/env python3
"""A link to a Horos database in the Sources list is not opened before the user agrees.

A link under another name to a `Horos Data` folder, included in the local
databases, was opened as it was, and opening converts the index: Horos may then
no longer open it. The question every other way of opening one asks was missing.

Copying studies to such a link opened it too, and so did a federated search that
includes it. The copy asks the same question once the drop is over, once for all
the databases the studies come from, and copies nothing unless the answer opens
the database. The search asks nothing: it leaves the database out and says so.

show(source:) and openListed(path:name:) of DatabaseOpener, copy(_:to:) of
SourceList and the search of FederatedStudySearch are compiled as they are, with
the real DatabaseLocation.swift and FederatedSearch.swift, over real folders and
links. The doubles of an opening write in the index, as an opening does.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import isix_modules  # noqa: E402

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
copy = member(read('SourceList.swift'), 'func copy(_ images: [Any]?, to destination: DataNodeIdentifier?)')
federated = read('FederatedStudySearch.swift')
search = federated[federated.index('struct FederatedStudySearch: Sendable {'):federated.index('    /// Whether `study` is one of the studies assigned to `user`')]
for name in ('WebPortalConnection.swift', 'WebPortalConnection+Data.swift'):
    portal = indicator.swift_code(read(name))
    if 'FederatedStudySearch(source: .process).includedPaths()' not in portal or 'FederatedSearch.includedPaths(' in portal or 'FederatedSearch.isPath(' in portal:
        sys.exit('FAIL: the web portal opens the sources of a search without FederatedStudySearch (%s)' % name)
if 'leftOutSourceNames(besides: databasePath)' not in member(read('BrowserController+Plugins.swift'), 'private func searchDescription('):
    sys.exit('FAIL: the description of a search does not name the databases it leaves out')
DRIVER = r'''
import Foundation
import IsiXDatabase
import IsiXPreferences

/// Opening a database at a path writes in its index.
final class DicomDatabase: @unchecked Sendable {
    let baseDirPath: String?
    var assignedName: String?, name: String?
    init(shown path: String?) { baseDirPath = path }
    init?(atPath path: String?) {
        baseDirPath = DatabaseLocation.baseDirectory(forPath: path)
        try! Data("converted".utf8).write(to: URL(fileURLWithPath: baseDirPath! + "/Database.sql"))
    }
    func isLocal() -> Bool { true }
    func privateQueueIndependentDatabase() -> Any? { self }
    func studyEntity() -> String { "Study" }
    func objects(forEntity entity: String?, predicate: NSPredicate) -> [Any]? { [DicomStudy(patientUID: baseDirPath, studyInstanceUID: "1.2")] }
    static func predicate(forSmartAlbumFilter filter: String?) -> NSPredicate? { nil }
}
struct DicomStudy { var patientUID: String?, studyInstanceUID: String? }
struct WebPortalUser { var studyPredicate: String? }
enum WebPortalConnection { static func threadFederatedDatabase(atPath path: String?) -> DicomDatabase? { nil } }
enum DatabaseHold { static func isInUseElsewhere(_ path: String?) -> Bool { false } }
enum BrowserObjC { static func log(_ raised: NSException, stack: Bool, _ place: String) {} }
struct ProcessGraph: Sendable { let defaultDatabase: DicomDatabase? }
struct PreferencesSource: Sendable {
    nonisolated(unsafe) static var process = PreferencesSource(processGraph: ProcessGraph(defaultDatabase: nil))
    let processGraph: ProcessGraph
    var preferences: UserDefaults { .standard }
}
/// The studies dropped, each of the database at its first component.
struct Row { let database: DicomDatabase }
@MainActor enum SourceCopyJob {
    static var copied = 0
    static func initiate(images: [Any], of database: DicomDatabase, to destination: DataNodeIdentifier, from browser: Browser, preferences: any PreferenceStore) -> Bool {
        copied += images.count
        _ = DicomDatabase(atPath: destination.location)
        return true
    }
}
class DataNodeIdentifier {
    let location: String
    init(_ location: String) { self.location = location }
    var description: String { "the source" }
    var port: Int { 0 }
    func isEqual(to other: DataNodeIdentifier?) -> Bool { self === other }
    func database() -> DicomDatabase? { nil }
}
class LocalDatabaseNodeIdentifier: DataNodeIdentifier {}
/// A mounted disc the App Sandbox keeps from the application.
final class MountedDatabaseNodeIdentifier: LocalDatabaseNodeIdentifier { let awaitsAccess = true }
final class DicomNodeIdentifier: DataNodeIdentifier {}
final class RemoteDatabaseNodeIdentifier: DataNodeIdentifier {
    static func location(_ location: String, port: Int, toAddress: inout NSString?, port outPort: inout Int) -> Bool { false }
}
final class UnavaliableDataNodeException: NSException, @unchecked Sendable {}
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }

@MainActor final class SourceList {
    var selected = 0
    func selectShownDatabase() { selected += 1 }
    var accessAsked = 0
    func askForAccess(to volume: MountedDatabaseNodeIdentifier) { accessAsked += 1 }
    func source(for database: DicomDatabase?) -> DataNodeIdentifier? { nil }
    let deferred = Deferred(), preferences: any PreferenceStore = UserDefaults.standard
    weak var browser: Browser?

    COPY
}
@MainActor final class Browser {
    let sourceList = SourceList()
    var database: DicomDatabase?
    func horos_beginSourcesAlertSheet(withTitle: String, message: String?) {}
}
/// What waits for the end of the click, or of the drop.
@MainActor final class Deferred {
    var waiting: [() -> Void] = []
    func perform(_ name: String, after: TimeInterval, _ body: @escaping () -> Void) { waiting.append(body) }
    func run() { let bodies = waiting; waiting = []; bodies.forEach { $0() } }
}
/// The question, answered as the test says; Open Anyway adopts, as the real one does.
@MainActor enum ForeignDatabaseChoice {
    static var asked = 0, opens = false
    static func confirmOpening(path: String?) -> Bool {
        asked += 1
        if opens { Preferred.adopted = [DatabaseLocation.horosDataDirectory(forChosenPath: path)!] }
        return opens
    }
}
@MainActor enum Preferred { static var adopted: [String] = [] {
    didSet { UserDefaults.standard.register(defaults: [DatabasePreferences.adoptedHorosDirectories.name: adopted]) }
} }
SEARCH
    private static func isAssigned(_ study: DicomStudy, to user: WebPortalUser?) -> Bool { false }
    static func database(of row: Any?, shown: DicomDatabase?) -> DicomDatabase? { (row as? Row)?.database }
}
@MainActor final class DatabaseOpener {
    let browser = Browser(), deferred = Deferred()
    var opened: [String] = []
    func openLocal(path: String?, name: String?) {
        opened.append(path!)
        try! Data("converted".utf8).write(to: URL(fileURLWithPath: DatabaseLocation.baseDirectory(forPath: path)! + "/Database.sql"))
    }
    func openRemote(address: String, port: Int, name: String?) {}
    func showWithProgress(_ database: DicomDatabase?) {}

    SHOW

    LISTED
}

MainActor.assumeIsolated {
    let root = CommandLine.arguments[1]
    func folder(_ name: String) -> String {
        try! FileManager.default.createDirectory(atPath: root + "/" + name, withIntermediateDirectories: true)
        try! Data("index".utf8).write(to: URL(fileURLWithPath: root + "/" + name + "/Database.sql"))
        return root + "/" + name
    }
    let horos = folder("Theirs/Horos Data"), link = root + "/Archive"
    try! FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: horos)
    let own = folder("Mine/IsiX Data")
    var index: String { try! String(contentsOfFile: horos + "/Database.sql", encoding: .utf8) }
    /// One click: asked, opened, whether the row of the database shown was selected again.
    @MainActor func click(_ path: String) -> String {
        let opener = DatabaseOpener()
        ForeignDatabaseChoice.asked = 0
        opener.show(source: LocalDatabaseNodeIdentifier(path))
        if ForeignDatabaseChoice.asked != 0 { return "asked inside the click" }
        opener.deferred.run()
        return "\(ForeignDatabaseChoice.asked) \(opener.opened.count) \(opener.browser.sourceList.selected)"
    }
    func check(_ what: String, _ got: String, _ want: String) { if got != want { print("\(what): \(got), expected \(want)") } }

    check("a link, refused", click(link) + " " + index, "1 0 1 index")
    check("the folder itself, refused", click(horos) + " " + index, "1 0 1 index")
    check("a database of this application", click(own), "0 1 0")
    // A disc the App Sandbox keeps asks for its access again, once the click is over.
    let opener = DatabaseOpener()
    opener.show(source: MountedDatabaseNodeIdentifier("/Volumes/CD"))
    let during = opener.browser.sourceList.accessAsked
    opener.deferred.run()
    check("a disc that was not read", "\(during) \(opener.browser.sourceList.accessAsked) \(opener.opened.count) \(opener.browser.sourceList.selected)", "0 1 0 1")
    ForeignDatabaseChoice.opens = true
    check("a link, opened anyway", click(link) + " " + index, "1 1 0 converted")
    check("a link to an adopted database", click(link), "0 1 0")
    // --- a copy to it, of studies of two databases ---
    Preferred.adopted = []
    func restore() { try! Data("index".utf8).write(to: URL(fileURLWithPath: horos + "/Database.sql")) }
    restore()
    let mine = DicomDatabase(shown: own), chest = DicomDatabase(shown: root + "/Chest")
    /// One drop: asked, images copied, what was answered to the drag.
    @MainActor func drop(_ path: String, _ rows: [Any]) -> String {
        let browser = Browser(), list = browser.sourceList
        (list.browser, ForeignDatabaseChoice.asked, SourceCopyJob.copied) = (browser, 0, 0)
        let taken = list.copy(rows, to: LocalDatabaseNodeIdentifier(path))
        if ForeignDatabaseChoice.asked != 0 { return "asked inside the drop" }
        list.deferred.run()
        return "\(ForeignDatabaseChoice.asked) \(SourceCopyJob.copied) \(taken)"
    }
    let rows: [Any] = [Row(database: mine), Row(database: chest), Row(database: mine)]
    ForeignDatabaseChoice.opens = false
    check("studies on a link, refused", drop(link, rows) + " " + index, "1 0 true index")
    check("nothing on a link", drop(link, []) + " " + index, "0 0 false index")
    check("studies on a database of this application", drop(own, rows), "0 3 true")

    // --- a search across the databases ---
    let theirs = folder("Section/IsiX Data")
    UserDefaults.standard.register(defaults: [DatabasePreferences.localDatabaseSources.name: [
        ["Path": link, "Description": "Archive", "FederatedSearch": true], ["Path": theirs, "Description": "Section", "FederatedSearch": true],
        ["Path": root + "/Beside", "Description": "Not chosen"]]])
    PreferencesSource.process = PreferencesSource(processGraph: ProcessGraph(defaultDatabase: mine))
    /// The names asked, those left out, and how many databases gave a study.
    func searched() -> String {
        let search = FederatedStudySearch(source: .process)
        let found = search.found(matching: NSPredicate(value: true), excludingDatabasePath: own, user: nil)
        return "\(search.includedSourceNames(besides: own)) \(search.leftOutSourceNames(besides: own)) \(found.studies.count) \(search.includedPaths().count)"
    }
    check("a search that includes the link", searched() + " " + index, "[\"Section\"] [\"Archive\"] 1 2 index")

    ForeignDatabaseChoice.opens = true
    check("studies on a link, opened anyway", drop(link, rows) + " " + index, "1 3 true converted")
    check("studies on a link to an adopted database", drop(link, rows), "0 3 true")
    check("a search that includes an adopted database", searched(), "[\"Archive\", \"Section\"] [] 2 3")

    // The folder that only holds the Horos database opens one of this application beside it.
    Preferred.adopted = []
    let holder = folder("Beside/Horos Data")
    let beside = URL(fileURLWithPath: holder).deletingLastPathComponent().path
    check("a folder holding one", DatabaseLocation.horosDataDirectory(openedAtPath: beside) ?? "not asked", "not asked")
}
'''.replace('SHOW', member(opener, 'func show(source: DataNodeIdentifier?)')).replace('LISTED', member(opener, 'private func openListed(')).replace('COPY', copy).replace('SEARCH', search)

with tempfile.TemporaryDirectory(prefix='horos-source-link-') as folder:
    folder = Path(folder).resolve()
    (folder / 'main.swift').write_text(DRIVER)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', *isix_modules.module_flags('IsiXPreferences', folder / 'modules'),
                            *isix_modules.module_flags('IsiXDatabase', folder / 'modules'),
                            *isix_modules.module_flags('IsiXStorage', folder / 'modules'), str(ROOT / 'Horos/Sources/DatabaseLocation.swift'),
                            str(ROOT / 'Horos/Sources/FederatedSearch.swift'), str(folder / 'main.swift'),
                            '-suppress-warnings', '-o', str(folder / 'probe')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('the probe did not compile:\n' + built.stderr[-4000:])
    (folder / 'data').mkdir()
    run = subprocess.run([str(folder / 'probe'), str(folder / 'data')], capture_output=True, text=True, timeout=60)
if run.returncode or run.stdout:
    sys.exit('FAIL: %s%s' % (run.stdout, run.stderr[-2000:]))
print('ok: a listed link to a Horos database not adopted is asked about when it is chosen or copied to and left out of a search, '
      'refusing leaves its index alone, and an adopted one opens directly')
