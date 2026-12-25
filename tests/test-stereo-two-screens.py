#!/usr/bin/env python3
"""The two screens of the 3D stereo can be left, with Escape and with the window.

The mode covers the first two screens with borderless windows above every
other, hides the cursor and leaves the 3D window behind, without its view.
So the window that has the view must be able to be the key one, Escape must
turn the mode off in the volume and in the surface rendering, before any tool
takes it, and closing the 3D window, also with the Close command given to the
cover, must take both covers away, bring the cursor back and release the view.

The real StereoPresentation.swift and NSFullScreenWindow.swift run here with
the stereo methods and the keys of both views and the first lines of
-windowWillClose: of both controllers. The screen of this Mac stands for the
two, and the calls that would put a window on it or hide the cursor are only
counted. What the covers look like on two monitors is not seen here.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(name):
    path = 'Horos/Sources/' + name
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'], text=True)
    return (root / path).read_text()


def method(name, signature, optional=False):
    """A method of a class or an extension, whole."""
    text = read(name)
    if optional and signature not in text:
        return ''
    start = text.rindex('\n', 0, text.index(signature)) + 1
    first = text[start:text.index('\n', start) + 1]
    return first if first.rstrip().endswith('}') else text[start:text.index('\n    }\n', start) + 7]


stereo = read('StereoPresentation.swift')
for call, stand_in in (('NSScreen.screens', 'Desk.screens'), ('.makeKeyAndOrderFront(nil)', '.takesKey()'), ('.orderFront(nil)', '.comesForward()'),
                       ('.orderOut(nil)', '.goesAway()'), ('NSCursor.hide()', 'Desk.cursor -= 1'), ('NSCursor.unhide()', 'Desk.cursor += 1')):
    assert call in stereo, call
    stereo = stereo.replace(call, stand_in)
assert 'orderFront' not in stereo and 'NSCursor' not in stereo

LEAVES = 'func horosLeaveScreensAsWindowCloses('
scene = ''.join(method('SceneView.swift', signature, signature == LEAVES) for signature in (
    'func horosSetStereoMode(', LEAVES, 'func horosStereoMode(', 'override func keyDown('))
surface = method('SRView+Mouse.swift', 'override func keyDown(')
volume = ''.join(method('VRView+Render.swift', signature, signature == LEAVES) for signature in (
    'func horosSetStereoMode(', LEAVES, 'func horosStereoMode('))
# Up to the first key of the view's own; the tools come after it.
keys = method('VRView+Keyboard.swift', 'override func keyDown(').replace('public override', 'override')
FIRST = 'c == Int(UInt8(ascii: "f")) {'
keys = keys[:keys.index(FIRST)] + 'c == Int(UInt8(ascii: "f")) {\n        } else { reachedTheTools = true }\n    }\n'


def closing(name):
    """What a controller does as its window closes, until it counts as closed."""
    text = method(name, 'func windowWillClose(_ notification: Notification)').replace('public override', '')
    text = text.replace('override func', 'func')
    mark = 'horos_windowWillClose = true\n'
    return text[:text.index(mark) + len(mark)] + '    }\n'


probe = r'''
import AppKit
import QuartzCore

@MainActor enum Desk {
    static var screens: [NSScreen] { [NSScreen.screens[0], NSScreen.screens[0]] }
    static var cursor = 0, shown = [NSWindow](), keyed = 0
}
extension NSWindow {
    func takesKey() { Desk.shown.append(self); Desk.keyed += 1 }
    func comesForward() { Desk.shown.append(self) }
    func goesAway() { Desk.shown.removeAll { $0 === self } }
}
final class ViewerController: NSObject, NSWindowDelegate { var horos_FullScreenWindow: NSWindow?, horos_StartingWindow: NSWindow? }
@objc public final class VRPresenter: NSObject { init(layer: CAMetalLayer) {} }
@MainActor enum PlanarHostRenderer { static let device: MTLDevice? = nil }
@objc protocol IsiXVTKFramePresenter {}
class Window3DController: NSWindowController {
    var horos_windowWillClose = false, askedOffFullScreen = 0
    func offFullScreen() { askedOffFullScreen += 1 }
}
final class Outline {}
@MainActor final class Scene {
    func setStereoMode(_ mode: Int, eyePresenter: (any IsiXVTKFramePresenter)?) {}
    func resetCamera() {}
    func contains(_ actor: Outline) -> Bool { false }
    func addActor(_ actor: Outline) {}
    func removeActor(_ actor: Outline) {}
}
@MainActor protocol StereoView: NSView {
    var reachedTheTools: Bool { get }
    func horosSetStereoMode(_ requested: Int)
    func horosStereoMode() -> Int
}

class HorosSceneView: NSView {
    var stereo: StereoPresentation?, scene = Scene(), reachedTheTools = false
    static func framePresenter(_ presenter: VRPresenter?) -> (any IsiXVTKFramePresenter)? { nil }
    func horosStereoDidChange(_ on: Bool) {}
    func prepareRenderWindow() {}
    func eyePoint(_ point: NSPoint) -> NSPoint { point }
    func horosPick(x: CGFloat, y: CGFloat) {}
    override var acceptsFirstResponder: Bool { true }
@SCENE@
}

final class SRView: HorosSceneView, StereoView {
    var outline: Outline?
    func isAny3DPointSelected() -> Bool { false }
    func removeSelected3DPoint() {}
    func yaw(_ angle: Double) {}
@SURFACE@
}

final class VRView: NSView, StereoView {
    var horos_horosStereo: Any?, horos_vtk = Scene(), reachedTheTools = false
    func prepareRenderWindow() -> Bool { true }
    func eventToPlugins(_ event: NSEvent) -> Bool { false }
    func currentTool() -> Int { 0 }
    override var acceptsFirstResponder: Bool { true }
@VOLUME@
@KEYS@
}

final class SRController: Window3DController, NSWindowDelegate {
    var srView: SRView?
@SRCLOSING@
}

final class VRController: Window3DController, NSWindowDelegate {
    var vrView: VRView?
@VRCLOSING@
}

@MainActor var failures = [String]()
@MainActor func check(_ condition: Bool, _ message: String) { if !condition { failures.append(message) } }

@MainActor func window() -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    return window
}

@MainActor func escape(to window: NSWindow) {
    window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
}

@MainActor func open(_ surface: Bool) -> (Window3DController, any StereoView) {
    let root = window(), controller: Window3DController, view: any StereoView
    if surface {
        let made = SRController(window: root), shown = SRView(frame: root.contentLayoutRect)
        (made.srView, controller, view) = (shown, made, shown)
        root.delegate = made
    } else {
        let made = VRController(window: root), shown = VRView(frame: root.contentLayoutRect)
        (made.vrView, controller, view) = (shown, made, shown)
        root.delegate = made
    }
    root.contentView!.addSubview(view)
    (Desk.shown, Desk.keyed, Desk.cursor) = ([], 0, 0)
    view.horosSetStereoMode(StereoMode.twoScreens.rawValue)
    return (controller, view)
}

@MainActor func run(_ name: String, surface: Bool) {
    for eye in [false, true] {
        let (controller, view) = open(surface), root = controller.window!
        guard view.horosStereoMode() == StereoMode.twoScreens.rawValue, Desk.shown.count == 2, let cover = view.window, cover !== root,
              let right = Desk.shown.first(where: { $0 !== cover }) else { failures.append("\(name): the two screens are not covered"); return }
        check(cover.canBecomeKey, "\(name): the window that has the view cannot be the key one")
        check(cover.firstResponder === view && Desk.cursor == -1, "\(name): the keys of the cover do not go to the view")
        if eye { right.makeFirstResponder(right.contentView) }
        escape(to: eye ? right : cover)
        check(view.horosStereoMode() == 0 && !view.reachedTheTools, "\(name): Escape does not leave the two screens (\(eye ? "right" : "left"))")
        check(controller.askedOffFullScreen == 0, "\(name): Escape is taken for that of the full screen")
        check(view.window === root && root.firstResponder === view && Desk.shown.allSatisfy { $0 === root } && Desk.cursor == 0 && Desk.keyed == 2,
              "\(name): the 3D window does not get its view back")
        view.horosSetStereoMode(0)
    }

    for command in [false, true] {
        weak var gone: NSView?
        weak var left: NSWindow?
        weak var behind: NSWindow?
        autoreleasepool {
            let (controller, view) = open(surface)
            (gone, left, behind) = (view, view.window, controller.window)
            if command {
                let item = NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
                check(left!.validateMenuItem(item), "\(name): Close is not offered over the two screens")
                left!.performClose(nil)
            } else { controller.window!.close() }
            check(controller.horos_windowWillClose, "\(name): the 3D window did not close")
            check(Desk.shown.isEmpty && Desk.cursor == 0, "\(name): closing the 3D window leaves the covers and no cursor")
            check(Desk.keyed == 1, "\(name): the closing window comes forward again")
            controller.window!.delegate = nil
            Desk.shown = []
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        check(gone == nil && left == nil && behind == nil, "\(name): the view or a cover outlives the closed window")
    }
}

@main struct Probe {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard !NSScreen.screens.isEmpty else { print("no screen"); exit(2) }
        run("volume rendering", surface: false)
        run("surface rendering", surface: true)
        for failure in Set(failures).sorted() { print("FAIL: " + failure) }
        if !failures.isEmpty { exit(1) }
        print("PASS: Escape and closing the 3D window leave the two screens of the stereo, in both renderings")
    }
}
'''
for mark, text in (('@SCENE@', scene), ('@SURFACE@', surface), ('@VOLUME@', volume), ('@KEYS@', keys),
                   ('@SRCLOSING@', closing('SRController.swift')), ('@VRCLOSING@', closing('VRController.swift'))):
    probe = probe.replace(mark, text)

with tempfile.TemporaryDirectory(prefix='stereo-screens-') as directory:
    folder = Path(directory)
    (folder / 'probe.swift').write_text(probe)
    (folder / 'StereoPresentation.swift').write_text(stereo)
    (folder / 'NSFullScreenWindow.swift').write_text(read('NSFullScreenWindow.swift'))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-target', 'arm64-apple-macos15.0',
                            *map(str, sorted(folder.glob('*.swift'))), '-o', str(folder / 'check')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not build:\n' + '\n'.join(l for l in built.stderr.splitlines() if 'error' in l)[:4000])
    sys.exit(subprocess.run([str(folder / 'check')], timeout=60).returncode)
