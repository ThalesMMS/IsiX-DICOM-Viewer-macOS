#!/usr/bin/env python3
"""Deleting in the ROI Manager, or with Remove in the menu of a ROI, removes
only the ROIs given, as the Delete key does.

New ROIs are all "Unnamed" by default. The Manager used to delete by name,
which removed every ROI of the series sharing the selected one's name, on
every slice. It now hands the selected ROI objects to -[DCMView deleteROIs:],
which removes them as the Delete key removes selected ROIs: one undo step,
locked ROIs kept, a grouped ROI's group removed with it.

Remove took its ROI out of the list of the image shown, with no undo step: an
undo did not bring it back, a length across slices stayed on the others and a
group kept its other ROIs. It now goes through the same method.

The locked ROIs of that group stay, as when they are deleted themselves. ROIs
pasted on the image of the originals are grouped among themselves alone: they
kept the number of the group, and deleting the copy deleted the originals.

The production -deleteROIs:, -deleteROIGroupID: and -removeROIFromSliceOrVolume:
(DCMView+ROIEditing.swift, with ROIEventEmitter) and the action of Remove
(ViewerContextualMenuBuilder.swift) run here against stand-ins for ROI and for
the DCMView state they touch. A ROI shown on all the images of the series, one
object in every slice list, goes from all of them, wherever it was drawn: taken
off the slice where it was drawn alone, it was saved nowhere, and off another
one, it came back there at the next opening. The Manager's action is checked to call it and no
longer to delete by name.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from isix_modules import module_flags  # noqa: E402

root = Path(__file__).resolve().parents[1]
swift = (root / 'Horos/Sources/DCMView+ROIEditing.swift').read_text()


def method(start_text, swift=swift):
    start = swift.index(start_text)
    return swift[start:swift.index('\n    }\n', start) + 7]


methods = method('    @objc(deleteROIs:)\n') + method('    @objc(deleteROIGroupID:)\n') + \
    method('    @objc(removeROIFromSliceOrVolume:)\n') + method('    /// Sends `selector` with `argument` to the window controller')
assert 'renewGroups(ofPasted: roiArray)' in method('    @objc(paste:)\n'), 'a paste keeps the groups of the originals'
start = swift.index('private func renewGroups(ofPasted ')
renew = swift[start:swift.index('\n}\n', start) + 3]
menu = (root / 'Horos/Sources/ViewerContextualMenuBuilder.swift').read_text()
remove = method('    func removeROI(of source: NSMenuItem?)', menu)
# The notifications go through ROIEventEmitter, compiled as it is, without the
# main actor of the view it serves.
emitter = (root / 'Horos/Sources/ROIEventEmitter.swift').read_text().replace('@MainActor\n', '')

code = r"""
import Cocoa
import IsiXROI
let ROI_sleep = 0, ROI_selected = 2
extension NSNotification.Name {
    static let OsirixRemoveROI = NSNotification.Name("OsirixRemoveROINotification")
    static let OsirixROIRemovedFromArray = NSNotification.Name("OsirixROIRemovedFromArrayNotification")
    static let OsirixROISelected = NSNotification.Name("OsirixROISelectedNotification")
    static let OsirixAddROI = NSNotification.Name("OsirixAddROINotification")
    static let OsirixROIChange = NSNotification.Name("OsirixROIChangeNotification")
}
// The guards of HorosObjCException+Guards.swift, running each body.
enum HorosObjCException {
    @discardableResult
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
    static func caught(_ body: () -> Void, catch handler: (NSException) -> Void) { body() }
    @discardableResult
    static func logged(_ function: String, stack: Bool = false, _ body: () -> Void) -> Bool { body(); return false }
    @discardableResult
    static func synchronized<T>(_ object: AnyObject?, _ body: () -> T) -> T { body() }
    @discardableResult
    static func raisingToCaller<T>(_ body: () -> T) -> T { body() }
    static func throwing<T, Failure: Error>(_ failure: (NSException) -> Failure, _ body: () throws -> T) throws -> T { try body() }
}

func roiEditingTry(_ body: () -> Void) -> NSException? { body(); return nil }
func logROIEditingException(_ exception: NSException, _ function: StaticString, stack: Bool = true) { print(exception) }
class ROI: NSObject {
    @objc dynamic var locked = false
    @objc dynamic var groupID: TimeInterval = 0
    var name = "Unnamed"
    weak var curView: DCMView?
    var isAliased = false
}
final class HorosVolumeLengthROI: ROI {}
RENEW
// What removes the ROIs of the menu of a ROI.
struct RemoveCommand {
REMOVE
}
final class Window: NSObject {
    var undoSteps = 0
    weak var view: DCMView?
    /// The ROIs of every slice as the last step has them.
    var step: [[ROI]] = []
    @objc(addToUndoQueue:) func addToUndoQueue(_ what: String) {
        guard what == "roi" else { return }
        undoSteps += 1
        step = (view?.horos_dcmRoiList ?? []).map { ($0 as! NSMutableArray).map { $0 as! ROI } }
    }
}
final class DCMView: NSObject {
    static var horos_static_drawLock: NSRecursiveLock? = NSRecursiveLock()
    var horos_curRoiList: NSMutableArray? = NSMutableArray()
    var horos_dcmRoiList: NSMutableArray?
    func is2DViewer() -> Bool { true }
    var window = Window()
    var stops = 0, successors = 0, needsDisplay = false
    func windowController() -> Any! { window }
    func stopROIEditingForce(_ force: Bool) { stops += 1 }
    func selectSuccessorOfDeletedROIs() { successors += 1 }
METHODS
}
func check(_ ok: Bool, _ what: String, line: Int = #line) { if !ok { print("FAIL line \(line): " + what); exit(1) } }
func roi() -> ROI { ROI() }
func has(_ list: NSMutableArray?, _ r: ROI) -> Bool { (list?.indexOfObjectIdentical(to: r) ?? NSNotFound) != NSNotFound }

var removed: [AnyObject] = []
NotificationCenter.default.addObserver(forName: .OsirixRemoveROI, object: nil, queue: nil) { removed.append($0.object as AnyObject) }

// Three unnamed ROIs on this slice and one on another slice.
let a = roi(), b = roi(), c = roi(), elsewhere = roi()
let otherSlice = NSMutableArray(array: [elsewhere])
let v = DCMView()
v.horos_curRoiList = NSMutableArray(array: [a, b, c])

v.deleteROIs([b])
check(v.horos_curRoiList!.count == 2 && !has(v.horos_curRoiList, b), "b removed")
check(has(v.horos_curRoiList, a) && has(v.horos_curRoiList, c), "a and c kept")
check(otherSlice.count == 1 && removed.count == 1 && removed[0] === b, "b notified, other slice kept")
check(v.window.undoSteps == 1 && v.stops == 1 && v.successors == 1, "one undo step, editing stopped, successor")

// Several rows at once, in any order and repeated: each removed once, one undo step.
removed.removeAll()
v.deleteROIs([c, a, c])
check(v.horos_curRoiList!.count == 0 && removed.count == 2 && v.window.undoSteps == 2, "several rows")

// A locked ROI stays, and nothing to remove records no undo step.
let locked = roi(); locked.locked = true
v.horos_curRoiList = NSMutableArray(array: [locked])
removed.removeAll()
v.deleteROIs([locked])
v.deleteROIs([])
v.deleteROIs([elsewhere])
check(v.horos_curRoiList!.count == 1 && removed.count == 0 && v.window.undoSteps == 2 && otherSlice.count == 1, "locked kept")

// A grouped ROI takes its group with it, even when both rows are selected.
let g1 = roi(), g2 = roi(), single = roi()
g1.groupID = 42; g2.groupID = 42
v.horos_curRoiList = NSMutableArray(array: [g1, single, g2])
removed.removeAll()
v.deleteROIs([g1, g2])
check(v.horos_curRoiList!.count == 1 && v.horos_curRoiList![0] as AnyObject === single && removed.count == 2 && v.window.undoSteps == 3, "groups")

// The locked ROIs of the group stay, wherever they are in the list.
let free1 = roi(), lock1 = roi(), free2 = roi(), lock2 = roi()
for member in [lock1, free1, free2, lock2] { member.groupID = 42 }
lock1.locked = true; lock2.locked = true
v.horos_curRoiList = NSMutableArray(array: [lock1, free1, free2, lock2])
removed.removeAll()
v.deleteROIs([free2])
check(v.horos_curRoiList!.count == 2 && has(v.horos_curRoiList, lock1) && has(v.horos_curRoiList, lock2) && removed.count == 2, "the locked ROIs of the group stay")

// Pasted beside the originals, as the clipboard gives them: with the numbers of their groups.
let originals = [roi(), roi(), roi(), roi(), roi()], copies = [roi(), roi(), roi(), roi(), roi()]
for (index, group) in [42.0, 42, 0, 43, 43].enumerated() {
    originals[index].groupID = group
    copies[index].groupID = group
}
renewGroups(ofPasted: copies)
check(copies[0].groupID == copies[1].groupID && copies[2].groupID == 0 && copies[3].groupID == copies[4].groupID, "the copies stay grouped among themselves")
check(Set((originals + copies).map(\.groupID)).count == 5, "each group pasted is a group of its own")
v.horos_curRoiList = NSMutableArray(array: originals + copies)
v.deleteROIs([copies[0]])
check(v.horos_curRoiList!.count == 8 && originals.allSatisfy { has(v.horos_curRoiList, $0) } && !has(v.horos_curRoiList, copies[1]), "deleting a copy leaves the originals")
// Remove, in the menu of a ROI of the second of three slices. The length crosses them all.
func series(_ slices: [[ROI]], shown: Int) -> DCMView {
    let view = DCMView()
    let lists = slices.map { NSMutableArray(array: $0) }
    view.horos_dcmRoiList = NSMutableArray(array: lists)
    view.horos_curRoiList = lists[shown]
    view.window.view = view
    for roi in slices.joined() { roi.curView = view }
    return view
}
func slices(_ view: DCMView) -> [[ObjectIdentifier]] {
    view.horos_dcmRoiList!.map { ($0 as! NSMutableArray).map { ObjectIdentifier($0 as AnyObject) } }
}
func ids(_ slices: [[ROI]]) -> [[ObjectIdentifier]] { slices.map { $0.map(ObjectIdentifier.init) } }
func remove(_ roi: ROI) {
    let item = NSMenuItem(title: "Remove", action: nil, keyEquivalent: "")
    item.representedObject = roi
    RemoveCommand().removeROI(of: item)
}
let below = roi(), polygon = roi(), other = roi(), length = HorosVolumeLengthROI()
let whole: [[ROI]] = [[below, length], [length, polygon, other], [length]]
var shown = series(whole, shown: 1)
removed.removeAll()
remove(polygon)
check(slices(shown) == ids([[below, length], [length, other], [length]]), "Remove takes its ROI alone")
check(removed.count == 1 && removed[0] === polygon, "Remove announces its ROI")
check(shown.window.undoSteps == 1 && ids(shown.window.step) == ids(whole), "Remove records one undo step, with the ROI in it")

shown = series(whole, shown: 1)
remove(length)
check(slices(shown) == ids([[below], [polygon, other], []]), "Remove takes a length off every slice")
check(shown.window.undoSteps == 1 && ids(shown.window.step) == ids(whole), "one undo step has the length on every slice")

polygon.groupID = 7; other.groupID = 7
shown = series(whole, shown: 1)
remove(polygon)
check(slices(shown) == ids([[below, length], [length], [length]]) && shown.window.undoSteps == 1, "Remove takes the group with it")
RemoveCommand().removeROI(of: nil)

// A ROI drawn on the first slice and shown on all of them, deleted there and on another one.
let everywhere = roi(), plain = roi()
everywhere.isAliased = true
let aliased: [[ROI]] = [[everywhere, plain], [everywhere, below], [everywhere]]
for slice in 0...2 {
    shown = series(aliased, shown: slice)
    removed.removeAll()
    shown.deleteROIs([everywhere])
    check(slices(shown) == ids([[plain], [below], []]), "a ROI of all the images, deleted on slice \(slice), goes from each")
    check(removed.count == 1 && shown.window.undoSteps == 1 && ids(shown.window.step) == ids(aliased), "announced once, with one undo step that has it on each")
}
shown = series([[plain], [plain, below]], shown: 0)
shown.deleteROIs([plain])
check(slices(shown) == ids([[], [plain, below]]), "a ROI of one image goes from the slice shown alone")
everywhere.locked = true
shown = series(aliased, shown: 1)
shown.deleteROIs([everywhere])
check(slices(shown) == ids(aliased) && shown.window.undoSteps == 0, "a locked ROI of all the images stays on each")
print("PASS: only the given ROIs, same-named ROIs kept, one undo step, locked kept, groups removed together")
""".replace('METHODS', methods).replace('REMOVE\n', remove).replace('RENEW\n', renew)

with tempfile.TemporaryDirectory(prefix='horos-roi-manager-delete-') as folder:
    p = Path(folder)
    (p / 'main.swift').write_text(code)
    (p / 'emitter.swift').write_text(emitter)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-module-cache-path', str(p / 'modules'), *module_flags('IsiXROI', p / 'isix'),
                    str(p / 'main.swift'), str(p / 'emitter.swift'), '-o', str(p / 'test')], check=True)
    subprocess.run([str(p / 'test')], check=True)

manager = (root / 'Horos/Sources/ROIManagerController.swift').read_text()
action = manager[manager.index('public func deleteROI(_ sender: Any!)'):]
action = action[:action.index('\n    }\n')]
assert 'deleteROIs(selectedROIs)' in action, 'the Manager no longer deletes the selected ROI objects'
assert 'deleteSeriesROIwithName' not in action, 'the Manager deletes by name again'
# DCMView is Swift: the selector is the method's @objc name.
assert '@objc(deleteROIs:)\n    public dynamic func deleteROIs(' in swift, 'deleteROIs: is not exposed to Objective-C'
assert 'add(NSLocalizedString("Remove", comment: "")' in menu, 'Remove, in the menu of a ROI, is not translated'
print('PASS: the ROI Manager and Remove delete only the ROIs given')
