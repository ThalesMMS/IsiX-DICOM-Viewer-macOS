#!/usr/bin/env python3
"""The commands on the selected ROIs reach the images that are not shown.

Select All ROIs in this Series selects the ROIs of every image, and they stay
selected while the series is scrolled; Lock, Unlock, Make Selected ROIs
Unselectable, Make All ROIs Selectable and Save Selected ROI(s)... acted on the
image shown alone, without a word. Delete All ROIs in this Series then took
those that were thought to be locked.

Compiled over three images of a stand-in viewer: ViewerROISelection's commands
and ViewerROIFiles.selection as they are, and the cases of the menu validation.
It is checked that each command asks once, only when images not shown have a
ROI for it, and changes what the answer says, as one undo step or none; that
Unlock and Make All ROIs Selectable undo the other two in the series; that the
lists saved have each selected ROI on its image and no other; and that the
menu offers a command whose ROIs are all on another image.

    python3 tests/test-roi-command-reach.py
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
from isix_modules import module_flags  # noqa: E402
from roi_edit_harness import SOURCES, members  # noqa: E402

EDITING, FILES, VALIDATION = 'ViewerController+ROI+Editing.swift', 'ViewerController+ROI.swift', 'ViewerMenuValidation.swift'

DOUBLES = r'''
import AppKit
import IsiXROI

let ROI_sleep = 0, ROI_drawing = 1, ROI_selected = 2, ROI_selectedModify = 3

public class ROI: NSObject {
    let name: String
    var roImode = ROI_sleep, locked = false, selectable = true, groupID: TimeInterval = 0
    init(_ name: String) { self.name = name }
}
final class ImageView { var curImage = 1 }
@MainActor public class ViewerController: NSObject {
    var horos_curMovieIndex: Int16 = 0, horos_maxMovieIndex: Int16 = 2
    var horos_imageView: ImageView? = ImageView()
    let lists: [NSMutableArray]
    var steps = 0
    init(_ rois: [[ROI]]) { lists = [NSMutableArray(array: rois.map { NSMutableArray(array: $0) }), NSMutableArray(array: rois.map { _ in NSMutableArray() })] }
    func horos_roiList(at index: Int) -> NSMutableArray? { lists[index] }
    func horos_pixList(at index: Int) -> NSMutableArray? { lists[index] }
    func add(toUndoQueue kind: String) { steps += 1 }
    func selectedROI() -> ROI? { ViewerROISlices(self, movie: 0)?.rois(at: horos_imageView!.curImage).last { $0.roImode == ROI_selected } }
    func selectedROIs() -> NSMutableArray? { nil }
    @objc func groupSelectedROIs(_ sender: Any?) {}
    @objc func ungroupSelectedROIs(_ sender: Any?) {}
    @objc func lockSelectedROIs(_ sender: Any?) {}
    @objc func unlockSelectedROIs(_ sender: Any?) {}
    @objc func makeSelectedROIsUnselectable(_ sender: Any?) {}
    @objc func makeAllROIsSelectable(_ sender: Any?) {}
}
@MainActor var failures = 0
@MainActor func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { print("FAIL: " + message()); failures += 1 } }
'''

DRIVER = r'''
import AppKit
import IsiXROI

@MainActor func run() {
    typealias Selection = ViewerROISelection
    let rois = ["a", "b", "c", "d"].map { ROI($0) }
    // Image 1, the one shown, has b and c.
    let viewer = ViewerController([[rois[0]], [rois[1], rois[2]], [rois[3]]])
    var asked: [String] = [], answer = Selection.Reach.series
    let ask: Selection.ReachQuestion = { reach, _ in
        asked.append("\(reach.shown.count) shown, \(reach.series.count) on \(reach.imageCount)")
        return answer
    }
    func select(_ chosen: [Int]) { for (i, roi) in rois.enumerated() { roi.roImode = chosen.contains(i) ? ROI_selected : ROI_sleep } }
    func locked() -> String { rois.filter(\.locked).map(\.name).joined() }
    func unselectable() -> String { rois.filter { !$0.selectable }.map(\.name).joined() }
    func enabled(_ action: Selector) -> Bool { Menu().enabled(action, viewer) }
    let lock = #selector(ViewerController.lockSelectedROIs(_:)), unlock = #selector(ViewerController.unlockSelectedROIs(_:))
    let unselect = #selector(ViewerController.makeSelectedROIsUnselectable(_:)), selectAll = #selector(ViewerController.makeAllROIsSelectable(_:))

    // The selection of the image shown: as always, without a question.
    select([1])
    Selection.setLocked(true, in: viewer, ask: ask)
    check(locked() == "b" && asked.isEmpty && viewer.steps == 1, "one image, lock: \(locked()), \(asked)")
    Selection.setLocked(false, in: viewer, ask: ask)
    Selection.makeSelectedUnselectable(in: viewer, ask: ask)
    check(locked() == "" && unselectable() == "b" && asked.isEmpty, "one image, unlock and unselectable: \(locked()), \(unselectable()), \(asked)")
    Selection.makeAllSelectable(in: viewer, ask: ask)
    check(unselectable() == "" && asked.isEmpty && viewer.steps == 4, "one image, selectable: \(unselectable()), \(asked)")

    // The series selected.
    select([0, 1, 2, 3])
    answer = .cancel
    Selection.setLocked(true, in: viewer, ask: ask)
    check(locked() == "" && viewer.steps == 4 && asked == ["2 shown, 4 on 3"], "cancelled: \(locked()), \(asked)")
    answer = .image
    Selection.setLocked(true, in: viewer, ask: ask)
    check(locked() == "bc" && viewer.steps == 5, "this image only: \(locked())")
    answer = .series
    Selection.setLocked(true, in: viewer, ask: ask)
    check(locked() == "abcd" && viewer.steps == 6, "the series locked: \(locked())")
    check(ViewerROISlices(viewer, movie: 0)!.all.joined().filter { !$0.locked }.isEmpty, "Delete All would take a ROI")
    Selection.setLocked(false, in: viewer, ask: ask)
    Selection.makeSelectedUnselectable(in: viewer, ask: ask)
    check(locked() == "" && unselectable() == "abcd", "the series unlocked and unselectable: \(locked()), \(unselectable())")
    asked = []
    Selection.makeAllSelectable(in: viewer, ask: ask)
    check(unselectable() == "" && asked == ["2 shown, 4 on 3"], "the series selectable: \(unselectable()), \(asked)")

    // A file of the ROIs selected on three images.
    select([0, 2, 3])
    let lists = ViewerROIFiles.selection(Selection.reach(in: viewer, Selection.isSelected), of: viewer)
    check(lists.map { $0.map { $0.map(\.name).joined() } } == [["a", "c", "d"], ["", "", ""]], "the lists saved: \(lists.map { $0.map { $0.map(\.name) } })")

    // The menu, with nothing for a command on the image shown.
    viewer.horos_imageView!.curImage = 0
    rois[0].locked = true
    select([])
    check(!enabled(lock) && enabled(unlock) && !enabled(unselect) && !enabled(selectAll), "the menu without a selection")
    select([1])
    check(enabled(lock) && enabled(unselect), "the menu with the selection on another image")
    rois[0].locked = false
    rois[3].selectable = false
    check(!enabled(unlock) && enabled(selectAll), "the menu with an unselectable ROI on another image")
    rois[1].locked = true
    check(enabled(unlock), "Unlock with a locked ROI selected on another image")

    print(failures == 0 ? "ok" : "\(failures) failures")
    exit(failures == 0 ? 0 : 1)
}
MainActor.assumeIsolated { run() }
'''


def main():
    selection = (SOURCES / EDITING).read_text(encoding='utf-8')
    commands = selection[selection.index('    // MARK: Commands that can reach the series'):selection.index('    /// Brings `roi` to the front of the image\'s list')]
    validation = (SOURCES / VALIDATION).read_text(encoding='utf-8')
    first = validation.index('        case #selector(ViewerController.ungroupSelectedROIs(_:)):')
    cases = validation[first:validation.index('        case #selector(ViewerController.mergeBrushROI(_:)):')]
    program = '\n'.join((
        DOUBLES, members('ViewerController+ROIState.swift', '@MainActor struct ViewerROISlices {'),
        '@MainActor enum ViewerROISelection {', commands, '}',
        '@MainActor enum ViewerROIFiles {', members(FILES, 'static func selection(_ reach: ROICommandReach<ROI>'), '}',
        '@MainActor struct Menu {',
        members(VALIDATION, 'private func roisOfCurrentImage(', 'private func otherImage(', 'private func isSelected('),
        '    func enabled(_ action: Selector, _ viewer: ViewerController) -> Bool {\n        struct State { var isEnabled = false }\n        var state = State()\n        switch action {',
        cases, '        default: fatalError("no such case")\n        }\n        return state.isEnabled\n    }\n}'))
    with tempfile.TemporaryDirectory(prefix='roi-command-reach-') as folder:
        work = Path(folder)
        (work / 'commands.swift').write_text(program, encoding='utf-8')
        (work / 'main.swift').write_text(DRIVER, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', '-module-cache-path', str(work / 'cache'),
                                *module_flags('IsiXROI', work / 'modules'), str(work / 'commands.swift'), str(work / 'main.swift'), '-o', str(work / 'check')],
                               capture_output=True, text=True, timeout=400)
        if built.returncode:
            print('FAIL: the ROI commands do not compile with their doubles\n' + '\n'.join(line for line in built.stderr.splitlines() if ' error: ' in line)[:6000])
            return 1
        ran = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        print((ran.stdout + ran.stderr).strip()[-3000:])
        if ran.returncode:
            return 1
    print('PASS: Lock, Unlock, the selectable commands and Save Selected reach the ROIs of the series, and ask first')
    return 0


if __name__ == '__main__':
    sys.exit(main())
