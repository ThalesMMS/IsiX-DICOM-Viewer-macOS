#!/usr/bin/env python3
"""A refresh of the study list during the expansion of a node's study waits for its end.

The study list can show studies of a PACS node among those of the database.
Expanding one asks the node for its series inside AppKit's expansion, in a
modal session that keeps delivering the refreshes an import asks for. The
refresh rebuilt the list in the middle of the expansion: the node was asked
again, nested in the first query, and the series were also given to the study
that had taken the row.

The real OutlineChildrenWait.swift, and the parts of the application that use
it, cut out of their files (-outlineView:numberOfChildrenOfItem: of
BrowserController+OutlineDataSource.swift, reloadData of MyOutlineView.swift
and the wait of the refresh of StudyListContent.swift), are compiled over
doubles of the nodes and of the list, in a real NSOutlineView. Checked, with
refreshes and reloads that put a study at the top while the node answers:

* the node is asked once, and the refresh runs once, after the expansion;
* afterwards the series are under their study, and no other row has any;
* the refresh held leaves the main queue served, as a modal session needs;
* a query that fails, one that raises and one whose study is asked again
  while it waits all end the wait, and a later refresh is not held.

As a control, the same refresh without the wait asks the node twice or gives
its series to another row. The Q&R window has the same wait
(test-query-outline-expand-before-reload.py).
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import objc_exception_guards

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'


def text(name):
    return (SOURCES / name).read_text(encoding='utf-8')


def member(name, start):
    source = text(name)
    at = source.index(start)
    return source[at:source.index('\n    }\n', at) + 7]


refresh = member('StudyListContent.swift', '    func refresh(whileHidden: Bool) -> String? {')
held, first = refresh.find('if waitsForChildren(whileHidden: whileHidden) { return nil }'), refresh.find('browser.horos_outlineViewArray = nil')
if not 0 <= held < first:
    sys.exit('FAIL: the refresh of the list does not wait for the series of a study before it changes the list')
print('PASS (static): the whole refresh of the list waits for the series of a study')

if shutil.which('xcrun') is None:
    print('skipped: the runtime part needs xcrun (swiftc and clang) and AppKit', file=sys.stderr)
    sys.exit(2)

DOUBLES = r'''
import AppKit

enum BrowserObjC {
    static func log(_ exception: NSException, stack: Bool = false, _ function: String) {}
}
enum StudyListTree {
    static func nodeChildrenAreStale(count: Int, lastIsQueryNode: () -> Bool) -> Bool { count > 0 && !lastIsQueryNode() }
    static func childCount(type: Any?, noFiles: () -> Any?, imageSeries: () -> Any?) -> Int { imageSeries() as? Int ?? 0 }
}
enum StudyPreview { @MainActor static func dismiss(in list: MyOutlineView) {} }
final class SurgicalProcedureOutlineRow: NSObject {}
final class DCMTKSeriesQueryNode: NSObject {
    let name: String
    init(_ name: String) { self.name = name }
}

class LocalStudy: NSObject {
    @objc let name: String
    @objc let type = "Study"
    @objc let noFiles = 1
    @objc let imageSeries = 2
    init(_ name: String) { self.name = name }
}

@MainActor var queries = 0
/// What the modal session of a query delivers, and how the query ends.
@MainActor var duringQuery: (() -> Void)?
enum Ending { case answers, fails, raises }
@MainActor var ending = Ending.answers

final class DCMTKStudyQueryNode: NSObject {
    let name: String
    private var series: [Any]?
    init(_ name: String) { self.name = name }
    @objc func children() -> [Any]? { series }
    func setChildren(_ children: [Any]?) { series = children }
    func purgeChildren() { series = nil }
    @MainActor func query(withValues values: Any?) {
        queries += 1
        let delivered = duringQuery
        duringQuery = nil
        delivered?()
        switch ending {
        case .answers: series = [DCMTKSeriesQueryNode("s1"), DCMTKSeriesQueryNode("s2")]
        case .fails: break
        case .raises: NSException(name: .genericException, reason: "query", userInfo: nil).raise()
        }
    }
}

@MainActor func isDistantRow(_ item: Any?) -> Bool { item is DCMTKStudyQueryNode || item is DCMTKSeriesQueryNode }
@MainActor func rowValue(_ item: Any?, _ key: String) -> Any? { (item as? NSObject)?.value(forKey: key) }

@MainActor final class BrowserController: NSObject, NSOutlineViewDataSource {
    static var horos_loadingIsOver = true
    var horos_databaseOutline: MyOutlineView? = MyOutlineView()
    var horos_databaseIvar: AnyObject? = NSObject()
    var rows: [Any] = []
    var horos_outlineViewRowCount: Int { rows.count }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item else { return rows[index] }
        return (item as? DCMTKStudyQueryNode)?.children()?[index] ?? "child \(index)"
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is DCMTKStudyQueryNode || item is LocalStudy }
    func outlineView(_ outlineView: NSOutlineView, objectValueFor column: NSTableColumn?, byItem item: Any?) -> Any? { "\(item ?? "")" }
}

/// The list: its refresh puts what arrived at the top, as the real one does
/// once it has waited.
@MainActor final class StudyListContent {
    let browser: BrowserController
    var waits = true
    var refreshes = 0
    var arrived: [Any] = []
    /// Whether the main queue was served inside the last refresh.
    var queueServed = false
    init(_ browser: BrowserController) { self.browser = browser }

    func refresh(whileHidden: Bool) -> String? {
        if waits, waitsForChildren(whileHidden: whileHidden) { return nil }
        refreshes += 1
        browser.rows = arrived + browser.rows
        arrived = []
        let outline = browser.horos_databaseOutline!
        if waits { outline.reloadData() } else { outline.plainReload() }
        _ = outline.numberOfRows
        guard waits else { return nil }
        // A modal session opened here must leave the main queue served.
        queueServed = false
        DispatchQueue.main.async { self.queueServed = true }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        return nil
    }
'''

MAIN = r'''
import AppKit

@MainActor var failed = false
@MainActor func check(_ condition: Bool, _ message: String) {
    if !condition { failed = true; print("FAIL:", message) }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    let control = CommandLine.arguments.contains("control")

    @MainActor func list() -> (BrowserController, StudyListContent, DCMTKStudyQueryNode, MyOutlineView) {
        let browser = BrowserController(), outline = browser.horos_databaseOutline!
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = browser
        let remote = DCMTKStudyQueryNode("remote")
        browser.rows = [LocalStudy("local1"), remote, LocalStudy("local2")]
        outline.reloadData()
        queries = 0
        ending = .answers
        return (browser, StudyListContent(browser), remote, outline)
    }
    /// The rows under each study of the list, as the outline has them.
    @MainActor func stray(_ outline: MyOutlineView, besides remote: DCMTKStudyQueryNode) -> Bool {
        (0..<outline.numberOfRows).contains { row in
            guard let item = outline.item(atRow: row), let parent = outline.parent(forItem: item) else { return false }
            return (parent as AnyObject) !== remote
        }
    }
    func settle() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1)) }

    if control {
        let (_, content, remote, outline) = list()
        content.waits = false
        content.arrived = [LocalStudy("new")]
        duringQuery = { _ = content.refresh(whileHidden: false) }
        outline.expandItem(remote)
        settle()
        print("queries \(queries) stray \(stray(outline, besides: remote))")
        exit(queries > 1 || stray(outline, besides: remote) ? 1 : 0)
    }

    for end in [Ending.answers, .fails, .raises] {
        let (browser, content, remote, outline) = list()
        ending = end
        content.arrived = [LocalStudy("new")]
        duringQuery = {
            _ = content.refresh(whileHidden: false)
            _ = content.refresh(whileHidden: false)
            outline.reloadData()
            // The window that waits draws the list, which asks again.
            check(browser.outlineView(outline, numberOfChildrenOfItem: remote) == 0, "\(end): a study is given series before the answer")
            check(content.refreshes == 0 && browser.rows.count == 3, "\(end): the list changed inside the expansion")
        }
        outline.expandItem(remote)
        check(queries == 1, "\(end): the node was asked \(queries) times")
        check(content.refreshes == 0, "\(end): the refresh ran before AppKit finished the expansion")
        check(!outline.childrenWait.isWaiting, "\(end): the wait did not end with the query")
        settle()
        check(content.refreshes == 1 && browser.rows.count == 4, "\(end): the refresh held ran \(content.refreshes) times")
        check(content.queueServed, "\(end): the refresh held runs in a block of the main queue")
        check(outline.row(forItem: remote) == 2 && !stray(outline, besides: remote), "\(end): a row has series that are not its own")
        if end == .answers {
            check(queries == 1 && outline.isItemExpanded(remote) && outline.numberOfRows == 6, "the study lost its series: \(outline.numberOfRows) rows")
        }
        _ = content.refresh(whileHidden: false)
        check(content.refreshes == 2, "\(end): a refresh after the expansion is held")
    }
    if failed { exit(1) }
    print("PASS (runtime): one query for a study expanded during refreshes, which run after it, also when the query fails or raises")
}
'''

with tempfile.TemporaryDirectory(prefix='horos-study-list-expand-') as tmp:
    work = Path(tmp)
    (work / 'Doubles.swift').write_text(DOUBLES + member('StudyListContent.swift', '    private func waitsForChildren(') + '}\n')
    (work / 'Outline.swift').write_text(
        'import AppKit\n\nfinal class MyOutlineView: NSOutlineView {\n    let childrenWait = OutlineChildrenWait()\n'
        '    func plainReload() { super.reloadData() }\n'
        + member('MyOutlineView.swift', '    public override func reloadData() {') + '}\n')
    (work / 'DataSource.swift').write_text(
        'import AppKit\n\nextension BrowserController {\n'
        + member('BrowserController+OutlineDataSource.swift', '    @objc(outlineView:numberOfChildrenOfItem:)') + '}\n')
    (work / 'Guards.swift').write_text(objc_exception_guards.source(log=False))
    (work / 'main.swift').write_text(MAIN)
    subprocess.run(['xcrun', 'clang', '-fobjc-arc', '-I', str(SOURCES), '-c', str(SOURCES / 'HorosObjCException.m'),
                    '-o', str(work / 'exception.o')], check=True)
    binary = work / 'driver'
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-import-objc-header', str(SOURCES / 'HorosObjCException.h'),
                    *[str(work / name) for name in ('Doubles.swift', 'Outline.swift', 'DataSource.swift', 'Guards.swift', 'main.swift')],
                    str(SOURCES / 'OutlineChildrenWait.swift'), str(SOURCES / 'MainActorCallbacks.swift'), str(work / 'exception.o'), '-o', str(binary)], check=True)
    run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=120)
    sys.stdout.write(run.stdout)
    if run.returncode:
        sys.stderr.write(run.stderr[-3000:])
        sys.exit(1)
    control = subprocess.run([str(binary), 'control'], capture_output=True, text=True, timeout=120)
    if control.returncode == 0:
        print('FAIL: a refresh inside the expansion does no harm without the wait, so this test proves nothing: ' + control.stdout.strip())
        sys.exit(1)
    print('PASS (control): without the wait the same refresh is harmful: ' + (control.stdout.strip() or 'AppKit raised'))
