#!/usr/bin/env python3
"""A tool of the volume rendering takes only the keys that erase what it drew.

With Length, Angle or Oval in hand every other key was lost in the branch of
the tool: the hot keys that had chosen it could not leave it, and Escape never
reached the full screen, where there is no toolbar to change the tool with.
The scissors kept Escape too, without a contour to erase.

The keys of the view, as written in VRView+Keyboard.swift, run here between
stand-ins of the view, its measurements and its window. For the four tools,
with something drawn and without, the test reads where "[", "w", "1", Escape
and Delete go; for the scissors, that Return, Tab and Delete still cut.

`<git revision>` as an optional argument reads the source from that revision,
the negative control.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

root = Path(__file__).resolve().parents[1]
PATH = 'Horos/Sources/VRView+Keyboard.swift'
if len(sys.argv) > 1:
    text = subprocess.check_output(['git', '-C', str(root), 'show', f'{sys.argv[1]}:{PATH}']).decode('utf-8', 'replace')
else:
    text = (root / PATH).read_text(encoding='utf-8', errors='replace')
helpers = text[text.index('/// The keys that delete'):text.index('extension VRView {')]
keys = text[text.index('    public override func keyDown('):text.index('    @IBAction @objc(undo:)')].replace('public override', 'override')

PROBE = r'''
import AppKit

enum ToolMode { case tMesure, tAngle, tOval, t3DCut, t3Dpoint, t3DRotate }
enum StereoMode: Int { case off, twoScreens }
/// What a key did.
@MainActor var done = [String]()

@MainActor final class IsiXVTKVolumeView {
    static var volumeRenderingSuppressed = false
    var cameraParallelProjection = true, scissorsPointCount = 0, activeLinePointCount = 0, activeLineVisible = false
    func setScissorsOutline(_ points: UnsafePointer<Double>?, count: Int) { scissorsPointCount = count; done.append("erase") }
    func clearActiveLine() { activeLinePointCount = 0; done.append("erase") }
    func hideOval() { done.append("erase") }
}
@MainActor enum VRInteractionGeometry { static func backingPoint(_ point: NSPoint, in view: NSView) -> NSPoint { point } }
@MainActor final class Controller {
    func offFullScreen() { done.append("leave the full screen") }
    func horosScissorRestoreRefusal() -> String? { nil }
}
final class VRController: NSWindowController {}
@MainActor final class Notifications { func post(title: String, description: String, name: String) {} }
@MainActor final class Graph { let userNotifications = Notifications() }
@MainActor enum HorosAlertPanel {
    static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) { done.append("alert") }
}
@MainActor final class WaitRendering {
    init?(_ text: String) {}
    func showWindow(_ sender: Any?) {}
    func close() {}
}
final class HotKeys { func key(typedBy event: NSEvent) -> String? { event.characters } }
@MainActor enum DCMView { static let hotKeyMap: HotKeys? = HotKeys() }

@HELPERS@
final class VRView: NSView {
    let horos_vtk = IsiXVTKVolumeView(), processGraph = Graph(), horos_controller: Controller? = Controller()
    let horos_flyToDestination = UnsafeMutablePointer<Float>.allocate(capacity: 3), horos_deleteRegionLock: NSLock? = NSLock()
    var tool = ToolMode.t3DRotate, horos_flyto = false, horos_isRotating = false, horos_bestRenderingWasGenerated = true
    var horos_ROIPoints: NSMutableArray?, horos_pixList: NSMutableArray?, horos_angleMeasurementCount: Int32 = 0, horos_Oval2DRadius = 0.0
    func currentTool() -> ToolMode { tool }
    func eventToPlugins(_ event: NSEvent) -> Bool { false }
    func horosStereoMode() -> Int { 0 }
    func horosSetStereoMode(_ mode: Int) {}
    func get3DPixelUnder2DPositionX(_ x: Float, y: Float, pixel: UnsafeMutablePointer<Int>, position: UnsafeMutablePointer<Float>,
                                    value: UnsafeMutablePointer<Float>) -> Bool { false }
    func setRotating(_ on: Bool) {}
    func azimuth(_ angle: Float) {}
    override func display() {}
    func clearAngleMeasurement() { horos_angleMeasurementCount = 0; done.append("erase") }
    func computeLength() {}
    func deleteRegion(_ c: Int32, _ pixels: NSMutableArray, _ all: Bool) { done.append("cut \(c)") }
    func isAny3DPointSelected() -> Bool { false }
    func removeSelected3DPoint() {}
    /// The hot keys the tools and the presets have.
    func actionForHotKey(_ key: String!) -> Bool {
        guard ["[", "w", "1"].contains(key) else { return false }
        done.append("hot key \(key!)")
        return true
    }
    func horosVTKKeyDown(_ event: NSEvent) { done.append("the view") }
@KEYS@
}

@main struct Probe {
    @MainActor static func main() {
        var failures = [String]()
        let escape = "\u{1b}", delete = "\u{7f}"
        for (name, tool) in [("Length", ToolMode.tMesure), ("Angle", .tAngle), ("Oval", .tOval), ("Scissors", .t3DCut)] {
            for drawn in [false, true] {
                func view() -> VRView {
                    let view = VRView(frame: .zero)
                    view.tool = tool
                    if drawn {
                        switch tool {
                        case .tMesure: (view.horos_vtk.activeLinePointCount, view.horos_vtk.activeLineVisible) = (2, true)
                        case .tAngle: view.horos_angleMeasurementCount = 1
                        case .tOval: view.horos_Oval2DRadius = 12
                        default: view.horos_vtk.scissorsPointCount = 4
                        }
                    }
                    return view
                }
                func press(_ key: String, on view: VRView, does expected: String) {
                    done = []
                    view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                        characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!)
                    let what = "\(name)\(drawn ? " with something drawn" : ""), key \(key.unicodeScalars.first!.value)"
                    if done != [expected] { failures.append("\(what): \(done), not \(expected)") }
                    if IsiXVTKVolumeView.volumeRenderingSuppressed { failures.append("\(what): the rendering stays off") }
                }
                for key in ["[", "w", "1"] { press(key, on: view(), does: "hot key \(key)") }
                let escaped = view()
                if drawn { press(escape, on: escaped, does: "erase") }
                press(escape, on: escaped, does: "leave the full screen")
                if tool == .t3DCut {
                    for (key, code) in [("\r", 13), ("\t", 9), (delete, 127)] { press(key, on: view(), does: drawn ? "cut \(code)" : "alert") }
                } else {
                    press(delete, on: view(), does: drawn ? "erase" : "the view")
                }
            }
        }
        for failure in failures { print("FAIL:", failure) }
        if !failures.isEmpty { exit(1) }
        print("PASS: a tool of the volume rendering takes Escape and Delete while it has something to erase, and no other key")
    }
}
'''
with tempfile.TemporaryDirectory(prefix='vr-tool-keys-') as directory:
    source, program = Path(directory) / 'probe.swift', Path(directory) / 'probe'
    source.write_text(PROBE.replace('@HELPERS@', helpers).replace('@KEYS@', keys), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-target', 'arm64-apple-macos15.0', str(source), '-o', str(program)],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not build:\n' + '\n'.join(line for line in built.stderr.splitlines() if 'error' in line)[:4000])
    sys.exit(subprocess.run([str(program)], timeout=60).returncode)
