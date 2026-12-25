#!/usr/bin/env python3
"""A command of the menus is not taken by an answer kept for plugins.

A menu sends a command without a target to the first object of the responder
chain that answers it: the image view, then its window's controller. The table
of LaterPluginSDKAnswers gives classes the selectors that only later headers of
the plugin SDK declare, with nothing behind most of them. ROI Info and Histogram
of Selected ROI were in it for the image view, so the view took both commands
from its window and did nothing, in a 2D viewer and in the MPR windows.

This reads every command the nibs send to the responder chain and refuses an
empty answer to one in the table, but for the browser's Load Workspace State,
which the browser disables. It then compiles LaterPluginSDKViewerAnswers.swift
over stand-ins and installs it with the types of the table: the view hands the
two commands to the controller of its window, from any thread, tells a menu what
that controller says of the item, and disables it where the controller does not
have the command.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import json
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []

table = json.loads((root / 'Horos/Resources/LaterPluginSDKAnswers.json').read_text())['classes']
commands = set()
for nib in [*(root / 'Horos/Resources').glob('*.xib'), *(root / 'Horos/Resources/en.lproj').glob('*.xib')]:
    commands |= set(re.findall(r'<action selector="([^"]+)" target="-1"', nib.read_text(encoding='utf-8')))
if not {'roiGetInfo:', 'roiHistogram:', 'loadWindowsState:'} <= commands:
    failures.append('the commands sent to the responder chain are not read from the nibs')
taken = {(name, key[1:]) for name, entry in table.items() for key in entry.get('neutral', {}) if key[0] == '-' and key[1:] in commands}
for name, command in sorted(taken - {('BrowserController', 'loadWindowsState:')}):
    failures.append(f'{name} answers {command} with nothing and takes it from the menus')
browser = (root / 'Horos/Sources/BrowserToolbar.swift').read_text()
validation = browser[browser.index('    func validateMenuItem('):]
if 'if menuItem.action == #selector(ViewerController.loadWindowsState(_:)) { return false }' not in validation[:validation.index('\n    }\n')]:
    failures.append('the browser enables Load Workspace State, which it does nothing for')

# Each view that validates a menu item asks its window about these commands.
for name in ('DCMView+ROIEditing', 'MPRDCMView'):
    if 'LaterPluginSDKViewerAnswers.windowValidates(item, of: self)' not in (root / f'Horos/Sources/{name}.swift').read_text():
        failures.append(f"{name}: the view does not tell a menu what its window says of the ROI's commands")

STAND_INS = r'''
import AppKit

extension Notification.Name {
    static let OsirixAddROI = Notification.Name("add"), OsirixROIChange = Notification.Name("change")
}
struct Handed<Value>: @unchecked Sendable { let value: Value }
func onMainActorSync<Result>(_ body: @MainActor @Sendable () throws -> Result) rethrows -> Result {
    nonisolated(unsafe) var result: Result?
    if Thread.isMainThread { try MainActor.assumeIsolated { result = try body() } }
    else { try DispatchQueue.main.sync { try MainActor.assumeIsolated { result = try body() } } }
    return result!
}
func postViewerNotification(_ name: Notification.Name, _ object: Any?, _ userInfo: [AnyHashable: Any]? = nil) {}
final class ROI: NSObject { var name: String?; var pix: NSObject? }
@objc(DCMView) class DCMView: NSView {
    var controller: AnyObject?
    var curRoiList: NSMutableArray?
    var curDCM: NSObject?
    var curImage = 0
    var horos_syncOnLocationImpossible = false
    func windowController() -> Any! { controller }
    func roiSet(_ roi: ROI) {}
    func deleteROIs(_ rois: [Any]?) {}
    func setWLWW(_ level: Float, _ width: Float) {}
}
@objc(ViewerController) class ViewerController: NSWindowController {
    var asked: [String] = []
    var selected = false
    nonisolated static func numberOf2DViewer() -> Int32 { 0 }
    func imageView() -> DCMView? { nil }
    func needsDisplayUpdate() {}
    @objc(roiGetInfo:) func roiGetInfo(_ sender: Any?) { asked.append("info \((sender as? NSString) ?? "-") \(Thread.isMainThread)") }
    @objc(roiHistogram:) func roiHistogram(_ sender: Any?) { asked.append("histogram \((sender as? NSString) ?? "-") \(Thread.isMainThread)") }
    @objc(validateMenuItem:) func validateMenuItem(_ item: NSMenuItem) -> Bool { selected }
}
/// A window that has the first command alone and validates nothing.
@objc(PlaneController) class PlaneController: NSObject {
    var asked = 0
    @objc(roiGetInfo:) func roiGetInfo(_ sender: Any?) { asked += 1 }
}
'''

MAIN = r'''
import AppKit

let info = NSSelectorFromString("roiGetInfo:"), histogram = NSSelectorFromString("roiHistogram:")
func check(_ condition: Bool, _ what: String) {
    if !condition { print("FAIL: " + what); exit(1) }
}
let types = TYPES
check(LaterPluginSDKViewerAnswers.install { name, key in types["\(name) \(key)"] } > 0, "nothing is installed")
MainActor.assumeIsolated {
    let view = DCMView(frame: .zero), viewer = ViewerController(window: nil)
    let item = NSMenuItem(title: "", action: info, keyEquivalent: ""), other = NSMenuItem(title: "", action: NSSelectorFromString("copy:"), keyEquivalent: "")
    check(view.responds(to: info) && view.responds(to: histogram), "a plugin no longer finds the two commands in the view")

    view.controller = viewer
    _ = view.perform(info, with: "menu" as NSString)
    _ = view.perform(histogram, with: "menu" as NSString)
    check(viewer.asked == ["info menu true", "histogram menu true"], "the viewer was not asked: \(viewer.asked)")
    check(LaterPluginSDKViewerAnswers.windowValidates(item, of: view) == false, "ROI Info is enabled without a selected ROI")
    viewer.selected = true
    check(LaterPluginSDKViewerAnswers.windowValidates(item, of: view) == true, "ROI Info is disabled with a selected ROI")
    check(LaterPluginSDKViewerAnswers.windowValidates(other, of: view) == nil, "the window answers for another command")

    // From a thread of a plugin, on the main one.
    let handed = Handed(value: view)
    var done = false
    Thread.detachNewThread {
        _ = handed.value.perform(info, with: "thread" as NSString)
        DispatchQueue.main.async { MainActor.assumeIsolated { done = true } }
    }
    let limit = Date(timeIntervalSinceNow: 10)
    while !done && Date() < limit { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(viewer.asked.last == "info thread true", "a thread's command did not reach the viewer: \(viewer.asked)")

    // A window with one of the two, and none.
    let plane = PlaneController()
    view.controller = plane
    _ = view.perform(info, with: nil)
    _ = view.perform(histogram, with: nil)
    check(plane.asked == 1, "the planes' window was not asked once")
    check(LaterPluginSDKViewerAnswers.windowValidates(item, of: view) == true, "ROI Info is disabled in a window that validates nothing")
    item.action = histogram
    check(LaterPluginSDKViewerAnswers.windowValidates(item, of: view) == false, "the histogram is enabled in a window without it")
    view.controller = nil
    _ = view.perform(info, with: nil)
    check(LaterPluginSDKViewerAnswers.windowValidates(item, of: view) == false, "a command is enabled without a window")
}
print("ran")
'''

types = {f'{name} {key}': encoding for name, entry in table.items() for key, encoding in entry.get('answered', {}).items()}
with tempfile.TemporaryDirectory(prefix='horos-menu-commands-') as folder:
    work = Path(folder)
    (work / 'StandIns.swift').write_text(STAND_INS)
    literal = '[' + ', '.join(f'{json.dumps(key)}: {json.dumps(value)}' for key, value in sorted(types.items())) + ']'
    (work / 'main.swift').write_text(MAIN.replace('TYPES', literal))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(work / 'StandIns.swift'), str(work / 'main.swift'),
                            str(root / 'Horos/Sources/LaterPluginSDKViewerAnswers.swift'), '-o', str(work / 'commands')],
                           capture_output=True, text=True)
    if built.returncode:
        failures.append('the answers of the view do not compile:\n' + built.stderr[-2500:])
    else:
        run = subprocess.run([str(work / 'commands')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ran':
            failures.append((run.stdout + run.stderr).strip()[-600:] or f'the commands stopped ({run.returncode})')

if failures:
    for failure in failures:
        print('FAIL:', failure)
    sys.exit(1)
print(f"PASS: {len(commands)} commands go to the responder chain and no empty answer takes one; the view hands ROI Info and the histogram to its window")
