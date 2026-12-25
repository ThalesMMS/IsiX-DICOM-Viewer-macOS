#!/usr/bin/env python3
"""Opening the context menu of the query results changes nothing.

AppKit validates the commands of a menu each time it opens. The validation of
"Delete the local images" turned the database window to the local database,
which closes every viewer when that window shows a CD or another computer's,
and out of the album, the search, the modality and the time interval chosen
there, whatever was then chosen in the menu, nothing included.

Runs the real validateMenuItem(_:) and deleteSelection(_:) of
QueryController.swift over a real outline and a database window that records
what is asked of it:
- the validation asks nothing of the database window, whichever database it
  shows, and reads the local database once;
- the command is enabled when one of the rows selected has images there, not
  for a study that is not there, is there without images or under another
  patient, nor when only the database shown has it; the other commands always;
- the deletion does turn the window to the local database, and forgets the
  index of the studies of the database it showed.

`<git revision>` as an optional argument reads the source of that revision,
the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
path = 'Horos/Sources/QueryController.swift'
if len(sys.argv) > 1:
    source = subprocess.run(['git', '-C', str(root), 'show', f'{sys.argv[1]}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')
else:
    source = (root / path).read_text(encoding='utf-8')


def function(signature):
    """The function that starts with `signature`, to its closing brace."""
    start = source.find(signature)
    end = source.find('\n    }\n', start)
    if start < 0 or end < 0:
        sys.exit(f'FAIL: QueryController: {signature!r} is gone')
    return source[start:end + len('\n    }\n')]


if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc) and AppKit', file=sys.stderr)
    sys.exit(SKIPPED)

DRIVER = r'''
import AppKit

final class DicomDatabase {
    /// The files of each study, by its UID and its patient.
    let files: [String: [String: Int]]
    init(_ files: [String: [String: Int]]) { self.files = files }
    nonisolated(unsafe) static let local = DicomDatabase(["here": ["Doe": 3], "empty": ["Doe": 0], "other": ["Roe": 3]])
    static func activeLocal() -> DicomDatabase! { local }
}
class DicomStudy: NSObject {}

@MainActor final class Deletion { func deleteStudies(_ studies: [DicomStudy]) {} }

/// The database window: what is asked of it.
@MainActor final class Browser {
    var asked: [String] = []
    let deletion = Deletion()
    var database: DicomDatabase? { didSet { asked.append("database") } }
    init(_ database: DicomDatabase) { self.database = database }
    func showEntireDatabase() { asked.append("showEntireDatabase") }
}

class DCMTKQueryNode: NSObject {
    let inventoryStudyUID: String?, answeredPatient: String?
    init(_ uid: String, _ patient: String = "Doe") { inventoryStudyUID = uid; answeredPatient = patient }
}
final class DCMTKStudyQueryNode: DCMTKQueryNode {}

/// The reader of the local side of the results, over the numbers above.
struct RowState { let fileCount: Int }
struct Snapshot {
    let database: DicomDatabase
    func state(ofStudy uid: String?, for patient: String?) -> RowState? {
        database.files[uid ?? ""]?[patient ?? ""].map(RowState.init)
    }
}
enum HorosLocalQueryReader {
    nonisolated(unsafe) static var reads = 0
    static func snapshot(ofStudyInstanceUIDs uids: [String], in database: DicomDatabase) throws -> Snapshot {
        reads += 1
        return Snapshot(database: database)
    }
}
enum LocalStudyIndex {
    nonisolated(unsafe) static var forgotten = 0
    static func set(_ index: [String: Any]?) { forgotten += index == nil ? 1 : 0 }
}
enum HorosObjCException { static func perform(_ body: () -> Void) throws { body() } }
@MainActor enum HorosAlertPanel {
    @discardableResult static func runInformational(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { 1 }
}

@MainActor final class QueryController: NSObject, NSOutlineViewDataSource {
    struct Graph { let currentBrowser: Browser? }
    let processGraph: Graph
    let outlineView = NSOutlineView()
    let results = [DCMTKStudyQueryNode("here"), DCMTKStudyQueryNode("empty"), DCMTKStudyQueryNode("other"), DCMTKStudyQueryNode("on the CD")]

    init(_ browser: Browser) {
        processGraph = Graph(currentBrowser: browser)
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.allowsMultipleSelection = true
        outlineView.dataSource = self
        outlineView.reloadData()
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? results.count : 0 }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { results[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
    func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any? { nil }
    /// As the window finds a study of a row, in the database the browser shows.
    func localStudy(_ item: Any?, context: Any?) -> [Any]? {
        guard let uid = (item as? DCMTKQueryNode)?.inventoryStudyUID, processGraph.currentBrowser?.database?.files[uid] != nil else { return [] }
        return [DicomStudy()]
    }
    static func log(_ error: Error, _ function: String) { print("error:", error) }
    @objc func retrieve(_ sender: Any?) {}

    //QUERY
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    var failures = 0
    func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL: " + what); failures += 1 } }

    let cd = DicomDatabase(["on the CD": ["Doe": 9]])
    let delete = NSMenuItem(title: "Delete", action: #selector(QueryController.deleteSelection(_:)), keyEquivalent: "")
    let retrieve = NSMenuItem(title: "Retrieve", action: #selector(QueryController.retrieve(_:)), keyEquivalent: "")
    for (name, shown) in [("the local database", DicomDatabase.local), ("a CD", cd)] {
        let browser = Browser(shown)
        let window = QueryController(browser)
        for (rows, enabled) in [([], false), ([0], true), ([1], false), ([2], false), ([3], false), ([1, 2, 3], false), ([0, 3], true)] as [(IndexSet, Bool)] {
            window.outlineView.selectRowIndexes(rows, byExtendingSelection: false)
            HorosLocalQueryReader.reads = 0
            check(window.validateMenuItem(retrieve) && HorosLocalQueryReader.reads == 0, "a retrieve is refused, or read the database")
            check(window.validateMenuItem(delete) == enabled, "\(name) shown, rows \(Array(rows)): the deletion is \(enabled ? "off" : "on")")
            check(HorosLocalQueryReader.reads <= 1, "\(HorosLocalQueryReader.reads) reads of the local database")
        }
        check(browser.asked.isEmpty && browser.database === shown, "\(name) shown: opening the menu asked the database window for \(browser.asked)")

        window.outlineView.selectRowIndexes([0], byExtendingSelection: false)
        LocalStudyIndex.forgotten = 0
        browser.asked = []
        window.deleteSelection(delete)
        check(browser.database === DicomDatabase.local && browser.asked.last == "showEntireDatabase", "\(name) shown: the deletion did not turn to the local database")
        check(LocalStudyIndex.forgotten == (shown === cd ? 1 : 0), "\(name) shown: the index of the studies was forgotten \(LocalStudyIndex.forgotten) times")
    }
    if failures > 0 { exit(1) }
    print("PASS: opening the context menu leaves the database window as it is, and the deletion is offered for what is in the local database")
}
'''

with tempfile.TemporaryDirectory(prefix='horos-query-menu-validation-') as tmp:
    work = Path(tmp)
    (work / 'main.swift').write_text(DRIVER.replace(
        '//QUERY', function('public func validateMenuItem(_ item: NSMenuItem)') + '\n    @objc ' + function('func deleteSelection(_ sender: Any?)')))
    built = subprocess.run(['xcrun', 'swiftc', str(work / 'main.swift'), '-o', str(work / 'driver')], capture_output=True, text=True)
    if built.returncode:
        print(built.stderr[-4000:])
        print('FAIL: the driver does not compile')
        sys.exit(1)
    done = subprocess.run([str(work / 'driver')], capture_output=True, text=True, timeout=120)
    sys.stdout.write(done.stdout + done.stderr[-2000:])
    sys.exit(done.returncode)
