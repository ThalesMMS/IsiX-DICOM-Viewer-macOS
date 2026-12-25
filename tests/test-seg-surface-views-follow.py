#!/usr/bin/env python3
"""The surfaces of a DICOM SEG reach every view of their viewer as soon as they change.

- Hiding or showing a surface, or changing its colour, draws the 2D views
  again, where its outline is: they have layers of their own, and drawing the
  window's content view again does not draw them.
- A volume rendering window that opens has the surfaces, also when it opens
  behind another application and does not become the main window.

The part of the panel (ViewerSEGSurface.swift) that carries a change to the
views, the method that shows a volume rendering window (VRController.swift) and
ImageDrawingPause.swift are compiled as they are, over doubles of the session,
of the VTK scenes and of the image view, in windows nobody sees.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(name):
    path = f'Horos/Sources/{name}.swift'
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode()
    return (root / path).read_text()


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at)]


panel = read('ViewerSEGSurface')
views = between(panel, "    /// Whether `controller` is the viewer's", "    // OpenGL's numbers")
observers = '\n'.join(line for line in panel.splitlines()
                      if 'nc.addObserver(' in line and any(name in line for name in ('didBecomeMain', 'windowShown')))
rendering = read('VRController')
shown = '    static let windowShown' if '    static let windowShown' in rendering else '    public override func showWindow('
shown = between(rendering, shown, '\n    }\n') + '\n    }\n'

SOURCE = r'''
import AppKit

class DCMView: NSView {
    var drawings = 0
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) { drawings += 1 }
}
final class Mesh { let vertices = 0, triangles = 0 }
struct SEGViewerSurface {
    let number: UInt16, mesh: Mesh
    var red = 1.0, green = 0.0, blue = 0.0, opacity = 1.0, visible = true
}
final class Session { var isCurrent = true, snapshots: [SEGViewerSurface] = [] }
final class IsiXVTKActor {
    var visible = true, opacity = 1.0
    static func mesh(vertices: Int, triangles: Int) throws -> IsiXVTKActor { IsiXVTKActor() }
    func actorSharingInput() throws -> IsiXVTKActor { IsiXVTKActor() }
    func setColor(red: Double, green: Double, blue: Double) {}
    func setUniformScale(_ scale: Double) {}
}
/// The actors of each view's renderer.
var rendered: [ObjectIdentifier: [IsiXVTKActor]] = [:]
@MainActor final class IsiXVTKScene {
    let view: AnyObject
    init?(borrowingRendererOf view: AnyObject) { self.view = view }
    var rendererIdentity: UnsafeRawPointer { UnsafeRawPointer(Unmanaged.passUnretained(view).toOpaque()) }
    func addActor(_ actor: IsiXVTKActor) { rendered[ObjectIdentifier(view), default: []].append(actor) }
    func removeActor(_ actor: IsiXVTKActor) { rendered[ObjectIdentifier(view)]?.removeAll { $0 === actor } }
    func resetCamera() {}
}
final class SurfaceView: NSView { lazy var surfaceScene = IsiXVTKScene(borrowingRendererOf: self)! }
class Window3DController: NSWindowController { func view() -> Any? { window?.contentView } }
final class RenderingView: NSView {
    @objc let factor = 1.0
    func squareView(_ sender: Any?) {}
}
final class VRController: Window3DController {
    @objc var viewer2D: ViewerController?
    let styleName = "standard"
    var vrView: RenderingView? { window?.contentView as? RenderingView }
SHOWN
}
final class ViewerController: NSWindowController {}

@MainActor final class SEGSurfaceController: NSObject {
    weak var viewer: ViewerController?
    let session = Session(), table = NSTableView(), surfaceView = SurfaceView()
    var cameraInitialized = false
    var actors: [IsiXVTKActor] = [], externalScenes: [IsiXVTKScene] = [], meshes: [UInt16: IsiXVTKActor] = [:]
    var shown: [SEGViewerSurface] = []
    var externalMeshes: [UnsafeRawPointer: (factor: Double, actors: [UInt16: IsiXVTKActor])] = [:]
    func updateSelection() {}
    init(_ viewer: ViewerController) {
        self.viewer = viewer
        super.init()
        let nc = NotificationCenter.default
OBSERVERS
    }
VIEWS
}

var failed = false
@MainActor func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failed = true }
}
func window(_ content: NSView) -> NSWindow {
    let made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
    made.isReleasedWhenClosed = false
    made.alphaValue = 0
    made.ignoresMouseEvents = true
    made.contentView = content
    return made
}
func drawn() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)) }

NSApplication.shared.setActivationPolicy(.accessory)
let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200)), split = NSView(frame: content.bounds)
let image = DCMView(frame: content.bounds)
split.addSubview(image)
content.addSubview(split)
let viewer = ViewerController(window: window(content))
viewer.window?.orderFront(nil)
let panel = SEGSurfaceController(viewer)
panel.session.snapshots = [SEGViewerSurface(number: 1, mesh: Mesh())]
panel.changed(nil)
drawn()
for (name, change) in [("hidden", { panel.session.snapshots[0].visible = false }), ("shown", { panel.session.snapshots[0].visible = true }),
                       ("given a colour", { panel.session.snapshots[0].green = 1 }), ("made transparent", { panel.session.snapshots[0].opacity = 0.5 })] {
    let before = image.drawings
    change()
    panel.changed(nil)
    drawn()
    check(image.drawings > before, "the 2D view does not draw again when a surface is \(name)")
}

let rendering = VRController(window: window(RenderingView(frame: content.bounds)))
rendering.viewer2D = viewer
let other = VRController(window: window(RenderingView(frame: content.bounds)))
rendering.showWindow(nil)
other.showWindow(nil)
check(!NSApp.isActive && !rendering.window!.isMainWindow, "the volume rendering window is the main one, which this test cannot use")
check(rendered[ObjectIdentifier(rendering.window!.contentView!)]?.map(\.opacity) == [0.5], "a volume rendering window opens without the surfaces")
check(rendered[ObjectIdentifier(other.window!.contentView!)] == nil, "the window of another viewer has the surfaces")
exit(failed ? 1 : 0)
'''

with tempfile.TemporaryDirectory(prefix='isix-seg-views-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(SOURCE.replace('SHOWN\n', shown).replace('OBSERVERS', observers).replace('VIEWS\n', views))
    (folder / 'ImageDrawingPause.swift').write_text(read('ImageDrawingPause'))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(folder / 'main.swift'), str(folder / 'ImageDrawingPause.swift'),
                            '-o', str(folder / 'views')], capture_output=True, text=True)
    if built.returncode:
        print('\n'.join(line for line in built.stderr.splitlines() if 'error:' in line) or built.stderr[-4000:])
        print('FAIL: the panel does not compile')
        sys.exit(1)
    run = subprocess.run([str(folder / 'views')], capture_output=True, text=True, timeout=60)
print(run.stdout, end='')
if run.returncode:
    print(run.stderr[-2000:])
    sys.exit(1)
print('PASS: a change of a surface draws the 2D views again, and a volume rendering window opens with the surfaces')
