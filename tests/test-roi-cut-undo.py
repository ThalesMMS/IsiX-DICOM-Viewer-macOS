#!/usr/bin/env python3
"""Cut leaves an undo step only when it removes a ROI.

Cmd-X with no ROI selected, or with a locked one alone, recorded a step all
the same: the next Cmd-Z changed nothing, and the step took one of the places
of the queue. Cut is now one gesture, as the Delete key is.

The real -cut: of DCMView+ROIEditing.swift, with the removal of ROIs and of
their groups and the gesture of DCMView+Mouse.swift, runs with the real undo
queue of the viewer (ViewerUndoQueue.swift, ViewerController+UndoQueue.swift)
over doubles of the viewer, its view and its ROIs. It is checked that:

* Cut with nothing selected, and with only a locked ROI selected, leaves no
  step, drops none of a full queue, and keeps what can be done again;
* Cut of a selected ROI, alone, with a locked one or with its group, is undone
  by one Cmd-Z, which leaves the steps before it, and done again by one redo;
* a full queue gives up its oldest step to such a Cut;
* in a window that is not a 2D viewer Cut still asks the window for the step.

    python3 tests/test-roi-cut-undo.py [<git revision>]

A revision reads the view's sources from it instead of the tree: the negative control.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
import objc_exception_guards  # noqa: E402
import roi_edit_harness  # noqa: E402
from isix_modules import module_flags  # noqa: E402

SKIPPED = 2
members = roi_edit_harness.members

DOUBLES = r'''
import AppKit
import IsiXPreferences
import IsiXROI

let ROI_sleep = 0, ROI_selected = 2

func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
func logROIEditingException(_ exception: NSException, _ function: StaticString) {}

extension Notification.Name {
    static let OsirixRemoveROI = Notification.Name("removeROI")
    static let OsirixROIChange = Notification.Name("roiChange")
}

public final class DCMPix: NSObject { var pixelSpacingX = 0.5, pixelSpacingY = 0.5 }

public class ROI: NSObject {
    var name: String
    var locked = false, isAliased = false, isUnlistedCopy = false
    var roImode = ROI_sleep
    var groupID: TimeInterval = 0
    var persistentID: UUID?
    var pix: DCMPix?
    var pixelSpacingX = 0.5, pixelSpacingY = 0.5
    init(_ name: String) { self.name = name }

    func undoCopy() -> ROI? {
        let copy = ROI(name)
        copy.locked = locked
        copy.groupID = groupID
        return copy
    }
    var editSignature: Int { "\(name)|\(locked)|\(groupID)".hashValue }
    static func releasingAnnounced(_ body: () -> Void) { body() }
}
public final class HorosVolumeLengthROI: ROI { var volumeIdentifier: String? }

@MainActor enum ROIEventEmitter {
    static func willRemove(_ roi: ROI) {}
    static func removedFromList() {}
}
@MainActor enum ViewerROIEdits { static func post(_ name: Notification.Name, _ roi: Any?) {} }
@MainActor enum ViewerIntersliceMeasure { static func expire(_ roi: ROI) {} }

struct Session {
    let preferences: any PreferenceStore = {
        let preferences = MemoryPreferences([:])
        preferences.set(20, for: ReconstructionPreferences.undoQueueSize)
        return preferences
    }()
}

/// The controller of any window with views: what its undo queue was asked for.
@MainActor public class OSIWindowController: NSObject {
    var asked: [String] = []
    @objc dynamic public func undo(_ sender: Any!) {}
    @objc dynamic public func redo(_ sender: Any!) {}
    @objc(addToUndoQueue:) dynamic public func add(toUndoQueue string: String!) { asked.append(string) }
    func inputAddToUndoQueue(_ what: String) { add(toUndoQueue: what) }
}
@MainActor func inputMessages(_ controller: Any?) -> OSIWindowController? { controller as? OSIWindowController }

/// A viewer of one series of two images.
@MainActor public final class ViewerController: OSIWindowController {
    let horos_maxMovieIndex: Int16 = 1, horos_curMovieIndex: Int16 = 0
    var horos_undoQueue: NSMutableArray? = NSMutableArray()
    var horos_redoQueue: NSMutableArray? = NSMutableArray()
    var horos_imageView: DCMView?
    let sessionGraph = Session()
    let images = NSMutableArray(array: [DCMPix(), DCMPix()])
    let lists = NSMutableArray(array: [NSMutableArray(), NSMutableArray()])
    func horos_pixList(at index: Int) -> NSMutableArray? { images }
    func horos_roiList(at index: Int) -> NSMutableArray? { lists }
    func volumeLengthROIs(forMovieIndex index: Int) -> [HorosVolumeLengthROI]! { [] }
    func register(_ roi: HorosVolumeLengthROI!, movieIndex: Int, anchor: AnyObject?) {}
    func attach(_ roi: HorosVolumeLengthROI!, movieIndex: Int) {}
}

/// The undo steps of a row of the orthogonal MPR.
@MainActor final class ReconstructionROIUndo {
    static var rows: [ObjectIdentifier: ReconstructionROIUndo] = [:]
    static func of(_ view: DCMView) -> ReconstructionROIUndo? { rows[ObjectIdentifier(view)] }
    var gestures: [String] = []
    func gestureBegan(on view: DCMView) { gestures.append("began with \(view.horos_curRoiList!.count)") }
    func gestureEnded(on view: DCMView) { gestures.append("ended with \(view.horos_curRoiList!.count)") }
}

/// The deletions of the 3D MPR and of the curved MPR: tests/test-mpr-roi-deletion-undo.py runs them.
@MainActor enum ReconstructionROIDeletions {
    static func began(on view: DCMView) {}
    static func ended(on view: DCMView) {}
}

/// A view of `controller`, on the first image of `lists`.
@MainActor public final class DCMView: NSObject {
    let controller: OSIWindowController, lists: NSMutableArray
    var curImage: Int16 = 0
    var needsDisplay = false
    var horos_drawingROI = false
    var horos_curROI: ROI?
    static let horos_static_drawLock: NSRecursiveLock? = NSRecursiveLock()
    init(_ controller: OSIWindowController, _ lists: NSMutableArray) {
        self.controller = controller
        self.lists = lists
        super.init()
        (controller as? ViewerController)?.horos_imageView = self
    }
    var horos_curRoiList: NSMutableArray? { lists.object(at: Int(curImage)) as? NSMutableArray }
    var horos_dcmRoiList: NSMutableArray? { lists }
    func windowController() -> Any? { controller }
    func is2DViewer() -> Bool { controller is ViewerController }
    func copy(_ sender: Any!) {}
    func setIndex(_ index: Int16) { curImage = index }
    func roiSet(_ roi: ROI?) {}
    func cancelLengthPlacement() {}
    func stopROIEditing() {}
    func selectSuccessorOfDeletedROIs() {}
    func sendToWindowController(_ selector: String, _ argument: Any?) {
        _ = controller.perform(NSSelectorFromString(selector), with: argument)
    }
@@VIEW@@
}

extension ViewerUndoQueue {
@@GESTURE@@
}

@@FILESCOPE@@
'''

DRIVER = r'''
import AppKit

nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failures += 1 } }

@MainActor func run() {
    let viewer = ViewerController(), view = DCMView(viewer, viewer.lists)
    var names: [String] { view.horos_curRoiList!.map { ($0 as! ROI).name } }
    var steps: Int { viewer.horos_undoQueue!.count }
    /// Cmd-X, with the ROIs called `selected` selected.
    func cut(_ selected: String...) {
        for case let roi as ROI in view.horos_curRoiList! { roi.roImode = selected.contains(roi.name) ? ROI_selected : ROI_sleep }
        view.cut(nil)
    }
    /// A ROI drawn on the image, as one step.
    func draw(_ name: String, locked: Bool = false, group: TimeInterval = 0) {
        viewer.add(toUndoQueue: "roi")
        let roi = ROI(name)
        roi.locked = locked
        roi.groupID = group
        view.horos_curRoiList!.add(roi)
    }

    cut()
    check(steps == 0, "Cut on an image without ROIs: \(steps) steps")
    draw("a")
    draw("locked", locked: true)
    draw("b")
    cut()
    check(steps == 3 && names == ["a", "locked", "b"], "Cut with nothing selected: \(steps) steps, \(names)")
    cut("locked")
    check(steps == 3 && names == ["a", "locked", "b"], "Cut of a locked ROI: \(steps) steps, \(names)")

    // What was undone can still be done again.
    viewer.undo(nil)
    cut()
    cut("locked")
    check(steps == 2 && viewer.horos_redoQueue!.count == 1, "Cut of nothing after an undo: \(steps) steps, \(viewer.horos_redoQueue!.count) to redo")
    viewer.redo(nil)
    check(names == ["a", "locked", "b"], "a redo after a Cut of nothing: \(names)")

    cut("a")
    check(steps == 4 && names == ["locked", "b"], "Cut of a ROI: \(steps) steps, \(names)")
    viewer.undo(nil)
    check(steps == 3 && names == ["a", "locked", "b"], "Cut of a ROI undone: \(steps) steps, \(names)")
    viewer.redo(nil)
    check(names == ["locked", "b"], "Cut of a ROI done again: \(names)")
    cut("locked", "b")
    check(steps == 5 && names == ["locked"], "Cut of a ROI with a locked one: \(steps) steps, \(names)")
    viewer.undo(nil)
    check(names == ["locked", "b"], "Cut of a ROI with a locked one undone: \(names)")

    draw("c", group: 7)
    draw("d", group: 7)
    let before = steps
    cut("c")
    check(steps == before + 1 && names == ["locked", "b"], "Cut of a group: \(steps - before) steps, \(names)")
    viewer.undo(nil)
    check(steps == before && names == ["locked", "b", "c", "d"], "Cut of a group undone: \(names)")

    while steps < 20 { draw("e") }
    let oldest = viewer.horos_undoQueue!.firstObject as AnyObject
    cut()
    cut("locked")
    check(steps == 20 && viewer.horos_undoQueue!.firstObject as AnyObject === oldest, "Cut of nothing took a place of a full queue")
    cut("b")
    check(steps == 20 && viewer.horos_undoQueue!.firstObject as AnyObject !== oldest, "Cut of a ROI with a full queue: \(steps) steps")
    viewer.undo(nil)
    check(names.contains("b"), "Cut of a ROI with a full queue undone: \(names)")

    let window = OSIWindowController(), plane = DCMView(window, [NSMutableArray(array: [ROI("point")])])
    (plane.horos_curRoiList!.firstObject as! ROI).roImode = ROI_selected
    plane.cut(nil)
    check(window.asked == ["roi"] && plane.horos_curRoiList!.count == 0, "Cut in another window: \(window.asked)")

    // A window of the orthogonal MPR has the steps of its own planes, which keep one only if a ROI changed.
    let orthogonal = OSIWindowController(), coronal = DCMView(orthogonal, [NSMutableArray(array: [ROI("length")])]), row = ReconstructionROIUndo()
    ReconstructionROIUndo.rows[ObjectIdentifier(coronal)] = row
    (coronal.horos_curRoiList!.firstObject as! ROI).roImode = ROI_selected
    coronal.cut(nil)
    check(row.gestures == ["began with 1", "ended with 0"] && orthogonal.asked.isEmpty, "Cut on the coronal of the orthogonal MPR: \(row.gestures), \(orthogonal.asked)")

    print(failures == 0 ? "ok" : "\(failures) failures")
    exit(failures == 0 ? 0 : 1)
}

MainActor.assumeIsolated { run() }
'''


def main():
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return SKIPPED
    current = roi_edit_harness.SOURCES
    with tempfile.TemporaryDirectory(prefix='horos-cut-undo-') as directory:
        work = Path(directory)
        if len(sys.argv) > 1:  # The view's sources of the revision, where members() reads them.
            name = 'DCMView+ROIEditing.swift'
            text = subprocess.check_output(['git', '-C', str(roi_edit_harness.ROOT), 'show', f'{sys.argv[1]}:Horos/Sources/{name}'])
            (work / name).write_bytes(text)
            roi_edit_harness.SOURCES = work
        view = members('DCMView+ROIEditing.swift', 'public dynamic func cut(_ sender: Any!)', 'public dynamic func removeROI(fromSliceOrVolume',
                       'public dynamic func deleteROIGroupID(')
        roi_edit_harness.SOURCES = current
        files = {'guards.swift': 'import Foundation\n' + objc_exception_guards.STAND_IN,
                 'doubles.swift': DOUBLES.replace('@@VIEW@@', view)
                 .replace('@@GESTURE@@', members('DCMView+Mouse.swift', 'static func gestureBegan(on view', 'static func gestureEnded(on view'))
                 .replace('@@FILESCOPE@@', members('ViewerController+ROIState.swift', '@MainActor struct ViewerROISlices')
                          + members('ViewerController+RetrieveAndView.swift', 'func postViewerNotification(')),
                 'main.swift': DRIVER,
                 **{name: (current / name).read_text(encoding='utf-8') for name in ('ViewerUndoQueue.swift', 'ViewerController+UndoQueue.swift')}}
        for name, text in files.items():
            (work / name).write_text(text, encoding='utf-8')
        flags = module_flags('IsiXROI', work / 'modules') + module_flags('IsiXPreferences', work / 'modules')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', '-module-name', 'CutUndo',
                                '-module-cache-path', str(work / 'cache'), *flags, *(str(work / name) for name in files),
                                '-o', str(work / 'check')], capture_output=True, text=True, timeout=300)
        if built.returncode:
            print('FAIL: Cut does not compile with its doubles\n' + built.stderr[-4000:])
            return 1
        run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip().splitlines()[-1:] != ['ok']:
            print((run.stdout.strip() or run.stderr.strip()[-1500:]) + f'\nFAIL: exit {run.returncode}')
            return 1
    print('PASS: Cut leaves an undo step only when it removes a ROI')
    return 0


if __name__ == '__main__':
    sys.exit(main())
