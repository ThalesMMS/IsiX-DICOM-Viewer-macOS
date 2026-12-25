#!/usr/bin/env python3
"""Load Workspace State DICOM SR lists the states of the study the user is working on.

With viewers of two studies open, the menu lists the states saved for the study of
the active viewer, whichever was opened first; those of the study a 3D window was
opened from while that window is active; and those of the study selected in the
database window while that one is the key window. An item loads the state into the
study the menu listed.

This runs the application's own code of the menu and of the active viewer, with the
rule of IsiXImaging it follows, over stand-ins for the windows and the studies.

    python3 tests/test-workspace-state-menu-study.py [--source ApplicationMenus.swift]
"""
import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import private_tmpdir  # noqa: F401,E402

parser = argparse.ArgumentParser()
parser.add_argument('--source', type=Path, default=root / 'Horos/Sources/ApplicationMenus.swift')
menus = parser.parse_args().source.read_text(encoding='utf-8')
states = menus[menus.index('    // MARK: - Workspace states saved as DICOM SR'):menus.index('    // MARK: - Recent Studies')]
commands = (root / 'Horos/Sources/ViewerStudyCommands.swift').read_text(encoding='utf-8')
active = commands[commands.index('    static func activeViewer() -> ViewerController?'):commands.index("    /// Closes the windows of `viewer`'s study")]

main = r'''
import AppKit

// What the menu reads of a study: its states, each named after it.
final class DicomImage {
    let path: String
    init(_ path: String) { self.path = path }
    func completePathResolved() -> String! { path }
}
final class DicomStudy {
    let name: String
    var windowsState: Data?
    init(_ name: String) { self.name = name }
    func allWindowsStateSRSeries() -> NSArray! { [DicomImage(name)] }
}
final class SRAnnotation {
    let path: String
    init!(contentsOfFile path: String!) { self.path = path }
    func dataEncapsulated() -> Data! {
        try? PropertyListSerialization.data(fromPropertyList: [["name": "State of " + path]], format: .xml, options: 0)
    }
}
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
func _N2LogExceptionImpl(_ e: NSException!, _ logStack: Bool, _ pf: UnsafePointer<CChar>!) {}
extension UserDefaults { static func formatDateTime(_ date: Date?) -> String { "" } }
enum ViewerPreferences { static let automaticWorkspaceLoad = 0 }
enum TemporaryPreferenceWork { @MainActor static func during(_ key: Int, at value: Bool, _ work: () -> Void) { work() } }

// The windows: the key and the main one, and the 2D viewers in the order they were opened and from the front.
@MainActor class WindowController: NSObject {
    var closing = false
    func windowWillClose() -> Bool { closing }
}
final class ViewerController: WindowController {
    let study: DicomStudy?
    init(_ study: DicomStudy?) { self.study = study }
    func currentStudy() -> DicomStudy! { study }
    static func getDisplayed2DViewers() -> [Any]! { opened }
    static func frontMostDisplayed2DViewer() -> ViewerController! { front }
}
final class Window3DController: WindowController {
    let source: ViewerController?
    init(_ source: ViewerController?) { self.source = source }
    func viewer() -> ViewerController! { source }
}
@MainActor final class Window {
    let windowController: NSWindowController?
    init(_ controller: NSWindowController?) { windowController = controller }
}
typealias NSWindowController = WindowController
@MainActor final class Application { var keyWindow: Window?, mainWindow: Window? }
let NSApp = Application()
var opened: [ViewerController] = []
var front: ViewerController?

@MainActor final class Browser {
    struct BrowserWindow { var isKeyWindow: Bool }
    var window: BrowserWindow? = BrowserWindow(isKeyWindow: false)
    var selected: DicomStudy?
    var openedStudy: DicomStudy?
    func selectedStudy() -> DicomStudy? { selected }
    func databaseOpenStudy(_ study: DicomStudy) { openedStudy = study }
}
@MainActor final class ProcessGraph { let currentBrowser: Browser? = Browser() }

@MainActor enum StudyViewers {
''' + active + r'''}
@MainActor final class ApplicationMenus: NSObject {
    let processGraph = ProcessGraph()
''' + states + r'''}

let menus = ApplicationMenus()
let menu = NSMenu()
let browser = menus.processGraph.currentBrowser!
let studyA = DicomStudy("A"), studyB = DicomStudy("B"), studyC = DicomStudy("C")
let viewerA = ViewerController(studyA), viewerB = ViewerController(studyB)
var failures: [String] = []

@MainActor func check(_ what: String, _ expected: String) {
    menus.menuNeedsUpdate(menu)
    let found = menu.items.map(\.title).joined(separator: ", ")
    if found != expected { failures.append("\(what): \(found) instead of \(expected)") }
}

for order in [[viewerA, viewerB], [viewerB, viewerA]] {
    opened = order
    for (viewer, name) in [(viewerA, "A"), (viewerB, "B")] {
        let first = order[0] === viewer ? "opened first" : "opened last"
        // The front viewer is the other one, so that only the active window can name this one.
        front = viewer === viewerA ? viewerB : viewerA
        NSApp.keyWindow = Window(viewer)
        NSApp.mainWindow = Window(viewer)
        check("viewer of \(name) active, \(first)", "State of \(name)")
        NSApp.keyWindow = Window(nil)
        check("a panel key over the viewer of \(name), \(first)", "State of \(name)")
        NSApp.keyWindow = Window(Window3DController(viewer))
        NSApp.mainWindow = NSApp.keyWindow
        check("3D window of \(name) active, \(first)", "State of \(name)")
        NSApp.keyWindow = nil
        NSApp.mainWindow = nil
        front = viewer
        check("viewer of \(name) in front, no window active, \(first)", "State of \(name)")
    }
}

opened = [viewerA, viewerB]
front = viewerB
NSApp.keyWindow = Window(viewerB)
NSApp.mainWindow = NSApp.keyWindow
menus.menuNeedsUpdate(menu)
if let item = menu.items.first, let action = item.action { _ = menus.perform(action, with: item) }
if browser.openedStudy !== studyB || studyB.windowsState == nil || studyA.windowsState != nil {
    failures.append("the state chosen did not go to the study of the active viewer")
}

let empty = ViewerController(nil)
opened = [empty, viewerA]
NSApp.keyWindow = Window(empty)
NSApp.mainWindow = NSApp.keyWindow
check("a viewer without a study active", "State of A")

opened = [viewerA, viewerB]
NSApp.keyWindow = Window(nil)
NSApp.mainWindow = NSApp.keyWindow
browser.window?.isKeyWindow = true
browser.selected = studyC
check("the database window key", "State of C")

for failure in failures { print("FAIL: " + failure) }
if !failures.isEmpty { exit(1) }
print("PASS: the menu lists the workspace states of the active viewer's study, of a 3D window's, and of the database window's selection")
'''

with tempfile.TemporaryDirectory() as folder:
    source = Path(folder, 'main.swift')
    source.write_text(main, encoding='utf-8')
    subprocess.run(['swiftc', '-swift-version', '6', '-o', f'{folder}/probe',
                    str(root / 'Modules/IsiXImaging/Sources/ViewerWorkspace/StudyViewerClosing.swift'), str(source)], check=True, timeout=600)
    raise SystemExit(subprocess.run([f'{folder}/probe'], timeout=120).returncode)
