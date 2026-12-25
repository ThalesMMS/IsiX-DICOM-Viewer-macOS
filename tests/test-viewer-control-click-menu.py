#!/usr/bin/env python3
"""A Control-click in the 2D viewer opens the menu of the point clicked.

The viewer builds the contextual menu of a ROI or of the image and leaves it in
its image view, which answers -menuForEvent: with a copy. Only the release of
the right button built it. AppKit asks for the menu of a Control-click with the
press of the left button and sends no right button events, so it showed the menu
of the last right click, whose Remove deleted that click's ROI, or none in a
viewer without one: the click was then the active tool's.

The production -menuForEvent:, -clickInROI: and the building of the menu at an
event (DCMView+Mouse.swift), with the menu of a ROI (ViewerContextualMenuBuilder.swift),
run here in a stand-in view. A Control-click on a ROI after the menu of another,
off any ROI and in a view without a menu opens the menu of its point, told once;
Control-Option, a plugin that overrides the mouse or takes the click, the right
button and a view that is not of the 2D viewer behave as before. A click a
plugin takes is given to it once: the first lines of -mouseDown: run too.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
mouse = (root / 'Horos/Sources/DCMView+Mouse.swift').read_text()
builder = (root / 'Horos/Sources/ViewerContextualMenuBuilder.swift').read_text()


def method(text, start):
    begin = text.index(start)
    return text[begin:text.index('\n    }\n', begin) + 7]


up = method(mouse, '    public override dynamic func rightMouseUp(with event: NSEvent)')
assert 'if self.is2DViewer() { self.computeContextualMenu(at: event) }' in up, 'the right button no longer builds the menu of its point'
down = method(mouse, '    public override dynamic func mouseDown(with event: NSEvent)')
first = down.index('        let takenAsMenu = ')
gate = down[first:down.index('return }', first)] + 'return false }'

code = r'''
import AppKit

enum ToolMode { case tMesure, t2DPoint, tCPolygon }
final class DCMPix { var pwidth = 100, pheight = 100 }
final class ROI: NSObject {
    let name: String?, area: NSRect
    var locked = false, type = ToolMode.tCPolygon, points: NSMutableArray? = nil
    init(_ name: String, _ area: NSRect) { self.name = name; self.area = area }
    func click(inROI point: NSPoint, _ x: Float, _ y: Float, _ scale: Float, _ handles: Bool) -> Int { area.contains(point) ? 1 : 0 }
}
enum ViewerLengthRatio { static func menuItem() -> NSMenuItem { NSMenuItem() } }
@MainActor enum ViewerMasksPanel { static func addFindings(to menu: NSMenu, report view: DCMView) {} }
final class ViewerController: NSObject {
    unowned let view: DCMView
    var told: [String] = []
    init(_ view: DCMView) { self.view = view }
    @objc func roiContextualMenuActionRemove(_ sender: Any?) {}
    @objc func generateGeometryFromSelectedLine(_ sender: Any?) {}
    @objc func measureBetweenSelectedSlices(_ sender: Any?) {}
    @MainActor func inputComputeContextualMenu(for roi: ROI?) {
        told.append(roi?.name ?? "nil")
        view.menu = Builder().contextualMenu(for: roi, in: self).copy() as? NSMenu
    }
    @MainActor func inputComputeContextualMenu() {
        told.append("image")
        view.menu = NSMenu()
        view.menu?.addItem(withTitle: "Contrast", action: nil, keyEquivalent: "")
    }
}
func inputMessages(_ object: Any?) -> ViewerController? { object as? ViewerController }
@MainActor struct Builder {
BUILDER
}
final class StandInWindow: NSWindow {
    var fronted = 0, responders = 0
    override func makeKeyAndOrderFront(_ sender: Any?) { fronted += 1 }
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool { responders += 1; return true }
}
@MainActor private var controlClickTakenByPlugin: NSEvent?

final class DCMView: NSView {
    static var horos_static_pluginOverridesMouse = false
    var horos_contextualMenuInWindowPosX: Float = 0, horos_contextualMenuInWindowPosY: Float = 0
    var horos_curRoiList: NSMutableArray?
    var horos_scaleValue: Float = 1
    var curDCM: DCMPix? = DCMPix()
    var viewer: ViewerController!, in2DViewer = true
    var pluginTakes = false, toPlugins = 0
    let standIn = StandInWindow()
    override var window: NSWindow? { standIn }
    override func convert(_ point: NSPoint, from view: NSView?) -> NSPoint { point }
    func convert(fromNSView2GL point: NSPoint) -> NSPoint { point }
    func windowController() -> Any! { viewer }
    func is2DViewer() -> Bool { in2DViewer }
    func sendSyncMessage(_ increment: Int16) {}
    func event(toPlugins event: NSEvent!) -> Bool { toPlugins += 1; return pluginTakes }
    @objc func showCompleteROILabels(_ sender: Any?) {}
    /// Whether the press reaches the tools.
    func press(_ event: NSEvent) -> Bool {
GATE
        return true
    }
    func rightClick(_ event: NSEvent) -> NSMenu? {
        if is2DViewer() { computeContextualMenu(at: event) }
        return menu(for: event)
    }
METHODS
}

func check(_ ok: Bool, _ what: String, line: Int = #line) { if !ok { print("FAIL line \(line): " + what); exit(1) } }
func event(_ type: NSEvent.EventType, _ x: CGFloat, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 5), modifierFlags: flags, timestamp: 0, windowNumber: 0,
                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
}
/// The ROI Remove deletes, from a menu titled after it.
func removes(_ menu: NSMenu?, _ roi: ROI) -> Bool {
    menu?.items.first?.title == "ROI: \(roi.name!)"
        && menu?.items.first { $0.action == #selector(ViewerController.roiContextualMenuActionRemove(_:)) }?.representedObject as AnyObject? === roi
}
func makeView() -> DCMView {
    let view = DCMView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    view.viewer = ViewerController(view)
    return view
}

let a = ROI("A", NSRect(x: 0, y: 0, width: 10, height: 10)), b = ROI("B", NSRect(x: 20, y: 0, width: 10, height: 10))
var view = makeView()
view.horos_curRoiList = [a, b]
check(removes(view.rightClick(event(.rightMouseUp, 5)), a) && view.viewer.told == ["A"], "the right click on A opens its menu")
check(removes(view.menu(for: event(.leftMouseDown, 25, .control)), b), "Control-click on B opens the menu of B")
check(view.viewer.told == ["A", "B"], "the menu is told once an opening")
check(view.standIn.fronted == 1 && view.standIn.responders == 1, "the view clicked becomes the viewer's, as with the right button")
check(view.menu(for: event(.leftMouseDown, 50, .control))?.items.first?.title == "Contrast", "off any ROI, the menu of the image")
check(removes(view.menu(for: event(.leftMouseDown, 5, .control)), a), "and the menu of A again on it")
check(view.viewer.told == ["A", "B", "image", "A"], "one menu for each click")

// Nothing else builds a menu: Control-Option, a plain press, a plugin that has the mouse, a view outside the 2D viewer.
check(view.menu(for: event(.leftMouseDown, 25, [.control, .option])) == nil, "Control-Option adjusts the fused image")
_ = view.menu(for: event(.leftMouseDown, 25))
DCMView.horos_static_pluginOverridesMouse = true
check(view.menu(for: event(.leftMouseDown, 25, .control)) == nil, "a plugin that overrides the mouse has the click")
DCMView.horos_static_pluginOverridesMouse = false
view.in2DViewer = false
_ = view.menu(for: event(.leftMouseDown, 25, .control))
check(view.viewer.told.count == 4, "no menu built for the others")

// A view with no menu yet, without and with ROIs.
view = makeView()
check(view.menu(for: event(.leftMouseDown, 25, .control))?.items.first?.title == "Contrast", "a new viewer opens the menu of the image")
view = makeView()
view.horos_curRoiList = [a, b]
check(removes(view.menu(for: event(.leftMouseDown, 25, .control)), b), "a new viewer opens the menu of the ROI")

// A plugin that takes the click gets it once, and the menu stays closed.
view = makeView()
view.pluginTakes = true
let taken = event(.leftMouseDown, 5, .control)
check(view.menu(for: taken) == nil && view.viewer.told.isEmpty, "no menu over a click a plugin took")
check(!view.press(taken) && view.toPlugins == 1, "the press AppKit then sends is not given to it again")
view.pluginTakes = false
check(view.press(event(.leftMouseDown, 5)) && view.toPlugins == 2, "the next press goes on")
print("PASS: a Control-click opens the menu of its point, once, and leaves Control-Option and the plugins as they were")
'''.replace('BUILDER', method(builder, '    func contextualMenu(for roi: ROI?, in viewer: ViewerController) -> NSMenu')
            ).replace('GATE', gate).replace('METHODS', '\n'.join(method(mouse, start) for start in (
                '    public dynamic func click(inROI tempPt: NSPoint)', '    private func computeContextualMenu(at event: NSEvent)',
                '    public override dynamic func menu(for theEvent: NSEvent)')).replace('public ', ''))

with tempfile.TemporaryDirectory(prefix='horos-control-click-') as folder:
    p = Path(folder)
    (p / 'main.swift').write_text(code)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    subprocess.run([str(p / 'test')], check=True, timeout=60)
