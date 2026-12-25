#!/usr/bin/env python3
"""A step of the fly-through captures the 3D view once and keeps a small picture of it.

The camera of the view comes with its picture, and the adapters of the volume
and the surface rendering took another one over it; the export of the path
assistant asked for the camera twice. The picture, in the size of the view,
was kept in every step for a cell 70 points high.

FlyThruStepsArrayController, the two adapters and what they need are compiled
as they are, over a simulated view that counts its captures. A step is added
by the button (-addObject:, which the recording ends in too), by the path
assistant's -addCurrentCamera and by the update of a step; the camera is the
one the view gave. The pictures of a retained path of 50 steps from a view of
1600 x 1200 pixels are weighed, and the time of adding them is printed.

`<git revision>` as an optional argument reads the sources from that revision,
where the path assistant's step is the one it used to add: the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
SOURCES = ('FlyThruStepsArrayController', 'FlyThruAdapter', 'VRFlyThruAdapter', 'SRFlyThruAdapter', 'FlyThruViewMessages', 'MainActorCallbacks')

DOUBLES = r'''
import Cocoa

@objc(Camera) public final class Camera: NSObject {
    @objc dynamic var index: Int32 = 0
    @objc dynamic var previewImage: NSImage?
    var serial = 0
    override init() { super.init() }
    init?(dictionary: [AnyHashable: Any]?) { super.init() }
}
@MainActor enum HorosAlertPanel {
    @discardableResult static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { 1 }
}

/// What the volume and the surface rendering answer: a camera with a picture, each picture a rendering.
@MainActor class SimulatedView: NSView {
    var captures = 0, cameras = 0, pixels = (wide: 1600, high: 1200), shown: Camera?
    /// Red on the left half and blue on the right.
    @objc(nsimage:) func nsimage(_ original: Bool) -> NSImage? {
        captures += 1
        let (wide, high) = pixels
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 3,
                                      hasAlpha: false, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: wide * 3, bitsPerPixel: 24)!
        let data = bitmap.bitmapData!
        for x in 0..<wide { data[3 * x + (x < wide / 2 ? 0 : 2)] = 255 }
        for y in 1..<high { memcpy(data + y * wide * 3, data, wide * 3) }
        let image = NSImage()
        image.addRepresentation(bitmap)
        return image
    }
    @objc func camera() -> Camera? {
        cameras += 1
        let camera = Camera()
        camera.serial = cameras
        camera.previewImage = nsimage(true)
        return camera
    }
    @objc(setCamera:) func setCamera(_ camera: Camera?) { shown = camera }
    @objc func setViewSizeToMatrix3DExport() {}
}
@MainActor final class VRView: SimulatedView {
    func setLowResolutionCamera(_ camera: Camera?) {}
    func nsimageQuicktime(_ quality: Bool) -> NSImage? { nsimage(true) }
    func restoreSizeAfterMatrix3DExport() {}
}
@MainActor final class SRView: SimulatedView {
    @objc(nsimageQuicktime) func nsimageQuicktime() -> NSImage? { nsimage(true) }
}
@MainActor public final class Window3DController: NSWindowController {
    var shown: NSView?
    func view() -> Any! { shown }
}
final class FlyThru: NSObject { func exportToXML() -> NSMutableDictionary? { nil } }
@MainActor @objc(FlyThruController) final class FlyThruController: NSObject {
    @objc var hidePlayBox = false
    @objc var hideExportBox = false
    var ftAdapter: FlyThruAdapter?, flyThru: FlyThru?
    var currentCamera: Camera? { ftAdapter?.getCurrentCamera() }
}
'''

MAIN = r'''
import Cocoa

@MainActor var failed = false
@MainActor func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }
/// The bytes and the size of the pictures a step keeps.
func weight(_ image: NSImage?) -> Int { (image?.representations ?? []).reduce(0) { $0 + (($1 as? NSBitmapImageRep).map { $0.bytesPerRow * $0.pixelsHigh } ?? 0) } }
func colour(_ image: NSImage, _ part: Double) -> NSColor? {
    let bitmap = image.representations[0] as! NSBitmapImageRep
    return bitmap.colorAt(x: Int(Double(bitmap.pixelsWide) * part), y: bitmap.pixelsHigh / 2)?.usingColorSpace(.genericRGB)
}

@MainActor func panel(_ view: SimulatedView) -> (steps: FlyThruStepsArrayController, controller: FlyThruController, window: Window3DController) {
    let window = Window3DController(window: nil)
    window.shown = view
    let controller = FlyThruController()
    controller.ftAdapter = view is VRView ? VRFlyThruAdapter(vrController: window) : SRFlyThruAdapter(srController: window)
    let table = NSTableView()
    table.rowHeight = 70
    for width in [68, 224.0] {
        let column = NSTableColumn(identifier: .init("\(width)"))
        column.maxWidth = 1000
        column.width = width
        table.addTableColumn(column)
    }
    let steps = FlyThruStepsArrayController(content: NSMutableArray())
    steps.setValue(controller, forKey: "flyThruController")
    steps.setValue(table, forKey: "tableview")
    return (steps, controller, window)
}
@MainActor func fromPathAssistant(_ steps: FlyThruStepsArrayController, _ controller: FlyThruController) {
#if FORMER
    steps.addObject(controller.currentCamera as Any)
#else
    steps.addCurrentCamera()
#endif
}

@MainActor func run() {
    for view in [VRView(), SRView()] {
        let name = "\(type(of: view))"
        let (steps, controller, window) = panel(view)
        func added(_ what: String, _ add: () -> Void) {
            let before = view.captures
            add()
            check(view.captures - before == 1, "\(name), \(what): \(view.captures - before) captures of the view for a step")
        }
        added("the button") { steps.addObject(NSObject()) }
        added("the path assistant") { fromPathAssistant(steps, controller) }
        added("the update of a step") {
            _ = steps.setSelectionIndexes(IndexSet(integer: 0))
            steps.updateCamera(nil)
        }
        let cameras = steps.arrangedObjects as! [Camera]
        check(cameras.map(\.serial) == [3, 2] && cameras.map(\.index) == [1, 2], "\(name): the steps are the cameras \(cameras.map(\.serial))")
        steps.importSteps([["a": "b"]] as NSArray)
        for camera in steps.arrangedObjects as! [Camera] {
            let image = camera.previewImage!, bitmap = image.representations[0]
            check(image.representations.count == 1 && bitmap.pixelsWide <= 448 && bitmap.pixelsHigh <= 140, "\(name): a picture of \(bitmap.pixelsWide) x \(bitmap.pixelsHigh)")
            check(bitmap.pixelsHigh >= 139 && abs(Double(bitmap.pixelsWide) / Double(bitmap.pixelsHigh) - 4.0 / 3) < 0.02, "\(name): the picture is out of shape")
            check(image.size.height >= 139, "\(name): the picture is smaller than the cell, \(image.size)")
            let left = colour(image, 0.1), right = colour(image, 0.9)
            check((left?.redComponent ?? 0) > 0.8 && (left?.blueComponent ?? 1) < 0.2 && (right?.blueComponent ?? 0) > 0.8, "\(name): the picture is not the view's")
        }
        // A view smaller than the cell keeps its picture, and a wide one is held by the column.
        view.pixels = (100, 80)
        steps.addObject(NSObject())
        var last = (steps.arrangedObjects as! [Camera]).last!.previewImage!.representations[0]
        check(last.pixelsWide == 100 && last.pixelsHigh == 80, "\(name): a small picture becomes \(last.pixelsWide) x \(last.pixelsHigh)")
        view.pixels = (3000, 300)
        steps.addObject(NSObject())
        last = (steps.arrangedObjects as! [Camera]).last!.previewImage!.representations[0]
        check(last.pixelsWide <= 448 && last.pixelsHigh <= 45, "\(name): a wide picture becomes \(last.pixelsWide) x \(last.pixelsHigh)")
        _ = window
    }

    // A path of 50 steps.
    let view = VRView()
    let (steps, controller, window) = panel(view)
    let clock = ContinuousClock()
    let time = clock.measure { for _ in 0..<50 { autoreleasepool { fromPathAssistant(steps, controller) } } }
    let bytes = (steps.arrangedObjects as! [Camera]).reduce(0) { $0 + weight($1.previewImage) }
    print("50 steps of 1600 x 1200: \(view.captures) captures, \(time.formatted(.units(allowed: [.milliseconds]))), \(bytes / 1024) KB of pictures kept")
    check(bytes < 50 * 448 * 140 * 4 && view.captures == 50, "the path keeps \(bytes / 1024) KB and captured the view \(view.captures) times")
    _ = window
}
MainActor.assumeIsolated {
    run()
    exit(failed ? 1 : 0)
}
'''

with tempfile.TemporaryDirectory(prefix='horos-flythru-previews-') as temp:
    folder = Path(temp)
    for name in SOURCES:
        path = f'Horos/Sources/{name}.swift'
        (folder / f'{name}.swift').write_bytes(
            subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']) if revision else (root / path).read_bytes())
    (folder / 'Doubles.swift').write_text(DOUBLES, encoding='utf-8')
    (folder / 'main.swift').write_text(MAIN, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-O', '-suppress-warnings', *(['-D', 'FORMER'] if revision else []),
                            *map(str, folder.glob('*.swift')), '-o', str(folder / 'test')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: does not compile\n' + '\n'.join(line for line in built.stderr.splitlines() if 'error' in line)[-3000:])
    done = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=120)
print(done.stdout, end='')
if done.returncode:
    sys.exit(f'FAIL: exit {done.returncode} {done.stderr[-600:]}')
print('PASS: each step captures the view once, keeps its camera and a picture no larger than its cell needs')
