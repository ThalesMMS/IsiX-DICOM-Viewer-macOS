#!/usr/bin/env python3
"""The commands of the endoscopy window that move its camera along a path.

The methods of EndoscopyViewer.swift are compiled as they are into a double of
the window: real views, buttons and arrays, and doubles of the volume, of the
path solver and of the fly-thru panel.

1. Exporting a path to the fly-thru left the place on the path at its end or
   past it, and the down arrow then read a point that is not there; so did a
   search that found nothing after a walk along the former path, which stayed
   drawn, with the export enabled for a path of no point.
2. With two windows open, the arrows, the wheel and the focal point of one
   moved the camera of the other, or searched its path. What a view of another
   window posts is left to it; what is posted without a view is for every one.
3. Between the first two slices the camera sent towards the end of the volume
   looked away from it, and on the first or the last slice it could stand where
   it looked, with no direction.
4. The box of the fly-thru panel that adds the three planes to the export came
   back off when the panel was opened again, and the planes were still exported.

`<git revision>` as an optional argument reads the sources from that revision:
that is the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def method(source, signature, optional=False):
    at = source.find(signature)
    if at < 0:
        assert optional, f'EndoscopyViewer.swift lost {signature}'
        return ''
    depth = 0
    for index in range(source.index('{', at), len(source)):
        depth += {'{': 1, '}': -1}.get(source[index], 0)
        if depth == 0:
            return source[at:index + 1]
    raise AssertionError(signature)


viewer = read('Horos/Sources/EndoscopyViewer.swift')
functions = '\n'.join(method(viewer, f'private func {name}(') for name in ('objIsEqualTo', 'intOf', 'addObject', 'cInt32'))
methods = '\n\n'.join(
    [method(viewer, f'public dynamic func {name}(') for name in (
        'pathAssistantSetPointB', 'pathAssistantExportToFlyThru', 'flyThruAssistantGoForward', 'flyThruAssistantGoBackward',
        'updateCenterlineInMPRViews', 'setCameraAtPosition', 'setCameraPosition', 'flyThruControllerInit', 'setExportAllViews')]
    # What a former revision has not: the control runs without it.
    + [method(viewer, f'private {name}', optional=True) for name in ('var hasPathToExport', 'func placeCamera(', 'func isFromAnotherWindow(')]
    + [method(viewer, '@objc(changeFocalPoint:)')])

# The arrows and the wheel say which view they come from.
silent = []
for name, commands in (('EndoscopyMPRView', 2), ('EndoscopyVRView', 4)):
    posts = re.findall(r'Name\("PathAssistantGo(?:For|Back)wardNotification"\), object: (\w+)', read(f'Horos/Sources/{name}.swift'))
    if posts != ['self'] * commands:
        silent.append(f'FAIL: {name} posts the commands of the path with {posts}')

program = r'''
import AppKit

let NAVIGATORMODE_BASIC: Int32 = 1, NAVIGATORMODE_2POINT: Int32 = 2
let ERROR_NOENOUGHMEM: Int32 = 1, ERROR_CANNOTFINDPATH: Int32 = 2, ERROR_DISTTRANSNOTFINISH: Int32 = 3

@objcMembers final class Point3D: NSObject {
    var x: Float = 0, y: Float = 0, z: Float = 0
    static func point() -> Point3D { Point3D() }
    override init() {}
    init(values x: Float, _ y: Float, _ z: Float) { (self.x, self.y, self.z) = (x, y, z) }
}
@objcMembers final class OSIVoxel: NSObject {
    var x: Float = 0, y: Float = 0, z: Float = 0
    init(_ x: Float, _ y: Float, _ z: Float) { (self.x, self.y, self.z) = (x, y, z) }
    static func point(withX x: Float, y: Float, z: Float, value: NSNumber?) -> OSIVoxel { OSIVoxel(x, y, z) }
    static func point(withPoint3D p: Point3D) -> OSIVoxel { OSIVoxel(p.x, p.y, p.z) }
}
final class Camera { var position: Point3D?, focalPoint: Point3D? }
/// A slice of 0.5 mm pixels, 2 mm from the one before.
final class DCMPix: NSObject {
    let z: Float
    init(_ index: Int) { z = Float(index) * 2 }
    func convertX(_ x: Float, pixY y: Float, toDICOMCoords d: UnsafeMutablePointer<Float>, pixelCenter: Bool) {
        (d[0], d[1], d[2]) = (x * 0.5, y * 0.5, z)
    }
}
@MainActor enum HorosAlertPanel {
    static var messages: [String] = []
    @discardableResult static func run(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        messages.append(message ?? "")
        return 0
    }
}
extension Notification.Name {
    static let focal = Self("changeFocalPoint"), forward = Self("PathAssistantGoForwardNotification"), backward = Self("PathAssistantGoBackwardNotification")
}
final class Waiting { func close() {} }

final class OrthogonalMPRView: NSView {
    var slices: NSArray?
    var curImage: Int32 = 0
    var cross: (x: Float, y: Float) = (10, 10), shift = (x: 0, y: 0)
    func pixList() -> NSArray? { slices }
    func crossPositionX() -> Float { cross.x }
    func crossPositionY() -> Float { cross.y }
    func focalShiftX() -> Int { shift.x }
    func focalShiftY() -> Int { shift.y }
    func setFocalShiftX(_ x: Int) { shift.x = x }
    func setFocalShiftY(_ y: Int) { shift.y = y }
}
@MainActor func endoscopyView(_ view: OrthogonalMPRView?) -> OrthogonalMPRView? { view }

@MainActor final class PlaneController {
    let views = (0..<3).map { _ in OrthogonalMPRView() }
    func originalView() -> OrthogonalMPRView? { views[0] }
    func xReslicedView() -> OrthogonalMPRView? { views[1] }
    func yReslicedView() -> OrthogonalMPRView? { views[2] }
    func sign() -> Float { -1 }
}

/// The path solver: what a search finds, and what is asked of the path.
@MainActor final class FlyAssistant {
    var found: Int32 = 0, length = 40, averagedAt: [Int32] = [], steps = 0, step: Float = 1
    func createCenterline(_ line: NSMutableArray?, fromPointA a: Point3D?, toPointB b: Point3D?, withSmoothing: Bool) -> Int32 {
        if found == 0 { Viewer.path(length).forEach { line?.add($0) } }
        return found
    }
    func caculateNextPosition(from pt: Point3D, towards dir: Point3D) -> Int32 {
        steps += 1
        (dir.x, dir.y, dir.z) = (0, 0, step)
        pt.z = min(max(pt.z + step, 0), 39)
        return 0
    }
    func computeMaximizingViewDirection(from a: OSIVoxel?, lookingAt b: OSIVoxel?) -> OSIVoxel? { b }
    func radius(atPoint p: OSIVoxel?) -> Float { 4 }
    func averageRadius(at index: Int32, on line: NSMutableArray?, inRange: Int32) -> Float {
        averagedAt.append(index)
        return 3 + Float(index % 5)
    }
}

@MainActor final class Steps {
    var cameras: [Camera] = [], resets = 0
    func flyThruTag(_ tag: Int32) { if tag == 2 { cameras = []; resets += 1 } }
    weak var panel: FlyThru?
    /// As the panel's: the view is captured here, whatever -addObject: is given.
    func addCurrentCamera() { cameras.append(panel!.currentCamera!) }
    func addObject(_ camera: Any) { addCurrentCamera() }
    func resetCameraIndexes() {}
}
@MainActor final class FlyThru {
    let stepsArrayController: Steps? = Steps()
    let box = NSButton(checkboxWithTitle: "inclu. MPR views", target: nil, action: nil)
    weak var vr: VRController?
    init(_ vr: VRController) { self.vr = vr; stepsArrayController!.panel = self }
    var captures = 0
    var currentCamera: Camera? { captures += 1; return vr?.cameras.last }
    func exportButtonOption() -> NSButton? { box }
}
@MainActor final class VRController {
    let rendering = NSView()
    var cameras: [Camera] = [], panel: FlyThru?
    func view() -> Any! { rendering }
    func factor() -> Float { 1 }
    /// One panel at a time, as the window's controller opens it: with the box of the nib, off.
    func flyThruControllerInit(_ sender: Any!) { if panel == nil { panel = FlyThru(self) } }
    func flyThruController() -> FlyThru? { panel }
    // What the viewer sends its 3D view.
    func camera(withThumbnail: Bool) -> Camera? { Camera() }
    func setCenterlineCamera(_ camera: Camera?) { cameras.append(camera!) }
}

FUNCTIONS

@MainActor @objcMembers final class Viewer: NSObject {
    var window: NSWindow?
    var mprController: PlaneController? = PlaneController(), vrController: VRController! = VRController()
    var vrView: VRController? { vrController }
    var pathAssistantLookBackButton: NSButton? = NSButton(), pathAssistantExportToFlyThruButton: NSButton? = NSButton()
    var pathAssistantCameraOrFocalOnPathMatrix: NSMatrix? = NSMatrix()
    var pixListIvar: NSMutableArray?
    var assistant: FlyAssistant? = FlyAssistant()
    var centerline: NSMutableArray? = [], centerlineAxial: NSMutableArray? = [], centerlineCoronal: NSMutableArray? = [], centerlineSagittal: NSMutableArray? = []
    var pointA: Point3D?, pointB: Point3D?
    var flyAssistantMode = NAVIGATORMODE_2POINT, isFlyPathLocked = false, flyAssistantPositionIndex: Int32 = 0
    var centerlineResampleStepLength: Float = 3
    var lockCameraFocusOnPath = false, isShowCenterLine = true, isLookingBackwards = false, _exportAllViews = false

    init(slices: Int = 400) {
        super.init()
        let list = NSMutableArray(array: (0..<slices).map(DCMPix.init))
        pixListIvar = list
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [], backing: .buffered, defer: true)
        window?.isReleasedWhenClosed = false
        for view in mprController!.views { view.slices = list; window?.contentView?.addSubview(view) }
        window?.contentView?.addSubview(vrController.rendering)
    }
    func showWaiting(_ text: String) -> Waiting? { nil }

    static func path(_ count: Int) -> [OSIVoxel] { (0..<count).map { OSIVoxel(10, 10, 20 + Float($0)) } }
    /// The camera from the cross: only counted here.
    func setCamera() { recomputed += 1 }
    func setCameraViewUpRepresentation(_ camera: Camera?) {}
    var recomputed = 0
    /// As the window observes them, whoever posts.
    func observe() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(changeFocalPoint(_:)), name: .focal, object: nil)
        center.addObserver(self, selector: #selector(flyThruAssistantGoForward(_:)), name: .forward, object: nil)
        center.addObserver(self, selector: #selector(flyThruAssistantGoBackward(_:)), name: .backward, object: nil)
    }
    /// Where the camera was last put, along the stack: the slice it stands on and the one it looks at.
    var last: (from: Float, to: Float)? { vrController.cameras.last.map { ($0.position!.z / 2, $0.focalPoint!.z / 2) } }

METHODS
}

@main struct Check {
    @MainActor static var failures = 0
    @MainActor static func check(_ condition: Bool, _ message: String) {
        if !condition { failures += 1; print("FAIL: \(message)") }
    }

    /// The arrows go through the whole path, both ways, from wherever it stands.
    @MainActor static func walk(_ viewer: Viewer, _ count: Int, _ what: String) {
        viewer.flyThruAssistantGoBackward(nil)
        for _ in 0..<(count + 3) { viewer.flyThruAssistantGoForward(nil) }
        check(viewer.flyAssistantPositionIndex == max(count - 1, 0), "\(what): up stops at \(viewer.flyAssistantPositionIndex) of \(count)")
        if count > 1 { check(viewer.last?.from == 20 + Float(count - 2), "\(what): up leaves the camera at \(viewer.last!)") }
        for _ in 0..<(count + 3) { viewer.flyThruAssistantGoBackward(nil) }
        check(viewer.flyAssistantPositionIndex == 0, "\(what): down stops at \(viewer.flyAssistantPositionIndex)")
        if count > 1 { check(viewer.last?.from == 20, "\(what): down leaves the camera at \(viewer.last!)") }
    }

    @MainActor static func main() {
        _ = NSApplication.shared
        setvbuf(stdout, nil, _IOLBF, 0)

        // 1. A search that finds nothing after a walk along the former path.
        for error in [ERROR_CANNOTFINDPATH, ERROR_NOENOUGHMEM, ERROR_DISTTRANSNOTFINISH] {
            let viewer = Viewer()
            viewer.pathAssistantSetPointB(nil)
            check(viewer.centerline!.count == 40 && viewer.centerlineAxial!.count == 40 && viewer.pathAssistantExportToFlyThruButton!.isEnabled, "the path found")
            for _ in 0..<5 { viewer.flyThruAssistantGoForward(nil) }
            viewer.assistant!.found = error
            HorosAlertPanel.messages = []
            viewer.pathAssistantSetPointB(nil)
            check(HorosAlertPanel.messages.count == 1, "the error \(error) is not said")
            check([viewer.centerlineAxial, viewer.centerlineCoronal, viewer.centerlineSagittal].allSatisfy { $0!.count == 0 }, "error \(error): the former path stays drawn")
            check(!viewer.pathAssistantExportToFlyThruButton!.isEnabled && !viewer.pathAssistantLookBackButton!.isEnabled, "error \(error): a path of no point can be exported")
            check(viewer.flyAssistantPositionIndex == 0, "error \(error): the place on the former path stays, \(viewer.flyAssistantPositionIndex)")
            if viewer.flyAssistantPositionIndex == 0 { walk(viewer, 0, "error \(error)") }
        }
        let one = Viewer()
        one.assistant!.length = 1
        one.pathAssistantSetPointB(nil)
        check(!one.pathAssistantExportToFlyThruButton!.isEnabled, "a path of one point has no step to export")

        // The exports: every length of a path, the camera of each step taken with the radius at its own point.
        for count in 2...300 {
            let viewer = Viewer()
            viewer.assistant!.length = count
            viewer.pathAssistantSetPointB(nil)
            for _ in 0..<(count % 7) { viewer.flyThruAssistantGoForward(nil) }
            viewer.assistant!.averagedAt = []
            viewer.pathAssistantExportToFlyThru(nil)
            let every = count <= 30 ? 1 : count <= 100 ? 2 : count / 50
            let steps = Array(stride(from: 0, to: count - 1, by: every))
            check(viewer.assistant!.averagedAt == steps.map(Int32.init), "\(count) points: the radii are taken at \(viewer.assistant!.averagedAt)")
            let cameras = viewer.vrController.panel!.stepsArrayController!.cameras
            check(cameras.map { $0.position!.z / 2 } == steps.map { 20 + Float($0) }, "\(count) points: \(cameras.count) steps")
            check(viewer.vrController.panel!.captures == steps.count, "\(count) points: \(viewer.vrController.panel!.captures) captures of the view for \(steps.count) steps")
            check(zip(cameras, steps).allSatisfy { ($0.focalPoint!.z - $0.position!.z) / 2 == 2 * (3 + Float($1 % 5)) }, "\(count) points: the steps look another length")
            check(viewer.flyAssistantPositionIndex < count, "\(count) points: the export leaves the arrows at \(viewer.flyAssistantPositionIndex)")
            if viewer.flyAssistantPositionIndex < count { walk(viewer, count, "\(count) points") }
        }
        // A place past the end, however it came to be, is held to the path.
        let past = Viewer()
        past.pathAssistantSetPointB(nil)
        past.flyAssistantPositionIndex = 40
        if failures == 0 { walk(past, 40, "from past the end") }

        // 2. Two windows: A on its path, B in the basic mode, as it opens.
        let a = Viewer(), b = Viewer()
        a.pathAssistantSetPointB(nil)
        b.flyAssistantMode = NAVIGATORMODE_BASIC
        a.observe()
        b.observe()
        func post(_ name: Notification.Name, _ view: NSView?) { NotificationCenter.default.post(name: name, object: view) }
        /// The places on A's path and the searches of B, and the cameras taken from the cross in each.
        func state() -> [Int] { [Int(a.flyAssistantPositionIndex), b.assistant!.steps, a.recomputed, b.recomputed] }
        let viewsOfA = a.mprController!.views as [NSView] + [a.vrController.rendering]
        for view in viewsOfA { post(.forward, view) }
        check(state() == [4, 0, 0, 0], "up in each view of A: \(state())")
        post(.backward, a.vrController.rendering)
        for view in a.mprController!.views {
            view.shift = (7, 7)
            post(.focal, view)
        }
        check(state() == [3, 0, 3, 0] && b.mprController!.views.allSatisfy { $0.shift == (0, 0) }, "down and the focal point of A: \(state())")
        post(.forward, b.mprController!.views[1])
        post(.focal, b.mprController!.views[0])
        check(state() == [3, 1, 3, 1], "up and the focal point of B: \(state())")
        for name in [Notification.Name.forward, .focal] { post(name, nil) }
        check(state() == [4, 2, 4, 2], "without a view, for both: \(state())")
        // In full screen the views of A lie in another window; a view a plug-in put in the window of A is of A.
        let full = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [], backing: .buffered, defer: true)
        full.isReleasedWhenClosed = false
        let added = NSView()
        a.window?.contentView?.addSubview(added)
        full.contentView?.addSubview(a.vrController.rendering)
        post(.forward, a.vrController.rendering)
        post(.forward, added)
        check(state() == [6, 2, 4, 2], "up in full screen, and from a view added: \(state())")
        [a, b].forEach(NotificationCenter.default.removeObserver)

        // 3. Near the ends of a volume of 40 slices: the camera looks the way it is sent, from inside the volume.
        func looks(_ viewer: Viewer, _ slice: Float, _ way: Float, _ what: String) {
            let camera = viewer.last!
            check((camera.to - camera.from) * (way > 0 ? 1 : -1) > 0.09 && camera.from >= 0 && camera.from <= 39, "\(what) from \(slice) along \(way): from \(camera.from) to \(camera.to)")
        }
        let ends: [Float] = [0, 0.4, 1, 1.5, 20, 37.5, 38, 38.6, 39]
        for slice in ends {
            for way in [Float(1), -1, 0.1, -0.1] {
                let across = (1 - way * way).squareRoot()
                for (locked, backwards) in [(false, false), (false, true), (true, false), (true, true)] {
                    let viewer = Viewer(slices: 40)
                    (viewer.lockCameraFocusOnPath, viewer.isLookingBackwards) = (locked, backwards)
                    viewer.setCameraAtPosition(OSIVoxel(10, 10, slice), towardsPosition: OSIVoxel(10 + 5 * across, 10, slice + 5 * way))
                    looks(viewer, slice, backwards ? -way : way, locked ? "with the focal point on the path" : "on the path")
                    if slice == 20 {
                        // Far from the ends, twice the lumen's radius, as before.
                        check(abs(abs(viewer.last!.to - viewer.last!.from) - 6 * abs(way)) < 1e-3, "in the middle the camera looks \(viewer.last!)")
                    }
                }
            }
            for way in [Float(1), -1] {
                let viewer = Viewer(slices: 40)
                viewer.flyAssistantMode = NAVIGATORMODE_BASIC
                viewer.mprController!.views[1].cross.y = slice + 0.5
                viewer.assistant!.step = way
                viewer.flyThruAssistantGoForward(nil)
                looks(viewer, slice, way, "the basic step")
            }
        }

        // 4. The box of the panel and what is exported, from one panel to the next.
        let exporting = Viewer()
        var box: NSButton { exporting.vrController.panel!.box }
        /// A click on the box, as AppKit makes it: the state, then the action to the target.
        func click() {
            box.state = box.state == .on ? .off : .on
            NSApp.sendAction(box.action!, to: box.target, from: box)
        }
        func agree(_ exported: Bool, _ what: String) {
            check((box.state == .on) == exported && exporting._exportAllViews == exported, "\(what): the box is \(box.state == .on), the planes are exported \(exporting._exportAllViews)")
        }
        exporting.flyThruControllerInit(nil)
        agree(false, "the first panel")
        for exported in [true, false] {
            click()
            agree(exported, "the box clicked")
            exporting.flyThruControllerInit(nil)
            agree(exported, "the panel asked for while open")
            exporting.vrController.panel = nil
            exporting.flyThruControllerInit(nil)
            agree(exported, "the panel closed and opened again")
        }

        if failures == 0 { print("PASS: the arrows, the search, the camera and the exports of the endoscopy's path") }
        exit(failures == 0 ? 0 : 1)
    }
}
'''

with tempfile.TemporaryDirectory(prefix='endoscopy-path-') as folder:
    folder = Path(folder)
    (folder / 'Check.swift').write_text(program.replace('FUNCTIONS', functions).replace('METHODS', methods))
    (folder / 'Navigation.swift').write_text(read('Modules/IsiXImaging/Sources/ViewerReconstruction/EndoscopyNavigation.swift'))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-suppress-warnings', *map(str, folder.glob('*.swift')),
                            '-o', str(folder / 'check')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the commands of the endoscopy do not compile\n' + '\n'.join(line for line in built.stderr.splitlines() if 'error:' in line)[-4000:])
    run = subprocess.run([str(folder / 'check')], capture_output=True, text=True, timeout=300)
lines = run.stdout.splitlines()
print('\n'.join(lines[:20] + [f'... {len(lines) - 20} more'] * (len(lines) > 20)))
if silent:
    print('\n'.join(silent))
if run.returncode or silent:
    sys.exit(f'FAIL: exit {run.returncode}\n{run.stderr[-1500:]}')
