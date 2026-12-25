#!/usr/bin/env python3
"""A drop on a source copies the rows it does not have, the database shown included.

A search across the local databases lists studies of databases other than the
one shown. The Sources list refused every drop on the row of the database
shown, so that such a study could not be copied there without opening its own
database first. A drop is refused only when every row dragged is already of the
source under it.

On a DICOM node, rows of local databases go to the send window at once. Those of
a shared database are downloaded first, once the drop is over.

The drop of SourceList (SourceList.swift) runs here as it is, with the grouping
of IsiXDatabase, over doubles of the databases, their sources, the drag and the
copy, which records what it was asked to copy.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
source = (ROOT / 'Horos/Sources/SourceList.swift').read_text(encoding='utf-8')


def member(start):
    at = source.index(start)
    return source[at:source.index('\n    }\n', at) + 7]


members = '\n'.join([next(line for line in source.splitlines() if line.startswith('    private var drag: '))] + [member(start) for start in (
    '    func validateDrop(', '    func acceptDrop(', '    private func rows(draggedBy', '    private func sources(draggedBy',
    '    func copy(_ images: [Any]?')])

DRIVER = r'''
import Foundation

final class DicomDatabase: NSObject {
    let name: String
    init(_ name: String) { self.name = name }
    func isLocal() -> Bool { name != "shared" }
    nonisolated(unsafe) static var all: [DicomDatabase] = []
    static func `default`() -> DicomDatabase! { all[0] }
    static func allDatabases() -> [Any]! { all }
}
class DataNodeIdentifier {
    let name: String, readOnly: Bool
    init(_ name: String, readOnly: Bool = false) { self.name = name; self.readOnly = readOnly }
    func isReadOnly() -> Bool { readOnly }
    func isEqual(to other: DataNodeIdentifier) -> Bool { name == other.name }
}
final class DicomNodeIdentifier: DataNodeIdentifier {}
/// None of the sources here leads to a Horos database; test-source-link-to-horos-database.py asks about one that does.
final class LocalDatabaseNodeIdentifier: DataNodeIdentifier { func database() -> DicomDatabase? { nil }; var location: String { name } }
enum DatabaseLocation { static func horosDataDirectory(openedAtPath path: String?) -> String? { nil } }
enum ForeignDatabaseChoice { static func confirmOpening(path: String?) -> Bool { false } }
struct DeferredCalls {
    nonisolated(unsafe) static var waiting: [() -> Void] = []
    func perform(_ name: String, after delay: TimeInterval, _ body: @escaping () -> Void) { Self.waiting.append(body) }
}

/// A row, named "database/row" on the pasteboard.
struct Row { let database: DicomDatabase, name: String }
nonisolated(unsafe) var lookups = 0
func draggedDatabaseRow(named xid: String, shown: DicomDatabase?, open: [Any]?) -> Any? {
    lookups += 1
    let parts = xid.split(separator: "/").map(String.init)
    return (open as? [DicomDatabase])?.first { $0.name == parts[0] }.map { Row(database: $0, name: parts[1]) }
}
/// The ROIs of the open viewers, written before the images of the rows are listed: they make images too.
enum ViewerROIAutosave {
    nonisolated(unsafe) static var saved: [String] = []
    static func saveNow(studiesOf rows: [Any]) { saved = rows.map { ($0 as! Row).name } }
}
enum DicomImage {
    static func dicomImages(in rows: [Any]) -> NSMutableArray {
        guard ViewerROIAutosave.saved == rows.map({ ($0 as! Row).name }) else { return [] }
        ViewerROIAutosave.saved = []
        return NSMutableArray(array: rows)
    }
}
enum FederatedStudySearch { static func database(of row: Any?, shown: DicomDatabase?) -> DicomDatabase? { (row as? Row)?.database } }

final class NSTableView {
    enum DropOperation { case on, above }
    var dropRow: Int?
    func setDropRow(_ row: Int, dropOperation: DropOperation) { dropRow = row }
}
enum NSDragOperation { case copy, none }
extension NSDragOperation: ExpressibleByArrayLiteral { init(arrayLiteral: Never...) { self = .none } }
struct NSDraggingInfo { let draggingPasteboard: [String], draggingSequenceNumber: Int }

protocol PreferenceStore {}
struct Preferences: PreferenceStore {}
final class BrowserController {
    var database: DicomDatabase?
    static func databaseObjectXIDs(on pasteboard: [String]) -> [Any]? { pasteboard }
}
enum SourceCopyJob {
    nonisolated(unsafe) static var copied: [String] = []
    static func initiate(images: [Any], of database: DicomDatabase, to destination: DataNodeIdentifier, from browser: BrowserController,
                         preferences: any PreferenceStore) -> Bool {
        copied.append("\(images.map { ($0 as! Row).name }.joined(separator: "+")) of \(database.name) to \(destination.name)")
        return true
    }
}

final class SourceList {
    let browser: BrowserController?
    let preferences: any PreferenceStore = Preferences(), deferred = DeferredCalls()
    let listed = [LocalDatabaseNodeIdentifier("default"), LocalDatabaseNodeIdentifier("chest"), DicomNodeIdentifier("node"), DataNodeIdentifier("disc", readOnly: true)]
    init(_ browser: BrowserController) { self.browser = browser }
    var count: Int { listed.count }
    func source(atRow row: Int) -> DataNodeIdentifier? { listed.indices.contains(row) ? listed[row] : nil }
    func source(for database: DicomDatabase?) -> DataNodeIdentifier? { (listed + [DataNodeIdentifier("shared")]).first { $0.name == database?.name } }
    func row(for database: DicomDatabase?) -> Int { listed.firstIndex { $0.name == database?.name } ?? -1 }

MEMBERS
}

let home = DicomDatabase("default"), chest = DicomDatabase("chest")
let shared = DicomDatabase("shared")
DicomDatabase.all = [home, chest, shared]
let browser = BrowserController(), list = SourceList(browser)
var drags = 0, failed = false

/// Where the drop is offered and what it copies, "refused" when it is not taken.
func drop(_ rows: [String], on row: Int, shown: DicomDatabase) -> String {
    browser.database = shown
    drags += 1
    let info = NSDraggingInfo(draggingPasteboard: rows, draggingSequenceNumber: drags), table = NSTableView()
    guard list.validateDrop(info, on: table, proposedRow: row, operation: .on) == .copy, let target = table.dropRow else { return "refused" }
    SourceCopyJob.copied = []
    guard list.acceptDrop(info, row: target) else { return "offered, and nothing copied" }
    guard !DeferredCalls.waiting.isEmpty else { return SourceCopyJob.copied.joined(separator: ", ") }
    let during = SourceCopyJob.copied.count
    DeferredCalls.waiting.forEach { $0() }
    DeferredCalls.waiting = []
    return "\(during) at the drop, then " + SourceCopyJob.copied.joined(separator: ", ")
}
func check(_ what: String, _ got: String, _ expected: String) {
    if got != expected { print("FAIL: \(what): \(got), not \(expected)"); failed = true }
}
check("a study of another database on the one shown", drop(["chest/a"], on: 0, shown: home), "a of chest to default")
check("a study of the database shown on itself", drop(["default/b"], on: 0, shown: home), "refused")
check("studies of both on the one shown", drop(["default/b", "chest/a", "default/c", "chest/d"], on: 0, shown: home), "a+d of chest to default")
check("a study of the database shown on another", drop(["default/b"], on: 1, shown: home), "b of default to chest")
check("a study of another database on its own", drop(["chest/a"], on: 1, shown: home), "refused")
check("a study under the last source", drop(["chest/a"], on: 4, shown: chest), "a of chest to default")
check("a study under the last source, the default database shown", drop(["chest/a"], on: 4, shown: home), "refused")
check("a study on a disc", drop(["default/b"], on: 3, shown: home), "refused")
check("studies of both on a node", drop(["default/b", "chest/a"], on: 2, shown: home), "b+a of default to node")
check("a study of a shared database on a node", drop(["shared/a"], on: 2, shown: shared), "0 at the drop, then a of shared to node")
check("a study of a shared database on a local one", drop(["shared/a"], on: 0, shown: shared), "a of shared to default")
check("a row of no open database", drop(["closed/a"], on: 0, shown: home), "refused")

// The table asks at every movement of the mouse: the rows are looked up once for a drag.
browser.database = home
lookups = 0
let moving = NSDraggingInfo(draggingPasteboard: ["chest/a", "default/b"], draggingSequenceNumber: 100)
for row in [0, 1, 0, 1] { _ = list.validateDrop(moving, on: NSTableView(), proposedRow: row, operation: .on) }
check("the rows looked up in a drag of two", String(lookups), "2")
exit(failed ? 1 : 0)
'''

with tempfile.TemporaryDirectory(prefix='horos-source-drop-') as folder:
    folder = Path(folder)
    # The grouping is compiled with the probe, whose import of its module is not needed then.
    (folder / 'main.swift').write_text(DRIVER.replace('MEMBERS', members), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', str(ROOT / 'Modules/IsiXDatabase/Sources/FederatedListOrigins.swift'), str(folder / 'main.swift'),
                            '-suppress-warnings', '-o', str(folder / 'probe')], capture_output=True, text=True, timeout=300)
    if built.returncode:
        sys.exit('the probe did not compile:\n' + built.stderr[-4000:])
    ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
if ran.returncode:
    print(ran.stdout + ran.stderr)
    sys.exit(1)
print('ok: a drop on a source copies the rows of the other databases, on the database shown too, and is refused when it has them all')
