#!/usr/bin/env python3
"""The comment typed in the ROI Manager reaches the ROIs it was typed for, and nothing else does.

The end of the editing of the field stored what it showed, typed or not: with
ROIs of different comments selected it shows none, and a click into it and out
erased them all. And nothing else stored it: AppKit does not end the editing
when the window closes or is left for the viewer, and the list, made again at
each image of any viewer, wrote the old comment over the one being typed.

The whole ROIManagerController.swift runs in a window (roi_edit_harness.py)
with its real list and comments field. It is checked that:

* going into the field and out of it, or out of the window, stores nothing and
  is no undo step, with one ROI selected or several;
* a comment typed for several ROIs goes to all of them in one step, recorded
  before it, and one begun and given up leaves each its own;
* the field says when the ROIs selected have different comments;
* closing the window, leaving it, closing the viewer and selecting another ROI
  each store the comment in the ROIs selected when it was typed;
* a list made again under the text being typed leaves it in the field;
* an image shown in another viewer does not make the list again, one shown in
  any tile of this viewer does;
* a comment typed for a ROI the viewer no longer lists is no undo step.

    python3 tests/test-roi-manager-comments.py
"""
import sys

import roi_edit_harness

DRIVER = r'''
import AppKit
import IsiXROI

@MainActor func open() -> (ViewerController, Manager, ROI, ROI) {
    let a = ROI("a", "seen"), b = ROI("b", "morphing generated")
    let viewer = ViewerController([[a, b], [ROI("c", "third")]])
    return (viewer, Manager(viewer), a, b)
}

/// How many dark pixels the empty field draws.
@MainActor func ink(_ view: NSView) -> Int {
    view.window!.layoutIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { print("no room for the comments: \(view.frame) in \(view.window!.frame)", views(view.window!.contentView!).map { "\(type(of: $0)) \($0.frame)" }.joined(separator: "\n")); return -1 }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let back = bitmap.colorAt(x: bitmap.pixelsWide - 2, y: bitmap.pixelsHigh - 2)!
    var count = 0
    for x in 0..<bitmap.pixelsWide { for y in 0..<bitmap.pixelsHigh where bitmap.colorAt(x: x, y: y) != back { count += 1 } }
    return count
}

@MainActor func run() {
    NSApplication.shared.setActivationPolicy(.prohibited)

    do {
        let (viewer, manager, a, b) = open()
        for rois in [[a], [a, b]] {
            manager.select(rois)
            manager.window.makeFirstResponder(manager.comments)
            manager.leaveField()
            manager.leaveWindow()
            check(a.comments == "seen" && b.comments == "morphing generated", "nothing typed with \(rois.count) selected: \(a.comments!), \(b.comments!)")
        }
        check(manager.comments.string == "" && ink(manager.comments) > 20, "several comments are not said in the field: \(ink(manager.comments))")
        manager.select([a])
        check(manager.comments.string == "seen", "the comment of one ROI: \(manager.comments.string)")
        manager.select([a, b])
        manager.type("x")
        manager.type("")
        manager.leaveField()
        check(viewer.steps.isEmpty && a.comments == "seen", "a comment given up: \(viewer.steps), \(a.comments!)")
        manager.type("stable")
        manager.leaveField()
        check(a.comments == "stable" && b.comments == "stable", "typed for two: \(a.comments!), \(b.comments!)")
        check(viewer.steps.count == 1 && viewer.steps[0][0].contains("|seen|") && viewer.steps[0][1].contains("|morphing generated|"), "the step of the comment: \(viewer.steps)")
        manager.type("")
        manager.leaveField()
        check(a.comments == "" && b.comments == "" && viewer.steps.count == 2, "a comment two ROIs share is not erased")
        check(ink(manager.comments) == 0, "the field of ROIs without comment says something")
        manager.window.close()
    }

    // Each way out of the field stores the text in the ROI it was typed for.
    let ways: [(String, @MainActor (ViewerController, Manager, ROI) -> Void)] = [
        ("closing the window", { _, manager, _ in manager.window.close() }),
        ("leaving the window", { _, manager, _ in manager.leaveWindow() }),
        ("closing the viewer", { viewer, _, _ in viewer.horos_windowWillClose = true; NotificationCenter.default.post(name: .OsirixCloseViewer, object: viewer) }),
        ("another series in the viewer", { viewer, _, _ in NotificationCenter.default.post(name: .OsirixCloseViewer, object: viewer) }),
        ("another ROI in the list", { _, manager, b in manager.select([b]) }),
        ("another image in the viewer", { viewer, _, _ in
            viewer.first.curImage = 1
            NotificationCenter.default.post(name: .OsirixDCMUpdateCurrentImage, object: viewer.first)
            settle()
        }),
    ]
    for (way, leave) in ways {
        let (viewer, manager, a, b) = open()
        manager.select([a])
        manager.type("new")
        check(a.comments == "seen" && viewer.steps.isEmpty, "\(way): stored while typing")
        leave(viewer, manager, b)
        check(a.comments == "new" && b.comments == "morphing generated", "\(way): the comments are \(a.comments!) and \(b.comments!)")
        check(viewer.steps.count == 1 && viewer.steps[0][0].contains("|seen|"), "\(way): the steps are \(viewer.steps)")
        manager.window.close()
        check(viewer.steps.count == 1, "\(way): stored again when the window closes")
    }

    do {
        let (viewer, manager, a, _) = open(), other = ViewerController([[]])
        manager.select([a])
        manager.type("new")
        // The list is made again: a ROI changed.
        a.thickness = 3
        NotificationCenter.default.post(name: .OsirixROIChange, object: a)
        settle()
        check(manager.selection == ["a"] && manager.comments.string == "new" && viewer.steps.isEmpty,
              "the list made again while typing: \(manager.selection), \(manager.comments.string), \(viewer.steps.count) steps")
        manager.leaveField()
        check(a.comments == "new", "after the list was made again: \(a.comments!)")

        // A ROI put in the list without a notification tells when it is made again.
        func madeAgain(by view: DCMView) -> Bool {
            let rows = manager.outline.numberOfRows
            (viewer.lists[0] as! NSMutableArray).add(ROI("added \(rows)"))
            NotificationCenter.default.post(name: .OsirixDCMUpdateCurrentImage, object: view)
            settle()
            return manager.outline.numberOfRows != rows
        }
        check(!madeAgain(by: other.first), "an image of another viewer makes the list again")
        check(madeAgain(by: viewer.first) && madeAgain(by: viewer.second), "an image of this viewer does not make the list again")

        // An undo replaced the ROI under the text.
        let steps = viewer.steps.count
        manager.select([a])
        manager.type("late")
        (viewer.lists[0] as! NSMutableArray).remove(a)
        manager.window.close()
        check(viewer.steps.count == steps, "a comment for a ROI no longer listed is a step")
    }
    print(failures == 0 ? "ok" : "\(failures) failures")
    exit(failures == 0 ? 0 : 1)
}

MainActor.assumeIsolated { run() }
'''

if __name__ == '__main__':
    status = roi_edit_harness.run('roi-manager-comments', DRIVER)
    if status == 0:
        print('PASS: the ROI Manager stores a comment typed, wherever it is left, and nothing when none was')
    sys.exit(status)
