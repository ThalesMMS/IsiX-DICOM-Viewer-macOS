#!/usr/bin/env python3
"""Each edit of the name, comment or look of ROIs is one undo step.

The ROI Manager and ROI Info changed them without recording one, and the undo
of a viewer puts back all its ROIs as they were at the last step: the first
Cmd-Z after naming and commenting lesions took their names and comments with
the last drawing.

The whole ROIManagerController.swift and the edits of ROIWindow.swift run over
doubles (roi_edit_harness.py), with ROIEditSteps.swift;
the doubles record what the ROIs held at each step. It is checked that:

* naming and commenting ROIs in the Manager, in the list or in the inspector,
  is a step for each edit, recorded before it, with every ROI and what the
  edits before it made;
* a colour, an opacity or a thickness dragged is one step for the drag, the
  next drag another, and so is a change after an undo took the step;
* a colour given to ROIs in the Manager is announced for each of them, and the
  list made again for it leaves the colour chosen in the well and the name
  being typed in its field, which goes with another name or another selection;
* a check, a group and the ungrouping are one step for all the ROIs selected;
* the state a step records keeps the group of each ROI and whether it is hidden,
  and a plain copy of a hidden ROI is visible;
* ROI Info records one step for the keys of one editing of the name, one for a
  drag, with "All with same name" too, and one for the fields it stores as it
  closes or is left for the viewer, before an undo there closes it; left as it
  was opened it is none, and changes nothing of the ROI; a ROI removed closes it;
* the menu's thicker and thinner lines are one step for the ROIs selected;
* an edit that leaves the values as they are is no step, nor is one of a ROI
  the viewer does not list.

    python3 tests/test-roi-property-undo.py
"""
import sys

import roi_edit_harness
from roi_edit_harness import members

INFO = r'''
import AppKit
import IsiXROI

func roiChartUInt16(_ value: Double) -> UInt16 { UInt16(min(max(value, 0), 65535)) }
extension ROI { static func saveDefaultSettings() {} }
/// What ROI Info announces as changed.
@MainActor enum ROIEventEmitter {
    static var announced: [ROI] = []
    static func changed(_ roi: ROI) { announced.append(roi) }
}

/// ROI Info: its fields, and the application's edits of the ROI.
@MainActor final class ROIWindow: NSWindowController {
    var roi: ROI?
    var curController: ViewerController?
    var closing = false
    var allWithSameNameButton: NSButton? = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let name: NSComboBox! = NSComboBox()
    let comments: NSTextView! = NSTextView()
    var getName: Timer?
    var previousName: String?
    var previousComments: String?
    var namesakes: [ROI]?
    var renamed: Set<ObjectIdentifier>?
    let undoSteps = ROIEditSteps()

    convenience init(roi: ROI, _ viewer: ViewerController) {
        self.init(window: managerWindow())
        // The nib has the controller as the delegate of the window.
        window!.delegate = unsafeBitCast(self, to: NSWindowDelegate.self)
        self.roi = roi
        curController = viewer
        name.stringValue = roi.name
        comments.string = roi.comments ?? ""
        (previousName, previousComments) = (name.stringValue, comments.string)
        undoSteps.presses = { presses }
    }
''' + members('ROIWindow.swift', 'private func storeNameAndComments() -> Bool {', 'private func reloadFields()', '    @objc(windowDidResignKey:)', '    func removeROI(_ note: NSNotification!)',
              'private func recordStep(', 'private func othersWithSameName()',
              'private func typeName(', 'private func roisNamed(', 'private func shareName()', 'private func share(with', 'private func endNameEditing()',
              'private static func sameLook(', '    public func controlTextDidEndEditing(', '    public func allWithSameName() -> Bool',
              '    func getName(_ theTimer: Timer!) {', '    func setAllMatchingROIsToSameParams(as iROI: ROI!, withNewName',
              '    func setAllMatchingROIsToSameParams(as iROI: ROI!, matchingName', '    public func setTextData(_ sender: Any!)',
              '    public func setThickness(_ sender: NSSlider!)', '    public func setOpacity(_ sender: NSSlider!)',
              '    public func setColor(_ sender: NSColorWell!)', '    @objc(windowWillClose:)') + '}\n' \
    + members('ROIWindow.swift', 'private func objcEqualStrings(') + '''
/// The presses of the mouse so far.
@MainActor var presses: UInt32 = 0
'''

MENU = 'import AppKit\n@MainActor enum ViewROIEditing {\n' + members('ViewROIEditing.swift', 'static func changeThickness(') + '}\n'
# The snapshot of a ROI is in its group, which a plain copy of it is not.
SNAPSHOT = '''
import AppKit
import IsiXROI
enum Snapshot {
class ROI: NSObject, NSCopying {
    var _type = ToolMode.tROI
    var _groupID: TimeInterval = 0, isPresentationAnnotation = false, _hidden = false, seriesTie: ROISeriesTie?
    func copy(with zone: NSZone?) -> Any { ROI() }
    func duplicate(reduceBrush: Bool) -> ROI? { ROI() }
''' + members('ROI.swift', 'final func undoCopy() -> ROI? {') + '}\n}\n'

DRIVER = r'''
import AppKit

@MainActor func slider(_ value: Double) -> NSSlider { NSSlider(value: value, minValue: 0.05, maxValue: 20, target: nil, action: nil) }
@MainActor func send(_ control: NSControl) { _ = control.sendAction(control.action, to: control.target) }
func color(_ red: CGFloat) -> NSColor { NSColor(calibratedRed: red, green: 0, blue: 0, alpha: 1) }

/// The ROIs announced as changed, with the red they had then.
@MainActor final class Heard: NSObject {
    var rois: [ROI] = [], reds: [UInt16] = []
    @objc func changed(_ note: Notification) { if let roi = note.object as? ROI { rois.append(roi); reds.append(roi.rgbcolor.red) } }
}

@MainActor func manager() {
    let lesions = [ROI("Oval 1"), ROI("Oval 2"), ROI("Oval 3")]
    let viewer = ViewerController([lesions, [ROI("Oval 4")]])
    let manager = Manager(viewer)
    let steps = Mirror(reflecting: manager.controller).children.first { $0.label == "undoSteps" }!.value as! ROIEditSteps
    steps.presses = { presses }
    /// The steps `edit` records.
    func recorded(_ edit: () -> Void) -> [[String]] {
        let before = viewer.steps.count
        edit()
        return Array(viewer.steps[before...])
    }
    /// One step, with the ROIs as they were before the edit.
    func one(_ what: String, _ edit: () -> Void) {
        let former = viewer.rois.map(describe), found = recorded(edit)
        check(found == [former], "\(what): \(found.count) steps, \(found.first == former ? "the first right" : "not of before the edit")")
        check(viewer.rois.map(describe) != former, "\(what): nothing was edited")
        settle()
    }
    func none(_ what: String, _ edit: () -> Void) {
        let found = recorded(edit)
        check(found.isEmpty, "\(what): \(found.count) steps")
        settle()
    }

    // Three lesions named and commented.
    for (i, lesion) in lesions.enumerated() {
        manager.select([lesion])
        one("the name of lesion \(i + 1)") { manager.nameField.stringValue = "Lesion \(i + 1)"; send(manager.nameField) }
        none("the same name again") { send(manager.nameField) }
        manager.select([lesion])
        one("the comment of lesion \(i + 1)") { manager.type("comment \(i + 1)"); manager.leaveField() }
        none("the comment left as it is") { manager.window.makeFirstResponder(manager.comments); manager.leaveField() }
    }
    check(viewer.steps.last!.count == 4 && viewer.steps.last![0].hasPrefix("Lesion 1|comment 1|") && viewer.steps.last![2].hasPrefix("Lesion 3||"),
          "the step of the last comment: \(viewer.steps.last!)")
    let column = manager.outline.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("name"))!
    let row = manager.outline.item(atRow: 0)!
    one("a name in the list") { manager.controller.outlineView(manager.outline, setObjectValue: "Liver", for: column, byItem: row) }
    none("the same name in the list") {
        manager.controller.outlineView(manager.outline, setObjectValue: "Liver", for: column, byItem: manager.outline.item(atRow: 0)!)
    }

    // A drag sends many changes; the next one is another step.
    manager.select([lesions[0], lesions[1]])
    let drags: [(String, (Double) -> Void)] = [
        ("opacity", { manager.opacity.doubleValue = $0 / 20; send(manager.opacity) }),
        ("thickness", { manager.thickness.doubleValue = $0; send(manager.thickness) }),
        ("colour", { manager.colorWell.color = color($0 / 20); send(manager.colorWell) }),
    ]
    for (what, drag) in drags {
        presses += 1
        one("the \(what) dragged") { for value in stride(from: 5.0, through: 9, by: 0.5) { drag(value) } }
        presses += 1
        none("the \(what) where it was") { drag(9) }
        one("the \(what) dragged again") { drag(12); drag(13) }
        viewer.undone()
        one("the \(what) after an undo") { drag(15); drag(16) }
    }

    // Each ROI recoloured is announced, once it has the colour, to what draws it elsewhere; the well keeps what was chosen.
    let heard = Heard()
    NotificationCenter.default.addObserver(heard, selector: #selector(Heard.changed(_:)), name: .OsirixROIChange, object: nil)
    manager.colorWell.color = color(0.3)
    send(manager.colorWell)
    let chosen = lesions[0].rgbcolor.red
    check(heard.rois == Array(lesions[0...1]) && heard.reds == [chosen, chosen], "two ROIs recoloured, \(heard.rois.count) announced")
    settle()
    check(heard.rois.count == 2 && lesions[0].rgbcolor.red == chosen && abs(manager.colorWell.color.redComponent - 0.3) < 1e-9, "the list made again changed the colour chosen")
    NotificationCenter.default.removeObserver(heard)

    // A name typed and not entered yet, then a colour: the list made again leaves it in the field.
    func typed(_ name: String) {
        manager.window.makeFirstResponder(manager.nameField)
        guard let editor = manager.nameField.currentEditor() as? NSTextView else { return check(false, "the name field is not edited") }
        editor.insertText(name, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
    }
    manager.select([lesions[2]])
    typed("Cyst")
    manager.colorWell.color = color(0.6)
    send(manager.colorWell)
    settle()
    check(manager.nameField.stringValue == "Cyst", "a colour chosen took the name being typed: \(manager.nameField.stringValue)")
    one("the name typed before the colour") { send(manager.nameField) }
    check(lesions[2].name == "Cyst", "the name typed before the colour was not given: \(lesions[2].name ?? "nil")")
    // The ROI has another name, as after an undo, or another one is selected.
    typed("late")
    lesions[2].name = "Lesion 3"
    manager.controller.fireUpdate(nil)
    settle()
    check(manager.nameField.stringValue == "Lesion 3", "the field keeps a name of before an undo: \(manager.nameField.stringValue)")
    typed("late")
    manager.select([lesions[0]])
    settle()
    check(manager.nameField.stringValue == lesions[0].name, "the field keeps a name typed for another ROI: \(manager.nameField.stringValue)")
    manager.leaveField()

    // The checks and the group, for all the ROIs selected.
    let lock = NSMenuItem(), group = NSMenuItem()
    lock.tag = 1
    group.tag = 1
    one("two ROIs locked") { manager.controller.setLockedFromMenu(lock) }
    none("two ROIs locked again") { manager.controller.setLockedFromMenu(lock) }
    one("two ROIs hidden") { manager.controller.setVisibleFromMenu(NSMenuItem()) }
    one("two ROIs grouped") { manager.controller.setGroupedFromMenu(group) }
    one("two ROIs ungrouped") { manager.controller.setGroupedFromMenu(NSMenuItem()) }
    none("two ROIs ungrouped again") { manager.controller.setGroupedFromMenu(NSMenuItem()) }
    manager.window.close()
}

@MainActor func info() {
    let a = ROI("Lesion"), same = ROI("Lesion"), other = ROI("Other")
    let viewer = ViewerController([[a, other], [same]])
    func one(_ what: String, _ edit: () -> Void) {
        let former = viewer.rois.map(describe), before = viewer.steps.count
        edit()
        check(viewer.steps.count == before + 1 && viewer.steps.last == former, "ROI Info, \(what): \(viewer.steps.count - before) steps")
        check(viewer.rois.map(describe) != former, "ROI Info, \(what): nothing was edited")
    }
    func none(_ what: String, _ edit: () -> Void) {
        let before = viewer.steps.count
        edit()
        check(viewer.steps.count == before, "ROI Info, \(what): \(viewer.steps.count - before) steps")
    }
    let window = Unmanaged.passRetained(ROIWindow(roi: a, viewer)).takeUnretainedValue()
    func type(_ keys: String) { for i in 1...keys.count { window.name.stringValue = String(keys.prefix(i)); window.getName(nil) } }
    let ended = Notification(name: NSControl.textDidEndEditingNotification, object: window.name)

    none("opened") { window.getName(nil) }
    one("a name typed") { type("Liver"); window.controlTextDidEndEditing(ended) }
    none("the name confirmed") { window.setTextData(window.name) }
    one("the name edited again") { type("Liver metastasis") }
    window.controlTextDidEndEditing(ended)
    for shared in [false, true] {
        if shared {
            for roi in [same] { roi.name = a.name; roi.thickness = 7 }
            window.allWithSameNameButton!.state = .on
        }
        let of = shared ? " of all with the name" : ""
        presses += 1
        one("the thickness" + of) { for value in 3...9 { window.setThickness(slider(Double(value) + (shared ? 5 : 0))) } }
        presses += 1
        one("the opacity" + of) { for value in 3...9 { window.setOpacity(slider(Double(value) / (shared ? 10 : 20))) } }
        presses += 1
        let well = NSColorWell()
        one("the colour" + of) { for value in 3...9 { well.color = color(CGFloat(value) / (shared ? 10 : 20)); window.setColor(well) } }
        presses += 1
        none("the colour as it is" + of) { window.setColor(well) }
    }
    check(same.thickness == 14 && same.opacity == a.opacity && other.thickness == 2, "all with the same name: \(describe(same)), \(describe(other))")
    // The value is the ROI's own, and the other one of its name takes it.
    same.thickness = 4
    presses += 1
    one("the thickness the other has not") { window.setThickness(slider(14)) }
    one("a comment, stored as it closes") { window.comments.string = "stable"; window.windowWillClose(nil) }

    a.roImode = ROI_selected
    a.thickness = 19
    one("thicker lines") { ViewROIEditing.changeThickness(by: 1, in: viewer.first) }
    none("the thickest lines") { ViewROIEditing.changeThickness(by: 1, in: viewer.first) }
    check(a.thickness == 20 && other.thickness == 2, "thicker lines: \(a.thickness), \(other.thickness)")

    // Left for the viewer: the comment, and the name typed just before it, are there for its undo.
    func leave(_ window: ROIWindow) { NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window.window) }
    check(other.comments == nil, "the comment before: \(other.comments ?? "nil")")
    let left = Unmanaged.passRetained(ROIWindow(roi: other, viewer)).takeUnretainedValue()
    none("left as it was opened") { leave(left) }
    check(other.comments == nil, "left as it was opened, a comment: \(other.comments ?? "nil")")
    ROIEventEmitter.announced = []
    one("a comment, stored as it is left") { left.comments.string = "follow"; leave(left) }
    check(other.comments == "follow", "the comment stored as it is left: \(other.comments ?? "nil")")
    none("left again") { leave(left) }
    check(ROIEventEmitter.announced == [other], "the comment stored was announced \(ROIEventEmitter.announced.count) times")
    let before = viewer.steps.count
    left.name.stringValue = "Cyst"
    left.comments.string = "seen"
    leave(left)
    check(viewer.steps.count == before + 2 && viewer.steps.last![1].hasPrefix("Cyst|follow|") && describe(other).hasPrefix("Cyst|seen|"),
          "a name and a comment: \(viewer.steps.count - before) steps, the last \(viewer.steps.last![1])")
    // The undo, or a deletion, announces the ROI removed.
    left.comments.string = "late"
    none("its ROI removed") {
        left.removeROI(NSNotification(name: .OsirixRemoveROI, object: a))
        check(!left.closing, "ROI Info closed for another ROI")
        left.removeROI(NSNotification(name: .OsirixRemoveROI, object: other))
        leave(left)
    }
    check(left.closing && left.roi == nil && other.comments == "seen", "its ROI removed: closing \(left.closing), \(describe(other))")

    let unchanged = Unmanaged.passRetained(ROIWindow(roi: a, viewer)).takeUnretainedValue()
    none("closed with nothing typed") { unchanged.windowWillClose(nil) }
    let plane = Unmanaged.passRetained(ROIWindow(roi: ROI("Plane"), viewer)).takeUnretainedValue()
    none("a ROI the viewer does not list") { plane.setThickness(slider(9)); plane.comments.string = "x"; plane.windowWillClose(nil) }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    manager()
    info()
    for type in [ToolMode.tROI, .tPlain] {
        let roi = Snapshot.ROI()
        roi._type = type
        roi._groupID = 5
        check(roi.undoCopy()?._groupID == 5, "an undo takes a ROI of type \(type) out of its group")
        check(roi.undoCopy()?._hidden == false, "an undo hides a visible ROI of type \(type)")
        let recorded = roi.undoCopy()
        roi.seriesTie?.link = .source(UUID())
        check(recorded?.seriesTie?.link == roi.seriesTie?.link && roi.undoCopy()?.seriesTie === roi.seriesTie, "a ROI of type \(type) loses its copies in other series with an undo")
        roi._hidden = true
        check(roi.undoCopy()?._hidden == true, "an undo shows a hidden ROI of type \(type)")
    }
    print(failures == 0 ? "ok" : "\(failures) failures")
    exit(failures == 0 ? 0 : 1)
}
'''

if __name__ == '__main__':
    # The lock and the selectability of a ROI go in every copy as they are, not as a hidden ROI answers them; what hides it does not.
    copied = members('ROI.swift', 'private func duplicate(reduceBrush: Bool) -> ROI? {')
    if '_hidden' in copied or 'seriesTie' in copied or 'c._locked = _locked' not in copied or 'c._selectable = _selectable' not in copied:
        print('FAIL: a plain copy of a ROI is hidden, leads the copies of another, or takes the lock of a hidden one')
        sys.exit(1)
    status = roi_edit_harness.run('roi-property-undo', DRIVER, {'info.swift': INFO, 'menu.swift': MENU, 'snapshot.swift': SNAPSHOT})
    if status == 0:
        print('PASS: each edit of the ROI Manager and of ROI Info is one undo step, recorded before it')
    sys.exit(status)
