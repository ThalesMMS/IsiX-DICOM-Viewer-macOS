#!/usr/bin/env python3
"""The query window's context menu acts on the study under the pointer.

AppKit opens a context menu without changing the selection, and the list of a
query starts with one: the first study is selected once the answers arrived.
The commands of the menu read the selection, as the keys and the buttons that
send the same actions do, so a right click on another study retrieved, queried
or deleted the first one. What the deletion asks and deletes is
test-query-delete-local-studies.py's.

"Query all studies of this patient" can only act on one study. In a multiple
selection it took the last row selected, which may be another patient's, and
not the one under the pointer.

Static checks, everywhere:
- the menu is the outline's, and its commands and its validation read the
  selection, the premise of selecting the row under the pointer; the query of
  one patient asks the outline which row it is about.

Runtime, where xcrun is present (skipped otherwise, exit 2):
- the real QueryOutlineView.swift with synthetic right clicks: a row that is
  not selected is selected alone and is the one a command finds, a row of a
  multiple selection keeps it, a Control-click does the same, and outside the
  rows there is no menu and the selection stays. A plain NSOutlineView is the
  negative control: the command finds the first study;
- the real querySelectedStudy(_:) from that menu, from the button and from the
  menu bar: with two studies selected the menu queries the patient of the row
  clicked, whichever it is, and the others the selected row as before;
  an earlier click on a row no longer selected does not count.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
from sources import source_text
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import process_graph_stand_in  # noqa: E402

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
failures = []


def function(text, signature, where):
    """The function that starts with `signature`, to its closing brace."""
    start = text.find(signature)
    end = text.find('\n    }\n', start)
    if start < 0 or end < 0:
        failures.append(f'{where}: {signature!r} is gone')
        return ''
    return text[start:end + len('\n    }\n')]


controller = source_text('QueryController')
retrieve = source_text('QueryController+Retrieve')
query = source_text('QueryController+Query')

if 'outlineView.menu = menu' not in controller:
    failures.append('QueryController: the menu of the results is not the outline\'s')
for text, signature, selection in [
    (controller, 'public func validateMenuItem(_ item: NSMenuItem)', 'outlineView.selectedRowIndexes'),
    (controller, 'func deleteSelection(_ sender: Any?)', 'outlineView.selectedRowIndexes'),
    (retrieve, 'func retrieve(_ sender: Any?, onlyIfNotAvailable: Bool, forViewing: Bool) {', 'outlineView.selectedRowIndexes'),
    (retrieve, 'public func retrieveAndView(_ sender: Any?)', 'outlineView.selectedRowIndexes'),
    (query, 'func querySelectedStudy(_ sender: Any?)', 'outlineView.rowForSingleStudyCommand(from: sender)'),
]:
    body = function(text, signature, 'QueryController')
    if body and selection not in body:
        failures.append(f'QueryController: {signature} does not read {selection}')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS (static): the commands of the menu read the selection')

if shutil.which('xcrun') is None:
    print('skipped: the runtime part needs xcrun (swiftc) and AppKit', file=sys.stderr)
    sys.exit(SKIPPED)

MENU = r'''
import AppKit

/// The controller of the window, with what the real querySelectedStudy(_:)
/// (Query.swift, beside this file) uses. A Command-click on a download arrow is
/// sent to it too, named by #selector.
@MainActor final class QueryController: NSObject {
    let outlineView: QueryOutlineView
    var queryButtonPressed = false
    var queried: [String?] = []

    init(_ outlineView: QueryOutlineView) { self.outlineView = outlineView }

    @objc(queueRetrieveOfItem:) func queueRetrieveOfItem(_ item: Any?) {}
    func queryPatientID(_ ID: String!) -> [Any]! { queried.append(ID); return [] }
}

final class DCMTKStudyQueryNode: NSObject {
    @objc let patientID: String
    init(_ patientID: String) { self.patientID = patientID }
}
final class DCMTKSeriesQueryNode: NSObject {}

@MainActor enum HorosAlertPanel {
    static var shown = 0
    static func runCritical(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) -> Int {
        shown += 1
        return 1
    }
}

/// Studies of three patients, and a series.
final class Results: NSObject, NSOutlineViewDataSource {
    let items: [NSObject] = [DCMTKStudyQueryNode("A"), DCMTKStudyQueryNode("B"), DCMTKStudyQueryNode("C"), DCMTKSeriesQueryNode()]

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? items.count : 0 }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { items[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
    func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any? { "" }
}

/// The list, and a command that reads the selection as those of the window do.
@MainActor final class Window: NSObject, NSOutlineViewDataSource {
    let names = ["Alves", "Costa", "Silva", "Souza"] as [NSString]
    let outline: NSOutlineView
    var found: [String] = []

    init(_ outline: NSOutlineView) { self.outline = outline }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? names.count : 0 }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { names[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
    func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any? { item }

    @objc func command(_ sender: Any?) {
        found = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? String }
    }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    let baseline = CommandLine.arguments.contains("baseline")
    let outline: NSOutlineView = baseline ? NSOutlineView() : QueryOutlineView()
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
    column.width = 200
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.allowsEmptySelection = false // as in Query.xib
    outline.allowsMultipleSelection = true
    let list = Window(outline)
    outline.dataSource = list
    let menu = NSMenu(title: "Tools")
    menu.addItem(withTitle: "Command", action: #selector(Window.command(_:)), keyEquivalent: "").target = list
    outline.menu = menu

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    let scroll = NSScrollView(frame: window.contentView!.bounds)
    scroll.documentView = outline
    window.contentView!.addSubview(scroll)
    outline.reloadData()
    window.layoutIfNeeded()

    /// The menu of a right click (or a Control-click) at `point`, and the
    /// studies its command finds.
    @MainActor func click(at point: NSPoint, control: Bool = false) -> [String]? {
        let event = NSEvent.mouseEvent(with: control ? .leftMouseDown : .rightMouseDown, location: outline.convert(point, to: nil),
                                       modifierFlags: control ? .control : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        guard let opened = outline.menu(for: event) else { return nil }
        precondition(opened === menu, "another menu was opened")
        list.found = []
        opened.performActionForItem(at: 0)
        return list.found
    }
    @MainActor func row(_ index: Int) -> NSPoint { NSPoint(x: 40, y: outline.rect(ofRow: index).midY) }
    func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL: " + what); exit(1) } }

    check(outline.selectedRowIndexes == [0], "the first study is not selected on its own: \(Array(outline.selectedRowIndexes))")
    if baseline {
        print(click(at: row(2)) ?? [])
        exit(0)
    }

    var found = click(at: row(2))
    check(found == ["Silva"] && outline.selectedRowIndexes == [2], "a right click on Silva: \(found ?? [])")
    found = click(at: row(1), control: true)
    check(found == ["Costa"], "a Control-click on Costa: \(found ?? [])")

    outline.selectRowIndexes([1, 2], byExtendingSelection: false)
    for index in [1, 2] {
        found = click(at: row(index))
        check(found == ["Costa", "Silva"], "a right click on a row of a multiple selection: \(found ?? [])")
    }
    let below = NSPoint(x: 40, y: outline.rect(ofRow: 3).maxY + 40)
    check(outline.bounds.contains(below), "the list has no empty area to click")
    check(click(at: below) == nil, "a right click outside the rows opened a menu")
    check(outline.selectedRowIndexes == [1, 2], "a right click outside the rows changed the selection")
    found = click(at: row(3))
    check(found == ["Souza"], "a right click outside a multiple selection: \(found ?? [])")
    print("PASS (menu): the command finds the study under the pointer, a multiple selection stays, "
          + "and there is no menu outside the rows")

    // The query of one patient, over the same outline.
    let results = Results()
    outline.dataSource = results
    outline.reloadData()
    let controller = QueryController(outline as! QueryOutlineView)
    let action = #selector(QueryController.querySelectedStudy(_:))
    menu.addItem(withTitle: "Query", action: action, keyEquivalent: "").target = controller
    // As the menu bar has it: another menu, which any window can be asked by.
    let bar = NSMenu(title: "Bar")
    bar.addItem(withTitle: "Query", action: action, keyEquivalent: "").target = controller

    /// What the command asks when it is sent by the menu of a right click on `index`.
    @MainActor func rightClick(_ index: Int) -> [String?] {
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: outline.convert(row(index), to: nil), modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        controller.queried = []
        outline.menu(for: event)!.performActionForItem(at: 1)
        return controller.queried
    }

    for selection in [[0, 1], [1, 0], [0, 2], [2, 0]] {
        for clicked in selection {
            outline.selectRowIndexes([selection[0]], byExtendingSelection: false)
            outline.selectRowIndexes([selection[1]], byExtendingSelection: true)
            let last = outline.selectedRow
            let asked = rightClick(clicked)
            check(asked == [["A", "B", "C"][clicked]], "rows \(selection) selected, right click on \(clicked): asked \(asked)")
            check(outline.selectedRowIndexes == IndexSet(selection), "the query changed the selection")
            check(outline.clickedRow == clicked, "AppKit no longer gives the row of the context menu: \(outline.clickedRow)")
            // Not from the menu: the selected row, although clickedRow still is the menu's.
            for (name, send) in [("button", { controller.querySelectedStudy(controller) }), ("menu bar", { bar.performActionForItem(at: 0) })] {
                controller.queried = []
                send()
                check(controller.queried == [["A", "B", "C"][last]], "\(name), rows \(selection) selected: asked \(controller.queried)")
            }
        }
    }
    outline.selectRowIndexes([1], byExtendingSelection: false)
    check(rightClick(1) == ["B"], "one study selected and clicked: asked \(controller.queried)")
    check(rightClick(2) == ["C"] && outline.selectedRowIndexes == [2], "a study that was not selected: asked \(controller.queried)")
    // The menu opened without a click, as from the keyboard: clickedRow is an earlier click's.
    outline.selectRowIndexes([0], byExtendingSelection: false)
    check(outline.clickedRow == 2, "the earlier click is not there to be ignored: \(outline.clickedRow)")
    controller.queried = []
    menu.performActionForItem(at: 1)
    check(controller.queried == ["A"], "the menu without a click: asked \(controller.queried)")
    check(HorosAlertPanel.shown == 0, "a study was clicked and the alert says that none is selected")
    check(rightClick(3) == [] && HorosAlertPanel.shown == 1, "a series was clicked: asked \(controller.queried)")
    print("PASS (query): the menu queries the patient of the row clicked, the button and the menu bar the selected one")
}
'''


def run(binary, *arguments):
    done = subprocess.run([str(binary), *arguments], capture_output=True, text=True, timeout=120)
    if done.returncode != 0:
        sys.stdout.write(done.stdout)
        sys.stderr.write(done.stderr)
        print(f'FAIL: {binary.name} {" ".join(arguments)} ended with {done.returncode}')
        sys.exit(1)
    return done.stdout


with tempfile.TemporaryDirectory(prefix='horos-query-context-menu-') as tmp:
    work = Path(tmp)
    (work / 'menu').mkdir()
    (work / 'menu/main.swift').write_text(MENU)
    command = function(query, 'func querySelectedStudy(_ sender: Any?)', 'QueryController+Query')
    (work / 'menu/Query.swift').write_text(
        'import AppKit\n\nextension QueryController {\n    @objc(querySelectedStudy:)\n    ' + command + '}\n')
    # The view reads its preferences from PreferencesSource, over a stand-in of the process graph.
    subprocess.run(['xcrun', 'swiftc', str(root / 'Horos/Sources/QueryOutlineView.swift'), str(root / 'Horos/Sources/OutlineChildrenWait.swift'), str(root / 'Horos/Sources/MainActorCallbacks.swift'), str(work / 'menu/main.swift'), str(work / 'menu/Query.swift'),
                    *process_graph_stand_in.swift_flags(work / 'graph'), '-o', str(work / 'menu/driver')], check=True)
    sys.stdout.write(run(work / 'menu/driver'))
    plain = run(work / 'menu/driver', 'baseline').strip()
    if plain != '["Alves"]':
        print(f'FAIL: a plain NSOutlineView no longer keeps the first study selected ({plain}), so this test proves nothing')
        sys.exit(1)
    print('PASS (control): with a plain NSOutlineView the command finds the first study')
