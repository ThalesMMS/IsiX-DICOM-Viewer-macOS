#!/usr/bin/env python3
"""The brush palette's Draw and Erase go for every 2D viewer.

There is one palette for the app, and the brush reads its mode from the view it
paints in. The palette wrote the mode only in the view that had the focus of
the viewer that opened it: with "Erase" shown, the brush went on painting in
the other viewers and in the other tiles, and a palette closed on "Erase" and
opened again showed "Draw" while the brush erased.

Compiled as they stand: the palette (PaletteController.swift) and -brushTool:
with its lookup of the open window (ViewerController+ROITools.swift). The nib,
the preferences, the viewers and their views are doubles; choosing a tool
reaches every view of every viewer, and a view that takes the brush asks its
viewer for the palette, as in the app. A tile added later is
tests/test-fusion-tile.py's.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)


def part(name, signature, end):
    text = (SOURCES / name).read_text(encoding='utf-8')
    start = text.index(signature)
    return text[start:text.index(end, start) + len(end)]


palette = (SOURCES / 'PaletteController.swift').read_text(encoding='utf-8').replace('import IsiXPreferences\n', '').replace('public ', '')
lookup = part('ViewerController+ROITools.swift', '@MainActor\nfileprivate func ', '\n}\n')
closing = part('ViewerController+ROI.swift', 'func horosWindowControllerIsClosing(', '\n}\n')
brush = part('ViewerController+ROITools.swift', '    @objc(brushTool:)', '\n    }\n')

PROBE = r'''
import AppKit

struct Key<T> { let initial: T; func reading<U>(as: U.Type) -> Key<U> { Key<U>(initial: Int(2) as! U) } }
enum ViewerPreferences { static var roiRegionThickness: Key<Float> { Key(initial: 2) } }
final class Preferences {
    subscript<T>(_ key: Key<T>) -> T { key.initial }
    func set<T>(_ value: T, for key: Key<T>) {}
}
@MainActor enum PreferencesSource { static let process = (preferences: Preferences(), 0) }
extension Notification.Name { static let OsirixCloseViewer = Notification.Name("CloseViewer") }
enum ToolMode { case tWL, tPlain }

extension NSWindowController {
    /// The nib: the panel with the control on "Draw".
    func loadWindowReadingCatalog() -> Bool {
        let palette = self as! PaletteController
        palette.modeControl = NSSegmentedControl(labels: ["Draw", "Erase"], trackingMode: .selectOne, target: self,
                                                 action: #selector(PaletteController.changeMode(_:)))
        palette.modeControl.selectedSegment = 0
        let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        palette.window = panel
        palette.awakeFromNib()
        return true
    }
}

final class DCMView: NSObject {
    var eraserFlag = false
    unowned let viewer: ViewerController
    init(_ viewer: ViewerController) { self.viewer = viewer }
    @MainActor func take(_ tool: ToolMode) { if tool == .tPlain { viewer.brushTool(self) } }
}
final class Registry { var viewers: [ViewerController]? }

@MainActor final class ViewerController: NSObject {
    static let viewerRegistry = Registry()
    static var tool = ToolMode.tWL
    private var views: [DCMView] = []
    private var closes = false
    init(tiles: Int = 1) {
        super.init()
        views = (0..<tiles).map { _ in DCMView(self) }
        Self.viewerRegistry.viewers = (Self.viewerRegistry.viewers ?? []) + [self]
        // A new viewer takes the current tool, told to all.
        setROIToolTag(Self.tool)
    }
    func imageViews() -> NSArray! { views as NSArray }
    func imageView() -> DCMView! { views[0] }
    func windowWillClose() -> Bool { closes }
    func setROIToolTag(_ tool: ToolMode) {
        Self.tool = tool
        for viewer in Self.viewerRegistry.viewers ?? [] { viewer.views.forEach { $0.take(tool) } }
    }
    func close() {
        closes = true
        NotificationCenter.default.post(name: .OsirixCloseViewer, object: self)
        Self.viewerRegistry.viewers?.removeAll { $0 === self }
    }
    var erases: [Bool] { views.map(\.eraserFlag) }
BRUSH
}
CLOSING
LOOKUP

@MainActor func palettes() -> [PaletteController] { NSApp.windows.compactMap { $0.windowController as? PaletteController }.filter { !$0.closing } }
var failures: Int32 = 0
@MainActor func check(_ condition: Bool, _ message: String) { if !condition { failures += 1; print("FAIL: \(message)") } }
@MainActor func choose(_ segment: Int) {
    guard let palette = palettes().first else { return check(false, "no palette is open") }
    palette.modeControl.selectedSegment = segment
    palette.changeMode(palette.modeControl)
}

@MainActor func run() {
    _ = NSApplication.shared
    let first = ViewerController(tiles: 2), second = ViewerController()
    first.setROIToolTag(.tPlain)
    check(palettes().count == 1, "the brush opens \(palettes().count) palettes")
    choose(1)
    check(first.erases == [true, true], "\"Erase\" leaves a tile of the viewer painting: \(first.erases)")
    check(second.erases == [true], "\"Erase\" leaves the other viewer painting")

    let third = ViewerController()
    check(third.erases == [true] && palettes().count == 1, "a viewer opened with \"Erase\" shown paints")
    choose(0)
    check([first, second, third].allSatisfy { !$0.erases.contains(true) }, "\"Draw\" leaves a viewer erasing")

    // The viewer that opened the palette closes: it serves the others.
    choose(1)
    first.close()
    check(palettes().count == 1 && palettes().first?.modeControl.selectedSegment == 1, "the palette closed with one of the viewers")
    check(second.erases == [true] && third.erases == [true], "the viewers left do not erase as the palette shows")
    choose(0)
    check(second.erases == [false] && third.erases == [false], "\"Draw\" does not reach the viewers left")

    // Closed on "Erase", and opened again.
    choose(1)
    palettes().first?.window?.close()
    check(second.erases == [false] && third.erases == [false], "with the palette closed the brush erases")
    second.setROIToolTag(.tPlain)
    check(palettes().first?.modeControl.selectedSegment == 0 && second.erases == [false] && third.erases == [false],
          "the palette opened again shows \"Draw\" and the brush erases")

    // The last viewers close, and the palette with the last one.
    choose(1)
    second.close()
    check(palettes().count == 1 && third.erases == [true], "the palette does not go on with the last viewer")
    third.close()
    check(palettes().isEmpty, "the palette stays without a viewer")
}
MainActor.assumeIsolated { run() }
exit(failures == 0 ? 0 : 1)
'''.replace('BRUSH\n', brush).replace('CLOSING\n', closing).replace('LOOKUP\n', lookup)

with tempfile.TemporaryDirectory() as work:
    main, controller, binary = Path(work) / 'main.swift', Path(work) / 'PaletteController.swift', Path(work) / 'probe'
    main.write_text(PROBE, encoding='utf-8')
    controller.write_text(palette, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(main), str(controller), '-o', str(binary)],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not build:\n' + built.stderr[-4000:])
    ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        sys.exit((ran.stdout + ran.stderr)[-3000:] or 'FAIL: the probe stopped with %d' % ran.returncode)
print('PASS: the palette\'s mode is that of the brush in every viewer and tile, and none is left erasing without it')
