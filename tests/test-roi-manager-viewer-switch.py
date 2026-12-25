#!/usr/bin/env python3
"""The ROI Manager lists the viewer that asked for it last, and acts on its ROIs.

It is one window for all the viewers, and it kept the viewer it was opened for:
asked for from another one it came to the front with the ROIs of the first, no
word of which series they were, and deleted, renamed and exported those.

The whole ROIManagerController.swift runs in a window (roi_edit_harness.py).
It is checked that, once another viewer asks for it:

* the list, the title and the selection are of that viewer;
* a comment being typed goes to the ROI it was typed for, as one step of the
  former viewer, and the areas measured there are forgotten;
* deleting, renaming and exporting act on the new viewer and leave the former;
* the former viewer can close, or change its series, without the window
  following; the new one's next series is in the title;
* asked for by the viewer it lists, the selection and the text being typed stay.

    python3 tests/test-roi-manager-viewer-switch.py
"""
import sys

import roi_edit_harness

DRIVER = r'''
import AppKit
import IsiXROI

@MainActor func names(_ viewer: ViewerController) -> [String] { viewer.rois.map { $0.name } }

@MainActor func run() {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let a = ViewerController([[ROI("a1", "seen"), ROI("shared")], [ROI("a2")]])
    let b = ViewerController([[ROI("b1"), ROI("shared")], [ROI("b2")], [ROI("b3")]])
    a.seriesTitle = "CT Chest - Lung (3)"
    b.seriesTitle = "CT Chest - Bone (4)"
    let manager = Manager(a)
    let scope = views(manager.window.contentView!).first { $0 is NSSegmentedControl } as! NSSegmentedControl
    scope.selectedSegment = 1
    scope.sendAction(scope.action, to: scope.target)
    func listed() -> [String] { (0..<manager.outline.numberOfRows).map { ((manager.outline.item(atRow: $0) as! ROIManagerRow).roi as! ROI).name } }
    check(listed().sorted() == ["a1", "a2", "shared"] && manager.window.title == "ROI Manager - CT Chest - Lung (3)", "opened for A: \(listed()), \(manager.window.title)")

    manager.select([a.rois[0]])
    manager.type("new")
    manager.controller.list(a)
    check(manager.selection == ["a1"] && manager.comments.string == "new" && a.steps.isEmpty, "asked again by A: \(manager.selection), \(manager.comments.string)")

    manager.controller.list(b)
    check(a.rois[0].comments == "new" && a.steps.count == 1 && b.steps.isEmpty, "the comment typed in A: \(a.rois[0].comments ?? "nil"), \(a.steps.count) and \(b.steps.count) steps")
    check(listed().sorted() == ["b1", "b2", "b3", "shared"] && manager.window.title == "ROI Manager - CT Chest - Bone (4)", "asked by B: \(listed()), \(manager.window.title)")
    check(manager.selection.isEmpty && manager.comments.string.isEmpty, "the selection of A stays: \(manager.selection), \(manager.comments.string)")

    manager.select([b.rois[1]])
    manager.nameField.stringValue = "renamed"
    manager.nameField.sendAction(manager.nameField.action, to: manager.nameField.target)
    settle()
    check(names(b).contains("renamed") && names(a) == ["a1", "shared", "a2"], "renamed: \(names(b)), \(names(a))")

    manager.select([b.rois[2], b.rois[3]])
    manager.controller.deleteROI(nil)
    settle()
    check(names(b) == ["b1", "renamed"] && names(a) == ["a1", "shared", "a2"], "deleted: \(names(b)), \(names(a))")
    manager.controller.saveCSV(nil)
    check(ViewerROICSVExport.exported === b, "exported another viewer")

    b.seriesTitle = "CT Chest - Soft (5)"
    NotificationCenter.default.post(name: .OsirixCloseViewer, object: b)
    settle()
    check(manager.window.title == "ROI Manager - CT Chest - Soft (5)", "another series in B: \(manager.window.title)")
    a.horos_windowWillClose = true
    NotificationCenter.default.post(name: .OsirixCloseViewer, object: a)
    check(manager.window.isVisible, "the window closes with the viewer it no longer lists")
    b.horos_windowWillClose = true
    NotificationCenter.default.post(name: .OsirixCloseViewer, object: b)
    check(!manager.window.isVisible, "the window outlives the viewer it lists")

    print(failures == 0 ? "ok" : "\(failures) failures")
    exit(failures == 0 ? 0 : 1)
}

MainActor.assumeIsolated { run() }
'''

if __name__ == '__main__':
    status = roi_edit_harness.run('roi-manager-viewer-switch', DRIVER)
    if status == 0:
        print('PASS: the ROI Manager lists the viewer that asked for it last, says its series, and acts on its ROIs')
    sys.exit(status)
