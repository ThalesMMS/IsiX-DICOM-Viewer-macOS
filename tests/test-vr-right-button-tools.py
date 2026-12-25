#!/usr/bin/env python3
"""The right button of the volume rendering window ends the tool it began.

It zooms, and with a modifier key has that key's tool: Command moves, Control
rotates, Option sets the window level, Command-Control turns the camera. The
release ended the zoom alone: after the others the volume stayed at the coarse
sampling of a drag, with the camera's movement open, until a click of the left
button, and the drag moved the camera's interactor whatever the tool.

The press of these tools, the drag and the release are compiled as they stand
(VRView+Mouse.swift, VRView+Gestures.swift) over a double of the VTK view, with
the rule of the buttons (IsiXImaging's VolumeViewButtons). No build of the app is
needed. After a press and a release with each modifier, the sampling is the
volume's own, the movement ended and the image was asked for again; each drag is that
of its tool; the button alone zooms as before, and so ends the left one.

    python3 tests/test-vr-right-button-tools.py [git revision]

The argument reads the mouse's source from that revision: the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import isix_modules  # noqa: E402

root = Path(__file__).resolve().parents[1]
path = 'Horos/Sources/VRView+Mouse.swift'
if len(sys.argv) > 1:
    mouse = subprocess.run(['git', '-C', str(root), 'show', f'{sys.argv[1]}:{path}'], check=True, capture_output=True, text=True).stdout
else:
    mouse = (root / path).read_text(encoding='utf-8')
gestures = (root / 'Horos/Sources/VRView+Gestures.swift').read_text(encoding='utf-8')


def method(text, signature):
    start = text.index(signature)
    return text[start:text.index('\n    }', start) + 6] + '\n'


methods = method(gestures, 'func getTool(_ event: NSEvent?, buttonTool') + ''.join(method(mouse, f'public override func {name}(') for name in (
    'rightMouseDown', 'rightMouseDragged', 'rightMouseUp', 'mouseUp')) + method(mouse, 'func zoomMouseUp(')
if 'private func endTool(' in mouse:
    methods += method(mouse, 'private func endTool(')
# The tools of the press that move the camera or set the window level.
start = mouse.index('            } else if tool == .tWL {')
press = '            if false {\n' + mouse[start:mouse.index('            } else if tool == .t3Dpoint {', start)] + '            }\n'

driver = r'''
import AppKit
import IsiXImaging

enum ToolMode: Int16 {
    case tWL = 0, tTranslate, tZoom, tRotate, tNext, tMesure, tROI, t3DRotate, tOval = 9, tAngle = 12, t3Dpoint = 16, t3DCut, tCamera3D
    case tBonesRemoval = 21, tWLBlended
}
enum MouseEvent { case leftButtonPress, leftButtonRelease, rightButtonPress, move }
extension Notification.Name { static let OsirixVRCameraDidChange = Notification.Name("camera") }
enum VRInteractionGeometry { @MainActor static func backingPoint(_ point: NSPoint, in view: NSView) -> NSPoint { point } }
enum VTKRetinaGeometry { @MainActor static func displaySize(of view: NSView) -> NSSize { NSSize(width: 100, height: 100) } }
enum CConversion { static func int(_ value: Double) -> Int32 { Int32(value) } }
enum PreciseMouse { enum Use { case zoom }; static func appliedDelta(_ delta: Double, for use: Use) -> Double { delta } }
@MainActor enum IsiXVTKVolumeView { static var volumeRenderingSuppressed = false }
enum VolumeRenderingPreferences { static let rotate3DAroundPointUnderMouse = 0 }
struct Graph { let preferences = [false] }

/// VTK's view: its sampling, and the button its interactor holds down.
final class VTK {
    var volume: Float = 1, blending: Float = 1, held = false, moves = 0, renders = 0, cameraDistance = 5.0
    func setVolumeMinimumImageSampleDistance(_ distance: Float) { volume = distance }
    func setBlendingMinimumImageSampleDistance(_ distance: Float) { blending = distance }
    func setInteractorEventX(_ x: Int32, y: Int32, control: Int32, shift: Int32) {}
    func invokeInteractorEvent(_ event: MouseEvent) {
        switch event {
        case .leftButtonPress, .rightButtonPress: held = true
        case .leftButtonRelease: held = false
        case .move: moves += 1
        }
        renders += 1
    }
    func getCameraPosition(_ v: inout [Double]) {}
    func getCameraDirection(ofProjection v: inout [Double]) {}
    func interactorWorld(toDisplayX: Double, y: Double, z: Double, display: inout [Double]) {}
    func interactorDisplay(toWorldX: Double, y: Double, z: Double, world: inout [Double]) {}
    func getCameraWindowCenter(_ v: inout [Double]) {}
    func setCameraWindowCenterX(_ x: Double, y: Double) {}
    func setInteractorRotationPivot(_ pivot: [Double]) {}
    func clearInteractorRotationPivot() {}
    func setCameraClippingRangeNear(_ near: Double, far: Double) {}
    func resetCameraClippingRange() {}
    func cameraDolly(_ factor: Double) {}
    func cameraComputeViewPlaneNormal() {}
    func cameraOrthogonalizeViewUp() {}
    func setCropBoxHandleSize(_ size: Double) {}
}

class VRView: NSView {
    static let horos_drawLock: NSRecursiveLock? = NSRecursiveLock()
    let horos_vtk = VTK(), processGraph = Graph(), horos_LOD: Float = 1, lowResLODFactor: Float = 4, horos_factor: Float = 1
    var horos_hasChanged = false, horos_contextualMenuActive = false, horos_resizeFrame = false, horos_bestRenderingWasGenerated = false
    var horos_currentTool = ToolMode.t3DRotate, horos__tool = ToolMode.t3DRotate, horos_rightMouseDownTimer: Timer?
    var horos_wl: Float = 40, horos_ww: Float = 400, horos_blendingWl: Float = 0, horos_blendingWw: Float = 0
    var horos_startWW: Float = 0, horos_startWL: Float = 0, horos_startMin: Float = 0, horos_startMax: Float = 0
    var horos_mouseLocStart = NSPoint.zero, horos_hasSlabRotationPivot = false, horos_slabRotationPivot = UnsafeMutablePointer<Double>.allocate(capacity: 3)
    var projectionMode = 0, clipRangeActivated = false, clippingRangeThickness: Float = 1, keep3DRotateCentered = true
    var drags: [ToolMode] = [], redraws = 0, structures = 0
    override var needsDisplay: Bool { get { redraws > 0 } set { if newValue { redraws += 1 } } }
    func eventToPlugins(_ event: NSEvent) -> Bool { false }
    func deleteMouseDownTimer() {}
    func deleteRightMouseDownTimer() {}
    func computeLength() {}
    func panX(_ x: Double, y: Double) {}
    func selectStructure(with event: NSEvent) { structures += 1 }
    func get3DPixelUnder2DPositionX(_ x: Float, y: Float, pixel: inout [Int], position: inout [Float], value: inout Float) -> Bool { false }
    override func mouseDown(with theEvent: NSEvent) {
        let vtk = horos_vtk, LOD = horos_LOD, tool = getTool(theEvent, buttonTool: nil)
        var mouseLoc = NSPoint.zero, mouseLocPre = NSPoint.zero
        horos__tool = tool
PRESS
        _ = (mouseLoc, mouseLocPre)
    }
    /// The drag of a tool; that of the zoom is the right button's.
    override func mouseDragged(with theEvent: NSEvent) {
        drags.append(horos__tool)
        if horos__tool == .tZoom { rightMouseDragged(with: theEvent) }
    }
METHODS
}

var failures = 0
@MainActor func check(_ ok: Bool, _ message: String) { if !ok { failures += 1; print("FAIL: " + message) } }
func event(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: NSPoint(x: 9, y: 9), modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                       eventNumber: 0, clickCount: 1, pressure: 1)!
}
@MainActor func ended(_ view: VRView, _ name: String) {
    let vtk = view.horos_vtk
    check(vtk.volume == 1 && vtk.blending == 1, "\(name): the image stays at the sampling of a drag")
    check(!vtk.held, "\(name): the camera's movement goes on after the release")
    check(view.redraws > 0 || vtk.renders > 0, "\(name): the image is not drawn again")
}
let keys: [(String, NSEvent.ModifierFlags, ToolMode)] = [
    ("Command", .command, .tTranslate), ("Control", .control, .tRotate), ("Option", .option, .tWL),
    ("Command-Option", [.command, .option], .tRotate), ("Command-Control", [.command, .control], .tCamera3D)
]
for (name, flags, tool) in keys {
    let view = VRView()
    view.rightMouseDown(with: event(.rightMouseDown, flags))
    check(view.horos__tool == tool && view.horos_vtk.volume == 4, "\(name): the press began another tool")
    view.rightMouseDragged(with: event(.rightMouseDragged, flags))
    check(view.drags == [tool] && view.horos_vtk.moves == 0, "\(name): the drag is not that of the tool")
    (view.redraws, view.horos_vtk.renders) = (0, 0)
    // The key can be up before the button.
    view.rightMouseUp(with: event(.rightMouseUp, []))
    ended(view, name)
    check(view.structures == 0, "\(name): the release of the right button selects a structure")
}
// The right button alone, and the left one with Shift: the zoom.
for right in [true, false] {
    let view = VRView(), flags: NSEvent.ModifierFlags = right ? [] : .shift
    if right { view.rightMouseDown(with: event(.rightMouseDown, flags)) } else { view.mouseDown(with: event(.leftMouseDown, flags)) }
    check(view.horos__tool == .tZoom && view.horos_vtk.held && view.horos_vtk.volume == 4, "the zoom does not begin")
    if right { view.rightMouseDragged(with: event(.rightMouseDragged, flags)) } else { view.mouseDragged(with: event(.leftMouseDragged, flags)) }
    check(view.horos_vtk.moves == 1 && view.drags.count == (right ? 0 : 1), "the drag does not zoom")
    if right { view.rightMouseUp(with: event(.rightMouseUp, flags)) } else { view.mouseUp(with: event(.leftMouseUp, flags)) }
    ended(view, "zoom")
    check(view.structures == (right ? 0 : 1), "the release of the left button lost its structure")
}
// The left button's own tool, and the corner that resizes the view, which the right button does not drag.
do {
    let view = VRView()
    view.mouseDown(with: event(.leftMouseDown, []))
    check(view.horos_vtk.held, "the rotation does not begin")
    view.mouseUp(with: event(.leftMouseUp, []))
    ended(view, "rotation")
    view.horos_resizeFrame = true
    view.rightMouseDragged(with: event(.rightMouseDragged, []))
    check(view.drags.isEmpty, "the right button resizes the view")
}
if failures > 0 { exit(1) }
print("PASS: the right button of the volume rendering window ends the tool it began")
'''

with tempfile.TemporaryDirectory() as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(driver.replace('PRESS\n', press, 1).replace('METHODS\n', methods, 1), encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', *isix_modules.module_flags('IsiXImaging', folder / 'modules'),
                    str(folder / 'main.swift'), '-o', str(folder / 'probe')], check=True, timeout=500)
    sys.exit(subprocess.run([str(folder / 'probe')], timeout=120).returncode)
