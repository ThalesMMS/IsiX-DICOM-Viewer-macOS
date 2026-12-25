#!/usr/bin/env python3
"""The album selected stays selected when it is renamed, and its new name is used.

The albums table keeps the row selected, and the albums are sorted by name. An
album renamed kept its row until the list was next refreshed, and that row was
then another album: the list went on to show it. The browser also keeps the name
of the album selected, which only a change of row wrote: an import from a disc
into the open album looked for the former name, found no album and added the
studies to none, and the nodes asked for a smart album were not listened to.

The methods of StudyListContent.swift are compiled as they are over doubles of
the store, with a real NSTableView. `<git revision>` as an optional argument
reads the source of that revision, the negative control.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

ROOT = Path(__file__).resolve().parents[1]
PATH = 'Horos/Sources/StudyListContent.swift'
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc) and AppKit', file=sys.stderr)
    sys.exit(2)
if len(sys.argv) > 1:
    source = subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{sys.argv[1]}:{PATH}'], text=True)
else:
    source = (ROOT / PATH).read_text(encoding='utf-8')


def member(start, needed=True):
    at = source.find(start)
    if at < 0 and not needed:
        return ''
    assert at >= 0, start
    return source[at:source.index('\n    }\n', at) + 7]


DOUBLES = r'''
import AppKit

typealias NSManagedObjectID = String

final class DicomAlbum: NSObject {
    var name: String?, smartAlbum: NSNumber?, predicateString: String? = "TRUEPREDICATE", studies: NSSet?
    let id: String
    var managedObjectContext: NSObject? = NSObject()
    var isDeleted = false
    init(_ name: String, smart: Bool = false) { self.name = name; id = name; smartAlbum = NSNumber(value: smart) }
}
final class DicomDatabase {
    let managedObjectContext: NSObject? = NSObject()
    var stored: [DicomAlbum] = []
    func isLocal() -> Bool { true }
    func privateQueueIndependentDatabase() -> Any? { self }
    func addDefaultAlbums() { stored.append(DicomAlbum("1 Default")) }
}
final class Catalog {
    var fetched: [DicomAlbum]?
    func forgetAlbums() { fetched = nil }
    func forgetCounts() {}
}
/// The store: the albums sorted by name, fetched once until the catalog forgets them.
struct CoreDataAlbumStore {
    let database: DicomDatabase
    func albums(cachedIn catalog: Catalog) -> [DicomAlbum] {
        if let fetched = catalog.fetched { return fetched }
        let sorted = database.stored.sorted { $0.name!.lowercased() < $1.name!.lowercased() }
        catalog.fetched = sorted
        return sorted
    }
    func albumID(named name: String) -> NSManagedObjectID? { database.stored.last { $0.name == name }?.id }
    func addAlbum(named name: String) { database.stored.append(DicomAlbum(name)) }
    func rename(_ album: DicomAlbum, to name: String) -> Bool { album.name = name; return true }
    func saveSmartAlbum(_ album: DicomAlbum?, name: String?, predicateFormat: String?) -> DicomAlbum? { album?.name = name; return album }
    func delete(_ album: DicomAlbum, forgetting forget: () -> Void) { database.stored.removeAll { $0 === album }; forget() }
}
enum DatabaseAlbumCatalog { static func asksBeforeDeleting(isSmart: Bool, studyCount: Int) -> Bool { false } }
@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1
    static func runInformational(title: String, message: String, defaultButton: String, alternateButton: String, otherButton: String?) -> Int { 1 }
}
struct PACSOnDemandAlbumFilters {
    let preferences: Int
    func albumRenamed(from: String?, isSmart: Bool, to: String?) {}
    func albumDeleted(named: String?, isSmart: Bool) {}
}
final class SmartWindowController: NSWindowController {
    var name: String?, predicate: NSPredicate?, album: DicomAlbum?
    convenience init(database: DicomDatabase?, browserWindow: Int) {
        self.init(window: NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true))
    }
}
struct ProcessGraph { let browserWindow = 0 }
final class Kept {
    var isHeld = false
    func whileWorking(_ work: () -> Void) { isHeld = true; work(); isHeld = false }
}

@MainActor final class StudyListContent {
    unowned let browser: BrowserController
    let catalog = Catalog(), processGraph = ProcessGraph(), preferences = 0
    init(browser: BrowserController) { self.browser = browser }
    var database: DicomDatabase? { browser.database }
    var albumTable: NSTableView? { browser.horos_albumTable }
    var typed = ""
    func runAlbumNameSheet() -> Bool { browser.horos_newAlbumName?.stringValue = typed; return true }
    func refreshAlbums() {}
''' + ''.join(member(start) for start in (
    '    func albums() -> [DicomAlbum] {', '    func albumRows() -> [Any] {', '    func album(atRow row: Int) -> DicomAlbum? {',
    '    nonisolated static func currentAlbumID(', '    @discardableResult\n    func selectAlbumRow(', '    func addDefaultAlbums() {',
    '    func addAlbum() {', '    func smartAlbumSheetEnded(', '    func editAlbum(atRow', '    func remove(_ album')) \
    + member('    private func reloadAlbums(', needed=False) + r'''
    var selectedAlbum: DicomAlbum? { album(atRow: albumTable?.selectedRow ?? -1) }
}

/// What the browser does of a change of row and of a refresh.
@MainActor final class BrowserController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let searchKeptForDatabase = Kept()
    nonisolated(unsafe) var database: DicomDatabase? = DicomDatabase()
    nonisolated(unsafe) var selectedAlbumName: String?
    let horos_albumTable: NSTableView? = NSTableView(), horos_newAlbumName: NSTextField? = NSTextField()
    let window: NSWindow? = nil
    var searchCleared = false
    private(set) lazy var studyList = StudyListContent(browser: self)
    func numberOfRows(in tableView: NSTableView) -> Int { studyList.albumRows().count }
    func tableViewSelectionDidChange(_ notification: Notification) {
        selectedAlbumName = studyList.album(atRow: horos_albumTable!.selectedRow)?.name
        if !Self.searchKeptForDatabase.isHeld { searchCleared = true }
    }
    func outlineViewRefresh() { studyList.catalog.forgetAlbums() }
}
'''

MAIN = r'''
import AppKit

MainActor.assumeIsolated {
    _ = NSApplication.shared
    var failed = false
    /// The albums A, B, C and the smart M, with `selected` selected; `change` is made; then the list is refreshed.
    @MainActor func scenario(_ label: String, selected: String, isThen expected: String, named name: String, clears: Bool = false,
                             _ change: (BrowserController, DicomAlbum) -> Void) {
        let browser = BrowserController(), table = browser.horos_albumTable!, list = browser.studyList
        browser.database!.stored = [DicomAlbum("A"), DicomAlbum("B"), DicomAlbum("C"), DicomAlbum("M", smart: true)]
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")))
        table.dataSource = browser
        table.delegate = browser
        table.reloadData()
        let album = list.albums().first { $0.id == selected }!
        list.selectAlbumRow(album)
        browser.searchCleared = false
        change(browser, album)
        func check(_ when: String) {
            let shown = list.album(atRow: table.selectedRow)?.id ?? "none"
            let imported = StudyListContent.currentAlbumID(of: browser, in: nil) ?? "none"
            if (shown, browser.selectedAlbumName, imported) != (expected, name, expected) {
                failed = true
                print("FAIL: \(label), \(when): \(shown) is selected, under the name \(browser.selectedAlbumName ?? "none"), and an import goes to \(imported)")
            }
        }
        check("at once")
        browser.outlineViewRefresh()
        table.reloadData()
        check("after a refresh")
        if browser.searchCleared != clears { failed = true; print("FAIL: \(label): the search is \(browser.searchCleared ? "cleared" : "kept")") }
    }
    @MainActor func rename(_ album: String, to name: String) -> (BrowserController, DicomAlbum) -> Void {
        { browser, _ in
            browser.studyList.typed = name
            browser.studyList.editAlbum(atRow: browser.studyList.albums().firstIndex { $0.id == album }! + 1)
        }
    }
    @MainActor func renameSmart(to name: String) -> (BrowserController, DicomAlbum) -> Void {
        { browser, album in
            let controller = SmartWindowController(database: nil, browserWindow: 0)
            controller.name = name
            browser.studyList.smartAlbumSheetEnded(controller.window!, returnCode: NSApplication.ModalResponse.stop.rawValue, album: album)
        }
    }
    scenario("renamed to another place", selected: "A", isThen: "A", named: "Z", rename("A", to: "Z"))
    scenario("renamed in its place", selected: "A", isThen: "A", named: "Aa", rename("A", to: "Aa"))
    scenario("smart, renamed to another place", selected: "M", isThen: "M", named: "0", renameSmart(to: "0"))
    scenario("smart, renamed in its place", selected: "M", isThen: "M", named: "Mm", renameSmart(to: "Mm"))
    // The album clicked in the menu is another one, and is selected once renamed.
    scenario("another renamed", selected: "A", isThen: "B", named: "Z", clears: true, rename("B", to: "Z"))
    // Its new row is the one that was selected: the table does not tell of it.
    scenario("another renamed into the row selected", selected: "A", isThen: "B", named: "0", clears: true, rename("B", to: "0"))
    // Other albums come and go above the one selected.
    scenario("another added", selected: "B", isThen: "B", named: "B") { browser, _ in
        browser.studyList.typed = "0"
        browser.studyList.addAlbum()
    }
    scenario("the default ones added", selected: "B", isThen: "B", named: "B") { browser, _ in browser.studyList.addDefaultAlbums() }
    scenario("another deleted", selected: "B", isThen: "B", named: "B") { browser, _ in browser.studyList.remove(browser.studyList.albums()[0]) }
    scenario("itself deleted", selected: "B", isThen: "C", named: "C") { browser, album in browser.studyList.remove(album) }
    if failed { exit(1) }
    print("PASS: the album selected stays selected, under its new name, when it is renamed and when others come and go")
}
'''

with tempfile.TemporaryDirectory(prefix='horos-album-rename-') as tmp:
    work = Path(tmp)
    (work / 'Doubles.swift').write_text(DOUBLES)
    (work / 'main.swift').write_text(MAIN)
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', str(work / 'Doubles.swift'), str(work / 'main.swift'),
                    '-o', str(work / 'driver')], check=True)
    run = subprocess.run([str(work / 'driver')], capture_output=True, text=True, timeout=120)
    sys.stdout.write(run.stdout)
    if run.returncode:
        sys.stderr.write(run.stderr[-3000:])
        sys.exit(1)
