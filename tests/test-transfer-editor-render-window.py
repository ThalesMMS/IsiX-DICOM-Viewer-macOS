#!/usr/bin/env python3
"""Render in the CLUT or opacity editor changes only the window that opened the editor.

The editors post a notification that every 2D viewer and every volume rendering
window hears. Each of them took the draft, those of other patients included,
and kept it once the editor was cancelled: only the window of the editor applies
its own table again.

The handlers of the 2D viewer, of the 3D window's controller and of its view are
taken from their sources into stand-ins that record what they are given, with
the real rule (TransferEditorSheet.swift), and hear real notifications: two 2D
viewers, two 3D windows with their views, and an editor that is

* a sheet of one of them: that window alone takes the draft, colours and
  opacities, and a 3D view in full screen, away from its controller's window,
  takes it too;
* in a window that is no sheet, or in none, as a plugin's: all of them do.

`<git revision>` as an optional argument reads the handlers from that revision,
the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
RULE = 'Horos/Sources/TransferEditorSheet.swift'


def source(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def handlers(path, *selectors):
    """The methods of `path` with these selectors, and the window they compare."""
    text = source(path)
    found = re.findall(r'    private var editedWindow: .*\n', text)
    for selector in selectors:
        method = re.search(r'    @objc\(' + selector + r':\)\n.*?\n    }\n', text, re.S)
        if not method:
            sys.exit(f'FAIL: {path} has no {selector}:')
        found.append(method.group(0))
    return '\n'.join(found)


if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

STAND_INS = r'''
import AppKit

extension Notification.Name {
    static let clut = Notification.Name("CLUTChanged"), opacity = Notification.Name("OpacityChanged")
}

/// What each window was given.
@MainActor var taken: Set<String> = []

final class ColorTransferView: NSView {
    @objc(convertCLUT:::) func convertCLUT(_ r: UnsafeMutablePointer<UInt8>, _ g: UnsafeMutablePointer<UInt8>, _ b: UnsafeMutablePointer<UInt8>) { r[1] = 7 }
}
final class OpacityTransferView: NSView {
    @objc func getPoints() -> NSMutableArray! { ["draft"] }
}

class NamedController: NSWindowController {
    let name: String
    init(_ name: String, _ window: NSWindow) { self.name = name; super.init(window: window) }
    required init?(coder: NSCoder) { nil }
}

struct ColourTables {
    @MainActor func colourTableEdited(_ editor: ColorTransferView?, in viewer: ViewerController) { if editor != nil { taken.insert(viewer.name + " colours") } }
    @MainActor func opacityTableEdited(_ editor: OpacityTransferView?, in viewer: ViewerController) { if editor != nil { taken.insert(viewer.name + " opacities") } }
}
struct SessionGraph { let colourTables = ColourTables() }
final class ViewerController: NamedController { let sessionGraph = SessionGraph() }

class Window3DController: NamedController {
    func view() -> Any? { nil }
    func sendSetCLUT(to view: AnyObject?, _ r: inout [UInt8], _ g: inout [UInt8], _ b: inout [UInt8]) { if r[1] == 7 { taken.insert(name + " controller colours") } }
}
final class VRController: Window3DController {}

final class VRView: NSView {
    var horos_controller: VRController?
    var name: String { horos_controller?.name ?? "view" }
    func setCLUT(_ r: inout [UInt8], _ g: inout [UInt8], _ b: inout [UInt8]) { if r[1] == 7 { taken.insert(name + " view colours") } }
    func setOpacity(_ points: [Any]?) { if points?.first as? String == "draft" { taken.insert(name + " view opacities") } }
}
'''

DRIVER = r'''
import AppKit

@MainActor func newWindow() -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    return window
}

@main @MainActor struct Harness {
    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let nc = NotificationCenter.default
        let viewers = ["2D a", "2D b"].map { ViewerController($0, newWindow()) }
        for viewer in viewers {
            nc.addObserver(viewer, selector: #selector(ViewerController.clutChanged(_:)), name: .clut, object: nil)
            nc.addObserver(viewer, selector: #selector(ViewerController.opacityChanged(_:)), name: .opacity, object: nil)
        }
        let volumes = ["3D a", "3D b"].map { VRController($0, newWindow()) }
        var views: [VRView] = []
        for volume in volumes {
            let view = VRView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
            view.horos_controller = volume
            volume.window!.contentView!.addSubview(view)
            views.append(view)
            nc.addObserver(volume, selector: #selector(Window3DController.clutChanged(_:)), name: .clut, object: nil)
            nc.addObserver(view, selector: #selector(VRView.clutChanged(_:)), name: .clut, object: nil)
            nc.addObserver(view, selector: #selector(VRView.opacityChanged(_:)), name: .opacity, object: nil)
        }
        func colours(_ name: String) -> Set<String> { name.hasPrefix("2D") ? [name + " colours"] : [name + " controller colours", name + " view colours"] }
        func opacities(_ name: String) -> Set<String> { [name + (name.hasPrefix("2D") ? " opacities" : " view opacities")] }
        let names = (viewers as [NamedController] + volumes).map(\.name)

        var failures = 0
        /// Both editors in `editorWindow`, rendered: who took the draft.
        func render(in editorWindow: NSWindow?, _ expected: [String], _ what: String) {
            let clut = ColorTransferView(frame: .zero), opacity = OpacityTransferView(frame: .zero)
            for editor in [clut, opacity] { editorWindow?.contentView?.addSubview(editor) }
            for (name, editor, takers) in [(Notification.Name.clut, clut as NSView, colours), (.opacity, opacity, opacities)] {
                taken = []
                nc.post(name: name, object: editor)
                let wanted = expected.reduce(into: Set<String>()) { $0.formUnion(takers($1)) }
                if taken != wanted {
                    print("FAIL: \(what): \(name.rawValue) taken by \(taken.sorted()), expected \(wanted.sorted())")
                    failures += 1
                }
            }
        }
        func renderSheet(of controller: NamedController, _ what: String) {
            let sheet = newWindow()
            controller.window!.beginSheet(sheet)
            guard sheet.sheetParent === controller.window else { print("FAIL: no sheet"); exit(1) }
            render(in: sheet, [controller.name], what)
            controller.window!.endSheet(sheet)
            sheet.orderOut(nil)
        }
        for controller in viewers as [NamedController] + volumes { renderSheet(of: controller, "a sheet of \(controller.name)") }
        let fullScreen = newWindow()
        fullScreen.contentView!.addSubview(views[0])
        renderSheet(of: volumes[0], "a sheet of 3D a in full screen")
        render(in: newWindow(), names, "an editor in a window of its own")
        render(in: nil, names, "an editor in no window")
        if failures == 0 { print("PASS: Render changes only the window whose sheet the editor is, and all of them from an editor that is no sheet") }
        exit(failures == 0 ? 0 : 1)
    }
}
'''

parts = [
    'import AppKit\n',
    'extension ViewerController {\n' + handlers('Horos/Sources/ViewerController+ColorTables.swift', 'CLUTChanged', 'OpacityChanged') + '}\n',
    'extension Window3DController {\n' + handlers('Horos/Sources/Window3DController+ColorTables.swift', 'CLUTChanged') + '}\n',
    'extension VRView {\n' + handlers('Horos/Sources/VRView+Transfer.swift', 'CLUTChanged', 'OpacityChanged') + '}\n',
]
with tempfile.TemporaryDirectory(prefix='horos-transfer-editor-') as directory:
    folder = Path(directory)
    files = {'standins.swift': STAND_INS, 'handlers.swift': '\n'.join(parts), 'driver.swift': DRIVER}
    if 'TransferEditorSheet.' in files['handlers.swift']:
        files['rule.swift'] = source(RULE)
    for name, text in files.items():
        (folder / name).write_text(text, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', *[str(folder / name) for name in files],
                    '-o', str(folder / 'test')], check=True)
    sys.exit(subprocess.run([str(folder / 'test')], timeout=60).returncode)
