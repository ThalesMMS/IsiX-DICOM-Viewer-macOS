#!/usr/bin/env python3
"""A VR or endoscopy window writes its 3D state as it closes, in the database it opened from.

The state was written by the controller as it was deallocated, once the event
that closed the window was over, in the folder of the database the browser
showed by then. A quit with the window open had let go of the database and
wrote nothing; a change of database wrote the state in the other database, over
the one of the same exam when it is there too.

What opens, closes and frees the two windows and writes their states is
compiled as it stands over stand-ins of the views and of the browser. A window
opened from database A is closed, the browser then shows B or nothing, and only
then does the controller go.

    python3 tests/test-vr-state-on-close.py [<git revision>]
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the compiler
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)
root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def source(name):
    path = 'Horos/Sources/' + name
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8', 'replace')
    return (root / path).read_bytes().decode('utf-8', 'replace')


def member(text, signature):
    """The method of `signature`, without its attributes; nothing when the revision has none."""
    at = text.find(signature)
    return text[at:text.index('\n    }\n', at) + 7] if at >= 0 else ''


controller, state = source('VRController.swift'), source('VRController+State.swift')
endoscopy, viewer = source('EndoscopyVRController.swift'), source('EndoscopyViewer.swift')
OPENING = 'horosStatesFolder = shownStatesFolder()'
deinit = member(controller, 'isolated deinit {')
path_of = endoscopy[endoscopy.index('func endoscopyStatePath('):]
path_of = path_of[:path_of.index('\n}\n') + 3]

VR = ''.join((
    '    func open() { ' + (OPENING if OPENING in member(controller, 'func adoptVolume(') else '') + ' }\n',
    '    deinit { ' + ('save3DState()' if 'save3DState()' in deinit else '') + ' }\n',
    member(controller, 'func windowWillClose('), member(state, 'func shownStatesFolder('), member(state, 'func statesDirectory('),
    member(state, 'func stateFile('), member(state, 'func horosStateIsSeries('), member(state, 'func saveStateAsWindowCloses('),
    member(state, 'func save3DState(')))
ENDOSCOPY = ''.join((
    '    override func open() { ' + (OPENING if OPENING in member(endoscopy, 'func horosReinit(') else '') + ' }\n',
    '    override ', member(endoscopy, 'func save3DState(')))

PROGRAM = r'''
import AppKit

extension Notification.Name { static let OsirixWindow3dClose = Notification.Name("close3D") }
struct DicomDatabase { let folder: String; func statesDirPath() -> String? { folder } }
final class BrowserGraph { var database: DicomDatabase? }
let browserWindow = BrowserGraph()
enum CompanionPanels { static func takeOffScreen(_ panels: NSWindow?...) {} }
enum AnyLanguage { static func says(_ text: String?, _ english: String) -> Bool { false } }
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
func _N2LogExceptionImpl(_ e: NSException, _ stack: Bool, _ from: String) {}
final class Image: NSObject { @objc let uniqueFilename = "1.2.3" }
final class Curves { func convertCurvesForPlist() -> NSArray? { nil }; func convertPointColorsForPlist() -> NSArray? { nil } }
final class View {
    var point3DInfoPanel: NSWindow?
    func mode() -> Int { 0 }
    func advancedCLUT() -> Bool { false }
    func horosLeaveScreensAsWindowCloses() {}
    func get3DStateDictionary() -> NSMutableDictionary? { ["WL": 40] }
}
func setObject(_ dict: NSMutableDictionary?, _ object: Any?, _ key: String) { dict?[key] = object }

class VRController: NSObject {
    var window: NSWindow? = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
    var vrView: View? = View()
    var volumeView: View? { vrView }
    var browserWindowGraph: BrowserGraph? { browserWindow }
    var horosStatesFolder: String?, viewer2DStorage: NSObject?, horosSlicesFromFiles = true, styleName: String? = "standard"
    var fileListStorage: NSArray? = [Image()]
    func horosFileList() -> NSArray? { fileListStorage }
    var horos_curCLUTMenu: String? = "Bones", horos_curOpacityMenu: String? = "Linear Table", clutOpacityView: Curves?
    var horos_windowWillClose = false, volumeRefresh: Task<Void, Never>?, movieTimer: Timer?
    var presetsPanel: NSWindow?, presetsInfoPanel: NSWindow?, shadingPanel: NSWindow?
    func horosSettleFiltersOnClose() {}
    func horosVolumeMetalDropRenderers() {}
@@VR@@
}

@@PATH@@
final class EndoscopyVRController: VRController {
@@ENDOSCOPY@@
}
final class EndoscopyViewer: NSObject {
    var vrController: EndoscopyVRController? = EndoscopyVRController()
    var window: NSWindow? = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
    var horos_windowWillClose = false, pathAssistantPanel: NSWindow?, assistantSettingPanel: NSWindow?
    var topSplitView: NSSplitView?, bottomSplitView: NSSplitView?
@@VIEWER@@
}

var failed = false
func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL: " + message); failed = true } }
let folder = CommandLine.arguments[1]
func files(_ path: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] }

/// Opens a window from A, closes it, shows `next`, and lets the controller go.
func close(_ name: String, state: String, next: String?, _ make: () -> (window: NSObject, close: () -> Void)) {
    let own = folder + "/\(name)-\(next ?? "quit")-A", other = next.map { folder + "/\(name)-\($0)-B" }
    if let other { try! FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true) }
    weak var left: NSObject?
    autoreleasepool {
        browserWindow.database = DicomDatabase(folder: own)
        let (window, close) = make()
        left = window
        // The reference of the window's creator, which its closing gives back.
        _ = Unmanaged.passRetained(window)
        close()
        browserWindow.database = other.map { DicomDatabase(folder: $0) }
    }
    check(left == nil, "\(name): the controller stays")
    let what = next == nil ? "a quit" : "a change of database"
    check(files(own) == [state], "\(name), \(what): the database of the series has \(files(own)), not [\(state)]")
    check(NSDictionary(contentsOfFile: own + "/" + state)?["CLUTName"] as? String == "Bones", "\(name), \(what): the state is not the window's")
    if let other { check(files(other).isEmpty, "\(name), \(what): \(files(other)) written in the other database") }
}

for next in ["switch", nil] as [String?] {
    close("VR", state: "VRMIP-0-1.2.3", next: next) {
        let vr = VRController()
        vr.open()
        return (vr, { vr.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: vr.window)) })
    }
    close("endoscopy", state: "VRENDOSCOPY-1.2.3", next: next) {
        let viewer = EndoscopyViewer()
        viewer.vrController?.open()
        return (viewer, { viewer.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: viewer.window)) })
    }
}
if failed { exit(1) }
'''
program = PROGRAM
for mark, text in (('@@VR@@', VR), ('@@PATH@@', path_of), ('@@ENDOSCOPY@@', ENDOSCOPY),
                   ('@@VIEWER@@', member(viewer, 'func windowWillClose('))):
    program = program.replace(mark, text)

# The state is read where it is written.
load = member(state, 'func applySavedState(')
if not revision and (not re.search(r'let str = horosStatesFolder\.flatMap', load)
                     or 'endoscopyStatePath(horosFileList(), in: horosStatesFolder)' not in member(endoscopy, 'func load3DState(')):
    sys.exit('FAIL: a window reads its state from another folder than the one it writes it in')

with tempfile.TemporaryDirectory(prefix='isix-vr-state-close-') as directory:
    code, probe = Path(directory) / 'main.swift', Path(directory) / 'probe'
    code.write_text(program, encoding='utf-8')
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(code), '-o', str(probe)],
                           capture_output=True, text=True, timeout=300)
    if build.returncode:
        sys.exit('the probe did not compile\n' + build.stderr[-4000:])
    run = subprocess.run([str(probe), directory], capture_output=True, text=True, timeout=60)
    print(run.stdout, end='')
    if run.returncode:
        sys.exit(run.stderr[-1500:] or 1)
print('PASS: a VR or endoscopy window writes its state as it closes, in the database it opened from')
