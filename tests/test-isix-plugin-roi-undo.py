#!/usr/bin/env python3
"""What a plugin does to the ROIs of a viewer is one step to undo.

A plugin that changed or removed ROIs recorded nothing: Undo gave back the ROIs
as they were before the user's last edit, and one the plugin had removed never
came back. The grouping of the changes in steps is IsiXROI's
(ROIUndoPluginEditsTests); here PluginROIUndo.swift and the adapter's
updateROIs, updateROI, removeROIs and removeROI are compiled as they stand over
a viewer that keeps the names and the ROIs of its images in an undo queue.
Checked:

* a command that removes, renames or moves ROIs one at a time leaves one step,
  which gives back the ROIs of before the command, the user's last included;
* outside a command, the changes of one turn of the run loop are one step;
* an update that only selects a ROI or shows its text box, one refused and one
  that finds no ROI leave the queue as it was;
* a change made in answer to the user's own gesture goes with its step, and one
  made in answer to an undo with the undo, whose state leaves the queue;
* addROI and addROIs record once the draft was accepted, before a list changes,
  and the host runs every command as one unit.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import isix_modules  # noqa: E402

SOURCES = ROOT / 'Horos/Sources'
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)
adapter = (SOURCES / 'IsiXViewerAdapter.swift').read_text(encoding='utf-8')


def method(signature, end=r'^    \}\n'):
    found = re.search(r'^    ' + re.escape(signature) + r'.*?' + end, adapter, re.S | re.M)
    if not found:
        raise SystemExit(f'FAIL: IsiXViewerAdapter.swift no longer has {signature!r}; this test needs a new look')
    return found.group(0)


failures = []
RECORD = 'PluginROIUndo.willChange('
for signature, accepted, change in (('func addROI(_ draft', 'try make(draft', 'list.add(roi)'),
                                    ('func addROIs(_ drafts', 'guard !made.isEmpty', 'located.rois?.add(roi)')):
    body = method(signature)
    if not 0 <= body.find(accepted) < body.find(RECORD) < body.find(change):
        failures.append(f'{signature}: the step is not recorded between the drafts accepted and the lists changed')
host = (SOURCES / 'IsiXPluginHost.swift').read_text(encoding='utf-8')
if host.count('runGuarded(commandID:') != 1 or 'PluginROIUndo.duringCommand { runtime.runGuarded(commandID: commandID) }' not in host:
    failures.append('the host runs a command that is not one unit to undo')

PROGRAM = r'''
struct IsiXPixelPoint: Hashable { var x: Double, y: Double }
struct IsiXROIGroup: Hashable { var rawValue: Double; static let none = IsiXROIGroup(rawValue: 0) }
enum IsiXROIKind: Hashable { case point, line, rectangle, oval, polygon, text, other }
struct IsiXROIColor: Hashable {}
struct IsiXROIUpdate: Hashable {
    var points: [IsiXPixelPoint]?, kind: IsiXROIKind?, name: String?, comment: String?, isSelected: Bool?, showsTextBox: Bool?
    var color: IsiXROIColor?, opacity: Double?, group: IsiXROIGroup?, isLocked: Bool?, isHidden: Bool?
}
struct IsiXROIQuery { var prefix = "" }
struct IsiXROIID: Hashable { var rawValue: String }
struct IsiXROI { var name: String }
enum IsiXROIChange { case modified }
enum IsiXPluginError: Error { case roiNotFound, invalidROI(String), unsupportedROIKind(IsiXROIKind) }
enum ToolMode { case tCPolygon, tOval }
final class MyPoint: NSObject { init(point: NSPoint) {} }

final class ROI: NSObject {
    var name: String, type = ToolMode.tOval, rect = NSRect.zero, points: NSMutableArray?, isSpline = false, selected = false
    init(_ name: String) { self.name = name }
    func copied() -> ROI { let copy = ROI(name); copy.rect = rect; copy.type = type; return copy }
    func forgetStatistics() {}
    func postChange() {}
    static func changingQuietly<T>(_ body: () throws -> T) rethrows -> T { try body() }
    static func releasingAnnounced(_ body: () -> Void) { body() }
}
final class ViewerUndoState: NSObject { let rois: [ROI]; init(_ rois: [ROI]) { self.rois = rois } }
@MainActor final class ViewerController: NSObject {
    let list = NSMutableArray()
    var horos_undoQueue: NSMutableArray? = NSMutableArray()
    var steps: Int { horos_undoQueue!.count }
    var names: [String] { list.map { ($0 as! ROI).name } }
    func add(toUndoQueue kind: String!) { horos_undoQueue?.add(ViewerUndoState(list.map { ($0 as! ROI).copied() })) }
    /// What a plugin does when it is told of the ROIs put back.
    var answer: (() -> Void)?
    /// As -executeUndo: does: the state leaves the queue once its ROIs were announced.
    func undo() {
        ViewerUndoQueue.restoring = self
        list.setArray((horos_undoQueue!.lastObject as! ViewerUndoState).rois)
        answer?()
        ViewerUndoQueue.restoring = nil
        horos_undoQueue!.removeLastObject()
    }
    func needsDisplayUpdate() {}
}
@MainActor enum ViewerUndoQueue {
    static var gestureStep: AnyObject?, restoring: ViewerController?
    static func gestureHoldsLastStep(in viewer: ViewerController) -> Bool {
        gestureStep != nil && viewer.horos_undoQueue?.lastObject as AnyObject? === gestureStep
    }
}
@MainActor var turns: [() -> Void] = []
@MainActor func onMainRunLoop(_ body: @escaping @MainActor () -> Void) { turns.append(body) }
@MainActor func nextTurn() { let now = turns; turns = []; now.forEach { $0() } }

final class Identities { func id(of roi: ROI, in viewer: Int, at place: Adapter.Place) -> IsiXROIID { IsiXROIID(rawValue: roi.name) } }
@MainActor final class Adapter {
    typealias ROIList = NSMutableArray
    struct Place { let phase: Int; let slice: Int }
    struct Located { let viewer: ViewerController; let pix = 0; let slice = 0; let phase = 0 }
    struct Found { let roi: ROI; let list: ROIList; let place: Place }
    let viewer = ViewerController(), viewerID = 1, identities = Identities()
    func openViewer() throws -> ViewerController { viewer }
    func find(matching query: IsiXROIQuery, in viewer: ViewerController) -> [Found] {
        viewer.list.compactMap { $0 as? ROI }.filter { $0.name.hasPrefix(query.prefix) }.map { Found(roi: $0, list: viewer.list, place: Place(phase: 0, slice: 0)) }
    }
    func find(_ id: IsiXROIID) throws -> (ROI, ROIList, Located) {
        guard let roi = viewer.list.first(where: { ($0 as! ROI).name == id.rawValue }) as? ROI else { throw IsiXPluginError.roiNotFound }
        return (roi, viewer.list, Located(viewer: viewer))
    }
    func take(_ found: [Found], out viewer: ViewerController, together: Bool) { found.forEach { viewer.list.removeObject(identicalTo: $0.roi) } }
    func announce(_ change: IsiXROIChange, of ids: [IsiXROIID], in viewer: ViewerController) {}
    func snapshot(_ roi: ROI, slice: Int, phase: Int, pix: Int) -> IsiXROI { IsiXROI(name: roi.name) }
    static func kind(of mode: ToolMode) -> IsiXROIKind { mode == .tOval ? .oval : .polygon }
    static func shape(of kind: IsiXROIKind) -> (Int, Int)? { (0, 0) }
    static func check(_ points: [IsiXPixelPoint], of kind: IsiXROIKind, shape: Int) throws {
        guard points.count == 2 else { throw IsiXPluginError.invalidROI("points") }
    }
    static func hostPoint(_ point: IsiXPixelPoint) -> NSPoint { NSPoint(x: point.x, y: point.y) }
    static func applyStyle(color: IsiXROIColor?, opacity: Double?, to roi: ROI) {}
    static func applyFields(of update: IsiXROIUpdate, to roi: ROI) {
        if let name = update.name { roi.name = name }
        if let selected = update.isSelected { roi.selected = selected }
    }
@@ADAPTER@@
}

@main struct Harness {
    @MainActor static func main() throws {
        var failures = 0
        func check(_ ok: Bool, _ message: String) { if !ok { failures += 1; print("FAIL: " + message) } }
        let adapter = Adapter(), viewer = adapter.viewer
        // The user drew A, then B: each click recorded what there was before it.
        for name in ["A", "B"] { viewer.add(toUndoQueue: "roi"); viewer.list.add(ROI(name)) }

        PluginROIUndo.duringCommand { _ = try? adapter.removeROIs(matching: IsiXROIQuery()) }
        check(viewer.names == [] && viewer.steps == 3, "the removal of every ROI: \(viewer.steps - 2) steps")
        viewer.undo()
        check(viewer.names == ["A", "B"] && viewer.steps == 2, "one Undo after the plugin's removal gives back \(viewer.names)")

        PluginROIUndo.duringCommand {
            _ = try? adapter.updateROI(IsiXROIID(rawValue: "B"), IsiXROIUpdate(points: [.init(x: 5, y: 5), .init(x: 9, y: 9)]))
            _ = try? adapter.updateROI(IsiXROIID(rawValue: "B"), IsiXROIUpdate(name: "C"))
            _ = try? adapter.updateROIs(matching: IsiXROIQuery(prefix: "A"), IsiXROIUpdate(name: "D"))
            try? adapter.removeROI(IsiXROIID(rawValue: "D"))
        }
        check(viewer.names == ["C"] && viewer.steps == 3, "four changes of one command: \(viewer.steps - 2) steps")
        viewer.undo()
        check(viewer.names == ["A", "B"] && (viewer.list[1] as! ROI).rect == .zero, "one Undo after four changes gives back \(viewer.names), or another outline")

        // What is no edit, or did nothing.
        func leavesNoStep(_ what: String, _ change: () throws -> Void) {
            nextTurn()
            let before = viewer.steps
            PluginROIUndo.duringCommand { try? change() }
            check(viewer.steps == before, "\(what) left a step")
        }
        leavesNoStep("a selection") { _ = try adapter.updateROI(IsiXROIID(rawValue: "A"), IsiXROIUpdate(isSelected: true)) }
        check((viewer.list[0] as! ROI).selected, "the selection was not made")
        leavesNoStep("the text box of every ROI") { _ = try adapter.updateROIs(matching: IsiXROIQuery(), IsiXROIUpdate(isSelected: false, showsTextBox: true)) }
        leavesNoStep("an update of no ROI") { _ = try adapter.updateROIs(matching: IsiXROIQuery(prefix: "Z"), IsiXROIUpdate(name: "Z")) }
        leavesNoStep("a removal of no ROI") { _ = try adapter.removeROIs(matching: IsiXROIQuery(prefix: "Z")) }
        leavesNoStep("a removal of a ROI that is gone") { try adapter.removeROI(IsiXROIID(rawValue: "Z")) }
        leavesNoStep("an update refused") { _ = try adapter.updateROI(IsiXROIID(rawValue: "A"), IsiXROIUpdate(points: [], name: "E")) }
        leavesNoStep("a kind refused") { _ = try adapter.updateROI(IsiXROIID(rawValue: "A"), IsiXROIUpdate(kind: .line, name: "E")) }

        // Outside a command: a turn at a time.
        let before = viewer.steps
        for name in ["B1", "B2"] { _ = try adapter.updateROI(IsiXROIID(rawValue: viewer.names[1]), IsiXROIUpdate(name: name)) }
        check(viewer.steps == before + 1, "two changes of one turn: \(viewer.steps - before) steps")
        nextTurn()
        _ = try adapter.updateROI(IsiXROIID(rawValue: "B2"), IsiXROIUpdate(name: "B3"))
        check(viewer.steps == before + 2, "a change of another turn has no step of its own")
        nextTurn()

        // The user drags A, and the plugin names it at every move.
        viewer.add(toUndoQueue: "roi")
        ViewerUndoQueue.gestureStep = viewer.horos_undoQueue!.lastObject as AnyObject?
        for i in 0..<5 {
            _ = try adapter.updateROI(IsiXROIID(rawValue: viewer.names[0]), IsiXROIUpdate(name: "A\(i)"))
            nextTurn()
        }
        ViewerUndoQueue.gestureStep = nil
        check(viewer.steps == before + 3, "the answers to a drag left \(viewer.steps - before - 3) steps after its own")

        // A plugin that names the ROIs again whenever they change, told of an undo.
        viewer.answer = { _ = try? adapter.updateROIs(matching: IsiXROIQuery(), IsiXROIUpdate(name: "answer")) }
        let last = viewer.horos_undoQueue!.lastObject as AnyObject
        viewer.undo()
        check(viewer.names == ["answer", "answer"], "the plugin did not answer the undo: \(viewer.names)")
        check(viewer.steps == before + 2 && !viewer.horos_undoQueue!.contains(last), "the answer to an undo left its state in the queue, or a step of its own")
        if failures > 0 { exit(1) }
        print("ok: one step for a command or a turn, none for a selection or a refusal; Undo gives back the ROIs of before the plugin")
    }
}
'''

parts = [method('private static func isEdit(_ update'), method('func updateROIs(matching'), method('func removeROIs(matching'),
         method('func removeROI(_ id'), method('func updateROI(_ id')]
with tempfile.TemporaryDirectory(prefix='isix-plugin-roi-undo-') as folder:
    work = Path(folder)
    (work / 'Harness.swift').write_text('import AppKit\nimport IsiXROI\n' + PROGRAM.replace('@@ADAPTER@@', '\n'.join(parts)))
    built = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '5', '-suppress-warnings',
                            str(SOURCES / 'PluginROIUndo.swift'), str(work / 'Harness.swift'),
                            *isix_modules.module_flags('IsiXROI', work / 'modules'), '-o', str(work / 'harness')],
                           capture_output=True, text=True, timeout=900)
    if built.returncode:
        raise SystemExit('FAIL: the undo of the plugins does not compile over its doubles\n' + built.stderr[-6000:])
    ran = subprocess.run([str(work / 'harness')], capture_output=True, text=True, timeout=120)
    print(ran.stdout.strip())
    failures += [ran.stderr[-2000:]] if ran.returncode else []
for failure in failures:
    print('FAIL: ' + failure)
raise SystemExit(1 if failures else 0)
