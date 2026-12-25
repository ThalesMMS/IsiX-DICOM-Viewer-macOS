#!/usr/bin/env python3
"""A refresh of the query results keeps the studies selected, not the rows.

The list is replaced as a whole by each automatic query, and an outline keeps
the numbers of the rows selected: a study that arrived above left another
patient's in the selected row, and Retrieve or Delete acted on it. The outline
of Query.xib does not allow an empty selection either, so nothing could be
deselected. The menu's query of one patient had the same trouble when the list
was replaced with the menu open.

Static: the outline is made to allow an empty selection, both ways to a new
list go through replaceDisplayedStudies, and only a query the user asks for
selects the first study.

Runtime, where xcrun is present (skipped otherwise, exit 2): the real
replaceDisplayedStudies(_:), resultRow(ofItem:) and querySelectedStudy(_:) of
QueryController+Query.swift over the real QueryOutlineView and the rule of
IsiXDICOMNetwork (QueryResultSelection, with tests of its own):
- the selection follows one or several studies to their new rows, and is empty
  when they left the list; a series row is not taken for its study;
- with the menu open, the query asks for the patient clicked, wherever the
  study is by then, in a multiple selection too, and for nobody when it left.
A plain outline is the control: the row keeps its number and has another study.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
from sources import source_text
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402
import process_graph_stand_in  # noqa: E402

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
failures = []
query = source_text('QueryController+Query')


def function(signature):
    """The function that starts with `signature`, to its closing brace."""
    start = query.find(signature)
    end = query.find('\n    }\n', start)
    if start < 0 or end < 0:
        sys.exit(f'FAIL: QueryController+Query: {signature!r} is gone')
    return query[start:end + len('\n    }\n')]


replace = function('private func replaceDisplayedStudies(_ list: [Any])')
if 'outlineView.allowsEmptySelection = true' not in source_text('QueryController'):
    failures.append('the list always has a row selected, as Query.xib says')
for signature in ('public func refreshList(', 'private func filterReturnedStudies('):
    if 'replaceDisplayedStudies(' not in function(signature):
        failures.append(f'{signature} does not replace the list by replaceDisplayedStudies')
if 'let asked = Thread.isMainThread' not in function('nonisolated func showResults(') \
        or 'if selectingFirst, let outlineView' not in function('private func showCompletedResults('):
    failures.append('a refresh may select a study by itself, or a query of the user selects none')
for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)

if shutil.which('xcrun') is None:
    print('skipped: the runtime part needs xcrun (swiftc) and AppKit', file=sys.stderr)
    sys.exit(SKIPPED)

DRIVER = r'''
import AppKit
import IsiXDICOMNetwork

class DCMTKQueryNode: NSObject {
    let inventoryStudyUID: String?, inventorySeriesUID: String
    @objc let patientID: String
    var series: [DCMTKQueryNode] = []
    init(_ patient: String, series: String = "") { inventoryStudyUID = "uid of " + patient; inventorySeriesUID = series; patientID = patient }
}
final class DCMTKStudyQueryNode: DCMTKQueryNode {}
final class DCMTKSeriesQueryNode: DCMTKQueryNode {}

@MainActor enum HorosAlertPanel {
    static var shown = 0
    static func runCritical(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) -> Int { shown += 1; return 1 }
}

@MainActor final class QueryController: NSObject, NSOutlineViewDataSource {
    let outlineView: QueryOutlineView!
    let resultArray = NSMutableArray()
    var queryButtonPressed = false
    var queried: [String?] = []
    init(_ outlineView: QueryOutlineView) { self.outlineView = outlineView }

    func sortArray() -> [NSSortDescriptor] { [NSSortDescriptor(key: "patientID", ascending: true)] }
    func updateStudyCountLabel() {}
    func scheduleLocalSnapshot() {}
    @objc(queueRetrieveOfItem:) func queueRetrieveOfItem(_ item: Any?) {}
    func queryPatientID(_ ID: String!) -> [Any]! { queried.append(ID); return [] }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? resultArray.count : (item as? DCMTKQueryNode)?.series.count ?? 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        item == nil ? resultArray[index] : (item as! DCMTKQueryNode).series[index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is DCMTKStudyQueryNode }
    func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any? { "" }

    /// A new list, as a query answers it: new objects for the same studies.
    func show(_ patients: [String]) {
        replaceDisplayedStudies(patients.map { patient -> DCMTKStudyQueryNode in
            let study = DCMTKStudyQueryNode(patient)
            study.series = [DCMTKSeriesQueryNode(patient, series: "1"), DCMTKSeriesQueryNode(patient, series: "2")]
            return study
        })
    }
    var selected: [String] {
        outlineView.selectedRowIndexes.map { (outlineView.item(atRow: $0) as! DCMTKQueryNode).patientID }
    }

    //QUERY
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL: " + what); exit(1) } }
    let outline = QueryOutlineView()
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
    column.width = 200
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.allowsMultipleSelection = true
    let controller = QueryController(outline)
    outline.dataSource = controller

    // The control: as Query.xib has the list, and the rows only replaced.
    outline.allowsEmptySelection = false
    controller.show(["Alves", "Costa", "Silva"])
    outline.selectRowIndexes([2], byExtendingSelection: false)
    controller.resultArray.insert(DCMTKStudyQueryNode("Abreu"), at: 0)
    outline.reloadData()
    check(controller.selected == ["Costa"], "a plain reload no longer keeps the row number, so this proves nothing: \(controller.selected)")
    outline.allowsEmptySelection = true

    controller.show(["Alves", "Costa", "Silva"])
    outline.selectRowIndexes([2], byExtendingSelection: false)
    controller.show(["Abreu", "Alves", "Costa", "Silva"])
    check(controller.selected == ["Silva"], "a study arrived above Silva: \(controller.selected) selected")
    controller.show(["Abreu", "Alves", "Costa"])
    check(controller.selected.isEmpty, "Silva left the list: \(controller.selected) selected")
    controller.show(["Abreu", "Alves", "Costa", "Silva"])
    check(controller.selected.isEmpty, "a refresh selected \(controller.selected) by itself")
    outline.selectRowIndexes([1, 3], byExtendingSelection: false)
    controller.show(["Aarao", "Abreu", "Alves", "Silva"])
    check(controller.selected == ["Alves", "Silva"], "two studies selected: \(controller.selected)")
    controller.show(["Silva"])
    check(controller.selected == ["Silva"], "one of two left the list: \(controller.selected)")
    outline.expandItem(outline.item(atRow: 0))
    outline.selectRowIndexes([1], byExtendingSelection: false)
    check((outline.item(atRow: 1) as? DCMTKSeriesQueryNode) != nil, "the study did not expand")
    controller.show(["Costa", "Silva"])
    check(controller.selected.isEmpty, "a series was selected, and now \(controller.selected)")
    print("PASS (selection): the studies stay selected wherever they are in the new list, and nothing takes the place of one that left")

    // The context menu, open while the list is replaced.
    let menu = NSMenu(title: "Tools")
    menu.addItem(withTitle: "Query", action: #selector(QueryController.querySelectedStudy(_:)), keyEquivalent: "").target = controller
    outline.menu = menu
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    let scroll = NSScrollView(frame: window.contentView!.bounds)
    scroll.documentView = outline
    window.contentView!.addSubview(scroll)

    /// Right-clicks `row` with `selection` selected, replaces the list, then chooses the command.
    @MainActor func ask(row: Int, selection: IndexSet, then patients: [String]) -> [String?] {
        controller.show(["Alves", "Costa", "Silva"])
        window.layoutIfNeeded()
        outline.selectRowIndexes(selection, byExtendingSelection: false)
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: outline.convert(NSPoint(x: 40, y: outline.rect(ofRow: row).midY), to: nil),
                                       modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        check(outline.menu(for: event) === menu, "no menu opened")
        controller.show(patients)
        controller.queried = []
        HorosAlertPanel.shown = 0
        menu.performActionForItem(at: 0)
        return controller.queried
    }
    for selection in [[1], [1, 2], [0, 1]] as [IndexSet] {
        var asked = ask(row: 1, selection: selection, then: ["Abreu", "Alves", "Costa", "Silva"])
        check(asked == ["Costa"], "rows \(Array(selection)) selected, Costa clicked, and a study arrived above: asked for \(asked)")
        asked = ask(row: 1, selection: selection, then: ["Alves", "Silva"])
        check(asked.isEmpty && HorosAlertPanel.shown == 1, "rows \(Array(selection)) selected, and Costa left the list: asked for \(asked)")
    }
    print("PASS (menu): with the menu open the query asks for the patient clicked, and for nobody once the study left the list")
}
'''

with tempfile.TemporaryDirectory(prefix='horos-query-selection-') as tmp:
    work = Path(tmp)
    (work / 'main.swift').write_text(DRIVER.replace('//QUERY', '\n    '.join(
        [replace, function('static func resultRow(ofItem item: Any?)'), '@objc ' + function('func querySelectedStudy(_ sender: Any?)')])))
    built = subprocess.run(['xcrun', 'swiftc', *(str(root / f'Horos/Sources/{name}.swift') for name in (
        'QueryOutlineView', 'OutlineChildrenWait', 'MainActorCallbacks')), str(work / 'main.swift'),
        *process_graph_stand_in.swift_flags(work / 'graph'), *isix_modules.module_flags('IsiXDICOMNetwork', work / 'graph'),
        '-o', str(work / 'driver')], capture_output=True, text=True)
    if built.returncode:
        print(built.stderr[-4000:])
        print('FAIL: the driver does not compile')
        sys.exit(1)
    done = subprocess.run([str(work / 'driver')], capture_output=True, text=True, timeout=120)
    sys.stdout.write(done.stdout + done.stderr[-2000:])
    sys.exit(done.returncode)
