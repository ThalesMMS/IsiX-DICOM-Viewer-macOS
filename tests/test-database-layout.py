#!/usr/bin/env python3
"""Exercise production recovery with real AppKit split views and saved preferences."""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources
import harness_defaults  # the harness's preferences stay in its own process
import process_graph_stand_in

# NSSplitView (Defaults) is NSSplitViewSave.swift. -restoreWindowState: hands
# the work to the browser's toolbar, BrowserToolbar's restoreViews() and
# spaceEvenly(_:) (BrowserToolbar.swift), and -drawerToggle: and
# -splitView:resizeSubviewsWithOldSize: are in the NSSplitViewDelegate block of
# BrowserController, a Swift extension (BrowserController+SplitView.swift). The
# production methods are compiled with xcrun swiftc into a probe that owns the
# same split views and the preferences, as the Objective-C methods were with
# clang; the toolbar's reads of the browser are the probe's own.
split_save = sources.source_path('NSSplitViewSave')
facade = sources.source_text('BrowserController+Toolbar')
a = facade.index('    @objc(restoreWindowState:)')
if 'browserToolbar.restoreViews()' not in facade[a:facade.index('\n    }\n', a)]:
    sys.exit('FAIL: -restoreWindowState: no longer hands the work to BrowserToolbar; this test needs a new look')
toolbar = sources.source_text('BrowserToolbar')
split = sources.source_text('BrowserController+SplitView')
a = toolbar.index('    // MARK: - Restore Views')
layout = toolbar[a:toolbar.index('    // MARK: - Contextual menus', a)].replace('browser.', 'self.')
a = split.index('    @objc(comparativeToggle:)')
toggle = split[a:split.index('    @objc(splitView:constrainMinCoordinate:ofSubviewAt:)', a)]
a = split.index('    @objc(splitView:resizeSubviewsWithOldSize:)\n    func splitView(_ sender: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {')
b = split.index('        if sender === horos_splitViewVert {', a)
resize = split[a:b] + '        sender.adjustSubviews()\n    }\n'
a = split.index('    @objc(splitViewDidResizeSubviews:)')
b = split.index('        if (notification.object as AnyObject?) === horos_splitViewVert {', a)
save = split[a:b] + '    }\n'
a = split.index('    @objc(splitView:canCollapseSubview:)')
collapse = split[a:split.index('    @objc(comparativeToggle:)', a)]
if 'DatabaseBrowserLayout.restoreStudyList(in: horos_splitViewHorz)' not in sources.source_text('BrowserController+Window'):
    sys.exit('FAIL: the window restores its study list without showing it again')
# [[split subviews] objectAtIndex:], as the production file spells it.
a = split.index('fileprivate func objcSubview(')
subview = split[a:split.index('\n}\n', a) + 3]
code = r"""
import AppKit
import IsiXPreferences
SUBVIEW
func check(_ c: Bool, _ what: String = "", line: Int = #line) { precondition(c, "failed at line \(line) \(what)") }
enum BrowserController {
 @MainActor static var horizontal = false
 @MainActor static func horizontalHistory() -> Bool { horizontal }
}
let MINIMUMSIZEFORCOMPARATIVEDRAWER_HORZ: CGFloat = 50
// The browser's layout is the main actor's.
@MainActor class BrowserProbe: NSObject, NSSplitViewDelegate {
 var horos_splitDrawer, horos_splitAlbums, horos_splitViewHorz, horos_splitComparative, horos_splitViewVert, horos_bottomSplit: NSSplitView?
 var horos_splitViewVertDividerRatio: CGFloat = 0
 let preferences: any PreferenceStore = UserDefaults.standard
LAYOUT
TOGGLE
COLLAPSE
RESIZE
SAVE
}
@MainActor func split(_ vertical: Bool, _ width: CGFloat, _ height: CGFloat, _ count: Int) -> NSSplitView {
 let v = NSSplitView(frame: NSMakeRect(0, 0, width, height))
 v.isVertical = vertical
 for _ in 0..<count {
   let child = NSView(frame: .zero); child.isHidden = true; v.addSubview(child)
 }
 return v
}
@MainActor func visible(_ v: NSSplitView) {
 check(!v.isHidden)
 for child in v.subviews {
   check(!child.isHidden); check(child.frame.size.width > 0); check(child.frame.size.height > 0)
   check(NSContainsRect(v.bounds, child.frame))
 }
 for i in 1..<max(1, v.subviews.count) {
   let previous = v.subviews[i-1].frame, current = v.subviews[i].frame
   check(v.isVertical ? NSMaxX(previous) <= NSMinX(current) : NSMaxY(previous) <= NSMinY(current))
 }
}
MainActor.assumeIsolated { autoreleasepool {
 _ = NSApplication.shared
 let b = BrowserProbe()
 let defaults = UserDefaults.standard
 for w in [640.0, 1600.0] as [CGFloat] {
  b.horos_splitDrawer = split(true, w, 600, 2); b.horos_splitDrawer!.delegate = b
  b.horos_splitAlbums = split(false, 192, 600, 3)
  b.horos_splitViewHorz = split(false, w - 192, 600, 2)
  b.horos_splitComparative = split(true, w - 192, 300, 2)
  b.horos_splitViewVert = split(true, w - 192, 300, 2)
  defaults.set(true, forKey: "SplitDrawerHidden")
  defaults.set(true, forKey: "SplitComparativeHidden")
  b.restoreViews()
  for v in [b.horos_splitDrawer!, b.horos_splitAlbums!, b.horos_splitViewHorz!, b.horos_splitComparative!, b.horos_splitViewVert!] { visible(v) }
  check(b.horos_splitDrawer!.subviews[0].frame.size.width == 192)
  check(!defaults.bool(forKey: "SplitDrawerHidden"))
  check(!defaults.bool(forKey: "SplitComparativeHidden"))
  let reloaded = split(true, w, 600, 2)
  for v in reloaded.subviews { v.isHidden = false }
  reloaded.restoreDefault("SplitDrawer"); visible(reloaded)
  check(reloaded.subviews[0].frame.size.width == 192)
  b.drawerToggle(nil); check(b.horos_splitDrawer!.subviews[0].isHidden)
  check(b.horos_splitDrawer!.subviews[0].frame.size.width == 0)
  b.drawerToggle(nil); visible(b.horos_splitDrawer!)
  check(b.horos_splitDrawer!.subviews[0].frame.size.width == 192)
  // Also recover a dragged-to-zero pane that was never marked hidden.
  b.horos_splitDrawer!.subviews[0].frame = .zero
  b.drawerToggle(nil); visible(b.horos_splitDrawer!)
  // A width the user chose stays through a resize of the window, within limits.
  let drawer = b.horos_splitDrawer!
  let available = w - drawer.dividerThickness
  let cap = min(max(160, min(400, available - 400)), available / 2)
  drawer.subviews[0].frame.size.width = 300
  drawer.resizeSubviews(withOldSize: drawer.bounds.size)
  check(drawer.subviews[0].frame.size.width == min(300, cap), "kept \(drawer.subviews[0].frame.size.width)")
  check(drawer.subviews[1].frame.size.width >= min(400, available / 2))
  drawer.subviews[0].frame.size.width = 900
  drawer.resizeSubviews(withOldSize: drawer.bounds.size)
  check(drawer.subviews[0].frame.size.width == cap, "capped \(drawer.subviews[0].frame.size.width)")
  drawer.subviews[0].frame.size.width = 0
  drawer.resizeSubviews(withOldSize: drawer.bounds.size)
  check(drawer.subviews[0].frame.size.width == 192, "a width that is not one is the default")
  // Hidden and shown again, the sidebar comes back at the width it had.
  drawer.subviews[0].frame.size.width = min(250, cap)
  b.splitViewDidResizeSubviews(Notification(name: NSSplitView.didResizeSubviewsNotification, object: drawer))
  b.drawerToggle(nil); check(drawer.subviews[0].isHidden)
  b.drawerToggle(nil); visible(drawer)
  check(drawer.subviews[0].frame.size.width == min(250, cap), "reopened at \(drawer.subviews[0].frame.size.width)")
 }
 // A fresh controller restores the independent width even if generic split
 // restoration first produces a different frame and a resize notification.
 let historyKey = DatabaseBrowserLayout.historyWidthDefaultsKey
 defaults.set(280.0, forKey: historyKey)
 @MainActor func newHistory(_ width: CGFloat, hidden: Bool = false) -> NSSplitView {
  let v = split(true, width, 300, 2)
  b.horos_splitComparative = v
  v.delegate = b
  for pane in v.subviews { pane.isHidden = false }
  v.subviews[0].frame = NSMakeRect(0, 0, width - 192 - v.dividerThickness, 300)
  v.subviews[1].frame = NSMakeRect(width - 192, 0, 192, 300)
  v.subviews[1].isHidden = hidden
  DatabaseBrowserLayout.prepareColumns(drawer: nil, comparative: v)
  b.splitViewDidResizeSubviews(Notification(name: NSSplitView.didResizeSubviewsNotification, object: v))
  DatabaseBrowserLayout.restoreHistoryWidth(in: v)
  return v
 }
 var comparative = newHistory(1200)
 check(comparative.subviews[1].frame.width == 280, "startup retains saved width")
 comparative.subviews[1].frame.size.width = 310
 b.splitViewDidResizeSubviews(Notification(name: NSSplitView.didResizeSubviewsNotification, object: comparative))
 check(defaults.double(forKey: historyKey) == 310, "delegate saves width")
 b.comparativeToggle(nil)
 check(comparative.subviews[1].isHidden && comparative.subviews[1].frame.width == 0)
 b.splitViewDidResizeSubviews(Notification(name: NSSplitView.didResizeSubviewsNotification, object: comparative))
 check(defaults.double(forKey: historyKey) == 310, "hiding does not save zero")
 b.comparativeToggle(nil); visible(comparative)
 check(comparative.subviews[1].frame.width == 310)
 comparative = newHistory(1200, hidden: true)
 check(defaults.double(forKey: historyKey) == 310, "relaunch while hidden retains width")
 b.comparativeToggle(nil)
 check(comparative.subviews[1].frame.width == 310, "hidden relaunch expands at saved width")
 comparative = newHistory(500)
 check(comparative.subviews[1].frame.width == 150, "smaller window clamps width")
 for value in [0.0, -20, Double.nan, Double.infinity, 900, 25] {
  defaults.set(value, forKey: historyKey)
  comparative = newHistory(1200)
  let expected: CGFloat = value.isFinite && value > 0 ? min(400, max(150, CGFloat(value))) : 192
  check(comparative.subviews[1].frame.width == expected, "invalid or out-of-range preference")
 }
 defaults.set(310.0, forKey: historyKey)
 comparative = newHistory(1200)
 b.restoreViews()
 check(defaults.double(forKey: historyKey) == 192, "reset clears saved custom width")
 check(comparative.subviews[1].frame.width == 192)
 // Height changes in the horizontal History mode cannot change its vertical width.
 BrowserController.horizontal = true
 let horizontal = split(false, 1200, 600, 2)
 b.horos_splitComparative = horizontal
 DatabaseBrowserLayout.prepareColumns(drawer: nil, comparative: horizontal)
 DatabaseBrowserLayout.restoreHistoryWidth(in: horizontal)
 b.splitViewDidResizeSubviews(Notification(name: NSSplitView.didResizeSubviewsNotification, object: horizontal))
 b.restoreViews()
 check(defaults.double(forKey: historyKey) == 192, "horizontal mode preserves width preference")
 BrowserController.horizontal = false
 // The study list. AppKit autosaves the split of the nib too: a list dragged to nothing was restored collapsed,
 // over the frames the window had saved, and stayed so.
 let autosaved = "NSSplitView Subview Frames horizontal"
 @MainActor func newWindow(_ list: CGFloat?, autosavedCollapsed: Bool) -> NSSplitView {
  let collapsed = autosavedCollapsed ? "YES" : "NO"
  defaults.set(["0.000000, 0.000000, 1180.000000, 394.000000, \(collapsed), NO", "0.000000, 1.000000, 1180.000000, 786.000000, NO, NO"], forKey: autosaved)
  if let list { defaults.set([NSStringFromRect(NSMakeRect(0, 0, 1180, list)), NSStringFromRect(NSMakeRect(0, list + 1, 1180, 786 - list))], forKey: "SplitHorz2") }
  else { defaults.removeObject(forKey: "SplitHorz2") }
  let v = split(false, 1180, 787, 2)
  v.dividerStyle = .thin
  for pane in v.subviews { pane.isHidden = false }
  v.adjustSubviews()
  let window = NSWindow(contentRect: v.frame, styleMask: [.titled], backing: .buffered, defer: true)
  window.isReleasedWhenClosed = false
  window.contentView = v
  b.horos_splitViewHorz = v
  v.delegate = b
  v.autosaveName = "horizontal"
  return v
 }
 let left = newWindow(394, autosavedCollapsed: true)
 check(left.isSubviewCollapsed(left.subviews[0]), "AppKit no longer restores a collapsed list; look at this test again")
 for (saved, expected) in [(394, 394), (250, 250), (0, 393), (20, 393), (780, 393), (nil, 394)] as [(CGFloat?, CGFloat)] {
  let v = newWindow(saved, autosavedCollapsed: true)
  DatabaseBrowserLayout.restoreStudyList(in: v)
  visible(v)
  check(v.autosaveName == nil && !v.isSubviewCollapsed(v.subviews[0]), "the list stays collapsed")
  check(abs(v.subviews[0].frame.height - expected) <= 1, "saved \(String(describing: saved)): the list has \(v.subviews[0].frame.height)")
  // Another pass of layout, or a larger window, does not collapse it again.
  v.window?.setContentSize(NSMakeSize(1400, 900))
  v.window?.layoutIfNeeded()
  RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
  check(!v.isSubviewCollapsed(v.subviews[0]) && v.subviews[0].frame.height >= 60, "the list collapsed later")
 }
 let kept = newWindow(300, autosavedCollapsed: false)
 DatabaseBrowserLayout.restoreStudyList(in: kept)
 check(abs(kept.subviews[0].frame.height - 300) <= 1, "the saved height changed: \(kept.subviews[0].frame.height)")
 check(!b.splitView(kept, canCollapseSubview: kept.subviews[0]) && b.splitView(kept, canCollapseSubview: kept.subviews[1]),
       "the study list can be dragged out of sight")
 // The series and the preview, hidden and shown by their button, hidden still at the next launch.
 let heights = kept.subviews.map(\.frame.height)
 DatabaseBrowserLayout.togglePreviews(in: kept)
 check(!DatabaseBrowserLayout.isPaneShown(1, in: kept) && abs(kept.subviews[0].frame.height - kept.bounds.height) <= 1, "the list does not take the place")
 check(kept.needsLayout, "the divider's line stays across the list")
 DatabaseBrowserLayout.saveStudyList(in: kept)
 let next = split(false, 1180, 787, 2)
 next.dividerStyle = .thin
 for pane in next.subviews { pane.isHidden = false }
 DatabaseBrowserLayout.restoreStudyList(in: next)
 check(DatabaseBrowserLayout.isPaneShown(0, in: next) && !DatabaseBrowserLayout.isPaneShown(1, in: next), "the pane hidden came back at the next launch")
 for shown in [next, kept] {
  DatabaseBrowserLayout.togglePreviews(in: shown)
  visible(shown)
  check(zip(shown.subviews, heights).allSatisfy { abs($0.frame.height - $1) <= 1 }, "shown again as \(shown.subviews.map(\.frame)), not \(heights)")
 }
 DatabaseBrowserLayout.saveStudyList(in: kept)
 check(!defaults.bool(forKey: "SplitPreviewsHidden"))
 b.horos_splitViewHorz = kept
 DatabaseBrowserLayout.togglePreviews(in: kept)
 b.restoreViews()
 check(DatabaseBrowserLayout.isPaneShown(1, in: kept) && !defaults.bool(forKey: "SplitPreviewsHidden"), "Restore Views leaves the pane hidden")
 check(!DatabaseBrowserLayout.isPaneShown(0, in: nil) && !DatabaseBrowserLayout.isPaneShown(2, in: kept))
 DatabaseBrowserLayout.togglePreviews(in: nil)
 for key in ["SplitPreviewsHidden", "DatabasePreviewsHeight"] { defaults.removeObject(forKey: key) }
 DatabaseBrowserLayout.restoreStudyList(in: nil)
 DatabaseBrowserLayout.restoreStudyList(in: split(false, 0, 0, 0))
 defaults.removeObject(forKey: autosaved)
 // The divider limits leave the study list its room.
 let limits = DatabaseBrowserLayout.sidebarDividerLimits(available: 1600)
 check(limits.location == 160 && limits.location + limits.length == 400)
 let history = DatabaseBrowserLayout.historyDividerLimits(available: 1600)
 check(history.location == 1200 && history.location + history.length == 1450)
 let narrow = DatabaseBrowserLayout.historyDividerLimits(available: 500)
 check(narrow.location == 350 && narrow.length == 0)
 b.spaceEvenly(split(true, 0, 0, 0))
 for key in ["SplitDrawer", "SplitAlbums", "SplitHorz2", "SplitComparative", "SplitVert2", "SplitDrawerHidden", "SplitComparativeHidden", "DatabaseSidebarWidth", historyKey] {
  defaults.removeObject(forKey: key)
 }
 NSLog("PASS: horizontal/vertical hidden and collapsed panes, 640/1600 widths, toggle from zero, saved layout, visibility flags, empty split")
} }
""".replace('SUBVIEW', subview).replace('LAYOUT', layout).replace('TOGGLE', toggle).replace('COLLAPSE', collapse).replace('RESIZE', resize).replace('SAVE', save)
with tempfile.TemporaryDirectory(prefix='horos-layout-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(harness_defaults.SWIFT + code)
    subprocess.run(['xcrun', 'swiftc', '-module-name', 'DatabaseLayoutProbe', *process_graph_stand_in.swift_flags(p / 'isix'),
                    str(root / 'Horos/Sources/DatabaseBrowserLayout.swift'), str(split_save),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    subprocess.run([str(p / 'test')], check=True)
