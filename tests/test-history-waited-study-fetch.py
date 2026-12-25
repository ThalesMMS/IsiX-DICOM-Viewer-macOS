#!/usr/bin/env python3
"""The study retrieved from the patient's history is found once it arrives.

When a study of the history is retrieved to be selected or opened, the browser
waits for it: every second PatientHistoryList.selectWaitedStudy fetches the
local Study whose studyInstanceUID is the waited query node's, then selects and
opens it. The query node answers its UID through a method,
`@objc func studyInstanceUID() -> String!`; a predicate built from the method
itself, rather than from what it returns, never matches, and the study arrives
but is never selected nor opened.

This compiles the fetch as selectWaitedStudy builds it (its entity and its
predicate line, pasted as they are) with the app's own `comparison` helper,
over a stand-in query node with the real node's accessor, and runs it on
SQLite and in-memory stores holding the waited study among others.

A node that corrected the patient in its index may still send the files of the
former one: the study is then here under another patient alone. The whole
member is compiled with stand-ins of the browser and run once a second of a
clock of its own: it neither selects nor opens that study, tells once whose it
came as when the retrieve ends, and forgets it. The study is waited for as long
as its retrieve lasts, in a queue or from a slow archive, and ten seconds more
(IsiXDatabase's RetrievedStudyWait, compiled as it is). One whose retrieve fails
and brings nothing is not waited for any longer, and one whose retrieve ends
well and brings nothing is told, but not when the person cancelled it or the
database shown does not receive it. Another study chosen in the list or in the
viewer it was asked for in, that viewer closed, or another database shown, and
it no longer opens; the study of a viewer beside that one, which the list
selects as the person works there, is no such choice.
An earlier retrieve may have told whose it came as: the study asked for again
from the history is told again.

The same timer searches again, every three minutes, the history and what is in
the search field. A search that found nothing leaves no row selected, and was
made again every second, in the list and on the nodes: PatientHistoryList's
refreshIfNeeded runs here for ten minutes of the clock, with and without a row.

An optional argument is the PatientHistoryList.swift to read instead of the
checkout's, so the same check can be run against another revision.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
history = Path(sys.argv[1]) if len(sys.argv) > 1 else root / 'Horos/Sources/PatientHistoryList.swift'
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def member(source, signature):
    """The member that starts with `signature`, through its closing brace."""
    start = source.index(signature)
    depth, index = 0, source.index('{', start)
    while True:
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
        index += 1


source = history.read_text(encoding='utf-8')
rules = (root / 'Modules/IsiXDatabase/Sources/StudyListRowRules.swift').read_text(encoding='utf-8')
wait = (root / 'Modules/IsiXDatabase/Sources/RetrievedStudyWait.swift').read_text(encoding='utf-8')
waiting = member(source, 'private func selectWaitedStudy()')
retrieving = member(source, 'func retrieve(_ study: DCMTKStudyQueryNode?, select: Bool')
binding = re.search(r'guard let (\w+) = browser\.horos_comparativeStudyWaited else', waiting)
entity = re.search(r'let request = NSFetchRequest<NSFetchRequestResult>\(entityName: "(\w+)"\)', waiting)
predicate = re.search(r'^\s*request\.predicate = (.+)$', waiting, re.MULTILINE)
if not (binding and entity and predicate):
    print('FAIL: selectWaitedStudy no longer builds its fetch as this test reads it')
    sys.exit(1)

# The waited study is a DCMTKStudyQueryNode (BrowserController+StateAccess.swift);
# the stand-in keeps the accessor exactly as the real node declares it.
node = (root / 'Horos/Sources/DCMTKStudyQueryNode.swift').read_text(encoding='utf-8')
accessor = re.search(r'^\s*(@objc func studyInstanceUID\(\) -> String!) \{', node, re.MULTILINE)
state = (root / 'Horos/Sources/BrowserController+StateAccess.swift').read_text(encoding='utf-8')
check(re.search(r'var horos_comparativeStudyWaited: DCMTKStudyQueryNode\?', state),
      'the waited study is no longer a DCMTKStudyQueryNode; the stand-in no longer matches it')
if not accessor:
    print('FAIL: DCMTKStudyQueryNode no longer declares studyInstanceUID() as this test expects')
    sys.exit(1)

helpers = (root / 'Horos/Sources/StudyListContent.swift').read_text(encoding='utf-8')
comparison = member(helpers, 'nonisolated func comparison(')

DRIVER = r'''
import CoreData
import Foundation

final class DCMTKStudyQueryNode: NSObject {
    let uidValue: String?
    init(uid: String?) { uidValue = uid }
    @ACCESSOR@ { uidValue ?? "" }
}

@COMPARISON@

func waitedFetch(_ @BINDING@: DCMTKStudyQueryNode, in context: NSManagedObjectContext) -> String {
    let request = NSFetchRequest<NSFetchRequestResult>(entityName: "@ENTITY@")
    request.predicate = @PREDICATE@
    do {
        let found = try context.fetch(request) as! [NSManagedObject]
        return "\(found.count) " + found.map { ($0.value(forKey: "studyInstanceUID") as? String) ?? "-" }.joined(separator: ",")
    } catch {
        return "error \(error)"
    }
}

let attribute = NSAttributeDescription()
attribute.name = "studyInstanceUID"
attribute.attributeType = .stringAttributeType
attribute.isOptional = true
let study = NSEntityDescription()
study.name = "Study"
study.managedObjectClassName = "NSManagedObject"
study.properties = [attribute]
let model = NSManagedObjectModel()
model.entities = [study]

for type in [NSSQLiteStoreType, NSInMemoryStoreType] {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    let url = type == NSSQLiteStoreType ? URL(fileURLWithPath: CommandLine.arguments[1]) : nil
    _ = try! coordinator.addPersistentStore(ofType: type, configurationName: nil, at: url, options: nil)
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    for uid in ["1.2.826.0.1.3680043.2.1125.100", "1.2.826.0.1.3680043.2.1125.200", "1.2.826.0.1.3680043.2.1125.2001"] {
        let row = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        row.setValue(uid, forKey: "studyInstanceUID")
    }
    try! context.save()
    let store = type == NSSQLiteStoreType ? "sqlite" : "memory"
    print("\(store) waited: " + waitedFetch(DCMTKStudyQueryNode(uid: "1.2.826.0.1.3680043.2.1125.200"), in: context))
    print("\(store) absent: " + waitedFetch(DCMTKStudyQueryNode(uid: "1.2.826.0.1.3680043.2.1125.300"), in: context))
}
'''
driver = (DRIVER.replace('@ACCESSOR@', accessor.group(1)).replace('@COMPARISON@', comparison)
          .replace('@BINDING@', binding.group(1)).replace('@ENTITY@', entity.group(1))
          .replace('@PREDICATE@', predicate.group(1).strip()))

with tempfile.TemporaryDirectory(prefix='horos-history-waited-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(driver)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(folder / 'main.swift'),
                            '-framework', 'CoreData', '-o', str(folder / 'driver')], capture_output=True, text=True)
    if built.returncode != 0:
        print('FAIL: the fetch did not compile:\n' + built.stderr[-3000:])
        sys.exit(1)
    ran = subprocess.run([str(folder / 'driver'), str(folder / 'studies.sqlite')], capture_output=True, text=True, timeout=60)
    print(ran.stdout, end='')
    lines = dict(line.split(': ', 1) for line in ran.stdout.splitlines() if ': ' in line)
    check(ran.returncode == 0, 'the fetch driver stopped (%s): %s' % (ran.returncode, ran.stderr[-1000:]))
    for store in ('sqlite', 'memory'):
        check(lines.get(store + ' waited') == '1 1.2.826.0.1.3680043.2.1125.200',
              'on the %s store the fetch does not find the waited study alone: %s' % (store, lines.get(store + ' waited')))
        check(lines.get(store + ' absent') == '0 ',
              'on the %s store the fetch finds a study that has not arrived: %s' % (store, lines.get(store + ' absent')))

# --- a study that came under another patient ----------------------------------
WAITING = r'''
import AppKit
import CoreData

struct StudyPatientIdentity { let name: String; init(_ study: DicomStudy) { name = study.value(forKey: "name") as? String ?? "" } }
@objc(DicomStudy) final class DicomStudy: NSManagedObject {}
class DCMTKQueryNode: NSObject {
    nonisolated(unsafe) static var notices = 0
    static func postNotice(_ title: String, _ message: String) { notices += 1 }
}
@WAIT@
final class DCMTKStudyQueryNode: DCMTKQueryNode {
    func name() -> String! { "DOE^JANE" }
    func theDescription() -> String! { "CT" }
    var sendsAnothers = false, told = 0
    /// How its last retrieve ended.
    var lastRetrieveIncomplete = false
    /// An earlier retrieve told it.
    var toldEarlier = true
    func forgetStudySentAsAnothersTold() { toldEarlier = false }
    @ACCESSOR@ { "1.2" }
    func ownCopy(among copies: [DicomStudy]) -> DicomStudy? { copies.first { $0.value(forKey: "name") as? String == "own" } }
    func tellStudySentAsAnothers(copies: [StudyPatientIdentity]) -> Bool {
        guard sendsAnothers, copies.contains(where: { $0.name == "another" }) else { return false }
        if toldEarlier { toldEarlier = false } else { told += 1 }
        return true
    }
}
nonisolated(unsafe) var clock: TimeInterval = 0
enum ComparativeHistory {
    @WAITING@
    @INTERVAL@
    @DUE@
}
enum NetworkPreferences { static let searchesSmartAlbumStudiesOnDICOMNodes = "albums" }
final class DicomAlbum: NSObject { var name: String?, smartAlbum: NSNumber? }
struct DatabaseIngest { static let process = DatabaseIngest(); func requestImport() {} }
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
enum BrowserObjC { static func log(_ exception: NSException, stack: Bool, _ function: String) {} }
struct ShownStudy { let studyInstanceUID: String? }
struct Viewers { var viewers: [ViewerController]? }
final class ViewerController {
    nonisolated(unsafe) static var viewerRegistry = Viewers()
    var horos_windowWillClose = false, shown = "1.7", loaded = 0
    func currentStudy() -> ShownStudy? { ShownStudy(studyInstanceUID: shown) }
    func loadSelectedSeries(_ study: Any, rightClick: Bool) { loaded += 1 }
}
final class DicomDatabase {
    let managedObjectContext: NSManagedObjectContext?, local: Bool
    init(managedObjectContext: NSManagedObjectContext?, local: Bool = true) { (self.managedObjectContext, self.local) = (managedObjectContext, local) }
    func isLocal() -> Bool { local }
}
func rowValue(_ item: Any?, _ key: String) -> Any? { item }
final class Retrieves { var running = true, explained = false; func endWasExplained(studyInstanceUID uid: String?) -> Bool { explained }; func isRetrieving(studyInstanceUID uid: String?) -> Bool { running }; func startRetrieve(_ study: DCMTKStudyQueryNode?, showGUI: Bool) {} }
struct State { let retrieves = Retrieves() }
final class Browser {
    var horos_comparativeStudyWaited: DCMTKStudyQueryNode?
    var horos_comparativeStudyWaitedTime: TimeInterval = 0
    var horos_comparativeStudyWaitedToSelect = true, horos_comparativeStudyWaitedToOpen = true
    var horos_comparativeStudyWaitedViewer: ViewerController?
    let comparativeState = State()
    var database: DicomDatabase?
    var opened: [String] = []
    var window: NSWindow?, horos_searchField: NSSearchField?, horos_databaseOutline: NSOutlineView?
    func childrenArray(_ item: Any?) -> [Any]? { [1] }
    func selectThisStudy(_ study: Any) -> Bool { true }
    var horos_lastRefreshComparativeStudies: TimeInterval = 0, horos_lastRefreshSmartAlbumDistantStudies: TimeInterval = 0
    var horos_albumTable: NSTableView?
    var row: Any?, searched = 0
    func selectedOutlineItem() -> Any? { row }
    func studyOfRow(_ item: Any?) -> Any? { item }
    func comparativeSearchObject(_ study: Any?) -> Any? { study }
    func albumArray() -> [Any]? { nil }
    func search(forSmartAlbumDistantStudies name: String?) {}
    func computeTimeInterval() { searched += 1 }
    func databaseOpenStudy(_ study: NSManagedObject?) { opened.append(study?.value(forKey: "name") as? String ?? "?") }
}
@COMPARISON@
struct Preferences: ExpressibleByDictionaryLiteral {
    let values: [String: Bool]
    init(dictionaryLiteral elements: (String, Bool)...) { values = Dictionary(uniqueKeysWithValues: elements) }
    subscript(_ key: String) -> Bool { values[key] ?? false }
}
final class PatientHistoryList {
    let browser: Browser
    let preferences = [NetworkPreferences.searchesSmartAlbumStudiesOnDICOMNodes: false] as Preferences
    var histories = 0
    private var studyWait: RetrievedStudyWait?
    private weak var waitedDatabase: DicomDatabase?
    init(_ browser: Browser) { self.browser = browser }
    func search(_ subject: Any?) { histories += 1; browser.horos_lastRefreshComparativeStudies = clock }
@MEMBERS@
    func tick() { selectWaitedStudy() }
}

let study = NSEntityDescription()
study.name = "Study"
study.managedObjectClassName = "DicomStudy"
study.properties = ["studyInstanceUID", "name"].map {
    let attribute = NSAttributeDescription()
    attribute.name = $0; attribute.attributeType = .stringAttributeType; attribute.isOptional = true
    return attribute
}
let model = NSManagedObjectModel()
model.entities = [study]

/// A retrieve that lasts `lasting` seconds and brings a study of the patient
/// `name` at `arriving`, looked at for forty seconds; `meanwhile` at the fifth.
@MainActor func wait(_ label: String, name: String, arriving: Int, lasting: Int, sendsAnothers: Bool = false, fails: Bool = false, cancelled: Bool = false,
                     local: Bool = true, viewer: ViewerController? = nil, meanwhile: (Browser) -> Void = { _ in }) {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    let browser = Browser(), node = DCMTKStudyQueryNode(), list = PatientHistoryList(browser)
    let database = DicomDatabase(managedObjectContext: context, local: local)
    browser.database = database
    browser.row = "1.1"
    DCMTKQueryNode.notices = 0
    list.retrieve(node, select: true, open: true, showGUI: false, viewer: viewer)
    var forgotten = -1
    for second in 0..<40 {
        clock = TimeInterval(second)
        if second == 5 { meanwhile(browser) }
        if second == arriving {
            let row = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
            row.setValue("1.2", forKey: "studyInstanceUID"); row.setValue(name, forKey: "name")
            try! context.save()
        }
        if second == lasting { browser.comparativeState.retrieves.running = false; node.sendsAnothers = sendsAnothers; node.lastRetrieveIncomplete = fails; browser.comparativeState.retrieves.explained = fails || cancelled }
        list.tick()
        if forgotten < 0 && browser.horos_comparativeStudyWaited == nil { forgotten = second }
    }
    let loaded = viewer.map { ", loaded \($0.loaded)" } ?? ""
    print("\(label): opened \(browser.opened)\(loaded), told \(node.told), nothing came \(DCMTKQueryNode.notices), over at \(forgotten)")
}
/// Ten minutes of the timer, with the search field's text in force.
@MainActor func search(_ label: String, row: Any?) {
    let browser = Browser(), list = PatientHistoryList(browser)
    browser.row = row
    for second in 1000...1600 {
        clock = TimeInterval(second)
        list.refreshIfNeeded(fromTimer: true)
    }
    print("\(label): searched \(browser.searched), history \(list.histories)")
}
MainActor.assumeIsolated {
    search("empty list", row: nil)
    search("a row", row: "study")
    wait("own", name: "own", arriving: 3, lasting: 5, sendsAnothers: false)
    wait("own, late", name: "own", arriving: 12, lasting: 14, sendsAnothers: false)
    wait("another's", name: "another", arriving: 0, lasting: 4, sendsAnothers: true)
    wait("another's, long", name: "another", arriving: 2, lasting: 25, sendsAnothers: true)
    wait("another's, cancelled", name: "another", arriving: 0, lasting: 4, cancelled: true)
    wait("refused", name: "own", arriving: 6, lasting: 2, sendsAnothers: false, fails: true)
    wait("own, in part", name: "own", arriving: 1, lasting: 1, sendsAnothers: false, fails: true)
    wait("own, indexed after", name: "own", arriving: 13, lasting: 5)
    wait("nothing", name: "own", arriving: 100, lasting: 5)
    wait("nothing, cancelled", name: "own", arriving: 100, lasting: 5, cancelled: true)
    wait("nothing, in a shared database", name: "own", arriving: 100, lasting: 5, local: false)
    wait("listed meanwhile", name: "own", arriving: 15, lasting: 20) { $0.row = "1.2" }
    wait("none selected", name: "own", arriving: 15, lasting: 20) { $0.row = nil }
    wait("another selected", name: "own", arriving: 15, lasting: 20) { $0.row = "1.3" }
    wait("another database", name: "own", arriving: 15, lasting: 20) { $0.database = DicomDatabase(managedObjectContext: nil) }
    wait("viewer", name: "own", arriving: 15, lasting: 20, viewer: ViewerController())
    let closed = ViewerController(), changed = ViewerController()
    wait("viewer closed", name: "own", arriving: 15, lasting: 20, viewer: closed) { _ in closed.horos_windowWillClose = true }
    wait("viewer of another", name: "own", arriving: 15, lasting: 20, viewer: changed) { _ in changed.shown = "1.3" }
    // The list follows the viewer the person works in while the study comes for the other.
    let target = ViewerController(), beside = ViewerController()
    beside.shown = "1.8"
    ViewerController.viewerRegistry.viewers = [target, beside]
    wait("work in the viewer beside", name: "own", arriving: 15, lasting: 20, viewer: target) { $0.row = "1.8" }
    wait("the study beside selected", name: "own", arriving: 15, lasting: 20) { $0.row = "1.8" }
}
'''
EXPECTED = ['empty list: searched 4, history 0', 'a row: searched 4, history 4',
            'own: opened ["own"], told 0, nothing came 0, over at 3', 'own, late: opened ["own"], told 0, nothing came 0, over at 12',
            "another's: opened [], told 1, nothing came 0, over at 4", "another's, long: opened [], told 1, nothing came 0, over at 25",
            "another's, cancelled: opened [], told 0, nothing came 0, over at 14", 'refused: opened [], told 0, nothing came 0, over at 2',
            'own, in part: opened ["own"], told 0, nothing came 0, over at 1',
            'own, indexed after: opened ["own"], told 0, nothing came 0, over at 13',
            'nothing: opened [], told 0, nothing came 1, over at 15',
            'nothing, cancelled: opened [], told 0, nothing came 0, over at 15',
            'nothing, in a shared database: opened [], told 0, nothing came 0, over at 15',
            'listed meanwhile: opened ["own"], told 0, nothing came 0, over at 15',
            'none selected: opened ["own"], told 0, nothing came 0, over at 15',
            'another selected: opened [], told 0, nothing came 0, over at 5',
            'another database: opened [], told 0, nothing came 0, over at 5',
            'viewer: opened [], loaded 1, told 0, nothing came 0, over at 15',
            'viewer closed: opened [], loaded 0, told 0, nothing came 0, over at 5',
            'viewer of another: opened [], loaded 0, told 0, nothing came 0, over at 5',
            'work in the viewer beside: opened [], loaded 1, told 0, nothing came 0, over at 15',
            'the study beside selected: opened [], told 0, nothing came 0, over at 5']
with tempfile.TemporaryDirectory(prefix='horos-history-anothers-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(WAITING.replace('@ACCESSOR@', accessor.group(1)).replace('@COMPARISON@', comparison)
                                       .replace('@INTERVAL@', re.search(r'public static let refreshInterval.*', rules).group(0))
                                       .replace('@DUE@', member(rules, 'public static func refreshDue('))
                                       .replace('@WAITING@', member(rules, 'public static func stillWaiting('))
                                       .replace('@WAIT@', wait[wait.index('public struct RetrievedStudyWait'):])
                                       .replace('@MEMBERS@', '\n'.join([retrieving, waiting] + [member(source, signature) for signature in (
                                           'private func forgetWaitedStudy()', 'private func waitIsAbandoned()', 'private func selectedStudyUID()',
                                           'private func tellNothingArrived(', 'func refreshIfNeeded(fromTimer: Bool)')])
                                                .replace('Date.timeIntervalSinceReferenceDate', 'clock')))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(folder / 'main.swift'), '-o', str(folder / 'driver')],
                           capture_output=True, text=True)
    if built.returncode != 0:
        print('FAIL: the wait did not compile:\n' + built.stderr[-3000:])
        sys.exit(1)
    ran = subprocess.run([str(folder / 'driver')], capture_output=True, text=True, timeout=60)
    print(ran.stdout, end='')
    check(ran.stdout.splitlines() == EXPECTED, 'the wait for a study of the history does not end as expected: %s' % EXPECTED)

for failure in failures:
    print('FAIL: ' + failure)
if failures:
    sys.exit(1)
print('PASS: the waited study is fetched by its UID on SQLite and in-memory stores, and once it has arrived, however long its retrieve takes; one that '
      'came under another patient is told, not opened; the search of an empty list is made again every three minutes')
