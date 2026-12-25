#!/usr/bin/env python3
"""A local database that leaves the Sources list takes its federated-search box with it.

The cell of a local database adds the box to the table as it draws, and nothing
took it away: the box stayed over the DICOM node, the empty space or the other
local database that came to that row, whose inclusion a click on it changed.

The members of SourceList that make, remove and answer the boxes run here as
they are, with the application's PrettyCell in a table drawn off screen, over
doubles of the sources and of the preferences.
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


members = '\n'.join(member(start) for start in (
    '    func remove(_ source: DataNodeIdentifier)', '    private func removeBoxesOfUnlistedDatabases()',
    '    func willDisplay(_ cell: PrettyCell', '    @objc(toggleFederatedSearch:)'))

DRIVER = r'''
import AppKit

class DataNodeIdentifier: NSObject {
    let name: String
    init(_ name: String) { self.name = name }
    var location: String! { name }
    override var description: String { name }
    func willDisplay(_ cell: PrettyCell!) {}
}
class LocalDatabaseNodeIdentifier: DataNodeIdentifier {}
final class DefaultLocalDatabaseNodeIdentifier: LocalDatabaseNodeIdentifier { @MainActor static func identifier() -> DefaultLocalDatabaseNodeIdentifier! { home } }
final class MountedDatabaseNodeIdentifier: LocalDatabaseNodeIdentifier {}
struct Annotations { func ended(_ volume: MountedDatabaseNodeIdentifier) {} }

let home = DefaultLocalDatabaseNodeIdentifier("default")
/// The local databases a search asks, by their folder.
var included: Set<String> = []
@MainActor enum FederatedSearch {
    static var isDefaultDatabaseIncluded = false
    static func isPath(_ path: String?, includedIn stored: [String]?, defaultPath: String?, defaultIncluded: Bool) -> Bool {
        path == defaultPath ? defaultIncluded : stored!.contains(path!)
    }
    static func updatingLocalDatabasePaths(_ stored: [String]?, path: String?, included: Bool) -> [String] {
        included ? stored! + [path!] : stored!.filter { $0 != path }
    }
}
enum DatabasePreferences { enum localDatabaseSources { static let name = "localDatabasePaths" } }
@MainActor struct Preferences { func set(_ paths: [String], forKey: String) { included = Set(paths) } }
final class BrowserController { var searchString: String? { get { nil } set {} }; func fontSize(_ name: String) -> CGFloat { 12 } }

@MainActor final class SourceList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var browser: BrowserController? = BrowserController()
    let preferences = Preferences(), discAnnotations = Annotations()
    let arrayController: NSArrayController? = NSArrayController()
    var content: [Any] { arrayController?.content as? [Any] ?? [] }
    private var federatedCheckboxes: [String: NSButton] = [:]
    func keepForAMinute(_ source: DataNodeIdentifier) {}
    func storedLocalDatabases() -> [String]? { Array(included) }
    func source(atRow row: Int) -> DataNodeIdentifier? { content.indices.contains(row) ? content[row] as? DataNodeIdentifier : nil }
    func numberOfRows(in tableView: NSTableView) -> Int { content.count }
    func tableView(_ tableView: NSTableView, objectValueFor column: NSTableColumn?, row: Int) -> Any? { nil }
    func tableView(_ tableView: NSTableView, willDisplayCell cell: Any, for column: NSTableColumn?, row: Int) { willDisplay(cell as! PrettyCell, atRow: row) }

MEMBERS
}

@MainActor func run() {
    _ = NSApplication.shared
    var failed = false
    /// The list with `sources`, each drawn once in turn as it is added, before those listed after it.
    func table(_ sources: [DataNodeIdentifier], addedLast: DataNodeIdentifier? = nil) -> (SourceList, NSTableView, () -> [String]) {
        let list = SourceList(), table = NSTableView(frame: NSMakeRect(0, 0, 300, 200))
        let column = NSTableColumn(identifier: .init("Source"))
        column.width = 280
        column.dataCell = PrettyCell()
        table.addTableColumn(column)
        (table.dataSource, table.delegate) = (list, list)
        let window = NSWindow(contentRect: table.frame, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView!.addSubview(table)
        func draw() {
            table.reloadData()
            table.cacheDisplay(in: table.bounds, to: table.bitmapImageRepForCachingDisplay(in: table.bounds)!)
        }
        list.arrayController!.content = NSMutableArray(array: sources.filter { $0 !== addedLast })
        draw()
        if addedLast != nil { list.arrayController!.content = NSMutableArray(array: sources); draw() }
        /// Each box of the table: the row it is over, and its mark.
        return (list, table, {
            _ = window
            draw()
            return table.subviews.compactMap { $0 as? NSButton }.map { "\(table.row(at: NSMakePoint(5, $0.frame.midY)))\($0.state == .on ? "+" : "-")" }.sorted()
        })
    }
    func check(_ what: String, _ got: [String], _ expected: [String]) {
        if got != expected { print("FAIL: \(what): \(got), not \(expected)"); failed = true }
    }
    let a = LocalDatabaseNodeIdentifier("A"), b = LocalDatabaseNodeIdentifier("B"), node = DataNodeIdentifier("node")

    included = ["A"]
    var (list, drawn, boxes) = table([home, a, node])
    check("the boxes of two local databases", boxes(), ["0-", "1+"])
    list.remove(a)
    check("the last local database removed", boxes(), ["0-"])

    // The box of A was made after the one of B, and so is over it.
    included = ["A"]
    (list, drawn, boxes) = table([home, a, b, node], addedLast: a)
    check("the boxes of three local databases", boxes(), ["0-", "1+", "2-"])
    list.remove(a)
    check("the database above another removed", boxes(), ["0-", "1-"])
    drawn.subviews.compactMap { $0 as? NSButton }.max { $0.frame.minY < $1.frame.minY }?.performClick(nil)
    check("the databases of a search after a click on the box of B", included.sorted(), ["A", "B"])
    check("the boxes after the click", boxes(), ["0-", "1+"])
    list.remove(node)
    check("a DICOM node removed", boxes(), ["0-", "1+"])
    exit(failed ? 1 : 0)
}
run()
'''

with tempfile.TemporaryDirectory(prefix='horos-federated-boxes-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(DRIVER.replace('MEMBERS', members), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', str(ROOT / 'Horos/Sources/PrettyCell.swift'), str(folder / 'main.swift'),
                            '-swift-version', '6', '-suppress-warnings', '-o', str(folder / 'probe')], capture_output=True, text=True, timeout=300)
    if built.returncode:
        sys.exit('the probe did not compile:\n' + built.stderr[-4000:])
    ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
if ran.returncode:
    print(ran.stdout + ran.stderr[-1500:])
    sys.exit(1)
print('ok: each local database of the Sources list has one box, over its own row, and one that is removed takes it along')
